#import <Foundation/Foundation.h>

extern NSString *const LGPrefsChanged;

@interface LGPrefs : NSObject
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL metal;     // gercek isik kirilmasi
@property (nonatomic, assign) BOOL dock;
@property (nonatomic, assign) BOOL dockMetal;     // dock'ta isik kirilmasi
@property (nonatomic, assign) BOOL folders;
@property (nonatomic, assign) BOOL sharpText;  // bildirim/widget icerigini ekran yakalamadan haric tut (net yazi)
@property (nonatomic, assign) BOOL banners;   // bildirim, widget, Control Center
@property (nonatomic, assign) BOOL controlCenter; // deneysel
@property (nonatomic, assign) BOOL controlCenterMetal; // Control Center'de Metal kirilma (agir, varsayilan kapali)
@property (nonatomic, assign) BOOL keyMetal;      // sifre tuslarinda isik kirilmasi
@property (nonatomic, assign) float keyBlur;      // tuslarin kendi blur dairesi (0 = net cam)
@property (nonatomic, assign) BOOL debug;         // kilit ekrani view dokumu
@property (nonatomic, assign) float passcodeBlur;  // kilit ekrani sifre arka plan blur gorunurlugu
@property (nonatomic, assign) BOOL passcode;     // kilit ekrani sifre tuslari
@property (nonatomic, assign) BOOL tabBar;       // Liquid Tab: tab bar arka plani
@property (nonatomic, assign) BOOL tabLens;      // Liquid Tab: secili oge lensi
@property (nonatomic, assign) BOOL icons;         // ikonlarin arkasina cam zemin
@property (nonatomic, assign) BOOL iconMetal;     // ikonlarda isik kirilmasi (agir)
@property (nonatomic, assign) float iconStrength;  // ikon cam yogunlugu 0..1
@property (nonatomic, assign) BOOL others;    // diger blur yuzeyler (sadece hafif cam)
@property (nonatomic, assign) BOOL lite;
@property (nonatomic, assign) float refraction;
@property (nonatomic, assign) float bezel;
@property (nonatomic, assign) float dispersion;
@property (nonatomic, assign) float resolution;
@property (nonatomic, assign) float blur;
@property (nonatomic, assign) float fps;
@property (nonatomic, assign) float intensity;
@property (nonatomic, assign) float materialAlpha; // orijinal blur gorunurlugu (0 = tamamen seffaf cam)
@property (nonatomic, assign) float tint;          // cam renk yogunlugu
@property (nonatomic, assign) NSInteger tone;  // 0 otomatik, 1 acik, 2 koyu
+ (instancetype)shared;
- (void)reload;
@end
