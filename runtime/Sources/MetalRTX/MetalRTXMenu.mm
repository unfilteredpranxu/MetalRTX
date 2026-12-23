// MetalRTXMenu.mm — Merged "MRTX · FPS" pill below the hunger bar + v0.4.1
// floating Shader Pack selector (Built-in + .mclpack), dynamic Profile &
// Options UI, global scale/MetalFX controls, and Dump Frame button.
// Zero non-trivial C++ global constructors; zero ARC-banned property names.

#import "MetalRTXMenu.h"
#import "MRTXPackManager.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <os/lock.h>

static os_unfair_lock g_settingsLock = OS_UNFAIR_LOCK_INIT;
static MetalRTXSettingsSnapshot g_settings = {
    YES,   // shadersEnabled
    0.35f, // bloomIntensity
    0.35f, // fogIntensity
    1.05f, // exposure
    0.20f, // vibrance
    1.00f, // renderScale
    YES,   // vignetteSharpen
    NO     // useMetalFXSpatial (default OFF on iPadOS 27.4 Beta)
};
static BOOL g_settingsLoaded = NO;
static MetalRTXDumpCallback g_dumpCallback = nullptr;
static MetalRTXDeviceCallback g_deviceCallback = nullptr;

static os_unfair_lock g_fpsLock = OS_UNFAIR_LOCK_INIT;
static double g_fpsWindowStart = 0.0;
static int g_fpsFrameCount = 0;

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

static float clampf(float v, float lo, float hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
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
            }
        }
    }
    os_unfair_lock_unlock(&g_settingsLock);
}

extern "C" MetalRTXSettingsSnapshot MetalRTXMenuGetSettings(void) {
    os_unfair_lock_lock(&g_settingsLock);
    MetalRTXSettingsSnapshot copy = g_settings;
    os_unfair_lock_unlock(&g_settingsLock);
    return copy;
}

// Helper target binding a dynamic UIKit control back to a pack option ID.
@interface MRTXOptionBinding : NSObject
@property (nonatomic, strong) MRTXPackOption *option;
@property (nonatomic, weak) UILabel *valueLabel;
@end

@implementation MRTXOptionBinding
@end

@interface MetalRTXMenuController : NSObject
@property (nonatomic, weak) UIButton *pillButton;
@property (nonatomic, weak) UIView *panelView;
@property (nonatomic, weak) UIButton *packPickerButton;
@property (nonatomic, weak) UILabel *statusLabel;
@property (nonatomic, weak) UIStackView *dynamicStack;
@property (nonatomic, weak) NSLayoutConstraint *scrollHeightConstraint;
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
    }
    return self;
}

- (id<MTLDevice>)currentDevice {
    return g_deviceCallback ? g_deviceCallback() : nil;
}

- (UILabel *)makeLabel:(NSString *)text fontSize:(CGFloat)size bold:(BOOL)bold color:(UIColor *)color {
    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = text;
    lbl.font = bold ? [UIFont boldSystemFontOfSize:size] : [UIFont monospacedDigitSystemFontOfSize:size weight:UIFontWeightMedium];
    lbl.textColor = color;
    return lbl;
}

