// MetalRTXMenu.mm — Sodium / Iris-inspired MetalRTX settings UI.
// Plain UIKit only: smoked translucent panels, sharp corners, monospaced type,
// live search, 2-column layout, safe-area + GUI Scale relayout, and real controls.

#import "MetalRTXMenu.h"
#import "MRTXPackManager.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <os/lock.h>

extern "C" void MetalRTXSetPlanBMode(int mode);
extern "C" int MetalRTXPlanBGetMode(void);
extern "C" void MetalRTXPlanBGetDiagnostics(uint32_t *lastFrameHookedDraws,
                                             uint32_t *totalPsoCached,
                                             int32_t *psoCompileStatus,
                                             bool *detectedVV);
extern "C" const char *MetalRTXPlanBGetSkipDiagnostics(uint32_t *descs, uint32_t *lastAttrCount);

static NSString *const kMRTXVersionBanner = @"MetalRTX v0.8.0";
static NSString *const kMRTXVersionBadge  = @"v0.8.0";

static const CGFloat kBasePanelWidth   = 500.0;
static const CGFloat kBasePanelHeight  = 620.0;
static const CGFloat kBaseSidebarWidth = 160.0;
static const CGFloat kBaseRowHeight    = 36.0;
static const CGFloat kBaseHeaderHeight = 40.0;
static const CGFloat kBaseStepperWidth = 132.0;
static const CGFloat kBaseSliderWidth  = 154.0;
static const CGFloat kBaseActionWidth  = 82.0;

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
    NO,    // ssShadowsEnabled
    0,     // dimensionOverride (Auto)
    NO,    // vvShadowBridgeEnabled
    0,     // vvDebugView (0=Off)
    NO,    // skipRedundantVVPasses
    0      // gbufDebugView (0=OFF, in-memory only)
};
static NSInteger g_guiScaleSetting = 0; // 0=Auto, 1=0.75x, 2=1.0x, 3=1.25x, 4=1.5x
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
static NSString *const kKeyGuiScale          = @"com.metalrtx.guiScale";
static NSString *const kKeyPlanBMode         = @"com.metalrtx.planBMode";

static inline float clampf(float v, float lo, float hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static inline UIColor *mrtxPanelBG(void) {
    return [UIColor colorWithRed:10.0/255.0 green:12.0/255.0 blue:16.0/255.0 alpha:0.82];
}
static inline UIColor *mrtxPanelDeepBG(void) {
    return [UIColor colorWithRed:7.0/255.0 green:9.0/255.0 blue:12.0/255.0 alpha:0.72];
}
static inline UIColor *mrtxRowBG(void) { return [UIColor colorWithWhite:1.0 alpha:0.035]; }
static inline UIColor *mrtxDivider(void) { return [UIColor colorWithWhite:0.35 alpha:0.28]; }
static inline UIColor *mrtxDarkBorder(void) { return [UIColor colorWithWhite:0.0 alpha:0.90]; }
static inline UIColor *mrtxAccent(void) {
    return [UIColor colorWithRed:0.36 green:0.72 blue:0.98 alpha:1.0];
}
static inline UIColor *mrtxGreen(void) {
    return [UIColor colorWithRed:0.34 green:0.82 blue:0.47 alpha:1.0];
}
static inline UIColor *mrtxRed(void) {
    return [UIColor colorWithRed:0.88 green:0.35 blue:0.35 alpha:1.0];
}
static inline UIColor *mrtxAmber(void) {
    return [UIColor colorWithRed:0.95 green:0.72 blue:0.22 alpha:1.0];
}
static inline UIColor *mrtxText(void) { return [UIColor colorWithWhite:0.93 alpha:1.0]; }
static inline UIColor *mrtxMuted(void) { return [UIColor colorWithWhite:0.58 alpha:1.0]; }

static inline void applyLabelShadow(UILabel *lbl) {
    if (!lbl) return;
    lbl.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.88];
    lbl.shadowOffset = CGSizeMake(0.0, 1.0);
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
        YES, 0.35f, 0.35f, 1.05f, 0.20f, 1.00f, YES, NO,
        0, 0, 1.00f, YES, NO, 0, NO, 0, NO, 0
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
            if ([ud objectForKey:kKeyGuiScale]) {
                NSInteger gs = [ud integerForKey:kKeyGuiScale];
                g_guiScaleSetting = (gs >= 0 && gs <= 4) ? gs : 0;
            } else {
                g_guiScaleSetting = 0;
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

static void mutateSettings(dispatch_block_t block) {
    os_unfair_lock_lock(&g_settingsLock);
    block();
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
}

@class MetalRTXMenuController;

@interface MRTXOverlayRootView : UIView
@property (nonatomic, copy) dispatch_block_t layoutCallback;
@property (nonatomic, assign) CGSize lastNotifiedSize;
@property (nonatomic, assign) UIEdgeInsets lastNotifiedInsets;
@property (nonatomic, weak) UIView *pillButton;
@property (nonatomic, weak) UIView *panelView;
@property (nonatomic, weak) UIView *backdropView;
@end

@implementation MRTXOverlayRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha <= 0.01 || !self.userInteractionEnabled) return nil;
    UIView *panel = self.panelView;
    UIView *pill = self.pillButton;
    UIView *backdrop = self.backdropView;
    BOOL menuOpen = (panel != nil && !panel.hidden);

    if (!menuOpen) {
        if (backdrop) {
            backdrop.hidden = YES;
            backdrop.userInteractionEnabled = NO;
        }
        if (!pill || pill.hidden) return nil;
        CGPoint inPill = [pill convertPoint:point fromView:self];
        if ([pill pointInside:inPill withEvent:event]) {
            UIView *hit = [pill hitTest:inPill withEvent:event];
            return hit ?: pill;
        }
        return nil;
    }

    if (panel) {
        CGPoint inPanel = [panel convertPoint:point fromView:self];
        if ([panel pointInside:inPanel withEvent:event]) {
            UIView *hit = [panel hitTest:inPanel withEvent:event];
            if (hit) return hit;
        }
    }
    if (pill && !pill.hidden) {
        CGPoint inPill = [pill convertPoint:point fromView:self];
        if ([pill pointInside:inPill withEvent:event]) {
            UIView *hit = [pill hitTest:inPill withEvent:event];
            return hit ?: pill;
        }
    }
    if (backdrop && !backdrop.hidden && backdrop.userInteractionEnabled) {
        CGPoint inBackdrop = [backdrop convertPoint:point fromView:self];
        if ([backdrop pointInside:inBackdrop withEvent:event]) {
            UIView *hit = [backdrop hitTest:inBackdrop withEvent:event];
            return hit ?: backdrop;
        }
    }
    return nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize sz = self.bounds.size;
    UIEdgeInsets ins = self.safeAreaInsets;
    if (!CGSizeEqualToSize(sz, self.lastNotifiedSize) ||
        !UIEdgeInsetsEqualToEdgeInsets(ins, self.lastNotifiedInsets)) {
        self.lastNotifiedSize = sz;
        self.lastNotifiedInsets = ins;
        if (self.layoutCallback) self.layoutCallback();
    }
}
- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self setNeedsLayout];
}
@end

typedef NS_ENUM(NSInteger, MRTXControlKind) {
    MRTXControlKindBool = 0,
    MRTXControlKindEnum,
    MRTXControlKindSlider,
    MRTXControlKindPack,
    MRTXControlKindProfile,
    MRTXControlKindPackBool,
    MRTXControlKindPackEnum,
    MRTXControlKindPackSlider
};

@interface MRTXControlBinding : NSObject
@property (nonatomic, assign) MRTXControlKind kind;
@property (nonatomic, strong) NSString *key;
@property (nonatomic, assign) NSInteger currentIndex;
@property (nonatomic, strong) NSArray<NSString *> *choices;
@property (nonatomic, strong) NSArray<NSString *> *choiceIds;
@property (nonatomic, strong) MRTXPackOption *packOption;
@property (nonatomic, weak) UILabel *valueLabel;
@property (nonatomic, weak) UIButton *checkboxButton;
@property (nonatomic, weak) UISlider *sliderControl;
@property (nonatomic, assign) float sliderMin;
@property (nonatomic, assign) float sliderMax;
@property (nonatomic, assign) BOOL isIntSlider;
@end
@implementation MRTXControlBinding
@end

@interface MetalRTXMenuController : NSObject
@property (nonatomic, weak) UIWindow *hostWindow;
@property (nonatomic, weak) MRTXOverlayRootView *overlayRoot;
@property (nonatomic, weak) UIButton *pillButton;
@property (nonatomic, weak) UIView *pillDotView;
@property (nonatomic, weak) UILabel *pillFpsLabel;
@property (nonatomic, weak) NSLayoutConstraint *pillTopConstraint;
@property (nonatomic, weak) NSLayoutConstraint *pillTrailingConstraint;
@property (nonatomic, assign) CGFloat dragStartTop;
@property (nonatomic, assign) CGFloat dragStartTrailing;

@property (nonatomic, weak) UIView *panelView;
@property (nonatomic, weak) UIView *backdropView;
@property (nonatomic, weak) UILabel *planBDiagLabel;
@property (nonatomic, strong) NSTimer *planBDiagTimer;
@property (nonatomic, weak) NSLayoutConstraint *panelWidthConstraint;
@property (nonatomic, weak) NSLayoutConstraint *panelHeightConstraint;
@property (nonatomic, weak) UITextField *searchField;
@property (nonatomic, weak) UIStackView *navStack;
@property (nonatomic, weak) UIScrollView *navScrollView;
@property (nonatomic, weak) UILabel *statusLabel;
@property (nonatomic, weak) UIStackView *rightStack;
@property (nonatomic, weak) UIScrollView *rightScrollView;
@property (nonatomic, weak) UILabel *rightHeaderLabel;
@property (nonatomic, weak) UIButton *dumpButton;
@property (nonatomic, strong) NSString *activeSection;
@property (nonatomic, strong) NSString *searchQuery;
@property (nonatomic, strong) NSArray<NSString *> *sectionKeys;
@property (nonatomic, strong) NSArray<NSString *> *sectionTitles;
@property (nonatomic, strong) NSMutableArray<MRTXControlBinding *> *bindings;
@property (nonatomic, assign) CGFloat uiScale;
@property (nonatomic, assign) CGFloat panelWidth;
@property (nonatomic, assign) CGFloat panelHeight;
@property (nonatomic, assign) CGFloat sidebarWidth;
@property (nonatomic, assign) CGFloat rowHeight;
@property (nonatomic, assign) CGSize lastSafeSize;
@property (nonatomic, strong) NSString *lastRawStatus;
@property (nonatomic, assign) BOOL lastCompiling;
@property (nonatomic, assign) BOOL lastHasError;
@property (nonatomic, strong) NSString *lastDumpStatus;

+ (instancetype)shared;
- (void)installIntoWindow:(UIWindow *)window;
- (void)updateFPS:(double)fps;
- (void)setDumpStatus:(NSString *)status;
- (void)refreshPlanBDiagnostics;
- (void)startPlanBDiagTimer;
- (void)stopPlanBDiagTimer;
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
        _bindings = [NSMutableArray array];
        _activeSection = @"general";
        _searchQuery = @"";
        _sectionKeys = @[@"general", @"planb", @"quality", @"packs", @"display", @"diagnostics"];
        _sectionTitles = @[@"General", @"Plan B", @"Quality", @"Shader Packs", @"Display & UI", @"Diagnostics"];
        _uiScale = 1.0;
        _panelWidth = kBasePanelWidth;
        _panelHeight = kBasePanelHeight;
        _sidebarWidth = kBaseSidebarWidth;
        _rowHeight = kBaseRowHeight;
        _lastDumpStatus = @"Dump";
        _lastRawStatus = @"";
    }
    return self;
}

- (id<MTLDevice>)currentDevice {
    return g_deviceCallback ? g_deviceCallback() : nil;
}

