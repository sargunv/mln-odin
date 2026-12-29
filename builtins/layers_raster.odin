package mln_builtins

@(require) import mln_engine "mln:engine" // feature: layer-raster
@(require) import mln_style "mln:style" // feature: layer-raster

// The raster layer type, which `raster_register` adds to a registry: its
// programs, the blocks they read, and their MSL.

when FEATURE_LAYER_RASTER {
	// Adds the `raster` layer type. Fails when an earlier registration took its
	// name. The error lives in temp memory.
	raster_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
		return mln_engine.registry_builder_add_layer_type(builder, &render_raster_layer_type)
	}
}
