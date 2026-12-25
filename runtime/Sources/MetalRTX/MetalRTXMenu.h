#ifndef METALRTX_MENU_H
#define METALRTX_MENU_H

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MetalRTXSettingsSnapshot {
    BOOL shadersEnabled;
    float bloomIntensity;     // 0.0 - 1.5
    float fogIntensity;       // 0.0 - 1.5
    float exposure;           // 0.5 - 1.8
    float vibrance;           // 0.0 - 1.0
    float renderScale;        // 1.0, 0.75, 0.65
    BOOL vignetteSharpen;
    BOOL useMetalFXSpatial;   // Optional beta toggle (default OFF)
    int weatherOverride;      // 0=Auto, 1=Clear, 2=Rain, 3=Storm
    int timeOverride;         // 0=Auto, 1=Noon, 2=Sunset, 3=Night
    float packExposureGain;   // 0.01 - 2.50 (default 1.00, converted .mclpack packs)
    BOOL packSoftTonemap;     // default YES (ACES shoulder / log rolloff for HDR converted packs)
    BOOL ssShadowsEnabled;       // default NO (half-res screen-space directional contact shadows)
    int dimensionOverride;       // 0=Auto, 1=Overworld, 2=Nether, 3=End
    BOOL vvShadowBridgeEnabled;  // default NO (experimental VV cascade 0 shadowtex0/1 binding)
    int vvDebugView;             // 0=Off, 1=Albedo, 2=Normals, 3=Depth, 4=Shadow0, 5=Lit/Alb
    BOOL skipRedundantVVPasses;  // default NO (signature-based skip of P39-P41/P44-P56/P57-P68; NEVER skips P42/P43/P71-P73)
    int gbufDebugView;           // 0=OFF, 1=C0 Albedo, 2=C1 Lightmap, 3=C2 Normals, 4=C3 Material, 5=Linear Depth
} MetalRTXSettingsSnapshot;

typedef void (*MetalRTXDumpCallback)(void);
typedef id<MTLDevice> (*MetalRTXDeviceCallback)(void);

/// Load persisted settings from NSUserDefaults (safe before UI loads).
void MetalRTXMenuLoadSettings(void);

/// Snapshot current settings (lock-protected, safe from render thread).
MetalRTXSettingsSnapshot MetalRTXMenuGetSettings(void);

/// Install the draggable "MRTX · FPS [Standard/VV Active]" pill and lightweight v0.8.0 panel.
void MetalRTXMenuInstallWithRetry(int remainingAttempts,
                                  MetalRTXDumpCallback dumpCallback,
                                  MetalRTXDeviceCallback deviceCallback);

/// Update whether the current frame is using Vibrant Visuals G-buffer bridge vs Standard mode.
void MetalRTXMenuSetVVActive(BOOL vvActive);

/// Auto-apply a pack's recommended exposure/tonemap on first selection (thread-safe).
void MetalRTXMenuApplyPackDefaults(NSString *packId, float exposure, BOOL softTonemap);

/// Update the live FPS readout inside the pill (safe from any thread; throttled to ~2 Hz).
void MetalRTXMenuNotifyFramePresented(void);

/// Update the Dump Frame button status text inside the panel.
void MetalRTXMenuSetDumpStatus(NSString *status);

/// Arm a unified report snapshot whenever a mode/toggle/pack/profile changes (reason must be static C string).
void MetalRTXNotifySettingsChanged(const char *reason);

#ifdef __cplusplus
}
#endif

#endif /* METALRTX_MENU_H */
