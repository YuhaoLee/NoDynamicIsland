#import <AVKit/AVKit.h>
#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#ifndef NDI_VERSION
#define NDI_VERSION @"1.2.0"
#endif

static NSString *const kNDILastShownVersionKey = @"NDI_LastShownVersion";
static NSString *const kNDIBlockForegroundKey  = @"NDI_BlockForeground";
static NSString *const kNDIBlockPiPKey         = @"NDI_BlockPiP";
static NSString *const kNDIBlockBackgroundKey  = @"NDI_BlockBackground";

static BOOL g_isInBackground = NO;
static NSDictionary<NSString *, id> *g_lastNowPlayingInfo = nil;
static MPNowPlayingPlaybackState g_lastPlaybackState = MPNowPlayingPlaybackStateUnknown;
static NSHashTable<AVPictureInPictureController *> *g_pipControllers = nil;
static NSString *const kNDILockToken = @"NDI_Lock";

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
        if (cachedInfo && orig_setNowPlayingInfo) {
            orig_setNowPlayingInfo(infoCenter, @selector(setNowPlayingInfo:), cachedInfo);
        }
        if (@available(iOS 13.0, *)) {
            if (cachedState != MPNowPlayingPlaybackStateUnknown && orig_setPlaybackState) {
                orig_setPlaybackState(infoCenter, @selector(setPlaybackState:), cachedState);
            }
        }
    }
}

#pragma mark - 窗口与弹窗菜单（双指长按）

static UIWindow * NDIFindKeyWindow(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            for (UIWindow *window in windowScene.windows) {
                if (window.isKeyWindow) {
                    return window;
                }
            }
            if (windowScene.windows.firstObject) {
                return windowScene.windows.firstObject;
            }
        }
    }
    return nil;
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
+ (void)handleLongPress:(UILongPressGestureRecognizer *)gesture;
@end

@implementation NDIMenuPresenter

+ (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        [self presentSettingsMenu];
    }
}

+ (void)presentSettingsMenu {
    UIWindow *window = NDIFindKeyWindow();
    UIViewController *topVC = NDITopViewController(window.rootViewController);
    if (!topVC || [topVC isKindOfClass:[UIAlertController class]]) {
        return;
    }

    BOOL blockFg  = NDIBoolSetting(kNDIBlockForegroundKey, YES);
    BOOL blockPiP = NDIBoolSetting(kNDIBlockPiPKey, YES);
    BOOL blockBg  = NDIBoolSetting(kNDIBlockBackgroundKey, NO);

    NSString *title = [NSString stringWithFormat:@"NoDynamicIsland v%@", NDI_VERSION];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:@"选择需要屏蔽灵动岛播控的场景（点击切换）"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    void (^toggleKey)(NSString *, BOOL) = ^(NSString *key, BOOL currentVal) {
        [[NSUserDefaults standardUserDefaults] setBool:!currentVal forKey:key];
        NDIApplyCurrentPolicy();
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

static void NDIInstallGestureIfNeeded(void) {
    static NSHashTable<UIWindow *> *installedWindows = nil;
    if (!installedWindows) {
        installedWindows = [NSHashTable weakObjectsHashTable];
    }
    UIWindow *window = NDIFindKeyWindow();
    if (!window || [installedWindows containsObject:window]) {
        return;
    }
    [installedWindows addObject:window];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:[NDIMenuPresenter class]
                                                                                     action:@selector(handleLongPress:)];
    lp.numberOfTouchesRequired = 2;
    lp.minimumPressDuration = 0.6;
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
        NDIInstallGestureIfNeeded();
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

static NSString * (*orig_titleForFooter)(id, SEL, UITableView *, NSInteger) = NULL;

static NSString * ndi_titleForFooterInSection(id self, SEL _cmd, UITableView *tableView, NSInteger section) {
    NSString *origTitle = nil;
    if (orig_titleForFooter) {
        origTitle = orig_titleForFooter(self, _cmd, tableView, section);
    }

    NSInteger totalSections = [tableView numberOfSections];
    if (section == totalSections - 1) {
        NSString *verText = [NSString stringWithFormat:@"NoDynamicIsland v%@（双指长按任意处打开开关）", NDI_VERSION];
        if (origTitle.length > 0) {
            return [NSString stringWithFormat:@"%@\n%@", origTitle, verText];
        }
        return verText;
    }
    return origTitle;
}

static void NDIHookBilibiliSettingPage(void) {
    Class settingVCClass = NSClassFromString(@"BBPhoneSettingMainVC");
    if (!settingVCClass) {
        return;
    }
    SEL sel = @selector(tableView:titleForFooterInSection:);
    Method origMethod = class_getInstanceMethod(settingVCClass, sel);
    if (origMethod) {
        orig_titleForFooter = (NSString *(*)(id, SEL, UITableView *, NSInteger))method_getImplementation(origMethod);
        method_setImplementation(origMethod, (IMP)ndi_titleForFooterInSection);
    } else {
        class_addMethod(settingVCClass, sel, (IMP)ndi_titleForFooterInSection, "@@:@l");
    }
}

#pragma mark - 画中画（AVPictureInPictureController）追踪

@implementation AVPictureInPictureController (NoDynamicIsland)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @synchronized (kNDILockToken) {
            if (!g_pipControllers) {
                g_pipControllers = [NSHashTable weakObjectsHashTable];
            }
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
    if (pip) {
        @synchronized (kNDILockToken) {
            [g_pipControllers addObject:pip];
        }
    }
    return pip;
}

- (instancetype)ndi_initWithContentSource:(AVPictureInPictureControllerContentSource *)contentSource API_AVAILABLE(ios(15.0)) {
    AVPictureInPictureController *pip = [self ndi_initWithContentSource:contentSource];
    if (pip) {
        @synchronized (kNDILockToken) {
            [g_pipControllers addObject:pip];
        }
    }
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

    [center addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
        NDIInstallGestureIfNeeded();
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
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            NDIApplyCurrentPolicy();
        });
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
        if (nowPlayingInfo != nil) {
            g_lastNowPlayingInfo = [nowPlayingInfo copy];
        }
    }
    if (NDIShouldBlockNowPlaying()) {
        [self ndi_setNowPlayingInfo:nil];
        return;
    }
    [self ndi_setNowPlayingInfo:nowPlayingInfo];
}

- (void)ndi_setPlaybackState:(MPNowPlayingPlaybackState)playbackState API_AVAILABLE(ios(13.0)) {
    @synchronized (kNDILockToken) {
        if (playbackState != MPNowPlayingPlaybackStateStopped) {
            g_lastPlaybackState = playbackState;
        }
    }
    if (NDIShouldBlockNowPlaying()) {
        [self ndi_setPlaybackState:MPNowPlayingPlaybackStateStopped];
        return;
    }
    [self ndi_setPlaybackState:playbackState];
}

@end
