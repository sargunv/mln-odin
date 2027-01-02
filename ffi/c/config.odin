package mln_ffi_c

// By default, the full C library for the target: Metal on Apple platforms,
// together with all built-in layers, video, plugins, MVT, MLT, PMTiles,
// SQLite cache, and in-process font shaping. Turn defines off to build a smaller subset (for
// example without the SQLite cache, video, plugins, or unused layer types).
//
// A feature that another package implements reads that package's define, so one
// define sets it in every package of the build.

// The Metal backend.
FEATURE_METAL :: #config(MLN_ENGINE_METAL, true)

// The Vulkan backend, on by default on Linux, Android and Windows.
FEATURE_VULKAN :: #config(MLN_ENGINE_VULKAN, ODIN_OS == .Linux || ODIN_OS == .Windows)

// The Direct3D 12 backend, on by default on Windows.
FEATURE_D3D12 :: #config(MLN_ENGINE_D3D12, ODIN_OS == .Windows)

// The OpenGL and OpenGL ES backend, on by default on Linux and Android.
FEATURE_GL :: #config(MLN_ENGINE_GL, ODIN_OS == .Linux)

// The locale-sensitive expressions (`collator`, `number-format`, `resolved-locale`).
FEATURE_LOCALE :: #config(MLN_STYLE_LOCALE, true)

// The spatial expressions (`within`, `distance`).
FEATURE_SPATIAL_EXPRESSIONS :: #config(MLN_STYLE_SPATIAL_EXPRESSIONS, true)

// PMTiles archive file source (`pmtiles://` URLs).
FEATURE_PMTILES :: #config(MLN_ENGINE_PMTILES, true)

// Mapbox Vector Tiles (MVT) decoding.
FEATURE_MVT :: #config(MLN_ENGINE_MVT, true)

// MapLibre Tiles (MLT) decoding, which `FEATURE_MLT_V2` turns on too.
FEATURE_MLT :: #config(MLN_ENGINE_MLT, true) || FEATURE_MLT_V2

// The experimental v2 layers of MLT tiles.
FEATURE_MLT_V2 :: #config(MLN_ENGINE_MLT_V2, false)

// SQLite ambient cache, offline regions, and mbtiles:// sources.
FEATURE_SQLITE_CACHE :: #config(MLN_ENGINE_SQLITE_CACHE, ODIN_OS != .JS && ODIN_PLATFORM_SUBTARGET != .Android)

// In-memory ambient cache for builds without the SQLite one.
FEATURE_MEMORY_CACHE :: #config(MLN_ENGINE_MEMORY_CACHE, ODIN_PLATFORM_SUBTARGET == .Android)

// In-process shaping and rasterization of style font faces, which
// `FEATURE_SYSTEM_FONTS` turns on too.
FEATURE_FONT_FACE_SHAPER :: #config(MLN_ENGINE_FONT_FACE_SHAPER, true) || FEATURE_SYSTEM_FONTS

// Device system font fallback (CoreText).
FEATURE_SYSTEM_FONTS :: #config(MLN_ENGINE_SYSTEM_FONTS, ODIN_OS != .JS)

// The ten built-in MapLibre Style Spec layer types.
FEATURE_LAYER_BACKGROUND :: #config(MLN_BUILTINS_LAYER_BACKGROUND, true)
FEATURE_LAYER_CIRCLE :: #config(MLN_BUILTINS_LAYER_CIRCLE, true)
FEATURE_LAYER_COLOR_RELIEF :: #config(MLN_BUILTINS_LAYER_COLOR_RELIEF, true)
FEATURE_LAYER_FILL :: #config(MLN_BUILTINS_LAYER_FILL, true)
FEATURE_LAYER_FILL_EXTRUSION :: #config(MLN_BUILTINS_LAYER_FILL_EXTRUSION, true)
// Procedural pitched roof geometry for `fill-extrusion` layers.
FEATURE_FILL_EXTRUSION_ROOF :: FEATURE_LAYER_FILL_EXTRUSION && #config(MLN_BUILTINS_FILL_EXTRUSION_ROOF, true)
FEATURE_LAYER_HEATMAP :: #config(MLN_BUILTINS_LAYER_HEATMAP, true)
FEATURE_LAYER_HILLSHADE :: #config(MLN_BUILTINS_LAYER_HILLSHADE, true)
FEATURE_LAYER_LINE :: #config(MLN_BUILTINS_LAYER_LINE, true)
FEATURE_LAYER_RASTER :: #config(MLN_BUILTINS_LAYER_RASTER, true)
FEATURE_LAYER_SYMBOL :: #config(MLN_BUILTINS_LAYER_SYMBOL, true)

// Built-in `video` source type and platform video players.
FEATURE_VIDEO :: #config(MLN_BUILTINS_VIDEO, true)

// Memory-isolated Plugin ABI host (`mln_registry_builder_load_plugin`).
FEATURE_PLUGINS :: #config(MLN_FFI_C_PLUGINS, true)

// The native backends that the build draws with: a backend's feature, on a
// platform that has the backend. Metal is on Apple platforms, and Vulkan on
// every native platform but Apple's phones and headsets.
BACKEND_METAL :: FEATURE_METAL && ODIN_OS == .Darwin
BACKEND_VULKAN :: FEATURE_VULKAN && ODIN_OS != .JS && (ODIN_OS != .Darwin || ODIN_PLATFORM_SUBTARGET == .Default)
BACKEND_D3D12 :: FEATURE_D3D12 && ODIN_OS == .Windows
BACKEND_GL :: FEATURE_GL && ODIN_OS == .Linux
