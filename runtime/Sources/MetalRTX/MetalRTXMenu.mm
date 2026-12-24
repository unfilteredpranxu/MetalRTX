// MetalRTXMenu.mm — Lightweight v0.8.0 iOS/iPadOS UI for MetalRTX.
// Plain UIKit controls only (zero blur views, zero system popup menus),
// draggable "MRTX · FPS" capsule pill, inline collapsible pack switcher,
// horizontally scrollable profile bar, live v0.5 telemetry footer,
// Environment (Weather/Time) overrides, and tight Shaders / Performance tabs.
// Zero non-trivial C++ global constructors; zero ARC-banned property names.

#import "MetalRTXMenu.h"
#import "MRTXPackManager.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <os/lock.h>

static NSString *const kMRTXVersionBanner = @"MetalRTX v0.8.0";
static NSString *const kMRTXVersionBadge  = @"v0.8.0";

static os_unfair_lock g_settingsLock = OS_UNFAIR_LOCK_INIT;
static MetalRTXSettingsSnapshot g_settings = {
    YES,   // shadersEnabled
    0.35f, // bloomIntensity
    0.35f, // fogIntensity
    1.05f, // exposure
    0.20f, // vibrance
    1.00f, // renderScale
    YES,   // vignetteSharpen
    NO,    // useMetalFXSpatial (default OFF on iPadOS 27.4 Beta)
    0,     // weatherOverride (Auto)
    0,     // timeOverride (Auto)
    1.00f, // packExposureGain
    YES,   // packSoftTonemap
    NO,    // ssShadowsEnabled (default OFF for java_converted packs; toggleable in Performance tab)
    0,     // dimensionOverride (Auto)
    NO,    // vvShadowBridgeEnabled (default OFF until P38 shadow matrix offset verified)
    0,     // vvDebugView (0=Off, 1=Albedo, 2=Normals, 3=Depth, 4=Shadow0, 5=Lit/Alb)
    NO     // skipRedundantVVPasses (default OFF for safe ON/OFF iPad A/B testing)
};
static BOOL g_settingsLoaded = NO;
static MetalRTXDumpCallback g_dumpCallback = nullptr;
static MetalRTXDeviceCallback g_deviceCallback = nullptr;

static os_unfair_lock g_fpsLock = OS_UNFAIR_LOCK_INIT;
static double g_fpsWindowStart = 0.0;
static int g_fpsFrameCount = 0;
static BOOL g_vvModeActive = NO;

static NSString *const kKeyDefaultsVersion   = @"com.metalrtx.defaultsVersion";
static const NSInteger kCurrentDefaultsVer   = 2;
static NSString *const kKeyShadersEnabled    = @"com.metalrtx.shadersEnabled";
static NSString *const kKeyBloom             = @"com.metalrtx.bloomIntensity";
static NSString *const kKeyFog               = @"com.metalrtx.fogIntensity";
static NSString *const kKeyExposure          = @"com.metalrtx.exposure";
static NSString *const kKeyVibrance          = @"com.metalrtx.vibrance";
static NSString *const kKeyRenderScale       = @"com.metalrtx.renderScale";
static NSString *const kKeyVignetteSharpen   = @"com.metalrtx.vignetteSharpen";
static NSString *const kKeyUseMetalFXSpatial = @"com.metalrtx.useMetalFXSpatial";
static NSString *const kKeyWeatherOverride   = @"com.metalrtx.weatherOverride";
static NSString *const kKeyTimeOverride      = @"com.metalrtx.timeOverride";
static NSString *const kKeyPackExposureGain  = @"com.metalrtx.packExposureGain";
static NSString *const kKeyPackSoftTonemap   = @"com.metalrtx.packSoftTonemap";
static NSString *const kKeySSShadowsEnabled  = @"com.metalrtx.ssShadowsEnabled";
static NSString *const kKeyV061SSDefaulted   = @"com.metalrtx.v061SSDefaulted";
static NSString *const kKeyDimensionOverride = @"com.metalrtx.dimensionOverride";
static NSString *const kKeyVVShadowBridge    = @"com.metalrtx.vvShadowBridgeEnabled";
static NSString *const kKeyVVDebugView       = @"com.metalrtx.vvDebugView";
static NSString *const kKeySkipRedundantVV   = @"com.metalrtx.skipRedundantVVPasses";

static inline float clampf(float v, float lo, float hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static inline UIColor *mrtxCyanAccent(void) {
    return [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:1.0];
}

static inline UIColor *mrtxCyanSoftText(void) {
    return [UIColor colorWithRed:0.49 green:0.83 blue:0.99 alpha:1.0];
}

static inline UIColor *mrtxEmerald(void) {
    return [UIColor colorWithRed:0.20 green:0.83 blue:0.60 alpha:1.0];
}

static inline UIColor *mrtxAmber(void) {
    return [UIColor colorWithRed:0.98 green:0.75 blue:0.14 alpha:1.0];
}

static inline UIColor *mrtxCoral(void) {
    return [UIColor colorWithRed:0.97 green:0.44 blue:0.44 alpha:1.0];
}

static inline NSString *shortProfileLabel(NSString *name) {
    if (!name.length) return @"";
    if ([name caseInsensitiveCompare:@"Medium"] == NSOrderedSame) return @"Med";
    return name;
}

static void saveSettingsLocked(const MetalRTXSettingsSnapshot *s) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (!ud) return;
    [ud setInteger:kCurrentDefaultsVer forKey:kKeyDefaultsVersion];
    [ud setBool:s->shadersEnabled forKey:kKeyShadersEnabled];
    [ud setFloat:s->bloomIntensity forKey:kKeyBloom];
    [ud setFloat:s->fogIntensity forKey:kKeyFog];
    [ud setFloat:s->exposure forKey:kKeyExposure];
    [ud setFloat:s->vibrance forKey:kKeyVibrance];
    [ud setFloat:s->renderScale forKey:kKeyRenderScale];
    [ud setBool:s->vignetteSharpen forKey:kKeyVignetteSharpen];
    [ud setBool:s->useMetalFXSpatial forKey:kKeyUseMetalFXSpatial];
    [ud setInteger:s->weatherOverride forKey:kKeyWeatherOverride];
    [ud setInteger:s->timeOverride forKey:kKeyTimeOverride];
    [ud setFloat:s->packExposureGain forKey:kKeyPackExposureGain];
    [ud setBool:s->packSoftTonemap forKey:kKeyPackSoftTonemap];
    [ud setBool:s->ssShadowsEnabled forKey:kKeySSShadowsEnabled];
    [ud setBool:YES forKey:kKeyV061SSDefaulted];
    [ud setInteger:s->dimensionOverride forKey:kKeyDimensionOverride];
    [ud setBool:s->vvShadowBridgeEnabled forKey:kKeyVVShadowBridge];
    [ud setInteger:s->vvDebugView forKey:kKeyVVDebugView];
    [ud setBool:s->skipRedundantVVPasses forKey:kKeySkipRedundantVV];
}

static MetalRTXSettingsSnapshot defaultSettingsSnapshot(void) {
    MetalRTXSettingsSnapshot d = {
        YES,   // shadersEnabled
        0.35f, // bloomIntensity
        0.35f, // fogIntensity
        1.05f, // exposure
        0.20f, // vibrance
        1.00f, // renderScale
        YES,   // vignetteSharpen
        NO,    // useMetalFXSpatial
        0,     // weatherOverride (Auto)
        0,     // timeOverride (Auto)
        1.00f, // packExposureGain
        YES,   // packSoftTonemap
        NO,    // ssShadowsEnabled (default OFF for java_converted packs)
        0,     // dimensionOverride (Auto)
        NO,    // vvShadowBridgeEnabled (default OFF)
        0,     // vvDebugView (0=Off)
        NO     // skipRedundantVVPasses (default OFF)
    };
    return d;
}

extern "C" void MetalRTXMenuLoadSettings(void) {
    os_unfair_lock_lock(&g_settingsLock);
    if (!g_settingsLoaded) {
        g_settingsLoaded = YES;
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        if (ud) {
            NSInteger ver = [ud integerForKey:kKeyDefaultsVersion];
            if (ver < kCurrentDefaultsVer) {
                saveSettingsLocked(&g_settings);
            } else {
                if ([ud objectForKey:kKeyShadersEnabled])    g_settings.shadersEnabled = [ud boolForKey:kKeyShadersEnabled];
                if ([ud objectForKey:kKeyBloom])             g_settings.bloomIntensity = clampf([ud floatForKey:kKeyBloom], 0.0f, 1.5f);
                if ([ud objectForKey:kKeyFog])               g_settings.fogIntensity = clampf([ud floatForKey:kKeyFog], 0.0f, 1.5f);
                if ([ud objectForKey:kKeyExposure])          g_settings.exposure = clampf([ud floatForKey:kKeyExposure], 0.5f, 1.8f);
                if ([ud objectForKey:kKeyVibrance])          g_settings.vibrance = clampf([ud floatForKey:kKeyVibrance], 0.0f, 1.0f);
                if ([ud objectForKey:kKeyRenderScale]) {
                    float sc = [ud floatForKey:kKeyRenderScale];
                    if (sc < 0.70f) g_settings.renderScale = 0.65f;
                    else if (sc < 0.88f) g_settings.renderScale = 0.75f;
                    else g_settings.renderScale = 1.00f;
                }
                if ([ud objectForKey:kKeyVignetteSharpen])   g_settings.vignetteSharpen = [ud boolForKey:kKeyVignetteSharpen];
                if ([ud objectForKey:kKeyUseMetalFXSpatial]) g_settings.useMetalFXSpatial = [ud boolForKey:kKeyUseMetalFXSpatial];
                if ([ud objectForKey:kKeyWeatherOverride]) {
                    NSInteger wo = [ud integerForKey:kKeyWeatherOverride];
                    g_settings.weatherOverride = (wo >= 0 && wo <= 3) ? (int)wo : 0;
                }
                if ([ud objectForKey:kKeyTimeOverride]) {
                    NSInteger to = [ud integerForKey:kKeyTimeOverride];
                    g_settings.timeOverride = (to >= 0 && to <= 3) ? (int)to : 0;
                }
                if ([ud objectForKey:kKeyPackExposureGain]) {
                    g_settings.packExposureGain = clampf([ud floatForKey:kKeyPackExposureGain], 0.01f, 2.50f);
                }
                if ([ud objectForKey:kKeyPackSoftTonemap]) {
                    g_settings.packSoftTonemap = [ud boolForKey:kKeyPackSoftTonemap];
                }
                if ([ud objectForKey:kKeySSShadowsEnabled]) {
                    g_settings.ssShadowsEnabled = [ud boolForKey:kKeySSShadowsEnabled];
                }
                if (![ud boolForKey:kKeyV061SSDefaulted]) {
                    g_settings.ssShadowsEnabled = NO;
                    [ud setBool:NO forKey:kKeySSShadowsEnabled];
                    [ud setBool:YES forKey:kKeyV061SSDefaulted];
                }
                if ([ud objectForKey:kKeyDimensionOverride]) {
                    NSInteger dO = [ud integerForKey:kKeyDimensionOverride];
                    g_settings.dimensionOverride = (dO >= 0 && dO <= 3) ? (int)dO : 0;
                }
                if ([ud objectForKey:kKeyVVShadowBridge]) {
                    g_settings.vvShadowBridgeEnabled = [ud boolForKey:kKeyVVShadowBridge];
                }
                if ([ud objectForKey:kKeyVVDebugView]) {
                    NSInteger vdv = [ud integerForKey:kKeyVVDebugView];
                    g_settings.vvDebugView = (vdv >= 0 && vdv <= 5) ? (int)vdv : 0;
                }
                if ([ud objectForKey:kKeySkipRedundantVV]) {
                    g_settings.skipRedundantVVPasses = [ud boolForKey:kKeySkipRedundantVV];
                }
            }
        }
    }
    os_unfair_lock_unlock(&g_settingsLock);
}

