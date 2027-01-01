#+test
package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// The layer type of the style half `type` that `registry` holds, a new strong
// reference; fails the test for one that it lacks. Package-visible, as
// `evaluated_layer_registered` calls it.
@(private)
evaluated_layer_type_of :: proc(
	type: ^mln_style.Style_Layer_Type_Type($S),
	registry: ^Registry,
) -> ^Erased_Layer_Type {
	layer_type := registry_layer_type(registry, type.INFO.name)
	assert(layer_type != nil, "a layer type of the registry")
	return layer_type
}

// Release it with `erased_evaluated_layer_release`.
@(private = "file")
background :: proc() -> ^Erased_Evaluated_Layer {
	paint := mln_style.Background_Paint_Properties(.Possibly_Evaluated) {
		background_color   = mln_style.color_rgba(0.25, 0.5, 0.75, 1.0),
		background_opacity = 0.5,
	}
	style := mln_style.layer_style_create(&mln_style.background_style_layer_type, strings.clone("background"), "")
	crossfade := mln_style.Crossfade_Parameters {
		from_scale = 2.0,
		to_scale   = 1.0,
		t          = 0.25,
	}
	layer_type := layer_type_entry(&test_background_type)
	layer := evaluated_layer_with_paint(style, paint, layer_type)
	layer.crossfade = crossfade
	layer.render_passes = {}
	return &layer.erased_evaluated_layer
}

@(test)
layer__layer_type__tests__recover_keeps_the_allocation :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := background()
	defer erased_evaluated_layer_release(layer)
	recovered := evaluated_layer_recover(mln_style.Background, layer)
	defer support.arc_release(recovered)
	if recovered == nil {
		testing.fail_now(t, "the layer of its own type")
	}
	testing.expect(t, &recovered.erased_evaluated_layer == layer)
	testing.expect_value(
		t,
		mln_style.evaluated_uniform(&recovered.paint.background_color),
		mln_style.color_rgba(0.25, 0.5, 0.75, 1.0),
	)
	testing.expect_value(t, mln_style.evaluated_uniform(&recovered.paint.background_opacity), 0.5)
	testing.expect_value(t, recovered.crossfade.t, 0.25)
	testing.expect(t, evaluated_layer_recover(mln_style.Circle, layer) == nil)
}

@(test)
layer__layer_type__tests__a_type_reads_no_other_types_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := background()
	defer erased_evaluated_layer_release(layer)
	circles := layer_type_entry(&test_circle_features_type)
	defer erased_layer_type_release(circles)
	testing.expect(t, !erased_layer_type_needs_resources(circles, {layer}))
}

// What a layer's evaluated values write, their type reads back as the same
// values; another type, and every message cut short, fails without keeping
// anything.
@(test)
port__layer__layer_type__evaluated_values_cross_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	types := [?]^mln_style.Erased_Style_Layer_Type{mln_style.style_entry(&mln_style.background_style_layer_type)}
	style_registry := mln_style.style_registry_make(mln_style.functions_with_builtins(), types[:], {}, {}, {})
	defer mln_style.style_registry_destroy(&style_registry)
	layer := background()
	defer erased_evaluated_layer_release(layer)
	w := mln_wire.writer_make()
	erased_evaluated_layer_write(layer, &w)
	encoded, err := mln_wire.writer_finish(w)
	defer delete(encoded)
	testing.expect(t, err == nil)

	backgrounds := layer_type_entry(&test_background_type)
	defer erased_layer_type_release(backgrounds)
	parts := mln_style.style_registry_parts(&style_registry)
	r := mln_wire.Reader {
		bytes    = encoded[:],
		context_ = parts[:],
	}
	read, ok := erased_layer_type_read_evaluated(backgrounds, &r)
	defer erased_evaluated_layer_release(read)
	if !ok {
		testing.fail_now(t, string(mln_wire.reader_error(&r)))
	}
	testing.expect_value(t, len(r.bytes), 0)
	evaluated, is_background := as_evaluated_layer(mln_style.Background, read)
	testing.expect(t, is_background)
	testing.expect_value(t, evaluated.style.id, "background")
	testing.expect_value(
		t,
		mln_style.evaluated_uniform(&evaluated.paint.background_color),
		mln_style.color_rgba(0.25, 0.5, 0.75, 1.0),
	)
	testing.expect_value(t, mln_style.evaluated_uniform(&evaluated.paint.background_opacity), 0.5)
	testing.expect_value(
		t,
		evaluated.crossfade,
		mln_style.Crossfade_Parameters{from_scale = 2.0, to_scale = 1.0, t = 0.25},
	)
	testing.expect_value(t, evaluated.render_passes, Passes{})
	// The layer's passes too, which `read`, the only reference, takes.
	evaluated.render_passes = {.Translucent}
	passes_w := mln_wire.writer_make()
	erased_evaluated_layer_write(read, &passes_w)
	passes_encoded, passes_err := mln_wire.writer_finish(passes_w)
	defer delete(passes_encoded)
	testing.expect(t, passes_err == nil)
	r = {
		bytes    = passes_encoded[:],
		context_ = parts[:],
	}
	passes_read_, passes_ok := erased_layer_type_read_evaluated(backgrounds, &r)
	defer erased_evaluated_layer_release(passes_read_)
	if testing.expect(t, passes_ok) {
		translucent, _ := as_evaluated_layer(mln_style.Background, passes_read_)
		testing.expect_value(t, translucent.render_passes, Passes{.Translucent})
	}
	evaluated.render_passes = {}
	b := strings.builder_make(context.temp_allocator)
	evaluated_layer_debug_format(&b, evaluated)
	testing.expect_value(
		t,
		strings.to_string(b),
		`EvaluatedLayer { type: "background", id: "background", render_passes: Passes(0), .. }`,
	)

	circles := layer_type_entry(&test_circle_features_type)
	defer erased_layer_type_release(circles)
	r = {
		bytes    = encoded[:],
		context_ = parts[:],
	}
	_, other_ok := erased_layer_type_read_evaluated(circles, &r)
	testing.expect(t, !other_ok)
	testing.expect_value(t, mln_wire.reader_error(&r), "the evaluated values of a layer of another type")

	for cut in 0 ..< len(encoded) {
		r = {
			bytes    = encoded[:cut],
			context_ = parts[:],
		}
		_, cut_ok := erased_layer_type_read_evaluated(backgrounds, &r)
		testing.expect(t, !cut_ok)
	}
}

// The tiles of a frame, whose cursors layer_render_layer.odin has.

// The tile `z`/`x`/`y` in the world copy `wrap`.
@(private = "file")
tile_in :: proc(wrap: i16, z: u8, x, y: u32) -> Unwrapped_Tile_ID {
	return Unwrapped_Tile_ID{wrap, mln_style.canonical_tile_id_make(z, x, y)}
}

// The occluders of `occluders` that overlap `tile`, in temp memory.
@(private = "file")
occluders_over :: proc(occluders: []Unwrapped_Tile_ID, tile: Unwrapped_Tile_ID, globe: bool) -> []Unwrapped_Tile_ID {
	over := make([dynamic]Unwrapped_Tile_ID, context.temp_allocator)
	it := frame_source_tiles_overlapping_occluders(
		Frame_Source_Tiles{tiles = nil, contents = nil, found = nil, occluders = occluders},
		tile,
		globe,
	)
	for occluder in frame_source_tiles_overlapping_occluders_next(&it) {
		append(&over, occluder)
	}
	return over[:]
}

// On Mercator an occluder overlaps only the tiles of its own world copy; on
// the globe it does whatever its copy, in the tile's.
@(test)
port__layer__render_layer__occluders_overlap_in_the_copy_a_tile_draws_in :: proc(t: ^testing.T) {
	testkit.begin(t)
	occluders := []Unwrapped_Tile_ID{tile_in(0, 2, 0, 0), tile_in(1, 2, 1, 1), tile_in(1, 2, 3, 3)}
	flat := occluders_over(occluders, tile_in(1, 1, 0, 0), false)
	testing.expect_value(t, len(flat), 1)
	testing.expect_value(t, flat[0], tile_in(1, 2, 1, 1))
	globe := occluders_over(occluders, tile_in(1, 1, 0, 0), true)
	testing.expect_value(t, len(globe), 2)
	testing.expect_value(t, globe[0], tile_in(1, 2, 0, 0))
	testing.expect_value(t, globe[1], tile_in(1, 2, 1, 1))
}

// A tile that the frame found overlaps a drape in the drape's copy on the
// globe, and one found past the frame's tiles is left out.
@(test)
port__layer__render_layer__found_tiles_overlap_a_drape :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Their masks are whole, so they own nothing.
	tiles := [?]Render_Tile {
		render_tile_of_tile_id(tile_in(0, 1, 0, 0), overscaled_tile_id_from_zxy(1, 0, 0), false),
		render_tile_of_tile_id(tile_in(0, 1, 1, 0), overscaled_tile_id_from_zxy(1, 1, 0), false),
	}
	found := [?]Found_Tile{{tile = 0}, {tile = 7}, {tile = 1}, {tile = 0}}
	occluders := [?]Unwrapped_Tile_ID{tile_in(0, 3, 1, 1)}
	source := Frame_Source_Tiles {
		tiles     = tiles[:],
		contents  = nil,
		found     = found[:],
		occluders = occluders[:],
	}

	flat := frame_source_tiles_stamps(source, {0, 3}, tile_in(1, 2, 0, 0), false)
	_, any_flat := frame_source_tiles_stamps_next(&flat)
	testing.expect(t, !any_flat)

	globe := frame_source_tiles_stamps(source, {0, 3}, tile_in(1, 2, 0, 0), true)
	stamp, ok := frame_source_tiles_stamps_next(&globe)
	testing.expect(t, ok)
	testing.expect_value(t, stamp, Tile_Stamp{tile = overscaled_tile_id_with_zxy(1, 1, 1, 0, 0)})
	stamp, ok = frame_source_tiles_stamps_next(&globe)
	testing.expect(t, ok)
	testing.expect_value(t, stamp, Tile_Stamp{tile = overscaled_tile_id_with_zxy(3, 1, 3, 1, 1), source_wrap = 1})
	_, ok = frame_source_tiles_stamps_next(&globe)
	testing.expect(t, !ok)

	testing.expect_value(t, len(frame_source_tiles_found(source, {1, 4})), 3)
	testing.expect_value(t, len(frame_source_tiles_found(source, {1, 5})), 0)
}

// A background layer's style whose opacity is `opacity` and whose pattern is
// `pattern`. A new strong reference.
@(private = "file")
background_style :: proc(opacity: f32, pattern: string) -> ^mln_style.Erased_Layer_Style {
	style := mln_style.layer_style_create(&mln_style.background_style_layer_type, strings.clone("background"), "")
	style.paint.background_opacity.value = opacity
	style.paint.background_pattern.value = mln_style.expression_image_make(pattern)
	return &style.erased_layer_style
}

