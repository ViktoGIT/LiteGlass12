#import <UIKit/UIKit.h>
#import <Metal/Metal.h>

@class LGMetalGlassView;

@interface LGEngine : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) id<MTLDevice> device;
@property (nonatomic, readonly) BOOL available;
- (void)registerView:(LGMetalGlassView *)v;
- (void)unregisterView:(LGMetalGlassView *)v;
- (void)refresh;   // ayarlar degisti
- (void)noteActivity;   // dokunma oldu: yakalamayi hemen tam hiza cikar
- (NSString *)debugSummary;   // hata ayiklama dokumu icin
@end