extern "C" MetalRTXSettingsSnapshot MetalRTXMenuGetSettings(void) {
    os_unfair_lock_lock(&g_settingsLock);
    MetalRTXSettingsSnapshot snap = g_settings;
    os_unfair_lock_unlock(&g_settingsLock);
    return snap;
}

// Helper binding a dynamic UIKit control back to a pack option ID.
@interface MRTXOptionBinding : NSObject
@property (nonatomic, strong) MRTXPackOption *option;
@property (nonatomic, weak) UILabel *valueLabel;
@end

@implementation MRTXOptionBinding
@end

@interface MetalRTXMenuController : NSObject
@property (nonatomic, weak) UIWindow *hostWindow;
@property (nonatomic, weak) UIButton *pillButton;
@property (nonatomic, weak) UIView *pillDotView;
@property (nonatomic, weak) UILabel *pillFpsLabel;
@property (nonatomic, weak) NSLayoutConstraint *pillTopConstraint;
@property (nonatomic, weak) NSLayoutConstraint *pillTrailingConstraint;
@property (nonatomic, assign) CGFloat dragStartTop;
@property (nonatomic, assign) CGFloat dragStartTrailing;

@property (nonatomic, weak) UIView *panelView;
@property (nonatomic, weak) UISwitch *masterSwitch;
@property (nonatomic, weak) UIButton *packPickerButton;
@property (nonatomic, weak) UIStackView *packListStack;
@property (nonatomic, assign) BOOL packListExpanded;
@property (nonatomic, strong) NSArray<NSString *> *packRowIds;

@property (nonatomic, weak) UILabel *statusLabel;
@property (nonatomic, strong) NSString *lastRawStatus;
@property (nonatomic, assign) BOOL lastCompiling;
@property (nonatomic, assign) BOOL lastHasError;

@property (nonatomic, weak) UISegmentedControl *tabSwitch;
@property (nonatomic, weak) UIStackView *shadersTabStack;
@property (nonatomic, weak) UIView *profileContainer;
@property (nonatomic, weak) UIScrollView *profileScrollView;
@property (nonatomic, weak) UIStackView *profileRowStack;
@property (nonatomic, weak) UIScrollView *optionsScrollView;
@property (nonatomic, weak) UIStackView *dynamicStack;
@property (nonatomic, weak) NSLayoutConstraint *scrollHeightConstraint;

@property (nonatomic, weak) UIScrollView *perfScrollView;
@property (nonatomic, weak) UIStackView *perfTabStack;
@property (nonatomic, weak) UISegmentedControl *scaleControl;
@property (nonatomic, weak) UISegmentedControl *weatherControl;
@property (nonatomic, weak) UISegmentedControl *timeControl;
@property (nonatomic, weak) UISwitch *metalFXSwitch;
@property (nonatomic, weak) UISlider *packExposureSlider;
@property (nonatomic, weak) UILabel *packExposureValueLabel;
@property (nonatomic, weak) UISwitch *packSoftTonemapSwitch;
@property (nonatomic, weak) UISwitch *ssShadowsSwitch;
@property (nonatomic, weak) UISwitch *vvShadowSwitch;
@property (nonatomic, weak) UISwitch *skipRedundantVVSwitch;
@property (nonatomic, weak) UISegmentedControl *vvDebugControl;
@property (nonatomic, weak) UISegmentedControl *dimensionControl;
@property (nonatomic, weak) UIButton *dumpButton;

@property (nonatomic, weak) UILabel *bloomValueLabel;
@property (nonatomic, weak) UILabel *fogValueLabel;
@property (nonatomic, weak) UILabel *exposureValueLabel;
@property (nonatomic, weak) UILabel *vibranceValueLabel;
@property (nonatomic, strong) NSMutableArray<MRTXOptionBinding *> *activeBindings;

+ (instancetype)shared;
- (void)installIntoWindow:(UIWindow *)window;
- (void)updateFPS:(double)fps;
- (void)setDumpStatus:(NSString *)status;
@end

@implementation MetalRTXMenuController

+ (instancetype)shared {
    static MetalRTXMenuController *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[MetalRTXMenuController alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _activeBindings = [NSMutableArray array];
        _packRowIds = @[];
    }
    return self;
}

- (id<MTLDevice>)currentDevice {
    return g_deviceCallback ? g_deviceCallback() : nil;
}

- (UILabel *)makeLabel:(NSString *)text font:(UIFont *)font color:(UIColor *)color {
    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = text;
    lbl.font = font;
    lbl.textColor = color;
    return lbl;
}

- (UIView *)makeValuePill:(NSString *)initialText outLabel:(UILabel *__strong *)outLabel {
    UIView *pill = [[UIView alloc] init];
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    pill.backgroundColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.12];
    pill.layer.cornerRadius = 6.0;
    pill.layer.borderWidth = 0.5;
    pill.layer.borderColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.26].CGColor;

    UILabel *lbl = [self makeLabel:initialText
                              font:[UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightSemibold]
                             color:mrtxCyanSoftText()];
    lbl.textAlignment = NSTextAlignmentCenter;
    [pill addSubview:lbl];
    [NSLayoutConstraint activateConstraints:@[
        [lbl.topAnchor constraintEqualToAnchor:pill.topAnchor constant:2.0],
        [lbl.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor constant:-2.0],
        [lbl.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:6.0],
        [lbl.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-6.0],
        [pill.widthAnchor constraintGreaterThanOrEqualToConstant:40.0]
    ]];
    if (outLabel) *outLabel = lbl;
    return pill;
}