- (UIView *)makeSwitchRowWithTitle:(NSString *)title
                              isOn:(BOOL)isOn
                             scale:(CGFloat)scale
                            target:(id)target
                            action:(SEL)action
                               tag:(NSInteger)tag {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *lbl = [self makeLabel:title fontSize:11.0 bold:YES color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    lbl.lineBreakMode = NSLineBreakByTruncatingTail;
    UISwitch *sw = [[UISwitch alloc] init];
    sw.translatesAutoresizingMaskIntoConstraints = NO;
    sw.on = isOn;
    sw.tag = tag;
    sw.onTintColor = [UIColor colorWithRed:0.20 green:0.74 blue:1.0 alpha:1.0];
    sw.transform = CGAffineTransformMakeScale(scale, scale);
    [sw addTarget:target action:action forControlEvents:UIControlEventValueChanged];
    [row addSubview:lbl];
    [row addSubview:sw];
    [NSLayoutConstraint activateConstraints:@[
        [lbl.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [lbl.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [lbl.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-6.0],
        [sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [row.heightAnchor constraintEqualToConstant:26.0]
    ]];
    return row;
}

- (UIView *)makeSliderRowWithTitle:(NSString *)title
                               min:(float)minVal
                               max:(float)maxVal
                             value:(float)value
                            action:(SEL)action
                               tag:(NSInteger)tag
                        outValueLb:(UILabel *__strong *)outValLbl {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *titleLbl = [self makeLabel:title fontSize:11.0 bold:YES color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    titleLbl.lineBreakMode = NSLineBreakByTruncatingTail;
    UILabel *valLbl = [self makeLabel:[NSString stringWithFormat:@"%.2f", value]
                             fontSize:11.0
                                 bold:NO
                                color:[UIColor colorWithRed:0.45 green:0.86 blue:1.0 alpha:1.0]];
    valLbl.textAlignment = NSTextAlignmentRight;

    UISlider *slider = [[UISlider alloc] init];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    slider.minimumValue = minVal;
    slider.maximumValue = maxVal;
    slider.value = value;
    slider.tag = tag;
    slider.minimumTrackTintColor = [UIColor colorWithRed:0.25 green:0.74 blue:1.0 alpha:0.95];
    slider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.22];
    [slider addTarget:self action:action forControlEvents:UIControlEventValueChanged];

    [row addSubview:titleLbl];
    [row addSubview:valLbl];
    [row addSubview:slider];

    [NSLayoutConstraint activateConstraints:@[
        [titleLbl.topAnchor constraintEqualToAnchor:row.topAnchor],
        [titleLbl.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [valLbl.topAnchor constraintEqualToAnchor:row.topAnchor],
        [valLbl.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [titleLbl.trailingAnchor constraintLessThanOrEqualToAnchor:valLbl.leadingAnchor constant:-6.0],
        [slider.topAnchor constraintEqualToAnchor:titleLbl.bottomAnchor constant:1.0],
        [slider.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [slider.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [slider.bottomAnchor constraintEqualToAnchor:row.bottomAnchor]
    ]];

    if (outValLbl) *outValLbl = valLbl;
    return row;
}

- (NSAttributedString *)attributedPillTitleForFPS:(int)roundedFps {
    UIColor *fpsColor;
    if (roundedFps < 0) {
        fpsColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    } else if (roundedFps >= 50) {
        fpsColor = [UIColor colorWithRed:0.46 green:0.96 blue:0.64 alpha:1.0];
    } else if (roundedFps >= 35) {
        fpsColor = [UIColor colorWithRed:1.0 green:0.84 blue:0.35 alpha:1.0];
    } else {
        fpsColor = [UIColor colorWithRed:1.0 green:0.45 blue:0.42 alpha:1.0];
    }

    NSString *fpsStr = (roundedFps < 0) ? @"--" : [NSString stringWithFormat:@"%d", roundedFps];
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc]
        initWithString:@"MRTX · "
            attributes:@{
                NSFontAttributeName: [UIFont boldSystemFontOfSize:11.0],
                NSForegroundColorAttributeName: [UIColor whiteColor]
            }];
    [attr appendAttributedString:[[NSAttributedString alloc]
        initWithString:fpsStr
            attributes:@{
                NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightBold],
                NSForegroundColorAttributeName: fpsColor
            }]];
    return attr;
}

- (void)updatePickerButtonTitle:(NSString *)title {
    UIButton *picker = self.packPickerButton;
    if (!picker) return;
    NSString *display = [NSString stringWithFormat:@"%@ ▾", title ?: @"Built-in"];
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *cfg = picker.configuration
            ? [picker.configuration copy]
            : [UIButtonConfiguration plainButtonConfiguration];
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(4.0, 10.0, 4.0, 10.0);
        cfg.baseForegroundColor = [UIColor whiteColor];
        NSMutableAttributedString *attr = [[NSMutableAttributedString alloc]
            initWithString:display
                attributes:@{
                    NSFontAttributeName: [UIFont boldSystemFontOfSize:11.0],
                    NSForegroundColorAttributeName: [UIColor whiteColor]
                }];
        cfg.attributedTitle = attr;
        picker.configuration = cfg;
    } else {
        [picker setTitle:display forState:UIControlStateNormal];
    }
}

- (void)rebuildPackPickerMenu {
    UIButton *picker = self.packPickerButton;
    if (!picker) return;

    MRTXPackManager *pm = [MRTXPackManager shared];
    NSString *activeId = [pm activePackId];
    NSArray<MRTXPackInfo *> *packs = [pm availablePacks];
    NSString *activeTitle = @"Built-in";
    for (MRTXPackInfo *p in packs) {
        if ([p.packId isEqualToString:activeId]) {
            activeTitle = p.name;
            break;
        }
    }
    [self updatePickerButtonTitle:activeTitle];

    __weak __typeof__(self) weakSelf = self;
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];

    UIAction *builtinAct = [UIAction actionWithTitle:@"Built-in"
                                               image:nil
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
        [[MRTXPackManager shared] selectPackWithId:@"" device:[weakSelf currentDevice]];
        [weakSelf rebuildPackPickerMenu];
        [weakSelf rebuildDynamicOptionsUI];
    }];
    builtinAct.state = activeId.length == 0 ? UIMenuElementStateOn : UIMenuElementStateOff;
    [actions addObject:builtinAct];

    for (MRTXPackInfo *p in packs) {
        NSString *pid = p.packId;
        NSString *label = [NSString stringWithFormat:@"%@ (v%@)", p.name, p.version];
        UIAction *act = [UIAction actionWithTitle:label
                                            image:nil
                                       identifier:nil
                                          handler:^(__kindof UIAction *action) {
            [[MRTXPackManager shared] selectPackWithId:pid device:[weakSelf currentDevice]];
            [weakSelf rebuildPackPickerMenu];
            [weakSelf rebuildDynamicOptionsUI];
        }];
        act.state = [activeId isEqualToString:pid] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:act];
    }

    picker.userInteractionEnabled = YES;
    picker.menu = [UIMenu menuWithTitle:@"Shader Pack" children:actions];
    picker.showsMenuAsPrimaryAction = YES;
}

- (UIViewController *)topPresentingViewController {
    UIWindow *win = self.panelView.window;
    UIViewController *vc = win ? win.rootViewController : nil;
    if (!vc) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.rootViewController && !w.hidden) { vc = w.rootViewController; break; }
            }
            if (vc) break;
        }
    }
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

