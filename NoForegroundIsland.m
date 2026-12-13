#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#ifndef NFI_VERSION
#define NFI_VERSION @"1.1.0"
#endif

static NSString *const kNFILastShownVersionKey = @"NFI_LastShownVersion";
static BOOL g_isInBackground = NO;
static NSDictionary<NSString *, id> *g_lastNowPlayingInfo = nil;
static MPNowPlayingPlaybackState g_lastPlaybackState = MPNowPlayingPlaybackStateUnknown;
static NSString *const kNFILockToken = @"NFI_Lock";

#pragma mark - 通用首次启动轻提示

static UIWindow * NFIFindKeyWindow(void) {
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

static void NFIShowFirstLaunchToastIfNeeded(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *lastVersion = [defaults stringForKey:kNFILastShownVersionKey];
    if ([lastVersion isEqualToString:NFI_VERSION]) {
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIWindow *window = NFIFindKeyWindow();
        if (!window) {
            return;
        }

        [defaults setObject:NFI_VERSION forKey:kNFILastShownVersionKey];

        UILabel *toast = [[UILabel alloc] init];
        toast.text = [NSString stringWithFormat:@"NoForegroundIsland v%@ 已启用", NFI_VERSION];
        toast.textColor = [UIColor whiteColor];
        toast.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.78];
        toast.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.layer.cornerRadius = 16;
        toast.layer.masksToBounds = YES;
        toast.alpha = 0.0;

        CGSize textSize = [toast.text sizeWithAttributes:@{NSFontAttributeName: toast.font}];
        CGFloat width = MIN(window.bounds.size.width - 48, textSize.width + 32);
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
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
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

static NSString * nfi_titleForFooterInSection(id self, SEL _cmd, UITableView *tableView, NSInteger section) {
    NSString *origTitle = nil;
    if (orig_titleForFooter) {
        origTitle = orig_titleForFooter(self, _cmd, tableView, section);
    }

    NSInteger totalSections = [tableView numberOfSections];
    if (section == totalSections - 1) {
        NSString *verText = [NSString stringWithFormat:@"NoForegroundIsland v%@", NFI_VERSION];
        if (origTitle.length > 0) {
            return [NSString stringWithFormat:@"%@\n%@", origTitle, verText];
        }
        return verText;
    }
    return origTitle;
}

static void NFIHookBilibiliSettingPage(void) {
    Class settingVCClass = NSClassFromString(@"BBPhoneSettingMainVC");
    if (!settingVCClass) {
        return;
    }

    SEL sel = @selector(tableView:titleForFooterInSection:);
    Method origMethod = class_getInstanceMethod(settingVCClass, sel);
    if (origMethod) {
        orig_titleForFooter = (NSString *(*)(id, SEL, UITableView *, NSInteger))method_getImplementation(origMethod);
        method_setImplementation(origMethod, (IMP)nfi_titleForFooterInSection);
    } else {
        class_addMethod(settingVCClass, sel, (IMP)nfi_titleForFooterInSection, "@@:@l");
    }
}

#pragma mark - 前后台状态监听

@interface NFIAppStateObserver : NSObject
@end

@implementation NFIAppStateObserver

+ (void)load {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];

    [center addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
        NFIHookBilibiliSettingPage();
        NFIShowFirstLaunchToastIfNeeded();
    }];

    [center addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
        @synchronized (kNFILockToken) {
            g_isInBackground = NO;
        }
        MPNowPlayingInfoCenter *infoCenter = [MPNowPlayingInfoCenter defaultCenter];
        infoCenter.nowPlayingInfo = nil;
        if (@available(iOS 13.0, *)) {
            infoCenter.playbackState = MPNowPlayingPlaybackStateStopped;
        }
    }];

    [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
        NSDictionary *cachedInfo = nil;
        MPNowPlayingPlaybackState cachedState = MPNowPlayingPlaybackStateUnknown;
        @synchronized (kNFILockToken) {
            g_isInBackground = YES;
            cachedInfo = g_lastNowPlayingInfo;
            cachedState = g_lastPlaybackState;
        }
        MPNowPlayingInfoCenter *infoCenter = [MPNowPlayingInfoCenter defaultCenter];
        if (cachedInfo) {
            infoCenter.nowPlayingInfo = cachedInfo;
        }
        if (@available(iOS 13.0, *) && cachedState != MPNowPlayingPlaybackStateUnknown) {
            infoCenter.playbackState = cachedState;
        }
    }];
}

@end

#pragma mark - 播控信息拦截

@implementation MPNowPlayingInfoCenter (NoForegroundIsland)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method origInfo = class_getInstanceMethod(self, @selector(setNowPlayingInfo:));
        Method swizInfo = class_getInstanceMethod(self, @selector(nfi_setNowPlayingInfo:));
        if (origInfo && swizInfo) {
            method_exchangeImplementations(origInfo, swizInfo);
        }

        if (@available(iOS 13.0, *)) {
            Method origState = class_getInstanceMethod(self, @selector(setPlaybackState:));
            Method swizState = class_getInstanceMethod(self, @selector(nfi_setPlaybackState:));
            if (origState && swizState) {
                method_exchangeImplementations(origState, swizState);
            }
        }
    });
}

- (void)nfi_setNowPlayingInfo:(NSDictionary<NSString *, id> *)nowPlayingInfo {
    BOOL inBg = NO;
    @synchronized (kNFILockToken) {
        if (nowPlayingInfo != nil) {
            g_lastNowPlayingInfo = [nowPlayingInfo copy];
        }
        inBg = g_isInBackground;
    }
    if (!inBg) {
        [self nfi_setNowPlayingInfo:nil];
        return;
    }
    [self nfi_setNowPlayingInfo:nowPlayingInfo];
}

- (void)nfi_setPlaybackState:(MPNowPlayingPlaybackState)playbackState API_AVAILABLE(ios(13.0)) {
    BOOL inBg = NO;
    @synchronized (kNFILockToken) {
        if (playbackState != MPNowPlayingPlaybackStateStopped) {
            g_lastPlaybackState = playbackState;
        }
        inBg = g_isInBackground;
    }
    if (!inBg) {
        [self nfi_setPlaybackState:MPNowPlayingPlaybackStateStopped];
        return;
    }
    [self nfi_setPlaybackState:playbackState];
}

@end