- (UIView *)makeSwitchRowWithTitle:(NSString *)title
                          subtitle:(NSString *)subtitle
                              isOn:(BOOL)isOn
                             scale:(CGFloat)scale
                            action:(SEL)action
                               tag:(NSInteger)tag
                         outSwitch:(UISwitch *__strong *)outSwitch {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.userInteractionEnabled = YES;

    UIStackView *textStack = [[UIStackView alloc] init];
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 1.0;

    UILabel *lbl = [self makeLabel:title
                              font:[UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium]
                             color:[UIColor colorWithWhite:0.94 alpha:1.0]];
    lbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [textStack addArrangedSubview:lbl];

    if (subtitle.length > 0) {
        UILabel *sub = [self makeLabel:subtitle
                                  font:[UIFont systemFontOfSize:10.0 weight:UIFontWeightRegular]
                                 color:[UIColor colorWithWhite:0.62 alpha:1.0]];
        sub.lineBreakMode = NSLineBreakByTruncatingTail;
        [textStack addArrangedSubview:sub];
    }

    UISwitch *sw = [[UISwitch alloc] init];
    sw.translatesAutoresizingMaskIntoConstraints = NO;
    sw.on = isOn;
    sw.tag = tag;
    sw.onTintColor = mrtxCyanAccent();
    sw.transform = CGAffineTransformMakeScale(scale, scale);
    [sw addTarget:self action:action forControlEvents:UIControlEventValueChanged];

    [row addSubview:textStack];
    [row addSubview:sw];

    CGFloat rowH = subtitle.length > 0 ? 38.0 : 28.0;
    [NSLayoutConstraint activateConstraints:@[
        [textStack.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [textStack.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [textStack.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-8.0],
        [sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [row.heightAnchor constraintGreaterThanOrEqualToConstant:rowH]
    ]];

    if (outSwitch) *outSwitch = sw;
    return row;
}

- (UIView *)makeSliderRowWithTitle:(NSString *)title
                               min:(float)minVal
                               max:(float)maxVal
                             value:(float)value
                             isInt:(BOOL)isInt
                            action:(SEL)action
                               tag:(NSInteger)tag
                        outValueLb:(UILabel *__strong *)outValLbl {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.userInteractionEnabled = YES;

    UILabel *titleLbl = [self makeLabel:title
                                   font:[UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium]
                                  color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    titleLbl.lineBreakMode = NSLineBreakByTruncatingTail;

    NSString *valStr = isInt
        ? [NSString stringWithFormat:@"%d", (int)(value + 0.5f)]
        : [NSString stringWithFormat:@"%.2f", value];
    UILabel *valLbl = nil;
    UIView *valPill = [self makeValuePill:valStr outLabel:&valLbl];

    UISlider *slider = [[UISlider alloc] init];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    slider.minimumValue = minVal;
    slider.maximumValue = maxVal;
    slider.value = value;
    slider.tag = tag;
    slider.minimumTrackTintColor = mrtxCyanAccent();
    slider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    slider.thumbTintColor = [UIColor whiteColor];
    [slider addTarget:self action:action forControlEvents:UIControlEventValueChanged];

    [row addSubview:titleLbl];
    [row addSubview:valPill];
    [row addSubview:slider];

    [NSLayoutConstraint activateConstraints:@[
        [titleLbl.centerYAnchor constraintEqualToAnchor:valPill.centerYAnchor],
        [titleLbl.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [valPill.topAnchor constraintEqualToAnchor:row.topAnchor constant:1.0],
        [valPill.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [titleLbl.trailingAnchor constraintLessThanOrEqualToAnchor:valPill.leadingAnchor constant:-8.0],
        [slider.topAnchor constraintEqualToAnchor:valPill.bottomAnchor constant:2.0],
        [slider.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [slider.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [slider.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-2.0],
        [slider.heightAnchor constraintEqualToConstant:21.0]
    ]];

    if (outValLbl) *outValLbl = valLbl;
    return row;
}

- (UIButton *)makePlainButtonWithTitle:(NSString *)title
                              fontSize:(CGFloat)fontSize
                                weight:(UIFontWeight)weight
                               bgColor:(UIColor *)bgColor
                            titleColor:(UIColor *)titleColor
                           borderColor:(UIColor *)borderColor
                          cornerRadius:(CGFloat)radius
                                insets:(NSDirectionalEdgeInsets)insets
                             alignment:(UIControlContentHorizontalAlignment)alignment {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.userInteractionEnabled = YES;
    btn.backgroundColor = bgColor;
    btn.layer.cornerRadius = radius;
    btn.layer.borderWidth = borderColor ? 0.75 : 0.0;
    btn.layer.borderColor = borderColor ? borderColor.CGColor : NULL;
    btn.contentHorizontalAlignment = alignment;

    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
        cfg.contentInsets = insets;
        cfg.baseForegroundColor = titleColor;
        cfg.attributedTitle = [[NSAttributedString alloc]
            initWithString:title ?: @""
                attributes:@{
                    NSFontAttributeName: [UIFont systemFontOfSize:fontSize weight:weight],
                    NSForegroundColorAttributeName: titleColor
                }];
        btn.configuration = cfg;
    } else {
        [btn setTitle:title forState:UIControlStateNormal];
        [btn setTitleColor:titleColor forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:fontSize weight:weight];
    }
    return btn;
}

- (void)applyButtonTitle:(UIButton *)btn
                   title:(NSString *)title
                fontSize:(CGFloat)fontSize
                  weight:(UIFontWeight)weight
                   color:(UIColor *)color
                  insets:(NSDirectionalEdgeInsets)insets {
    if (!btn) return;
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
        cfg.contentInsets = insets;
        cfg.baseForegroundColor = color;
        cfg.attributedTitle = [[NSAttributedString alloc]
            initWithString:title ?: @""
                attributes:@{
                    NSFontAttributeName: [UIFont systemFontOfSize:fontSize weight:weight],
                    NSForegroundColorAttributeName: color
                }];
        btn.configuration = cfg;
    } else {
        [btn setTitle:title forState:UIControlStateNormal];
        [btn setTitleColor:color forState:UIControlStateNormal];
    }
}

- (NSString *)activePackDisplayName {
    MRTXPackManager *pm = [MRTXPackManager shared];
    NSString *activeId = [pm activePackId];
    if (activeId.length == 0) return @"Built-in";
    for (MRTXPackInfo *p in [pm availablePacks]) {
        if ([p.packId isEqualToString:activeId]) return p.name ?: activeId;
    }
    return activeId;
}

- (void)refreshPackPickerHeader {
    UIButton *picker = self.packPickerButton;
    if (!picker) return;
    NSString *chevron = self.packListExpanded ? @"▴" : @"▾";
    NSString *title = [NSString stringWithFormat:@"%@  %@", [self activePackDisplayName], chevron];
    [self applyButtonTitle:picker
                     title:title
                  fontSize:12.5
                    weight:UIFontWeightSemibold
                     color:[UIColor whiteColor]
                    insets:NSDirectionalEdgeInsetsMake(6.0, 10.0, 6.0, 10.0)];
    picker.layer.borderColor = self.packListExpanded
        ? [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.55].CGColor
        : [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
}

- (UIButton *)makePackRowButtonWithTitle:(NSString *)title
                                subtitle:(NSString *)subtitle
                                selected:(BOOL)selected
                                     tag:(NSInteger)tag {
    UIColor *bg = selected
        ? [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.16]
        : [UIColor colorWithWhite:1.0 alpha:0.04];
    UIColor *border = selected
        ? [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.52]
        : [UIColor colorWithWhite:1.0 alpha:0.06];

    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.userInteractionEnabled = YES;
    btn.tag = tag;
    btn.backgroundColor = bg;
    btn.layer.cornerRadius = 8.0;
    btn.layer.borderWidth = selected ? 1.0 : 0.6;
    btn.layer.borderColor = border.CGColor;
    [btn addTarget:self action:@selector(onPackRowSelected:) forControlEvents:UIControlEventTouchUpInside];

    UIView *dot = [[UIView alloc] init];
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    dot.userInteractionEnabled = NO;
    dot.layer.cornerRadius = 3.5;
    dot.backgroundColor = selected ? mrtxCyanAccent() : [UIColor colorWithWhite:1.0 alpha:0.22];
    if (selected) {
        dot.layer.shadowColor = mrtxCyanAccent().CGColor;
        dot.layer.shadowOpacity = 0.85;
        dot.layer.shadowRadius = 4.0;
        dot.layer.shadowOffset = CGSizeZero;
    }

    UILabel *nameLbl = [self makeLabel:title
                                  font:[UIFont systemFontOfSize:11.5 weight:selected ? UIFontWeightSemibold : UIFontWeightMedium]
                                 color:selected ? [UIColor whiteColor] : [UIColor colorWithWhite:0.86 alpha:1.0]];
    nameLbl.userInteractionEnabled = NO;
    nameLbl.lineBreakMode = NSLineBreakByTruncatingTail;

    [btn addSubview:dot];
    [btn addSubview:nameLbl];

    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [btn.heightAnchor constraintEqualToConstant:30.0],
        [dot.leadingAnchor constraintEqualToAnchor:btn.leadingAnchor constant:10.0],
        [dot.centerYAnchor constraintEqualToAnchor:btn.centerYAnchor],
        [dot.widthAnchor constraintEqualToConstant:7.0],
        [dot.heightAnchor constraintEqualToConstant:7.0],
        [nameLbl.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:8.0],
        [nameLbl.centerYAnchor constraintEqualToAnchor:btn.centerYAnchor]
    ]];

    if (subtitle.length > 0) {
        UILabel *subLbl = [self makeLabel:subtitle
                                     font:[UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightMedium]
                                    color:selected ? mrtxCyanSoftText() : [UIColor colorWithWhite:0.55 alpha:1.0]];
        subLbl.userInteractionEnabled = NO;
        [subLbl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [btn addSubview:subLbl];
        [constraints addObjectsFromArray:@[
            [subLbl.trailingAnchor constraintEqualToAnchor:btn.trailingAnchor constant:-10.0],
            [subLbl.centerYAnchor constraintEqualToAnchor:btn.centerYAnchor],
            [nameLbl.trailingAnchor constraintLessThanOrEqualToAnchor:subLbl.leadingAnchor constant:-6.0]
        ]];
    } else {
        [constraints addObject:[nameLbl.trailingAnchor constraintEqualToAnchor:btn.trailingAnchor constant:-10.0]];
    }

    [NSLayoutConstraint activateConstraints:constraints];
    return btn;
}

- (void)rebuildInlinePackList {
    UIStackView *list = self.packListStack;
    if (!list) return;
    for (UIView *v in [list.arrangedSubviews copy]) {
        [list removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    MRTXPackManager *pm = [MRTXPackManager shared];
    NSString *activeId = [pm activePackId] ?: @"";
    NSArray<MRTXPackInfo *> *packs = [pm availablePacks] ?: @[];

    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    [ids addObject:@""];
    [list addArrangedSubview:[self makePackRowButtonWithTitle:@"Built-in"
                                                     subtitle:@"Post"
                                                     selected:(activeId.length == 0)
                                                          tag:0]];

    for (MRTXPackInfo *p in packs) {
        NSString *pid = p.packId ?: @"";
        if (pid.length == 0) continue;
        NSInteger tag = (NSInteger)ids.count;
        [ids addObject:pid];
        NSString *ver = p.version.length > 0 ? [NSString stringWithFormat:@"v%@", p.version] : @"";
        [list addArrangedSubview:[self makePackRowButtonWithTitle:(p.name ?: pid)
                                                         subtitle:ver
                                                         selected:[activeId isEqualToString:pid]
                                                              tag:tag]];
    }

    self.packRowIds = ids;
    list.hidden = !self.packListExpanded;
    [self refreshPackPickerHeader];
}

- (void)refreshStatusFooter {
    UILabel *lbl = self.statusLabel;
    if (!lbl) return;

    MRTXPackManager *pm = [MRTXPackManager shared];
    MRTXPackInfo *pack = [pm activePackInfo];
    NSString *prof = [pm activeProfileName];
    NSString *raw = self.lastRawStatus ?: @"";

    if (self.lastHasError) {
        NSString *reason = raw;
        if ([reason hasPrefix:@"Error: "]) reason = [reason substringFromIndex:7];
        if (reason.length == 0) reason = @"Compile failed";
        lbl.text = [NSString stringWithFormat:@"● Error: %@", reason];
        lbl.textColor = mrtxCoral();
    } else if (self.lastCompiling) {
        NSString *name = [self activePackDisplayName];
        lbl.text = [NSString stringWithFormat:@"● Compiling %@…", name];
        lbl.textColor = mrtxAmber();
    } else if (!pack) {
        lbl.text = @"● Built-in Post-Process";
        lbl.textColor = mrtxEmerald();
    } else if ([raw containsString:@"passes"] && [raw hasPrefix:@"Active"]) {
        lbl.text = [NSString stringWithFormat:@"● %@", raw];
        lbl.textColor = mrtxEmerald();
    } else if (prof.length > 0) {
        lbl.text = [NSString stringWithFormat:@"● Active · %@", prof];
        lbl.textColor = mrtxEmerald();
    } else {
        lbl.text = @"● Active";
        lbl.textColor = mrtxEmerald();
    }
}

- (void)rebuildProfileRowForPack:(MRTXPackInfo *)pack {
    UIView *container = self.profileContainer;
    UIStackView *row = self.profileRowStack;
    if (!container || !row) return;

    for (UIView *v in [row.arrangedSubviews copy]) {
        [row removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    if (!pack || pack.profileOrder.count == 0) {
        container.hidden = YES;
        return;
    }

    container.hidden = NO;
    NSString *curProf = [[MRTXPackManager shared] activeProfileName] ?: @"";
    for (NSUInteger i = 0; i < pack.profileOrder.count; ++i) {
        NSString *fullProf = pack.profileOrder[i];
        BOOL active = [fullProf isEqualToString:curProf];
        UIColor *bg = active
            ? [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.22]
            : [UIColor colorWithWhite:1.0 alpha:0.06];
        UIColor *border = active
            ? [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.65]
            : [UIColor colorWithWhite:1.0 alpha:0.09];
        UIColor *fg = active ? [UIColor whiteColor] : [UIColor colorWithWhite:0.74 alpha:1.0];

        UIButton *btn = [self makePlainButtonWithTitle:shortProfileLabel(fullProf)
                                              fontSize:11.0
                                                weight:active ? UIFontWeightSemibold : UIFontWeightMedium
                                               bgColor:bg
                                            titleColor:fg
                                           borderColor:border
                                          cornerRadius:8.0
                                                insets:NSDirectionalEdgeInsetsMake(4.0, 11.0, 4.0, 11.0)
                                             alignment:UIControlContentHorizontalAlignmentCenter];
        if (@available(iOS 15.0, *)) {
            UIButtonConfiguration *pc = btn.configuration;
            if (pc) {
                pc.titleLineBreakMode = NSLineBreakByClipping;
                btn.configuration = pc;
            }
        }
        btn.titleLabel.numberOfLines = 1;
        btn.titleLabel.lineBreakMode = NSLineBreakByClipping;
        [btn setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [btn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        btn.tag = (NSInteger)i;
        [btn addTarget:self action:@selector(onProfileButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [btn.heightAnchor constraintEqualToConstant:26.0].active = YES;
        [row addArrangedSubview:btn];
    }
    if (self.profileScrollView) {
        [self.profileScrollView setContentOffset:CGPointZero animated:NO];
    }
}

- (CGFloat)computeDesiredScrollHeightForPack:(MRTXPackInfo *)pack {
    CGFloat contentH = 0.0;
    if (!pack) {
        // Built-in: 4 sliders (43pt) + 1 switch (30pt) + 4 gaps (6pt) + top/bottom insets (20pt) = 246pt
        contentH = 4.0 * 43.0 + 30.0 + 4.0 * 6.0 + 20.0;
    } else {
        NSUInteger visibleCount = 0;
        for (MRTXPackOption *opt in pack.options) {
            if (opt.hidden) continue;
            if ([opt.type isEqualToString:@"bool"]) {
                contentH += 30.0;
            } else if ([opt.type isEqualToString:@"enum"] && opt.enumValues.count > 0) {
                contentH += 48.0;
            } else {
                contentH += 43.0;
            }
            visibleCount++;
        }
        if (visibleCount > 1) {
            contentH += (CGFloat)(visibleCount - 1) * 6.0;
        }
        contentH += 20.0;
    }
    if (contentH < 120.0) contentH = 120.0;
    if (contentH > 310.0) contentH = 310.0;
    return contentH;
}

- (void)applyScrollHeightForPack:(MRTXPackInfo *)pack {
    if (!self.scrollHeightConstraint) return;
    self.scrollHeightConstraint.constant = [self computeDesiredScrollHeightForPack:pack];
    // Keep scrollHeightConstraint always active so sliders can never collapse to 0pt on tab switches.
    self.scrollHeightConstraint.active = YES;
}

- (void)rebuildDynamicOptionsUI {
    UIStackView *dyn = self.dynamicStack;
    if (!dyn) return;
    for (UIView *v in [dyn.arrangedSubviews copy]) {
        [dyn removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    [self.activeBindings removeAllObjects];

    MRTXPackManager *pm = [MRTXPackManager shared];
    MRTXPackInfo *pack = [pm activePackInfo];
    [self rebuildProfileRowForPack:pack];

    if (!pack) {
        MetalRTXSettingsSnapshot s = MetalRTXMenuGetSettings();
        UILabel *bloomVal = nil, *fogVal = nil, *expVal = nil, *vibVal = nil;
        [dyn addArrangedSubview:[self makeSliderRowWithTitle:@"Bloom"
                                                         min:0.0f max:1.5f value:s.bloomIntensity isInt:NO
                                                      action:@selector(onBloomChanged:) tag:0 outValueLb:&bloomVal]];
        [dyn addArrangedSubview:[self makeSliderRowWithTitle:@"Atmospheric Fog"
                                                         min:0.0f max:1.5f value:s.fogIntensity isInt:NO
                                                      action:@selector(onFogChanged:) tag:0 outValueLb:&fogVal]];
        [dyn addArrangedSubview:[self makeSliderRowWithTitle:@"Exposure"
                                                         min:0.5f max:1.8f value:s.exposure isInt:NO
                                                      action:@selector(onExposureChanged:) tag:0 outValueLb:&expVal]];
        [dyn addArrangedSubview:[self makeSliderRowWithTitle:@"Vibrance"
                                                         min:0.0f max:1.0f value:s.vibrance isInt:NO
                                                      action:@selector(onVibranceChanged:) tag:0 outValueLb:&vibVal]];
        self.bloomValueLabel = bloomVal;
        self.fogValueLabel = fogVal;
        self.exposureValueLabel = expVal;
        self.vibranceValueLabel = vibVal;
        UISwitch *vigSw = nil;
        [dyn addArrangedSubview:[self makeSwitchRowWithTitle:@"Sharpen & Vignette"
                                                    subtitle:nil
                                                        isOn:s.vignetteSharpen
                                                       scale:0.78
                                                      action:@selector(onVignetteSharpenChanged:)
                                                         tag:0
                                                   outSwitch:&vigSw]];
    } else {
        NSDictionary<NSString *, id> *vals = [pm activeOptionValues];
        for (MRTXPackOption *opt in pack.options) {
            if (opt.hidden) continue;
            NSInteger tag = (NSInteger)self.activeBindings.count;
            id curVal = vals[opt.optionId] ?: opt.defaultVal;

            MRTXOptionBinding *binding = [[MRTXOptionBinding alloc] init];
            binding.option = opt;
            [self.activeBindings addObject:binding];

            if ([opt.type isEqualToString:@"bool"]) {
                UISwitch *sw = nil;
                [dyn addArrangedSubview:[self makeSwitchRowWithTitle:opt.label
                                                            subtitle:nil
                                                                isOn:[curVal boolValue]
                                                               scale:0.78
                                                              action:@selector(onPackBoolChanged:)
                                                                 tag:tag
                                                           outSwitch:&sw]];
            } else if ([opt.type isEqualToString:@"enum"] && opt.enumValues.count > 0) {
                UILabel *eLbl = [self makeLabel:opt.label
                                           font:[UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium]
                                          color:[UIColor colorWithWhite:0.90 alpha:1.0]];
                [dyn addArrangedSubview:eLbl];
                UISegmentedControl *eSeg = [[UISegmentedControl alloc] initWithItems:opt.enumValues];
                eSeg.translatesAutoresizingMaskIntoConstraints = NO;
                NSInteger idx = [curVal integerValue];
                if (idx >= 0 && idx < (NSInteger)opt.enumValues.count) eSeg.selectedSegmentIndex = idx;
                eSeg.tag = tag;
                eSeg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
                eSeg.selectedSegmentTintColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.28];
                [eSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.82 alpha:1.0],
                                               NSFontAttributeName: [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium]}
                                    forState:UIControlStateNormal];
                [eSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor],
                                               NSFontAttributeName: [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold]}
                                    forState:UIControlStateSelected];
                [eSeg addTarget:self action:@selector(onPackEnumChanged:) forControlEvents:UIControlEventValueChanged];
                [dyn addArrangedSubview:eSeg];
                [eSeg.heightAnchor constraintEqualToConstant:26.0].active = YES;
            } else {
                float minV = (float)opt.minVal;
                float maxV = (float)(opt.maxVal > opt.minVal ? opt.maxVal : opt.minVal + 1.0);
                float fVal = clampf([curVal floatValue], minV, maxV);
                BOOL isInt = [opt.type isEqualToString:@"int"];
                UILabel *valLbl = nil;
                [dyn addArrangedSubview:[self makeSliderRowWithTitle:opt.label
                                                                 min:minV
                                                                 max:maxV
                                                               value:fVal
                                                               isInt:isInt
                                                              action:@selector(onPackSliderChanged:)
                                                                 tag:tag
                                                          outValueLb:&valLbl]];
                binding.valueLabel = valLbl;
            }
        }
    }

    [self applyScrollHeightForPack:pack];
    if (self.optionsScrollView) {
        [self.optionsScrollView setContentOffset:CGPointZero animated:NO];
        [self.optionsScrollView setNeedsLayout];
    }
    [self refreshStatusFooter];
    if (self.panelView && !self.panelView.hidden) {
        [self.panelView.superview layoutIfNeeded];
    }
}

- (void)installIntoWindow:(UIWindow *)window {
    if (!window || self.pillButton != nil) return;
    self.hostWindow = window;
    MetalRTXMenuLoadSettings();
    MetalRTXSettingsSnapshot s = MetalRTXMenuGetSettings();
    UILayoutGuide *safe = window.safeAreaLayoutGuide;

    // 1. Draggable floating capsule pill ("MRTX · 60") with live FPS status dot.
    UIButton *pillBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    pillBtn.translatesAutoresizingMaskIntoConstraints = NO;
    pillBtn.backgroundColor = [UIColor colorWithRed:14.0/255.0 green:17.0/255.0 blue:23.0/255.0 alpha:0.90];
    pillBtn.layer.cornerRadius = 15.0;
    pillBtn.layer.borderWidth = 1.0;
    pillBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    pillBtn.layer.shadowColor = [UIColor blackColor].CGColor;
    pillBtn.layer.shadowOpacity = 0.35;
    pillBtn.layer.shadowRadius = 8.0;
    pillBtn.layer.shadowOffset = CGSizeMake(0.0, 3.0);
    pillBtn.layer.zPosition = 9999.0;
    pillBtn.accessibilityLabel = kMRTXVersionBanner;
    [pillBtn addTarget:self action:@selector(onTogglePanel:) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPillPanned:)];
    pan.cancelsTouchesInView = YES;
    [pillBtn addGestureRecognizer:pan];

    UIView *fpsDot = [[UIView alloc] init];
    fpsDot.translatesAutoresizingMaskIntoConstraints = NO;
    fpsDot.userInteractionEnabled = NO;
    fpsDot.layer.cornerRadius = 3.5;
    fpsDot.backgroundColor = [UIColor colorWithWhite:0.58 alpha:1.0];

    UILabel *pillLbl = [self makeLabel:@"MRTX · -- [Standard]"
                                  font:[UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightSemibold]
                                 color:[UIColor colorWithWhite:0.96 alpha:1.0]];
    pillLbl.userInteractionEnabled = NO;
    pillLbl.textAlignment = NSTextAlignmentCenter;

    [pillBtn addSubview:fpsDot];
    [pillBtn addSubview:pillLbl];
    [window addSubview:pillBtn];
    self.pillButton = pillBtn;
    self.pillDotView = fpsDot;
    self.pillFpsLabel = pillLbl;

    [NSLayoutConstraint activateConstraints:@[
        [fpsDot.leadingAnchor constraintEqualToAnchor:pillBtn.leadingAnchor constant:10.0],
        [fpsDot.centerYAnchor constraintEqualToAnchor:pillBtn.centerYAnchor],
        [fpsDot.widthAnchor constraintEqualToConstant:7.0],
        [fpsDot.heightAnchor constraintEqualToConstant:7.0],
        [pillLbl.leadingAnchor constraintEqualToAnchor:fpsDot.trailingAnchor constant:6.0],
        [pillLbl.trailingAnchor constraintEqualToAnchor:pillBtn.trailingAnchor constant:-11.0],
        [pillLbl.centerYAnchor constraintEqualToAnchor:pillBtn.centerYAnchor]
    ]];

    // 2. Translucent obsidian panel (ZERO blur views -> 0.0 ms GPU overhead).
    UIView *panel = [[UIView alloc] init];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.hidden = YES;
    panel.userInteractionEnabled = YES;
    panel.accessibilityLabel = kMRTXVersionBanner;
    panel.backgroundColor = [UIColor colorWithRed:14.0/255.0 green:17.0/255.0 blue:23.0/255.0 alpha:0.92];
    panel.layer.cornerRadius = 18.0;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    panel.layer.shadowColor = [UIColor blackColor].CGColor;
    panel.layer.shadowOpacity = 0.45;
    panel.layer.shadowRadius = 18.0;
    panel.layer.shadowOffset = CGSizeMake(0.0, 8.0);
    panel.layer.zPosition = 10000.0;
    [window addSubview:panel];
    self.panelView = panel;

    UIStackView *rootStack = [[UIStackView alloc] init];
    rootStack.translatesAutoresizingMaskIntoConstraints = NO;
    rootStack.userInteractionEnabled = YES;
    rootStack.axis = UILayoutConstraintAxisVertical;
    rootStack.spacing = 10.0;
    [panel addSubview:rootStack];

    // 2a. Header Row: MetalRTX [v0.4.4] | [Shaders UISwitch] [✕]
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    header.userInteractionEnabled = YES;

    UILabel *brand = [self makeLabel:@"MetalRTX"
                                font:[UIFont systemFontOfSize:16.0 weight:UIFontWeightBold]
                               color:[UIColor whiteColor]];

    UIView *badge = [[UIView alloc] init];
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    badge.backgroundColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.16];
    badge.layer.cornerRadius = 8.0;
    badge.layer.borderWidth = 0.75;
    badge.layer.borderColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.38].CGColor;
    UILabel *badgeLbl = [self makeLabel:kMRTXVersionBadge
                                   font:[UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightBold]
                                  color:mrtxCyanSoftText()];
    [badge addSubview:badgeLbl];

    UISwitch *masterSw = [[UISwitch alloc] init];
    masterSw.translatesAutoresizingMaskIntoConstraints = NO;
    masterSw.on = s.shadersEnabled;
    masterSw.onTintColor = mrtxCyanAccent();
    masterSw.transform = CGAffineTransformMakeScale(0.82, 0.82);
    [masterSw addTarget:self action:@selector(onShadersChanged:) forControlEvents:UIControlEventValueChanged];
    self.masterSwitch = masterSw;

    UIButton *closeBtn = [self makePlainButtonWithTitle:@"✕"
                                               fontSize:12.0
                                                 weight:UIFontWeightBold
                                                bgColor:[UIColor colorWithWhite:1.0 alpha:0.08]
                                             titleColor:[UIColor colorWithWhite:0.84 alpha:1.0]
                                            borderColor:[UIColor colorWithWhite:1.0 alpha:0.10]
                                           cornerRadius:13.0
                                                 insets:NSDirectionalEdgeInsetsZero
                                              alignment:UIControlContentHorizontalAlignmentCenter];
    [closeBtn addTarget:self action:@selector(onTogglePanel:) forControlEvents:UIControlEventTouchUpInside];

    [header addSubview:brand];
    [header addSubview:badge];
    [header addSubview:masterSw];
    [header addSubview:closeBtn];
    [NSLayoutConstraint activateConstraints:@[
        [brand.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [brand.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [badge.leadingAnchor constraintEqualToAnchor:brand.trailingAnchor constant:7.0],
        [badge.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [badgeLbl.topAnchor constraintEqualToAnchor:badge.topAnchor constant:2.0],
        [badgeLbl.bottomAnchor constraintEqualToAnchor:badge.bottomAnchor constant:-2.0],
        [badgeLbl.leadingAnchor constraintEqualToAnchor:badge.leadingAnchor constant:6.0],
        [badgeLbl.trailingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:-6.0],
        [closeBtn.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [closeBtn.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [closeBtn.widthAnchor constraintEqualToConstant:26.0],
        [closeBtn.heightAnchor constraintEqualToConstant:26.0],
        [masterSw.trailingAnchor constraintEqualToAnchor:closeBtn.leadingAnchor constant:-6.0],
        [masterSw.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [header.heightAnchor constraintEqualToConstant:28.0]
    ]];
    [rootStack addArrangedSubview:header];

    // 2b. Pack Card: plain-UIButton inline picker + reload + collapsible list + 1-line status footer.
    UIView *packCard = [[UIView alloc] init];
    packCard.translatesAutoresizingMaskIntoConstraints = NO;
    packCard.userInteractionEnabled = YES;
    packCard.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.055];
    packCard.layer.cornerRadius = 12.0;
    packCard.layer.borderWidth = 0.75;
    packCard.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.09].CGColor;

    UIStackView *cardStack = [[UIStackView alloc] init];
    cardStack.translatesAutoresizingMaskIntoConstraints = NO;
    cardStack.userInteractionEnabled = YES;
    cardStack.axis = UILayoutConstraintAxisVertical;
    cardStack.spacing = 7.0;
    [packCard addSubview:cardStack];

    UIView *pickerRow = [[UIView alloc] init];
    pickerRow.translatesAutoresizingMaskIntoConstraints = NO;
    pickerRow.userInteractionEnabled = YES;

    UIButton *picker = [self makePlainButtonWithTitle:@"Built-in  ▾"
                                             fontSize:12.5
                                               weight:UIFontWeightSemibold
                                              bgColor:[UIColor colorWithWhite:1.0 alpha:0.07]
                                           titleColor:[UIColor whiteColor]
                                          borderColor:[UIColor colorWithWhite:1.0 alpha:0.12]
                                         cornerRadius:9.0
                                               insets:NSDirectionalEdgeInsetsMake(6.0, 10.0, 6.0, 10.0)
                                            alignment:UIControlContentHorizontalAlignmentLeft];
    [picker addTarget:self action:@selector(onPackPickerTapped:) forControlEvents:UIControlEventTouchUpInside];
    self.packPickerButton = picker;

    UIButton *reloadBtn = [self makePlainButtonWithTitle:@"↻"
                                                fontSize:14.0
                                                  weight:UIFontWeightSemibold
                                                 bgColor:[UIColor colorWithWhite:1.0 alpha:0.08]
                                              titleColor:[UIColor colorWithWhite:0.92 alpha:1.0]
                                             borderColor:[UIColor colorWithWhite:1.0 alpha:0.12]
                                            cornerRadius:9.0
                                                  insets:NSDirectionalEdgeInsetsZero
                                               alignment:UIControlContentHorizontalAlignmentCenter];
    [reloadBtn addTarget:self action:@selector(onReloadPacks:) forControlEvents:UIControlEventTouchUpInside];

    [pickerRow addSubview:picker];
    [pickerRow addSubview:reloadBtn];
    [NSLayoutConstraint activateConstraints:@[
        [picker.topAnchor constraintEqualToAnchor:pickerRow.topAnchor],
        [picker.bottomAnchor constraintEqualToAnchor:pickerRow.bottomAnchor],
        [picker.leadingAnchor constraintEqualToAnchor:pickerRow.leadingAnchor],
        [picker.trailingAnchor constraintEqualToAnchor:reloadBtn.leadingAnchor constant:-6.0],
        [reloadBtn.topAnchor constraintEqualToAnchor:pickerRow.topAnchor],
        [reloadBtn.bottomAnchor constraintEqualToAnchor:pickerRow.bottomAnchor],
        [reloadBtn.trailingAnchor constraintEqualToAnchor:pickerRow.trailingAnchor],
        [reloadBtn.widthAnchor constraintEqualToConstant:32.0],
        [pickerRow.heightAnchor constraintEqualToConstant:32.0]
    ]];
    [cardStack addArrangedSubview:pickerRow];

    UIStackView *packList = [[UIStackView alloc] init];
    packList.translatesAutoresizingMaskIntoConstraints = NO;
    packList.userInteractionEnabled = YES;
    packList.axis = UILayoutConstraintAxisVertical;
    packList.spacing = 5.0;
    packList.hidden = YES;
    [cardStack addArrangedSubview:packList];
    self.packListStack = packList;

    UILabel *statusLbl = [self makeLabel:@"● Built-in Post-Process"
                                    font:[UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold]
                                   color:mrtxEmerald()];
    statusLbl.numberOfLines = 1;
    statusLbl.adjustsFontSizeToFitWidth = YES;
    statusLbl.minimumScaleFactor = 0.78;
    statusLbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [cardStack addArrangedSubview:statusLbl];
    self.statusLabel = statusLbl;

    [NSLayoutConstraint activateConstraints:@[
        [cardStack.topAnchor constraintEqualToAnchor:packCard.topAnchor constant:10.0],
        [cardStack.bottomAnchor constraintEqualToAnchor:packCard.bottomAnchor constant:-10.0],
        [cardStack.leadingAnchor constraintEqualToAnchor:packCard.leadingAnchor constant:10.0],
        [cardStack.trailingAnchor constraintEqualToAnchor:packCard.trailingAnchor constant:-10.0]
    ]];
    [rootStack addArrangedSubview:packCard];

    // 2c. 2-Tab Switcher: Shaders | Performance
    UISegmentedControl *tabs = [[UISegmentedControl alloc] initWithItems:@[@"Shaders", @"Performance"]];
    tabs.translatesAutoresizingMaskIntoConstraints = NO;
    tabs.selectedSegmentIndex = 0;
    tabs.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    tabs.selectedSegmentTintColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.24];
    [tabs setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.70 alpha:1.0],
                                   NSFontAttributeName: [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium]}
                        forState:UIControlStateNormal];
    [tabs setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor],
                                   NSFontAttributeName: [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold]}
                        forState:UIControlStateSelected];
    [tabs addTarget:self action:@selector(onTabChanged:) forControlEvents:UIControlEventValueChanged];
    [tabs.heightAnchor constraintEqualToConstant:30.0].active = YES;
    [rootStack addArrangedSubview:tabs];
    self.tabSwitch = tabs;

    // 2d. Shaders Tab
    UIStackView *shadersTab = [[UIStackView alloc] init];
    shadersTab.translatesAutoresizingMaskIntoConstraints = NO;
    shadersTab.userInteractionEnabled = YES;
    shadersTab.axis = UILayoutConstraintAxisVertical;
    shadersTab.spacing = 8.0;
    self.shadersTabStack = shadersTab;

    UIView *profContainer = [[UIView alloc] init];
    profContainer.translatesAutoresizingMaskIntoConstraints = NO;
    profContainer.userInteractionEnabled = YES;

    UIScrollView *profScroll = [[UIScrollView alloc] init];
    profScroll.translatesAutoresizingMaskIntoConstraints = NO;
    profScroll.userInteractionEnabled = YES;
    profScroll.showsHorizontalScrollIndicator = NO;
    profScroll.showsVerticalScrollIndicator = NO;
    profScroll.alwaysBounceHorizontal = YES;
    profScroll.alwaysBounceVertical = NO;
    profScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [profContainer addSubview:profScroll];

    UIStackView *profRow = [[UIStackView alloc] init];
    profRow.translatesAutoresizingMaskIntoConstraints = NO;
    profRow.userInteractionEnabled = YES;
    profRow.axis = UILayoutConstraintAxisHorizontal;
    profRow.distribution = UIStackViewDistributionFill;
    profRow.alignment = UIStackViewAlignmentCenter;
    profRow.spacing = 6.0;
    [profScroll addSubview:profRow];

    [NSLayoutConstraint activateConstraints:@[
        [profScroll.topAnchor constraintEqualToAnchor:profContainer.topAnchor],
        [profScroll.bottomAnchor constraintEqualToAnchor:profContainer.bottomAnchor],
        [profScroll.leadingAnchor constraintEqualToAnchor:profContainer.leadingAnchor],
        [profScroll.trailingAnchor constraintEqualToAnchor:profContainer.trailingAnchor],
        [profScroll.heightAnchor constraintEqualToConstant:28.0],
        [profRow.topAnchor constraintEqualToAnchor:profScroll.contentLayoutGuide.topAnchor],
        [profRow.bottomAnchor constraintEqualToAnchor:profScroll.contentLayoutGuide.bottomAnchor],
        [profRow.leadingAnchor constraintEqualToAnchor:profScroll.contentLayoutGuide.leadingAnchor],
        [profRow.trailingAnchor constraintEqualToAnchor:profScroll.contentLayoutGuide.trailingAnchor],
        [profRow.heightAnchor constraintEqualToAnchor:profScroll.frameLayoutGuide.heightAnchor]
    ]];
    [shadersTab addArrangedSubview:profContainer];
    self.profileContainer = profContainer;
    self.profileScrollView = profScroll;
    self.profileRowStack = profRow;

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.userInteractionEnabled = YES;
    scroll.clipsToBounds = YES;
    scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    scroll.showsVerticalScrollIndicator = YES;
    scroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    scroll.alwaysBounceVertical = NO;
    self.optionsScrollView = scroll;

    UIStackView *dynStack = [[UIStackView alloc] init];
    dynStack.translatesAutoresizingMaskIntoConstraints = NO;
    dynStack.userInteractionEnabled = YES;
    dynStack.axis = UILayoutConstraintAxisVertical;
    dynStack.spacing = 6.0;
    [scroll addSubview:dynStack];
    self.dynamicStack = dynStack;

    NSLayoutConstraint *scrollH = [scroll.heightAnchor constraintEqualToConstant:304.0];
    scrollH.priority = UILayoutPriorityDefaultHigh;
    scrollH.active = YES;
    self.scrollHeightConstraint = scrollH;

    [NSLayoutConstraint activateConstraints:@[
        [dynStack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:6.0],
        [dynStack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-14.0],
        [dynStack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [dynStack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [dynStack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor]
    ]];
    [shadersTab addArrangedSubview:scroll];
    [rootStack addArrangedSubview:shadersTab];

    // 2e. Performance Tab inside a lightweight scroll container so labels never clip/overlap on any screen height.
    UIScrollView *perfScroll = [[UIScrollView alloc] init];
    perfScroll.translatesAutoresizingMaskIntoConstraints = NO;
    perfScroll.userInteractionEnabled = YES;
    perfScroll.showsVerticalScrollIndicator = YES;
    perfScroll.alwaysBounceVertical = NO;
    perfScroll.clipsToBounds = YES;
    perfScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    perfScroll.hidden = YES;
    self.perfScrollView = perfScroll;

    UIStackView *perfTab = [[UIStackView alloc] init];
    perfTab.translatesAutoresizingMaskIntoConstraints = NO;
    perfTab.userInteractionEnabled = YES;
    perfTab.axis = UILayoutConstraintAxisVertical;
    perfTab.distribution = UIStackViewDistributionFill;
    perfTab.spacing = 10.0;
    perfTab.hidden = YES;
    self.perfTabStack = perfTab;

    [perfScroll addSubview:perfTab];
    NSLayoutConstraint *perfMatchH = [perfScroll.heightAnchor constraintEqualToAnchor:perfTab.heightAnchor constant:6.0];
    perfMatchH.priority = UILayoutPriorityDefaultHigh;
    [perfScroll setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
    [NSLayoutConstraint activateConstraints:@[
        [perfTab.topAnchor constraintEqualToAnchor:perfScroll.contentLayoutGuide.topAnchor constant:2.0],
        [perfTab.bottomAnchor constraintEqualToAnchor:perfScroll.contentLayoutGuide.bottomAnchor constant:-4.0],
        [perfTab.leadingAnchor constraintEqualToAnchor:perfScroll.contentLayoutGuide.leadingAnchor],
        [perfTab.trailingAnchor constraintEqualToAnchor:perfScroll.contentLayoutGuide.trailingAnchor],
        [perfTab.widthAnchor constraintEqualToAnchor:perfScroll.frameLayoutGuide.widthAnchor],
        perfMatchH
    ]];

    UIView *scaleSection = [[UIView alloc] init];
    scaleSection.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *scaleLbl = [self makeLabel:@"Render Scale"
                                   font:[UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium]
                                  color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    [scaleLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [scaleLbl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[@"100%", @"75%", @"65%"]];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    if (s.renderScale < 0.70f) seg.selectedSegmentIndex = 2;
    else if (s.renderScale < 0.88f) seg.selectedSegmentIndex = 1;
    else seg.selectedSegmentIndex = 0;
    seg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    seg.selectedSegmentTintColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.28];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.76 alpha:1.0],
                                  NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightMedium]}
                       forState:UIControlStateNormal];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor],
                                  NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightSemibold]}
                       forState:UIControlStateSelected];
    [seg addTarget:self action:@selector(onScaleChanged:) forControlEvents:UIControlEventValueChanged];
    [scaleSection addSubview:scaleLbl];
    [scaleSection addSubview:seg];
    [NSLayoutConstraint activateConstraints:@[
        [scaleLbl.topAnchor constraintEqualToAnchor:scaleSection.topAnchor],
        [scaleLbl.leadingAnchor constraintEqualToAnchor:scaleSection.leadingAnchor],
        [scaleLbl.trailingAnchor constraintEqualToAnchor:scaleSection.trailingAnchor],
        [seg.topAnchor constraintEqualToAnchor:scaleLbl.bottomAnchor constant:6.0],
        [seg.leadingAnchor constraintEqualToAnchor:scaleSection.leadingAnchor],
        [seg.trailingAnchor constraintEqualToAnchor:scaleSection.trailingAnchor],
        [seg.bottomAnchor constraintEqualToAnchor:scaleSection.bottomAnchor],
        [seg.heightAnchor constraintEqualToConstant:30.0]
    ]];
    [perfTab addArrangedSubview:scaleSection];
    self.scaleControl = seg;

    UISwitch *fxSw = nil;
    [perfTab addArrangedSubview:[self makeSwitchRowWithTitle:@"MetalFX Spatial"
                                                    subtitle:@"Optional hardware upscaler (default CAS)"
                                                        isOn:s.useMetalFXSpatial
                                                       scale:0.80
                                                      action:@selector(onMetalFXChanged:)
                                                         tag:0
                                                   outSwitch:&fxSw]];
    self.metalFXSwitch = fxSw;

    // Global exposure/gain & soft tonemap for converted HDR .mclpack packs (e.g. SEUS v11).
    UILabel *packExpVal = nil;
    UIView *packExpRow = [self makeSliderRowWithTitle:@"Pack Exposure"
                                                  min:0.01f max:2.50f value:s.packExposureGain isInt:NO
                                               action:@selector(onPackExposureChanged:) tag:0
                                           outValueLb:&packExpVal];
    self.packExposureValueLabel = packExpVal;
    for (UIView *sub in packExpRow.subviews) {
        if ([sub isKindOfClass:[UISlider class]]) {
            self.packExposureSlider = (UISlider *)sub;
            break;
        }
    }
    [perfTab addArrangedSubview:packExpRow];

    UISwitch *tmSw = nil;
    [perfTab addArrangedSubview:[self makeSwitchRowWithTitle:@"Soft Tonemap"
                                                    subtitle:@"Reinhard rolloff for HDR packs"
                                                        isOn:s.packSoftTonemap
                                                       scale:0.80
                                                      action:@selector(onPackSoftTonemapChanged:)
                                                         tag:0
                                                   outSwitch:&tmSw]];
    self.packSoftTonemapSwitch = tmSw;

    // Live Environment overrides (Weather & Time) for testing v0.5 lighting/wetness on-device.
    UIView *weatherSection = [[UIView alloc] init];
    weatherSection.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *weatherLbl = [self makeLabel:@"Weather Override"
                                     font:[UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium]
                                    color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    [weatherLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [weatherLbl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    UISegmentedControl *weatherSeg = [[UISegmentedControl alloc] initWithItems:@[@"Auto", @"Clear", @"Rain", @"Storm"]];
    weatherSeg.translatesAutoresizingMaskIntoConstraints = NO;
    weatherSeg.selectedSegmentIndex = (s.weatherOverride >= 0 && s.weatherOverride <= 3) ? s.weatherOverride : 0;
    weatherSeg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    weatherSeg.selectedSegmentTintColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.28];
    [weatherSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.76 alpha:1.0],
                                         NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium]}
                              forState:UIControlStateNormal];
    [weatherSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor],
                                         NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold]}
                              forState:UIControlStateSelected];
    [weatherSeg addTarget:self action:@selector(onWeatherChanged:) forControlEvents:UIControlEventValueChanged];
    [weatherSection addSubview:weatherLbl];
    [weatherSection addSubview:weatherSeg];
    [NSLayoutConstraint activateConstraints:@[
        [weatherLbl.topAnchor constraintEqualToAnchor:weatherSection.topAnchor constant:2.0],
        [weatherLbl.leadingAnchor constraintEqualToAnchor:weatherSection.leadingAnchor],
        [weatherLbl.trailingAnchor constraintEqualToAnchor:weatherSection.trailingAnchor],
        [weatherSeg.topAnchor constraintEqualToAnchor:weatherLbl.bottomAnchor constant:6.0],
        [weatherSeg.leadingAnchor constraintEqualToAnchor:weatherSection.leadingAnchor],
        [weatherSeg.trailingAnchor constraintEqualToAnchor:weatherSection.trailingAnchor],
        [weatherSeg.bottomAnchor constraintEqualToAnchor:weatherSection.bottomAnchor],
        [weatherSeg.heightAnchor constraintEqualToConstant:28.0]
    ]];
    [perfTab addArrangedSubview:weatherSection];
    self.weatherControl = weatherSeg;

    UIView *timeSection = [[UIView alloc] init];
    timeSection.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *timeLbl = [self makeLabel:@"Time Override"
                                  font:[UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium]
                                 color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    [timeLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [timeLbl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    UISegmentedControl *timeSeg = [[UISegmentedControl alloc] initWithItems:@[@"Auto", @"Noon", @"Sunset", @"Night"]];
    timeSeg.translatesAutoresizingMaskIntoConstraints = NO;
    timeSeg.selectedSegmentIndex = (s.timeOverride >= 0 && s.timeOverride <= 3) ? s.timeOverride : 0;
    timeSeg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    timeSeg.selectedSegmentTintColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.28];
    [timeSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.76 alpha:1.0],
                                      NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium]}
                           forState:UIControlStateNormal];
    [timeSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor],
                                      NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold]}
                           forState:UIControlStateSelected];
    [timeSeg addTarget:self action:@selector(onTimeChanged:) forControlEvents:UIControlEventValueChanged];
    [timeSection addSubview:timeLbl];
    [timeSection addSubview:timeSeg];
    [NSLayoutConstraint activateConstraints:@[
        [timeLbl.topAnchor constraintEqualToAnchor:timeSection.topAnchor constant:2.0],
        [timeLbl.leadingAnchor constraintEqualToAnchor:timeSection.leadingAnchor],
        [timeLbl.trailingAnchor constraintEqualToAnchor:timeSection.trailingAnchor],
        [timeSeg.topAnchor constraintEqualToAnchor:timeLbl.bottomAnchor constant:6.0],
        [timeSeg.leadingAnchor constraintEqualToAnchor:timeSection.leadingAnchor],
        [timeSeg.trailingAnchor constraintEqualToAnchor:timeSection.trailingAnchor],
        [timeSeg.bottomAnchor constraintEqualToAnchor:timeSection.bottomAnchor],
        [timeSeg.heightAnchor constraintEqualToConstant:28.0]
    ]];
    [perfTab addArrangedSubview:timeSection];
    self.timeControl = timeSeg;

    UISwitch *ssSw = nil;
    [perfTab addArrangedSubview:[self makeSwitchRowWithTitle:@"SS Shadows"
                                                    subtitle:@"Half-res sun contact shadows"
                                                        isOn:s.ssShadowsEnabled
                                                       scale:0.80
                                                      action:@selector(onSSShadowsChanged:)
                                                         tag:0
                                                   outSwitch:&ssSw]];
    self.ssShadowsSwitch = ssSw;

    UISwitch *vvSw = nil;
    [perfTab addArrangedSubview:[self makeSwitchRowWithTitle:@"VV Shadow Bridge"
                                                    subtitle:@"Bind VV cascade 0 (experimental)"
                                                        isOn:s.vvShadowBridgeEnabled
                                                       scale:0.80
                                                      action:@selector(onVVShadowBridgeChanged:)
                                                         tag:0
                                                   outSwitch:&vvSw]];
    self.vvShadowSwitch = vvSw;

    UISwitch *skipVVSw = nil;
    [perfTab addArrangedSubview:[self makeSwitchRowWithTitle:@"Skip Redundant VV"
                                                    subtitle:@"Skip deferred/bloom when Java pack active"
                                                        isOn:s.skipRedundantVVPasses
                                                       scale:0.80
                                                      action:@selector(onSkipRedundantVVChanged:)
                                                         tag:0
                                                   outSwitch:&skipVVSw]];
    self.skipRedundantVVSwitch = skipVVSw;

    UIView *vvDbgSection = [[UIView alloc] init];
    vvDbgSection.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *vvDbgLbl = [self makeLabel:@"VV Debug View"
                                   font:[UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium]
                                  color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    [vvDbgLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [vvDbgLbl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    UISegmentedControl *vvDbgSeg = [[UISegmentedControl alloc] initWithItems:@[@"Off", @"Albedo", @"Normals", @"Depth", @"Shadow0", @"Lit/Alb"]];
    vvDbgSeg.translatesAutoresizingMaskIntoConstraints = NO;
    vvDbgSeg.apportionsSegmentWidthsByContent = YES;
    vvDbgSeg.selectedSegmentIndex = (s.vvDebugView >= 0 && s.vvDebugView <= 5) ? s.vvDebugView : 0;
    vvDbgSeg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    vvDbgSeg.selectedSegmentTintColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.28];
    [vvDbgSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.76 alpha:1.0],
                                       NSFontAttributeName: [UIFont systemFontOfSize:9.5 weight:UIFontWeightMedium]}
                            forState:UIControlStateNormal];
    [vvDbgSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor],
                                       NSFontAttributeName: [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold]}
                            forState:UIControlStateSelected];
    [vvDbgSeg addTarget:self action:@selector(onVVDebugViewChanged:) forControlEvents:UIControlEventValueChanged];
    [vvDbgSection addSubview:vvDbgLbl];
    [vvDbgSection addSubview:vvDbgSeg];
    [NSLayoutConstraint activateConstraints:@[
        [vvDbgLbl.topAnchor constraintEqualToAnchor:vvDbgSection.topAnchor constant:2.0],
        [vvDbgLbl.leadingAnchor constraintEqualToAnchor:vvDbgSection.leadingAnchor],
        [vvDbgLbl.trailingAnchor constraintEqualToAnchor:vvDbgSection.trailingAnchor],
        [vvDbgSeg.topAnchor constraintEqualToAnchor:vvDbgLbl.bottomAnchor constant:6.0],
        [vvDbgSeg.leadingAnchor constraintEqualToAnchor:vvDbgSection.leadingAnchor],
        [vvDbgSeg.trailingAnchor constraintEqualToAnchor:vvDbgSection.trailingAnchor],
        [vvDbgSeg.bottomAnchor constraintEqualToAnchor:vvDbgSection.bottomAnchor],
        [vvDbgSeg.heightAnchor constraintEqualToConstant:28.0]
    ]];
    [perfTab addArrangedSubview:vvDbgSection];
    self.vvDebugControl = vvDbgSeg;

    UIView *dimSection = [[UIView alloc] init];
    dimSection.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *dimLbl = [self makeLabel:@"Dimension Override"
                                 font:[UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium]
                                color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    [dimLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [dimLbl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    UISegmentedControl *dimSeg = [[UISegmentedControl alloc] initWithItems:@[@"Auto", @"OW", @"Nether", @"End"]];
    dimSeg.translatesAutoresizingMaskIntoConstraints = NO;
    dimSeg.selectedSegmentIndex = (s.dimensionOverride >= 0 && s.dimensionOverride <= 3) ? s.dimensionOverride : 0;
    dimSeg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    dimSeg.selectedSegmentTintColor = [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.28];
    [dimSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.76 alpha:1.0],
                                     NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium]}
                          forState:UIControlStateNormal];
    [dimSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor],
                                     NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold]}
                          forState:UIControlStateSelected];
    [dimSeg addTarget:self action:@selector(onDimensionChanged:) forControlEvents:UIControlEventValueChanged];
    [dimSection addSubview:dimLbl];
    [dimSection addSubview:dimSeg];
    [NSLayoutConstraint activateConstraints:@[
        [dimLbl.topAnchor constraintEqualToAnchor:dimSection.topAnchor constant:2.0],
        [dimLbl.leadingAnchor constraintEqualToAnchor:dimSection.leadingAnchor],
        [dimLbl.trailingAnchor constraintEqualToAnchor:dimSection.trailingAnchor],
        [dimSeg.topAnchor constraintEqualToAnchor:dimLbl.bottomAnchor constant:6.0],
        [dimSeg.leadingAnchor constraintEqualToAnchor:dimSection.leadingAnchor],
        [dimSeg.trailingAnchor constraintEqualToAnchor:dimSection.trailingAnchor],
        [dimSeg.bottomAnchor constraintEqualToAnchor:dimSection.bottomAnchor],
        [dimSeg.heightAnchor constraintEqualToConstant:28.0]
    ]];
    [perfTab addArrangedSubview:dimSection];
    self.dimensionControl = dimSeg;

    UIView *actionDivider = [[UIView alloc] init];
    actionDivider.translatesAutoresizingMaskIntoConstraints = NO;
    actionDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
    [actionDivider.heightAnchor constraintEqualToConstant:1.0].active = YES;
    [perfTab addArrangedSubview:actionDivider];

    UIStackView *actionRow = [[UIStackView alloc] init];
    actionRow.translatesAutoresizingMaskIntoConstraints = NO;
    actionRow.axis = UILayoutConstraintAxisHorizontal;
    actionRow.distribution = UIStackViewDistributionFillEqually;
    actionRow.spacing = 8.0;

    UIButton *resetBtn = [self makePlainButtonWithTitle:@"Reset Defaults"
                                               fontSize:11.5
                                                 weight:UIFontWeightSemibold
                                                bgColor:[UIColor colorWithWhite:1.0 alpha:0.08]
                                             titleColor:[UIColor colorWithWhite:0.90 alpha:1.0]
                                            borderColor:[UIColor colorWithWhite:1.0 alpha:0.12]
                                           cornerRadius:10.0
                                                 insets:NSDirectionalEdgeInsetsMake(6.0, 8.0, 6.0, 8.0)
                                              alignment:UIControlContentHorizontalAlignmentCenter];
    [resetBtn addTarget:self action:@selector(onResetDefaultsTapped:) forControlEvents:UIControlEventTouchUpInside];

    UIButton *dumpBtn = [self makePlainButtonWithTitle:@"Dump Frame"
                                              fontSize:11.5
                                                weight:UIFontWeightSemibold
                                               bgColor:[UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.14]
                                            titleColor:mrtxCyanSoftText()
                                           borderColor:[UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:0.35]
                                          cornerRadius:10.0
                                                insets:NSDirectionalEdgeInsetsMake(6.0, 8.0, 6.0, 8.0)
                                             alignment:UIControlContentHorizontalAlignmentCenter];
    [dumpBtn addTarget:self action:@selector(onDumpTapped:) forControlEvents:UIControlEventTouchUpInside];
    self.dumpButton = dumpBtn;

    [resetBtn.heightAnchor constraintEqualToConstant:32.0].active = YES;
    [dumpBtn.heightAnchor constraintEqualToConstant:32.0].active = YES;
    [actionRow addArrangedSubview:resetBtn];
    [actionRow addArrangedSubview:dumpBtn];
    [perfTab addArrangedSubview:actionRow];
    [rootStack addArrangedSubview:perfScroll];

    // Pill position constraints (draggable with safe-area clamping).
    NSLayoutConstraint *pillTop = [pillBtn.topAnchor constraintEqualToAnchor:safe.topAnchor constant:48.0];
    NSLayoutConstraint *pillTrail = [pillBtn.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12.0];
    self.pillTopConstraint = pillTop;
    self.pillTrailingConstraint = pillTrail;

    // Preferred panel anchor hugs the pill while hard constraints keep it inside the safe area.
    NSLayoutConstraint *panelPrefTop = [panel.topAnchor constraintEqualToAnchor:pillBtn.bottomAnchor constant:8.0];
    panelPrefTop.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *panelPrefTrail = [panel.trailingAnchor constraintEqualToAnchor:pillBtn.trailingAnchor];
    panelPrefTrail.priority = UILayoutPriorityDefaultHigh;

    [NSLayoutConstraint activateConstraints:@[
        pillTop,
        pillTrail,
        [pillBtn.heightAnchor constraintEqualToConstant:30.0],
        [pillBtn.widthAnchor constraintGreaterThanOrEqualToConstant:92.0],

        panelPrefTop,
        panelPrefTrail,
        [panel.widthAnchor constraintEqualToConstant:292.0],
        [panel.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:8.0],
        [panel.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-8.0],
        [panel.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor constant:8.0],
        [panel.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-8.0],

        [rootStack.topAnchor constraintEqualToAnchor:panel.topAnchor constant:14.0],
        [rootStack.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-14.0],
        [rootStack.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:14.0],
        [rootStack.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-14.0]
    ]];

    __weak __typeof__(self) weakSelf = self;
    [[MRTXPackManager shared] setStatusHandler:^(NSString *status, BOOL compiling, BOOL hasErr) {
        weakSelf.lastRawStatus = status;
        weakSelf.lastCompiling = compiling;
        weakSelf.lastHasError = hasErr;
        [weakSelf rebuildInlinePackList];
        [weakSelf rebuildDynamicOptionsUI];
        [weakSelf refreshStatusFooter];
    }];

    MRTXPackManager *pm = [MRTXPackManager shared];
    self.lastRawStatus = [pm statusText];
    self.lastCompiling = [pm isCompiling];
    self.lastHasError = [pm hasError];
    [self rebuildInlinePackList];
    [self rebuildDynamicOptionsUI];

    NSLog(@"[%@] installed lightweight draggable pill & inline .mclpack UI", kMRTXVersionBanner);
}

