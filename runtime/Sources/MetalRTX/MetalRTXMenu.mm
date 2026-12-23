// MetalRTXMenu.mm — Semi-transparent top-right MRTX button, live FPS pill,
// and compact touch-friendly floating settings panel.
// Zero non-trivial C++ global constructors (uses os_unfair_lock + plain struct).

#import "MetalRTXMenu.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <os/lock.h>

static os_unfair_lock g_settingsLock = OS_UNFAIR_LOCK_INIT;
static MetalRTXSettingsSnapshot g_settings = {
    YES,   // shadersEnabled
    0.55f, // bloomIntensity
    0.50f, // fogIntensity
    1.05f, // exposure
    0.35f, // vibrance
    1.00f, // renderScale (100% default for v0.3)
    YES    // vignetteSharpen
};
static BOOL g_settingsLoaded = NO;
static MetalRTXDumpCallback g_dumpCallback = nullptr;

// Trivial global FPS tracking state (no dynamic constructors).
static os_unfair_lock g_fpsLock = OS_UNFAIR_LOCK_INIT;
static double g_fpsWindowStart = 0.0;
static int g_fpsFrameCount = 0;

static NSString *const kKeyShadersEnabled  = @"com.metalrtx.shadersEnabled";
static NSString *const kKeyBloom           = @"com.metalrtx.bloomIntensity";
static NSString *const kKeyFog             = @"com.metalrtx.fogIntensity";
static NSString *const kKeyExposure        = @"com.metalrtx.exposure";
static NSString *const kKeyVibrance        = @"com.metalrtx.vibrance";
static NSString *const kKeyRenderScale     = @"com.metalrtx.renderScale";
static NSString *const kKeyVignetteSharpen = @"com.metalrtx.vignetteSharpen";

static float clampf(float v, float lo, float hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static void saveSettingsLocked(const MetalRTXSettingsSnapshot *s) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (!ud) return;
    [ud setBool:s->shadersEnabled forKey:kKeyShadersEnabled];
    [ud setFloat:s->bloomIntensity forKey:kKeyBloom];
    [ud setFloat:s->fogIntensity forKey:kKeyFog];
    [ud setFloat:s->exposure forKey:kKeyExposure];
    [ud setFloat:s->vibrance forKey:kKeyVibrance];
    [ud setFloat:s->renderScale forKey:kKeyRenderScale];
    [ud setBool:s->vignetteSharpen forKey:kKeyVignetteSharpen];
}

