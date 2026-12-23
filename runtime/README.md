# runtime/ — Runtime Containment & Instrumentation

Currently holds the **Phase 0 1-frame Metal logger (`MetalRTXLogger.dylib`)** scaffolded in Prompt 002.

## Scope

- SwiftPM `dynamic` library (`runtime/Package.swift`, iOS 16+ `arm64-apple-ios`) built locally via `xtool` on Pond OS when `swift`/`xtool`/`iPhoneOS.sdk` are installed, or via [`.github/workflows/build-logger.yml`](../.github/workflows/build-logger.yml) (artifact download only; no USB install).
- Non-jailbroken containment only (W^X safe, NO JIT):
  - Objective-C method swizzling (`method_exchangeImplementations`) on `CAMetalLayer`, and concrete runtime `MTLDevice`, `MTLCommandQueue`, `MTLCommandBuffer`, `MTLRenderCommandEncoder` classes (no hardcoded private `AGXG*` names).
  - Vendored `fishhook` (`Sources/MetalRTXLogger/Vendor/fishhook.{c,h}`) for `MTLCreateSystemDefaultDevice`.
- **Forbidden:** Dobby, Cydia Substrate, inline ARM64 patching, JIT, W^X violations, USB auto-install (`xtool dev` / `usbmuxd`), and reliance on Vibrant Visuals/deferred rendering.
- **Output:** Writes 1 complete frame dump to `<AppSandbox>/Documents/metal_frame_dump.json` (auto-triggers once lifetime render pass count > 15, or manually via the unobtrusive top-right `Dump Frame` UIKit button).

## Local `.ipa` Injection (LocalSend → LiveContainer)

Use [`scripts/inject_dylib.py`](../scripts/inject_dylib.py) to produce a versioned `.ipa` in `build/` (e.g. `build/MetalRTXLogger-v0.1.ipa`), then transfer via **LocalSend** and import into **LiveContainer**.
