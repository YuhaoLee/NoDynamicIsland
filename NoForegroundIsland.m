#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static BOOL g_isAppActive = YES;

@interface NJNowPlayingBlocker : NSObject
@end

@implementation NJNowPlayingBlocker
+ (void)load {
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:nil
                                                  usingBlock:^(NSNotification *note) {
        g_isAppActive = YES;
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillResignActiveNotification
                                                      object:nil
                                                       queue:nil
                                                  usingBlock:^(NSNotification *note) {
        g_isAppActive = NO;
    }];
}
@end

@implementation MPNowPlayingInfoCenter (NoForegroundIsland)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method orig = class_getInstanceMethod(self, @selector(setNowPlayingInfo:));
        Method swiz = class_getInstanceMethod(self, @selector(nj_setNowPlayingInfo:));
        if (orig && swiz) {
            method_exchangeImplementations(orig, swiz);
        }
    });
}

- (void)nj_setNowPlayingInfo:(NSDictionary<NSString *, id> *)nowPlayingInfo {
    if (g_isAppActive) {
        [self nj_setNowPlayingInfo:nil];
        return;
    }
    [self nj_setNowPlayingInfo:nowPlayingInfo];
}

@end