// A render layer moves its paint values from one style to the next, lets go of
// the styles and evaluations it replaces, ignores another type's style, and
// frees what it keeps as it drops.
@(test)
port__layer__render_layer__a_render_layer_owns_its_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	type := layer_type_entry(&test_background_type)
	defer erased_layer_type_release(type)
	first := background_style(0.25, "a")
	defer mln_style.erased_layer_style_release(first)
	second := background_style(0.75, "b")
	defer mln_style.erased_layer_style_release(second)
	circle := mln_style.layer_style_create(&mln_style.circle_style_layer_type, strings.clone("circle"), "")
	defer support.arc_release(circle)

	testing.expect(t, erased_layer_type_create_render_layer(type, &circle.erased_layer_style) == nil)
	layer := erased_layer_type_create_render_layer(type, first)
	base := render_layer_base(layer)
	testing.expect_value(t, render_layer_id(layer), "background")
	testing.expect_value(t, render_layer_terrain(layer), On_Terrain(On_Terrain_Drapes{}))
	testing.expect(t, render_layer_routes(layer))
	testing.expect(t, render_layer_found(layer) == nil)
	testing.expect(t, !render_layer_needs_rendering(layer))

	now := time.Tick{}
	transition := mln_style.Transition_Parameters {
		now = now,
		transition = {duration = time.Second, delay = 0},
	}
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	parameters.now = now
	opacity :: proc(layer: ^Render_Layer) -> f32 {
		evaluated, _ := as_evaluated_layer(mln_style.Background, render_layer_base(layer).evaluated_properties)
		return mln_style.evaluated_uniform(&evaluated.paint.background_opacity)
	}
	transition.transition.duration = 0
	render_layer_transition(layer, &transition)
	render_layer_evaluate(layer, &parameters)
	testing.expect_value(t, opacity(layer), 0.25)
	testing.expect_value(t, base.passes, Passes{.Translucent})
	testing.expect(t, render_layer_needs_rendering(layer))
	testing.expect(t, render_layer_uses_crossfade(layer))
	kept := erased_evaluated_layer_retain(base.evaluated_properties)
	defer erased_evaluated_layer_release(kept)

	transition.transition.duration = time.Second
	render_layer_restyle(layer, &transition, second)
	testing.expect(t, base.style == second)
	testing.expect(t, render_layer_has_transition(layer))
	parameters.now = time.tick_add(now, 500 * time.Millisecond)
	render_layer_evaluate(layer, &parameters)
	testing.expect(t, opacity(layer) > 0.25 && opacity(layer) < 0.75)
	// `kept` is the only reference to the evaluation that this replaced.
	testing.expect_value(t, support.arc_strong_count(kept.owner), 1)
	parameters.now = time.tick_add(now, 2 * time.Second)
	render_layer_evaluate(layer, &parameters)
	testing.expect_value(t, opacity(layer), 0.75)
	testing.expect(t, !render_layer_has_transition(layer))

	render_layer_restyle(layer, &transition, &circle.erased_layer_style)
	testing.expect(t, base.style == second)
	testing.expect_value(t, support.arc_strong_count(&circle.arc), 1)
	render_layer_destroy(layer)
	testing.expect_value(t, support.arc_strong_count(second.owner), 1)
}

// What a query, a tile and a layout ask of a layer type for the layers of
// another type is nothing, and the values name what they read in copies of
// their own.
@(test)
port__layer__layer_type__another_types_layer_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := background()
	defer erased_evaluated_layer_release(layer)
	rasters := layer_type_entry(&test_raster_type)
	defer erased_layer_type_release(rasters)
	circles := layer_type_entry(&test_circle_features_type)
	defer erased_layer_type_release(circles)
	testing.expect_value(t, erased_layer_type_tile_fade(rasters, layer), 0)
	testing.expect_value(t, erased_layer_type_query_radius(circles, nil, layer), 0)
	testing.expect(t, !erased_layer_type_places(circles) && !erased_layer_type_fades_tiles(circles))

	raster := evaluated_layer_create(
		mln_style.layer_style_create(&mln_style.raster_style_layer_type, strings.clone("raster"), ""),
		layer_type_entry(&test_raster_type),
	)
	defer support.arc_release(raster)
	raster.paint.raster_fade_duration = 250.0
	testing.expect_value(
		t,
		erased_layer_type_tile_fade(rasters, &raster.erased_evaluated_layer),
		250 * time.Millisecond,
	)

	layout, err := erased_layer_type_create_layout(circles, {layer}, {})
	testing.expect(t, layout == nil)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, mln_style.Error_Kind.Failed)
		testing.expect_value(t, err.message, "a background layer in a group of circle layers")
	}
	b := strings.builder_make(context.temp_allocator)
	erased_evaluated_layer_debug_format(&b, layer)
	testing.expect_value(t, strings.to_string(b), `EvaluatedLayer { id: "background", type: "background", .. }`)
}

// What the layout of `Probe_Layout` did, and what it is to do.
@(private = "file")
Probe_Layout_Log :: struct {
	fails_new, fails_build, empty, needs: bool,
	layouts, buckets:                     int, // How many there are.
	groups:                               [dynamic]string, // What each saw, in temp memory.
}

// A layout and its bucket. `log` is Borrowed: valid until the test ends.
@(private = "file")
Probe_Layout :: struct {
	log: ^Probe_Layout_Log,
}

// The layers of `layers`, by id.
@(private = "file")
probe_group :: proc(layers: []^Evaluated_Layer(mln_style.Circle)) -> string {
	b := strings.builder_make(context.temp_allocator)
	for layer in layers {
		fmt.sbprintf(&b, " %s", layer.style.id)
	}
	return strings.to_string(b)
}

// A group's layout keeps its layers until it is built or dropped, and its
// bucket is each layer's, once however often the group names it; a layout that
// fails or has nothing to draw adds none.
@(test)
port__layer__layer_type__a_layout_builds_a_bucket_of_its_group :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := Probe_Layout_Log {
		needs  = true,
		groups = make([dynamic]string, context.temp_allocator),
	}
	// A layout's `new_` has no other way to the log.
	context.user_ptr = &log_
	bucket_type := Bucket_Type(Probe_Layout) {
		destroy = proc(bucket: ^Probe_Layout) {bucket.log.buckets -= 1},
	}
	layout_type := Layout_Type(Probe_Layout, mln_style.Circle, Probe_Layout) {
		style = &mln_style.circle_style_layer_type,
		bucket_type = &bucket_type,
		needs_resources = proc(group: []^Evaluated_Layer(mln_style.Circle)) -> bool {
			log_ := (^Probe_Layout_Log)(context.user_ptr)
			append(&log_.groups, fmt.tprintf("needs%s", probe_group(group)))
			return log_.needs
		},
		new = proc(cx: ^Layout_Cx(mln_style.Circle)) -> (layout: Probe_Layout, err: mln_style.Error) {
			log_ := (^Probe_Layout_Log)(context.user_ptr)
			append(&log_.groups, fmt.tprintf("new%s", probe_group(cx.layers)))
			if log_.fails_new {
				return {}, mln_style.error_failed("new")
			}
			log_.layouts += 1
			return {log_}, nil
		},
		build = proc(
			self: Probe_Layout,
			cx: ^Build_Cx(mln_style.Circle),
		) -> (
			bucket: Probe_Layout,
			ok: bool,
			err: mln_style.Error,
		) {
			log_ := self.log
			append(&log_.groups, fmt.tprintf("build%s %v", probe_group(cx.layers), cx.first_load))
			log_.layouts -= 1
			if log_.fails_build {
				return {}, false, mln_style.error_failed("build")
			}
			if log_.empty {
				return {}, false, nil
			}
			log_.buckets += 1
			return {log_}, true, nil
		},
		destroy = proc(self: ^Probe_Layout) {self.log.layouts -= 1},
	}
	circle :: proc(id: string) -> ^Evaluated_Layer(mln_style.Circle) {
		return evaluated_layer_create(
			mln_style.layer_style_create(&mln_style.circle_style_layer_type, strings.clone(id), ""),
			layer_type_entry(&test_circle_features_type),
		)
	}
	a, b := circle("a"), circle("b")
	defer support.arc_release(a)
	defer support.arc_release(b)
	other := background()
	defer erased_evaluated_layer_release(other)
	group := []^Erased_Evaluated_Layer{&b.erased_evaluated_layer, &a.erased_evaluated_layer, &b.erased_evaluated_layer}
	expect_log :: proc(t: ^testing.T, log_: ^Probe_Layout_Log, want: string, loc := #caller_location) {
		testing.expect_value(t, strings.join(log_.groups[:], "; ", context.temp_allocator), want, loc = loc)
		clear(&log_.groups)
	}

	testing.expect(t, needs_resources(&layout_type, group))
	expect_log(t, &log_, "needs b a b")
	testing.expect(t, !needs_resources(&layout_type, {group[0], other}))
	expect_log(t, &log_, "")

	built := Built {
		buckets = layout_buckets_with_capacity(0),
	}
	defer built_destroy(&built)
	parameters: Bucket_Parameters
	tile_layers: Tile_Layers
	Case :: struct {
		fails_new, fails_build, empty: bool,
		err:                           string,
	}
	for case_ in ([?]Case{{fails_new = true, err = "new"}, {fails_build = true, err = "build"}, {empty = true}, {}}) {
		log_.fails_new, log_.fails_build, log_.empty = case_.fails_new, case_.fails_build, case_.empty
		layout, err := create_layout(&layout_type, group, {})
		expect_log(t, &log_, "needs b a b; new b a b")
		if err == nil {
			testing.expect(t, erased_layout_needs_resources(layout))
			// The layout holds references of its own to its layers.
			testing.expect_value(t, support.arc_strong_count(&b.arc), 3)
			err = erased_layout_build(layout, nil, &tile_layers, &built, &parameters, nil, case_.empty)
			expect_log(t, &log_, fmt.tprintf("build b a b %v", case_.empty))
		}
		testing.expect_value(t, err.message if err != nil else "", case_.err)
		testing.expect_value(t, log_.layouts, 0)
		testing.expect_value(t, log_.buckets, 1 if case_ == {} else 0)
	}
	testing.expect_value(t, len(built.buckets.buckets), 1)
	testing.expect_value(t, len(built.buckets.laid), 2)
	for id, i in ([?]string{"a", "b"}) {
		laid, found := layout_buckets_laid(&built.buckets, built.buckets.layers[id])
		testing.expect(t, found && id in built.buckets.layers)
		testing.expect(t, laid.bucket == built.buckets.buckets[0])
		testing.expect(t, laid.layer == (&a.erased_evaluated_layer if i == 0 else &b.erased_evaluated_layer))
	}

	// One that isn't built drops the layout and its layers.
	log_.needs = false
	layout, _ := create_layout(&layout_type, group[1:2], {})
	testing.expect(t, !erased_layout_needs_resources(layout))
	testing.expect_value(t, log_.layouts, 1)
	erased_layout_destroy(layout)
	testing.expect_value(t, log_.layouts, 0)
	testing.expect_value(t, support.arc_strong_count(&a.arc), 2)
}

