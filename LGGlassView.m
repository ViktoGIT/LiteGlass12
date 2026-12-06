#import "LGGlassView.h"

@implementation LGGlassView {
    CAGradientLayer *_spec;
    CAGradientLayer *_rim;
    CAShapeLayer *_rimMask;
    CAGradientLayer *_hair;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _intensity = 1.0;
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        self.layer.masksToBounds = YES;
        self.layer.shouldRasterize = YES;
        self.layer.rasterizationScale = [UIScreen mainScreen].scale;

        _spec = [CAGradientLayer layer];
        _spec.startPoint = CGPointMake(0.5, 0);
        _spec.endPoint = CGPointMake(0.5, 1);
        [self.layer addSublayer:_spec];

        _rim = [CAGradientLayer layer];
        _rim.startPoint = CGPointMake(0, 0);
        _rim.endPoint = CGPointMake(1, 1);
        _rimMask = [CAShapeLayer layer];
        _rimMask.fillColor = [UIColor clearColor].CGColor;
        _rimMask.strokeColor = [UIColor blackColor].CGColor;
        _rimMask.lineWidth = 1.2;
        _rim.mask = _rimMask;
        [self.layer addSublayer:_rim];

        _hair = [CAGradientLayer layer];
        _hair.startPoint = CGPointMake(0, 0.5);
        _hair.endPoint = CGPointMake(1, 0.5);
        _hair.locations = @[@0, @0.5, @1];
        [self.layer addSublayer:_hair];
    }
    return self;
}

- (void)setFlat:(BOOL)flat { if (_flat != flat) { _flat = flat; [self setNeedsLayout]; } }
- (void)setCornerRadius:(CGFloat)r { if (_cornerRadius != r) { _cornerRadius = r; [self setNeedsLayout]; } }
- (void)setFill:(UIColor *)c {
    if (_fill == c || (c && [_fill isEqual:c])) return;
    _fill = c;
    self.backgroundColor = c ?: [UIColor clearColor];
}
- (void)setIntensity:(CGFloat)i { if (_intensity != i) { _intensity = i; [self setNeedsLayout]; } }

static id LGW(CGFloat a, CGFloat k) {
    return (__bridge id)[UIColor colorWithWhite:1 alpha:MIN(1.0, a * k)].CGColor;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGFloat w = b.size.width, h = b.size.height;
    CGFloat r = _flat ? 0 : MIN(_cornerRadius, MIN(w, h) / 2.0);
    CGFloat k = _intensity;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.cornerRadius = r;

    if (_flat) {
        _spec.hidden = YES;   // ust yari parlama (iOS 6 gloss) yok
        _hair.colors = @[LGW(0.0, k), LGW(0.55, k), LGW(0.0, k)];
        _hair.hidden = NO;
        _hair.frame = CGRectMake(0, 0, w, 1);
        _rim.hidden = YES;
    } else {
        _spec.hidden = YES;   // gradyan/gloss yok, sadece kenarlik
        _hair.hidden = YES;
        _rim.colors = @[LGW(0.85, k), LGW(0.12, k), LGW(0.50, k)];
        _rim.hidden = NO;
        _rim.frame = b;
        _rimMask.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 0.6, 0.6)
                                                   cornerRadius:r].CGPath;
    }
    [CATransaction commit];
}

@end
