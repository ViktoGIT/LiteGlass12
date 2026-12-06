#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import "LGGlassView.h"
#import "LGMetalGlassView.h"
#import "LGEngine.h"
#import "LGPrefs.h"

typedef NS_ENUM(NSInteger, LGKind) { LGKindDock, LGKindFolder, LGKindBanner, LGKindOther };

static const void *kLGKey = &kLGKey;
static const void *kLGMetalKey = &kLGMetalKey;
static const void *kLGReqAlpha = &kLGReqAlpha;   // sistemin istedigi alpha
static const void *kLGActive = &kLGActive;       // bu materyalde cam aktif mi
static const void *kLGFactor = &kLGFactor;       // ozel alpha carpani (sifre ekrani blur'u)
static const void *kLGInCC = &kLGInCC;           // Control Center icinde mi (onbellek)
static const void *kLGHotT = &kLGHotT;           // layout dongusu korumasi: pencere baslangici
static const void *kLGHotN = &kLGHotN;           // layout dongusu korumasi: cagri sayisi

// ---- Emniyet agi: SpringBoard ana thread'i %100 CPU ile (watchdog'a kadar ~120 sn) donarsa ----
// backboardd "stacks" kayitlarinda ana thread TH_RUN, 119-134 sn kullanici CPU'su, bellek 450-680 MB:
// layout geri besleme dongusu belirtisi. Iki onlem: (1) ayni view icin kisa surede cok fazla LGAttach
// cagrisi gelirse bu turu atla, (2) ana thread 6 sn'den uzun yanit vermezse cam islemlerini 90 sn durdur.
static volatile double gKillUntil = 0;
static volatile double gBeat = 0;
static volatile BOOL gBeatPending = NO;
static inline BOOL LGKilled(void) { return CACurrentMediaTime() < gKillUntil; }

static BOOL LGHot(UIView *v) {
    double now = CACurrentMediaTime();
    NSNumber *t0 = objc_getAssociatedObject(v, kLGHotT);
    if (!t0 || now - t0.doubleValue > 0.1) {
        objc_setAssociatedObject(v, kLGHotT, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(v, kLGHotN, @1, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return NO;
    }
    int n = [objc_getAssociatedObject(v, kLGHotN) intValue] + 1;
    objc_setAssociatedObject(v, kLGHotN, @(n), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return n > 40;   // 100 ms'de 40'tan fazla: normal animasyon degil (60 fps ~ 6 cagri)
}

static void LGStartWatchdog(void) {
    static dispatch_source_t timer;
    dispatch_queue_t q = dispatch_queue_create("com.4nn0yy.littleglass12.watch", DISPATCH_QUEUE_SERIAL);
    gBeat = CACurrentMediaTime();
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(timer, ^{
        double now = CACurrentMediaTime();
        if (now - gBeat > 6.0 && now >= gKillUntil) {
            gKillUntil = now + 90.0;
            NSLog(@"[LittleGlass12] ana thread %.0f sn yanit vermiyor: cam 90 sn durduruldu", now - gBeat);
        }
        if (!gBeatPending) {
            gBeatPending = YES;
            dispatch_async(dispatch_get_main_queue(), ^{ gBeat = CACurrentMediaTime(); gBeatPending = NO; });
        }
    });
    dispatch_resume(timer);
}
static const void *kLGIconImg = &kLGIconImg;     // ikon gorselinin view'i (onbellek)
static NSHashTable *gHosts;

#pragma mark - Yardimcilar

static CGFloat LGRadius(UIView *v) {
    CGFloat r = v.layer.cornerRadius;
    if (r < 1) {
        for (NSString *k in @[@"cornerRadius", @"continuousCornerRadius"]) {
            if ([v respondsToSelector:NSSelectorFromString(k)]) {
                @try {
                    id n = [v valueForKey:k];
                    if ([n isKindOfClass:[NSNumber class]] && [n doubleValue] > r) r = [n doubleValue];
                } @catch (__unused NSException *e) {}
            }
        }
    }
    return r;
}

static BOOL LGParentIsGlassHost(UIView *v) {
    static NSArray *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[@"MTMaterialView", @"SBWallpaperEffectView",
                  @"SBFolderBackgroundView", @"SBFolderIconBackgroundView"];
    });
    UIView *p = v.superview;
    for (int i = 0; p && i < 3; i++, p = p.superview) {
        if ([names containsObject:NSStringFromClass([p class])]) return YES;
    }
    return NO;
}


// Control Center icindeki view mi?  (Sinif adi onbellekli; SADECE "evet" sonucu onbelleklenir.
// Eski surum "hayir"i de kalici onbellekliyordu: view CC hiyerarsisine tam baglanmadan once
// bakilirsa yanlis "hayir" kalici oluyor ve CC'de bazen cam acik bazen kapali kaliyordu.)
static BOOL LGClassIsCC(Class c) {
    // Class isaretcisine gore onbellek (her layout'ta string olusturma maliyeti yok). 1 = hayir, 2 = evet
    static CFMutableDictionaryRef cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = CFDictionaryCreateMutable(NULL, 0, NULL, NULL); });
    const void *key = (__bridge const void *)c;
    const void *hit = CFDictionaryGetValue(cache, key);
    if (hit) return hit == (const void *)2;
    NSString *n = NSStringFromClass(c);
    BOOL yes = [n hasPrefix:@"CCUI"] || [n hasPrefix:@"SBControlCenter"] ||
               [n rangeOfString:@"ControlCenter"].location != NSNotFound;
    CFDictionarySetValue(cache, key, yes ? (const void *)2 : (const void *)1);
    return yes;
}

