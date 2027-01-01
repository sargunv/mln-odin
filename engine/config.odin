package mln_engine

// The backends that render targets draw with, each where its platform has it:
// Metal on Apple's, WebGPU in the browser, Vulkan everywhere else and on macOS,
// OpenGL on Linux and Android and in the browser, where it is WebGL2, and D3D12 on
// Windows.
FEATURE_METAL :: #config(MLN_ENGINE_METAL, true)
// On by default where a target draws with it, so off on macOS, whose maps draw with
// Metal. A build with it needs the shaders' modules too (`MLN_GFX_SPIRV`).
FEATURE_VULKAN :: #config(MLN_ENGINE_VULKAN, ODIN_OS == .Linux || ODIN_OS == .Windows)
// In the browser.
FEATURE_WEBGPU :: #config(MLN_ENGINE_WEBGPU, true)
// On by default where a target draws with it. A build with it needs the shaders' GLSL ES
// too (`MLN_GFX_GLSL_ES`).
FEATURE_GL :: #config(MLN_ENGINE_GL, ODIN_OS == .Linux)
// On Windows. A build with it needs the shaders' HLSL too (`MLN_GFX_HLSL`).
FEATURE_D3D12 :: #config(MLN_ENGINE_D3D12, ODIN_OS == .Windows)

// The style's font faces shaped in-process with `Shaper` (harfrust), the
// default `Font_Face_Engine` (text_font_face_engine.odin).
// `FEATURE_SYSTEM_FONTS` turns it on too.
FEATURE_FONT_FACE_SHAPER :: #config(MLN_ENGINE_FONT_FACE_SHAPER, true) || FEATURE_SYSTEM_FONTS

// PMTiles archives (`pmtiles://` URLs), read with the pmtiles package. Without it
// such a URL is one that no file source knows, which the network is asked for as it
// is.
FEATURE_PMTILES :: #config(MLN_ENGINE_PMTILES, true)

// Mapbox Vector Tiles (MVT), decoded with fast_mvt. Without it, MVT sources draw
// nothing: their tiles load and have no data (`tile_tile_data_from_mvt`).
FEATURE_MVT :: #config(MLN_ENGINE_MVT, true)

// MapLibre Tiles (MLT), decoded with mlt_core. Without it, MLT sources draw
// nothing: their tiles load and have no data (`tile_tile_data_from_mlt`).
// `FEATURE_MLT_V2` turns it on too.
FEATURE_MLT :: #config(MLN_ENGINE_MLT, true) || FEATURE_MLT_V2

// The experimental v2 layers of MLT tiles, whose vertices can have heights.
// Without it, they are skipped.
FEATURE_MLT_V2 :: #config(MLN_ENGINE_MLT_V2, false)

// SQLite: `Offline_Database`, the database file source (the ambient cache
// and offline regions, under `Resource_Options.cache_path`), the MBTiles
// file source and offline downloads (`offline`). Without it there are no
// mbtiles:// URLs, and no cache unless `memory-cache` is on. Off in the
// browser, which caches the requests itself, and on Android, where an app can't
// load the system's SQLite.
FEATURE_SQLITE_CACHE :: #config(MLN_ENGINE_SQLITE_CACHE, ODIN_OS != .JS && ODIN_PLATFORM_SUBTARGET != .Android)

// `Memory_Cache`, an in-memory ambient cache. Unused when `sqlite-cache` is
// on too. On by default only on Android.
FEATURE_MEMORY_CACHE :: #config(MLN_ENGINE_MEMORY_CACHE, ODIN_PLATFORM_SUBTARGET == .Android)

// The entry points to internal stages that the benchmarks (tools/bench)
// measure, and `storage_simulated_network.odin`, the online file source over a
// transport and a clock of the caller's. The package's own tests build the
// latter without the feature. Not API.
FEATURE_BENCH :: #config(MLN_BENCH, false)

// Test-only hooks, such as display refreshes for frame pacer tests. On in test
// builds. Not API.
FEATURE_TESTING :: #config(MLN_TESTING, ODIN_TEST)

// The device's fonts, found through CoreText, as font faces for the glyphs
// that no style font has (text_system_fonts.odin). Off in the browser, which
// has no font files to give.
FEATURE_SYSTEM_FONTS :: #config(MLN_ENGINE_SYSTEM_FONTS, ODIN_OS != .JS)

// `Stub_File_Source`, the file source that the tests of this package's
// dependents answer requests with. This package's own tests build it without
// the feature.
FEATURE_STUB_FILE_SOURCE :: #config(MLN_ENGINE_STUB_FILE_SOURCE, false)

// The backends that the target platform has and this package's features enable.
// Metal, Vulkan, D3D12, OpenGL and the browser's WebGPU have an implementation.

// Metal, on Apple platforms.
HAS_METAL :: FEATURE_METAL && ODIN_OS == .Darwin
// Vulkan, on every native platform but Apple's phones and headsets. On macOS it is
// MoltenVK's.
HAS_VULKAN :: FEATURE_VULKAN && ODIN_OS != .JS && (ODIN_OS != .Darwin || ODIN_PLATFORM_SUBTARGET == .Default)
// The browser's WebGPU.
HAS_WEBGPU :: FEATURE_WEBGPU && ODIN_OS == .JS
// D3D12, on Windows.
HAS_D3D12 :: FEATURE_D3D12 && ODIN_OS == .Windows
HAS_NATIVE_WEBGPU :: false
// OpenGL, through EGL.
HAS_NATIVE_GL :: FEATURE_GL && ODIN_OS == .Linux
// A device that the library makes, with contexts of its own.
HAS_GL_DEVICE :: HAS_NATIVE_GL
// Windows that EGL presents to: Wayland's, X11's and Android's.
HAS_GL_WINDOW :: HAS_NATIVE_GL
// WebGL2, in the browser.
HAS_WEBGL :: FEATURE_GL && ODIN_OS == .JS
HAS_GL :: HAS_NATIVE_GL || HAS_WEBGL
// The SQLite cache database, with the ambient cache and offline regions (the
// `sqlite-cache` feature).
HAS_CACHE_DATABASE :: FEATURE_SQLITE_CACHE

// The in-memory ambient cache (`memory-cache` without `sqlite-cache`).
HAS_MEMORY_CACHE :: FEATURE_MEMORY_CACHE && !FEATURE_SQLITE_CACHE

// Either ambient cache (`sqlite-cache` or `memory-cache`).
HAS_AMBIENT_CACHE :: FEATURE_SQLITE_CACHE || FEATURE_MEMORY_CACHE

// At least one graphics backend is available for this target and feature
// set.
HAS_ANY_BACKEND :: HAS_METAL || HAS_VULKAN || HAS_D3D12 || HAS_WEBGPU || HAS_GL