#pragma mark - Actions

- (void)onPillPanned:(UIPanGestureRecognizer *)gr {
    UIWindow *win = self.hostWindow ?: self.pillButton.window;
    UIButton *pill = self.pillButton;
    if (!win || !pill || !self.pillTopConstraint || !self.pillTrailingConstraint) return;

    if (gr.state == UIGestureRecognizerStateBegan) {
        self.dragStartTop = self.pillTopConstraint.constant;
        self.dragStartTrailing = self.pillTrailingConstraint.constant;
    } else if (gr.state == UIGestureRecognizerStateChanged || gr.state == UIGestureRecognizerStateEnded) {
        CGPoint delta = [gr translationInView:win];
        CGRect safeRect = win.safeAreaLayoutGuide.layoutFrame;
        CGFloat pillW = pill.bounds.size.width > 1.0 ? pill.bounds.size.width : 96.0;
        CGFloat pillH = pill.bounds.size.height > 1.0 ? pill.bounds.size.height : 30.0;

        CGFloat minTrail = -(MAX(safeRect.size.width - pillW - 8.0, 8.0));
        CGFloat maxTrail = -8.0;
        CGFloat minTop = 8.0;
        CGFloat maxTop = MAX(safeRect.size.height - pillH - 8.0, 8.0);

        CGFloat nextTrail = self.dragStartTrailing + delta.x;
        CGFloat nextTop = self.dragStartTop + delta.y;
        if (nextTrail < minTrail) nextTrail = minTrail;
        if (nextTrail > maxTrail) nextTrail = maxTrail;
        if (nextTop < minTop) nextTop = minTop;
        if (nextTop > maxTop) nextTop = maxTop;

        self.pillTrailingConstraint.constant = nextTrail;
        self.pillTopConstraint.constant = nextTop;
        [win layoutIfNeeded];
    }
}

