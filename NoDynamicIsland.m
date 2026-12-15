#import <AVKit/AVKit.h>
#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#ifndef NDI_VERSION
#define NDI_VERSION @"dev"
#endif

static NSString *const kNDILastShownVersionKey = @"NDI_LastShownVersion";
static NSString *const kNDIBlockForegroundKey  = @"NDI_BlockForeground";
static NSString *const kNDIBlockPiPKey         = @"NDI_BlockPiP";
static NSString *const kNDIBlockBackgroundKey  = @"NDI_BlockBackground";

static BOOL g_isInBackground = NO;
static BOOL g_menuPending = NO;
static NSDictionary<NSString *, id> *g_lastNowPlayingInfo = nil;
static MPNowPlayingPlaybackState g_lastPlaybackState = MPNowPlayingPlaybackStateUnknown;
static NSHashTable<AVPictureInPictureController *> *g_pipControllers = nil;
static NSString *const kNDILockToken = @"NDI_Lock";

static void *kNDIPiPKVOContext = &kNDIPiPKVOContext;
static const void *kNDIPiPObservedAssocKey = &kNDIPiPObservedAssocKey;

static void NDIApplyCurrentPolicy(void);

#pragma mark - Runtime 归属判断工具

static BOOL NDIClassOwnsMethod(Class cls, SEL sel) {
    if (!cls || !sel) {
        return NO;
    }
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL owns = NO;
    if (methods) {
        for (unsigned int i = 0; i < count; i++) {
            if (method_getName(methods[i]) == sel) {
                owns = YES;
                break;
            }
        }
        free(methods);
    }
    return owns;
}

#pragma mark - 开关配置读取

static BOOL NDIBoolSetting(NSString *key, BOOL defaultVal) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:key] == nil) {
        return defaultVal;
    }
    return [defaults boolForKey:key];
}

static BOOL NDIIsAnyPiPActive(void) {
    @synchronized (kNDILockToken) {
        for (AVPictureInPictureController *pip in g_pipControllers) {
            if (pip.isPictureInPictureActive) {
                return YES;
            }
        }
    }
    return NO;
}

static BOOL NDIShouldBlockNowPlaying(void) {
    if (NDIBoolSetting(kNDIBlockBackgroundKey, NO)) {
        return YES;
    }
    if (NDIIsAnyPiPActive()) {
        return NDIBoolSetting(kNDIBlockPiPKey, YES);
    }
    BOOL inBg = NO;
    @synchronized (kNDILockToken) {
        inBg = g_isInBackground;
    }
    if (!inBg) {
        return NDIBoolSetting(kNDIBlockForegroundKey, YES);
    }
    return NO;
}

#pragma mark - 播控策略应用

static void (*orig_setNowPlayingInfo)(id, SEL, NSDictionary<NSString *, id> *) = NULL;
static void (*orig_setPlaybackState)(id, SEL, MPNowPlayingPlaybackState) = NULL;

static void NDIApplyCurrentPolicy(void) {
    MPNowPlayingInfoCenter *infoCenter = [MPNowPlayingInfoCenter defaultCenter];
    if (NDIShouldBlockNowPlaying()) {
        if (orig_setNowPlayingInfo) {
            orig_setNowPlayingInfo(infoCenter, @selector(setNowPlayingInfo:), nil);
        }
        if (@available(iOS 13.0, *)) {
            if (orig_setPlaybackState) {
                orig_setPlaybackState(infoCenter, @selector(setPlaybackState:), MPNowPlayingPlaybackStateStopped);
            }
        }
    } else {
        NSDictionary *cachedInfo = nil;
        MPNowPlayingPlaybackState cachedState = MPNowPlayingPlaybackStateUnknown;
        @synchronized (kNDILockToken) {
            cachedInfo = g_lastNowPlayingInfo;
            cachedState = g_lastPlaybackState;
        }
        if (orig_setNowPlayingInfo) {
            orig_setNowPlayingInfo(infoCenter, @selector(setNowPlayingInfo:), cachedInfo);
        }
        if (@available(iOS 13.0, *)) {
            if (cachedState != MPNowPlayingPlaybackStateUnknown && orig_setPlaybackState) {
                orig_setPlaybackState(infoCenter, @selector(setPlaybackState:), cachedState);
            }
        }
    }
}

