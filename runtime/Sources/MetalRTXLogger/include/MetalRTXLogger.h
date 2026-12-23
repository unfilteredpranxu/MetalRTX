#ifndef METALRTX_LOGGER_H
#define METALRTX_LOGGER_H

#ifdef __cplusplus
extern "C" {
#endif

/// Manually request capture of the next complete rendered frame.
/// Safe to call from any thread; output is written to Documents/metal_frame_dump.json.
void MetalRTXLoggerRequestCapture(void);

#ifdef __cplusplus
}
#endif

#endif /* METALRTX_LOGGER_H */