- (void)onTogglePanel:(UIButton *)sender {
    UIView *panel = self.panelView;
    if (!panel) return;
    panel.hidden = !panel.hidden;
    if (!panel.hidden) {
        self.packListExpanded = NO;
        [self rebuildInlinePackList];
        [self rebuildDynamicOptionsUI];
    }
}

- (void)onPackPickerTapped:(UIButton *)sender {
    self.packListExpanded = !self.packListExpanded;
    [self rebuildInlinePackList];
    NSUInteger packCount = [[MRTXPackManager shared] availablePacks].count;
    MRTXPackManagerLogDebug([NSString stringWithFormat:@"pack_picker_tapped expanded=%d count=%lu",
                             self.packListExpanded ? 1 : 0, (unsigned long)packCount]);
}

- (void)onPackRowSelected:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= (NSInteger)self.packRowIds.count) return;
    NSString *pid = self.packRowIds[(NSUInteger)idx];
    self.packListExpanded = NO;
    MRTXPackManagerLogDebug([NSString stringWithFormat:@"pack_selected id=%@", pid.length > 0 ? pid : @"builtin"]);
    [[MRTXPackManager shared] selectPackWithId:pid device:[self currentDevice]];
    [self rebuildInlinePackList];
    [self rebuildDynamicOptionsUI];
}

