#+test
package mln_engine

import mln_style "mln:style"

// The tests' own layer and source types: render halves of the style
// specification's layer types and engine halves of its source types, whose
// style halves are `mln_style`'s, so that the tests' styles parse as they
// are. They draw and load as the built-in types do as far as the engine's
// tests need, and no further: the built-in types' own rules are
// `mln_builtins`' tests'.

// Adds the tests' source types. The error lives in temp memory.
@(private)
register_source_types :: proc(builder: ^Registry_Builder) -> (err: mln_style.Register_Error) {
	registry_builder_add_source_type(builder, test_tileset_type(mln_style.Vector_Kind)) or_return
	registry_builder_add_source_type(builder, test_tileset_type(mln_style.Raster_Kind)) or_return
	registry_builder_add_source_type(builder, test_tileset_type(mln_style.Raster_Dem_Kind)) or_return
	registry_builder_add_source_type(builder, &test_geo_json_source_type) or_return
	return registry_builder_add_source_type(builder, &test_image_source_type)
}
