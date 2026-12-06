#import "LGPrefs.h"

NSString *const LGPrefsChanged = @"LGPrefsChanged";
static NSString *const kDomain = @"com.4nn0yy.littleglass12";
static NSString *const kNotify = @"com.4nn0yy.littleglass12/prefschanged";

static id LGRead(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kDomain);
    return v ? CFBridgingRelease(v) : nil;
}
static BOOL LGBool(NSString *k, BOOL d) {
    id v = LGRead(k);
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : d;
}
static float LGFloat(NSString *k, float d) {
    id v = LGRead(k);
    return [v respondsToSelector:@selector(floatValue)] ? [v floatValue] : d;
}

static void LGPrefsCallback(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef ui) {
    [[LGPrefs shared] reload];
}

@implementation LGPrefs

+ (instancetype)shared {
    static LGPrefs *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [LGPrefs new];
        [s reload];
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        LGPrefsCallback, (__bridge CFStringRef)kNotify, NULL,
                                        CFNotificationSuspensionBehaviorCoalesce);
    });
    return s;
}

- (void)reload {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    _enabled    = LGBool(@"enabled", YES);
    _metal      = LGBool(@"metal", YES);
    _dock       = LGBool(@"dock", YES);
    _dockMetal  = LGBool(@"dockMetal", YES);
    _folders    = LGBool(@"folders", YES);
    _banners    = LGBool(@"banners", YES);
    _controlCenter = LGBool(@"controlCenter", NO);
    _sharpText = LGBool(@"sharpText", YES);
    _controlCenterMetal = LGBool(@"controlCenterMetal", NO);
    _passcode   = LGBool(@"passcode", YES);
    _passcodeBlur = LGFloat(@"passcodeBlur", 0.35f);
    _keyMetal   = LGBool(@"keyMetal", YES);
    _keyBlur    = LGFloat(@"keyBlur", 0.0f);
    _debug      = LGBool(@"debug", NO);
    _tabBar     = LGBool(@"tabBar", YES);
    _tabLens    = LGBool(@"tabLens", YES);
    _icons      = LGBool(@"icons", YES);
    _iconMetal  = LGBool(@"iconMetal", NO);
    _iconStrength = LGFloat(@"iconStrength", 0.6f);
    _others     = LGBool(@"others", YES);
    _lite       = LGBool(@"lite", YES);
    _refraction = LGFloat(@"refraction", 0.8f);
    _bezel      = LGFloat(@"bezel", 10.0f);
    _dispersion = LGFloat(@"dispersion", 0.0f);
    _resolution = LGFloat(@"resolution", 0.5f);
    _blur       = LGFloat(@"blur", 0.0f);
    _fps        = LGFloat(@"fps", 10.0f);
    _intensity  = LGFloat(@"intensity", 1.0f);
    _materialAlpha = LGFloat(@"materialAlpha", 0.0f);
    _tint       = LGFloat(@"tint", 0.08f);
    _tone       = (NSInteger)LGFloat(@"tone", 0);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:LGPrefsChanged object:nil];
    });
}

@end
