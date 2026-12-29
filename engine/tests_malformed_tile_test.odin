#+test
#+private file
package mln_engine

// A malformed vector tile reaches the tile store as its tile's error, and never
// panics the tile's job.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:thread"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// What the render source reported for the tile. Free it with
// `outcome_destroy`.
Outcome :: union #no_nil {
	Outcome_Loaded,
	string, // Owned: the error's text.
}

Outcome_Loaded :: struct {}

@(require_results)
outcome_equal :: proc(a, b: ^Outcome) -> bool {
	result: bool
	switch x in a {
	case Outcome_Loaded:
		_, result = b.(Outcome_Loaded)
	case string:
		y, ok := b.(string)
		result = ok && x == y
	}
	return result
}

outcome_destroy :: proc(self: ^Outcome, allocator := context.allocator) {
	if text, ok := self.(string); ok {
		delete(text, allocator)
	}
	self^ = Outcome_Loaded{}
}

// Checks that `outcome` is `expected`. Takes ownership of `outcome` and borrows
// `expected`.
expect_outcome :: proc(t: ^testing.T, outcome: Outcome, expected: Outcome, loc := #caller_location) {
	outcome, expected := outcome, expected
	defer outcome_destroy(&outcome)
	testing.expectf(t, outcome_equal(&outcome, &expected), "%v != %v", outcome, expected, loc = loc)
}

// The value that the JSON `text` holds. Free it with
// `serde_json.value_destroy`.
@(require_results)
json_of :: proc(text: string) -> serde_json.Value {
	value, err := serde_json.from_str(text)
	fmt.assertf(err == nil, "not JSON: %s", text)
	return value
}

// A layer of the given style JSON, which it borrows, as the worker gets it. A
// strong reference; release it with `erased_evaluated_layer_release`.
@(require_results)
layer :: proc(json_: ^serde_json.Value) -> ^Erased_Evaluated_Layer {
	// The evaluated layer of `style_`, which must be of the type `S`.
	registered :: proc($S: typeid, style_: ^mln_style.Erased_Layer_Style) -> ^Erased_Evaluated_Layer {
		recovered := mln_style.layer_style_recover(S, style_)
		fmt.assertf(recovered != nil, "a layer of its type")
		return &evaluated_layer_registered(recovered).erased_evaluated_layer
	}
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	registry_ := registry()
	defer support.arc_release(registry_)
	convertible := mln_style.convertible_from_t(json_)
	layer_, converted := mln_style.convert_layer(registry_.style, &convertible, &error)
	defer mln_style.layer_destroy(&layer_)
	fmt.assertf(converted, "%s", error.message)
	style_ := layer_.style
	kind, is_text := serde_json.value_as_str(serde_json.value_index(json_^, "type"))
	fmt.assertf(is_text, "a layer's type")
	switch kind {
	case "line":
		return registered(mln_style.Line, style_)
	case "fill":
		return registered(mln_style.Fill, style_)
	case "fill-extrusion":
		return registered(mln_style.Fill_Extrusion, style_)
	case "circle":
		return registered(mln_style.Circle, style_)
	case "symbol":
		return registered(mln_style.Symbol, style_)
	case:
		fmt.panicf("no properties for %s", kind)
	}
}

// The `layer` of the JSON `text`.
@(require_results)
layer_of :: proc(text: string) -> ^Erased_Evaluated_Layer {
	json_ := json_of(text)
	defer serde_json.value_destroy(&json_)
	return layer(&json_)
}

