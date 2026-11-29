# Basalt DXMT fork

Patches for the DXMT texture-export boundary defined in `docs/DXMT-INTEROP.md`: OpenXR
swapchain textures created with `D3D11_RESOURCE_MISC_SHARED_NTHANDLE` become IOSurface-backed
so the BasaltVR streamer daemon can map the same pixels zero-copy in a separate native
process.

## Base and license

The fork base is the upstream **v0.80 tag** (commit `589adb780354b461645b29999cefaf533594ee99`),
the last MIT-licensed DXMT release; later upstream commits are LGPL 2.1+ (see the fork-base
decision in `docs/DXMT-INTEROP.md`). These patches are MIT like the rest of BasaltVR.

## Patches

- `patches/0001-basalt-iosurface-export.patch` — the feature:
  - New unix call `MTLDevice_newTextureFromIOSurface` (index 132, appended to both dispatch
    tables): creates a texture from a fresh IOSurface, or imports one via
    `IOSurfaceLookupFromMachPort`. Returns the global `IOSurfaceID` in
    `WMTTextureInfo.reserved` and an `IOSurfaceCreateMachPort` send right in `.mach_port`.
  - `TextureAllocationFlag::IOSurfaceBacked` plus `Texture::importIOSurface`; the allocation
    records its `iosurfaceID`.
  - Gate in the D3D11 shared-texture path: with **`DXMT_BASALT_IOSURFACE=1`** in the
    environment, `D3D11_RESOURCE_MISC_SHARED_NTHANDLE` textures take the IOSurface path.
    The IOSurface's own mach port feeds DXMT's existing bootstrap/D3DKMT registration, so
    NT-handle `CreateSharedHandle`/`OpenSharedResource1` reopen keeps working
    (`SharedResourceData` gained an `is_iosurface` field; the fork ships as a matched
    DLL/so set exactly like stock DXMT).
  - The texture republishes its `IOSurfaceID` through public
    `ID3D11DeviceChild::GetPrivateData` under `BASALT_GUID_IOSURFACE_ID`
    `{DD807311-529E-4856-A5C0-48BED2048129}` (4 bytes, little-endian `uint32`).
  - Only simple 2D, single-mip, non-array, single-sample textures in `RGBA8`/`BGRA8`
    (plus sRGB) take the IOSurface path; every other NT-shared texture keeps the stock
    `MTLSharedTextureHandle` path even under the gate, so games see no behavior change.
    The unix call also rejects incompatible descriptors defensively (nil texture, not a
    Metal assertion). Without the gate, behavior is bit-for-bit stock.
- `patches/0002-fix-missing-iomanip-include.patch` — build fix for current mingw-w64 GCC
  (`std::setfill`/`std::setw` used without `<iomanip>`).
- `patches/0003-exportless-winemac-metal-view.patch` — creates a normal AppKit/Metal
  child view for single-window games when an otherwise-compatible Wine build hides DXMT's
  optional private mac-driver exports.
- `patches/0004-force-unity-openxr-multipass.patch` — reports
  `VPAndRTArrayIndexFromAnyShaderFeedingRasterizer` as unavailable unless
  **`DXMT_BASALT_ARRAY_INDEX_FROM_ANY_SHADER=1`**. Unity OpenXR then uses its multipass
  fallback, matching Basalt's independent 2D IOSurface eye swapchains and preventing
  single-pass fullscreen lighting from reaching only one eye. The runtime accepts
  texture-array swapchains too (each slice is copied into a per-eye IOSurface export),
  but multipass remains the path Unity takes.
  Unreal Engine 5 needs the capability for instanced stereo on Direct3D 11 and closes at
  start without it ("Unable to use Instanced Stereo Rendering"). The Basalt OpenXR
  runtime sets the variable in the game's process once it has created an instance that
  names Unreal Engine as its engine, which Unreal does before it creates its device; it
  stays set for that process and its children. A process that never creates such an
  instance, such as a Unity game or one that reaches OpenXR through OpenComposite,
  keeps the default.
- `patches/0005-include-functional-for-libcxx.patch` and
  `patches/0007-include-iterator-for-libcxx.patch` — include the standard headers
  required by `std::equal_to` and `std::back_inserter` when building with LLVM-MinGW.
- `patches/0006-use-public-metal-atomic-api.patch` — use Metal's public atomic add
  wrapper for the tessellation work counter; the private compiler intrinsic's
  signature differs between toolchain versions.
- `patches/0008-respect-xdg-cache-home.patch` — resolve relative AIR and Metal cache
  paths under an absolute `XDG_CACHE_HOME` when provided. Without it, preserve the
  upstream Darwin cache location.
- `patches/0011-opt-in-failure-diagnostics.patch` — with
  `DXMT_BASALT_DIAGNOSTICS=1` and an absolute, symlink-free `BASALT_REPO_ROOT`,
  write private per-process results below `.local/diagnostics/dxmt-<pid>-<uuid>/`:
  - Failed render, mesh and compute pipeline descriptors, errors, function names
    and the exact AIR-containing `.metallib` inputs, including cached inputs.
  - The first Metal command-buffer failure, its identity and label, plus encoder
    labels and execution status when Metal supplies them. The first error also
    gets one `err:` line in the session log.
  Instrumentation is off by default. It retains shader-library bytes and enables
  additional Metal error tracking only in diagnostic mode, which increases memory
  and CPU overhead. Invalid output roots disable it; there is no fallback output
  path. Dumps may contain game shaders and are local debugging artifacts.