- (void)onReloadPacks:(UIButton *)sender {
    [[MRTXPackManager shared] rescanPacks];
    [self rebuildInlinePackList];
    [self rebuildDynamicOptionsUI];
}

- (void)onTabChanged:(UISegmentedControl *)sender {
    BOOL showPerf = (sender.selectedSegmentIndex == 1);
    MRTXPackInfo *pack = [[MRTXPackManager shared] activePackInfo];
    // Always keep scrollHeightConstraint active and updated so sliders never collapse to 0pt.
    [self applyScrollHeightForPack:pack];
    if (self.optionsScrollView) {
        self.optionsScrollView.hidden = showPerf;
    }
    self.shadersTabStack.hidden = showPerf;
    if (self.perfScrollView) {
        self.perfScrollView.hidden = !showPerf;
    }
    self.perfTabStack.hidden = !showPerf;
    if (self.panelView && self.panelView.superview) {
        [self.optionsScrollView setNeedsLayout];
        [self.panelView.superview layoutIfNeeded];
    }
}

- (void)onProfileButtonTapped:(UIButton *)sender {
    MRTXPackInfo *pack = [[MRTXPackManager shared] activePackInfo];
    if (!pack || sender.tag < 0 || sender.tag >= (NSInteger)pack.profileOrder.count) return;
    NSString *prof = pack.profileOrder[(NSUInteger)sender.tag];
    [[MRTXPackManager shared] selectProfileNamed:prof device:[self currentDevice]];
    [self rebuildDynamicOptionsUI];
}

