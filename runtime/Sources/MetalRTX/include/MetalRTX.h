#ifndef METALRTX_H
#define METALRTX_H

#ifdef __cplusplus
extern "C" {
#endif

/// Manually request a 1-frame Metal dump to Documents/metal_frame_dump.json.
/// Safe to call from any thread.
void MetalRTXRequestFrameDump(void);

#ifdef __cplusplus
}
#endif

#endif /* METALRTX_H */
