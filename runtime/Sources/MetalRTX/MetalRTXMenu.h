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
    float packExposureGain;   // 0.10 - 2.50 (default 1.00, converted .mclpack packs)
    BOOL packSoftTonemap;     // default YES (Reinhard rolloff for HDR converted packs)
} MetalRTXSettingsSnapshot;

typedef void (*MetalRTXDumpCallback)(void);
typedef id<MTLDevice> (*MetalRTXDeviceCallback)(void);

/// Load persisted settings from NSUserDefaults (safe before UI loads).
void MetalRTXMenuLoadSettings(void);

/// Snapshot current settings (lock-protected, safe from render thread).
MetalRTXSettingsSnapshot MetalRTXMenuGetSettings(void);

/// Install the draggable "MRTX · FPS" pill and lightweight v0.5.3 panel.
void MetalRTXMenuInstallWithRetry(int remainingAttempts,
                                  MetalRTXDumpCallback dumpCallback,
                                  MetalRTXDeviceCallback deviceCallback);

/// Update the live FPS readout inside the pill (safe from any thread; throttled to ~2 Hz).
void MetalRTXMenuNotifyFramePresented(void);

/// Update the Dump Frame button status text inside the panel.
void MetalRTXMenuSetDumpStatus(NSString *status);

#ifdef __cplusplus
}
#endif

#endif /* METALRTX_MENU_H */