- (UIFont *)mono:(CGFloat)size weight:(UIFontWeight)weight {
    return [UIFont monospacedSystemFontOfSize:MAX(size, 8.5) weight:weight];
}

- (UILabel *)makeLabel:(NSString *)text
                  size:(CGFloat)size
                weight:(UIFontWeight)weight
                 color:(UIColor *)color {
    UILabel *lbl = [[UILabel alloc] init];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.text = text;
    lbl.font = [self mono:size weight:weight];
    lbl.textColor = color;
    lbl.backgroundColor = [UIColor clearColor];
    applyLabelShadow(lbl);
    return lbl;
}

- (UIButton *)makeSharpButtonWithTitle:(NSString *)title
                                 size:(CGFloat)size
                               weight:(UIFontWeight)weight
                                color:(UIColor *)color {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.userInteractionEnabled = YES;
    btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.055];
    btn.layer.cornerRadius = 2.0;
    btn.layer.borderWidth = 1.0;
    btn.layer.borderColor = mrtxDarkBorder().CGColor;
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:color forState:UIControlStateNormal];
    btn.titleLabel.font = [self mono:size weight:weight];
    btn.titleLabel.adjustsFontSizeToFitWidth = YES;
    btn.titleLabel.minimumScaleFactor = 0.72;
    btn.titleLabel.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.88];
    btn.titleLabel.shadowOffset = CGSizeMake(0.0, 1.0);
    return btn;
}

- (void)applyButtonTitle:(UIButton *)btn title:(NSString *)title size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color {
    if (!btn) return;
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:color forState:UIControlStateNormal];
    btn.titleLabel.font = [self mono:size weight:weight];
}

- (void)updateCheckbox:(UIButton *)btn on:(BOOL)on {
    if (!btn) return;
    [btn setTitle:on ? @"✓" : @"✕" forState:UIControlStateNormal];
    [btn setTitleColor:on ? mrtxGreen() : mrtxRed() forState:UIControlStateNormal];
    btn.backgroundColor = on
        ? [UIColor colorWithRed:0.34 green:0.82 blue:0.47 alpha:0.13]
        : [UIColor colorWithRed:0.88 green:0.35 blue:0.35 alpha:0.10];
    btn.layer.borderColor = (on ? mrtxGreen() : mrtxRed()).CGColor;
}

- (NSString *)titleForSection:(NSString *)key {
    NSUInteger idx = [self.sectionKeys indexOfObject:key];
    if (idx == NSNotFound) return key;
    return self.sectionTitles[idx];
}

#pragma mark - Metrics, Safe Area & Layout

- (CGSize)currentSafeSize {
    if (self.overlayRoot) {
        CGSize s = self.overlayRoot.safeAreaLayoutGuide.layoutFrame.size;
        if (s.width > 1.0 && s.height > 1.0) return s;
    }
    UIWindow *w = self.hostWindow;
    if (!w) return CGSizeMake(390.0, 760.0);
    UIEdgeInsets insets = w.safeAreaInsets;
    CGFloat ww = MAX(1.0, w.bounds.size.width - insets.left - insets.right);
    CGFloat wh = MAX(1.0, w.bounds.size.height - insets.top - insets.bottom);
    return CGSizeMake(ww, wh);
}

- (CGFloat)requestedScaleForSafeSize:(CGSize)safeSize {
    if (g_guiScaleSetting == 1) return 0.75;
    if (g_guiScaleSetting == 2) return 1.00;
    if (g_guiScaleSetting == 3) return 1.25;
    if (g_guiScaleSetting == 4) return 1.50;
    CGFloat shortSide = MIN(safeSize.width, safeSize.height);
    if (shortSide < 360.0) return 0.70;
    if (shortSide < 410.0) return 0.76;
    if (shortSide < 500.0) return 0.80;
    if (shortSide < 768.0) return 0.88;
    return 1.00;
}

- (void)updateMetricsForSafeSize:(CGSize)safeSize {
    CGFloat requested = [self requestedScaleForSafeSize:safeSize];
    CGFloat fitW = MAX(240.0, safeSize.width - 16.0);
    CGFloat fitH = MAX(220.0, safeSize.height - 16.0);
    CGFloat maxScale = MIN(fitW / kBasePanelWidth, fitH / kBasePanelHeight);
    CGFloat scale = MIN(requested, maxScale);
    if (scale < 0.45) scale = 0.45;
    self.uiScale = scale;
    CGFloat naturalW = floor(kBasePanelWidth * scale);
    CGFloat minUsableW = MIN(fitW, 420.0);
    self.panelWidth = MIN(fitW, MAX(naturalW, minUsableW));
    self.panelHeight = MIN(fitH, floor(kBasePanelHeight * scale));
    CGFloat side = floor(kBaseSidebarWidth * scale);
    side = MAX(104.0, side);
    self.sidebarWidth = MIN(side, floor(self.panelWidth * 0.42));
    self.rowHeight = MAX(34.0, round(kBaseRowHeight * scale));
}

- (void)applyMetricConstraints {
    if (self.panelWidthConstraint) self.panelWidthConstraint.constant = self.panelWidth;
    if (self.panelHeightConstraint) self.panelHeightConstraint.constant = self.panelHeight;
}

- (void)clampPillPosition {
    if (!self.pillButton || !self.pillTopConstraint || !self.pillTrailingConstraint || !self.overlayRoot) return;
    CGRect safeFrame = self.overlayRoot.safeAreaLayoutGuide.layoutFrame;
    if (safeFrame.size.width < 10.0 || safeFrame.size.height < 10.0) return;
    CGFloat pillW = self.pillButton.bounds.size.width > 1.0 ? self.pillButton.bounds.size.width : 96.0;
    CGFloat pillH = self.pillButton.bounds.size.height > 1.0 ? self.pillButton.bounds.size.height : 34.0;
    CGFloat minTrailing = -(MAX(safeFrame.size.width - pillW - 8.0, 8.0));
    CGFloat maxTrailing = -8.0;
    CGFloat minTop = 8.0;
    CGFloat maxTop = MAX(safeFrame.size.height - pillH - 8.0, 8.0);
    CGFloat t = MIN(MAX(self.pillTrailingConstraint.constant, minTrailing), maxTrailing);
    CGFloat top = MIN(MAX(self.pillTopConstraint.constant, minTop), maxTop);
    self.pillTrailingConstraint.constant = t;
    self.pillTopConstraint.constant = top;
}

- (void)handleRootLayoutChanged {
    if (!self.overlayRoot || !self.hostWindow) return;
    CGSize safeSize = [self currentSafeSize];
    if (safeSize.width < 1.0 || safeSize.height < 1.0) return;
    CGSize oldSafe = self.lastSafeSize;
    CGFloat oldScale = self.uiScale;
    [self updateMetricsForSafeSize:safeSize];
    [self applyMetricConstraints];
    [self clampPillPosition];
    BOOL scaleChanged = fabs(self.uiScale - oldScale) > 0.004;
    BOOL sizeChanged = !CGSizeEqualToSize(oldSafe, safeSize);
    self.lastSafeSize = safeSize;
    if ((scaleChanged || sizeChanged) && self.panelView && !self.panelView.hidden) {
        [self rebuildPanelContent];
    }
}

#pragma mark - Panel Construction

- (UIButton *)makeNavButtonWithTitle:(NSString *)title
                                 tag:(NSInteger)tag
                            selected:(BOOL)selected
                               count:(NSInteger)count {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.tag = tag;
    btn.backgroundColor = selected ? [UIColor colorWithWhite:1.0 alpha:0.085] : [UIColor clearColor];
    btn.layer.cornerRadius = 0.0;
    [btn addTarget:self action:@selector(onSectionTapped:) forControlEvents:UIControlEventTouchUpInside];

    UIView *bar = [[UIView alloc] init];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    bar.userInteractionEnabled = NO;
    bar.backgroundColor = selected ? mrtxAccent() : [UIColor clearColor];
    [btn addSubview:bar];

    CGFloat fontSize = MAX(10.5, 12.0 * self.uiScale);
    UILabel *lbl = [self makeLabel:title size:fontSize weight:selected ? UIFontWeightBold : UIFontWeightMedium
                             color:selected ? mrtxText() : [UIColor colorWithWhite:0.66 alpha:1.0]];
    lbl.userInteractionEnabled = NO;
    lbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [btn addSubview:lbl];

    [NSLayoutConstraint activateConstraints:@[
        [btn.heightAnchor constraintGreaterThanOrEqualToConstant:self.rowHeight],
        [bar.leadingAnchor constraintEqualToAnchor:btn.leadingAnchor],
        [bar.topAnchor constraintEqualToAnchor:btn.topAnchor],
        [bar.bottomAnchor constraintEqualToAnchor:btn.bottomAnchor],
        [bar.widthAnchor constraintEqualToConstant:2.0],
        [lbl.leadingAnchor constraintEqualToAnchor:btn.leadingAnchor constant:11.0],
        [lbl.centerYAnchor constraintEqualToAnchor:btn.centerYAnchor],
        [lbl.trailingAnchor constraintLessThanOrEqualToAnchor:btn.trailingAnchor constant:-8.0]
    ]];

    if (count >= 0) {
        UILabel *cnt = [self makeLabel:[NSString stringWithFormat:@"%ld", (long)count]
                                  size:MAX(9.0, 10.0 * self.uiScale)
                                weight:UIFontWeightSemibold
                                 color:mrtxMuted()];
        cnt.userInteractionEnabled = NO;
        cnt.textAlignment = NSTextAlignmentRight;
        [btn addSubview:cnt];
        [NSLayoutConstraint activateConstraints:@[
            [cnt.trailingAnchor constraintEqualToAnchor:btn.trailingAnchor constant:-8.0],
            [cnt.centerYAnchor constraintEqualToAnchor:btn.centerYAnchor],
            [lbl.trailingAnchor constraintLessThanOrEqualToAnchor:cnt.leadingAnchor constant:-6.0]
        ]];
    }
    return btn;
}

- (NSArray<NSString *> *)labelsForSectionKey:(NSString *)key {
    if ([key isEqualToString:@"general"]) {
        return @[@"Shaders Enabled", @"Exposure", @"Bloom", @"Atmospheric Fog", @"Vibrance", @"Vignette + Sharpen"];
    }
    if ([key isEqualToString:@"planb"]) {
        return @[@"Plan B Mode", @"GBuf Debug"];
    }
    if ([key isEqualToString:@"quality"]) {
        return @[@"Render Scale", @"MetalFX Spatial", @"SS Shadows", @"VV Shadow Bridge",
                 @"Skip Redundant VV", @"VV Debug View", @"Weather Override", @"Time Override",
                 @"Dimension Override"];
    }
    if ([key isEqualToString:@"packs"]) {
        NSMutableArray<NSString *> *labels = [NSMutableArray arrayWithArray:
            @[@"Active Pack", @"Rescan Packs", @"Pack Exposure", @"Soft Tonemap"]];
        MRTXPackInfo *pack = [[MRTXPackManager shared] activePackInfo];
        if (pack) {
            if (pack.profileOrder.count > 0) [labels addObject:@"Profile"];
            for (MRTXPackOption *opt in pack.options) {
                if (!opt.hidden && opt.label.length > 0) [labels addObject:opt.label];
            }
        }
        return labels;
    }
    if ([key isEqualToString:@"display"]) {
        return @[@"GUI Scale"];
    }
    if ([key isEqualToString:@"diagnostics"]) {
        return @[@"Dump Frame", @"Reset Defaults"];
    }
    return @[];
}