// A layer's values tell a property that differs by feature from one that
// doesn't, and name the global state that it still reads in copies that outlive
// the values.
@(test)
port__layer__layer_type__evaluated_values_name_what_they_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry_ := support.arc_create(
		mln_style.style_registry_make(
			mln_style.functions_with_builtins(),
			{mln_style.style_entry(&mln_style.circle_style_layer_type)},
			{mln_style.style_source_entry(mln_style.Geo_Json_Source_Type)},
			{},
			{},
		),
		mln_style.style_registry_destroy,
	)
	defer support.arc_release(registry_)
	style, style_err := mln_style.style_from_json(
		registry_,
		`{
			"version": 8,
			"sources": {"a": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}},
			"layers": [
				{"id": "plain", "type": "circle", "source": "a"},
				{"id": "read", "type": "circle", "source": "a", "paint": {
					"circle-radius": ["+", ["get", "size"], ["global-state", "scale"]],
					"circle-opacity": ["+", ["get", "size"], ["global-state", "scale"]]
				}}
			]
		}`,
	)
	if style_err != nil {
		testing.fail_now(t, style_err.message)
	}
	defer mln_style.style_destroy(&style)
	type := layer_type_entry(&test_circle_features_type)
	defer erased_layer_type_release(type)
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)

	refs := mln_style.sorted_set_make(string, proc(s: ^string) {delete(s^)})
	defer mln_style.sorted_set_destroy(&refs)
	layers := style.layers.layers[:]
	evaluated: [2]^Erased_Evaluated_Layer
	for &layer, i in layers {
		render_layer := erased_layer_type_create_render_layer(type, layer.style)
		defer render_layer_destroy(render_layer)
		transition: mln_style.Transition_Parameters
		render_layer_transition(render_layer, &transition)
		testing.expect_value(t, .Feature in render_layer_style_dependencies(render_layer), i == 1)
		render_layer_evaluate(render_layer, &parameters)
		evaluated[i] = erased_evaluated_layer_retain(render_layer_base(render_layer).evaluated_properties)
		// The other layer's style, as a restyle gives it.
		render_layer_restyle(render_layer, &transition, layers[1 - i].style)
		testing.expect_value(t, .Feature in render_layer_style_dependencies(render_layer), i == 0)
	}
	defer for layer in evaluated {
		erased_evaluated_layer_release(layer)
	}
	testing.expect_value(t, erased_evaluated_layer_evaluated_dependencies(evaluated[0]), mln_style.Dependencies{})
	testing.expect_value(
		t,
		erased_evaluated_layer_evaluated_dependencies(evaluated[1]),
		mln_style.Dependencies{.Feature, .Global_State},
	)
	plain, read :=
		erased_evaluated_layer_constants_mask(evaluated[0]), erased_evaluated_layer_constants_mask(evaluated[1])
	testing.expect(t, plain != read && plain & read == read)
	testing.expect(t, !erased_evaluated_layer_has_same_constants(evaluated[0], evaluated[1]))
	testing.expect(t, erased_evaluated_layer_has_same_constants(evaluated[1], evaluated[1]))

	erased_evaluated_layer_collect_evaluated_global_state_refs(evaluated[0], &refs)
	testing.expect_value(t, len(mln_style.sorted_set_iter(&refs)), 0)
	// Twice from the two properties, and again from the second call: one copy.
	erased_evaluated_layer_collect_evaluated_global_state_refs(evaluated[1], &refs)
	erased_evaluated_layer_collect_evaluated_global_state_refs(evaluated[1], &refs)
	erased_evaluated_layer_collect_evaluated_host_function_refs(evaluated[1], &refs)
	testing.expect_value(t, len(mln_style.sorted_set_iter(&refs)), 1)
	testing.expect(t, mln_style.sorted_set_contains(&refs, "scale"))
}

// `Hosted` with a layer type that writes down the hooks the engine calls.

// What the hooks of a `Probe` saw, and what they answer.
@(private = "file")
Probe_Log :: struct {
	calls:      [dynamic]string, // In temp memory.
	// How many tile values were made and dropped, and layers dropped.
	made:       int,
	dropped:    int,
	layers:     int,
	evaluation: Evaluation,
	// A value with a smaller serial number is not kept.
	keep_from:  int,
	// Whether a tile shows nothing to draw.
	empty:      bool,
	// Whether `prepare` takes the changes of the tiles' buckets.
	takes:      bool,
	// When `prepare` asks for the backend's commands.
	lends:      [Lend_At]bool,
	// What `prepare` draws of each tile, clipped to it, on the map and into the
	// shadow map and `target`; nil for nothing.
	mesh:       ^Objects_Mesh, // Borrowed: valid until the test ends.
	target:     ^Target, // Borrowed: valid until the test ends.
	// What the update picks.
	picks:      []Overscaled_Tile_ID, // Borrowed: valid until the test ends.
}

// `log` is Borrowed: valid until the test ends.
@(private = "file")
Probe :: struct {
	log: ^Probe_Log,
}

// A tile's value: its number, from 1.
@(private = "file")
Probe_Tile :: struct {
	log:    ^Probe_Log, // Borrowed: valid until the test ends.
	serial: int,
}

@(private = "file")
probe_note :: proc(log_: ^Probe_Log, format: string, args: ..any) {
	append(&log_.calls, fmt.tprintf(format, ..args))
}

@(private = "file")
probe_ids :: proc(ids: []Overscaled_Tile_ID) -> string {
	b := strings.builder_make(context.temp_allocator)
	for id in ids {
		fmt.sbprintf(&b, " %d/%d/%d", id.canonical.z, id.canonical.x, id.canonical.y)
		if id.wrap != 0 {
			fmt.sbprintf(&b, "@%d", id.wrap)
		}
	}
	return strings.to_string(b)
}

// The hooks' calls since the last look, joined by "; ". `prepare` lists the ids
// it draws, those picked, and the numbers of the values of the layer's tiles
// in id order, 0 for none.
@(private = "file")
expect_calls :: proc(t: ^testing.T, log_: ^Probe_Log, want: string, loc := #caller_location) {
	testing.expect_value(t, strings.join(log_.calls[:], "; ", context.temp_allocator), want, loc = loc)
	clear(&log_.calls)
}

// The table of a `Probe` that draws from `I`'s tiles. Its layers' `log` is the
// test's to set once they are made.
@(private = "file")
probe_type :: proc($S, $I: typeid, style: ^mln_style.Style_Layer_Type_Type(S)) -> Layer_Type(Probe, S, I, Probe_Tile) {
	return {
		style = style,
		new = proc(values: ^Layer_Values(S), allocator: runtime.Allocator) -> Probe {return {}},
		evaluate = proc(layer: ^Probe, cx: Evaluate_Cx(S)) -> Evaluation {return layer.log.evaluation},
		shaders = proc(layer: ^Probe, cx: ^Shaders_Cx(S)) {
			probe_note(layer.log, "shaders %v", cx.projection)
			shaders_cx_add_clip_masks(cx)
			shaders_cx_add_composite(cx)
		},
		update = proc(layer: ^Probe, cx: ^Render_Layer_Update_Cx(S), tiles: []Frame_Tile(I)) {
			probe_note(layer.log, "update %d", len(tiles))
			if cx.picks_tiles {
				render_layer_update_cx_pick_tiles(cx, layer.log.picks)
			}
		},
		keeps = proc(layer: ^Probe, cx: ^Tile_Cx(S), tile: ^Probe_Tile) -> bool {
			return tile.serial >= layer.log.keep_from
		},
		tile = proc(
			layer: ^Probe,
			cx: ^Tile_Cx(S),
			tile: Frame_Tile(I),
			data: intrinsics.type_field_type(I, "data"),
			previous: Maybe(Probe_Tile),
		) -> Maybe(Probe_Tile) {
			log_, from := layer.log, 0
			if before, ok := previous.?; ok {
				from = before.serial
				log_.dropped += 1
			}
			probe_note(log_, "tile%s from %d", probe_ids({frame_tile_id(tile)}), from)
			if log_.empty {
				return nil
			}
			log_.made += 1
			return Probe_Tile{log_, log_.made}
		},
		prepare = proc(
			layer: ^Probe,
			cx: ^Render_Layer_Prepare_Cx(S, Probe_Tile),
			tiles: []Frame_Tile(I),
			out: ^Draws,
		) {
			log_ := layer.log
			draws := make([dynamic]Overscaled_Tile_ID, context.temp_allocator)
			for tile in tiles {
				append(&draws, frame_tile_draw_id(tile))
			}
			b := strings.builder_make(context.temp_allocator)
			for id in cx.tiles.set.ids {
				value := tile_map_get(cx.tiles, id)
				fmt.sbprintf(&b, " %d", value.serial if value != nil else 0)
				if log_.takes {
					tile_map_take_changes(cx.tiles, id)
				}
			}
			probe_note(
				log_,
				"prepare%s |%s |%s%s",
				probe_ids(draws[:]),
				probe_ids(cx.picked),
				strings.to_string(b),
				" drape" if cx.targets == nil else "",
			)
			if log_.mesh != nil {
				projection: mln_gfx.Projection_UBO
				clipped := DRAW_DEFAULT
				clipped.clip = true
				for id in draws {
					group_push_at(&out.main, log_.mesh, id, &projection, clipped)
				}
				group_push_at(draws_shadow(out), log_.mesh, draws[0], &projection, DRAW_DEFAULT)
				_ = draws_target(out, log_.target)
			}
			for asks, at in log_.lends {
				if asks {
					draws_lend(out, at)
				}
			}
		},
		lend = proc(layer: ^Probe, at: Lend_At, lent: Lent) {
			_, unit := lent.raw.(struct{})
			probe_note(
				layer.log,
				"lend %v %v %v",
				at,
				lent.layer_depth != nil,
				unit && lent.transform.globe && lent.after_gpu != nil && lent.frame != nil,
			)
		},
		hit_frame = proc(layer: ^Probe, query: ^Frame_Query(S), hits: ^[dynamic]Tile_Feature) {
			probe_note(layer.log, "hit_frame %d %v", len(query.geometry), query.ground != nil)
		},
		destroy = proc(layer: ^Probe) {
			if layer.log != nil {
				layer.log.layers += 1
			}
		},
		destroy_tile = proc(tile: ^Probe_Tile) {tile.log.dropped += 1},
	}
}

// What a render layer makes its draws with: a frame of a map on Mercator.
@(private = "file")
Probe_Scene :: struct {
	gpu:             Fake_Gpu,
	context_:        Draw_Context,
	clip_masks:      Clip_Masks,
	layer_composite: Layer_Composite,
	frame:           Render_Frame,
	parameters:      Paint_Parameters,
	targets:         Shared_Targets,
}

// Makes `scene` in place, whose parts point at each other. Free it with
// `probe_scene_destroy`.
@(private = "file")
probe_scene_init :: proc(t: ^testing.T, scene: ^Probe_Scene) {
	size := mln_gfx.Size{64, 64}
	scene.gpu = fake_gpu_default()
	scene.context_ = draw_context_make(mln_gfx.gpu_caps(&scene.gpu.gpu)^)
	scene.clip_masks = clip_masks_default()
	scene.layer_composite = layer_composite_default()
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	err := transform_resize(&transform, {size.width, size.height})
	testing.expectf(t, err == nil, "%v", err)
	scene.frame = render_frame_make(&transform.state.view, false, nil)
	scene.parameters = paint_parameters_make(
		&scene.context_,
		&scene.clip_masks,
		&scene.layer_composite,
		&scene.frame,
		{pixel_ratio = 1.0, renderable_size = size, scissor_rect = mln_gfx.scissor_whole(size)},
	)
}