extern "C" void MetalRTXMenuLoadSettings(void) {
    os_unfair_lock_lock(&g_settingsLock);
    if (!g_settingsLoaded) {
        g_settingsLoaded = YES;
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        if (ud) {
            if ([ud objectForKey:kKeyShadersEnabled]) g_settings.shadersEnabled = [ud boolForKey:kKeyShadersEnabled];
            if ([ud objectForKey:kKeyBloom])          g_settings.bloomIntensity = clampf([ud floatForKey:kKeyBloom], 0.0f, 1.5f);
            if ([ud objectForKey:kKeyFog])            g_settings.fogIntensity = clampf([ud floatForKey:kKeyFog], 0.0f, 1.5f);
            if ([ud objectForKey:kKeyExposure])       g_settings.exposure = clampf([ud floatForKey:kKeyExposure], 0.6f, 1.8f);
            if ([ud objectForKey:kKeyVibrance])       g_settings.vibrance = clampf([ud floatForKey:kKeyVibrance], 0.0f, 1.0f);
            if ([ud objectForKey:kKeyRenderScale]) {
                float sc = [ud floatForKey:kKeyRenderScale];
                if (sc < 0.70f) g_settings.renderScale = 0.65f;
                else if (sc < 0.88f) g_settings.renderScale = 0.75f;
                else g_settings.renderScale = 1.00f;
            }
            if ([ud objectForKey:kKeyVignetteSharpen]) g_settings.vignetteSharpen = [ud boolForKey:kKeyVignetteSharpen];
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

@interface MetalRTXMenuController : NSObject
@property (nonatomic, weak) UIButton *toggleButton;
@property (nonatomic, weak) UILabel *fpsLabel;
@property (nonatomic, weak) UIView *panelView;
@property (nonatomic, weak) UIButton *dumpButton;
@property (nonatomic, weak) UILabel *bloomValueLabel;
@property (nonatomic, weak) UILabel *fogValueLabel;
@property (nonatomic, weak) UILabel *exposureValueLabel;
@property (nonatomic, weak) UILabel *vibranceValueLabel;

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

- (UILabel *)makeLabel:(NSString *)text fontSize:(CGFloat)size bold:(BOOL)bold color:(UIColor *)color {
    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = text;
    lbl.font = bold ? [UIFont boldSystemFontOfSize:size] : [UIFont monospacedDigitSystemFontOfSize:size weight:UIFontWeightMedium];
    lbl.textColor = color;
    return lbl;
}

- (UIView *)makeSliderRowWithTitle:(NSString *)title
                               min:(float)minVal
                               max:(float)maxVal
                             value:(float)value
                            action:(SEL)action
                        outValueLb:(UILabel *__strong *)outValLbl {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *titleLbl = [self makeLabel:title fontSize:11.0 bold:YES color:[UIColor colorWithWhite:0.92 alpha:1.0]];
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
        [slider.topAnchor constraintEqualToAnchor:titleLbl.bottomAnchor constant:2.0],
        [slider.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [slider.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [slider.bottomAnchor constraintEqualToAnchor:row.bottomAnchor]
    ]];

    if (outValLbl) *outValLbl = valLbl;
    return row;
}

- (void)installIntoWindow:(UIWindow *)window {
    if (!window || self.toggleButton != nil) return;
    MetalRTXMenuLoadSettings();
    MetalRTXSettingsSnapshot s = MetalRTXMenuGetSettings();

    UILayoutGuide *safe = window.safeAreaLayoutGuide;

    // Compact live FPS pill.
    UILabel *fps = [[UILabel alloc] init];
    fps.translatesAutoresizingMaskIntoConstraints = NO;
    fps.text = @"-- FPS";
    fps.textAlignment = NSTextAlignmentCenter;
    fps.font = [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightSemibold];
    fps.textColor = [UIColor colorWithRed:0.48 green:0.96 blue:0.65 alpha:1.0];
    fps.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.09 alpha:0.68];
    fps.layer.cornerRadius = 6.0;
    fps.layer.masksToBounds = YES;
    fps.layer.borderWidth = 0.75;
    fps.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
    fps.layer.zPosition = 9998.0;
    [window addSubview:fps];
    self.fpsLabel = fps;

    // Top-right MRTX pill button.
    UIButton *mrtxBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    mrtxBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [mrtxBtn setTitle:@"MRTX" forState:UIControlStateNormal];
    [mrtxBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    mrtxBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    mrtxBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.10 blue:0.16 alpha:0.74];
    mrtxBtn.layer.cornerRadius = 7.0;
    mrtxBtn.layer.borderWidth = 0.9;
    mrtxBtn.layer.borderColor = [UIColor colorWithRed:0.32 green:0.78 blue:1.0 alpha:0.60].CGColor;
    mrtxBtn.layer.zPosition = 9999.0;
    [mrtxBtn addTarget:self action:@selector(onTogglePanel:) forControlEvents:UIControlEventTouchUpInside];
    [window addSubview:mrtxBtn];
    self.toggleButton = mrtxBtn;

    // Floating compact settings panel (hidden initially).
    UIView *panel = [[UIView alloc] init];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.hidden = YES;
    panel.backgroundColor = [UIColor colorWithRed:0.06 green:0.07 blue:0.11 alpha:0.86];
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

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8.0;
    [panel addSubview:stack];

    // Header row.
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *title = [self makeLabel:@"MetalRTX v0.3" fontSize:13.0 bold:YES color:[UIColor whiteColor]];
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
        [header.heightAnchor constraintEqualToConstant:24.0]
    ]];
    [stack addArrangedSubview:header];

    // Master Shaders ON/OFF switch.
    UIView *shaderRow = [[UIView alloc] init];
    shaderRow.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *shLbl = [self makeLabel:@"Shaders" fontSize:12.0 bold:YES color:[UIColor whiteColor]];
    UISwitch *shSwitch = [[UISwitch alloc] init];
    shSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    shSwitch.on = s.shadersEnabled;
    shSwitch.onTintColor = [UIColor colorWithRed:0.20 green:0.74 blue:1.0 alpha:1.0];
    shSwitch.transform = CGAffineTransformMakeScale(0.78, 0.78);
    [shSwitch addTarget:self action:@selector(onShadersChanged:) forControlEvents:UIControlEventValueChanged];
    [shaderRow addSubview:shLbl];
    [shaderRow addSubview:shSwitch];
    [NSLayoutConstraint activateConstraints:@[
        [shLbl.centerYAnchor constraintEqualToAnchor:shaderRow.centerYAnchor],
        [shLbl.leadingAnchor constraintEqualToAnchor:shaderRow.leadingAnchor],
        [shSwitch.centerYAnchor constraintEqualToAnchor:shaderRow.centerYAnchor],
        [shSwitch.trailingAnchor constraintEqualToAnchor:shaderRow.trailingAnchor],
        [shaderRow.heightAnchor constraintEqualToConstant:28.0]
    ]];
    [stack addArrangedSubview:shaderRow];

    // Sliders.
    UILabel *bloomVal = nil, *fogVal = nil, *expVal = nil, *vibVal = nil;
    [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Bloom" min:0.0f max:1.5f value:s.bloomIntensity action:@selector(onBloomChanged:) outValueLb:&bloomVal]];
    [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Atmospheric Fog" min:0.0f max:1.5f value:s.fogIntensity action:@selector(onFogChanged:) outValueLb:&fogVal]];
    [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Exposure" min:0.6f max:1.8f value:s.exposure action:@selector(onExposureChanged:) outValueLb:&expVal]];
    [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Vibrance" min:0.0f max:1.0f value:s.vibrance action:@selector(onVibranceChanged:) outValueLb:&vibVal]];
    self.bloomValueLabel = bloomVal;
    self.fogValueLabel = fogVal;
    self.exposureValueLabel = expVal;
    self.vibranceValueLabel = vibVal;

    // MetalFX Spatial scale segmented control.
    UILabel *scaleLbl = [self makeLabel:@"MetalFX Scale" fontSize:11.0 bold:YES color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    [stack addArrangedSubview:scaleLbl];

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
    [stack addArrangedSubview:seg];
    [seg.heightAnchor constraintEqualToConstant:26.0].active = YES;

    // Vignette & Sharpen switch.
    UIView *vigRow = [[UIView alloc] init];
    vigRow.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *vigLbl = [self makeLabel:@"Sharpen & Vignette" fontSize:11.0 bold:YES color:[UIColor colorWithWhite:0.92 alpha:1.0]];
    UISwitch *vigSwitch = [[UISwitch alloc] init];
    vigSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    vigSwitch.on = s.vignetteSharpen;
    vigSwitch.onTintColor = [UIColor colorWithRed:0.20 green:0.74 blue:1.0 alpha:1.0];
    vigSwitch.transform = CGAffineTransformMakeScale(0.72, 0.72);
    [vigSwitch addTarget:self action:@selector(onVignetteSharpenChanged:) forControlEvents:UIControlEventValueChanged];
    [vigRow addSubview:vigLbl];
    [vigRow addSubview:vigSwitch];
    [NSLayoutConstraint activateConstraints:@[
        [vigLbl.centerYAnchor constraintEqualToAnchor:vigRow.centerYAnchor],
        [vigLbl.leadingAnchor constraintEqualToAnchor:vigRow.leadingAnchor],
        [vigSwitch.centerYAnchor constraintEqualToAnchor:vigRow.centerYAnchor],
        [vigSwitch.trailingAnchor constraintEqualToAnchor:vigRow.trailingAnchor],
        [vigRow.heightAnchor constraintEqualToConstant:26.0]
    ]];
    [stack addArrangedSubview:vigRow];

    // Phase 0 logger Dump Frame button.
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
    [stack addArrangedSubview:dumpBtn];
    [dumpBtn.heightAnchor constraintEqualToConstant:28.0].active = YES;
    self.dumpButton = dumpBtn;

    [NSLayoutConstraint activateConstraints:@[
        [mrtxBtn.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6.0],
        [mrtxBtn.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-10.0],
        [mrtxBtn.widthAnchor constraintEqualToConstant:58.0],
        [mrtxBtn.heightAnchor constraintEqualToConstant:26.0],

        [fps.centerYAnchor constraintEqualToAnchor:mrtxBtn.centerYAnchor],
        [fps.trailingAnchor constraintEqualToAnchor:mrtxBtn.leadingAnchor constant:-6.0],
        [fps.widthAnchor constraintEqualToConstant:52.0],
        [fps.heightAnchor constraintEqualToConstant:22.0],

        [panel.topAnchor constraintEqualToAnchor:mrtxBtn.bottomAnchor constant:8.0],
        [panel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-10.0],
        [panel.widthAnchor constraintEqualToConstant:252.0],

        [stack.topAnchor constraintEqualToAnchor:panel.topAnchor constant:12.0],
        [stack.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-12.0],
        [stack.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:14.0],
        [stack.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-14.0]
    ]];

    NSLog(@"[MetalRTX] Installed MRTX menu & FPS pill");
}

- (void)onTogglePanel:(UIButton *)sender {
    UIView *panel = self.panelView;
    if (!panel) return;
    panel.hidden = !panel.hidden;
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
    float v = clampf(sender.value, 0.6f, 1.8f);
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

- (void)onVignetteSharpenChanged:(UISwitch *)sender {
    os_unfair_lock_lock(&g_settingsLock);
    g_settings.vignetteSharpen = sender.on;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

- (void)onDumpTapped:(UIButton *)sender {
    if (g_dumpCallback) {
        g_dumpCallback();
    }
}

- (void)updateFPS:(double)fps {
    UILabel *lbl = self.fpsLabel;
    if (!lbl) return;
    int rounded = (int)(fps + 0.5);
    lbl.text = [NSString stringWithFormat:@"%d FPS", rounded];
    if (rounded >= 50) {
        lbl.textColor = [UIColor colorWithRed:0.46 green:0.96 blue:0.64 alpha:1.0];
    } else if (rounded >= 30) {
        lbl.textColor = [UIColor colorWithRed:1.0 green:0.84 blue:0.35 alpha:1.0];
    } else {
        lbl.textColor = [UIColor colorWithRed:1.0 green:0.45 blue:0.42 alpha:1.0];
    }
}

- (void)setDumpStatus:(NSString *)status {
    UIButton *btn = self.dumpButton;
    if (btn && status) {
        [btn setTitle:status forState:UIControlStateNormal];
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

extern "C" void MetalRTXMenuInstallWithRetry(int remainingAttempts, MetalRTXDumpCallback dumpCallback) {
    if (dumpCallback) g_dumpCallback = dumpCallback;
    if (remainingAttempts <= 0) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if ([MetalRTXMenuController shared].toggleButton != nil) return;
        UIWindow *window = findActiveKeyWindow();
        if (!window) {
            MetalRTXMenuInstallWithRetry(remainingAttempts - 1, nullptr);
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
