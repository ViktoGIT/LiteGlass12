#import "LGEngine.h"
#import "LGMetalGlassView.h"
#import "LGPrefs.h"
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <mach/mach.h>

// Shader ile ayni sirada, hepsi float
typedef struct {
    float sizeX, sizeY;
    float originX, originY;
    float scaleX, scaleY;
    float screenX, screenY;
    float radius, dark;
    float tintR, tintG, tintB, tintA;
    float ior, bezel, dispersion, specular, mip, saturation, refraction, lite;
    float adapt;
} LGUniforms;

// Yuvarlak koseli dikdortgen SDF + dis bukey kenar (Snell) ile isik kirilmasi.
static NSString *LGShaderSource(void) {
    return
    @"#include <metal_stdlib>\n"
    @"using namespace metal;\n"
    @"struct LGOut { float4 position [[position]]; float2 uv; };\n"
    @"struct LGUniforms {\n"
    @"  float sizeX, sizeY; float originX, originY; float scaleX, scaleY; float screenX, screenY;\n"
    @"  float radius, dark; float tintR, tintG, tintB, tintA;\n"
    @"  float ior, bezel, dispersion, specular, mip, saturation, refraction, lite;\n"
    @"  float adapt;\n"
    @"};\n"
    @"vertex LGOut lg_vertex(uint vid [[vertex_id]]) {\n"
    @"  float2 p = float2(float((vid << 1) & 2), float(vid & 2));\n"
    @"  LGOut o; o.position = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = float2(p.x, 1.0 - p.y); return o;\n"
    @"}\n"
    @"static float3 lg_bg(texture2d<float> bg, sampler s, constant LGUniforms &u, float2 local, float lvl) {\n"
    @"  float2 w = float2(u.originX, u.originY) + local * float2(u.scaleX, u.scaleY);\n"
    @"  float2 uv = w / float2(u.screenX, u.screenY);\n"
    @"  float2 px = 1.0 / float2(bg.get_width(), bg.get_height());\n"
    @"  float k = exp2(lvl) * 0.5;\n"
    @"  float3 c = bg.sample(s, uv + float2(-k,  k) * px, level(lvl)).rgb;\n"
    @"  c += bg.sample(s, uv + float2( k,  k) * px, level(lvl)).rgb;\n"
    @"  c += bg.sample(s, uv + float2(-k, -k) * px, level(lvl)).rgb;\n"
    @"  c += bg.sample(s, uv + float2( k, -k) * px, level(lvl)).rgb;\n"
    @"  return c * 0.25;\n"
    @"}\n"
    @"fragment float4 lg_fragment(LGOut in [[stage_in]], constant LGUniforms &u [[buffer(0)]],\n"
    @"                            texture2d<float> bg [[texture(0)]], sampler s [[sampler(0)]]) {\n"
    @"  float2 size = float2(u.sizeX, u.sizeY);\n"
    @"  float2 p = in.uv * size;\n"
    @"  float2 hs = size * 0.5;\n"
    @"  float2 q = p - hs;\n"
    @"  float r = min(u.radius, min(hs.x, hs.y));\n"
    @"  float2 d2 = abs(q) - (hs - r);\n"
    @"  float sd = length(max(d2, 0.0)) + min(max(d2.x, d2.y), 0.0) - r;\n"
    @"  float cover = 1.0 - smoothstep(-0.6, 0.6, sd);\n"
    @"  if (cover <= 0.0) return float4(0.0);\n"
    @"  float2 sg = float2(q.x < 0.0 ? -1.0 : 1.0, q.y < 0.0 ? -1.0 : 1.0);\n"
    @"  float2 n;\n"
    @"  if (d2.x > 0.0 || d2.y > 0.0) n = normalize(max(d2, 0.0)) * sg;\n"
    @"  else n = (d2.x > d2.y) ? float2(sg.x, 0.0) : float2(0.0, sg.y);\n"
    @"  float depth = max(-sd, 0.0);\n"
    @"  float bz = max(u.bezel, 1.0);\n"
    @"  float t = clamp(depth / bz, 0.0, 1.0);\n"
    @"  float disp = 0.0;\n"
    @"  if (t < 1.0) {\n"
    @"    float om = 1.0 - t;\n"
    @"    float slope = om / sqrt(max(1.0 - om * om, 0.0025));\n"
    @"    float sinT = slope * rsqrt(1.0 + slope * slope);\n"
    @"    float sinR = sinT / u.ior;\n"
    @"    float tanT = sinT * rsqrt(max(1.0 - sinT * sinT, 0.0004));\n"
    @"    float tanR = sinR * rsqrt(max(1.0 - sinR * sinR, 0.0004));\n"
    @"    float thickness = bz * u.refraction;\n"
    @"    disp = min(thickness * (tanT - tanR), bz * 1.5);\n"
    @"  }\n"
    @"  float3 col;\n"
    @"  if (u.lite > 0.5) {\n"
    @"    float2 uv = (float2(u.originX, u.originY) + (p - n * disp) * float2(u.scaleX, u.scaleY)) / float2(u.screenX, u.screenY);\n"
    @"    col = bg.sample(s, uv, level(0.0)).rgb;\n"
    @"  } else if (u.dispersion < 0.0005) {\n"
    @"    col = lg_bg(bg, s, u, p - n * disp, u.mip);\n"
    @"  } else {\n"
    @"    float dr = disp * (1.0 - u.dispersion);\n"
    @"    float dg = disp;\n"
    @"    float db = disp * (1.0 + u.dispersion);\n"
    @"    col.r = lg_bg(bg, s, u, p - n * dr, u.mip).r;\n"
    @"    col.g = lg_bg(bg, s, u, p - n * dg, u.mip).g;\n"
    @"    col.b = lg_bg(bg, s, u, p - n * db, u.mip).b;\n"
    @"  }\n"
    @"  float lum = dot(col, float3(0.299, 0.587, 0.114));\n"
    @"  col = mix(float3(lum), col, u.saturation);\n"
    @"  col = mix(col, float3(u.tintR, u.tintG, u.tintB), u.tintA);\n"
    @"  if (depth < bz * 6.0 + 1.3) {\n"
    @"    float2 L = normalize(float2(-0.55, -0.83));\n"
    @"    float edgeLine = 1.0 - smoothstep(0.0, 1.3, depth);\n"
    @"    float vert = 0.35 + 0.65 * abs(n.y);\n"
    @"    float fres = edgeLine * vert * mix(0.32, 0.9, 1.0 - u.dark) * u.specular * 2.0;\n"
    @"    float wide = exp(-depth / max(bz * 0.45, 1.0));\n"
    @"    float g1 = pow(saturate(dot(n, L)), 2.2);\n"
    @"    float g2 = pow(saturate(dot(n, -L)), 2.8) * 0.65;\n"
    @"    float glare = (g1 + g2) * wide * u.specular * 0.18;\n"
    @"    float bright = smoothstep(0.55, 0.9, lum) * u.adapt;\n"
    @"    col += float3(fres * (1.0 - 0.6 * bright) + glare * (1.0 - 0.5 * bright));\n"
    @"    col -= float3(edgeLine * bright * 0.16);\n"
    @"  }\n"
    @"  col = clamp(col, 0.0, 1.0);\n"
    @"  return float4(col * cover, cover);\n"
    @"}\n";
}