@(private = "file")
probe_scene_destroy :: proc(t: ^testing.T, scene: ^Probe_Scene) {
	failure, failed := resources_device_take_failure(&scene.context_.device).?
	testing.expectf(t, !failed, "%s", failure)
	paint_parameters_destroy(&scene.parameters)
	render_frame_destroy(&scene.frame)
	clip_masks_destroy(&scene.clip_masks)
	layer_composite_destroy(&scene.layer_composite)
	draw_context_tear_down(&scene.context_, &scene.gpu.gpu)
	testing.expect_value(t, fake_gpu_live(&scene.gpu), 0)
	draw_context_destroy(&scene.context_)
	fake_gpu_destroy(&scene.gpu)
}

@(private = "file")
probe_update_draws :: proc(scene: ^Probe_Scene, layer: ^Render_Layer, source: Maybe(Frame_Source_Tiles)) {
	render_layer_update_draws(layer, &scene.gpu.gpu, &scene.parameters, source, &scene.targets, {})
}

@(private = "file")
Hosted_Raster_Probe :: Hosted(Probe, mln_style.Raster, Raster_Tiles, Probe_Tile)

// A raster layer of `type` in its log's hands, before its first evaluation.
@(private = "file")
raster_probe :: proc(
	type: ^Layer_Type(Probe, mln_style.Raster, Raster_Tiles, Probe_Tile),
	log_: ^Probe_Log,
) -> ^Hosted_Raster_Probe {
	style := mln_style.layer_style_create(&mln_style.raster_style_layer_type, strings.clone("raster"), "")
	layer := hosted_create(type, style)
	hosted := container_of(layer, Hosted_Raster_Probe, "render_layer")
	hosted.layer.log = log_
	return hosted
}

// The tiles 1/0/0, 1/1/0 and 1/0/1, the last of which shows nothing.
@(private = "file")
Probe_Tiles :: struct {
	tiles:    [3]Render_Tile, // Their masks are whole, so they own nothing.
	contents: [3]Contents, // Rasters without an image, so they own nothing.
	shown:    [3]Maybe(Tile_Content),
	found:    [3]Found_Tile,
	ids:      [3]Overscaled_Tile_ID,
}

@(private = "file")
probe_tiles_init :: proc(tiles: ^Probe_Tiles) {
	for id, i in ([3][2]u32{{0, 0}, {1, 0}, {0, 1}}) {
		tiles.ids[i] = overscaled_tile_id_from_zxy(1, id.x, id.y)
		tiles.tiles[i] = render_tile_of_tile_id(tile_in(0, 1, id.x, id.y), tiles.ids[i], false)
		tiles.found[i] = {
			tile = i,
		}
		if i < 2 {
			tiles.contents[i] = raster_contents_make(nil)
			tiles.shown[i] = &tiles.contents[i]
			tiles.found[i].view = View_Place_Own{}
		}
	}
}

@(private = "file")
probe_tiles_source :: proc(tiles: ^Probe_Tiles, occluders: []Unwrapped_Tile_ID = nil) -> Frame_Source_Tiles {
	return Frame_Source_Tiles {
		tiles = tiles.tiles[:],
		contents = tiles.shown[:],
		found = tiles.found[:],
		occluders = occluders,
	}
}

@(private = "file")
probe_mark :: proc(layer: ^Render_Layer, bucket: Simple_Identity) {
	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	changed_buckets_mark(&changed, bucket, {paint = true})
	render_layer_mark_changed(layer, &changed)
}

@(private = "file")
raster_id :: proc(contents: ^Contents) -> Simple_Identity {
	raster := &contents.(Raster_Contents)
	return raster.id
}

// A layer keeps a tile's value while the tile shows the same and the layer
// keeps it, hands the next value the one before it, and drops both for a tile
// that shows nothing, with its draws and as it stops drawing.
@(test)
port__layer__render_layer__a_layer_keeps_the_values_of_its_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := Probe_Log {
		calls      = make([dynamic]string, context.temp_allocator),
		evaluation = EVALUATION_OPAQUE,
	}
	type := probe_type(mln_style.Raster, Raster_Tiles, &mln_style.raster_style_layer_type)
	hosted := raster_probe(&type, &log_)
	layer := &hosted.render_layer
	scene: Probe_Scene
	probe_scene_init(t, &scene)
	defer probe_scene_destroy(t, &scene)
	tiles: Probe_Tiles
	probe_tiles_init(&tiles)
	render_layer_base_set_found(&hosted.base, {0, 3})
	testing.expect(t, tile_map_set_tiles(&hosted.tiles, tiles.ids[:]))
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)

	// Before its first evaluation it draws in no pass.
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "")
	testing.expect(t, hosted.draws.started && !hosted.draws_dirty)

	render_layer_evaluate(layer, &parameters)
	testing.expect_value(t, hosted.base.passes, PASSES_ALL)
	testing.expect(t, hosted.draws_dirty)
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "tile 1/0/0 from 0; tile 1/1/0 from 0; prepare 1/0/0 1/1/0 1/0/1 | | 1 0 2")
	testing.expect(t, !hosted.draws_dirty)
	// Every frame prepares a type that doesn't retain its draws.
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "prepare 1/0/0 1/1/0 1/0/1 | | 1 0 2")

	// Other contents, and a value the layer doesn't keep.
	tiles.contents[1] = raster_contents_make(nil)
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "tile 1/1/0 from 2; prepare 1/0/0 1/1/0 1/0/1 | | 1 0 3")
	log_.keep_from = 2
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "tile 1/0/0 from 1; prepare 1/0/0 1/1/0 1/0/1 | | 4 0 3")
	testing.expect_value(t, log_.dropped, 2)

	// A tile whose contents go drops its value.
	tiles.shown[0], tiles.found[0].view = nil, nil
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "prepare 1/0/0 1/1/0 1/0/1 | | 0 0 3")
	testing.expect_value(t, log_.dropped, 3)

	// Another projection and a restyle retire the values, but one whose type
	// keeps its tiles.
	hosted.base.projection_variant = .Globe
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "tile 1/1/0 from 3; prepare 1/0/0 1/1/0 1/0/1 | | 0 0 5")
	testing.expect_value(t, hosted.base.projection_variant, mln_gfx.Projection_Variant.Mercator)
	transition: mln_style.Transition_Parameters
	style := mln_style.erased_layer_style_retain(hosted.base.style)
	defer mln_style.erased_layer_style_release(style)
	render_layer_restyle(layer, &transition, style)
	testing.expect(t, hosted.draws_dirty)
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "tile 1/1/0 from 5; prepare 1/0/0 1/1/0 1/0/1 | | 0 0 6")
	type.RESTYLE_KEEPS_TILES = true
	draws_lend(&hosted.draws, .Pass)
	render_layer_restyle(layer, &transition, style)
	testing.expect(t, !hosted.draws.lends[.Pass])
	testing.expect(t, hosted.draws_dirty)
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "prepare 1/0/0 1/1/0 1/0/1 | | 0 0 6")

	// The layer's tiles move with the map's center.
	render_layer_handle_wrap_jump(layer, 1)
	testing.expect(t, hosted.draws_dirty)
	testing.expect_value(t, hosted.tiles.set.ids[1].wrap, 1)
	render_layer_handle_wrap_jump(layer, -1)

	// Without tiles or a source it drops its draws, but not its values, until it
	// drops all that it draws, but not its tiles.
	draws_lend(&hosted.draws, .Pass)
	append(&hosted.clip_occluders, tile_in(0, 0, 0, 0))
	render_layer_base_set_found(&hosted.base, {1, 1})
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "")
	testing.expect(t, !hosted.draws.lends[.Pass] && len(hosted.clip_occluders) == 0)
	testing.expect_value(t, log_.dropped, log_.made - 1)
	testing.expect_value(t, len(hosted.tiles.set.ids), 3)
	testing.expect(t, hosted.draws_dirty)
	render_layer_clear_offscreen(layer)
	testing.expect_value(t, log_.dropped, log_.made - 1)
	render_layer_remove_all_draws(layer)
	testing.expect_value(t, log_.dropped, log_.made)
	testing.expect_value(t, len(hosted.tiles.set.ids), 3)
	render_layer_base_set_found(&hosted.base, {0, 3})
	probe_update_draws(&scene, layer, nil)
	expect_calls(t, &log_, "")
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "tile 1/1/0 from 0; prepare 1/0/0 1/1/0 1/0/1 | | 0 0 7")

	// The map's draws go without the values; excluded, both go with the tiles.
	draws_lend(&hosted.draws, .Pass)
	append(&hosted.clip_occluders, tile_in(0, 0, 0, 0))
	render_layer_remove_frame_draws(layer)
	testing.expect(t, hosted.draws_dirty)
	testing.expect(t, !hosted.draws.lends[.Pass] && len(hosted.clip_occluders) == 0)
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_calls(t, &log_, "prepare 1/0/0 1/1/0 1/0/1 | | 0 0 7")
	hosted.draws_dirty = false
	draws_lend(&hosted.draws, .Pass)
	append(&hosted.clip_occluders, tile_in(0, 0, 0, 0))
	render_layer_set_renderable(layer, true)
	testing.expect(t, render_layer_is_renderable(layer) && len(hosted.tiles.set.ids) == 3)
	testing.expect(t, hosted.draws_dirty && hosted.draws.lends[.Pass] && len(hosted.clip_occluders) == 1)
	render_layer_set_renderable(layer, false)
	testing.expect(t, !hosted.draws.lends[.Pass] && len(hosted.clip_occluders) == 0)
	testing.expect(t, tile_map_is_empty(&hosted.tiles))
	testing.expect_value(t, log_.dropped, log_.made)

	// An update without the source finds no tiles, and one of a layer that has none
	// from before does nothing.
	found := make([dynamic]Found_Tile, 4)
	defer delete(found)
	hosted.draws_dirty = false
	update := Layer_Update_Parameters {
		found = &found,
	}
	render_layer_update(layer, &update)
	expect_calls(t, &log_, "")
	testing.expect_value(t, render_layer_found(layer), support.Range(int){4, 4})
	testing.expect(t, !hosted.draws_dirty)

	render_layer_destroy(layer)
	testing.expect_value(t, log_.layers, 1)
}