- (void)onPackBoolChanged:(UISwitch *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.activeBindings.count) return;
    MRTXOptionBinding *b = self.activeBindings[(NSUInteger)sender.tag];
    [[MRTXPackManager shared] setOptionId:b.option.optionId value:@(sender.on) device:[self currentDevice]];
}

- (void)onPackEnumChanged:(UISegmentedControl *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.activeBindings.count) return;
    MRTXOptionBinding *b = self.activeBindings[(NSUInteger)sender.tag];
    [[MRTXPackManager shared] setOptionId:b.option.optionId value:@(sender.selectedSegmentIndex) device:[self currentDevice]];
}

- (void)onPackSliderChanged:(UISlider *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.activeBindings.count) return;
    MRTXOptionBinding *b = self.activeBindings[(NSUInteger)sender.tag];
    float v = sender.value;
    if ([b.option.type isEqualToString:@"int"]) {
        int iv = (int)(v + 0.5f);
        if (b.valueLabel) b.valueLabel.text = [NSString stringWithFormat:@"%d", iv];
        [[MRTXPackManager shared] setOptionId:b.option.optionId value:@(iv) device:[self currentDevice]];
    } else {
        if (b.valueLabel) b.valueLabel.text = [NSString stringWithFormat:@"%.2f", v];
        [[MRTXPackManager shared] setOptionId:b.option.optionId value:@(v) device:[self currentDevice]];
    }
}