// Loads the z0 tile of a vector source whose tiles are `tile_`, with
// `layers`, and returns what the render source reports. Takes ownership of
// `tile_` and borrows `layers`. Free the result with `outcome_destroy`.
@(require_results)
load :: proc(tile_: [dynamic]u8, layers: []^Erased_Evaluated_Layer) -> Outcome {
	tileset := mln_style.Partial_Tileset {
		tiles     = slice.clone_to_dynamic([]string{strings.clone("tiles")}),
		allocator = context.allocator,
	}
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	pool_ := pool()
	thread_pool := task_group_make(&pool_)
	defer task_group_destroy(&thread_pool)
	pool_destroy(&pool_)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {512, 512})
	fmt.assertf(resize_err == nil, "the view resizes")
	transform_jump_to(&transform, &Camera_Options{center = mln_style.Lat_Lng{}, zoom = 0.0})

	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_response(
		file_source,
		.Tile,
		support.closure_create(
			mln_wire.shared_bytes_create(tile_),
			proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
				return response_ok(support.arc_clone((^^mln_wire.Shared_Bytes)(env)^))
			},
			proc(env: ^^mln_wire.Shared_Bytes) {
				support.arc_release(env^)
			},
		),
	)

	style_source := ready(mln_style.tileset_vector_source("source", nil, tileset))
	// A loaded sprite with the icon "v" answers the symbol layer's request,
	// and missing icons stay missing.
	store := pool_store(&thread_pool)
	icon := mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})
	slice.fill(icon.data[:], 255)
	icon_image, icon_err := mln_style.style_image_make(strings.clone("v"), icon, 1.0, false, {}, {}, nil, nil, nil)
	fmt.assertf(icon_err == nil, "the icon")
	image_store_add_image(&store.ctx.images, support.arc_create(icon_image, mln_style.style_image_destroy))
	image_store_set_loaded(&store.ctx.images, true)
	render_source := create_render_source(&style_source, &store)
	{
		parameters := Tile_Parameters {
			pixel_ratio             = 1.0,
			view                    = &transform.state.view,
			min_zoom                = transform_state_min_zoom(&transform.state),
			max_zoom                = transform.state.limits.max_zoom,
			file_source             = &file_source.file_source,
			mode                    = .Continuous,
			time                    = nil,
			prefetch_zoom_delta     = 0,
			tile_lod_zoom_tolerance = DEFAULT_ZOOM_TOLERANCE,
			tile_lod_zoom_shift     = 0.0,
			subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
			global_state            = nil,
			font_faces              = nil,
			glyph_url               = "glyphs/{fontstack}/{range}.pbf",
			placement_commits       = 0,
			terrain                 = nil,
		}
		defer tile_parameters_destroy(&parameters)
		render_source_update(&render_source, &store, style_source, layers, true, true, &parameters)
	}

	// What the renderer's updates do, frame after frame, until the tile
	// shows its layout or fails. A frame takes in what arrived, and answers
	// the icons the last one asked for, which no reply announces.
	outcome: Outcome
	for {
		unit: struct{}
		queue_run_once(&run_loop, &unit)
		update(&store)
		found := false
		events := tile_store_take_events(&store)
		for &event in events {
			if !found {
				switch &e in event {
				case Store_Event_Changed:
					outcome, found = Outcome_Loaded{}, true
				case Store_Event_Error:
					text := strings.builder_make()
					mln_style.error_format(&text, e.error)
					outcome, found = strings.to_string(text), true
				case Store_Event_Action:
				}
			}
			store_event_destroy(&event)
		}
		delete(events)
		if found {
			break
		}
		thread.yield()
	}
	render_source_destroy(&render_source)
	tile_store_destroy(&store)
	task_group_wait(&thread_pool)
	return outcome
}

// Returns memory from `allocator`, as the encoders below do.
@(require_results)
packed :: proc(values: []u64, allocator := context.allocator) -> []u8 {
	out := make([dynamic]u8, allocator)
	for value in values {
		varint(&out, value)
	}
	return out[:]
}

// A feature: id, packed tags, type, packed geometry commands.
@(require_results)
feature :: proc(id: u64, tags: []u64, kind: u64, geometry: []u64, allocator := context.allocator) -> [dynamic]u8 {
	out := make([dynamic]u8, allocator)
	varint_field(&out, 1, id)
	packed_tags := packed(tags)
	defer delete(packed_tags, context.allocator)
	bytes_field(&out, 2, packed_tags)
	varint_field(&out, 3, kind)
	packed_geometry := packed(geometry)
	defer delete(packed_geometry, context.allocator)
	bytes_field(&out, 4, packed_geometry)
	return out
}

