# Standard Plan B history and quality profiles, 29 December 2026

Base `b396d5d` on `universal-gbuffers`. Bedrock 26.70, A16. The Dec 29 session, frame dump, debug and full report inform this change. Only the Standard renderer and universal converter are in scope.

## Changes and evidence

1. Standard presentation invalidated the shared previous-matrix flag. Plan B now publishes camera, model-view and projection together after composite encoding. A skipped serial, resize, dimension change or recompile resets the persistent sides. The geometry jitter displacement matches the top-left post projection. C2 from composite3/5 contains metadata or history depending on the profile. Composite7 consumes N-1 in the TAA variant.
2. The shadow path accepted posed meshes with no independent first-person discriminator. Only solid and eligible cutout sections cast. Conservative section bounds use the snapped light volume. The inverse translation is rebuilt on every snap, depth bias is bounded, and the outer comparison taps fade to light. Mode 6 shows the opaque caster depth.
3. The converter folded unrecognized cloudHeight to zero. A spare upPosition.w carries the cloud plane in continuous section coordinates, bounded by the highest observed solid section. A declared procedural sun/moon switch enables the pack's own renderer. CPU celestial and shadow settings track the same controls as the shaders.
4. Profile defaults had left declaration-level macros unchanged. The universal ZIP carries five profile graphs and a TAA alternative per profile. Shadow sizes are capped at 2048 on this path. The single RGB identity is elided, the multi-level gather uses a transient reduced target, and compatible final passes fold in presentation. Direct MetalFX output requires compatible usage and a writable drawable.
5. Pulled indices formerly clamped onto the last vertex. Reject invalid triangles, transfer a flat face normal, and decode both captured 0–15 light channels. Water uses pre-water depth and the pack's wave, time and refraction controls. Compare fractional-height P10 top triangles against intervening opaque faces along the eye column. Snapshot lines PLANB_TEMPORAL and PLANB_LAYER expose evidence for the next run.

## Validation and limits

GitHub twice cancelled the fixture job before assigning a macOS arm64 runner. Standard now runs that job on the runtime's macOS 15 Intel host with Xcode 16.4, preserving the iPhoneOS Metal target and all fixture checks.

The independent profile and TAA conversions each compiled 22 source programs with no failed or repaired passes. Each optimized graph retains 21 programs. Apple's iOS Metal 2.4 compiler accepted 150 unique deployed sources, four embedded sources and 16 family fixtures. The binding audit found 1,778 live bindings and zero duplicate or unused bindings. Studio ran 48 tests. C++ cases include the Dec 29 fixture, history discontinuities, culling, snapping, surface hits and ABI assertions.

Use a fresh pack with the matching dylib. Recheck a moving camera, water transitions, shadow borders, noon and sunset, weather, and GPU timing on the same route per profile. Cloud height uses relative coordinates. P10 surface detection requires readable geometry, and can miss a culled surface or misidentify a translucent shape. The capture does not contain per-block registry IDs, a live atlas dictionary, or a labeled hand/particle/emissive stream. Only pack-provided layer IDs are assigned. Java visual parity and 45–60 FPS remain device acceptance goals.