@implementation LGEngine {
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _pipeline;
    id<MTLSamplerState> _sampler;
    NSHashTable<LGMetalGlassView *> *_views;
    CADisplayLink *_link;
    NSMutableArray<id<MTLTexture>> *_textures;
    int _texIndex;
    void *_bitmap;
    CGContextRef _ctx;
    int _bw, _bh;
    CFTimeInterval _lastCapture;
    uint64_t _lastHash;
    BOOL _bgChanged;
    int _idle;
    float _avgLum;
    CFTypeRef (*_screenFn)(void);
    BOOL _inApp;
    dispatch_semaphore_t _inflight;   // GPU'da en fazla 2 komut tamponu: nextDrawable ana thread'i bloklamasin
    BOOL _dead;                       // bellek siniri asildi: Metal kalici kapali (respring'e kadar)
    CFTimeInterval _lastMemCheck, _lastMemLog;
    NSMutableArray<NSString *> *_memLog;
    CFTimeInterval _lastActivity;     // son dokunma zamani
    CFTimeInterval _minGap;           // ekran yakalama maliyetine gore uyarlanan asgari aralik
}

+ (instancetype)shared {
    static LGEngine *e;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ e = [LGEngine new]; });
    return e;
}

- (instancetype)init {
    if ((self = [super init])) {
        _views = [NSHashTable weakObjectsHashTable];
        _textures = [NSMutableArray array];
        _avgLum = 0.5f;
        _inflight = dispatch_semaphore_create(2);
        _device = MTLCreateSystemDefaultDevice();
        // Ekran goruntusu: UIKit'in ozel fonksiyonu
        _screenFn = (CFTypeRef (*)(void))dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
        _inApp = ![[[NSBundle mainBundle] bundleIdentifier] isEqualToString:@"com.apple.springboard"];
        if (_device && (_screenFn || _inApp)) {
            _queue = [_device newCommandQueue];
            [self buildPipeline];
        } else {
            NSLog(@"[LittleGlass12] Metal veya ekran yakalama yok, hafif cam kullanilacak.");
        }
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lowMemory)
            name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    }
    return self;
}