#pragma mark - 窗口过滤与弹窗菜单

static BOOL NDIIsValidAppWindow(UIWindow *window) {
    if (!window || window.hidden || window.alpha <= 0.01 || !window.rootViewController) {
        return NO;
    }
    return (window.windowLevel >= UIWindowLevelNormal &&
            window.windowLevel <= UIWindowLevelStatusBar);
}

static UIWindow * NDIFindKeyWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            for (UIWindow *window in windowScene.windows) {
                if (!NDIIsValidAppWindow(window)) {
                    continue;
                }
                if (window.isKeyWindow) {
                    return window;
                }
                if (!fallback) {
                    fallback = window;
                }
            }
        }
    }
    return fallback;
}

static UIViewController * NDITopViewController(UIViewController *root) {
    if (root.presentedViewController) {
        return NDITopViewController(root.presentedViewController);
    }
    if ([root isKindOfClass:[UINavigationController class]]) {
        return NDITopViewController(((UINavigationController *)root).visibleViewController);
    }
    if ([root isKindOfClass:[UITabBarController class]]) {
        return NDITopViewController(((UITabBarController *)root).selectedViewController);
    }
    return root;
}

@interface NDIMenuPresenter : NSObject
+ (void)presentSettingsMenu;
+ (void)presentMenuWithRetries:(NSInteger)retriesLeft;
+ (void)handleLongPress:(UILongPressGestureRecognizer *)gesture;
@end

@implementation NDIMenuPresenter

+ (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        if (g_menuPending) {
            return;
        }
        [self presentSettingsMenu];
    }
}

+ (void)presentMenuWithRetries:(NSInteger)retriesLeft {
    UIWindow *window = NDIFindKeyWindow();
    UIViewController *topVC = NDITopViewController(window.rootViewController);
    if (!topVC) {
        g_menuPending = NO;
        return;
    }

    if (topVC.presentedViewController == nil &&
        topVC.transitionCoordinator == nil &&
        ![topVC isKindOfClass:[UIAlertController class]]) {
        g_menuPending = NO;
        [self presentSettingsMenu];
        return;
    }

    if (retriesLeft <= 0) {
        g_menuPending = NO;
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self presentMenuWithRetries:retriesLeft - 1];
    });
}

+ (void)presentSettingsMenu {
    UIWindow *window = NDIFindKeyWindow();
    UIViewController *topVC = NDITopViewController(window.rootViewController);
    if (!topVC ||
        topVC.presentedViewController != nil ||
        topVC.transitionCoordinator != nil ||
        [topVC isKindOfClass:[UIAlertController class]]) {
        return;
    }

    BOOL blockFg  = NDIBoolSetting(kNDIBlockForegroundKey, YES);
    BOOL blockPiP = NDIBoolSetting(kNDIBlockPiPKey, YES);
    BOOL blockBg  = NDIBoolSetting(kNDIBlockBackgroundKey, NO);

    NSString *title = [NSString stringWithFormat:@"NoDynamicIsland v%@", NDI_VERSION];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:@"选择需要屏蔽灵动岛播控的场景（点击切换）"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    __weak UIAlertController *weakAlert = alert;
    void (^toggleKey)(NSString *, BOOL) = ^(NSString *key, BOOL currentVal) {
        [[NSUserDefaults standardUserDefaults] setBool:!currentVal forKey:key];
        NDIApplyCurrentPolicy();

        if (g_menuPending) {
            return;
        }
        g_menuPending = YES;

        id<UIViewControllerTransitionCoordinator> coordinator = weakAlert.transitionCoordinator;
        if (coordinator) {
            [coordinator animateAlongsideTransition:nil
                                         completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
                if (context.isCancelled) {
                    g_menuPending = NO;
                    return;
                }
                [NDIMenuPresenter presentMenuWithRetries:6];
            }];
        } else {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [NDIMenuPresenter presentMenuWithRetries:6];
            });
        }
    };

    [alert addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@ 前台应用内播放", blockFg ? @"✅" : @"⬜"]
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        toggleKey(kNDIBlockForegroundKey, blockFg);
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@ 桌面悬浮窗（画中画）", blockPiP ? @"✅" : @"⬜"]
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        toggleKey(kNDIBlockPiPKey, blockPiP);
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@ 后台 / 锁屏（彻底屏蔽）", blockBg ? @"✅" : @"⬜"]
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        toggleKey(kNDIBlockBackgroundKey, blockBg);
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];

    if (alert.popoverPresentationController) {
        alert.popoverPresentationController.sourceView = topVC.view;
        alert.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(topVC.view.bounds), CGRectGetMidY(topVC.view.bounds), 1, 1);
        alert.popoverPresentationController.permittedArrowDirections = 0;
    }

    [topVC presentViewController:alert animated:YES completion:nil];
}