- `patches/0012-sink-discard-into-merge.patch` — move `discard_fragment` from
  branches whose only successor is a merge block into that merge block. Apple's
  Metal compiler service crashes on a block with PHI nodes when every predecessor
  calls `air.discard_fragment`; the crash also loses other pipelines being
  compiled in the same service process. The discard may be followed by
  side-effect-free instructions, and the pass repeats until no block has the
  shape. A predecessor that branches conditionally, or runs a side effect after
  its discard, is left alone.
- `patches/0013-limit-mesh-paint-dilation-loop.patch` — stop the search loop of
  one pixel shader, identified by its bytecode hash, after a single iteration.
  The shader fills empty texels of a baked position texture and has no early
  exit; run several times in a row it costs more than a frame on Apple GPUs.
  Only this shader's cache key changes.
- `patches/0014-opt-in-draw-census.patch` — with **`DXMT_BASALT_DRAW_CENSUS`** set to
  a file path, or to `1` for `C:\dxmt-census.txt`, write every draw and dispatch issued
  during a few short windows to that file, one line each, for finding geometry a game
  draws but that never reaches the screen:
  - A line names the context and the call, its counts, the shaders, the input layout, the
    bound vertex and index buffers with their descriptions, the render target, the depth,
    blend and rasterizer state, the viewport, and the start of the first two vertex-stage
    constant buffers. Draws that DXMT drops are marked `SKIPPED`.
  - The windows open `DXMT_BASALT_DRAW_CENSUS_DELAY` seconds after the first draw
    (default 30), every `DXMT_BASALT_DRAW_CENSUS_EVERY` seconds (default 20),
    `DXMT_BASALT_DRAW_CENSUS_COUNT` times (default 12), for
    `DXMT_BASALT_DRAW_CENSUS_WINDOW_MS` each (default 60).
  - Without the variable the only cost is one flag test per draw. The file may hold
    shader hashes and buffer contents of the game; it stays on this Mac.
- `patches/0015-keep-input-buffers-bound-beside-uavs.patch` — keep a vertex or index buffer
  bound in the input assembler while the same buffer is bound as an output-merger UAV, as DXVK
  does. DXMT dropped the input binding in both orders, so every draw from such a buffer was
  skipped.
- `patches/0017-bind-input-buffers-as-dxvk-does.patch` — bind the vertex and index buffers a
  game passes, as DXVK does. DXMT refused an index buffer created without
  `D3D11_BIND_INDEX_BUFFER`, a vertex buffer without `D3D11_BIND_VERTEX_BUFFER`, and either one
  while it was a stream-output target, and dropped every draw from it. Unity's
  `Graphics.RenderPrimitivesIndexed` takes an index buffer that a game may create as a structured
  `GraphicsBuffer`; GORN 2 uses that call, and its draw census showed every draw of its enemies'
  bodies dropped for want of an index buffer; with this patch they are drawn. A staging buffer
  still binds nothing, and a
  `WRITE_DISCARD` map refreshes a vertex buffer bound without its flag. The log says, a few times
  per process, when such a buffer is bound. `SOSetTargets` now empties the slots past the buffers
  it is given, as Direct3D 11 specifies. With `DXMT_BASALT_DRAW_CENSUS` set, the census also
  writes every input-assembler and stream-output binding call, each eviction of an
  input-assembler binding by a stream-output target, `ClearState` and `ExecuteCommandList`.
- `patches/0018-zero-cbuffer-reads-past-declared-size.patch` — with the
  `d3d11.zeroCbufferPastDeclaredSize` option, a constant buffer read at or past the size the
  shader declares returns zero. Direct3D 11 returns zero outside the bound range, which the shader
  does not see, so the declared size stands in for it; Metal reads whatever follows the buffer.
  DXMT's own profile turns the option on for `hlvr.exe`: Half-Life:
  Alyx's eye shader indexes its 2254-vector `cb6` with the packed per-instance id, and the
  unrelated data past the buffer painted characters' eyes green or red. The option stays off for
  other games, since some read past the declared size inside the bound buffer, and
  `DXMT_CONFIG` can set it either way. It is a shader flag, so it is part of the shader cache key.

## Building

```sh
runtime/scripts/build-dxmt-fork.zsh
```

Pins and verifies: DXMT v0.80 by commit, LLVM `llvmorg-15.0.7` by commit (built from source
on the first run — tens of minutes), and the Wine 8.16 build-tools tarball by SHA-256 (the
same tree DXMT's own CI used to produce the official v0.80 release binaries, which
`test-dxmt.zsh` already validates under the pinned Gcenx Wine 11.10). Prerequisites beyond
`runtime/README.md`: `brew install meson ninja` and an Xcode with the Metal toolchain.

Output: `runtime/build/dxmt/fork-install/{x86_64-windows/*.dll,x86_64-unix/winemetal.so}`,
tagged `v0.80-basalt.1` in the source checkout. The PE DLLs and winemetal.so are a matched
set — never mix them with stock v0.80 binaries.

## Verifying

`runtime/tests/dxmt_iosurface_probe.cpp` asserts both sides: with `DXMT_BASALT_IOSURFACE=1`
and `BASALT_EXPECT_IOSURFACE=1`, NT-handle textures must republish nonzero, distinct
IOSurfaceIDs; without the gate the GUID must be absent. `test-dxmt.zsh` remains the stock
regression gate.

`test-dxmt.zsh --fork-only` requires built fork artifacts and runs only the fork
gates. This is useful when stock has already been checked or its fixed Darwin
cache location is unsuitable. It explicitly reports that stock was not rerun.