// A type that retains its draws prepares them again only when what they read
// changed, and each frame while they read what the engine doesn't follow.
@(test)
port__layer__render_layer__retained_draws_follow_what_they_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := Probe_Log {
		calls      = make([dynamic]string, context.temp_allocator),
		evaluation = EVALUATION_OPAQUE,
	}
	type := probe_type(mln_style.Raster, Raster_Tiles, &mln_style.raster_style_layer_type)
	type.RETAIN_DRAWS = true
	hosted := raster_probe(&type, &log_)
	layer := &hosted.render_layer
	defer render_layer_destroy(layer)
	scene: Probe_Scene
	probe_scene_init(t, &scene)
	defer probe_scene_destroy(t, &scene)
	tiles: Probe_Tiles
	probe_tiles_init(&tiles)
	render_layer_base_set_found(&hosted.base, {0, 3})
	tile_map_set_tiles(&hosted.tiles, tiles.ids[:])
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(layer, &parameters)

	PREPARE :: "prepare 1/0/0 1/1/0 1/0/1 | | 1 0 2"
	draw :: proc(
		scene: ^Probe_Scene,
		layer: ^Render_Layer,
		tiles: ^Probe_Tiles,
		occluders: []Unwrapped_Tile_ID = nil,
	) {
		probe_update_draws(scene, layer, probe_tiles_source(tiles, occluders))
	}
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "tile 1/0/0 from 0; tile 1/1/0 from 0; " + PREPARE)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")

	// The frame's epochs, but of a ground the type doesn't stand on.
	scene.parameters.draw_epochs.ground += 1
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")
	for epoch in ([?]^u64{&scene.parameters.draw_epochs.base, &scene.parameters.draw_epochs.light, &scene.parameters.draw_epochs.shadow, &scene.parameters.draw_epochs.images}) {
		epoch^ += 1
		draw(&scene, layer, &tiles)
		expect_calls(t, &log_, PREPARE)
		draw(&scene, layer, &tiles)
		expect_calls(t, &log_, "")
	}
	type.TERRAIN = Render_Layer_Ground_Depth.None
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)
	type.TERRAIN = On_Terrain_Flat{}
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)

	// The uncovered regions.
	occluders := [?]Unwrapped_Tile_ID{tile_in(0, 2, 0, 0)}
	draw(&scene, layer, &tiles, occluders[:])
	expect_calls(t, &log_, PREPARE)
	draw(&scene, layer, &tiles, occluders[:])
	expect_calls(t, &log_, "")
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)

	// The route.
	render_layer_set_route(layer, nil)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")
	render_layer_set_route(layer, 1)
	testing.expect(t, render_layer_is_routed(layer))
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)
	render_layer_set_route(layer, nil)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)

	// The tiles' buckets, until the layer copies their changes.
	probe_mark(layer, simple_identity_make())
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")
	testing.expect(t, !hosted.draws_dirty)
	probe_mark(layer, raster_id(&tiles.contents[1]))
	testing.expect(t, hosted.draws_dirty)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)
	log_.takes = true
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")
	log_.takes = false

	// A tile's fade, and the frame after it.
	tiles.tiles[0].fade = Render_Fade {
		elapsed = time.Second,
	}
	for _ in 0 ..< 2 {
		draw(&scene, layer, &tiles)
		expect_calls(t, &log_, PREPARE)
	}
	tiles.tiles[0].fade = nil
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")

	// Targets of the layer's own, shared targets, and commands that it asks for.
	hosted.draws.frame_targets = 1
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")
	scene.targets.active = true
	for _ in 0 ..< 2 {
		draw(&scene, layer, &tiles)
		expect_calls(t, &log_, PREPARE)
	}
	scene.targets.active = false
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")
	for at in Lend_At {
		log_.lends[at] = true
		scene.parameters.draw_epochs.base += 1
		for _ in 0 ..< 2 {
			draw(&scene, layer, &tiles)
			expect_calls(t, &log_, PREPARE)
		}
		log_.lends[at] = false
		draw(&scene, layer, &tiles)
		expect_calls(t, &log_, PREPARE)
		draw(&scene, layer, &tiles)
		expect_calls(t, &log_, "")
	}

	// What an evaluation says that the draws read.
	repaints := EVALUATION_OPAQUE
	repaints.repaint = Repaint_Now{}
	shapes := EVALUATION_OPAQUE
	shapes.reads_collision_shapes = true
	for evaluation in ([?]Evaluation{repaints, shapes}) {
		log_.evaluation = evaluation
		render_layer_evaluate(layer, &parameters)
		for _ in 0 ..< 2 {
			draw(&scene, layer, &tiles)
			expect_calls(t, &log_, PREPARE)
		}
	}
	// One that draws in no pass keeps its values.
	log_.evaluation = EVALUATION_NONE
	render_layer_evaluate(layer, &parameters)
	append(&hosted.clip_occluders, tile_in(0, 0, 0, 0))
	for _ in 0 ..< 2 {
		draw(&scene, layer, &tiles)
		expect_calls(t, &log_, "")
		testing.expect_value(t, len(hosted.clip_occluders), 0)
	}
	log_.evaluation = EVALUATION_OPAQUE
	render_layer_evaluate(layer, &parameters)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, PREPARE)

	// A new value takes the changes of its bucket.
	probe_mark(layer, raster_id(&tiles.contents[0]))
	log_.keep_from = 2
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "tile 1/0/0 from 1; prepare 1/0/0 1/1/0 1/0/1 | | 3 0 2")
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")

	// A tile that shows nothing to draw is asked again only after an evaluation.
	log_.empty = true
	tiles.contents[1] = raster_contents_make(nil)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "tile 1/1/0 from 2; prepare 1/0/0 1/1/0 1/0/1 | | 3 0 0")
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "")
	render_layer_evaluate(layer, &parameters)
	draw(&scene, layer, &tiles)
	expect_calls(t, &log_, "tile 1/1/0 from 0; prepare 1/0/0 1/1/0 1/0/1 | | 3 0 0")
}

// A layer that drapes draws the tiles that overlap a drape in the drape's copy,
// with the values it keeps, into the drape's draws and not the map's.
@(test)
port__layer__render_layer__a_drape_draws_the_same_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := Probe_Log {
		calls      = make([dynamic]string, context.temp_allocator),
		evaluation = EVALUATION_TRANSLUCENT,
	}
	type := probe_type(mln_style.Raster, Raster_Tiles, &mln_style.raster_style_layer_type)
	type.TERRAIN = On_Terrain_Drapes{}
	hosted := raster_probe(&type, &log_)
	layer := &hosted.render_layer
	defer render_layer_destroy(layer)
	scene: Probe_Scene
	probe_scene_init(t, &scene)
	defer probe_scene_destroy(t, &scene)
	tiles: Probe_Tiles
	probe_tiles_init(&tiles)
	render_layer_base_set_found(&hosted.base, {0, 3})
	tile_map_set_tiles(&hosted.tiles, tiles.ids[:])
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(layer, &parameters)
	drape := paint_parameters_drape(
		&scene.parameters,
		&scene.frame.transform,
		&scene.clip_masks,
		nil,
		{32, 32},
		Draws_Into_Drape{},
	)
	defer paint_parameters_destroy(&drape)
	draws := draws_default()
	defer draws_destroy(&draws)

	occluders := [?]Unwrapped_Tile_ID{tile_in(0, 2, 2, 0), tile_in(0, 2, 0, 0)}
	source := probe_tiles_source(&tiles, occluders[:])
	into := Drape_Tile {
		tile  = overscaled_tile_id_with_zxy(2, 1, 2, 2, 0),
		globe = true,
	}
	hosted.base.projection_variant = .Globe
	render_layer_update_drape_draws(layer, &scene.gpu.gpu, &drape, source, into, &draws)
	expect_calls(t, &log_, "tile 1/1/0 from 0; prepare 1/1/0@1 | 2/2/0@1 | 0 0 1 drape")
	testing.expect_value(t, hosted.base.projection_variant, mln_gfx.Projection_Variant.Mercator)
	testing.expect(t, draws.started && !hosted.draws.started)
	testing.expect(t, hosted.draws_dirty && len(hosted.clip_occluders) == 0)

	// The map draws the value too, and on Mercator the drape of another copy
	// overlaps none.
	probe_update_draws(&scene, layer, source)
	expect_calls(t, &log_, "tile 1/0/0 from 0; prepare 1/0/0 1/1/0 1/0/1 | | 2 0 1")
	testing.expect_value(t, len(hosted.clip_occluders), 2)
	draws_lend(&draws, .Pass)
	into.globe = false
	render_layer_update_drape_draws(layer, &scene.gpu.gpu, &drape, source, into, &draws)
	expect_calls(t, &log_, "")
	testing.expect(t, !draws.lends[.Pass])
	into.tile.wrap = 0
	into.tile.canonical.x = 3
	render_layer_update_drape_draws(layer, &scene.gpu.gpu, &drape, source, into, &draws)
	expect_calls(t, &log_, "prepare 1/1/0 | 2/3/0 | 2 0 1 drape")
	testing.expect_value(t, len(hosted.clip_occluders), 2)
	render_layer_update_drape_draws(layer, &scene.gpu.gpu, &drape, nil, into, &draws)
	expect_calls(t, &log_, "")

	// A layer that stands on the ground draws onto it where it says so.
	type.TERRAIN = Render_Layer_Ground_Depth.None
	testing.expect(t, !render_layer_draws_on_ground(layer))
	log_.evaluation.draws_on_ground = true
	render_layer_evaluate(layer, &parameters)
	testing.expect(t, render_layer_draws_on_ground(layer))
	hosted.base.projection_variant = .Terrain
	render_layer_update_drape_draws(layer, &scene.gpu.gpu, &drape, source, into, &draws)
	expect_calls(t, &log_, "prepare 1/1/0 | 2/3/0 | 2 0 1 drape")
	testing.expect_value(t, hosted.base.projection_variant, mln_gfx.Projection_Variant.Terrain)
	type.TERRAIN = On_Terrain_Flat{}
	testing.expect(t, !render_layer_draws_on_ground(layer))
}