@end

static void NDIInstallGestureOnWindow(UIWindow *window) {
    static NSHashTable<UIWindow *> *installedWindows = nil;
    if (!installedWindows) {
        installedWindows = [NSHashTable weakObjectsHashTable];
    }
    if (!NDIIsValidAppWindow(window) || [installedWindows containsObject:window]) {
        return;
    }
    [installedWindows addObject:window];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:[NDIMenuPresenter class]
                                                                                     action:@selector(handleLongPress:)];
    lp.numberOfTouchesRequired = 2;
    lp.minimumPressDuration = 0.8;
    lp.cancelsTouchesInView = NO;
    lp.delaysTouchesBegan = NO;
    [window addGestureRecognizer:lp];
}

#pragma mark - 首次启动轻提示

static void NDIShowFirstLaunchToastIfNeeded(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *lastVersion = [defaults stringForKey:kNDILastShownVersionKey];
    if ([lastVersion isEqualToString:NDI_VERSION]) {
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIWindow *window = NDIFindKeyWindow();
        if (!window) {
            return;
        }
        NDIInstallGestureOnWindow(window);
        [defaults setObject:NDI_VERSION forKey:kNDILastShownVersionKey];

        UILabel *toast = [[UILabel alloc] init];
        toast.text = [NSString stringWithFormat:@"NoDynamicIsland v%@ 已启用（双指长按打开设置）", NDI_VERSION];
        toast.textColor = [UIColor whiteColor];
        toast.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.8];
        toast.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.layer.cornerRadius = 16;
        toast.layer.masksToBounds = YES;
        toast.alpha = 0.0;

        CGSize textSize = [toast.text sizeWithAttributes:@{NSFontAttributeName: toast.font}];
        CGFloat width = MIN(window.bounds.size.width - 32, textSize.width + 28);
        CGFloat height = 32;
        CGFloat bottomInset = window.safeAreaInsets.bottom;
        toast.frame = CGRectMake((window.bounds.size.width - width) / 2.0,
                                 window.bounds.size.height - bottomInset - height - 36,
                                 width,
                                 height);
        [window addSubview:toast];

        [UIView animateWithDuration:0.25 animations:^{
            toast.alpha = 1.0;
        } completion:^(BOOL finished) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [UIView animateWithDuration:0.3 animations:^{
                    toast.alpha = 0.0;
                } completion:^(BOOL done) {
                    [toast removeFromSuperview];
                }];
            });
        }];
    });
}

#pragma mark - 哔哩哔哩设置页版本显示

static void (*orig_settingViewDidAppear)(id, SEL, BOOL) = NULL;
static Class g_settingSuperClass = Nil;
static const NSInteger kNDIFooterViewTag = 952701;

static UITableView * NDIFindTableViewInView(UIView *view) {
    if ([view isKindOfClass:[UITableView class]]) {
        return (UITableView *)view;
    }
    for (UIView *sub in view.subviews) {
        UITableView *found = NDIFindTableViewInView(sub);
        if (found) {
            return found;
        }
    }
    return nil;
}

static void ndi_settingViewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    if (orig_settingViewDidAppear) {
        orig_settingViewDidAppear(self, _cmd, animated);
    } else if (g_settingSuperClass) {
        struct objc_super superInfo = {
            .receiver = self,
            .super_class = g_settingSuperClass
        };
        ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&superInfo, _cmd, animated);
    }

    UITableView *tableView = NDIFindTableViewInView(self.view);
    if (!tableView || tableView.tableFooterView != nil) {
        return;
    }

    CGFloat width = tableView.bounds.size.width > 0 ? tableView.bounds.size.width : [UIScreen mainScreen].bounds.size.width;
    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 48)];
    footer.tag = kNDIFooterViewTag;
    footer.backgroundColor = [UIColor clearColor];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(16, 8, width - 32, 32)];
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    label.text = [NSString stringWithFormat:@"NoDynamicIsland v%@\n双指长按屏幕任意处 0.8 秒打开开关", NDI_VERSION];
    label.textColor = [UIColor secondaryLabelColor];
    label.font = [UIFont systemFontOfSize:12];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;

    [footer addSubview:label];
    tableView.tableFooterView = footer;
}

