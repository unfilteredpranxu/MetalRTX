# Windows Studio desktop release

- Added a Tkinter desktop entry point that calls the shared universal converter. It inspects ZIPs and folders on a worker thread, exposes pack profile defaults, logs per-pass progress, and writes both a pack folder and a LocalSend-ready archive.
- Added the PyInstaller Windows build script and a branch-scoped GitHub Actions workflow. The workflow uses LunarG's Vulkan SDK tools and publishes the EXE and version metadata to the rolling `studio-latest` release after tests.
- Frozen builds check the release asynchronously. The updater verifies the downloaded EXE against the release digest, waits for Studio to exit, replaces the EXE on the same volume, and restarts it.
- All 35 existing Studio tests and the mocked updater test passed. The web integration case needed a targeted rerun with localhost access. Source import, workflow YAML, profile-default conversion, and the updater's temporary-file replacement also passed.
- The local one-file EXE passed its headless smoke test with the Vulkan SDK removed from PATH. GitHub Actions publishing remains untested. The working tree was left uncommitted.