// The frame lends a layer the backend's commands before its passes and in its
// translucent pass, where its draws asked for them; a layer in the other pass
// than its route's only takes its place.
@(test)
port__layer__render_layer__commands_are_lent_where_the_draws_ask :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := Probe_Log {
		calls = make([dynamic]string, context.temp_allocator),
		evaluation = EVALUATION_TRANSLUCENT,
		lends = {.Before_Passes = true, .Pass = true},
	}
	type := probe_type(mln_style.Raster, Raster_Tiles, &mln_style.raster_style_layer_type)
	hosted := raster_probe(&type, &log_)
	layer := &hosted.render_layer
	defer render_layer_destroy(layer)
	scene: Probe_Scene
	probe_scene_init(t, &scene)
	defer probe_scene_destroy(t, &scene)
	tiles: Probe_Tiles
	probe_tiles_init(&tiles)
	render_layer_base_set_found(&hosted.base, {0, 1})
	tile_map_set_tiles(&hosted.tiles, tiles.ids[:])
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(layer, &parameters)
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	clear(&log_.calls)

	gpu, params := &scene.gpu.gpu, &scene.parameters
	params.pass_state.pass = .Translucent
	params.pass_state.current_layer = 9
	pass := Open_Pass {
		size = {64, 64},
	}
	// Excluded from the frame, it takes no place.
	params.lent_transform = Frame_Transform {
		globe = true,
	}
	params.pass_state.open_pass = pass
	testing.expect(t, !render_layer_lends_in_pass(layer))
	render_layer_before_passes(layer, gpu, params)
	render_layer_render(layer, gpu, params, .Bottom_Up, false)
	expect_calls(t, &log_, "")
	testing.expect_value(t, params.pass_state.current_layer, 9)
	hosted.base.is_renderable = true
	testing.expect(t, render_layer_lends_in_pass(layer))

	render_layer_before_passes(layer, gpu, params)
	expect_calls(t, &log_, "lend Before_Passes false true")
	render_layer_render(layer, gpu, params, .Bottom_Up, false)
	expect_calls(t, &log_, "lend Pass true true")
	testing.expect_value(t, params.pass_state.current_layer, 8)
	render_layer_render(layer, gpu, params, .Bottom_Up, true)
	expect_calls(t, &log_, "")
	testing.expect_value(t, params.pass_state.current_layer, 7)
	render_layer_set_route(layer, 0)
	render_layer_render(layer, gpu, params, .Bottom_Up, false)
	expect_calls(t, &log_, "")
	render_layer_render(layer, gpu, params, .Bottom_Up, true)
	expect_calls(t, &log_, "lend Pass true true")
	testing.expect_value(t, params.pass_state.current_layer, 5)
	render_layer_set_route(layer, nil)

	// Not in the opaque pass, outside a pass or in a frame that lends nothing.
	params.pass_state.pass = .Opaque
	render_layer_render(layer, gpu, params, .Top_Down, false)
	params.pass_state.pass = .Translucent
	params.pass_state.open_pass = nil
	render_layer_render(layer, gpu, params, .Top_Down, false)
	params.pass_state.open_pass = pass
	params.lent_transform = nil
	render_layer_render(layer, gpu, params, .Top_Down, false)
	render_layer_before_passes(layer, gpu, params)
	expect_calls(t, &log_, "")
	testing.expect_value(t, params.pass_state.current_layer, 8)

	// A lend that fails fails the frame.
	params.lent_transform = Frame_Transform{}
	failing_vtable := gpu.vtable^
	failing_vtable.lend = proc(
		gpu: ^mln_gfx.Gpu,
		f: support.Closure(proc(env: rawptr, value: any)),
	) -> mln_gfx.Gpu_Error {
		return mln_gfx.Gpu_Error_Out_Of_Memory("lend")
	}
	fake_vtable := gpu.vtable
	gpu.vtable = &failing_vtable
	render_layer_before_passes(layer, gpu, params)
	gpu.vtable = fake_vtable
	expect_calls(t, &log_, "")
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&b, mln_gfx.Gpu_Error_Out_Of_Memory("lend"))
	failure, failed := resources_device_take_failure(&scene.context_.device).?
	testing.expect(t, failed)
	testing.expect_value(
		t,
		failure,
		fmt.tprintf("Lending a layer the frame's commands failed: %s", strings.to_string(b)),
	)
}

// A layer without a source draws the tiles it picks, in id order and once each,
// or in a drape the drape's; asks for its shaders once per projection; and
// answers a query for the last update.
@(test)
port__layer__render_layer__a_layer_without_a_source_draws_what_it_picks :: proc(t: ^testing.T) {
	testkit.begin(t)
	picks := [?]Overscaled_Tile_ID {
		overscaled_tile_id_from_zxy(1, 1, 0),
		overscaled_tile_id_from_zxy(1, 0, 0),
		overscaled_tile_id_from_zxy(1, 1, 0),
	}
	log_ := Probe_Log {
		calls      = make([dynamic]string, context.temp_allocator),
		evaluation = EVALUATION_TRANSLUCENT,
		picks      = picks[:],
	}
	type := probe_type(mln_style.Background, No_Tiles, &mln_style.background_style_layer_type)
	type.PICKS_TILES = true
	type.TERRAIN = On_Terrain_Drapes{}
	style := mln_style.layer_style_create(&mln_style.background_style_layer_type, strings.clone("background"), "")
	layer := hosted_create(&type, style)
	defer render_layer_destroy(layer)
	hosted := container_of(layer, Hosted(Probe, mln_style.Background, No_Tiles, Probe_Tile), "render_layer")
	hosted.layer.log = &log_
	scene: Probe_Scene
	probe_scene_init(t, &scene)
	defer probe_scene_destroy(t, &scene)
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)

	// Shaders wait for a pass to draw in.
	res := Resources {
		gpu      = &scene.gpu.gpu,
		context_ = &scene.context_,
	}
	keys := make([dynamic]mln_gfx.Shader_Key)
	defer {
		support.destroy_list(&keys, mln_gfx.shader_key_destroy)
	}
	render_layer_add_shaders(layer, res, {}, false, &keys)
	expect_calls(t, &log_, "")
	render_layer_evaluate(layer, &parameters)
	render_layer_add_shaders(layer, res, {globe = true}, false, &keys)
	render_layer_add_shaders(layer, res, {globe = true}, false, &keys)
	expect_calls(t, &log_, "shaders Globe")
	testing.expect_value(t, len(keys), 2)
	testing.expect_value(t, keys[0].projection, mln_gfx.Projection_Variant.Globe)
	testing.expect(t, keys[0].program == &programs_clipping_mask && keys[1].program == &programs_layer_composite)
	testing.expect_value(t, keys[1].projection, mln_gfx.Projection_Variant.Mercator)
	render_layer_add_shaders(layer, res, {globe = true, terrain = true}, false, &keys)
	expect_calls(t, &log_, "shaders Mercator")
	type.TERRAIN = Render_Layer_Ground_Depth.None
	render_layer_add_shaders(layer, res, {globe = true, terrain = true}, false, &keys)
	render_layer_add_shaders(layer, res, {terrain = true}, false, &keys)
	render_layer_add_shaders(layer, res, {}, false, &keys)
	expect_calls(t, &log_, "shaders Globe_Terrain; shaders Terrain; shaders Mercator")
	type.TERRAIN = On_Terrain_Drapes{}
	transition: mln_style.Transition_Parameters
	render_layer_restyle(layer, &transition, &style.erased_layer_style)
	render_layer_add_shaders(layer, res, {}, false, &keys)
	expect_calls(t, &log_, "shaders Mercator")
	render_layer_evaluate(layer, &parameters)

	found := make([dynamic]Found_Tile)
	defer delete(found)
	update := Layer_Update_Parameters {
		found = &found,
	}
	render_layer_update(layer, &update)
	expect_calls(t, &log_, "update 0")
	testing.expect(t, render_layer_found(layer) == nil)
	probe_update_draws(&scene, layer, nil)
	expect_calls(t, &log_, "prepare | 1/0/0 1/1/0 | 0 0")

	// The values that it makes itself retire when it stops keeping them.
	for serial in 1 ..= 2 {
		entry, _ := tile_map_entry(&hosted.tiles, picks[serial - 1])
		log_.made += 1
		entry.value^ = Probe_Tile{&log_, serial}
	}
	log_.keep_from = 2
	probe_update_draws(&scene, layer, nil)
	expect_calls(t, &log_, "prepare | 1/0/0 1/1/0 | 2 0")

	// A drape draws its own tile, and keeps the values of every drape's.
	drape := paint_parameters_drape(
		&scene.parameters,
		&scene.frame.transform,
		&scene.clip_masks,
		nil,
		{32, 32},
		Draws_Into_Drape{},
	)
	defer paint_parameters_destroy(&drape)
	draws := draws_default()
	defer draws_destroy(&draws)
	drapes := [?]Overscaled_Tile_ID{picks[1], picks[0], overscaled_tile_id_from_zxy(2, 0, 0)}
	render_layer_update_drape_draws(layer, &scene.gpu.gpu, &drape, nil, {tile = drapes[2], tiles = drapes[:]}, &draws)
	expect_calls(t, &log_, "prepare | 2/0/0 | 2 0 0 drape")

	// A query, of a layer the last update drew, over the ground it meets.
	ground: Terrain_Elevation
	hits: [dynamic]Tile_Feature
	geometry := [?]Screen_Coordinate{{1, 2}}
	render_layer_hit_frame(layer, nil, geometry[:], &ground, &hits)
	expect_calls(t, &log_, "")
	hosted.base.is_renderable = true
	render_layer_hit_frame(layer, nil, geometry[:], &ground, &hits)
	render_layer_hit_frame(layer, nil, geometry[:], nil, &hits)
	type.TERRAIN = On_Terrain_Flat{}
	render_layer_hit_frame(layer, nil, geometry[:], &ground, &hits)
	expect_calls(t, &log_, "hit_frame 1 true; hit_frame 1 false; hit_frame 1 false")
	testing.expect_value(t, render_layer_hit(layer, nil, nil, nil, nil), Hit(Hit_Miss{}))

	// A type that retains its draws prepares other picks.
	type.RETAIN_DRAWS = true
	for prepared in ([?]string{"; prepare | 1/0/0 1/1/0 | 2 0", "", "; prepare | 1/0/0 | 2"}) {
		if prepared == "; prepare | 1/0/0 | 2" {
			log_.picks = picks[1:2]
		}
		render_layer_update(layer, &update)
		probe_update_draws(&scene, layer, nil)
		expect_calls(t, &log_, fmt.tprintf("update 0%s", prepared))
	}

	// One that picks none draws nothing.
	log_.picks = nil
	render_layer_update(layer, &update)
	probe_update_draws(&scene, layer, nil)
	expect_calls(t, &log_, "update 0")
	testing.expect_value(t, log_.dropped, log_.made)
	testing.expect(t, tile_map_is_empty(&hosted.tiles) && hosted.draws_dirty)

	// One that doesn't pick draws without tiles.
	type.PICKS_TILES = false
	render_layer_update(layer, &update)
	probe_update_draws(&scene, layer, nil)
	expect_calls(t, &log_, "update 0; prepare | |")
}

// The found tiles of a layer come back with their fade, and what the tile
// above holds for the layer.
@(test)
port__layer__render_layer__found_tiles_fade_from_their_parent :: proc(t: ^testing.T) {
	testkit.begin(t)
	tiles: Probe_Tiles
	probe_tiles_init(&tiles)
	tiles.tiles[0].fade = Render_Fade {
		parent  = 1,
		elapsed = time.Second,
		fade_in = true,
	}
	tiles.tiles[1].fade = Render_Fade {
		parent = 2,
	}
	at := frame_source_tiles_at(probe_tiles_source(&tiles), Raster_Tiles, tiles.found[:], "raster")
	if !testing.expect_value(t, len(at), 3) {
		return
	}
	fade, fades := at[0].fade.?
	testing.expect(t, fades && fade.fade_in && fade.elapsed == time.Second)
	id, data, above := tile_tile_fade_parent(fade)
	testing.expect(t, above)
	testing.expect_value(t, id, tiles.ids[1])
	testing.expect(t, data.(^Raster_Contents) == &tiles.contents[1].(Raster_Contents))
	// The tile above the second shows the layer nothing.
	fade, fades = at[1].fade.?
	testing.expect(t, fades && !fade.fade_in && fade.parent == nil)
	testing.expect(t, at[2].fade == nil)
}