static void NDIHookBilibiliSettingPage(void) {
    Class settingVCClass = NSClassFromString(@"BBPhoneSettingMainVC");
    if (!settingVCClass) {
        return;
    }
    SEL sel = @selector(viewDidAppear:);
    if (NDIClassOwnsMethod(settingVCClass, sel)) {
        Method origMethod = class_getInstanceMethod(settingVCClass, sel);
        if (origMethod) {
            orig_settingViewDidAppear = (void (*)(id, SEL, BOOL))method_getImplementation(origMethod);
            method_setImplementation(origMethod, (IMP)ndi_settingViewDidAppear);
        }
    } else {
        g_settingSuperClass = class_getSuperclass(settingVCClass);
        class_addMethod(settingVCClass, sel, (IMP)ndi_settingViewDidAppear, "v@:B");
    }
}

#pragma mark - 画中画（AVPictureInPictureController）精准追踪

@interface NDIPiPKVOObserver : NSObject
@end

@implementation NDIPiPKVOObserver
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context == kNDIPiPKVOContext) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NDIApplyCurrentPolicy();
        });
        return;
    }
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}
@end

static NDIPiPKVOObserver *g_pipKVOObserver = nil;
static void (*orig_pipDealloc)(__unsafe_unretained id, SEL) = NULL;
static Class g_pipSuperClass = Nil;

static void ndi_pipDealloc(__unsafe_unretained id self, SEL _cmd) {
    @try {
        if (g_pipKVOObserver && objc_getAssociatedObject(self, kNDIPiPObservedAssocKey)) {
            objc_setAssociatedObject(self, kNDIPiPObservedAssocKey, nil, OBJC_ASSOCIATION_ASSIGN);
            [self removeObserver:g_pipKVOObserver forKeyPath:@"pictureInPictureActive" context:kNDIPiPKVOContext];
        }
    } @catch (NSException *exception) {
        NSLog(@"[NoDynamicIsland] removeObserver exception: %@", exception);
    }

    if (orig_pipDealloc) {
        orig_pipDealloc(self, _cmd);
    } else if (g_pipSuperClass) {
        struct objc_super superInfo = {
            .receiver = self,
            .super_class = g_pipSuperClass
        };
        ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&superInfo, _cmd);
    }
}

static void NDITrackPiPController(AVPictureInPictureController *pip) {
    if (!pip) {
        return;
    }
    @synchronized (kNDILockToken) {
        [g_pipControllers addObject:pip];
        if (g_pipKVOObserver && !objc_getAssociatedObject(pip, kNDIPiPObservedAssocKey)) {
            @try {
                [pip addObserver:g_pipKVOObserver
                      forKeyPath:@"pictureInPictureActive"
                         options:NSKeyValueObservingOptionNew
                         context:kNDIPiPKVOContext];
                objc_setAssociatedObject(pip, kNDIPiPObservedAssocKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            } @catch (NSException *exception) {
                NSLog(@"[NoDynamicIsland] addObserver exception: %@", exception);
            }
        }
    }
}

@implementation AVPictureInPictureController (NoDynamicIsland)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @synchronized (kNDILockToken) {
            if (!g_pipControllers) {
                g_pipControllers = [NSHashTable weakObjectsHashTable];
            }
            if (!g_pipKVOObserver) {
                g_pipKVOObserver = [[NDIPiPKVOObserver alloc] init];
            }
        }

        SEL deallocSel = NSSelectorFromString(@"dealloc");
        if (NDIClassOwnsMethod(self, deallocSel)) {
            Method origDealloc = class_getInstanceMethod(self, deallocSel);
            if (origDealloc) {
                orig_pipDealloc = (void (*)(__unsafe_unretained id, SEL))method_getImplementation(origDealloc);
                method_setImplementation(origDealloc, (IMP)ndi_pipDealloc);
            }
        } else {
            g_pipSuperClass = class_getSuperclass(self);
            class_addMethod(self, deallocSel, (IMP)ndi_pipDealloc, "v@:");
        }

        Method origLayer = class_getInstanceMethod(self, @selector(initWithPlayerLayer:));
        Method swizLayer = class_getInstanceMethod(self, @selector(ndi_initWithPlayerLayer:));
        if (origLayer && swizLayer) {
            method_exchangeImplementations(origLayer, swizLayer);
        }

        if (@available(iOS 15.0, *)) {
            Method origSource = class_getInstanceMethod(self, @selector(initWithContentSource:));
            Method swizSource = class_getInstanceMethod(self, @selector(ndi_initWithContentSource:));
            if (origSource && swizSource) {
                method_exchangeImplementations(origSource, swizSource);
            }
        }
    });
}

