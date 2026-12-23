# runtime/ — Runtime Containment & Instrumentation

**Phase 1+ only. There is no runtime code yet** (Phase 0 currently ends at the 1-frame Metal logger planned for Prompt 002).

## Scope

- SwiftPM `dynamic` library built into an ARM64 `.dylib` via `xtool` on Pond OS (no macOS/WSL2).
- Non-jailbroken containment only:
  - Objective-C method swizzling (`method_exchangeImplementations`) on `CAMetalLayer`, `MTLCommandQueue`, `MTLCommandBuffer`, `MTLRenderCommandEncoder`.
  - `fishhook` for C symbols such as `MTLCreateSystemDefaultDevice`.
- **Forbidden:** Dobby, Cydia Substrate, inline ARM64 patching, JIT, W^X violations, and reliance on Vibrant Visuals/deferred rendering.
- Phase 0 deliverable (Prompt 002): a 1-frame Metal logger that records render passes, draw calls, pipeline states, textures, and world-vs-HUD boundaries (no speculative RenderDragon hooks).

## Layout (planned)

```
runtime/
  Package.swift
  Sources/MetalRTXHook/    # swizzles, fishhook, logger
  ...
```

Build artifacts (`build/`, `.build/`, `*.dylib`) are ignored by git; keep the build lightweight for the 8 GB RAM / HDD host.