// What an evaluation says of the passes, the blend and the terrain.
@(test)
port__layer__render_layer__an_evaluation_says_how_a_layer_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := Probe_Log {
		calls      = make([dynamic]string, context.temp_allocator),
		evaluation = EVALUATION_TRANSLUCENT,
	}
	type := probe_type(mln_style.Raster, Raster_Tiles, &mln_style.raster_style_layer_type)
	hosted := raster_probe(&type, &log_)
	layer := &hosted.render_layer
	defer render_layer_destroy(layer)
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(layer, &parameters)
	testing.expect_value(t, hosted.base.passes, Passes{.Translucent})
	testing.expect(t, !render_layer_blends(layer) && !render_layer_reads_backdrop(layer))
	testing.expect(t, !render_layer_uses_crossfade(layer) && !render_layer_has_crossfade(layer))

	type.crossfades = proc(values: ^Layer_Values(mln_style.Raster)) -> bool {return true}
	style := mln_style.layer_style_create(&mln_style.raster_style_layer_type, strings.clone("raster"), "")
	defer support.arc_release(style)
	transition: mln_style.Transition_Parameters
	style.paint.raster_layer_blend.value = mln_style.Layer_Blend_Type.Plus_Lighter
	style.base.min_zoom, style.base.max_zoom = 0, 4
	render_layer_restyle(layer, &transition, &style.erased_layer_style)
	render_layer_evaluate(layer, &parameters)
	testing.expect_value(
		t,
		hosted.values.evaluated.crossfade,
		mln_style.property_evaluation_parameters_crossfade_parameters(&parameters),
	)
	testing.expect(t, render_layer_blends(layer) && !render_layer_reads_backdrop(layer))
	testing.expect(t, render_layer_supports_zoom(layer, -1) && render_layer_supports_zoom(layer, 3.5))
	testing.expect(t, !render_layer_supports_zoom(layer, 4))
	hosted.values.evaluated.crossfade.t = 0.5
	testing.expect(t, render_layer_has_crossfade(layer))
	hosted.values.evaluated.crossfade.t = 1
	testing.expect(t, !render_layer_has_crossfade(layer))

	screen := mln_style.layer_style_create(&mln_style.raster_style_layer_type, strings.clone("raster"), "")
	defer support.arc_release(screen)
	screen.paint.raster_layer_blend.value = mln_style.Layer_Blend_Type.Luminosity
	screen.base.min_zoom, screen.base.max_zoom = 1, 24
	render_layer_restyle(layer, &transition, &screen.erased_layer_style)
	render_layer_evaluate(layer, &parameters)
	testing.expect(t, render_layer_blends(layer) && render_layer_reads_backdrop(layer))
	testing.expect(t, render_layer_needs_rendering(layer))
	screen.base.visibility = .None
	testing.expect(t, !render_layer_needs_rendering(layer))
	testing.expect(t, !render_layer_supports_zoom(layer, 0.5) && render_layer_supports_zoom(layer, 1))

	testing.expect(t, render_layer_routes(layer))
	type.VOLUME = true
	testing.expect(t, render_layer_geometry(layer) == .Volume && !render_layer_routes(layer))
	type.ROUTES = true
	testing.expect(t, render_layer_routes(layer))
	for depth in Render_Layer_Ground_Depth {
		terrain := On_Terrain(depth)
		testing.expect(t, on_terrain_stands(terrain) && !on_terrain_drapes(terrain))
		testing.expect_value(t, on_terrain_reads_ground_depth(terrain, false), depth == .Occlusion)
		testing.expect_value(t, on_terrain_reads_ground_depth(terrain, true), depth != .None)
	}
	testing.expect(t, !on_terrain_reads_ground_depth(On_Terrain_Drapes{}, true))
}

// The draws of a layer clip to its tiles and to the uncovered regions, each
// once, and the frame visits, uploads and draws them only while it draws the
// layer.
@(test)
port__layer__render_layer__draws_clip_to_the_tiles_and_go_with_the_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := Probe_Log {
		calls      = make([dynamic]string, context.temp_allocator),
		evaluation = EVALUATION_TRANSLUCENT,
	}
	type := probe_type(mln_style.Raster, Raster_Tiles, &mln_style.raster_style_layer_type)
	type.TERRAIN = On_Terrain_Drapes{}
	hosted := raster_probe(&type, &log_)
	layer := &hosted.render_layer
	scene: Probe_Scene
	probe_scene_init(t, &scene)
	defer probe_scene_destroy(t, &scene)
	defer render_layer_destroy(layer)
	res := Resources {
		gpu      = &scene.gpu.gpu,
		context_ = &scene.context_,
	}
	mesh := probe_mesh(&res)
	defer objects_mesh_destroy(&mesh)
	target := resources_target(&res, {4, 4}, .Unsigned_Byte, {})
	defer target_destroy(&target)
	log_.mesh, log_.target = &mesh, &target
	tiles: Probe_Tiles
	probe_tiles_init(&tiles)
	render_layer_base_set_found(&hosted.base, {0, 3})
	tile_map_set_tiles(&hosted.tiles, tiles.ids[:])
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(layer, &parameters)

	expect_clips :: proc(t: ^testing.T, draws: ^Draws, want: []Unwrapped_Tile_ID, loc := #caller_location) {
		got := group_stencil_tiles(&draws.main)
		testing.expectf(t, slice.equal(got, want), "clips to %v, want %v", got, want, loc = loc)
	}
	// Without an uncovered region, the tiles in the order the layer draws them.
	probe_update_draws(&scene, layer, probe_tiles_source(&tiles))
	expect_clips(t, &hosted.draws, {tile_in(0, 1, 0, 0), tile_in(0, 1, 1, 0), tile_in(0, 1, 0, 1)})
	occluders := [?]Unwrapped_Tile_ID{tile_in(0, 1, 0, 0), tile_in(0, 2, 2, 0)}
	source := probe_tiles_source(&tiles, occluders[:])
	probe_update_draws(&scene, layer, source)
	expect_clips(
		t,
		&hosted.draws,
		{tile_in(0, 1, 0, 0), tile_in(0, 1, 0, 1), tile_in(0, 1, 1, 0), tile_in(0, 2, 2, 0)},
	)
	// In a drape, in the drape's copy.
	drape := paint_parameters_drape(
		&scene.parameters,
		&scene.frame.transform,
		&scene.clip_masks,
		nil,
		{32, 32},
		Draws_Into_Drape{},
	)
	defer paint_parameters_destroy(&drape)
	draws := draws_default()
	defer draws_destroy(&draws)
	render_layer_update_drape_draws(
		layer,
		&scene.gpu.gpu,
		&drape,
		source,
		{tile = overscaled_tile_id_with_zxy(2, 1, 2, 2, 0), globe = true},
		&draws,
	)
	expect_clips(t, &draws, {tile_in(1, 1, 1, 0), tile_in(1, 2, 2, 0)})

	color_desc := mln_gfx.Texture_Desc {
		label = "test",
		size = {64, 64},
		format = .Rgba8_Unorm,
		usage = {render_target = true},
		sample_count = 1,
	}
	color, color_err := mln_gfx.gpu_create_texture(&scene.gpu.gpu, &color_desc)
	testing.expect(t, color_err == nil)
	defer _ = mln_gfx.gpu_destroy(&scene.gpu.gpu, color)
	pass := Open_Pass {
		label = "shadow",
		color = mln_gfx.Color_Attachment{texture = color, load = {0, 0, 0, 1}},
		size = {64, 64},
		targets = {color = .Rgba8_Unorm, sample_count = 1},
	}
	for renderable in ([2]bool{false, true}) {
		hosted.base.is_renderable = renderable
		testing.expect_value(t, len(render_layer_draw_groups(layer)), 1 if renderable else 0)
		testing.expect_value(t, render_layer_shadow_group(layer) != nil, renderable)
		render_layer_upload(layer, &scene.gpu.gpu, &scene.context_, nil)
		testing.expect_value(t, hosted.draws.main.meshes_dirty, !renderable)
		passes := len(scene.gpu.passes)
		render_layer_before_passes(layer, &scene.gpu.gpu, &scene.parameters)
		testing.expect_value(t, len(scene.gpu.passes) - passes, 1 if renderable else 0)

		drawn := len(scene.gpu.scissors)
		state := pass_state_make(.Translucent, LAYER_DEPTH_LAYOUT_DEFAULT, mln_gfx.scissor_whole({64, 64}))
		outer, err := paint_parameters_enter_pass(&scene.parameters, &scene.gpu.gpu, pass, state)
		testing.expectf(t, err == nil, "%v", err)
		render_layer_render_shadows(layer, &scene.gpu.gpu, &scene.parameters, .Near)
		err = paint_parameters_leave_pass(&scene.parameters, &scene.gpu.gpu, outer)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect_value(t, len(scene.gpu.scissors) - drawn, 1 if renderable else 0)
	}
}

// A triangle of the program that draws the clipping masks. Free it with
// `objects_mesh_destroy`.
@(private = "file")
probe_mesh :: proc(res: ^Resources) -> Objects_Mesh {
	attributes := vertex_attribute_array_make()
	corners := draw_context_add_vertices(res.context_, slice.clone_to_dynamic([][2]i16{{0, 0}, {1, 0}, {0, 1}}))
	vertex_attribute_array_set(&attributes, "pos", shared_attribute_make(corners, .Short2, 0, 4))
	return objects_mesh_make(
		res.context_,
		resources_shader_key(res, &programs_clipping_mask, Uniforms{}, .Mercator),
		mln_gfx.COLOR_MODE_ALPHA_BLENDED,
		mln_gfx.CULL_FACE_MODE_DISABLED,
		Draw_Geometry {
			vertices = attributes,
			vertex_count = 3,
			mode = mln_gfx.DRAW_MODE_TRIANGLES,
			indexes = indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
			ranges = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(3)}),
			instances = nil,
		},
		Textures{},
	)
}

