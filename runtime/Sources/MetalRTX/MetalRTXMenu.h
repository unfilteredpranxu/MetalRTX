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
} MetalRTXSettingsSnapshot;

typedef void (*MetalRTXDumpCallback)(void);
typedef id<MTLDevice> (*MetalRTXDeviceCallback)(void);

/// Load persisted settings from NSUserDefaults (safe before UI loads).
void MetalRTXMenuLoadSettings(void);

/// Snapshot current settings (lock-protected, safe from render thread).
MetalRTXSettingsSnapshot MetalRTXMenuGetSettings(void);

/// Install the merged top-right "MRTX · FPS" pill and floating v0.4 pack/settings panel.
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