- (void)onPackPickerFallbackTapped:(UIButton *)sender {
    UIViewController *vc = [self topPresentingViewController];
    if (!vc) return;

    MRTXPackManager *pm = [MRTXPackManager shared];
    NSString *activeId = [pm activePackId];
    NSArray<MRTXPackInfo *> *packs = [pm availablePacks];
    __weak __typeof__(self) weakSelf = self;

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Shader Pack"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    NSString *builtinTitle = (activeId.length == 0) ? @"✓ Built-in" : @"Built-in";
    [sheet addAction:[UIAlertAction actionWithTitle:builtinTitle
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        [[MRTXPackManager shared] selectPackWithId:@"" device:[weakSelf currentDevice]];
        [weakSelf rebuildPackPickerMenu];
        [weakSelf rebuildDynamicOptionsUI];
    }]];

    for (MRTXPackInfo *p in packs) {
        NSString *pid = p.packId;
        NSString *prefix = [activeId isEqualToString:pid] ? @"✓ " : @"";
        NSString *title = [NSString stringWithFormat:@"%@%@ (v%@)", prefix, p.name, p.version];
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            [[MRTXPackManager shared] selectPackWithId:pid device:[weakSelf currentDevice]];
            [weakSelf rebuildPackPickerMenu];
            [weakSelf rebuildDynamicOptionsUI];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (pop) {
        pop.sourceView = sender;
        pop.sourceRect = sender.bounds;
    }
    [vc presentViewController:sheet animated:YES completion:nil];
}