- (void)onShadersChanged:(UISwitch *)sender {
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.shadersEnabled = sender.on;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onBloomChanged:(UISlider *)sender {
    float v = clampf(sender.value, 0.0f, 1.5f);
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.bloomIntensity = v;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
    if (self.bloomValueLabel) self.bloomValueLabel.text = [NSString stringWithFormat:@"%.2f", v];
}

- (void)onFogChanged:(UISlider *)sender {
    float v = clampf(sender.value, 0.0f, 1.5f);
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.fogIntensity = v;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
    if (self.fogValueLabel) self.fogValueLabel.text = [NSString stringWithFormat:@"%.2f", v];
}

- (void)onExposureChanged:(UISlider *)sender {
    float v = clampf(sender.value, 0.5f, 1.8f);
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.exposure = v;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
    if (self.exposureValueLabel) self.exposureValueLabel.text = [NSString stringWithFormat:@"%.2f", v];
}

- (void)onVibranceChanged:(UISlider *)sender {
    float v = clampf(sender.value, 0.0f, 1.0f);
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.vibrance = v;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
    if (self.vibranceValueLabel) self.vibranceValueLabel.text = [NSString stringWithFormat:@"%.2f", v];
}

- (void)onScaleChanged:(UISegmentedControl *)sender {
    float scale = 1.00f;
    if (sender.selectedSegmentIndex == 1) scale = 0.75f;
    else if (sender.selectedSegmentIndex == 2) scale = 0.65f;
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.renderScale = scale;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onMetalFXChanged:(UISwitch *)sender {
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.useMetalFXSpatial = sender.on;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onPackExposureChanged:(UISlider *)sender {
    float v = clampf(sender.value, 0.01f, 2.50f);
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.packExposureGain = v;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
    if (self.packExposureValueLabel) self.packExposureValueLabel.text = [NSString stringWithFormat:@"%.2f", v];
}

- (void)onPackSoftTonemapChanged:(UISwitch *)sender {
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.packSoftTonemap = sender.on;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onSSShadowsChanged:(UISwitch *)sender {
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.ssShadowsEnabled = sender.on;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onVVShadowBridgeChanged:(UISwitch *)sender {
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.vvShadowBridgeEnabled = sender.on;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onSkipRedundantVVChanged:(UISwitch *)sender {
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.skipRedundantVVPasses = sender.on;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onVVDebugViewChanged:(UISegmentedControl *)sender {
    int idx = (int)sender.selectedSegmentIndex;
    if (idx < 0 || idx > 5) idx = 0;
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.vvDebugView = idx;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onDimensionChanged:(UISegmentedControl *)sender {
    int dO = (sender.selectedSegmentIndex >= 0 && sender.selectedSegmentIndex <= 3) ? (int)sender.selectedSegmentIndex : 0;
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.dimensionOverride = dO;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)syncPackRecommendedExposure:(float)expVal softTonemap:(BOOL)tm {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.packExposureSlider) self.packExposureSlider.value = expVal;
        if (self.packExposureValueLabel) self.packExposureValueLabel.text = [NSString stringWithFormat:@"%.2f", expVal];
        if (self.packSoftTonemapSwitch) self.packSoftTonemapSwitch.on = tm;
    });
}

- (void)onWeatherChanged:(UISegmentedControl *)sender {
    int wo = (sender.selectedSegmentIndex >= 0 && sender.selectedSegmentIndex <= 3) ? (int)sender.selectedSegmentIndex : 0;
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.weatherOverride = wo;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onTimeChanged:(UISegmentedControl *)sender {
    int to = (sender.selectedSegmentIndex >= 0 && sender.selectedSegmentIndex <= 3) ? (int)sender.selectedSegmentIndex : 0;
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.timeOverride = to;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onVignetteSharpenChanged:(UISwitch *)sender {
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.vignetteSharpen = sender.on;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onResetDefaultsTapped:(UIButton *)sender {
    MetalRTXSettingsSnapshot defs = defaultSettingsSnapshot();
    os_unfair_lock_lock(&g_settingsLock);
    g_settings = defs;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);

    if (self.masterSwitch) self.masterSwitch.on = defs.shadersEnabled;
    if (self.scaleControl) self.scaleControl.selectedSegmentIndex = 0;
    if (self.weatherControl) self.weatherControl.selectedSegmentIndex = 0;
    if (self.timeControl) self.timeControl.selectedSegmentIndex = 0;
    if (self.metalFXSwitch) self.metalFXSwitch.on = defs.useMetalFXSpatial;
    if (self.packExposureSlider) self.packExposureSlider.value = defs.packExposureGain;
    if (self.packExposureValueLabel) self.packExposureValueLabel.text = [NSString stringWithFormat:@"%.2f", defs.packExposureGain];
    if (self.packSoftTonemapSwitch) self.packSoftTonemapSwitch.on = defs.packSoftTonemap;
    if (self.ssShadowsSwitch) self.ssShadowsSwitch.on = defs.ssShadowsEnabled;
    if (self.vvShadowSwitch) self.vvShadowSwitch.on = defs.vvShadowBridgeEnabled;
    if (self.skipRedundantVVSwitch) self.skipRedundantVVSwitch.on = defs.skipRedundantVVPasses;
    if (self.vvDebugControl) self.vvDebugControl.selectedSegmentIndex = defs.vvDebugView;
    if (self.dimensionControl) self.dimensionControl.selectedSegmentIndex = defs.dimensionOverride;

    [[MRTXPackManager shared] resetActivePackDefaultsWithDevice:[self currentDevice]];
    [self rebuildInlinePackList];
    [self rebuildDynamicOptionsUI];
}

- (void)onDumpTapped:(UIButton *)sender {
    if (g_dumpCallback) g_dumpCallback();
}

- (void)updateFPS:(double)fps {
    UILabel *lbl = self.pillFpsLabel;
    UIView *dot = self.pillDotView;
    if (!lbl || !dot) return;
    int rounded = (int)(fps + 0.5);
    UIColor *dotColor;
    if (rounded >= 50) dotColor = mrtxEmerald();
    else if (rounded >= 30) dotColor = mrtxAmber();
    else dotColor = mrtxCoral();

    os_unfair_lock_lock(&g_fpsLock);
    BOOL vvOn = g_vvModeActive;
    os_unfair_lock_unlock(&g_fpsLock);

    NSString *badge = vvOn ? @"[VV Active]" : @"[Standard]";
    UIColor *textColor = vvOn ? mrtxCyanSoftText() : [UIColor colorWithWhite:0.96 alpha:1.0];

    [UIView performWithoutAnimation:^{
        lbl.text = [NSString stringWithFormat:@"MRTX · %d %@", rounded, badge];
        lbl.textColor = textColor;
        dot.backgroundColor = dotColor;
    }];
}

extern "C" void MetalRTXMenuSetVVActive(BOOL vvActive) {
    os_unfair_lock_lock(&g_fpsLock);
    g_vvModeActive = vvActive;
    os_unfair_lock_unlock(&g_fpsLock);
}

- (void)setDumpStatus:(NSString *)status {
    UIButton *btn = self.dumpButton;
    if (btn && status.length > 0) {
        [self applyButtonTitle:btn
                         title:status
                      fontSize:11.5
                        weight:UIFontWeightSemibold
                         color:mrtxCyanSoftText()
                        insets:NSDirectionalEdgeInsetsMake(6.0, 8.0, 6.0, 8.0)];
    }
}

@end

static UIWindow *findActiveKeyWindow(void) {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState != UISceneActivationStateForegroundActive &&
                ws.activationState != UISceneActivationStateForegroundInactive) {
                continue;
            }
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow && !w.hidden) return w;
            }
            for (UIWindow *w in ws.windows) {
                if (!w.hidden) return w;
            }
        }
    }
    return nil;
}

extern "C" void MetalRTXMenuInstallWithRetry(int remainingAttempts,
                                             MetalRTXDumpCallback dumpCallback,
                                             MetalRTXDeviceCallback deviceCallback) {
    if (dumpCallback) g_dumpCallback = dumpCallback;
    if (deviceCallback) g_deviceCallback = deviceCallback;
    if (remainingAttempts <= 0) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if ([MetalRTXMenuController shared].pillButton != nil) return;
        UIWindow *window = findActiveKeyWindow();
        if (!window) {
            MetalRTXMenuInstallWithRetry(remainingAttempts - 1, nullptr, nullptr);
            return;
        }
        @try {
            [[MetalRTXMenuController shared] installIntoWindow:window];
        } @catch (NSException *ex) {
            NSLog(@"[%@] Failed installing menu: %@", kMRTXVersionBanner, ex);
        }
    });
}

extern "C" void MetalRTXMenuNotifyFramePresented(void) {
    double now = CACurrentMediaTime();
    double reportFps = -1.0;

    os_unfair_lock_lock(&g_fpsLock);
    if (g_fpsWindowStart <= 0.0) {
        g_fpsWindowStart = now;
        g_fpsFrameCount = 0;
    } else {
        g_fpsFrameCount++;
        double elapsed = now - g_fpsWindowStart;
        if (elapsed >= 0.5) {
            reportFps = (double)g_fpsFrameCount / elapsed;
            g_fpsWindowStart = now;
            g_fpsFrameCount = 0;
        }
    }
    os_unfair_lock_unlock(&g_fpsLock);

    if (reportFps >= 0.0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[MetalRTXMenuController shared] updateFPS:reportFps];
        });
    }
}

extern "C" void MetalRTXMenuSetDumpStatus(NSString *status) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[MetalRTXMenuController shared] setDumpStatus:status];
    });
}

extern "C" void MetalRTXMenuApplyPackDefaults(NSString *packId, float exposure, BOOL softTonemap) {
    if (!packId.length) return;
    NSString *key = [NSString stringWithFormat:@"com.metalrtx.pack.%@.v060ExpApplied", packId];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (!ud || [ud boolForKey:key]) return;
    [ud setBool:YES forKey:key];
    float clamped = clampf(exposure, 0.01f, 2.50f);
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.packExposureGain = clamped;
    g_settings.packSoftTonemap = softTonemap;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[MetalRTXMenuController shared] syncPackRecommendedExposure:clamped softTonemap:softTonemap];
    });
}
