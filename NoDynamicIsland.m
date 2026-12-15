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
        toggleKey(kNFIBlockForegroundKey_FIX(), blockFg);
    }]];