- (instancetype)ndi_initWithPlayerLayer:(AVPlayerLayer *)playerLayer {
    AVPictureInPictureController *pip = [self ndi_initWithPlayerLayer:playerLayer];
    NDITrackPiPController(pip);
    return pip;
}

- (instancetype)ndi_initWithContentSource:(AVPictureInPictureControllerContentSource *)contentSource API_AVAILABLE(ios(15.0)) {
    AVPictureInPictureController *pip = [self ndi_initWithContentSource:contentSource];
    NDITrackPiPController(pip);
    return pip;
}

@end

#pragma mark - 前后台状态监听

@interface NDIAppStateObserver : NSObject
@end

@implementation NDIAppStateObserver

+ (void)load {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];

    [center addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
        NDIHookBilibiliSettingPage();
        NDIShowFirstLaunchToastIfNeeded();
    }];

    [center addObserverForName:UIWindowDidBecomeKeyNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
        if ([note.object isKindOfClass:[UIWindow class]]) {
            NDIInstallGestureOnWindow((UIWindow *)note.object);
        }
    }];

    [center addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
        NDIInstallGestureOnWindow(NDIFindKeyWindow());
        @synchronized (kNDILockToken) {
            g_isInBackground = NO;
        }
        NDIApplyCurrentPolicy();
    }];

    [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
        @synchronized (kNDILockToken) {
            g_isInBackground = YES;
        }
        NDIApplyCurrentPolicy();
    }];
}

@end

#pragma mark - 播控信息拦截

@implementation MPNowPlayingInfoCenter (NoDynamicIsland)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method origInfo = class_getInstanceMethod(self, @selector(setNowPlayingInfo:));
        Method swizInfo = class_getInstanceMethod(self, @selector(ndi_setNowPlayingInfo:));
        if (origInfo && swizInfo) {
            orig_setNowPlayingInfo = (void (*)(id, SEL, NSDictionary<NSString *, id> *))method_getImplementation(origInfo);
            method_exchangeImplementations(origInfo, swizInfo);
        }

        if (@available(iOS 13.0, *)) {
            Method origState = class_getInstanceMethod(self, @selector(setPlaybackState:));
            Method swizState = class_getInstanceMethod(self, @selector(ndi_setPlaybackState:));
            if (origState && swizState) {
                orig_setPlaybackState = (void (*)(id, SEL, MPNowPlayingPlaybackState))method_getImplementation(origState);
                method_exchangeImplementations(origState, swizState);
            }
        }
    });
}

- (void)ndi_setNowPlayingInfo:(NSDictionary<NSString *, id> *)nowPlayingInfo {
    @synchronized (kNDILockToken) {
        g_lastNowPlayingInfo = [nowPlayingInfo copy];
    }
    if (NDIShouldBlockNowPlaying()) {
        [self ndi_setNowPlayingInfo:nil];
        return;
    }
    [self ndi_setNowPlayingInfo:nowPlayingInfo];
}

- (void)ndi_setPlaybackState:(MPNowPlayingPlaybackState)playbackState API_AVAILABLE(ios(13.0)) {
    @synchronized (kNDILockToken) {
        g_lastPlaybackState = playbackState;
    }
    if (NDIShouldBlockNowPlaying()) {
        [self ndi_setPlaybackState:MPNowPlayingPlaybackStateStopped];
        return;
    }
    [self ndi_setPlaybackState:playbackState];
}

@end
