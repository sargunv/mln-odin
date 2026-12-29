package mln_builtins

import mln_engine "mln:engine"
import mln_style "mln:style"

// The style specification's source types: their engine halves, whose style
// halves are `mln_style`'s `sources_*` files'. Each type's file
// (`sources_tileset`, `sources_geojson`, `sources_image`, `sources_video`)
// says how its sources' descriptions load, what they report and what they
// supply the renderer.

// Adds the style specification's source types. Fails for a name that an
// earlier call took. The error lives in temp memory.
register_source_types :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	mln_engine.registry_builder_add_source_type(builder, &vector_source_type) or_return
	mln_engine.registry_builder_add_source_type(builder, &raster_source_type) or_return
	mln_engine.registry_builder_add_source_type(builder, &raster_dem_source_type) or_return
	mln_engine.registry_builder_add_source_type(builder, &geo_json_source_type) or_return
	mln_engine.registry_builder_add_source_type(builder, &image_source_type) or_return
	when FEATURE_VIDEO {
		mln_engine.registry_builder_add_source_type(builder, &video_source_type) or_return
	}
	return nil
}
