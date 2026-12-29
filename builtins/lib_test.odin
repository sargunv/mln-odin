#+test
#+private file
package mln_builtins

// The registrations: what `register_builtins` adds, once.

import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The error's text, in temp memory.
to_string :: proc(err: mln_style.Register_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_style.register_error_format(&b, err)
	return strings.to_string(b)
}

expect_registered :: proc(t: ^testing.T, err: mln_style.Register_Error, loc := #caller_location) {
	if !testing.expectf(t, err == nil, "refused: %s", to_string(err), loc = loc) {
		testing.fail_now(t, loc = loc)
	}
}

@(test)
tests__the_builtins_and_a_source_type_register_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	expect_registered(t, register_builtins(&builder))
	_, duplicate := register_builtins(&builder).(mln_style.Register_Error_Duplicate)
	testing.expect(t, duplicate)
	source_builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&source_builder)
	expect_registered(t, mln_engine.registry_builder_add_source_type(&source_builder, &geo_json_source_type))
	err := mln_engine.registry_builder_add_source_type(&source_builder, &geo_json_source_type)
	want := mln_style.Register_Error(mln_style.Register_Error_Duplicate("geojson"))
	testing.expectf(t, mln_style.register_error_equal(err, want), "got %v, want %v", err, want)
}

@(test)
tests__builtins_register_the_builtin_projections :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	expect_registered(t, register_builtins(&builder))
	built := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(built)
	shared := registry()
	defer support.arc_release(shared)
	for registry in ([2]^mln_engine.Registry{built, shared}) {
		style := registry.style
		testing.expect(t, mln_style.style_registry_projection(style, "mercator") != nil)
		testing.expect(t, mln_style.style_registry_projection(style, "vertical-perspective") != nil)
		identity := mln_style.style_registry_projection(style, "identity")
		if !testing.expect(t, identity != nil, "identity") do return
		world := mln_style.map_projection_world(identity)
		crs := mln_style.crs_identity()
		defer mln_style.crs_destroy(&crs)
		testing.expect_value(t, mln_style.world_mapping_tile_matrix_set(&world), crs.tile_matrix_set)
	}
}

@(test)
tests__builtins_register_the_specifications_source_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	builtins := registry()
	defer support.arc_release(builtins)
	names := make([dynamic]string)
	defer delete(names)
	it := mln_style.style_registry_source_types(builtins.style)
	for source_type in mln_style.style_registry_source_types_next(&it) {
		// The registry keeps the type, whose name this borrows.
		append(&names, mln_style.erased_style_source_type_info(source_type).name)
		mln_style.erased_style_source_type_release(source_type)
	}
	expected := make([dynamic]string)
	defer delete(expected)
	append(&expected, "geojson", "image", "raster", "raster-dem", "vector")
	when FEATURE_VIDEO {
		append(&expected, "video")
	}
	testing.expectf(t, slice.equal(names[:], expected[:]), "got %q, want %q", names[:], expected[:])
}

@(test)
tests__each_layer_type_registers_on_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	Register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error)
	Case :: struct {
		name:     string,
		register: Register,
	}
	cases := make([dynamic]Case)
	defer delete(cases)
	when FEATURE_LAYER_BACKGROUND {
		append(&cases, Case{"background", background_register})
	}
	when FEATURE_LAYER_CIRCLE {
		append(&cases, Case{"circle", circle_register})
	}
	when FEATURE_LAYER_COLOR_RELIEF {
		append(&cases, Case{"color-relief", color_relief_register})
	}
	when FEATURE_LAYER_FILL {
		append(&cases, Case{"fill", fill_register})
	}
	when FEATURE_LAYER_FILL_EXTRUSION {
		append(&cases, Case{"fill-extrusion", fill_extrusion_register})
	}
	when FEATURE_LAYER_HEATMAP {
		append(&cases, Case{"heatmap", heatmap_register})
	}
	when FEATURE_LAYER_HILLSHADE {
		append(&cases, Case{"hillshade", hillshade_register})
	}
	when FEATURE_LAYER_LINE {
		append(&cases, Case{"line", line_register})
	}
	when FEATURE_LAYER_RASTER {
		append(&cases, Case{"raster", raster_register})
	}
	when FEATURE_LAYER_SYMBOL {
		append(&cases, Case{"symbol", symbol_register})
	}
	for c in cases {
		builder := mln_engine.registry_builder_make()
		defer mln_engine.registry_builder_destroy(&builder)
		expect_registered(t, c.register(&builder))
		err := c.register(&builder)
		want := mln_style.Register_Error(mln_style.Register_Error_Duplicate(c.name))
		testing.expectf(t, mln_style.register_error_equal(err, want), "%s: got %v, want %v", c.name, err, want)
		built := mln_engine.registry_builder_build(builder)
		builder = {}
		defer support.arc_release(built)
		names := make([dynamic]string)
		defer delete(names)
		it := mln_style.style_registry_layer_types(built.style)
		for layer_type in mln_style.style_registry_layer_types_next(&it) {
			// The registry keeps the type, whose name this borrows.
			append(&names, mln_style.erased_style_layer_type_info(layer_type).name)
			mln_style.erased_style_layer_type_release(layer_type)
		}
		testing.expectf(t, slice.equal(names[:], []string{c.name}), "got %q, want [%q]", names[:], c.name)
	}
}