POINT :: u64(1)
LINESTRING :: u64(2)
POLYGON :: u64(3)
// MoveTo(0, 0); LineTo(10, 10), (20, 10); MoveTo(0, 0); LineTo(100, 0), (100, 100); ClosePath.
POINT_GEOMETRY :: [3]u64{9, 0, 0}
LINE_GEOMETRY :: [8]u64{9, 0, 0, 18, 20, 20, 20, 0}
POLYGON_GEOMETRY :: [8]u64{9, 0, 0, 18, 200, 0, 0, 200}

// A tile with one layer "l" (keys "k", "n"; values "v", 1.5) holding the
// given features, which it borrows.
@(require_results)
tile :: proc(features: [][dynamic]u8, allocator := context.allocator) -> [dynamic]u8 {
	string_value := make([dynamic]u8)
	defer delete(string_value)
	bytes_field(&string_value, 1, {'v'})
	double_value := make([dynamic]u8)
	defer delete(double_value)
	varint(&double_value, (3 << 3) | 1)
	bits := transmute([8]u8)u64le(transmute(u64)f64(1.5))
	append(&double_value, ..bits[:])

	layer_ := make([dynamic]u8)
	defer delete(layer_)
	varint_field(&layer_, 15, 2) // version
	bytes_field(&layer_, 1, {'l'})
	for feature_ in features {
		bytes_field(&layer_, 2, feature_[:])
	}
	bytes_field(&layer_, 3, {'k'})
	bytes_field(&layer_, 3, {'n'})
	bytes_field(&layer_, 4, string_value[:])
	bytes_field(&layer_, 4, double_value[:])
	varint_field(&layer_, 5, 4096) // extent
	tile_ := make([dynamic]u8, allocator)
	bytes_field(&tile_, 3, layer_[:])
	return tile_
}

// One feature of each type, tagged k = "v", n = 1.5.
@(require_results)
valid_tile :: proc(allocator := context.allocator) -> [dynamic]u8 {
	point_geometry := POINT_GEOMETRY
	line_geometry := LINE_GEOMETRY
	polygon_geometry := POLYGON_GEOMETRY
	polygon := slice.clone_to_dynamic(polygon_geometry[:])
	defer delete(polygon)
	append(&polygon, 15) // ClosePath
	features := [3][dynamic]u8 {
		feature(1, {0, 0, 1, 1}, POINT, point_geometry[:]),
		feature(2, {0, 0, 1, 1}, LINESTRING, line_geometry[:]),
		feature(3, {0, 0, 1, 1}, POLYGON, polygon[:]),
	}
	defer for feature_ in features {
		delete(feature_)
	}
	return tile(features[:], allocator)
}

// A polygon feature whose "k" tag references a value the layer doesn't
// have.
@(require_results)
tile_with_bad_value :: proc(allocator := context.allocator) -> [dynamic]u8 {
	polygon_geometry := POLYGON_GEOMETRY
	polygon := slice.clone_to_dynamic(polygon_geometry[:])
	defer delete(polygon)
	append(&polygon, 15) // ClosePath
	features := [1][dynamic]u8{feature(1, {1, 1, 0, 7}, POLYGON, polygon[:])}
	defer delete(features[0])
	return tile(features[:], allocator)
}

// A strong reference, as `line_layer` returns.
@(require_results)
fill_layer :: proc() -> ^Erased_Evaluated_Layer {
	return layer_of(`{"id": "fill", "type": "fill", "source": "source", "source-layer": "l"}`)
}

// Sets the layer's `filter`. Takes ownership of `filter`.
set_filter :: proc(json_: ^serde_json.Value, filter: serde_json.Value) {
	object, is_object := &json_.(serde_json.Object)
	fmt.assertf(is_object, "a layer's object")
	old, _ := serde_json.object_insert(object, strings.clone("filter"), filter)
	serde_json.value_destroy(&old)
}

// Takes ownership of `filter`.
@(require_results)
line_layer :: proc(filter: Maybe(serde_json.Value)) -> ^Erased_Evaluated_Layer {
	json_ := json_of(`{"id": "line", "type": "line", "source": "source", "source-layer": "l"}`)
	defer serde_json.value_destroy(&json_)
	if filter_, ok := filter.?; ok {
		set_filter(&json_, filter_)
	}
	return layer(&json_)
}