// An image that reaches past its tile overlaps the drapes of the copies either
// side on the globe; a tile's stamp is the identity of its contents and their
// mask's stamp.
@(test)
port__layer__render_layer__an_image_overlaps_drapes_past_its_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := Image_Tile {
		bounds = {-4096, 0, 12288, 8192},
	}
	masked: Contents = raster_contents_make(nil)
	tiles := [?]Render_Tile {
		render_tile_of_tile_id(tile_in(0, 1, 0, 0), overscaled_tile_id_from_zxy(1, 0, 0), false),
		render_tile_of_tile_id(tile_in(0, 1, 0, 1), overscaled_tile_id_from_zxy(1, 0, 1), false),
	}
	// The tile 1/0/1 but for its north-east quarter, whose west half is there.
	parts := [?]mln_style.Canonical_Tile_ID{{1, 0, 0}, {1, 0, 1}, {1, 1, 1}, {2, 2, 0}, {2, 2, 1}}
	tiles[1].mask = tile_mask_from_iter(parts[:], context.temp_allocator)
	contents := [?]Maybe(Tile_Content){&image, &masked}
	found := [?]Found_Tile{{tile = 0}, {tile = 1, view = View_Place_Own{}}}
	source := Frame_Source_Tiles {
		tiles     = tiles[:],
		contents  = contents[:],
		found     = found[:],
		occluders = nil,
	}
	expect_wraps :: proc(
		t: ^testing.T,
		source: Frame_Source_Tiles,
		tile: Unwrapped_Tile_ID,
		globe: bool,
		want: []i16,
		loc := #caller_location,
	) {
		wraps := make([dynamic]i16, context.temp_allocator)
		it := frame_source_tiles_overlaps(source, source.found[:1], tile, globe)
		for item, render_tile, wrap in frame_source_tiles_overlaps_next(&it) {
			testing.expect(t, item == &source.found[0] && render_tile == &source.tiles[0], loc = loc)
			append(&wraps, wrap)
		}
		testing.expectf(t, slice.equal(wraps[:], want), "overlaps in %v, want %v", wraps, want, loc = loc)
	}
	// 1/1/0, east of the image's own tile, holds the image's east end, and from
	// the copy to its east its west end.
	expect_wraps(t, source, tile_in(0, 1, 1, 0), true, {0, 1})
	expect_wraps(t, source, tile_in(0, 1, 1, 0), false, {0})
	expect_wraps(t, source, tile_in(1, 1, 0, 0), true, {1})
	expect_wraps(t, source, tile_in(1, 1, 0, 0), false, {})
	expect_wraps(t, source, tile_in(0, 1, 0, 1), true, {})
	// One of the map's east end reaches into the west end of the copy to its east.
	east := [?]Render_Tile{render_tile_of_tile_id(tile_in(0, 1, 1, 0), overscaled_tile_id_from_zxy(1, 1, 0), false)}
	east_source := Frame_Source_Tiles {
		tiles     = east[:],
		contents  = contents[:1],
		found     = found[:1],
		occluders = nil,
	}
	expect_wraps(t, east_source, tile_in(1, 1, 0, 0), true, {0, 1})

	it := frame_source_tiles_stamps(source, {1, 2}, tile_in(0, 1, 0, 1), false)
	stamp, ok := frame_source_tiles_stamps_next(&it)
	testing.expect(t, ok)
	testing.expect_value(
		t,
		stamp,
		Tile_Stamp {
			tile = overscaled_tile_id_from_zxy(1, 0, 1),
			bucket = raster_id(&masked),
			generations = {tile_mask_stamp(&tiles[1].mask), 0},
		},
	)
	testing.expect(t, stamp.generations[0] != 0)

	// A drape below the tile is drawn from the parts that overlap it alone.
	expect_mask :: proc(
		t: ^testing.T,
		source: Frame_Source_Tiles,
		drape: Unwrapped_Tile_ID,
		want: Maybe(Tile_Mask),
		loc := #caller_location,
	) {
		it := frame_source_tiles_stamps(source, {1, 2}, drape, false)
		stamp, ok := frame_source_tiles_stamps_next(&it)
		mask, draws := want.?
		testing.expect_value(t, ok, draws, loc = loc)
		if draws {
			testing.expect_value(t, stamp.generations[0], tile_mask_stamp(&mask), loc = loc)
		}
	}
	expect_mask(t, source, tile_in(0, 2, 0, 2), Tile_Mask_Whole{})
	expect_mask(t, source, tile_in(0, 4, 0, 8), Tile_Mask_Whole{})
	expect_mask(t, source, tile_in(0, 2, 1, 2), tile_mask_from_iter(parts[3:], context.temp_allocator))
	expect_mask(t, source, tile_in(0, 3, 3, 4), nil)
	// A tile that fades draws whatever its mask.
	tiles[1].fade = Render_Fade{}
	expect_mask(t, source, tile_in(0, 3, 3, 4), tiles[1].mask)
	tiles[1].fade = nil
	tiles[1].mask = Tile_Mask_Empty{}
	expect_mask(t, source, tile_in(0, 2, 0, 2), nil)
}

// The update of a layer finds the source's tiles in the order the layer draws
// them, adds the passes that their buckets were laid out for, and has the draws
// made again where the passes or the tiles changed.
@(test)
port__layer__render_layer__an_update_finds_the_tiles_of_the_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := Probe_Log {
		calls      = make([dynamic]string, context.temp_allocator),
		evaluation = EVALUATION_TRANSLUCENT,
	}
	Input :: Features(Probe_Layout, mln_style.Circle, Probe_Layout)
	type := probe_type(mln_style.Circle, Input, &mln_style.circle_style_layer_type)
	style := mln_style.layer_style_create(&mln_style.circle_style_layer_type, strings.clone("dots"), "")
	layer := hosted_create(&type, support.arc_clone(style))
	defer render_layer_destroy(layer)
	hosted := container_of(layer, Hosted(Probe, mln_style.Circle, Input, Probe_Tile), "render_layer")
	hosted.layer.log = &log_
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(layer, &parameters)
	testing.expect_value(t, hosted.base.passes, Passes{.Translucent})

	// A tile laid out for the opaque pass, and one without contents.
	laid := evaluated_layer_create(style, layer_type_entry(&type))
	defer support.arc_release(laid)
	laid.render_passes = {.Opaque}
	bucket_type: Bucket_Type(Probe_Layout)
	buckets := layout_buckets_with_capacity(1)
	layout_buckets_add(&buckets, erase(Probe_Layout{}, &bucket_type), {{"dots", &laid.erased_evaluated_layer}})
	index := support.arc_create(
		feature_index_feature_index_builder_finish(feature_index_builder_make(nil)),
		query_feature_index_destroy,
	)
	result := Layout_Result {
		layer_render_data = buckets,
		feature_index     = index,
	}
	contents := Contents(new_clone(geometry_contents_make(result, answer_default(), dependencies_default())))
	defer contents_destroy(&contents)
	tiles := [?]Render_Tile {
		render_tile_of_tile_id(tile_in(0, 1, 0, 0), overscaled_tile_id_from_zxy(1, 0, 0), false),
		render_tile_of_tile_id(tile_in(0, 1, 1, 0), overscaled_tile_id_from_zxy(1, 1, 0), false),
	}
	source: Render_Source = Tile_Source {
		render_tiles = slice.clone_to_dynamic(tiles[:]),
		order_by_id  = slice.clone_to_dynamic([]int{0, 1}),
		order_by_y   = slice.clone_to_dynamic([]int{1, 0}),
	}
	tile_source := &source.(Tile_Source)
	defer {
		delete(tile_source.render_tiles)
		delete(tile_source.order_by_id)
		delete(tile_source.order_by_y)
	}
	shown := [?]Maybe(Tile_Content){&contents, nil}
	found := make([dynamic]Found_Tile, 1)
	defer delete(found)
	update := Layer_Update_Parameters {
		source   = &source,
		contents = shown[:],
		found    = &found,
	}

	type.TILE_ORDER = .By_Y
	ids := [?]Overscaled_Tile_ID{overscaled_tile_id_from_zxy(1, 0, 0), overscaled_tile_id_from_zxy(1, 1, 0)}
	testing.expect(t, tile_map_set_tiles(&hosted.tiles, ids[:]))
	hosted.draws_dirty = false
	render_layer_update(layer, &update)
	expect_calls(t, &log_, "update 2")
	testing.expect_value(t, render_layer_found(layer), support.Range(int){1, 3})
	if testing.expect_value(t, len(found), 3) {
		testing.expect(t, found[1] == Found_Tile{tile = 1} && found[2] == Found_Tile{tile = 0, view = 0})
	}
	testing.expect_value(t, hosted.base.passes, PASSES_ALL)
	testing.expect(t, hosted.draws_dirty, "the passes changed")
	hosted.draws_dirty = false
	render_layer_update(layer, &update)
	testing.expect(t, !hosted.draws_dirty)
	type.TILE_ORDER = .By_Id
	pop(&tile_source.order_by_id)
	clear(&log_.calls)
	render_layer_update(layer, &update)
	expect_calls(t, &log_, "update 1")
	testing.expect(t, hosted.draws_dirty, "the tiles changed")
	testing.expect_value(t, len(hosted.tiles.set.ids), 1)
}

// A layer's draws are of its shared target's size where it draws into one, and
// of the frame's elsewhere.
@(test)
port__layer__render_layer__a_routed_layer_draws_at_its_targets_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	entries := make([dynamic]Shared_Target_Entry)
	defer delete(entries)
	append(&entries, Shared_Target_Entry{size = {1, 2}}, Shared_Target_Entry{size = {3, 4}})
	targets := Shared_Targets {
		targets = entries,
	}
	frame := Layer_Frame {
		renderable_size = {64, 32},
	}
	base := Render_Layer_Base {
		route = 1,
	}
	cx := Render_Layer_Prepare_Cx(mln_style.Raster, Probe_Tile) {
		base    = &base,
		frame   = &frame,
		targets = &targets,
	}
	testing.expect_value(t, render_layer_prepare_cx_destination_size(&cx), mln_gfx.Size{3, 4})
	base.route = nil
	testing.expect_value(t, render_layer_prepare_cx_destination_size(&cx), mln_gfx.Size{64, 32})
	// A drape has no shared targets.
	base.route, cx.targets = 1, nil
	testing.expect_value(t, render_layer_prepare_cx_destination_size(&cx), mln_gfx.Size{64, 32})
	texture, read := render_layer_prepare_cx_read_target(&cx, "a")
	testing.expect(t, !read && texture == {})
	_, _, known := render_layer_prepare_cx_target_info(&cx, "a")
	testing.expect(t, !known)
}

// Writes `EvaluatedLayer { id: "<id>", type: "<name>", .. }`.
@(private = "file")
erased_evaluated_layer_debug_format :: proc(b: ^strings.Builder, self: ^Erased_Evaluated_Layer) {
	style := erased_evaluated_layer_style(self)
	strings.write_string(b, "EvaluatedLayer { id: ")
	support.write_rust_debug_str(b, mln_style.erased_layer_style_base(style).id)
	strings.write_string(b, ", type: ")
	support.write_rust_debug_str(b, mln_style.erased_layer_style_type_name(style))
	strings.write_string(b, ", .. }")
}

// What a layer's update and its queries read of the frame: the deepest zoom of the layer's source, and the ground under a
// tile; nil without a source, a source with tiles or terrain.
@(test)
port__layer__layer_type__an_update_knows_its_sources_zoom_and_a_query_its_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	S :: mln_style.Background
	parameters: Layer_Update_Parameters
	update := Render_Layer_Update_Cx(S) {
		parameters = &parameters,
	}
	testing.expect(t, render_layer_update_cx_source_max_zoom(&update) == nil)
	source := Render_Source(Tile_Source{max_zoom = 14})
	parameters.source = &source
	testing.expect_value(t, render_layer_update_cx_source_max_zoom(&update), 14)
	source = Render_Image_Source{}
	testing.expect(t, render_layer_update_cx_source_max_zoom(&update) == nil)

	tile := unwrapped_tile_id_make(1, 2, 3)
	query: Frame_Query(S)
	_, has_ground := frame_query_ground(&query, tile)
	testing.expect(t, !has_ground)
	terrain: Terrain_Elevation
	query.ground = &terrain
	ground, ok := frame_query_ground(&query, tile)
	testing.expect(t, ok && ground.ground == &terrain && ground.tile == tile)
}