- (void)applyStatusText:(NSString *)status compiling:(BOOL)compiling hasError:(BOOL)hasErr {
    UILabel *lbl = self.statusLabel;
    if (!lbl) return;
    if (!status.length) {
        lbl.hidden = YES;
        lbl.text = @"";
        return;
    }
    lbl.hidden = NO;
    lbl.text = status;
    if (hasErr) {
        lbl.textColor = [UIColor colorWithRed:1.0 green:0.46 blue:0.42 alpha:1.0];
    } else if (compiling) {
        lbl.textColor = [UIColor colorWithRed:1.0 green:0.84 blue:0.35 alpha:1.0];
    } else {
        lbl.textColor = [UIColor colorWithRed:0.48 green:0.96 blue:0.65 alpha:1.0];
    }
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

    if (!pack) {
        // Built-in pipeline controls.
        MetalRTXSettingsSnapshot s = MetalRTXMenuGetSettings();
        UILabel *bloomVal = nil, *fogVal = nil, *expVal = nil, *vibVal = nil;
        [dyn addArrangedSubview:[self makeSliderRowWithTitle:@"Bloom" min:0.0f max:1.5f value:s.bloomIntensity action:@selector(onBloomChanged:) tag:0 outValueLb:&bloomVal]];
        [dyn addArrangedSubview:[self makeSliderRowWithTitle:@"Atmospheric Fog" min:0.0f max:1.5f value:s.fogIntensity action:@selector(onFogChanged:) tag:0 outValueLb:&fogVal]];
        [dyn addArrangedSubview:[self makeSliderRowWithTitle:@"Exposure" min:0.5f max:1.8f value:s.exposure action:@selector(onExposureChanged:) tag:0 outValueLb:&expVal]];
        [dyn addArrangedSubview:[self makeSliderRowWithTitle:@"Vibrance" min:0.0f max:1.0f value:s.vibrance action:@selector(onVibranceChanged:) tag:0 outValueLb:&vibVal]];
        self.bloomValueLabel = bloomVal;
        self.fogValueLabel = fogVal;
        self.exposureValueLabel = expVal;
        self.vibranceValueLabel = vibVal;
        [dyn addArrangedSubview:[self makeSwitchRowWithTitle:@"Sharpen & Vignette"
                                                        isOn:s.vignetteSharpen
                                                       scale:0.72
                                                      target:self
                                                      action:@selector(onVignetteSharpenChanged:)
                                                         tag:0]];
    } else {
        // Dynamic .mclpack Profile selector + manifest-defined options.
        if (pack.profileOrder.count > 0) {
            UILabel *profLbl = [self makeLabel:@"Profile" fontSize:10.5 bold:YES color:[UIColor colorWithWhite:0.78 alpha:1.0]];
            [dyn addArrangedSubview:profLbl];

            UISegmentedControl *profSeg = [[UISegmentedControl alloc] initWithItems:pack.profileOrder];
            profSeg.translatesAutoresizingMaskIntoConstraints = NO;
            NSString *curProf = [pm activeProfileName];
            NSUInteger selIdx = curProf ? [pack.profileOrder indexOfObject:curProf] : NSNotFound;
            if (selIdx != NSNotFound) profSeg.selectedSegmentIndex = (NSInteger)selIdx;
            profSeg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
            profSeg.selectedSegmentTintColor = [UIColor colorWithRed:0.20 green:0.70 blue:0.98 alpha:0.90];
            [profSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor], NSFontAttributeName: [UIFont boldSystemFontOfSize:10.5]} forState:UIControlStateNormal];
            [profSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor], NSFontAttributeName: [UIFont boldSystemFontOfSize:10.5]} forState:UIControlStateSelected];
            [profSeg addTarget:self action:@selector(onPackProfileChanged:) forControlEvents:UIControlEventValueChanged];
            [dyn addArrangedSubview:profSeg];
            [profSeg.heightAnchor constraintEqualToConstant:25.0].active = YES;
        }

        NSDictionary<NSString *, id> *vals = [pm activeOptionValues];
        for (MRTXPackOption *opt in pack.options) {
            NSInteger tag = (NSInteger)self.activeBindings.count;
            id curVal = vals[opt.optionId] ?: opt.defaultVal;

            MRTXOptionBinding *binding = [[MRTXOptionBinding alloc] init];
            binding.option = opt;
            [self.activeBindings addObject:binding];

            if ([opt.type isEqualToString:@"bool"]) {
                BOOL isOn = [curVal boolValue];
                [dyn addArrangedSubview:[self makeSwitchRowWithTitle:opt.label
                                                                isOn:isOn
                                                               scale:0.72
                                                              target:self
                                                              action:@selector(onPackBoolChanged:)
                                                                 tag:tag]];
            } else if ([opt.type isEqualToString:@"enum"] && opt.enumValues.count > 0) {
                UILabel *eLbl = [self makeLabel:opt.label fontSize:10.5 bold:YES color:[UIColor colorWithWhite:0.92 alpha:1.0]];
                [dyn addArrangedSubview:eLbl];
                UISegmentedControl *eSeg = [[UISegmentedControl alloc] initWithItems:opt.enumValues];
                eSeg.translatesAutoresizingMaskIntoConstraints = NO;
                NSInteger idx = [curVal integerValue];
                if (idx >= 0 && idx < (NSInteger)opt.enumValues.count) eSeg.selectedSegmentIndex = idx;
                eSeg.tag = tag;
                eSeg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
                eSeg.selectedSegmentTintColor = [UIColor colorWithRed:0.20 green:0.70 blue:0.98 alpha:0.90];
                [eSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor], NSFontAttributeName: [UIFont boldSystemFontOfSize:10.0]} forState:UIControlStateNormal];
                [eSeg addTarget:self action:@selector(onPackEnumChanged:) forControlEvents:UIControlEventValueChanged];
                [dyn addArrangedSubview:eSeg];
                [eSeg.heightAnchor constraintEqualToConstant:24.0].active = YES;
            } else {
                float minV = (float)opt.minVal;
                float maxV = (float)(opt.maxVal > opt.minVal ? opt.maxVal : opt.minVal + 1.0);
                float fVal = [curVal floatValue];
                UILabel *valLbl = nil;
                [dyn addArrangedSubview:[self makeSliderRowWithTitle:opt.label
                                                                 min:minV
                                                                 max:maxV
                                                               value:fVal
                                                              action:@selector(onPackSliderChanged:)
                                                                 tag:tag
                                                          outValueLb:&valLbl]];
                binding.valueLabel = valLbl;
                if ([opt.type isEqualToString:@"int"] && valLbl) {
                    valLbl.text = [NSString stringWithFormat:@"%d", (int)(fVal + 0.5f)];
                }
            }
        }
    }

    if (self.scrollHeightConstraint) {
        self.scrollHeightConstraint.constant = pack ? 235.0 : 222.0;
    }
}