- (NSInteger)countMatchesForSectionKey:(NSString *)key query:(NSString *)query {
    if (query.length == 0) return 9999;
    NSInteger count = 0;
    for (NSString *label in [self labelsForSectionKey:key]) {
        if ([label rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound) count++;
    }
    return count;
}

- (BOOL)matchesFilter:(NSString *)label {
    if (self.searchQuery.length == 0) return YES;
    return [label rangeOfString:self.searchQuery options:NSCaseInsensitiveSearch].location != NSNotFound;
}

- (void)rebuildNavList {
    UIStackView *nav = self.navStack;
    if (!nav) return;
    for (UIView *v in [nav.arrangedSubviews copy]) {
        [nav removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    CGFloat hdrFont = MAX(8.5, 9.5 * self.uiScale);
    CGFloat hdrH = MAX(22.0, 24.0 * self.uiScale);
    BOOL searching = self.searchQuery.length > 0;

    NSArray<NSArray *> *groups = @[
        @[@"MetalRTX", @[@"general", @"planb", @"quality"]],
        @[@"Shader Packs", @[@"packs"]],
        @[@"Display & UI", @[@"display"]],
        @[@"Diagnostics", @[@"diagnostics"]]
    ];

    for (NSArray *group in groups) {
        NSString *groupTitle = group[0];
        NSArray<NSString *> *keys = group[1];
        NSMutableArray<NSString *> *visible = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
        for (NSString *key in keys) {
            NSInteger c = [self countMatchesForSectionKey:key query:self.searchQuery];
            if (!searching || c > 0) {
                [visible addObject:key];
                counts[key] = @(c);
            }
        }
        if (visible.count == 0) continue;
        UILabel *hdr = [self makeLabel:groupTitle size:hdrFont weight:UIFontWeightBold color:[UIColor colorWithWhite:0.43 alpha:1.0]];
        hdr.translatesAutoresizingMaskIntoConstraints = NO;
        hdr.alpha = 0.95;
        UIView *hdrWrap = [[UIView alloc] init];
        hdrWrap.translatesAutoresizingMaskIntoConstraints = NO;
        [hdrWrap addSubview:hdr];
        [NSLayoutConstraint activateConstraints:@[
            [hdrWrap.heightAnchor constraintEqualToConstant:hdrH],
            [hdr.leadingAnchor constraintEqualToAnchor:hdrWrap.leadingAnchor constant:11.0],
            [hdr.centerYAnchor constraintEqualToAnchor:hdrWrap.centerYAnchor],
            [hdr.trailingAnchor constraintLessThanOrEqualToAnchor:hdrWrap.trailingAnchor constant:-8.0]
        ]];
        [nav addArrangedSubview:hdrWrap];
        for (NSString *key in visible) {
            NSUInteger idx = [self.sectionKeys indexOfObject:key];
            BOOL selected = [key isEqualToString:self.activeSection];
            NSInteger count = searching ? [counts[key] integerValue] : -1;
            UIButton *btn = [self makeNavButtonWithTitle:[self titleForSection:key]
                                                     tag:(NSInteger)idx
                                                selected:selected
                                                   count:count];
            [nav addArrangedSubview:btn];
        }
    }
    if (searching && nav.arrangedSubviews.count == 0) {
        UILabel *none = [self makeLabel:@"No matches" size:MAX(10.0, 11.0 * self.uiScale)
                                 weight:UIFontWeightMedium color:mrtxMuted()];
        UIView *wrap = [[UIView alloc] init];
        wrap.translatesAutoresizingMaskIntoConstraints = NO;
        [wrap addSubview:none];
        [NSLayoutConstraint activateConstraints:@[
            [wrap.heightAnchor constraintEqualToConstant:self.rowHeight],
            [none.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:11.0],
            [none.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor]
        ]];
        [nav addArrangedSubview:wrap];
    }
}

- (void)rebuildPanelContent {
    UIView *panel = self.panelView;
    if (!panel) return;
    for (UIView *v in [panel.subviews copy]) [v removeFromSuperview];
    [self.bindings removeAllObjects];
    self.searchField = nil;
    self.navStack = nil;
    self.navScrollView = nil;
    self.statusLabel = nil;
    self.rightStack = nil;
    self.rightScrollView = nil;
    self.rightHeaderLabel = nil;
    self.dumpButton = nil;
    self.planBDiagLabel = nil;

    CGFloat scale = self.uiScale;
    CGFloat s = self.uiScale;
    CGFloat headerH = MAX(36.0, round(kBaseHeaderHeight * s));
    CGFloat pad = MAX(7.0, round(10.0 * s));

    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    header.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.035];

    UILabel *brand = [self makeLabel:@"MetalRTX" size:MAX(12.0, 15.0 * scale) weight:UIFontWeightBold color:mrtxText()];
    UILabel *ver = [self makeLabel:kMRTXVersionBadge size:MAX(8.5, 10.0 * scale) weight:UIFontWeightSemibold color:mrtxAccent()];
    UIButton *closeBtn = [self makeSharpButtonWithTitle:@"✕" size:MAX(12.0, 14.0 * scale)
                                                 weight:UIFontWeightBold color:mrtxText()];
    [closeBtn addTarget:self action:@selector(onTogglePanel:) forControlEvents:UIControlEventTouchUpInside];

    UIView *headerLine = [[UIView alloc] init];
    headerLine.translatesAutoresizingMaskIntoConstraints = NO;
    headerLine.backgroundColor = mrtxDivider();

    [header addSubview:brand];
    [header addSubview:ver];
    [header addSubview:closeBtn];
    [header addSubview:headerLine];
    [NSLayoutConstraint activateConstraints:@[
        [brand.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:pad],
        [brand.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [ver.leadingAnchor constraintEqualToAnchor:brand.trailingAnchor constant:8.0],
        [ver.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [closeBtn.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-pad],
        [closeBtn.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [closeBtn.widthAnchor constraintEqualToConstant:MAX(32.0, round(34.0 * s))],
        [closeBtn.heightAnchor constraintEqualToConstant:MAX(30.0, round(32.0 * s))],
        [headerLine.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [headerLine.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [headerLine.bottomAnchor constraintEqualToAnchor:header.bottomAnchor],
        [headerLine.heightAnchor constraintEqualToConstant:1.0]
    ]];
    [panel addSubview:header];

    UIView *sidebar = [[UIView alloc] init];
    sidebar.translatesAutoresizingMaskIntoConstraints = NO;
    sidebar.backgroundColor = mrtxPanelDeepBG();
    [panel addSubview:sidebar];

    UIView *vDivider = [[UIView alloc] init];
    vDivider.translatesAutoresizingMaskIntoConstraints = NO;
    vDivider.backgroundColor = mrtxDivider();
    [panel addSubview:vDivider];

    UIView *rightPane = [[UIView alloc] init];
    rightPane.translatesAutoresizingMaskIntoConstraints = NO;
    rightPane.backgroundColor = [UIColor clearColor];
    [panel addSubview:rightPane];

    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:panel.topAnchor],
        [header.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [header.heightAnchor constraintEqualToConstant:headerH],

        [sidebar.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [sidebar.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [sidebar.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor],
        [sidebar.widthAnchor constraintEqualToConstant:self.sidebarWidth],

        [vDivider.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [vDivider.leadingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
        [vDivider.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor],
        [vDivider.widthAnchor constraintEqualToConstant:1.0],

        [rightPane.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [rightPane.leadingAnchor constraintEqualToAnchor:vDivider.trailingAnchor],
        [rightPane.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [rightPane.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor]
    ]];

    // Sidebar: live Search field, grouped section nav, pack status footer.
    UITextField *search = [[UITextField alloc] init];
    search.translatesAutoresizingMaskIntoConstraints = NO;
    search.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.38];
    search.textColor = mrtxText();
    search.tintColor = mrtxAccent();
    search.font = [self mono:MAX(10.0, 11.5 * s) weight:UIFontWeightMedium];
    search.layer.cornerRadius = 2.0;
    search.layer.borderWidth = 1.0;
    search.layer.borderColor = mrtxDivider().CGColor;
    search.autocorrectionType = UITextAutocorrectionTypeNo;
    search.autocapitalizationType = UITextAutocapitalizationTypeNone;
    search.spellCheckingType = UITextSpellCheckingTypeNo;
    search.returnKeyType = UIReturnKeySearch;
    search.clearButtonMode = UITextFieldViewModeWhileEditing;
    search.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:@"Search..."
           attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.48 alpha:1.0],
                        NSFontAttributeName: search.font}];
    search.text = self.searchQuery ?: @"";
    UIView *leftPad = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 8.0, self.rowHeight)];
    search.leftView = leftPad;
    search.leftViewMode = UITextFieldViewModeAlways;
    [search addTarget:self action:@selector(onSearchChanged:) forControlEvents:UIControlEventEditingChanged];
    [sidebar addSubview:search];
    self.searchField = search;

    UIScrollView *navScroll = [[UIScrollView alloc] init];
    navScroll.translatesAutoresizingMaskIntoConstraints = NO;
    navScroll.showsVerticalScrollIndicator = YES;
    navScroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    navScroll.alwaysBounceVertical = NO;
    navScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [sidebar addSubview:navScroll];
    self.navScrollView = navScroll;

    UIStackView *navStack = [[UIStackView alloc] init];
    navStack.translatesAutoresizingMaskIntoConstraints = NO;
    navStack.axis = UILayoutConstraintAxisVertical;
    navStack.spacing = 0.0;
    navStack.alignment = UIStackViewAlignmentFill;
    [navScroll addSubview:navStack];
    self.navStack = navStack;

    UILabel *status = [self makeLabel:@"" size:MAX(8.5, 9.5 * s) weight:UIFontWeightMedium color:mrtxMuted()];
    status.numberOfLines = 2;
    status.lineBreakMode = NSLineBreakByTruncatingTail;
    status.adjustsFontSizeToFitWidth = YES;
    status.minimumScaleFactor = 0.72;
    [sidebar addSubview:status];
    self.statusLabel = status;

    [NSLayoutConstraint activateConstraints:@[
        [search.topAnchor constraintEqualToAnchor:sidebar.topAnchor constant:pad],
        [search.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:pad],
        [search.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-pad],
        [search.heightAnchor constraintEqualToConstant:MAX(32.0, self.rowHeight)],

        [navScroll.topAnchor constraintEqualToAnchor:search.bottomAnchor constant:MAX(6.0, 8.0 * s)],
        [navScroll.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor],
        [navScroll.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
        [navScroll.bottomAnchor constraintEqualToAnchor:status.topAnchor constant:-6.0],

        [navStack.topAnchor constraintEqualToAnchor:navScroll.contentLayoutGuide.topAnchor],
        [navStack.bottomAnchor constraintEqualToAnchor:navScroll.contentLayoutGuide.bottomAnchor],
        [navStack.leadingAnchor constraintEqualToAnchor:navScroll.contentLayoutGuide.leadingAnchor],
        [navStack.trailingAnchor constraintEqualToAnchor:navScroll.contentLayoutGuide.trailingAnchor],
        [navStack.widthAnchor constraintEqualToAnchor:navScroll.frameLayoutGuide.widthAnchor],

        [status.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:pad],
        [status.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-pad],
        [status.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-pad],
        [status.heightAnchor constraintGreaterThanOrEqualToConstant:MAX(22.0, 26.0 * s)]
    ]];

    // Right pane: section header + accent bar + scrollable single-row controls.
    UIView *rightHeader = [[UIView alloc] init];
    rightHeader.translatesAutoresizingMaskIntoConstraints = NO;
    rightHeader.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.018];
    [rightPane addSubview:rightHeader];

    UIView *accentBar = [[UIView alloc] init];
    accentBar.translatesAutoresizingMaskIntoConstraints = NO;
    accentBar.backgroundColor = mrtxAccent();
    [rightHeader addSubview:accentBar];

    UILabel *rightTitle = [self makeLabel:@"" size:MAX(11.0, 13.0 * s) weight:UIFontWeightBold color:mrtxText()];
    rightTitle.lineBreakMode = NSLineBreakByTruncatingTail;
    [rightHeader addSubview:rightTitle];
    self.rightHeaderLabel = rightTitle;

    UIView *headerBottom = [[UIView alloc] init];
    headerBottom.translatesAutoresizingMaskIntoConstraints = NO;
    headerBottom.backgroundColor = mrtxDivider();
    [rightHeader addSubview:headerBottom];

    UIScrollView *rightScroll = [[UIScrollView alloc] init];
    rightScroll.translatesAutoresizingMaskIntoConstraints = NO;
    rightScroll.showsVerticalScrollIndicator = YES;
    rightScroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    rightScroll.alwaysBounceVertical = NO;
    rightScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [rightPane addSubview:rightScroll];
    self.rightScrollView = rightScroll;

    UIStackView *rightStack = [[UIStackView alloc] init];
    rightStack.translatesAutoresizingMaskIntoConstraints = NO;
    rightStack.axis = UILayoutConstraintAxisVertical;
    rightStack.spacing = 0.0;
    rightStack.alignment = UIStackViewAlignmentFill;
    [rightScroll addSubview:rightStack];
    self.rightStack = rightStack;

    [NSLayoutConstraint activateConstraints:@[
        [rightHeader.topAnchor constraintEqualToAnchor:rightPane.topAnchor],
        [rightHeader.leadingAnchor constraintEqualToAnchor:rightPane.leadingAnchor],
        [rightHeader.trailingAnchor constraintEqualToAnchor:rightPane.trailingAnchor],
        [rightHeader.heightAnchor constraintEqualToConstant:MAX(32.0, self.rowHeight)],

        [accentBar.leadingAnchor constraintEqualToAnchor:rightHeader.leadingAnchor],
        [accentBar.topAnchor constraintEqualToAnchor:rightHeader.topAnchor],
        [accentBar.bottomAnchor constraintEqualToAnchor:rightHeader.bottomAnchor],
        [accentBar.widthAnchor constraintEqualToConstant:2.0],

        [rightTitle.leadingAnchor constraintEqualToAnchor:rightHeader.leadingAnchor constant:12.0],
        [rightTitle.trailingAnchor constraintLessThanOrEqualToAnchor:rightHeader.trailingAnchor constant:-8.0],
        [rightTitle.centerYAnchor constraintEqualToAnchor:rightHeader.centerYAnchor],

        [headerBottom.leadingAnchor constraintEqualToAnchor:rightHeader.leadingAnchor],
        [headerBottom.trailingAnchor constraintEqualToAnchor:rightHeader.trailingAnchor],
        [headerBottom.bottomAnchor constraintEqualToAnchor:rightHeader.bottomAnchor],
        [headerBottom.heightAnchor constraintEqualToConstant:1.0],

        [rightScroll.topAnchor constraintEqualToAnchor:rightHeader.bottomAnchor],
        [rightScroll.leadingAnchor constraintEqualToAnchor:rightPane.leadingAnchor],
        [rightScroll.trailingAnchor constraintEqualToAnchor:rightPane.trailingAnchor],
        [rightScroll.bottomAnchor constraintEqualToAnchor:rightPane.bottomAnchor],

        [rightStack.topAnchor constraintEqualToAnchor:rightScroll.contentLayoutGuide.topAnchor],
        [rightStack.bottomAnchor constraintEqualToAnchor:rightScroll.contentLayoutGuide.bottomAnchor],
        [rightStack.leadingAnchor constraintEqualToAnchor:rightScroll.contentLayoutGuide.leadingAnchor],
        [rightStack.trailingAnchor constraintEqualToAnchor:rightScroll.contentLayoutGuide.trailingAnchor],
        [rightStack.widthAnchor constraintEqualToAnchor:rightScroll.frameLayoutGuide.widthAnchor]
    ]];

    [self rebuildNavList];
    [self refreshRightPanel];
    [self refreshStatusFooter];
}

#pragma mark - Rows & Bindings

- (UIView *)makeRowWithTitle:(NSString *)title control:(UIView *)control controlWidth:(CGFloat)controlW {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.backgroundColor = mrtxRowBG();

    UILabel *lbl = [self makeLabel:title
                              size:MAX(10.0, 12.0 * self.uiScale)
                            weight:UIFontWeightMedium
                             color:mrtxText()];
    lbl.numberOfLines = 1;
    lbl.adjustsFontSizeToFitWidth = YES;
    lbl.minimumScaleFactor = 0.72;
    lbl.lineBreakMode = NSLineBreakByTruncatingTail;

    UIView *line = [[UIView alloc] init];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    line.backgroundColor = mrtxDivider();

    [row addSubview:lbl];
    [row addSubview:control];
    [row addSubview:line];
    [NSLayoutConstraint activateConstraints:@[
        [row.heightAnchor constraintGreaterThanOrEqualToConstant:self.rowHeight],
        [lbl.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:12.0],
        [lbl.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [lbl.trailingAnchor constraintLessThanOrEqualToAnchor:control.leadingAnchor constant:-8.0],
        [control.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-10.0],
        [control.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [control.widthAnchor constraintEqualToConstant:controlW],
        [line.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [line.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [line.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [line.heightAnchor constraintEqualToConstant:1.0]
    ]];
    return row;
}

- (UIView *)makeCheckboxForBinding:(MRTXControlBinding *)binding atIndex:(NSInteger)idx on:(BOOL)on {
    UIButton *box = [self makeSharpButtonWithTitle:@"" size:MAX(10.0, 12.0 * self.uiScale)
                                           weight:UIFontWeightBold color:mrtxText()];
    box.layer.cornerRadius = 1.0;
    box.layer.borderWidth = 1.5;
    box.titleLabel.font = [self mono:MAX(10.0, 12.0 * self.uiScale) weight:UIFontWeightBold];
    box.tag = idx;
    [box addTarget:self action:@selector(onCheckboxTapped:) forControlEvents:UIControlEventTouchUpInside];
    binding.checkboxButton = box;
    [self updateCheckbox:box on:on];
    [box.widthAnchor constraintEqualToConstant:MAX(24.0, round(26.0 * self.uiScale))].active = YES;
    [box.heightAnchor constraintEqualToConstant:MAX(24.0, round(26.0 * self.uiScale))].active = YES;
    return box;
}

- (UIView *)makeStepperControlForBinding:(MRTXControlBinding *)binding
                                      tag:(NSInteger)idx
                                   value:(NSString *)valueText
                              controlW:(CGFloat)controlW {
    UIView *box = [[UIView alloc] init];
    box.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *prev = [self makeSharpButtonWithTitle:@"‹" size:MAX(12.0, 14.0 * self.uiScale)
                                             weight:UIFontWeightBold color:mrtxText()];
    prev.tag = idx;
    prev.layer.cornerRadius = 2.0;
    [prev addTarget:self action:@selector(onStepperPrev:) forControlEvents:UIControlEventTouchUpInside];

    UIButton *next = [self makeSharpButtonWithTitle:@"›" size:MAX(12.0, 14.0 * self.uiScale)
                                             weight:UIFontWeightBold color:mrtxText()];
    next.tag = idx;
    next.layer.cornerRadius = 2.0;
    [next addTarget:self action:@selector(onStepperNext:) forControlEvents:UIControlEventTouchUpInside];

    UILabel *val = [self makeLabel:valueText size:MAX(9.5, 11.0 * self.uiScale)
                            weight:UIFontWeightBold color:mrtxText()];
    val.textAlignment = NSTextAlignmentCenter;
    val.numberOfLines = 1;
    val.adjustsFontSizeToFitWidth = YES;
    val.minimumScaleFactor = 0.68;
    val.lineBreakMode = NSLineBreakByTruncatingTail;
    val.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    val.layer.cornerRadius = 2.0;
    val.layer.borderWidth = 1.0;
    val.layer.borderColor = mrtxDivider().CGColor;
    val.layer.masksToBounds = YES;
    binding.valueLabel = val;

    [box addSubview:prev];
    [box addSubview:val];
    [box addSubview:next];
    CGFloat btnW = MAX(28.0, round(30.0 * self.uiScale));
    [NSLayoutConstraint activateConstraints:@[
        [box.widthAnchor constraintEqualToConstant:controlW],
        [box.heightAnchor constraintEqualToConstant:self.rowHeight],
        [prev.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
        [prev.topAnchor constraintEqualToAnchor:box.topAnchor],
        [prev.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
        [prev.widthAnchor constraintEqualToConstant:btnW],
        [val.leadingAnchor constraintEqualToAnchor:prev.trailingAnchor constant:2.0],
        [val.trailingAnchor constraintEqualToAnchor:next.leadingAnchor constant:-2.0],
        [val.topAnchor constraintEqualToAnchor:box.topAnchor constant:2.0],
        [val.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-2.0],
        [next.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
        [next.topAnchor constraintEqualToAnchor:box.topAnchor],
        [next.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
        [next.widthAnchor constraintEqualToConstant:btnW]
    ]];
    return box;
}

- (UIView *)makeBoolRowWithTitle:(NSString *)title key:(NSString *)key on:(BOOL)on {
    MRTXControlBinding *b = [[MRTXControlBinding alloc] init];
    b.kind = MRTXControlKindBool;
    b.key = key;
    NSInteger idx = (NSInteger)self.bindings.count;
    [self.bindings addObject:b];
    UIView *box = [self makeCheckboxForBinding:b atIndex:idx on:on];
    return [self makeRowWithTitle:title control:box controlWidth:MAX(24.0, round(26.0 * self.uiScale))];
}

- (UIView *)makeEnumRowWithTitle:(NSString *)title key:(NSString *)key choices:(NSArray<NSString *> *)choices currentIndex:(NSInteger)cur {
    MRTXControlBinding *b = [[MRTXControlBinding alloc] init];
    b.kind = MRTXControlKindEnum;
    b.key = key;
    b.choices = choices;
    if (choices.count == 0) choices = @[@""];
    if (cur < 0 || cur >= (NSInteger)choices.count) cur = 0;
    b.currentIndex = cur;
    NSInteger idx = (NSInteger)self.bindings.count;
    [self.bindings addObject:b];
    CGFloat controlW = MAX(108.0, round(kBaseStepperWidth * self.uiScale));
    UIView *stepper = [self makeStepperControlForBinding:b tag:idx value:choices[(NSUInteger)cur] controlW:controlW];
    return [self makeRowWithTitle:title control:stepper controlWidth:controlW];
}

- (UIView *)makeSliderRowWithTitle:(NSString *)title key:(NSString *)key value:(double)value min:(float)mn max:(float)mx isInt:(BOOL)isInt {
    if (mx <= mn) mx = mn + 1.0f;
    value = MIN(MAX(value, (double)mn), (double)mx);
    MRTXControlBinding *b = [[MRTXControlBinding alloc] init];
    b.kind = MRTXControlKindSlider;
    b.key = key;
    b.sliderMin = mn;
    b.sliderMax = mx;
    b.isIntSlider = isInt;
    NSInteger idx = (NSInteger)self.bindings.count;
    [self.bindings addObject:b];

    CGFloat controlW = MAX(118.0, round(kBaseSliderWidth * self.uiScale));
    UIView *box = [[UIView alloc] init];
    box.translatesAutoresizingMaskIntoConstraints = NO;
    UISlider *slider = [[UISlider alloc] init];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    slider.minimumValue = mn;
    slider.maximumValue = mx;
    slider.value = (float)value;
    slider.minimumTrackTintColor = mrtxAccent();
    slider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    slider.thumbTintColor = [UIColor whiteColor];
    slider.tag = idx;
    [slider addTarget:self action:@selector(onSliderChanged:) forControlEvents:UIControlEventValueChanged];
    b.sliderControl = slider;

    UILabel *val = [self makeLabel:@"" size:MAX(9.0, 10.5 * self.uiScale)
                            weight:UIFontWeightSemibold color:mrtxText()];
    val.textAlignment = NSTextAlignmentRight;
    val.numberOfLines = 1;
    val.adjustsFontSizeToFitWidth = YES;
    val.minimumScaleFactor = 0.70;
    val.text = isInt ? [NSString stringWithFormat:@"%d", (int)(value + 0.5)] : [NSString stringWithFormat:@"%.2f", value];
    b.valueLabel = val;

    [box addSubview:slider];
    [box addSubview:val];
    CGFloat valW = MAX(36.0, round(42.0 * self.uiScale));
    [NSLayoutConstraint activateConstraints:@[
        [box.widthAnchor constraintEqualToConstant:controlW],
        [box.heightAnchor constraintEqualToConstant:self.rowHeight],
        [slider.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
        [slider.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
        [slider.trailingAnchor constraintEqualToAnchor:val.leadingAnchor constant:-5.0],
        [val.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
        [val.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
        [val.widthAnchor constraintEqualToConstant:valW]
    ]];
    return [self makeRowWithTitle:title control:box controlWidth:controlW];
}

- (UIView *)makePackRowWithChoiceLabels:(NSArray<NSString *> *)labels ids:(NSArray<NSString *> *)ids currentIndex:(NSInteger)cur {
    MRTXControlBinding *b = [[MRTXControlBinding alloc] init];
    b.kind = MRTXControlKindPack;
    b.choices = labels;
    b.choiceIds = ids;
    if (cur < 0 || cur >= (NSInteger)labels.count) cur = 0;
    b.currentIndex = cur;
    NSInteger idx = (NSInteger)self.bindings.count;
    [self.bindings addObject:b];
    CGFloat controlW = MAX(108.0, round(kBaseStepperWidth * self.uiScale));
    UIView *stepper = [self makeStepperControlForBinding:b tag:idx value:labels[(NSUInteger)cur] controlW:controlW];
    return [self makeRowWithTitle:@"Active Pack" control:stepper controlWidth:controlW];
}

- (UIView *)makeProfileRowWithChoices:(NSArray<NSString *> *)choices currentIndex:(NSInteger)cur {
    MRTXControlBinding *b = [[MRTXControlBinding alloc] init];
    b.kind = MRTXControlKindProfile;
    b.choices = choices;
    if (cur < 0 || cur >= (NSInteger)choices.count) cur = 0;
    b.currentIndex = cur;
    NSInteger idx = (NSInteger)self.bindings.count;
    [self.bindings addObject:b];
    CGFloat controlW = MAX(108.0, round(kBaseStepperWidth * self.uiScale));
    NSString *show = choices.count > 0 ? shortProfileLabel(choices[(NSUInteger)cur]) : @"";
    UIView *stepper = [self makeStepperControlForBinding:b tag:idx value:show controlW:controlW];
    return [self makeRowWithTitle:@"Profile" control:stepper controlWidth:controlW];
}

- (UIView *)makePackBoolRowWithOption:(MRTXPackOption *)opt on:(BOOL)on {
    MRTXControlBinding *b = [[MRTXControlBinding alloc] init];
    b.kind = MRTXControlKindPackBool;
    b.key = opt.optionId;
    b.packOption = opt;
    NSInteger idx = (NSInteger)self.bindings.count;
    [self.bindings addObject:b];
    UIView *box = [self makeCheckboxForBinding:b atIndex:idx on:on];
    return [self makeRowWithTitle:opt.label control:box controlWidth:MAX(24.0, round(26.0 * self.uiScale))];
}

- (UIView *)makePackEnumRowWithOption:(MRTXPackOption *)opt currentIndex:(NSInteger)cur {
    NSArray<NSString *> *choices = opt.enumValues ?: @[];
    if (choices.count == 0) choices = @[@""];
    if (cur < 0 || cur >= (NSInteger)choices.count) cur = 0;
    MRTXControlBinding *b = [[MRTXControlBinding alloc] init];
    b.kind = MRTXControlKindPackEnum;
    b.key = opt.optionId;
    b.packOption = opt;
    b.choices = choices;
    b.currentIndex = cur;
    NSInteger idx = (NSInteger)self.bindings.count;
    [self.bindings addObject:b];
    CGFloat controlW = MAX(108.0, round(kBaseStepperWidth * self.uiScale));
    UIView *stepper = [self makeStepperControlForBinding:b tag:idx value:choices[(NSUInteger)cur] controlW:controlW];
    return [self makeRowWithTitle:opt.label control:stepper controlWidth:controlW];
}

- (UIView *)makePackSliderRowWithOption:(MRTXPackOption *)opt value:(double)value {
    float mn = (float)opt.minVal;
    float mx = (float)opt.maxVal;
    if (mx <= mn) mx = mn + 1.0f;
    value = MIN(MAX(value, (double)mn), (double)mx);
    BOOL isInt = [opt.type isEqualToString:@"int"];
    MRTXControlBinding *b = [[MRTXControlBinding alloc] init];
    b.kind = MRTXControlKindPackSlider;
    b.key = opt.optionId;
    b.packOption = opt;
    b.sliderMin = mn;
    b.sliderMax = mx;
    b.isIntSlider = isInt;
    NSInteger idx = (NSInteger)self.bindings.count;
    [self.bindings addObject:b];

    CGFloat controlW = MAX(118.0, round(kBaseSliderWidth * self.uiScale));
    UIView *box = [[UIView alloc] init];
    box.translatesAutoresizingMaskIntoConstraints = NO;
    UISlider *slider = [[UISlider alloc] init];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    slider.minimumValue = mn;
    slider.maximumValue = mx;
    slider.value = (float)value;
    slider.minimumTrackTintColor = mrtxAccent();
    slider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    slider.thumbTintColor = [UIColor whiteColor];
    slider.tag = idx;
    [slider addTarget:self action:@selector(onSliderChanged:) forControlEvents:UIControlEventValueChanged];
    b.sliderControl = slider;

    UILabel *val = [self makeLabel:@"" size:MAX(9.0, 10.5 * self.uiScale)
                            weight:UIFontWeightSemibold color:mrtxText()];
    val.textAlignment = NSTextAlignmentRight;
    val.numberOfLines = 1;
    val.adjustsFontSizeToFitWidth = YES;
    val.minimumScaleFactor = 0.70;
    val.text = isInt ? [NSString stringWithFormat:@"%d", (int)(value + 0.5)] : [NSString stringWithFormat:@"%.2f", value];
    b.valueLabel = val;

    [box addSubview:slider];
    [box addSubview:val];
    CGFloat valW = MAX(36.0, round(42.0 * self.uiScale));
    [NSLayoutConstraint activateConstraints:@[
        [box.widthAnchor constraintEqualToConstant:controlW],
        [box.heightAnchor constraintEqualToConstant:self.rowHeight],
        [slider.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
        [slider.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
        [slider.trailingAnchor constraintEqualToAnchor:val.leadingAnchor constant:-5.0],
        [val.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
        [val.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
        [val.widthAnchor constraintEqualToConstant:valW]
    ]];
    return [self makeRowWithTitle:opt.label control:box controlWidth:controlW];
}

- (UIView *)makeActionRowWithTitle:(NSString *)title buttonTitle:(NSString *)buttonTitle action:(SEL)action {
    CGFloat controlW = MAX(72.0, round(kBaseActionWidth * self.uiScale));
    UIButton *btn = [self makeSharpButtonWithTitle:buttonTitle size:MAX(9.5, 11.0 * self.uiScale)
                                           weight:UIFontWeightBold color:mrtxText()];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [btn.heightAnchor constraintEqualToConstant:MAX(28.0, self.rowHeight - 4.0)].active = YES;
    return [self makeRowWithTitle:title control:btn controlWidth:controlW];
}

#pragma mark - Pack Status & Right Panel

- (void)refreshStatusFooter {
    UILabel *lbl = self.statusLabel;
    if (!lbl) return;
    MRTXPackManager *pm = [MRTXPackManager shared];
    MRTXPackInfo *pack = [pm activePackInfo];
    NSString *prof = [pm activeProfileName];
    NSString *raw = self.lastRawStatus ?: @"";
    NSString *text = @"";
    UIColor *color = mrtxMuted();
    if (self.lastHasError) {
        NSString *reason = raw;
        if ([reason hasPrefix:@"Error: "]) reason = [reason substringFromIndex:7];
        if (reason.length == 0) reason = @"Compile failed";
        text = [NSString stringWithFormat:@"Error · %@", reason];
        color = mrtxRed();
    } else if (self.lastCompiling) {
        MRTXPackInfo *ap = pack;
        NSString *name = ap ? (ap.name ?: ap.packId) : @"Built-in";
        text = [NSString stringWithFormat:@"Compiling · %@", name];
        color = mrtxAmber();
    } else if (!pack) {
        text = @"Built-in Post-Process";
        color = mrtxGreen();
    } else if ([raw containsString:@"passes"] && [raw hasPrefix:@"Active"]) {
        text = raw;
        color = mrtxGreen();
    } else if (prof.length > 0) {
        text = [NSString stringWithFormat:@"Active · %@", prof];
        color = mrtxGreen();
    } else {
        text = @"Active";
        color = mrtxGreen();
    }
    lbl.text = [NSString stringWithFormat:@"STATUS · %@", text];
    lbl.textColor = color;
}

- (void)rebuildRightPanelRows {
    // Compatibility hook kept so status changes never lose the right-panel stack.
    [self refreshRightPanel];
}

- (void)refreshPlanBDiagnostics {
    UILabel *lbl = self.planBDiagLabel;
    if (!lbl) return;
    uint32_t lastFrame = 0;
    uint32_t cached = 0;
    int32_t psoStatus = 0;
    bool detectedVV = false;
    MetalRTXPlanBGetDiagnostics(&lastFrame, &cached, &psoStatus, &detectedVV);
    const int mode = MetalRTXPlanBGetMode();
    if (detectedVV) {
        lbl.text = @"VV ON — Turn OFF Vibrant Visuals for Plan B";
        lbl.textColor = mrtxRed();
    } else if (mode == 0) {
        lbl.text = @"Standard Mode — Plan B OFF";
        lbl.textColor = mrtxMuted();
    } else {
        const char *pso = (psoStatus == 1) ? "OK" : ((psoStatus < 0) ? "ERR" : "UNBUILT");
        if (lastFrame == 0) {
            uint32_t descs = 0;
            uint32_t lastAttr = 0;
            const char *skipReason = MetalRTXPlanBGetSkipDiagnostics(&descs, &lastAttr);
            lbl.text = [NSString stringWithFormat:
                @"Standard | Hooked: %u draws | PSO: %s | Cache: %u | Skip: %s descs=%u attr=%u",
                lastFrame, pso, cached, skipReason ? skipReason : "none", descs, lastAttr];
        } else {
            lbl.text = [NSString stringWithFormat:@"Standard | Hooked: %u draws | PSO: %s | Cache: %u",
                                                  lastFrame, pso, cached];
        }
        lbl.textColor = (psoStatus == 1) ? mrtxGreen() : mrtxAmber();
    }
}

- (void)onPlanBDiagTimer:(NSTimer *)timer {
    (void)timer;
    [self refreshPlanBDiagnostics];
}

- (void)startPlanBDiagTimer {
    [self stopPlanBDiagTimer];
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.25
                                             target:self
                                           selector:@selector(onPlanBDiagTimer:)
                                           userInfo:nil
                                            repeats:YES];
    self.planBDiagTimer = timer;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    [self refreshPlanBDiagnostics];
}

- (void)stopPlanBDiagTimer {
    [self.planBDiagTimer invalidate];
    self.planBDiagTimer = nil;
}

- (void)addSearchSectionHeader:(NSString *)title toStack:(UIStackView *)stack {
    UIView *wrap = [[UIView alloc] init];
    wrap.translatesAutoresizingMaskIntoConstraints = NO;
    wrap.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.25];
    UILabel *lbl = [self makeLabel:title.uppercaseString
                              size:MAX(8.5, 9.5 * self.uiScale)
                            weight:UIFontWeightBold
                             color:[UIColor colorWithWhite:0.56 alpha:1.0]];
    [wrap addSubview:lbl];
    [NSLayoutConstraint activateConstraints:@[
        [wrap.heightAnchor constraintEqualToConstant:MAX(24.0, 26.0 * self.uiScale)],
        [lbl.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:12.0],
        [lbl.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor],
        [lbl.trailingAnchor constraintLessThanOrEqualToAnchor:wrap.trailingAnchor constant:-8.0]
    ]];
    [stack addArrangedSubview:wrap];
}

- (void)renderRowsForSection:(NSString *)key intoStack:(UIStackView *)stack filter:(NSString *)query {
    BOOL (^match)(NSString *) = ^BOOL(NSString *label) {
        if (query.length == 0) return YES;
        return [label rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound;
    };
    MetalRTXSettingsSnapshot st = MetalRTXMenuGetSettings();

    if ([key isEqualToString:@"general"]) {
        if (match(@"Shaders Enabled"))
            [stack addArrangedSubview:[self makeBoolRowWithTitle:@"Shaders Enabled" key:@"shadersEnabled" on:st.shadersEnabled]];
        if (match(@"Exposure"))
            [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Exposure" key:@"exposure" value:st.exposure min:0.5f max:1.8f isInt:NO]];
        if (match(@"Bloom"))
            [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Bloom" key:@"bloomIntensity" value:st.bloomIntensity min:0.0f max:1.5f isInt:NO]];
        if (match(@"Atmospheric Fog"))
            [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Atmospheric Fog" key:@"fogIntensity" value:st.fogIntensity min:0.0f max:1.5f isInt:NO]];
        if (match(@"Vibrance"))
            [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Vibrance" key:@"vibrance" value:st.vibrance min:0.0f max:1.0f isInt:NO]];
        if (match(@"Vignette + Sharpen"))
            [stack addArrangedSubview:[self makeBoolRowWithTitle:@"Vignette + Sharpen" key:@"vignetteSharpen" on:st.vignetteSharpen]];
    } else if ([key isEqualToString:@"planb"]) {
        if (match(@"Plan B Mode")) {
            NSInteger mode = MAX(0, MIN(3, (NSInteger)MetalRTXPlanBGetMode()));
            [stack addArrangedSubview:[self makeEnumRowWithTitle:@"Plan B Mode" key:@"planBMode"
                                                        choices:@[@"Off", @"Albedo", @"Normals", @"SunLit"]
                                                   currentIndex:mode]];
            UILabel *diag = [self makeLabel:@"Standard Mode — Plan B OFF"
                                       size:MAX(9.0, 10.5 * self.uiScale)
                                     weight:UIFontWeightSemibold
                                      color:mrtxMuted()];
            diag.numberOfLines = 1;
            diag.adjustsFontSizeToFitWidth = YES;
            diag.minimumScaleFactor = 0.68;
            diag.lineBreakMode = NSLineBreakByTruncatingTail;
            UIView *wrap = [[UIView alloc] init];
            wrap.translatesAutoresizingMaskIntoConstraints = NO;
            [wrap addSubview:diag];
            [NSLayoutConstraint activateConstraints:@[
                [wrap.heightAnchor constraintGreaterThanOrEqualToConstant:MAX(28.0, round(self.rowHeight * 0.85))],
                [diag.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:12.0],
                [diag.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-10.0],
                [diag.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor]
            ]];
            self.planBDiagLabel = diag;
            [stack addArrangedSubview:wrap];
            [self refreshPlanBDiagnostics];
        }
        if (match(@"GBuf Debug")) {
            [stack addArrangedSubview:[self makeEnumRowWithTitle:@"GBuf Debug" key:@"gbufDebugView"
                                                        choices:@[@"OFF", @"Albedo", @"Lightmap", @"View normals", @"Material ID", @"Linear Depth", @"Shadow"]
                                                   currentIndex:st.gbufDebugView]];
        }
    } else if ([key isEqualToString:@"quality"]) {
        if (match(@"Render Scale")) {
            NSInteger idx = (st.renderScale < 0.70f) ? 2 : ((st.renderScale < 0.88f) ? 1 : 0);
            [stack addArrangedSubview:[self makeEnumRowWithTitle:@"Render Scale" key:@"renderScale"
                                                        choices:@[@"100%", @"75%", @"65%"] currentIndex:idx]];
        }
        if (match(@"MetalFX Spatial"))
            [stack addArrangedSubview:[self makeBoolRowWithTitle:@"MetalFX Spatial" key:@"useMetalFXSpatial" on:st.useMetalFXSpatial]];
        if (match(@"SS Shadows"))
            [stack addArrangedSubview:[self makeBoolRowWithTitle:@"SS Shadows" key:@"ssShadowsEnabled" on:st.ssShadowsEnabled]];
        if (match(@"VV Shadow Bridge"))
            [stack addArrangedSubview:[self makeBoolRowWithTitle:@"VV Shadow Bridge" key:@"vvShadowBridgeEnabled" on:st.vvShadowBridgeEnabled]];
        if (match(@"Skip Redundant VV"))
            [stack addArrangedSubview:[self makeBoolRowWithTitle:@"Skip Redundant VV" key:@"skipRedundantVVPasses" on:st.skipRedundantVVPasses]];
        if (match(@"VV Debug View"))
            [stack addArrangedSubview:[self makeEnumRowWithTitle:@"VV Debug View" key:@"vvDebugView"
                                                        choices:@[@"Off", @"Albedo", @"Normals", @"Depth", @"Shadow0", @"Lit/Alb"]
                                                   currentIndex:st.vvDebugView]];
        if (match(@"Weather Override"))
            [stack addArrangedSubview:[self makeEnumRowWithTitle:@"Weather Override" key:@"weatherOverride"
                                                        choices:@[@"Auto", @"Clear", @"Rain", @"Storm"]
                                                   currentIndex:st.weatherOverride]];
        if (match(@"Time Override"))
            [stack addArrangedSubview:[self makeEnumRowWithTitle:@"Time Override" key:@"timeOverride"
                                                        choices:@[@"Auto", @"Noon", @"Sunset", @"Night"]
                                                   currentIndex:st.timeOverride]];
        if (match(@"Dimension Override"))
            [stack addArrangedSubview:[self makeEnumRowWithTitle:@"Dimension Override" key:@"dimensionOverride"
                                                        choices:@[@"Auto", @"OW", @"Nether", @"End"]
                                                   currentIndex:st.dimensionOverride]];
    } else if ([key isEqualToString:@"packs"]) {
        MRTXPackManager *pm = [MRTXPackManager shared];
        NSArray<MRTXPackInfo *> *packs = [pm availablePacks] ?: @[];
        NSString *activeId = [pm activePackId] ?: @"";
        NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithObject:@""];
        NSMutableArray<NSString *> *labels = [NSMutableArray arrayWithObject:@"Built-in"];
        for (MRTXPackInfo *p in packs) {
            if (!p.packId.length) continue;
            [ids addObject:p.packId];
            [labels addObject:p.name.length ? p.name : p.packId];
        }
        NSInteger curPack = (NSInteger)[ids indexOfObject:activeId];
        if (curPack == NSNotFound) curPack = 0;
        if (match(@"Active Pack"))
            [stack addArrangedSubview:[self makePackRowWithChoiceLabels:labels ids:ids currentIndex:curPack]];
        MRTXPackInfo *pack = [pm activePackInfo];
        if (pack && pack.profileOrder.count > 0 && match(@"Profile")) {
            NSString *curProf = [pm activeProfileName] ?: @"";
            NSInteger curIdx = (NSInteger)[pack.profileOrder indexOfObject:curProf];
            if (curIdx == NSNotFound) curIdx = 0;
            [stack addArrangedSubview:[self makeProfileRowWithChoices:pack.profileOrder currentIndex:curIdx]];
        }
        if (match(@"Rescan Packs"))
            [stack addArrangedSubview:[self makeActionRowWithTitle:@"Rescan Packs" buttonTitle:@"Rescan" action:@selector(onReloadPacks:)]];
        if (match(@"Pack Exposure"))
            [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Pack Exposure" key:@"packExposureGain"
                                                               value:st.packExposureGain min:0.01f max:2.50f isInt:NO]];
        if (match(@"Soft Tonemap"))
            [stack addArrangedSubview:[self makeBoolRowWithTitle:@"Soft Tonemap" key:@"packSoftTonemap" on:st.packSoftTonemap]];

        if (pack) {
            NSDictionary<NSString *, id> *vals = [pm activeOptionValues] ?: @{};
            for (MRTXPackOption *opt in pack.options) {
                if (opt.hidden || opt.label.length == 0 || !match(opt.label)) continue;
                id raw = vals[opt.optionId];
                if ([opt.type isEqualToString:@"bool"]) {
                    BOOL on = raw ? [raw boolValue] : [opt.defaultVal boolValue];
                    [stack addArrangedSubview:[self makePackBoolRowWithOption:opt on:on]];
                } else if ([opt.type isEqualToString:@"enum"] && opt.enumValues.count > 0) {
                    NSInteger idx = raw ? [raw integerValue] : [opt.defaultVal integerValue];
                    [stack addArrangedSubview:[self makePackEnumRowWithOption:opt currentIndex:idx]];
                } else {
                    double val = raw ? [raw doubleValue] : [opt.defaultVal doubleValue];
                    [stack addArrangedSubview:[self makePackSliderRowWithOption:opt value:val]];
                }
            }
        }
    } else if ([key isEqualToString:@"display"]) {
        if (match(@"GUI Scale")) {
            [stack addArrangedSubview:[self makeEnumRowWithTitle:@"GUI Scale" key:@"guiScale"
                                                        choices:@[@"Auto", @"0.75x", @"1.0x", @"1.25x", @"1.5x"]
                                                   currentIndex:g_guiScaleSetting]];
        }
    } else if ([key isEqualToString:@"diagnostics"]) {
        if (match(@"Dump Frame")) {
            UIView *row = [self makeActionRowWithTitle:@"Dump Frame" buttonTitle:self.lastDumpStatus action:@selector(onDumpTapped:)];
            for (UIView *sub in row.subviews) {
                if ([sub isKindOfClass:[UIButton class]]) {
                    self.dumpButton = (UIButton *)sub;
                    break;
                }
            }
            [stack addArrangedSubview:row];
        }
        if (match(@"Reset Defaults"))
            [stack addArrangedSubview:[self makeActionRowWithTitle:@"Reset Defaults" buttonTitle:@"Reset" action:@selector(onResetDefaultsTapped:)]];
    }
}

- (void)refreshRightPanel {
    UIStackView *stack = self.rightStack;
    if (!stack) return;
    for (UIView *v in [stack.arrangedSubviews copy]) {
        [stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    [self.bindings removeAllObjects];
    self.dumpButton = nil;
    [self.rightScrollView setContentOffset:CGPointZero animated:NO];

    NSString *q = [self.searchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (q.length > 0) {
        NSInteger total = 0;
        for (NSString *key in self.sectionKeys) {
            NSInteger count = [self countMatchesForSectionKey:key query:q];
            if (count <= 0) continue;
            [self addSearchSectionHeader:[self titleForSection:key] toStack:stack];
            [self renderRowsForSection:key intoStack:stack filter:q];
            total += count;
        }
        self.rightHeaderLabel.text = total > 0
            ? [NSString stringWithFormat:@"• Search (%ld)", (long)total]
            : @"• No Matches";
        if (total == 0) {
            UILabel *none = [self makeLabel:@"No matching settings" size:MAX(10.0, 11.5 * self.uiScale)
                                     weight:UIFontWeightMedium color:mrtxMuted()];
            none.textAlignment = NSTextAlignmentCenter;
            UIView *wrap = [[UIView alloc] init];
            wrap.translatesAutoresizingMaskIntoConstraints = NO;
            [wrap addSubview:none];
            [NSLayoutConstraint activateConstraints:@[
                [wrap.heightAnchor constraintEqualToConstant:MAX(48.0, self.rowHeight * 1.5)],
                [none.centerXAnchor constraintEqualToAnchor:wrap.centerXAnchor],
                [none.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor]
            ]];
            [stack addArrangedSubview:wrap];
        }
    } else {
        self.rightHeaderLabel.text = [NSString stringWithFormat:@"• %@", [self titleForSection:self.activeSection]];
        [self renderRowsForSection:self.activeSection intoStack:stack filter:nil];
    }
}

#pragma mark - Actions

- (NSInteger)currentPlanBModeValue {
    NSInteger m = (NSInteger)MetalRTXPlanBGetMode();
    if (m < 0 || m > 3) m = 0;
    return m;
}

- (BOOL)boolSettingForKey:(NSString *)key {
    MetalRTXSettingsSnapshot s = MetalRTXMenuGetSettings();
    if ([key isEqualToString:@"shadersEnabled"]) return s.shadersEnabled;
    if ([key isEqualToString:@"vignetteSharpen"]) return s.vignetteSharpen;
    if ([key isEqualToString:@"useMetalFXSpatial"]) return s.useMetalFXSpatial;
    if ([key isEqualToString:@"ssShadowsEnabled"]) return s.ssShadowsEnabled;
    if ([key isEqualToString:@"vvShadowBridgeEnabled"]) return s.vvShadowBridgeEnabled;
    if ([key isEqualToString:@"skipRedundantVVPasses"]) return s.skipRedundantVVPasses;
    if ([key isEqualToString:@"packSoftTonemap"]) return s.packSoftTonemap;
    return NO;
}

- (void)setBoolSettingForKey:(NSString *)key on:(BOOL)on {
    mutateSettings(^{
        if ([key isEqualToString:@"shadersEnabled"]) g_settings.shadersEnabled = on;
        else if ([key isEqualToString:@"vignetteSharpen"]) g_settings.vignetteSharpen = on;
        else if ([key isEqualToString:@"useMetalFXSpatial"]) g_settings.useMetalFXSpatial = on;
        else if ([key isEqualToString:@"ssShadowsEnabled"]) g_settings.ssShadowsEnabled = on;
        else if ([key isEqualToString:@"vvShadowBridgeEnabled"]) g_settings.vvShadowBridgeEnabled = on;
        else if ([key isEqualToString:@"skipRedundantVVPasses"]) g_settings.skipRedundantVVPasses = on;
        else if ([key isEqualToString:@"packSoftTonemap"]) g_settings.packSoftTonemap = on;
    });
    if ([key isEqualToString:@"shadersEnabled"]) MetalRTXNotifySettingsChanged("shadersEnabled");
    else if ([key isEqualToString:@"useMetalFXSpatial"]) MetalRTXNotifySettingsChanged("metalFX");
}

- (void)relayoutForGuiScaleChange {
    [self updateMetricsForSafeSize:[self currentSafeSize]];
    [self applyMetricConstraints];
    [self clampPillPosition];
    [self rebuildPanelContent];
    [self.overlayRoot setNeedsLayout];
}

- (void)reloadPackStatusSnapshot {
    MRTXPackManager *pm = [MRTXPackManager shared];
    self.lastRawStatus = [pm statusText] ?: @"";
    self.lastCompiling = [pm isCompiling];
    self.lastHasError = [pm hasError];
    [self refreshStatusFooter];
}

- (void)stepBindingAtIndex:(NSInteger)idx delta:(NSInteger)delta {
    if (idx < 0 || idx >= (NSInteger)self.bindings.count) return;
    MRTXControlBinding *b = self.bindings[(NSUInteger)idx];
    if (b.kind == MRTXControlKindEnum) {
        NSArray<NSString *> *choices = b.choices.count ? b.choices : @[@""];
        NSInteger n = (NSInteger)choices.count;
        if (n <= 0) return;
        NSInteger next = (b.currentIndex + delta + n) % n;
        b.currentIndex = next;
        if (b.valueLabel) b.valueLabel.text = choices[(NSUInteger)next];
        NSString *key = b.key;
        if ([key isEqualToString:@"guiScale"]) {
            g_guiScaleSetting = next;
            [[NSUserDefaults standardUserDefaults] setInteger:next forKey:kKeyGuiScale];
            [self relayoutForGuiScaleChange];
        } else if ([key isEqualToString:@"planBMode"]) {
            [[NSUserDefaults standardUserDefaults] setInteger:next forKey:kKeyPlanBMode];
            MetalRTXSetPlanBMode((int)next);
            MetalRTXNotifySettingsChanged("planBMode");
            [self refreshPlanBDiagnostics];
        } else if ([key isEqualToString:@"renderScale"]) {
            float sc = (next == 0) ? 1.00f : ((next == 1) ? 0.75f : 0.65f);
            mutateSettings(^{ g_settings.renderScale = sc; });
            MetalRTXNotifySettingsChanged("renderScale");
        } else if ([key isEqualToString:@"weatherOverride"]) {
            int v = (int)next;
            mutateSettings(^{ g_settings.weatherOverride = v; });
        } else if ([key isEqualToString:@"timeOverride"]) {
            int v = (int)next;
            mutateSettings(^{ g_settings.timeOverride = v; });
        } else if ([key isEqualToString:@"vvDebugView"]) {
            int v = (int)next;
            mutateSettings(^{ g_settings.vvDebugView = v; });
        } else if ([key isEqualToString:@"gbufDebugView"]) {
            int v = (int)next;
            mutateSettings(^{ g_settings.gbufDebugView = v; });
            MetalRTXNotifySettingsChanged("gbufDebugView");
        } else if ([key isEqualToString:@"dimensionOverride"]) {
            int v = (int)next;
            mutateSettings(^{ g_settings.dimensionOverride = v; });
        }
    } else if (b.kind == MRTXControlKindPack) {
        NSInteger n = (NSInteger)b.choices.count;
        if (n <= 0) return;
        NSInteger next = (b.currentIndex + delta + n) % n;
        NSString *pid = b.choiceIds.count > (NSUInteger)next ? b.choiceIds[(NSUInteger)next] : @"";
        b.currentIndex = next;
        if (b.valueLabel) b.valueLabel.text = b.choices[(NSUInteger)next];
        [[MRTXPackManager shared] selectPackWithId:pid device:[self currentDevice]];
        MetalRTXNotifySettingsChanged("activePack");
        [self reloadPackStatusSnapshot];
        [self rebuildNavList];
        [self refreshRightPanel];
    } else if (b.kind == MRTXControlKindProfile) {
        NSInteger n = (NSInteger)b.choices.count;
        if (n <= 0) return;
        NSInteger next = (b.currentIndex + delta + n) % n;
        NSString *prof = b.choices[(NSUInteger)next];
        b.currentIndex = next;
        if (b.valueLabel) b.valueLabel.text = shortProfileLabel(prof);
        [[MRTXPackManager shared] selectProfileNamed:prof device:[self currentDevice]];
        MetalRTXNotifySettingsChanged("profile");
        [self reloadPackStatusSnapshot];
        [self rebuildNavList];
        [self refreshRightPanel];
    } else if (b.kind == MRTXControlKindPackEnum) {
        NSArray<NSString *> *choices = b.choices.count ? b.choices : @[@""];
        NSInteger n = (NSInteger)choices.count;
        if (n <= 0) return;
        NSInteger next = (b.currentIndex + delta + n) % n;
        b.currentIndex = next;
        if (b.valueLabel) b.valueLabel.text = choices[(NSUInteger)next];
        [[MRTXPackManager shared] setOptionId:b.packOption.optionId value:@(next) device:[self currentDevice]];
    }
}

- (void)onSearchChanged:(UITextField *)sender {
    NSString *raw = sender.text ?: @"";
    self.searchQuery = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self rebuildNavList];
    [self refreshRightPanel];
}

- (void)onSectionTapped:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= (NSInteger)self.sectionKeys.count) return;
    if (self.searchQuery.length > 0) {
        self.searchQuery = @"";
        if (self.searchField) self.searchField.text = @"";
    }
    self.activeSection = self.sectionKeys[(NSUInteger)idx];
    [self rebuildNavList];
    [self refreshRightPanel];
}

- (void)onCheckboxTapped:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= (NSInteger)self.bindings.count) return;
    MRTXControlBinding *b = self.bindings[(NSUInteger)idx];
    if (b.kind == MRTXControlKindBool) {
        BOOL next = ![self boolSettingForKey:b.key];
        [self setBoolSettingForKey:b.key on:next];
        [self updateCheckbox:sender on:next];
    } else if (b.kind == MRTXControlKindPackBool) {
        NSDictionary<NSString *, id> *vals = [[MRTXPackManager shared] activeOptionValues] ?: @{};
        id raw = vals[b.packOption.optionId];
        BOOL cur = raw ? [raw boolValue] : [b.packOption.defaultVal boolValue];
        BOOL next = !cur;
        [[MRTXPackManager shared] setOptionId:b.packOption.optionId value:@(next) device:[self currentDevice]];
        [self updateCheckbox:sender on:next];
    }
}

- (void)onStepperPrev:(UIButton *)sender { [self stepBindingAtIndex:sender.tag delta:-1]; }
- (void)onStepperNext:(UIButton *)sender { [self stepBindingAtIndex:sender.tag delta:1]; }

- (void)onSliderChanged:(UISlider *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= (NSInteger)self.bindings.count) return;
    MRTXControlBinding *b = self.bindings[(NSUInteger)idx];
    float v = sender.value;
    if (b.kind == MRTXControlKindSlider) {
        NSString *key = b.key;
        if ([key isEqualToString:@"exposure"]) {
            v = clampf(v, 0.5f, 1.8f);
            mutateSettings(^{ g_settings.exposure = v; });
        } else if ([key isEqualToString:@"bloomIntensity"]) {
            v = clampf(v, 0.0f, 1.5f);
            mutateSettings(^{ g_settings.bloomIntensity = v; });
        } else if ([key isEqualToString:@"fogIntensity"]) {
            v = clampf(v, 0.0f, 1.5f);
            mutateSettings(^{ g_settings.fogIntensity = v; });
        } else if ([key isEqualToString:@"vibrance"]) {
            v = clampf(v, 0.0f, 1.0f);
            mutateSettings(^{ g_settings.vibrance = v; });
        } else if ([key isEqualToString:@"packExposureGain"]) {
            v = clampf(v, 0.01f, 2.50f);
            mutateSettings(^{ g_settings.packExposureGain = v; });
        }
        if (b.valueLabel) b.valueLabel.text = [NSString stringWithFormat:@"%.2f", v];
    } else if (b.kind == MRTXControlKindPackSlider) {
        if (b.isIntSlider) {
            int iv = (int)(v + 0.5f);
            sender.value = (float)iv;
            if (b.valueLabel) b.valueLabel.text = [NSString stringWithFormat:@"%d", iv];
            [[MRTXPackManager shared] setOptionId:b.packOption.optionId value:@(iv) device:[self currentDevice]];
        } else {
            if (b.valueLabel) b.valueLabel.text = [NSString stringWithFormat:@"%.2f", v];
            [[MRTXPackManager shared] setOptionId:b.packOption.optionId value:@(v) device:[self currentDevice]];
        }
    }
}

- (void)onReloadPacks:(UIButton *)sender {
    [[MRTXPackManager shared] rescanPacks];
    [self reloadPackStatusSnapshot];
    [self rebuildNavList];
    [self refreshRightPanel];
}

- (void)onDumpTapped:(UIButton *)sender {
    if (g_dumpCallback) g_dumpCallback();
}

- (void)onResetDefaultsTapped:(UIButton *)sender {
    MetalRTXSettingsSnapshot defs = defaultSettingsSnapshot();
    os_unfair_lock_lock(&g_settingsLock);
    g_settings = defs;
    saveSettingsLocked(&g_settings);
    os_unfair_lock_unlock(&g_settingsLock);
    g_guiScaleSetting = 0;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:0 forKey:kKeyGuiScale];
    [ud setInteger:0 forKey:kKeyPlanBMode];
    MetalRTXSetPlanBMode(0);
    self.lastDumpStatus = @"Dump";
    [[MRTXPackManager shared] resetActivePackDefaultsWithDevice:[self currentDevice]];
    [self reloadPackStatusSnapshot];
    [self relayoutForGuiScaleChange];
}

- (void)onPillPanned:(UIPanGestureRecognizer *)gr {
    UIView *root = self.overlayRoot;
    UIButton *pill = self.pillButton;
    if (!root || !pill || !self.pillTopConstraint || !self.pillTrailingConstraint) return;
    if (gr.state == UIGestureRecognizerStateBegan) {
        self.dragStartTop = self.pillTopConstraint.constant;
        self.dragStartTrailing = self.pillTrailingConstraint.constant;
    } else if (gr.state == UIGestureRecognizerStateChanged || gr.state == UIGestureRecognizerStateEnded) {
        CGPoint delta = [gr translationInView:root];
        CGRect safeFrame = root.safeAreaLayoutGuide.layoutFrame;
        CGFloat pillW = pill.bounds.size.width > 1.0 ? pill.bounds.size.width : 88.0;
        CGFloat pillH = pill.bounds.size.height > 1.0 ? pill.bounds.size.height : 34.0;
        CGFloat minTrailing = -(MAX(safeFrame.size.width - pillW - 8.0, 8.0));
        CGFloat maxTrailing = -8.0;
        CGFloat minTop = 8.0;
        CGFloat maxTop = MAX(safeFrame.size.height - pillH - 8.0, 8.0);
        CGFloat t = self.dragStartTrailing + delta.x;
        CGFloat top = self.dragStartTop + delta.y;
        t = MIN(MAX(t, minTrailing), maxTrailing);
        top = MIN(MAX(top, minTop), maxTop);
        self.pillTrailingConstraint.constant = t;
        self.pillTopConstraint.constant = top;
        [root layoutIfNeeded];
    }
}

- (void)onTogglePanel:(UIButton *)sender {
    UIView *panel = self.panelView;
    if (!panel) return;
    BOOL willShow = panel.hidden;
    panel.hidden = !panel.hidden;
    UIView *backdrop = self.backdropView;
    if (backdrop) {
        backdrop.hidden = !willShow;
        backdrop.userInteractionEnabled = willShow;
    }
    if (willShow) {
        [self updateMetricsForSafeSize:[self currentSafeSize]];
        [self applyMetricConstraints];
        [self clampPillPosition];
        [self rebuildPanelContent];
        [self startPlanBDiagTimer];
    } else {
        if (self.searchField) [self.searchField resignFirstResponder];
        [self stopPlanBDiagTimer];
    }
}

- (void)onBackdropTapped:(UITapGestureRecognizer *)sender {
    UIView *panel = self.panelView;
    if (!panel || panel.hidden) return;
    panel.hidden = YES;
    UIView *backdrop = self.backdropView;
    if (backdrop) {
        backdrop.hidden = YES;
        backdrop.userInteractionEnabled = NO;
    }
    if (self.searchField) [self.searchField resignFirstResponder];
    [self stopPlanBDiagTimer];
}

- (void)syncPackRecommendedExposure:(float)expVal softTonemap:(BOOL)tm {
    for (MRTXControlBinding *b in self.bindings) {
        if (b.kind == MRTXControlKindSlider && [b.key isEqualToString:@"packExposureGain"]) {
            if (b.sliderControl) b.sliderControl.value = expVal;
            if (b.valueLabel) b.valueLabel.text = [NSString stringWithFormat:@"%.2f", expVal];
        } else if (b.kind == MRTXControlKindBool && [b.key isEqualToString:@"packSoftTonemap"]) {
            [self updateCheckbox:b.checkboxButton on:tm];
        }
    }
}

- (void)updateFPS:(double)fps {
    UILabel *lbl = self.pillFpsLabel;
    UIView *dot = self.pillDotView;
    if (!lbl || !dot) return;
    int rounded = (int)(fps + 0.5);
    UIColor *dotColor;
    if (rounded >= 50) dotColor = mrtxGreen();
    else if (rounded >= 30) dotColor = mrtxAmber();
    else dotColor = mrtxRed();
    os_unfair_lock_lock(&g_fpsLock);
    BOOL vvOn = g_vvModeActive;
    os_unfair_lock_unlock(&g_fpsLock);
    [UIView performWithoutAnimation:^{
        lbl.text = [NSString stringWithFormat:@"MRTX %d%@", rounded, vvOn ? @" VV" : @""];
        dot.backgroundColor = dotColor;
    }];
}

- (void)setDumpStatus:(NSString *)status {
    if (status.length > 0) self.lastDumpStatus = status;
    UIButton *btn = self.dumpButton;
    if (btn) {
        [self applyButtonTitle:btn title:self.lastDumpStatus
                          size:MAX(9.5, 11.0 * self.uiScale)
                        weight:UIFontWeightBold color:mrtxText()];
    }
}

#pragma mark - Install

- (void)installIntoWindow:(UIWindow *)window {
    if (!window || self.pillButton != nil) return;
    self.hostWindow = window;
    MetalRTXMenuLoadSettings();
    [window layoutIfNeeded];
    [self updateMetricsForSafeSize:[self currentSafeSize]];

    MRTXOverlayRootView *root = [[MRTXOverlayRootView alloc] init];
    root.translatesAutoresizingMaskIntoConstraints = NO;
    root.backgroundColor = [UIColor clearColor];
    root.userInteractionEnabled = YES;
    [window addSubview:root];
    self.overlayRoot = root;
    [NSLayoutConstraint activateConstraints:@[
        [root.leadingAnchor constraintEqualToAnchor:window.leadingAnchor],
        [root.trailingAnchor constraintEqualToAnchor:window.trailingAnchor],
        [root.topAnchor constraintEqualToAnchor:window.topAnchor],
        [root.bottomAnchor constraintEqualToAnchor:window.bottomAnchor]
    ]];
    __weak __typeof__(self) weakSelf = self;
    root.layoutCallback = ^{
        MetalRTXMenuController *strong = weakSelf;
        if (strong) [strong handleRootLayoutChanged];
    };
    [window layoutIfNeeded];
    [self updateMetricsForSafeSize:[self currentSafeSize]];

    UIView *backdrop = [[UIView alloc] init];
    backdrop.translatesAutoresizingMaskIntoConstraints = NO;
    backdrop.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.22];
    backdrop.hidden = YES;
    backdrop.userInteractionEnabled = NO;
    backdrop.accessibilityLabel = @"MetalRTX backdrop";
    UITapGestureRecognizer *backdropTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onBackdropTapped:)];
    backdropTap.numberOfTapsRequired = 1;
    [backdrop addGestureRecognizer:backdropTap];
    [root addSubview:backdrop];
    self.backdropView = backdrop;
    root.backdropView = backdrop;
    [NSLayoutConstraint activateConstraints:@[
        [backdrop.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [backdrop.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [backdrop.topAnchor constraintEqualToAnchor:root.topAnchor],
        [backdrop.bottomAnchor constraintEqualToAnchor:root.bottomAnchor]
    ]];

    CGFloat s = self.uiScale;
    CGFloat pillFont = MAX(10.0, 11.5 * s);
    UIButton *pill = [UIButton buttonWithType:UIButtonTypeCustom];
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    pill.backgroundColor = mrtxPanelBG();
    pill.layer.cornerRadius = 2.0;
    pill.layer.borderWidth = 1.0;
    pill.layer.borderColor = mrtxDarkBorder().CGColor;
    pill.layer.shadowColor = [UIColor blackColor].CGColor;
    pill.layer.shadowOpacity = 0.35;
    pill.layer.shadowRadius = 6.0;
    pill.layer.shadowOffset = CGSizeMake(0.0, 2.0);
    pill.layer.zPosition = 9999.0;
    pill.accessibilityLabel = kMRTXVersionBanner;
    [pill addTarget:self action:@selector(onTogglePanel:) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPillPanned:)];
    pan.cancelsTouchesInView = YES;
    [pill addGestureRecognizer:pan];

    UIView *dot = [[UIView alloc] init];
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    dot.userInteractionEnabled = NO;
    dot.layer.cornerRadius = 1.0;
    dot.backgroundColor = [UIColor colorWithWhite:0.58 alpha:1.0];

    UILabel *pillLbl = [self makeLabel:@"MRTX --" size:pillFont weight:UIFontWeightBold color:mrtxText()];
    pillLbl.userInteractionEnabled = NO;
    pillLbl.textAlignment = NSTextAlignmentCenter;
    [pill addSubview:dot];
    [pill addSubview:pillLbl];
    [root addSubview:pill];
    root.pillButton = pill;
    self.pillButton = pill;
    self.pillDotView = dot;
    self.pillFpsLabel = pillLbl;

    [NSLayoutConstraint activateConstraints:@[
        [dot.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:9.0],
        [dot.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor],
        [dot.widthAnchor constraintEqualToConstant:7.0],
        [dot.heightAnchor constraintEqualToConstant:7.0],
        [pillLbl.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:6.0],
        [pillLbl.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-10.0],
        [pillLbl.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor]
    ]];

    UIView *panel = [[UIView alloc] init];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.hidden = YES;
    panel.userInteractionEnabled = YES;
    panel.accessibilityLabel = kMRTXVersionBanner;
    panel.backgroundColor = mrtxPanelBG();
    panel.layer.cornerRadius = 2.0;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = mrtxDarkBorder().CGColor;
    panel.layer.shadowColor = [UIColor blackColor].CGColor;
    panel.layer.shadowOpacity = 0.38;
    panel.layer.shadowRadius = 10.0;
    panel.layer.shadowOffset = CGSizeMake(0.0, 4.0);
    panel.layer.zPosition = 10000.0;
    [root addSubview:panel];
    root.panelView = panel;
    self.panelView = panel;

    UILayoutGuide *safe = window.safeAreaLayoutGuide;
    NSLayoutConstraint *pillTop = [pill.topAnchor constraintEqualToAnchor:safe.topAnchor constant:48.0];
    NSLayoutConstraint *pillTrail = [pill.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12.0];
    self.pillTopConstraint = pillTop;
    self.pillTrailingConstraint = pillTrail;

    NSLayoutConstraint *pw = [panel.widthAnchor constraintEqualToConstant:self.panelWidth];
    NSLayoutConstraint *ph = [panel.heightAnchor constraintEqualToConstant:self.panelHeight];
    pw.priority = 999.0;
    ph.priority = 999.0;
    self.panelWidthConstraint = pw;
    self.panelHeightConstraint = ph;

    [NSLayoutConstraint activateConstraints:@[
        pillTop, pillTrail,
        [pill.heightAnchor constraintEqualToConstant:34.0],
        [pill.widthAnchor constraintGreaterThanOrEqualToConstant:88.0],

        [panel.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [panel.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        pw, ph,
        [panel.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:8.0],
        [panel.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-8.0],
        [panel.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor constant:8.0],
        [panel.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-8.0]
    ]];

    MRTXPackManager *pm = [MRTXPackManager shared];
    self.lastRawStatus = [pm statusText] ?: @"";
    self.lastCompiling = [pm isCompiling];
    self.lastHasError = [pm hasError];
    [[MRTXPackManager shared] setStatusHandler:^(NSString *status, BOOL compiling, BOOL hasErr) {
        MetalRTXMenuController *strong = weakSelf;
        if (!strong) return;
        strong.lastRawStatus = status ?: @"";
        strong.lastCompiling = compiling;
        strong.lastHasError = hasErr;
        [strong refreshStatusFooter];
    }];

    [self rebuildPanelContent];
    [self reloadPackStatusSnapshot];
    [self clampPillPosition];
    NSLog(@"[%@] installed Sodium/Iris-style settings UI", kMRTXVersionBanner);
}

- (void)dealloc {
    [_planBDiagTimer invalidate];
    _planBDiagTimer = nil;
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
                ws.activationState != UISceneActivationStateForegroundInactive) continue;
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

extern "C" void MetalRTXMenuSetVVActive(BOOL vvActive) {
    os_unfair_lock_lock(&g_fpsLock);
    g_vvModeActive = vvActive;
    os_unfair_lock_unlock(&g_fpsLock);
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