// A layer of each type that has a worker path, reading values in filters,
// sort keys and layout properties. Free it with `layers_destroy`.
@(require_results)
all_layers :: proc() -> [dynamic]^Erased_Evaluated_Layer {
	return slice.clone_to_dynamic(
		[]^Erased_Evaluated_Layer {
			line_layer(json_of(`["==", ["get", "k"], "v"]`)),
			layer_of(
				`{
				"id": "sorted-line", "type": "line", "source": "source", "source-layer": "l",
				"layout": {"line-sort-key": ["get", "n"]}
			}`,
			),
			fill_layer(),
			layer_of(`{"id": "extrusion", "type": "fill-extrusion", "source": "source", "source-layer": "l"}`),
			layer_of(
				`{
				"id": "circle", "type": "circle", "source": "source", "source-layer": "l",
				"layout": {"circle-sort-key": ["get", "n"]}
			}`,
			),
			layer_of(
				`{
				"id": "symbol", "type": "symbol", "source": "source", "source-layer": "l",
				"layout": {"icon-image": ["get", "k"], "symbol-sort-key": ["get", "n"]}
			}`,
			),
		},
	)
}

@(test)
tests__malformed_tile_test__valid_tile_loads :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	layers := all_layers()
	defer layers_destroy(&layers)
	expect_outcome(t, load(valid_tile(), layers[:]), Outcome_Loaded{})
}

@(test)
tests__malformed_tile_test__truncated_tile_is_a_tile_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	tile_ := valid_tile()
	defer delete(tile_)
	line := line_layer(nil)
	defer erased_evaluated_layer_release(line)
	outcome := load(slice.clone_to_dynamic(tile_[:len(tile_) - 4]), {line})
	expect_outcome(t, outcome, "protobuf decode error: unexpected end of buffer")
}

// A feature's tags are checked when the feature is read, so a malformed one
// fails the tile whether or not anything reads its values.
@(test)
tests__malformed_tile_test__bad_value_is_a_tile_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	json_ := json_of(`{"id": "fill", "type": "fill", "source": "source", "source-layer": "l"}`)
	defer serde_json.value_destroy(&json_)
	set_filter(&json_, json_of(`["==", ["get", "k"], "v"]`))
	layers := [2]^Erased_Evaluated_Layer{layer(&json_), fill_layer()}
	defer for layer_ in layers {
		erased_evaluated_layer_release(layer_)
	}
	for layer_ in layers {
		outcome := load(tile_with_bad_value(), {layer_})
		expect_outcome(t, outcome, "invalid value index 7")
	}
}

// Every mutation loads or errors the tile, and none panics its job.
@(test)
tests__malformed_tile_test__mutated_tiles_load_or_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	testkit.proptest(t, 256, proc(t: ^testing.T) {
		mutation_ := mutation(6)
		defer mutation_destroy(&mutation_)
		valid := valid_tile()
		defer delete(valid)
		layers := all_layers()
		defer layers_destroy(&layers)
		outcome := load(mutate(valid[:], &mutation_), layers[:])
		defer outcome_destroy(&outcome)
		panicked := Outcome("the tile's job panicked")
		testing.expectf(t, !outcome_equal(&outcome, &panicked), "%v", outcome)
	})
}

// A source query returns the error of a feature it can't read.
@(test)
tests__malformed_tile_test__query_of_a_bad_value_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := Tile_Tile_Data(mvt_tile_create(mln_wire.shared_bytes_create(tile_with_bad_value())))
	defer tile_tile_data_destroy(&data)
	layer_, ok, layer_err := tile_tile_data_layer(&data, "l")
	defer tile_layer_destroy(&layer_)
	if !testing.expect(t, layer_err == nil && ok, "the layer") {
		return
	}
	result := make([dynamic]Tile_Feature)
	defer {
		support.destroy_list(&result, tile_feature_destroy)
	}
	options: Source_Query_Options
	error := query_layer_source_features(
		&layer_,
		&result,
		&options,
		nil,
		data_tile_id_from_zxy(0, 0, 0),
		&mln_style.mercator,
	)
	if !testing.expect(t, error != nil, "an error") {
		return
	}
	text := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&text, error)
	testing.expect_value(t, strings.to_string(text), "invalid value index 7")
}
