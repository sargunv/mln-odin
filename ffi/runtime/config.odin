package mln_ffi_runtime

// The features that a build turns on or off through the defines of the packages
// that implement them. The groups `default-backends` and `layers` have no
// define of their own: the first turns on `metal` here, the second builtins'
// ten layer types.

// The Metal backend, which sessions render with on Apple's platforms.
FEATURE_METAL :: #config(MLN_ENGINE_METAL, true)

// The Vulkan backend, on by default where sessions render with it: Linux, Android and
// Windows.
FEATURE_VULKAN :: #config(MLN_ENGINE_VULKAN, ODIN_OS == .Linux || ODIN_OS == .Windows)

// The Direct3D 12 backend, on by default where sessions render with it: Windows.
FEATURE_D3D12 :: #config(MLN_ENGINE_D3D12, ODIN_OS == .Windows)

// The OpenGL backend, on by default where sessions render with it: Linux and Android.
FEATURE_GL :: #config(MLN_ENGINE_GL, ODIN_OS == .Linux)

// The locale-sensitive expressions (`collator`, `number-format`, `resolved-locale`).
FEATURE_LOCALE :: #config(MLN_STYLE_LOCALE, true)

// The spatial expressions (`within`, `distance`).
FEATURE_SPATIAL_EXPRESSIONS :: #config(MLN_STYLE_SPATIAL_EXPRESSIONS, true)

// PMTiles archive file source (`pmtiles://` URLs).
FEATURE_PMTILES :: #config(MLN_ENGINE_PMTILES, true)

// Mapbox Vector Tiles (MVT) decoding.
FEATURE_MVT :: #config(MLN_ENGINE_MVT, true)

// The ambient cache, offline regions and mbtiles:// sources, in SQLite.
FEATURE_SQLITE_CACHE :: #config(MLN_ENGINE_SQLITE_CACHE, ODIN_OS != .JS && ODIN_PLATFORM_SUBTARGET != .Android)

// An in-memory ambient cache for native builds. Unused when `sqlite-cache` is
// on too.
FEATURE_MEMORY_CACHE :: #config(MLN_ENGINE_MEMORY_CACHE, ODIN_PLATFORM_SUBTARGET == .Android)

// In-process shaping and rasterization of style font faces (harfrust, skrifa),
// which `system-fonts` turns on too.
FEATURE_FONT_FACE_SHAPER :: #config(MLN_ENGINE_FONT_FACE_SHAPER, true) || FEATURE_SYSTEM_FONTS

// Device system font fallback (CoreText).
FEATURE_SYSTEM_FONTS :: #config(MLN_ENGINE_SYSTEM_FONTS, ODIN_OS != .JS)

// Built-in `video` source type and platform video players.
FEATURE_VIDEO :: #config(MLN_BUILTINS_VIDEO, true)

// The settings of tests that no host has a use for. Not API.
FEATURE_TESTING :: #config(MLN_TESTING, ODIN_TEST)

// The aliases for the backends available on the target platform and enabled by
// this package's features.

// Metal, on Apple platforms.
HAS_METAL :: FEATURE_METAL && ODIN_OS == .Darwin
// Vulkan, on every native platform but Apple's phones and headsets.
HAS_VULKAN :: FEATURE_VULKAN && ODIN_OS != .JS && (ODIN_OS != .Darwin || ODIN_PLATFORM_SUBTARGET == .Default)
// Direct3D 12, on Windows.
HAS_D3D12 :: FEATURE_D3D12 && ODIN_OS == .Windows
// OpenGL, through EGL.
HAS_NATIVE_GL :: FEATURE_GL && ODIN_OS == .Linux
// The SQLite cache database, with the ambient cache and offline regions (the
// `sqlite-cache` feature).
HAS_CACHE_DATABASE :: FEATURE_SQLITE_CACHE

// The in-memory ambient cache (`memory-cache` without `sqlite-cache`).
HAS_MEMORY_CACHE :: FEATURE_MEMORY_CACHE && !FEATURE_SQLITE_CACHE

// At least one backend that sessions can render with.
HAS_ANY_BACKEND :: HAS_METAL || HAS_VULKAN || HAS_D3D12 || HAS_NATIVE_GL