- (void)installIntoWindow:(UIWindow *)window {
    if (!window || self.pillButton != nil) return;
    MetalRTXMenuLoadSettings();
    MetalRTXSettingsSnapshot s = MetalRTXMenuGetSettings();

    UILayoutGuide *safe = window.safeAreaLayoutGuide;

    // Merged "MRTX · 60" pill positioned cleanly below the top-right hunger bar.
    UIButton *pillBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    pillBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [pillBtn setAttributedTitle:[self attributedPillTitleForFPS:-1] forState:UIControlStateNormal];
    pillBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.14 alpha:0.74];
    pillBtn.layer.cornerRadius = 13.0;
    pillBtn.layer.borderWidth = 0.9;
    pillBtn.layer.borderColor = [UIColor colorWithRed:0.32 green:0.78 blue:1.0 alpha:0.55].CGColor;
    pillBtn.layer.zPosition = 9999.0;
    [pillBtn addTarget:self action:@selector(onTogglePanel:) forControlEvents:UIControlEventTouchUpInside];
    [window addSubview:pillBtn];
    self.pillButton = pillBtn;

    // Floating settings panel.
    UIView *panel = [[UIView alloc] init];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.hidden = YES;
    panel.userInteractionEnabled = YES;
    panel.backgroundColor = [UIColor colorWithRed:0.06 green:0.07 blue:0.11 alpha:0.90];
    panel.layer.cornerRadius = 14.0;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = [UIColor colorWithRed:0.35 green:0.78 blue:1.0 alpha:0.35].CGColor;
    panel.layer.zPosition = 10000.0;
    panel.layer.shadowColor = [UIColor blackColor].CGColor;
    panel.layer.shadowOpacity = 0.45;
    panel.layer.shadowRadius = 12.0;
    panel.layer.shadowOffset = CGSizeMake(0.0, 6.0);
    [window addSubview:panel];
    self.panelView = panel;

    UIStackView *rootStack = [[UIStackView alloc] init];
    rootStack.translatesAutoresizingMaskIntoConstraints = NO;
    rootStack.userInteractionEnabled = YES;
    rootStack.axis = UILayoutConstraintAxisVertical;
    rootStack.spacing = 8.0;
    [panel addSubview:rootStack];

    // Header row.
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *title = [self makeLabel:@"MetalRTX v0.4.1" fontSize:13.0 bold:YES color:[UIColor whiteColor]];
    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor colorWithWhite:0.82 alpha:1.0] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    [closeBtn addTarget:self action:@selector(onTogglePanel:) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:title];
    [header addSubview:closeBtn];
    [NSLayoutConstraint activateConstraints:@[
        [title.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [title.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [closeBtn.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [closeBtn.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [closeBtn.widthAnchor constraintEqualToConstant:28.0],
        [header.heightAnchor constraintEqualToConstant:22.0]
    ]];
    [rootStack addArrangedSubview:header];

    // Master Shaders toggle.
    [rootStack addArrangedSubview:[self makeSwitchRowWithTitle:@"Shaders"
                                                          isOn:s.shadersEnabled
                                                         scale:0.76
                                                        target:self
                                                        action:@selector(onShadersChanged:)
                                                           tag:0]];

    // Shader Pack picker row + Reload button.
    UIView *packRow = [[UIView alloc] init];
    packRow.translatesAutoresizingMaskIntoConstraints = NO;
    packRow.userInteractionEnabled = YES;

    UIButton *picker = [UIButton buttonWithType:UIButtonTypeSystem];
    picker.translatesAutoresizingMaskIntoConstraints = NO;
    picker.userInteractionEnabled = YES;
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(4.0, 10.0, 4.0, 10.0);
        cfg.baseForegroundColor = [UIColor whiteColor];
        picker.configuration = cfg;
    }
    picker.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    picker.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    picker.layer.cornerRadius = 7.0;
    picker.layer.borderWidth = 0.75;
    picker.layer.borderColor = [UIColor colorWithRed:0.35 green:0.78 blue:1.0 alpha:0.35].CGColor;
    picker.showsMenuAsPrimaryAction = YES;
    [picker addTarget:self action:@selector(onPackPickerFallbackTapped:) forControlEvents:UIControlEventTouchUpInside];
    self.packPickerButton = picker;

    UIButton *reloadBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    reloadBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [reloadBtn setTitle:@"↻" forState:UIControlStateNormal];
    [reloadBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    reloadBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    reloadBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    reloadBtn.layer.cornerRadius = 7.0;
    [reloadBtn addTarget:self action:@selector(onReloadPacks:) forControlEvents:UIControlEventTouchUpInside];

    [packRow addSubview:picker];
    [packRow addSubview:reloadBtn];
    [NSLayoutConstraint activateConstraints:@[
        [picker.topAnchor constraintEqualToAnchor:packRow.topAnchor],
        [picker.bottomAnchor constraintEqualToAnchor:packRow.bottomAnchor],
        [picker.leadingAnchor constraintEqualToAnchor:packRow.leadingAnchor],
        [picker.trailingAnchor constraintEqualToAnchor:reloadBtn.leadingAnchor constant:-6.0],
        [reloadBtn.topAnchor constraintEqualToAnchor:packRow.topAnchor],
        [reloadBtn.bottomAnchor constraintEqualToAnchor:packRow.bottomAnchor],
        [reloadBtn.trailingAnchor constraintEqualToAnchor:packRow.trailingAnchor],
        [reloadBtn.widthAnchor constraintEqualToConstant:30.0],
        [packRow.heightAnchor constraintEqualToConstant:30.0]
    ]];
    [rootStack addArrangedSubview:packRow];

    // Pack status line.
    UILabel *statusLbl = [self makeLabel:@"" fontSize:10.0 bold:NO color:[UIColor colorWithRed:1.0 green:0.84 blue:0.35 alpha:1.0]];
    statusLbl.hidden = YES;
    statusLbl.numberOfLines = 1;
    statusLbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [rootStack addArrangedSubview:statusLbl];
    self.statusLabel = statusLbl;

    // Scrollable dynamic section (Built-in controls OR active .mclpack profile & options).
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.userInteractionEnabled = YES;
    scroll.clipsToBounds = YES;
    scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    scroll.showsVerticalScrollIndicator = YES;
    scroll.alwaysBounceVertical = NO;
    UIStackView *dynStack = [[UIStackView alloc] init];
    dynStack.translatesAutoresizingMaskIntoConstraints = NO;
    dynStack.userInteractionEnabled = YES;
    dynStack.axis = UILayoutConstraintAxisVertical;
    dynStack.spacing = 7.0;
    [scroll addSubview:dynStack];
    self.dynamicStack = dynStack;

    NSLayoutConstraint *scrollH = [scroll.heightAnchor constraintEqualToConstant:216.0];
    scrollH.active = YES;
    self.scrollHeightConstraint = scrollH;

    [NSLayoutConstraint activateConstraints:@[
        [dynStack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:6.0],
        [dynStack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-6.0],
        [dynStack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [dynStack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [dynStack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor]
    ]];
    [rootStack addArrangedSubview:scroll];

    // Subtle divider.
    UIView *div = [[UIView alloc] init];
    div.translatesAutoresizingMaskIntoConstraints = NO;
    div.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    [div.heightAnchor constraintEqualToConstant:1.0].active = YES;
    [rootStack addArrangedSubview:div];

    // Global controls (always accessible).
    UILabel *scaleLbl = [self makeLabel:@"Render Scale" fontSize:10.5 bold:YES color:[UIColor colorWithWhite:0.85 alpha:1.0]];
    [rootStack addArrangedSubview:scaleLbl];

    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[@"100%", @"75%", @"65%"]];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    if (s.renderScale < 0.70f) seg.selectedSegmentIndex = 2;
    else if (s.renderScale < 0.88f) seg.selectedSegmentIndex = 1;
    else seg.selectedSegmentIndex = 0;
    seg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    seg.selectedSegmentTintColor = [UIColor colorWithRed:0.20 green:0.70 blue:0.98 alpha:0.90];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor], NSFontAttributeName: [UIFont boldSystemFontOfSize:11.0]} forState:UIControlStateNormal];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor], NSFontAttributeName: [UIFont boldSystemFontOfSize:11.0]} forState:UIControlStateSelected];
    [seg addTarget:self action:@selector(onScaleChanged:) forControlEvents:UIControlEventValueChanged];
    [rootStack addArrangedSubview:seg];
    [seg.heightAnchor constraintEqualToConstant:25.0].active = YES;

    [rootStack addArrangedSubview:[self makeSwitchRowWithTitle:@"MetalFX Spatial (Beta)"
                                                          isOn:s.useMetalFXSpatial
                                                         scale:0.70
                                                        target:self
                                                        action:@selector(onMetalFXChanged:)
                                                           tag:0]];

    UIButton *dumpBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    dumpBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [dumpBtn setTitle:@"Dump Frame" forState:UIControlStateNormal];
    [dumpBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    dumpBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    dumpBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    dumpBtn.layer.cornerRadius = 7.0;
    dumpBtn.layer.borderWidth = 0.75;
    dumpBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
    [dumpBtn addTarget:self action:@selector(onDumpTapped:) forControlEvents:UIControlEventTouchUpInside];
    [rootStack addArrangedSubview:dumpBtn];
    [dumpBtn.heightAnchor constraintEqualToConstant:26.0].active = YES;
    self.dumpButton = dumpBtn;

    [NSLayoutConstraint activateConstraints:@[
        [pillBtn.topAnchor constraintEqualToAnchor:safe.topAnchor constant:48.0],
        [pillBtn.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12.0],
        [pillBtn.widthAnchor constraintEqualToConstant:88.0],
        [pillBtn.heightAnchor constraintEqualToConstant:26.0],

        [panel.topAnchor constraintEqualToAnchor:pillBtn.bottomAnchor constant:8.0],
        [panel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12.0],
        [panel.widthAnchor constraintEqualToConstant:262.0],

        [rootStack.topAnchor constraintEqualToAnchor:panel.topAnchor constant:11.0],
        [rootStack.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-11.0],
        [rootStack.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:12.0],
        [rootStack.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-12.0]
    ]];

    __weak __typeof__(self) weakSelf = self;
    [[MRTXPackManager shared] setStatusHandler:^(NSString *status, BOOL compiling, BOOL hasErr) {
        [weakSelf applyStatusText:status compiling:compiling hasError:hasErr];
    }];

    [self rebuildPackPickerMenu];
    [self rebuildDynamicOptionsUI];
    MRTXPackManager *pm = [MRTXPackManager shared];
    [self applyStatusText:[pm statusText] compiling:[pm isCompiling] hasError:[pm hasError]];

    NSLog(@"[MetalRTX] v0.4.1 installed MRTX · FPS pill & universal .mclpack UI");
}

