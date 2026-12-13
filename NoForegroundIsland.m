#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static BOOL g_isInBackground = NO;
static NSDictionary<NSString *, id> *g_lastNowPlayingInfo = nil;
static MPNowPlayingPlaybackState g_lastPlaybackState = MPNowPlayingPlaybackStateUnknown;
static NSString *const kNFILockToken = @"NFI_Lock";

@interface NFIAppStateObserver : NSObject
@end

@implementation NFIAppStateObserver

+ (void)load {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];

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