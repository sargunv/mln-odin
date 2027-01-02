package mln_builtins

// The defines that turn single layer types off. The C library builds all ten.
@(private = "file")
LAYER_BACKGROUND :: #config(MLN_BUILTINS_LAYER_BACKGROUND, true)
@(private = "file")
LAYER_CIRCLE :: #config(MLN_BUILTINS_LAYER_CIRCLE, true)
@(private = "file")
LAYER_COLOR_RELIEF :: #config(MLN_BUILTINS_LAYER_COLOR_RELIEF, true)
@(private = "file")
LAYER_FILL :: #config(MLN_BUILTINS_LAYER_FILL, true)
@(private = "file")
LAYER_FILL_EXTRUSION :: #config(MLN_BUILTINS_LAYER_FILL_EXTRUSION, true)
@(private = "file")
LAYER_FILL_EXTRUSION_ROOF :: #config(MLN_BUILTINS_FILL_EXTRUSION_ROOF, true)
@(private = "file")
LAYER_HEATMAP :: #config(MLN_BUILTINS_LAYER_HEATMAP, true)
@(private = "file")
LAYER_HILLSHADE :: #config(MLN_BUILTINS_LAYER_HILLSHADE, true)
@(private = "file")
LAYER_LINE :: #config(MLN_BUILTINS_LAYER_LINE, true)
@(private = "file")
LAYER_RASTER :: #config(MLN_BUILTINS_LAYER_RASTER, true)
@(private = "file")
LAYER_SYMBOL :: #config(MLN_BUILTINS_LAYER_SYMBOL, true)

@(private = "file")
EVERY_LAYER ::
	LAYER_BACKGROUND &&
	LAYER_CIRCLE &&
	LAYER_COLOR_RELIEF &&
	LAYER_FILL &&
	LAYER_FILL_EXTRUSION &&
	LAYER_FILL_EXTRUSION_ROOF &&
	LAYER_HEATMAP &&
	LAYER_HILLSHADE &&
	LAYER_LINE &&
	LAYER_RASTER &&
	LAYER_SYMBOL

// All ten built-in MapLibre Style Spec layer types, and the roofs of extrusions that
// aren't flat: on when each is, without a define of its own. `gpu-conformance` implies it.
FEATURE_LAYERS :: EVERY_LAYER || FEATURE_GPU_CONFORMANCE

FEATURE_LAYER_BACKGROUND :: LAYER_BACKGROUND || FEATURE_LAYERS
FEATURE_LAYER_CIRCLE :: LAYER_CIRCLE || FEATURE_LAYERS
FEATURE_LAYER_COLOR_RELIEF :: LAYER_COLOR_RELIEF || FEATURE_LAYERS
FEATURE_LAYER_FILL :: LAYER_FILL || FEATURE_LAYERS
FEATURE_LAYER_FILL_EXTRUSION :: LAYER_FILL_EXTRUSION || FEATURE_LAYERS
// The roofs that `fill-extrusion-roof-shape` gives `fill-extrusion` layers. Without
// it every roof is flat. Off without the layer type.
FEATURE_FILL_EXTRUSION_ROOF :: FEATURE_LAYER_FILL_EXTRUSION && (LAYER_FILL_EXTRUSION_ROOF || FEATURE_LAYERS)
FEATURE_LAYER_HEATMAP :: LAYER_HEATMAP || FEATURE_LAYERS
FEATURE_LAYER_HILLSHADE :: LAYER_HILLSHADE || FEATURE_LAYERS
FEATURE_LAYER_LINE :: LAYER_LINE || FEATURE_LAYERS
FEATURE_LAYER_RASTER :: LAYER_RASTER || FEATURE_LAYERS
// `bench` implies it too.
FEATURE_LAYER_SYMBOL :: LAYER_SYMBOL || FEATURE_LAYERS || FEATURE_BENCH

// The style specification's `video` source type and its platform media
// players (AVFoundation on macOS).
FEATURE_VIDEO :: #config(MLN_BUILTINS_VIDEO, true)

// `conformance`, the frames that the backends' tests draw through their
// `Gpu`, with the built-in layer types' programs and the engine's, and the
// catcher of the events that they log.
//
// On in a test build, unless the build turns a layer type off, which this
// feature would turn back on.
FEATURE_GPU_CONFORMANCE :: #config(MLN_BUILTINS_GPU_CONFORMANCE, ODIN_TEST && EVERY_LAYER)

// `bench`, the entry points to the built-in layer types' stages that the
// benchmarks (tools/bench) measure, over the engine's. Not API.
FEATURE_BENCH :: #config(MLN_BENCH, false)