- (void)onTogglePanel:(UIButton *)sender {
    UIView *panel = self.panelView;
    if (!panel) return;
    panel.hidden = !panel.hidden;
    if (!panel.hidden) {
        [self rebuildPackPickerMenu];
        [self rebuildDynamicOptionsUI];
    }
}

- (void)onReloadPacks:(UIButton *)sender {
    [[MRTXPackManager shared] rescanPacks];
    [self rebuildPackPickerMenu];
    [self rebuildDynamicOptionsUI];
}

- (void)onPackProfileChanged:(UISegmentedControl *)sender {
    MRTXPackInfo *pack = [[MRTXPackManager shared] activePackInfo];
    if (!pack || sender.selectedSegmentIndex < 0 || sender.selectedSegmentIndex >= (NSInteger)pack.profileOrder.count) return;
    NSString *prof = pack.profileOrder[(NSUInteger)sender.selectedSegmentIndex];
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

- (void)onVignetteSharpenChanged:(UISwitch *)sender {
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.vignetteSharpen = sender.on;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onDumpTapped:(UIButton *)sender {
    if (g_dumpCallback) g_dumpCallback();
}

- (void)updateFPS:(double)fps {
    UIButton *btn = self.pillButton;
    if (!btn) return;
    int rounded = (int)(fps + 0.5);
    [UIView performWithoutAnimation:^{
        [btn setAttributedTitle:[self attributedPillTitleForFPS:rounded] forState:UIControlStateNormal];
        [btn layoutIfNeeded];
    }];
}

- (void)setDumpStatus:(NSString *)status {
    UIButton *btn = self.dumpButton;
    if (btn && status) [btn setTitle:status forState:UIControlStateNormal];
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
            NSLog(@"[MetalRTX] Failed installing menu: %@", ex);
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