- (BOOL)available { return !_dead && _pipeline != nil && _queue != nil; }

#pragma mark - Bellek bekcisi
// JetsamEvent: SpringBoard ~721 MB'ta "highwater" ile oldurulmus. Buradaki amac iki sey:
// 1) her 30 sn'de bellek + Metal yuzey sayisini /var/mobile/Documents/LittleGlass12-mem.txt'e yazmak
// 2) SpringBoard sinira yaklasirsa Metal'i kapatip cami hafif moda dusurmek (jetsam yerine)
static const uint64_t kLGMemLimitMB = 400;

static uint64_t LGFootprintMB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t cnt = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &cnt) != KERN_SUCCESS) return 0;
    return (uint64_t)(info.phys_footprint >> 20);
}

- (void)logMem:(uint64_t)mb force:(BOOL)force {
    CFTimeInterval now = CACurrentMediaTime();
    if (!force && now - _lastMemLog < 10.0) return;
    _lastMemLog = now;
    double drawMB = 0; NSUInteger n = 0;
    for (LGMetalGlassView *v in _views.allObjects) {
        CGSize s = v.metalLayer.drawableSize;
        drawMB += s.width * s.height * 4.0 * 3.0 / 1048576.0;   // en kotu durum: 3 drawable
        n++;
    }
    if (!_memLog) _memLog = [NSMutableArray array];
    [_memLog addObject:[NSString stringWithFormat:@"%@ footprint=%lluMB metalViews=%lu drawableMB<=%.1f textures=%lu bitmap=%dx%d minGap=%.2f dead=%d",
        [NSDate date], mb, (unsigned long)n, drawMB, (unsigned long)_textures.count, _bw, _bh, _minGap, _dead]];
    while (_memLog.count > 80) [_memLog removeObjectAtIndex:0];
    [[_memLog componentsJoinedByString:@"\n"] writeToFile:@"/var/mobile/Documents/LittleGlass12-mem.txt"
        atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

- (void)emergencyShutdown:(uint64_t)mb {
    _dead = YES;
    NSLog(@"[LittleGlass12] bellek %llu MB > %llu MB: Metal kapatildi", mb, kLGMemLimitMB);
    [self logMem:mb force:YES];
    if (_link) { [_link invalidate]; _link = nil; }
    for (LGMetalGlassView *v in _views.allObjects) {
        v.hidden = YES;
        v.metalLayer.drawableSize = CGSizeMake(1, 1);   // buyuk drawable'lari birak
    }
    [_textures removeAllObjects];
    if (_ctx) { CGContextRelease(_ctx); _ctx = NULL; }
    if (_bitmap) { free(_bitmap); _bitmap = NULL; }
    _bw = _bh = 0;
    // Yuzeyler yeniden yerlesince hafif cama dussun
    [[NSNotificationCenter defaultCenter] postNotificationName:LGPrefsChanged object:nil];
}

- (NSString *)debugSummary {
    LGPrefs *P = [LGPrefs shared];
    NSMutableString *o = [NSMutableString string];
    [o appendFormat:@"ENGINE available=%d dead=%d link=%d views=%lu textures=%lu minGap=%.2f footprint=%lluMB\n",
        self.available, _dead, _link != nil, (unsigned long)_views.count, (unsigned long)_textures.count, _minGap, LGFootprintMB()];
    [o appendFormat:@"PREFS enabled=%d metal=%d lite=%d dock=%d dockMetal=%d passcode=%d keyMetal=%d keyBlur=%.2f others=%d banners=%d cc=%d ccMetal=%d\n",
        P.enabled, P.metal, P.lite, P.dock, P.dockMetal, P.passcode, P.keyMetal, P.keyBlur, P.others, P.banners, P.controlCenter, P.controlCenterMetal];
    for (LGMetalGlassView *v in _views.allObjects) {
        [o appendFormat:@"  METAL %p frame=%@ super=%@ window=%@ visible=%d hidden=%d dirty=%d drawable=%@\n",
            v, NSStringFromCGRect(v.frame), NSStringFromClass([v.superview class]), NSStringFromClass([v.window class]),
            [self isVisible:v], v.hidden, v.dirty, NSStringFromCGSize(v.metalLayer.drawableSize)];
    }
    return o;
}

- (void)noteActivity {
    _lastActivity = CACurrentMediaTime();
    _idle = 0;
}

- (void)checkMemory {
    CFTimeInterval now = CACurrentMediaTime();
    if (now - _lastMemCheck < 2.0) return;
    _lastMemCheck = now;
    uint64_t mb = LGFootprintMB();
    if (mb == 0) return;
    static uint64_t lastMB = 0;
    BOOL jump = (lastMB && mb > lastMB + 40);   // ani sicrama (ornegin Control Center acilisi): hemen kaydet
    lastMB = mb;
    [self logMem:mb force:jump];
    if (!_dead && mb > kLGMemLimitMB) [self emergencyShutdown:mb];
}

- (void)buildPipeline {
    NSError *err = nil;
    id<MTLLibrary> lib = [_device newLibraryWithSource:LGShaderSource() options:nil error:&err];
    if (!lib) { NSLog(@"[LittleGlass12] shader derlenemedi: %@", err); return; }
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:@"lg_vertex"];
    d.fragmentFunction = [lib newFunctionWithName:@"lg_fragment"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    _pipeline = [_device newRenderPipelineStateWithDescriptor:d error:&err];
    if (!_pipeline) { NSLog(@"[LittleGlass12] pipeline kurulamadi: %@", err); return; }
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.minFilter = MTLSamplerMinMagFilterLinear;
    sd.magFilter = MTLSamplerMinMagFilterLinear;
    sd.mipFilter = MTLSamplerMipFilterLinear;
    sd.sAddressMode = MTLSamplerAddressModeClampToEdge;
    sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
    _sampler = [_device newSamplerStateWithDescriptor:sd];
}

- (void)lowMemory { [_textures removeAllObjects]; }

#pragma mark - Kayit

- (void)registerView:(LGMetalGlassView *)v {
    [_views addObject:v];
    _bgChanged = YES;
    [self updateLink];
}

- (void)unregisterView:(LGMetalGlassView *)v {
    [_views removeObject:v];
    [self updateLink];
}

- (void)refresh {
    for (LGMetalGlassView *v in _views.allObjects) [v markDirty];
    _bgChanged = YES;
    [self updateLink];
}

- (void)updateLink {
    LGPrefs *P = [LGPrefs shared];
    BOOL need = P.enabled && P.metal && self.available && _views.count > 0;
    if (need && !_link) {
        _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
        _link.preferredFramesPerSecond = 30;
        [_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    } else if (!need && _link) {
        [_link invalidate];
        _link = nil;
    }
}

#pragma mark - Dongu

- (BOOL)isVisible:(UIView *)v {
    if (!v.window || v.bounds.size.width < 1 || v.bounds.size.height < 1) return NO;
    for (UIView *c = v; c; c = c.superview) {
        if (c.isHidden || c.alpha < 0.01) return NO;
    }
    return YES;
}

// Bir uygulama on plandaysa ana ekran yuzeylerini cizme
- (BOOL)appInFront {
    id app = [UIApplication sharedApplication];
    SEL s = NSSelectorFromString(@"_accessibilityFrontMostApplication");
    if ([app respondsToSelector:s]) {
        id front = ((id (*)(id, SEL))objc_msgSend)(app, s);
        return front != nil;
    }
    return NO;
}

- (void)tick:(CADisplayLink *)l {
    LGPrefs *P = [LGPrefs shared];
    [self checkMemory];
    if (!P.enabled || !P.metal || !self.available) return;

    BOOL appFront = [self appInFront];
    NSMutableArray<LGMetalGlassView *> *visible = [NSMutableArray array];
    for (LGMetalGlassView *v in _views.allObjects) {
        if (v.homeSurface && appFront) { v.dirty = YES; continue; }
        if ([self isVisible:v]) [visible addObject:v]; else v.dirty = YES;
    }
    if (visible.count == 0) return;

    CFTimeInterval now = CACurrentMediaTime();
    double fps = MAX(2.0, MIN(30.0, (double)P.fps));
    double interval = MAX(1.0 / fps, _minGap);
    if (_idle > 8) interval *= 3.0;   // ekran duruyorsa seyrek yakala
    if (_idle > 40) interval *= 2.0;  // uzun suredir hic degismediyse daha da seyrek
    BOOL anyDirty = NO;
    for (LGMetalGlassView *v in visible) if (v.dirty) { anyDirty = YES; break; }

    // Durgun ekran: dokunma yok, hicbir cam yuzey degismedi ve arka plan da degismiyorsa saniyede ~1 yakalama yeter.
    // Arka plan degisirse _idle sifirlanir ve tam hiza donulur; dokunma da aninda tam hiza dondurur.
    if (_idle > 8 && !anyDirty && (now - _lastActivity) > 1.5) interval = MAX(interval, 1.0);

    BOOL captured = NO;
    if (now - _lastCapture >= interval || (anyDirty && now - _lastCapture >= MAX(0.08, _minGap))) {
        _lastCapture = now;
        captured = [self capture:P];
        // Yakalama ana thread'de senkron: maliyetinin ~6 kati aralik birak (en fazla ~1/6 sure harcasin)
        CFTimeInterval cost = CACurrentMediaTime() - now;
        _minGap = _minGap * 0.5 + MIN(cost * 6.0, 0.75) * 0.5;
        if (captured) { if (_bgChanged) _idle = 0; else _idle++; }
    }
    if (_textures.count != 2) return;

    UIWindow *w0 = visible.firstObject.window;
    CGSize screen = w0.screen.bounds.size;
    BOOL screenOK = (screen.width > 1 && screen.height > 1);
    CGRect screenRect = CGRectMake(0, 0, screen.width, screen.height);
    NSMutableArray *rects = [NSMutableArray array];
    BOOL bgDraw = (captured && _bgChanged);
    BOOL needDraw = bgDraw;
    NSMutableIndexSet *changed = [NSMutableIndexSet indexSet];
    NSUInteger ci = 0;
    for (LGMetalGlassView *v in visible) {
        CALayer *pl = v.layer.presentationLayer ?: v.layer;
        UIWindow *win = v.window;
        CGRect r = [pl convertRect:pl.bounds toLayer:win.layer];
        r.origin.x += win.frame.origin.x;
        r.origin.y += win.frame.origin.y;
        [rects addObject:[NSValue valueWithCGRect:r]];
        // Tamamen ekran disindaki yuzey cizilmez; geri girince rect degisti sayilip bir kez cizilir
        if (screenOK && !CGRectIntersectsRect(r, screenRect)) { v.dirty = NO; v.lastRect = CGRectNull; ci++; continue; }
        if (v.dirty || !CGRectEqualToRect(r, v.lastRect)) { needDraw = YES; [changed addIndex:ci]; }
        ci++;
    }
    if (!needDraw) return;

    // GPU geride ise bu turu atla (nextDrawable ana thread'i 1 sn'ye kadar bloklayabilir -> lag / watchdog)
    if (dispatch_semaphore_wait(_inflight, DISPATCH_TIME_NOW) != 0) {
        for (LGMetalGlassView *v in visible) v.dirty = YES;
        return;
    }
    id<MTLCommandBuffer> cb = [_queue commandBuffer];
    if (!cb) { dispatch_semaphore_signal(_inflight); return; }
    dispatch_semaphore_t sem = _inflight;
    [cb addCompletedHandler:^(id<MTLCommandBuffer> b) { dispatch_semaphore_signal(sem); }];
    id<MTLTexture> tex = _textures[_texIndex];
    if (captured && _bgChanged && P.blur > 0.01f) {
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit generateMipmapsForTexture:tex];
        [blit endEncoding];
    }
    float maxMip = (float)MAX((int)tex.mipmapLevelCount - 1, 0);

    BOOL light = (P.tone == 1) || (P.tone == 0 && _avgLum > 0.6f);

    for (NSUInteger i = 0; i < visible.count; i++) {
        LGMetalGlassView *v = visible[i];
        if (!bgDraw && ![changed containsIndex:i]) continue;   // arka plan ayni, bu view degismedi: son kare zaten dogru
        CGRect r = [rects[i] CGRectValue];
        if (screenOK && !CGRectIntersectsRect(r, screenRect)) continue;
        v.lastRect = r;
        v.dirty = NO;
        id<CAMetalDrawable> drawable = [v.metalLayer nextDrawable];
        if (!drawable) { v.dirty = YES; continue; }

        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = drawable.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
        if (!enc) continue;

        LGUniforms u;
        memset(&u, 0, sizeof(u));
        CGRect b = v.bounds;
        u.sizeX = b.size.width;  u.sizeY = b.size.height;
        u.originX = r.origin.x;  u.originY = r.origin.y;
        u.scaleX = b.size.width  > 0 ? r.size.width  / b.size.width  : 1;
        u.scaleY = b.size.height > 0 ? r.size.height / b.size.height : 1;
        u.screenX = screen.width; u.screenY = screen.height;
        u.radius = v.cornerRadius;
        u.dark = light ? 0 : 1;
        if (light) { u.tintR = 1; u.tintG = 1; u.tintB = 1; u.tintA = P.tint; }
        else       { u.tintR = 0.12f; u.tintG = 0.12f; u.tintB = 0.14f; u.tintA = P.tint * 0.5f; }
        u.ior = 1.5f;
        u.bezel = P.bezel;
        u.dispersion = P.dispersion;
        u.specular = (light ? 0.30f : 0.26f) * P.intensity * v.strength;
        u.mip = MIN(MAX(P.blur, 0.0f), maxMip);
        u.saturation = 1.18f;
        u.refraction = P.refraction * v.strength;
        u.lite = P.lite ? 1 : 0;
        u.adapt = v.adaptEdge ? 1.0f : 0.0f;

        [enc setRenderPipelineState:_pipeline];
        [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
        [enc setFragmentTexture:tex atIndex:0];
        [enc setFragmentSamplerState:_sampler atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        [cb presentDrawable:drawable];
    }
    [cb commit];
}

#pragma mark - Ekran yakalama

// Uygulama icinde: pencereleri kendimiz ciz (cam view'leri gizleyerek, titremesiz)
- (void)renderWindowsW:(int)w H:(int)h screen:(CGSize)screen {
    NSArray<LGMetalGlassView *> *glass = _views.allObjects;
    for (LGMetalGlassView *v in glass) v.layer.hidden = YES;

    CGContextSaveGState(_ctx);
    CGContextSetRGBFillColor(_ctx, 0.5, 0.5, 0.5, 1);
    CGContextFillRect(_ctx, CGRectMake(0, 0, w, h));
    CGContextTranslateCTM(_ctx, 0, h);
    CGContextScaleCTM(_ctx, (CGFloat)w / MAX(screen.width, 1), -(CGFloat)h / MAX(screen.height, 1));

    NSArray *wins = [[UIApplication sharedApplication].windows sortedArrayUsingComparator:
        ^NSComparisonResult(UIWindow *a, UIWindow *b) {
            if (a.windowLevel < b.windowLevel) return NSOrderedAscending;
            if (a.windowLevel > b.windowLevel) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    Class skip = NSClassFromString(@"H26Window_tab");   // Liquid Tab'in kendi penceresi
    for (UIWindow *win in wins) {
        if (win.hidden || win.alpha < 0.01) continue;
        if (skip && [win isKindOfClass:skip]) continue;
        CGContextSaveGState(_ctx);
        CGContextTranslateCTM(_ctx, win.frame.origin.x, win.frame.origin.y);
        [win.layer renderInContext:_ctx];
        CGContextRestoreGState(_ctx);
    }
    CGContextRestoreGState(_ctx);
    for (LGMetalGlassView *v in glass) v.layer.hidden = NO;
}

- (BOOL)capture:(LGPrefs *)P {
    CGSize screen = [UIScreen mainScreen].bounds.size;
    float res = MIN(MAX(P.resolution, 0.25f), 1.0f);
    int w = MAX((int)lround(screen.width * res), 8);
    int h = MAX((int)lround(screen.height * res), 8);
    if (w != _bw || h != _bh || !_ctx || _textures.count != 2) [self rebuildW:w H:h];
    if (!_ctx || _textures.count != 2) return NO;

    if (_inApp) {
        [self renderWindowsW:w H:h screen:screen];
    } else {
        if (!_screenFn) return NO;
        UIImage *img = nil;
        CFTypeRef ref = _screenFn();
        if (ref) img = CFBridgingRelease(ref);
        CGImageRef cg = img.CGImage;
        if (!cg) return NO;
        CGContextSetInterpolationQuality(_ctx, kCGInterpolationLow);
        CGContextDrawImage(_ctx, CGRectMake(0, 0, w, h), cg);
    }

    // Seyrek ornekleme: degisim var mi + ortalama parlaklik (otomatik acik/koyu ton icin)
    int count = w * h;
    const uint32_t *words = (const uint32_t *)_bitmap;
    uint64_t hash = 1469598103934665603ULL;
    double lum = 0; int n = 0;
    for (int i = 0; i < count; i += 53) {
        uint32_t px = words[i];
        hash = (hash ^ px) * 1099511628211ULL;
        double bb = px & 0xFF, gg = (px >> 8) & 0xFF, rr = (px >> 16) & 0xFF;
        lum += 0.299 * rr + 0.587 * gg + 0.114 * bb;
        n++;
    }
    if (n > 0) _avgLum = (float)(lum / n / 255.0);
    _bgChanged = (hash != _lastHash);
    _lastHash = hash;
    if (_bgChanged) {
        _texIndex = (_texIndex + 1) % 2;
        [_textures[_texIndex] replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0
                                  withBytes:_bitmap bytesPerRow:(NSUInteger)w * 4];
    }
    return YES;
}

- (void)rebuildW:(int)w H:(int)h {
    if (_ctx) { CGContextRelease(_ctx); _ctx = NULL; }
    if (_bitmap) { free(_bitmap); _bitmap = NULL; }
    _bw = w; _bh = h;
    _bitmap = calloc((size_t)w * h, 4);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    _ctx = CGBitmapContextCreate(_bitmap, w, h, 8, (size_t)w * 4, cs,
                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:w height:h mipmapped:YES];
    td.usage = MTLTextureUsageShaderRead;
    [_textures removeAllObjects];
    for (int i = 0; i < 2; i++) {
        id<MTLTexture> t = [_device newTextureWithDescriptor:td];
        if (t) [_textures addObject:t];
    }
    _texIndex = 0;
    _lastHash = 0;
    _bgChanged = YES;
}

@end