static BOOL LGInControlCenter(UIView *host) {
    NSNumber *c = objc_getAssociatedObject(host, kLGInCC);
    if (c && c.boolValue) return YES;
    if (!host.window) return NO;   // henuz hiyerarside degil: sonra tekrar bak (onbellekleme)
    BOOL found = NO;
    // View zinciri: pencereye kadar (sabit 12 sinir yok)
    int hop = 0;
    for (UIView *p = host; p && hop < 60; p = p.superview, hop++) {
        if (LGClassIsCC([p class])) { found = YES; break; }
    }
    // View controller / responder zinciri
    if (!found) {
        hop = 0;
        for (UIResponder *r = host; r && hop < 60; r = [r nextResponder], hop++) {
            if (LGClassIsCC([r class])) { found = YES; break; }
        }
    }
    if (found) objc_setAssociatedObject(host, kLGInCC, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return found;
}

static BOOL LGKindEnabled(LGKind k) {
    LGPrefs *P = [LGPrefs shared];
    switch (k) {
        case LGKindDock: return P.dock;
        case LGKindFolder: return P.folders;
        case LGKindBanner: return P.banners;
        default: return P.others;
    }
}

// Materyalin alpha'sini sistemden bagimsiz tut: cam aktifken carpan uygula
static BOOL gBypass = NO;   // kendi atamalarimizda carpani tekrar uygulama
static CGFloat LGAdjustAlpha(UIView *v, CGFloat a) {
    if (gBypass) return a;
    objc_setAssociatedObject(v, kLGReqAlpha, @(a), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (LGKilled()) return a;
    if ([objc_getAssociatedObject(v, kLGActive) boolValue]) {
        NSNumber *f = objc_getAssociatedObject(v, kLGFactor);
        return a * (f ? f.doubleValue : [LGPrefs shared].materialAlpha);
    }
    return a;
}

static void LGSetActive(UIView *host, BOOL on) {
    NSNumber *req = objc_getAssociatedObject(host, kLGReqAlpha);
    if (!req) {
        req = @(host.alpha);
        objc_setAssociatedObject(host, kLGReqAlpha, req, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    objc_setAssociatedObject(host, kLGActive, @(on), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat want = on ? req.doubleValue * [LGPrefs shared].materialAlpha : req.doubleValue;
    if (fabs(host.alpha - want) > 0.001) host.alpha = req.doubleValue;   // setAlpha hook'u carpani uygular
}

static void LGHideAll(UIView *host, BOOL sibling) {
    UIView *o = objc_getAssociatedObject(host, kLGKey);
    UIView *m = objc_getAssociatedObject(host, kLGMetalKey);
    if (o) o.hidden = YES;
    if (m) m.hidden = YES;
    if (sibling && [objc_getAssociatedObject(host, kLGActive) boolValue]) LGSetActive(host, NO);
}

// Cam view'ini dogru yere koy: kardes ise materyalin hemen ustune, degilse contentView'in en altina
static void LGPlace(UIView *v, UIView *container, UIView *host, BOOL sibling) {
    if (sibling) {
        NSArray *subs = container.subviews;
        NSUInteger hi = [subs indexOfObject:host];
        BOOL ok = (v.superview == container && hi != NSNotFound && hi + 1 < subs.count && subs[hi + 1] == v);
        if (!ok) [container insertSubview:v aboveSubview:host];
    } else if (v.superview != container) {
        [container insertSubview:v atIndex:0];
    }
}


#pragma mark - Kilit ekrani sifre arka plan blur'u

static NSHashTable *gHugeHosts;       // tam ekran blur yuzeyleri
static __weak UIView *gLastKey;       // en son gorulen sifre tusu
static BOOL gPasscodeUp = NO;
static NSTimer *gPCTimer;

static void LGSetFactor(UIView *host, BOOL on, CGFloat factor) {
    NSNumber *req = objc_getAssociatedObject(host, kLGReqAlpha);
    if (!req) {
        req = @(host.alpha);
        objc_setAssociatedObject(host, kLGReqAlpha, req, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    objc_setAssociatedObject(host, kLGActive, @(on), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(host, kLGFactor, on ? @(factor) : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat want = on ? req.doubleValue * factor : req.doubleValue;
    if (fabs(host.alpha - want) > 0.001) {
        gBypass = YES;          // carpani kendimiz uyguluyoruz, setAlpha kancasi tekrar carpmasin
        host.alpha = want;
        gBypass = NO;
    }
}

static BOOL LGIsHuge(UIView *v) {
    CGSize s = v.bounds.size, scr = [UIScreen mainScreen].bounds.size;
    return (s.width >= scr.width - 1 && s.height >= scr.height * 0.5);
}

static void LGRegisterHuge(UIView *host) {
    if (!gHugeHosts) gHugeHosts = [NSHashTable weakObjectsHashTable];
    if (![gHugeHosts containsObject:host]) [gHugeHosts addObject:host];
}

// Sinif adina bakmadan, tum pencerelerde blur gibi gorunen buyuk view'lari bul
static void LGSweep(UIView *v, int depth) {
    if (depth > 14) return;
    CGSize s = v.bounds.size, scr = [UIScreen mainScreen].bounds.size;
    BOOL big = (s.width * s.height >= scr.width * scr.height * 0.45);
    if (big) {
        NSString *cn = NSStringFromClass([v class]);
        BOOL match = ([cn rangeOfString:@"Blur" options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                     ([cn rangeOfString:@"Backdrop" options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                     ([cn rangeOfString:@"Material" options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                     ([cn rangeOfString:@"EffectView" options:NSCaseInsensitiveSearch].location != NSNotFound);
        if (match) LGRegisterHuge(v);
    }
    for (UIView *sub in v.subviews) LGSweep(sub, depth + 1);
}

static void LGApplyPasscodeBlur(void) {
    LGPrefs *P = [LGPrefs shared];
    BOOL on = gPasscodeUp && P.enabled && P.passcode && P.passcodeBlur < 0.999f;
    if (gPasscodeUp) {
        for (UIWindow *w in [UIApplication sharedApplication].windows) LGSweep(w, 0);
    }
    UIView *key = gLastKey;
    for (UIView *h in gHugeHosts.allObjects) {
        BOOL skip = (key && [key isDescendantOfView:h]);   // tuslari icinde tasiyan view'a dokunma
        LGSetFactor(h, on && !skip, P.passcodeBlur);
    }
}

// --- Hata ayiklama: kilit ekrani view agacini dosyaya yaz
static void LGDumpView(UIView *v, int depth, NSMutableString *out) {
    if (out.length > 250000 || depth > 20) return;
    for (UIView *sv in v.subviews) {
        [out appendFormat:@"%*s%@ frame=%@ a=%.2f hid=%d layer=%@\n", depth * 2, "",
            NSStringFromClass([sv class]), NSStringFromCGRect(sv.frame), sv.alpha, sv.hidden,
            NSStringFromClass([sv.layer class])];
        LGDumpView(sv, depth + 1, out);
    }
}
static void LGDumpHierarchy(void) {
    NSMutableString *out = [NSMutableString stringWithFormat:@"LittleGlass12 debug %@\n", [NSDate date]];
    [out appendString:[[LGEngine shared] debugSummary]];
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        [out appendFormat:@"WINDOW %@ level=%.0f frame=%@ hid=%d a=%.2f\n", NSStringFromClass([w class]),
            w.windowLevel, NSStringFromCGRect(w.frame), w.hidden, w.alpha];
        LGDumpView(w, 1, out);
    }
    [out writeToFile:@"/var/mobile/Documents/LittleGlass12-debug.txt" atomically:YES
            encoding:NSUTF8StringEncoding error:nil];
}

static void LGPasscodeSet(BOOL up) {
    if (gPasscodeUp == up) return;
    gPasscodeUp = up;
    [gPCTimer invalidate];
    gPCTimer = nil;
    if (up) {
        // sistem alpha'yi geri alirsa diye duzenli olarak yeniden uygula
        gPCTimer = [NSTimer scheduledTimerWithTimeInterval:0.4 repeats:YES block:^(NSTimer *t) {
            LGApplyPasscodeBlur();
        }];
        if ([LGPrefs shared].debug) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ LGDumpHierarchy(); });
        }
    }
    LGApplyPasscodeBlur();
}

static const void *kLGExcl = &kLGExcl;
// Cam yuzeyin ustundeki icerik (yazi vb.) ekran yakalamaya girerse, cam icinde dusuk cozunurluklu ve
// gecikmeli bir kopyasi gorunur: yazi bulanik/hayalet gibi olur. Bildirim/widget kapsayicisini yakalamadan
// haric tut (ekranda normal gorunur; sadece yakalama/ekran goruntusunde yok sayilir).
static void LGExcludeFromCapture(UIView *sv) {
    if (!sv || [sv isKindOfClass:[UIWindow class]]) return;
    if ([objc_getAssociatedObject(sv, kLGExcl) boolValue]) return;
    CGSize ss = sv.bounds.size, scr = [UIScreen mainScreen].bounds.size;
    if (ss.width < 24 || ss.height < 24) return;                          // henuz yerlesmemis: sonra tekrar dene
    if (ss.width * ss.height > scr.width * scr.height * 0.35) return;     // buyuk kapsayicilara dokunma
    @try { [sv.layer setValue:@(0x12) forKey:@"disableUpdateMask"]; } @catch (__unused NSException *e) {}
    objc_setAssociatedObject(sv, kLGExcl, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static CGFloat gRadiusOverride = -1;   // yuzen dock: arka plan view'i yaricap bildirmez, platter'dan alinir

static void LGAttach(UIView *host, UIView *content, LGKind kind) {
    if (LGKilled() || LGHot(host)) return;
    LGPrefs *P = [LGPrefs shared];
    BOOL sibling = (kind != LGKindOther);
    CGSize s = host.bounds.size;
    CGSize scr = [UIScreen mainScreen].bounds.size;
    BOOL tiny = (s.width < 24 || s.height < 24);
    BOOL huge = (s.width >= scr.width - 1 && s.height >= scr.height * 0.5);

    if (huge) LGRegisterHuge(host);
    BOOL inCC = LGInControlCenter(host);
    BOOL ccOff = (!P.controlCenter && inCC);
    if (!P.enabled || !LGKindEnabled(kind) || tiny || huge || ccOff || (sibling && !host.superview)) {
        LGHideAll(host, sibling);
        return;
    }
    if (!gHosts) gHosts = [NSHashTable weakObjectsHashTable];
    [gHosts addObject:host];

    UIView *container = sibling ? host.superview : content;
    if (kind == LGKindBanner && !inCC && sibling && P.sharpText) LGExcludeFromCapture(host.superview);
    CGRect fr = sibling ? host.frame : container.bounds;
    CGFloat r = LGRadius(host);
    if (gRadiusOverride >= 0) r = gRadiusOverride;
    BOOL flat = (r < 1);
    // Gercek isik kirilmasi koseleri yuvarlak yuzeylerde (dock tam genislik: hafif cam)
    BOOL dockMetal = (kind == LGKindDock && P.dockMetal);
    BOOL useMetal = P.metal && (!flat || dockMetal) && kind != LGKindOther && [LGEngine shared].available;
    // Control Center onlarca kucuk modul tasir: her biri ayri CAMetalLayer olursa SpringBoard bogulur.
    // CC'de varsayilan hafif cam (CALayer); Metal sadece ayrica acilirsa.
    if (inCC && !P.controlCenterMetal) useMetal = NO;

    // Orijinal materyali gizle / seyrelt (sadece arka plan gorevi goren yuzeylerde)
    if (sibling) LGSetActive(host, YES);

    LGGlassView *g = objc_getAssociatedObject(host, kLGKey);
    if (!g) {
        g = [[LGGlassView alloc] initWithFrame:fr];
        objc_setAssociatedObject(host, kLGKey, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    LGPlace(g, container, host, sibling);
    g.hidden = NO;
    g.flat = flat;
    g.cornerRadius = r;
    g.intensity = P.intensity;
    // Metal henuz cizilmediyse bile bos delik kalmasin: altta her zaman hafif cam zemin var
    g.fill = sibling ? [UIColor colorWithWhite:(P.tone == 2 ? 0.0 : 1.0)
                                         alpha:(useMetal ? 0.06 : P.tint * 0.8)] : nil;
    if (!CGRectEqualToRect(g.frame, fr)) g.frame = fr;

    LGMetalGlassView *m = objc_getAssociatedObject(host, kLGMetalKey);
    if (useMetal) {
        if (!m) {
            m = [[LGMetalGlassView alloc] initWithFrame:fr];
            objc_setAssociatedObject(host, kLGMetalKey, m, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        LGPlace(m, container, g, sibling);   // cam zeminin hemen ustune
        m.hidden = NO;
        m.cornerRadius = r;
        m.strength = (kind == LGKindDock) ? 1.6 : 1.0;   // dock: daha belirgin kirilma
        m.homeSurface = (kind == LGKindDock || kind == LGKindFolder);
        if (!CGRectEqualToRect(m.frame, fr)) m.frame = fr;
    } else if (m) {
        m.hidden = YES;
    }
}

#pragma mark - Ikon arkasi cam

static void LGHideIcon(UIView *iv) {
    UIView *o = objc_getAssociatedObject(iv, kLGKey);
    UIView *m = objc_getAssociatedObject(iv, kLGMetalKey);
    if (o) o.hidden = YES;
    if (m) m.hidden = YES;
}

static UIView *LGIconImageView(UIView *iv) {
    for (NSString *k in @[@"_iconImageView", @"iconImageView"]) {
        @try {
            id v = [iv valueForKey:k];
            if ([v isKindOfClass:[UIView class]]) return v;
        } @catch (__unused NSException *e) {}
    }
    return nil;
}

// Cam view'ini ikon gorselinin hemen ALTINA koy
static void LGPlaceBelow(UIView *v, UIView *container, UIView *img) {
    NSArray *subs = container.subviews;
    NSUInteger hi = [subs indexOfObject:img];
    BOOL ok = (v.superview == container && hi != NSNotFound && hi >= 1 && subs[hi - 1] == v);
    if (!ok) [container insertSubview:v belowSubview:img];
}

static void LGAttachIcon(UIView *iv) {
    LGPrefs *P = [LGPrefs shared];
    BOOL wantTile = P.icons;                                                    // cam zemin
    BOOL wantMetal = P.metal && P.iconMetal && [LGEngine shared].available;     // isik kirilmasi
    if (!P.enabled || (!wantTile && !wantMetal)) { LGHideIcon(iv); return; }
    Class folderCls = NSClassFromString(@"SBFolderIconView");
    if (folderCls && [iv isKindOfClass:folderCls]) { LGHideIcon(iv); return; }   // klasorun kendi camı var

    UIView *img = objc_getAssociatedObject(iv, kLGIconImg);
    if (!img || img.superview != iv) {
        img = LGIconImageView(iv);
        objc_setAssociatedObject(iv, kLGIconImg, img, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!img || img.superview != iv || img.bounds.size.width < 20) { LGHideIcon(iv); return; }
    if (!gHosts) gHosts = [NSHashTable weakObjectsHashTable];
    [gHosts addObject:iv];

    CGRect fr = img.frame;
    CGFloat r = MIN(fr.size.width, fr.size.height) * 0.2237;   // iOS ikon kose yaricapi

    // Siralama (alttan uste): Metal kirilma, cam zemin, ikon gorseli
    LGGlassView *g = objc_getAssociatedObject(iv, kLGKey);
    if (wantTile) {
        if (!g) {
            g = [[LGGlassView alloc] initWithFrame:fr];
            objc_setAssociatedObject(iv, kLGKey, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        LGPlaceBelow(g, iv, img);
        g.hidden = NO;
        g.flat = NO;
        g.cornerRadius = r;
        g.intensity = P.intensity * (0.8 + P.iconStrength);
        // Yogunluk kaydiricisi: zemin rengi ve kenarlik; Metal de aciksa zemin biraz azalir
        CGFloat a = (wantMetal ? 0.5 : 1.0) * (0.06 + 0.30 * P.iconStrength);
        g.fill = [UIColor colorWithWhite:(P.tone == 2 ? 0.0 : 1.0) alpha:a];
        if (!CGRectEqualToRect(g.frame, fr)) g.frame = fr;
    } else if (g) {
        g.hidden = YES;
    }

    LGMetalGlassView *m = objc_getAssociatedObject(iv, kLGMetalKey);
    if (wantMetal) {
        if (!m) {
            m = [[LGMetalGlassView alloc] initWithFrame:fr];
            objc_setAssociatedObject(iv, kLGMetalKey, m, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        LGPlaceBelow(m, iv, (wantTile && g) ? g : img);
        m.hidden = NO;
        m.cornerRadius = r;
        m.strength = 2.2;   // kucuk ikonlarda kirilma daha belirgin
        m.homeSurface = YES;
        if (!CGRectEqualToRect(m.frame, fr)) m.frame = fr;
    } else if (m) {
        m.hidden = YES;
    }
}


#pragma mark - Liquid Tab entegrasyonu (uygulamalar)

// Liquid Tab (PucPucPuc) tab bar'in blur'unu LittleGlass 12 camiyla degistir.
// Liquid Tab'in dosyalarina dokunmaz, sadece calisirken view'larini kullanir.
static void LGAttachTab(UIView *host, BOOL isBar) {
    LGPrefs *P = [LGPrefs shared];
    UIView *blur = nil;
    @try {
        id b = [host valueForKey:@"blur"];
        if ([b isKindOfClass:[UIView class]]) blur = b;
    } @catch (__unused NSException *e) {}

    LGGlassView *g = objc_getAssociatedObject(host, kLGKey);
    LGMetalGlassView *m = objc_getAssociatedObject(host, kLGMetalKey);
    CGRect fr = host.bounds;
    BOOL on = blur && P.enabled && (isBar ? P.tabBar : P.tabLens) && fr.size.width > 8 && fr.size.height > 8;

    if (!on) {
        if (blur && [objc_getAssociatedObject(host, kLGActive) boolValue]) blur.hidden = NO;   // orijinali geri getir
        objc_setAssociatedObject(host, kLGActive, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (g) g.hidden = YES;
        if (m) m.hidden = YES;
        return;
    }
    objc_setAssociatedObject(host, kLGActive, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!gHosts) gHosts = [NSHashTable weakObjectsHashTable];
    [gHosts addObject:host];

    blur.hidden = YES;   // eski blur gizli
    CGFloat r = host.layer.cornerRadius;
    if (r < 1) r = blur.layer.cornerRadius;
    if (r < 1) r = MIN(fr.size.width, fr.size.height) / 2.0;
    BOOL useMetal = P.metal && [LGEngine shared].available;
    UIView *anchor = (blur.superview == host) ? blur : nil;

    if (!g) {
        g = [[LGGlassView alloc] initWithFrame:fr];
        objc_setAssociatedObject(host, kLGKey, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (anchor) LGPlace(g, host, anchor, YES);
    else if (g.superview != host) [host insertSubview:g atIndex:0];
    g.hidden = NO;
    g.flat = NO;
    g.cornerRadius = r;
    g.intensity = P.intensity;
    g.fill = [UIColor colorWithWhite:(P.tone == 2 ? 0.0 : 1.0) alpha:(useMetal ? 0.06 : MAX(P.tint, 0.10))];
    if (!CGRectEqualToRect(g.frame, fr)) g.frame = fr;

    if (useMetal) {
        if (!m) {
            m = [[LGMetalGlassView alloc] initWithFrame:fr];
            objc_setAssociatedObject(host, kLGMetalKey, m, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (g.superview == host) LGPlace(m, host, g, YES);
        m.hidden = NO;
        m.cornerRadius = r;
        m.strength = isBar ? 1.2 : 2.0;   // lens daha belirgin kirilir
        m.homeSurface = NO;
        if (!CGRectEqualToRect(m.frame, fr)) m.frame = fr;
    } else if (m) {
        m.hidden = YES;
    }
}


#pragma mark - Kilit ekrani sifre tuslari

static const void *kLGPressKey = &kLGPressKey;   // basma vurgusu view'i

static UIView *LGFindCircle(UIView *btn) {
    @try {
        id c = [btn valueForKey:@"_circleView"];
        if ([c isKindOfClass:[UIView class]]) return c;
    } @catch (__unused NSException *e) {}
    return nil;
}

// Tusun kendi blur dairesi: "Keypad button blur" ayari (0 = net cam)
static void LGKeyCircle(UIView *btn) {
    LGPrefs *P = [LGPrefs shared];
    UIView *circle = LGFindCircle(btn);
    if (!circle) return;
    BOOL on = P.enabled && P.passcode && P.keyBlur < 0.999f;
    LGSetFactor(circle, on, P.keyBlur);
}

// Daire gizlenince basma geri bildirimi kaybolmasin: cam uzerinde kendi vurgumuz
static void LGKeyPress(UIView *btn, BOOL down) {
    UIView *pv = objc_getAssociatedObject(btn, kLGPressKey);
    if (pv) [UIView animateWithDuration:0.12 animations:^{ pv.alpha = down ? 1.0 : 0.0; }];
    LGKeyCircle(btn);
}

static void LGKeyWindowChanged(UIView *btn) {
    // Tus gorunurken/gizlenirken takili kalmis basma vurgusunu sifirla (debug dokumunde "3" tusunda alpha 1 takiliydi)
    UIView *pvStuck = objc_getAssociatedObject(btn, kLGPressKey);
    if (pvStuck) { [pvStuck.layer removeAllAnimations]; pvStuck.alpha = 0; }
    if (btn.window) { gLastKey = btn; LGPasscodeSet(YES); }
    else LGPasscodeSet(NO);
}

static void LGAttachKey(UIView *btn);
// Bir kapsayicinin icindeki tum sifre tuslarina cam ekle (alt siniflar dahil)
static void LGAttachKeysIn(UIView *c, int depth) {
    Class bc = NSClassFromString(@"TPNumberPadButton");
    Class sc = NSClassFromString(@"SBUIPasscodeNumberPadButton");
    for (UIView *v in c.subviews) {
        if ((bc && [v isKindOfClass:bc]) || (sc && [v isKindOfClass:sc])) LGAttachKey(v);
        else if (depth > 0) LGAttachKeysIn(v, depth - 1);
    }
}

static void LGAttachKey(UIView *btn) {
    if (LGKilled() || LGHot(btn)) return;
    LGPrefs *P = [LGPrefs shared];
    if (btn.window) gLastKey = btn;
    LGGlassView *g = objc_getAssociatedObject(btn, kLGKey);
    LGMetalGlassView *m = objc_getAssociatedObject(btn, kLGMetalKey);
    UIView *pv = objc_getAssociatedObject(btn, kLGPressKey);
    CGSize s = btn.bounds.size;

    LGKeyCircle(btn);
    if (!P.enabled || !P.passcode || s.width < 24 || s.height < 24) {
        if (g) g.hidden = YES;
        if (m) m.hidden = YES;
        if (pv) pv.hidden = YES;
        return;
    }
    if (!gHosts) gHosts = [NSHashTable weakObjectsHashTable];
    [gHosts addObject:btn];

    CGRect fr;
    UIView *circle = LGFindCircle(btn);
    if (circle && circle.superview == btn && circle.bounds.size.width > 24) {
        fr = circle.frame;
    } else {
        CGFloat d = MIN(s.width, s.height);
        fr = CGRectMake((s.width - d) / 2.0, (s.height - d) / 2.0, d, d);
    }
    CGFloat r = MIN(fr.size.width, fr.size.height) / 2.0;   // tam daire
    BOOL useMetal = P.metal && P.keyMetal && [LGEngine shared].available;

    if (!g) {
        g = [[LGGlassView alloc] initWithFrame:fr];
        objc_setAssociatedObject(btn, kLGKey, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Stok blur dairesi camin ustunde kalip camin gorunmesini engellemesin:
    // "Keypad button blur" ~0 iken cam, dairenin hemen ustune yerlesir.
    if (circle && circle.superview == btn && P.keyBlur < 0.05f) {
        LGPlace(g, btn, circle, YES);
    } else if (btn.subviews.firstObject != g) {
        [btn insertSubview:g atIndex:0];
    }
    g.hidden = NO;
    g.flat = NO;
    g.cornerRadius = r;
    g.intensity = P.intensity;
    g.fill = [UIColor colorWithWhite:(P.tone == 2 ? 0.0 : 1.0) alpha:(useMetal ? 0.04 : 0.10)];
    if (!CGRectEqualToRect(g.frame, fr)) g.frame = fr;

    if (useMetal) {
        if (!m) {
            m = [[LGMetalGlassView alloc] initWithFrame:fr];
            objc_setAssociatedObject(btn, kLGMetalKey, m, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        LGPlace(m, btn, g, YES);
        m.hidden = NO;
        m.cornerRadius = r;
        m.strength = 1.8;
        m.adaptEdge = YES;
        m.homeSurface = NO;   // kilit ekraninda uygulama on planda sayilsa da ciz
        if (!CGRectEqualToRect(m.frame, fr)) m.frame = fr;
    } else if (m) {
        m.hidden = YES;
    }

    // Basma vurgusu: camin ustunde (daire gizliyken de geri bildirim olsun)
    if (!pv) {
        pv = [UIView new];
        pv.userInteractionEnabled = NO;
        pv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.28];
        pv.layer.masksToBounds = YES;
        pv.alpha = 0;
        objc_setAssociatedObject(btn, kLGPressKey, pv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *anchor = (useMetal && m.superview == btn) ? (UIView *)m : (UIView *)g;
    LGPlace(pv, btn, anchor, YES);
    pv.hidden = NO;
    // Basma vurgusu takili kalmasin (parmak kalkmis ama alpha 1 kaldiysa sifirla)
    BOOL held = [btn isKindOfClass:[UIControl class]] && ((UIControl *)btn).highlighted;
    if (!held && pv.alpha > 0.01 && pv.layer.animationKeys.count == 0) pv.alpha = 0;
    pv.layer.cornerRadius = r;
    if (!CGRectEqualToRect(pv.frame, fr)) pv.frame = fr;
}

#pragma mark - Hook'lar

// Bildirimler, widget'lar, Control Center, kilit ekrani
%group MT
%hook MTMaterialView
- (void)layoutSubviews {
    %orig;
    LGAttach((UIView *)self, (UIView *)self, LGKindBanner);
}
- (void)setAlpha:(CGFloat)a {
    %orig(LGAdjustAlpha((UIView *)self, a));
}
%end
%end

// Dock arka plani mi? Dogrudan SBDockView cocugu olmayabilir (iPad): ust zincirde "Dock" gecen sinif ara
static BOOL LGUnderDock(UIView *v) {
    if (v.bounds.size.width < 200) return NO;   // dock arka plani genis bir yuzeydir (klasor ikonlari degil)
    Class dc = NSClassFromString(@"SBDockView");
    int n = 0;
    for (UIView *p = v.superview; p && n < 6; p = p.superview, n++) {
        if (dc && [p isKindOfClass:dc]) return YES;
        if ([NSStringFromClass([p class]) rangeOfString:@"Dock"].location != NSNotFound) return YES;
    }
    return NO;
}

// Dock ve diger wallpaper blur yuzeyleri
%group WP
%hook SBWallpaperEffectView
- (void)layoutSubviews {
    %orig;
    UIView *v = (UIView *)self;
    BOOL inDock = LGUnderDock(v);
    LGAttach(v, v, inDock ? LGKindDock : LGKindOther);
}
- (void)setAlpha:(CGFloat)a {
    %orig(LGAdjustAlpha((UIView *)self, a));
}
%end
%end

// Acik klasor
%group FB
%hook SBFolderBackgroundView
- (void)layoutSubviews {
    %orig;
    LGAttach((UIView *)self, (UIView *)self, LGKindFolder);
}
- (void)setAlpha:(CGFloat)a {
    %orig(LGAdjustAlpha((UIView *)self, a));
}
%end
%end

// Klasor ikonu
%group FI
%hook SBFolderIconBackgroundView
- (void)layoutSubviews {
    %orig;
    LGAttach((UIView *)self, (UIView *)self, LGKindFolder);
}
- (void)setAlpha:(CGFloat)a {
    %orig(LGAdjustAlpha((UIView *)self, a));
}
%end
%end

// Diger tum blur'lar: orijinal kalir, ustune hafif cam
%group VE
%hook UIVisualEffectView
- (void)layoutSubviews {
    %orig;
    if (![self.effect isKindOfClass:[UIBlurEffect class]]) return;
    if (LGParentIsGlassHost((UIView *)self)) return;
    LGAttach((UIView *)self, self.contentView, LGKindOther);
}
- (void)setAlpha:(CGFloat)a {
    %orig(LGAdjustAlpha((UIView *)self, a));
}
%end
%end


// Ana ekran ikonlari: ikon gorselinin arkasina cam zemin
%group IC
%hook SBIconView
- (void)layoutSubviews {
    %orig;
    LGAttachIcon((UIView *)self);
}
%end
%end


// Liquid Tab: tab bar arka plani ve secili oge lensi
%group TB
%hook W12TabBack_tab
- (void)layoutSubviews {
    %orig;
    LGAttachTab((UIView *)self, YES);
}
- (void)applyTint {
    %orig;
    LGAttachTab((UIView *)self, YES);
}
%end
%hook W12TabLens_tab
- (void)layoutSubviews {
    %orig;
    LGAttachTab((UIView *)self, NO);
}
%end
%end

static BOOL gTabInited = NO;
static void LGInitTab(void) {
    if (gTabInited) return;
    if (!objc_getClass("W12TabBack_tab")) return;
    gTabInited = YES;
    %init(TB);
}

// Liquid Tab'in dylib'i bizden sonra yuklenebilir; yuklenince baglan
static void LGImageAdded(const struct mach_header *mh, intptr_t slide) {
    Dl_info info;
    if (dladdr(mh, &info) && info.dli_fname && strcasestr(info.dli_fname, "liquidtab")) {
        dispatch_async(dispatch_get_main_queue(), ^{ LGInitTab(); });
    }
}


// Kilit ekrani sifre tuslari: tus siniflari + alt siniflari + tus takimi kapsayicilari
%group PC1
%hook TPNumberPadButton
- (void)layoutSubviews { %orig; LGAttachKey((UIView *)self); }
- (void)didMoveToWindow { %orig; LGKeyWindowChanged((UIView *)self); }
- (void)setHighlighted:(BOOL)h { %orig; LGKeyPress((UIView *)self, h); }
%end
%end

%group PC2
%hook SBUIPasscodeNumberPadButton
- (void)layoutSubviews { %orig; LGAttachKey((UIView *)self); }
- (void)didMoveToWindow { %orig; LGKeyWindowChanged((UIView *)self); }
- (void)setHighlighted:(BOOL)h { %orig; LGKeyPress((UIView *)self, h); }
%end
%end

%group PC3
%hook TPNumberPadLightStyleButton
- (void)layoutSubviews { %orig; LGAttachKey((UIView *)self); }
- (void)didMoveToWindow { %orig; LGKeyWindowChanged((UIView *)self); }
- (void)setHighlighted:(BOOL)h { %orig; LGKeyPress((UIView *)self, h); }
%end
%end

%group PC4
%hook TPNumberPadDarkStyleButton
- (void)layoutSubviews { %orig; LGAttachKey((UIView *)self); }
- (void)didMoveToWindow { %orig; LGKeyWindowChanged((UIView *)self); }
- (void)setHighlighted:(BOOL)h { %orig; LGKeyPress((UIView *)self, h); }
%end
%end

%group PN1
%hook TPNumberPad
- (void)layoutSubviews { %orig; LGAttachKeysIn((UIView *)self, 2); }
%end
%end

%group PN2
%hook SBUIPasscodeLockNumberPad
- (void)layoutSubviews { %orig; LGAttachKeysIn((UIView *)self, 2); }
%end
%end

// _UIBackdropView: tam ekransa yakin blur'lar icin (sifre arka plani olabilir)
// Dokunma olunca ekran yakalamayi hizlandir (durgunken seyrek yakalama icin)
%group TCH
%hook UIWindow
- (void)sendEvent:(UIEvent *)e {
    %orig;
    if (e.type == UIEventTypeTouches) [[LGEngine shared] noteActivity];
}
%end
%end

%group BD
%hook _UIBackdropView
- (void)layoutSubviews {
    %orig;
    UIView *v = (UIView *)self;
    if (LGIsHuge(v)) LGRegisterHuge(v);
}
- (void)setAlpha:(CGFloat)a {
    %orig(LGAdjustAlpha((UIView *)self, a));
}
%end
%end

// iPad (iOS 11/12) yuzen dock: SBFloatingDockView > SBFloatingDockPlatterView.
// Arka plani platter'in "_backgroundView" ozelligidir (_UIBackdropView), SBWallpaperEffectView degil.
static void LGAttachPlatter(UIView *platter) {
    UIView *bg = nil;
    @try { id b = [platter valueForKey:@"_backgroundView"]; if ([b isKindOfClass:[UIView class]]) bg = b; } @catch (__unused NSException *e) {}
    if (!bg || !bg.superview) return;
    CGFloat maxR = 0;
    @try { id n = [platter valueForKey:@"maximumContinuousCornerRadius"]; if ([n isKindOfClass:[NSNumber class]]) maxR = [n doubleValue]; } @catch (__unused NSException *e) {}
    CGSize s = bg.bounds.size;
    CGFloat r = MIN(maxR > 0 ? maxR : 30.0, MIN(s.width, s.height) / 2.0);
    gRadiusOverride = r;
    LGAttach(bg, bg, LGKindDock);
    gRadiusOverride = -1;
    LGMetalGlassView *m = objc_getAssociatedObject(bg, kLGMetalKey);
    if (m) m.homeSurface = NO;   // uygulamalarin ustunde acilan dock'ta da ciz
}

%group FD
%hook SBFloatingDockPlatterView
- (void)layoutSubviews {
    %orig;
    LGAttachPlatter((UIView *)self);
}
%end
%end

static BOOL gFD = NO;
static BOOL gPC[8];
static void LGInitPasscode(void) {
    if (!gFD && objc_getClass("SBFloatingDockPlatterView")) { gFD = YES; %init(FD); }
    if (!gPC[1] && objc_getClass("TPNumberPadButton")) { gPC[1] = YES; %init(PC1); }
    if (!gPC[2] && objc_getClass("SBUIPasscodeNumberPadButton")) { gPC[2] = YES; %init(PC2); }
    if (!gPC[3] && objc_getClass("TPNumberPadLightStyleButton")) { gPC[3] = YES; %init(PC3); }
    if (!gPC[4] && objc_getClass("TPNumberPadDarkStyleButton")) { gPC[4] = YES; %init(PC4); }
    if (!gPC[5] && objc_getClass("TPNumberPad")) { gPC[5] = YES; %init(PN1); }
    if (!gPC[6] && objc_getClass("SBUIPasscodeLockNumberPad")) { gPC[6] = YES; %init(PN2); }
    if (!gPC[7] && objc_getClass("_UIBackdropView")) { gPC[7] = YES; %init(BD); }
}

// Bu sinifli framework'ler gec yuklenebilir; yuklenince baglan
static void LGImageAddedSB(const struct mach_header *mh, intptr_t slide) {
    Dl_info info;
    if (dladdr(mh, &info) && info.dli_fname &&
        (strcasestr(info.dli_fname, "TelephonyUI") || strcasestr(info.dli_fname, "SpringBoardUIServices"))) {
        dispatch_async(dispatch_get_main_queue(), ^{ LGInitPasscode(); });
    }
}

%ctor {
    @autoreleasepool {
        BOOL isSB = [[[NSBundle mainBundle] bundleIdentifier] isEqualToString:@"com.apple.springboard"];
        gHosts = [NSHashTable weakObjectsHashTable];
        gHugeHosts = [NSHashTable weakObjectsHashTable];
        [LGPrefs shared];
        [[NSNotificationCenter defaultCenter] addObserverForName:LGPrefsChanged object:nil
            queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
                for (UIView *h in gHosts.allObjects) [h setNeedsLayout];
                LGApplyPasscodeBlur();
                if ([LGPrefs shared].metal) [[LGEngine shared] refresh];
            }];
        if (isSB) {
            if (objc_getClass("MTMaterialView")) %init(MT);
            if (objc_getClass("SBWallpaperEffectView")) %init(WP);
            if (objc_getClass("SBFolderBackgroundView")) %init(FB);
            if (objc_getClass("SBFolderIconBackgroundView")) %init(FI);
            if (objc_getClass("SBIconView")) %init(IC);
            %init(VE);
            %init(TCH);
            LGInitPasscode();
            LGStartWatchdog();
            _dyld_register_func_for_add_image(LGImageAddedSB);
        } else {
            // Uygulama surecleri: sadece Liquid Tab entegrasyonu
            _dyld_register_func_for_add_image(LGImageAdded);
        }
    }
}
