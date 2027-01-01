#+test
#+private file
package mln_engine

// The worker codec on a real tile: a job behind the codec gives the same layout
// as one run directly, and it crosses without loss.

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// A fixture of the package's testdata/. One that can't be read ends the test
// with its path. Free it with `delete`.
fixture :: proc(t: ^testing.T, path: string, loc := #caller_location) -> [dynamic]u8 {
	data, ok := testkit.read_crate_file(
		t,
		"crates/core/engine",
		strings.concatenate({"testdata/", path}, context.temp_allocator),
		loc = loc,
	)
	if !ok {
		testing.fail_now(t, path, loc)
	}
	defer delete(data)
	return slice.clone_to_dynamic(data)
}

// Free it with `tile_tile_data_destroy`.
tile_data :: proc(t: ^testing.T, loc := #caller_location) -> Tile_Tile_Data {
	bytes_ := fixture(t, "test/fixtures/map/issue12432/0-0-0.mvt", loc)
	return mvt_tile_create(mln_wire.shared_bytes_create(bytes_))
}

// A layer of the tests' registry from its style JSON. Free it with
// `mln_style.layer_destroy`.
convert :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> mln_style.Layer {
	registry_ := registry()
	defer support.arc_release(registry_)
	return convert_with(t, registry_, json_, loc)
}

// Borrows `registry_`.
convert_with :: proc(t: ^testing.T, registry_: ^Registry, json_: string, loc := #caller_location) -> mln_style.Layer {
	value, json_err := serde_json.from_str(json_)
	defer serde_json.value_destroy(&value)
	if json_err != nil {
		testing.fail_now(t, "the layer isn't JSON", loc)
	}
	convertible := mln_style.convertible_from_t(&value)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	converted, ok := mln_style.convert_layer(registry_.style, &convertible, &error)
	if !ok {
		testing.fail_now(t, error.message, loc)
	}
	return converted
}

// A layer from its style JSON, evaluated at `z` by its render layer, as
// the `Render_Orchestrator` evaluates it. A new strong reference; release it
// with `erased_evaluated_layer_release`.
layer :: proc(t: ^testing.T, json_: string, z: f64, loc := #caller_location) -> ^Erased_Evaluated_Layer {
	registry_ := registry()
	defer support.arc_release(registry_)
	return layer_of(t, registry_, json_, z, loc)
}

// `layer`, of the type that `registry_`, which it borrows, registers under its
// type's name.
layer_of :: proc(
	t: ^testing.T,
	registry_: ^Registry,
	json_: string,
	z: f64,
	loc := #caller_location,
) -> ^Erased_Evaluated_Layer {
	style_ := convert(t, json_, loc)
	defer mln_style.layer_destroy(&style_)
	layer_type := registry_layer_type(registry_, mln_style.erased_layer_style_type_name(style_.style))
	defer erased_layer_type_release(layer_type)
	if layer_type == nil {
		testing.fail_now(t, "a layer type of the registry", loc)
	}
	return evaluated_by(t, layer_type, &style_, z, loc)
}

// The values of the layer `style_` that a render layer of `layer_type` evaluates
// at `z`. Borrows both. A new strong reference.
evaluated_by :: proc(
	t: ^testing.T,
	layer_type: ^Erased_Layer_Type,
	style_: ^mln_style.Layer,
	z: f64,
	loc := #caller_location,
) -> ^Erased_Evaluated_Layer {
	render_layer_ := erased_layer_type_create_render_layer(layer_type, style_.style)
	defer render_layer_destroy(render_layer_)
	if render_layer_ == nil {
		testing.fail_now(t, "a layer of its type", loc)
	}
	evaluate(render_layer_, z)
	return evaluated_properties(render_layer_)
}

evaluate :: proc(render_layer_: ^Render_Layer, z: f64) {
	parameters := mln_style.property_evaluation_parameters_make(z)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(render_layer_, &parameters)
}

// Returns a new strong reference.
evaluated_properties :: proc(render_layer_: ^Render_Layer) -> ^Erased_Evaluated_Layer {
	return erased_evaluated_layer_retain(render_layer_base(render_layer_).evaluated_properties)
}

// Each a strong reference; free them and their list with `layers_destroy`.
layers :: proc(t: ^testing.T, jsons: []string, loc := #caller_location) -> []^Erased_Evaluated_Layer {
	list := make([dynamic]^Erased_Evaluated_Layer, 0, len(jsons))
	for json_ in jsons {
		append(&list, layer(t, json_, 0.0, loc))
	}
	return list[:]
}

layers_destroy :: proc(list: ^[]^Erased_Evaluated_Layer) {
	for item in list {
		erased_evaluated_layer_release(item)
	}
	delete(list^, context.allocator)
	list^ = nil
}

// Borrows `layers_`: the style keeps a reference of its own to each. A strong
// reference; release it with `support.arc_release`.
style :: proc(layers_: []^Erased_Evaluated_Layer) -> ^Source_Style {
	return style_in(layers_, {})
}

// `style`, of a map drawn in `world`, which it takes ownership of.
style_in :: proc(layers_: []^Erased_Evaluated_Layer, world: mln_style.World_Mapping) -> ^Source_Style {
	kept := make([dynamic]^Erased_Evaluated_Layer, 0, len(layers_))
	for item in layers_ {
		append(&kept, erased_evaluated_layer_retain(item))
	}
	return support.arc_create(
		Source_Style {
			version = 0,
			layers = kept,
			transforms = support.arc_create(source_transforms_default(), source_transforms_destroy),
			global_state = nil,
			font_faces = nil,
			glyph_url = strings.clone("glyphs/{fontstack}/{range}.pbf"),
			world = world,
			layer_groups_once = {},
			contents_allocator = context.allocator,
		},
		source_style_destroy,
	)
}

// Returns a strong reference.
style_of :: proc(t: ^testing.T, jsons: []string, loc := #caller_location) -> ^Source_Style {
	layers_ := layers(t, jsons, loc)
	defer layers_destroy(&layers_)
	return style(layers_)
}

// The job id of tile 0/0/0's `generation`.
id :: proc(generation: u64) -> Job_Id {
	tile := Job_Tile_Key {
		source = Source_Key(1),
		id     = data_tile_id_make(0, mln_style.canonical_tile_id_make(0, 0, 0)),
	}
	return Job_Id_Tile{tile = tile, generation = generation}
}

// The key of `load` of tile 0/0/0's data.
key :: proc(load: u64) -> Data_Key {
	return {source = Source_Key(1), tile = mln_style.canonical_tile_id_make(0, 0, 0), load = load}
}

// A layout job of tile 0/0/0. Borrows `style_`, of which the job keeps a
// reference; takes ownership of `data` and `resolved`. Free it with
// `job_run_destroy`.
job :: proc(style_: ^Source_Style, data: Data_Input, resolved: Resolved) -> Job_Run {
	available_images := mln_style.Shared_Sorted_Set(string) {
		sorted_set = mln_style.sorted_set_make(string, proc(item: ^string) {delete(item^)}),
	}
	layout_job := Layout_Job {
		style = support.arc_clone(style_),
		available_images = support.arc_create(available_images, mln_style.shared_sorted_set_destroy),
		data = data,
		aux_tiles = make([dynamic]Aux_Tile_Input),
		params = Layout_Params {
			mode = .Static,
			pixel_ratio = 1.0,
			subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
			first_load = true,
		},
		resolved = support.arc_create(resolved, resolved_destroy),
	}
	return {id = id(1), job = layout_job, superseded = support.arc_create(In_Flight_Superseded{})}
}

// Borrows `data`, of which the input keeps a reference.
full :: proc(data: ^Tile_Tile_Data) -> Data_Input {
	return Data_Input_Full{key = key(1), data = tile_tile_data_clone(data)}
}

// What a tile answers `Dependencies` with: the glyphs of the 0-255 fixture
// range, for any font stack, and the images of the emerald sprite, packed into
// a fresh atlas. Free it with `resolved_destroy`.
answer :: proc(t: ^testing.T, dependencies: ^Dependencies, loc := #caller_location) -> Resolved {
	range := Glyph_Range {
		first  = 0,
		second = 255,
		font   = Glyph_Font_Font_PBF,
	}
	pbf := fixture(t, "test/fixtures/resources/glyphs.pbf", loc)
	defer delete(pbf)
	glyphs, glyphs_err := parse_glyph_pbf(range, pbf[:])
	defer {
		support.destroy_list(&glyphs, glyph_destroy)
	}
	if glyphs_err != nil {
		testing.fail_now(t, "the glyph PBF doesn't parse", loc)
	}
	glyph_map := glyph_map_default()
	defer mln_style.sorted_map_destroy(&glyph_map)
	for stack, i in dependencies.glyphs.glyphs.keys {
		font_glyphs := mln_style.entry_or_insert_with(
			mln_style.sorted_map_entry(&glyph_map, stack),
			proc() -> Glyphs {return glyphs_default()},
		)
		for glyph_id in mln_style.sorted_map_keys(&dependencies.glyphs.glyphs.values[i].ids) {
			glyph: ^Glyph
			for &candidate in glyphs {
				if candidate.id == glyph_id {
					glyph = support.arc_create(glyph_clone(&candidate), glyph_destroy)
					break
				}
			}
			old, _ := mln_style.sorted_map_insert(font_glyphs, glyph_id, glyph)
			support.arc_release(old)
		}
	}
	sprite_png := fixture(t, "test/fixtures/annotations/emerald.png", loc)
	defer delete(sprite_png)
	sheet, sheet_err := decode_image(sprite_png[:])
	defer mln_style.bitmap_image_destroy(&sheet)
	if sheet_err != nil {
		testing.fail_now(t, error_text(sheet_err), loc)
	}
	sprite_json := fixture(t, "test/fixtures/annotations/emerald.json", loc)
	defer delete(sprite_json)
	sprite, sprite_err := parse_sprite("default", &sheet, sprite_json[:])
	defer delete(sprite)
	if sprite_err != nil {
		testing.fail_now(t, error_text(sprite_err), loc)
	}
	icon_map, pattern_map := image_map_make(), image_map_make()
	defer mln_style.sorted_map_destroy(&icon_map)
	defer mln_style.sorted_map_destroy(&pattern_map)
	for image in sprite {
		image_request_insert(dependencies.images[image.id], image, &icon_map, &pattern_map)
		support.arc_release(image)
	}
	atlas := dynamic_texture_atlas_default()
	defer dynamic_texture_atlas_destroy(&atlas)
	glyph_page := atlas_pack_glyphs(&atlas, &glyph_map)
	defer glyph_page_destroy(&glyph_page)
	image_page := dynamic_texture_atlas_pack_images(&atlas, &icon_map, &pattern_map)
	defer image_page_destroy(&image_page)
	missing_images := image_page_missing(&image_page, &dependencies.images)
	rest := resolved_default()
	defer resolved_destroy(&rest)
	resolved := Resolved {
		glyphs          = glyph_page.positions,
		shaping         = shape_results_default(),
		icons           = image_page.icons,
		patterns        = image_page.patterns,
		missing_images  = missing_images,
		layer_resources = rest.layer_resources,
	}
	// Moved.
	glyph_page.positions = {}
	image_page.icons, image_page.patterns = nil, nil
	rest.layer_resources = {}
	return resolved
}

// In temp memory.
error_text :: proc(err: mln_style.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return strings.to_string(b)
}

// Runs `run` on this thread, as `Pool_Workers` does. Takes ownership of `run`.
// Free the result with `job_result_destroy`.
direct_result :: proc(run: Job_Run) -> Job_Result {
	return inline_workers_run(run).result
}

// Runs the job of `style_` and `data` until it lays out, answering its
// `Dependencies`: through `codec`, or directly without one. Free the output
// with `layout_output_destroy`.
lay_out :: proc(
	t: ^testing.T,
	style_: ^Source_Style,
	data: ^Tile_Tile_Data,
	codec: ^Through_Codec,
	loc := #caller_location,
) -> Layout_Output {
	output: Layout_Output
	resolved := resolved_default()
	attempts: for {
		run := job(style_, full(data), resolved)
		result := direct_result(run) if codec == nil else run_owned(t, codec, run)
		switch &r in result {
		case Layout_Output:
			output = r
			break attempts
		case Dependencies:
			resolved = answer(t, &r, loc)
		case Job_Result_Needs_Data:
			testing.fail_now(t, "the job carried its data", loc)
		case Raster_Image, DEM_Data, Decoded_Resource, Sprite_Output:
			testing.fail_now(t, "a decode's result", loc)
		case Job_Result_Failed:
			testing.fail_now(t, error_text(r.error), loc)
		}
		job_result_destroy(&result)
	}
	return output
}

// The two sides of the codec, with a worker's data cache: a job is encoded
// on the map side, decoded on the worker's, and its reply back. Free it with
// `through_codec_destroy`.
Through_Codec :: struct {
	map_:   Map_Codec, // Owned.
	worker: Worker_Codec, // Owned.
	cache:  Data_Cache, // Owned.
}

through_codec_make :: proc() -> Through_Codec {
	registry_ := registry()
	defer support.arc_release(registry_)
	return through_codec_of(registry_)
}

// The codec of `registry_`'s types. Borrows `registry_`.
through_codec_of :: proc(registry_: ^Registry) -> Through_Codec {
	return {
		map_ = map_codec_make(support.arc_clone(registry_)),
		worker = worker_codec_make(support.arc_clone(registry_)),
		cache = data_cache_make(1 << 20),
	}
}

through_codec_destroy :: proc(self: ^Through_Codec) {
	map_codec_destroy(&self.map_)
	worker_codec_destroy(&self.worker)
	data_cache_destroy(&self.cache)
}

// The reply to `request`, which it takes ownership of, encoded on the worker's
// side. Free it with `encoded_destroy`.
through_codec_reply :: proc(
	t: ^testing.T,
	self: ^Through_Codec,
	request: Encoded,
	loc := #caller_location,
) -> Encoded {
	request := request
	defer encoded_destroy(&request)
	id_, body, ok := read_job_id(request.bytes[:])
	if !ok {
		testing.fail_now(t, "a frame without a job id", loc)
	}
	payloads := request.payloads
	request.payloads = nil
	job_, err := worker_codec_decode_job(&self.worker, body, payloads)
	if error, failed := err.?; failed {
		testing.fail_now(t, error, loc)
	}
	sender, reply := support.channel_make(Run_Job_Done, proc(item: ^Run_Job_Done) {job_reply_destroy(&item.reply)})
	defer support.receiver_destroy(&reply)
	run := Job_Run {
		id         = id_,
		job        = job_,
		superseded = support.arc_create(In_Flight_Superseded{}),
	}
	done := support.task_make(sender, proc(sender: ^support.Sender(Run_Job_Done), done: Run_Job_Done) {
		_ = support.sender_send(sender^, done)
	}, proc(sender: ^support.Sender(Run_Job_Done)) {
		support.sender_destroy(sender)
	})
	run_job(run, &self.cache, nil, done)
	sent, received, _ := support.receiver_try_recv(reply)
	if !received {
		testing.fail_now(t, "a reply before returning", loc)
	}
	defer job_reply_destroy(&sent.reply)
	return worker_codec_encode_reply(&self.worker, &sent.reply, &sent.times)
}

// Decodes a reply, which it takes ownership of, on the map side.
through_codec_decode :: proc(
	t: ^testing.T,
	self: ^Through_Codec,
	reply: Encoded,
	loc := #caller_location,
) -> (
	id_: Job_Id,
	result: Job_Result,
) {
	reply := reply
	defer encoded_destroy(&reply)
	body: []u8
	ok: bool
	id_, _, body, ok = read_reply_header(reply.bytes[:])
	if !ok {
		testing.fail_now(t, "a reply without a header", loc)
	}
	payloads := reply.payloads
	reply.payloads = nil
	result = map_codec_decode_result(&self.map_, body, payloads)
	return
}

// Borrows `run`. Free the result with `job_result_destroy`.
through_codec_run :: proc(t: ^testing.T, self: ^Through_Codec, run: ^Job_Run, loc := #caller_location) -> Job_Result {
	id_ := run.id
	request := encode(t, &self.map_, run, loc)
	reply := through_codec_reply(t, self, request, loc)
	replied, result := through_codec_decode(t, self, reply, loc)
	testing.expect_value(t, replied, id_, loc = loc)
	return result
}

run_owned :: proc(t: ^testing.T, codec: ^Through_Codec, run: Job_Run, loc := #caller_location) -> Job_Result {
	run := run
	defer job_run_destroy(&run)
	return through_codec_run(t, codec, &run, loc)
}

// Borrows `run`. Free the frame with `encoded_destroy`.
encode :: proc(t: ^testing.T, map_: ^Map_Codec, run: ^Job_Run, loc := #caller_location) -> Encoded {
	request, err := map_codec_encode_run(map_, run)
	if error, failed := err.?; failed {
		testing.fail_now(t, error, loc)
	}
	return request
}

encode_owned :: proc(t: ^testing.T, map_: ^Map_Codec, run: Job_Run, loc := #caller_location) -> Encoded {
	run := run
	defer job_run_destroy(&run)
	return encode(t, map_, &run, loc)
}

// What of a layout tells it apart: the encodings of its buckets and feature
// index without a codec's context, with every value in full. The caller frees
// both.
comparable :: proc(result: ^Layout_Result) -> [2][]u8 {
	return {encode_buckets(result), query_feature_index_encode_grid(result.feature_index)[:]}
}

expect_as_direct :: proc(
	t: ^testing.T,
	style_: ^Source_Style,
	data: ^Tile_Tile_Data,
	result: ^Layout_Result,
	loc := #caller_location,
) {
	direct := lay_out(t, style_, data, nil, loc)
	defer layout_output_destroy(&direct)
	left := comparable(&direct.result)
	defer for encoding in left {
		delete(encoding, context.allocator)
	}
	right := comparable(result)
	defer for encoding in right {
		delete(encoding, context.allocator)
	}
	testing.expect(t, slice.equal(left[0], right[0]), "the buckets differ", loc = loc)
	testing.expect(t, slice.equal(left[1], right[1]), "the feature indexes differ", loc = loc)
}

// Lays the tile out with `layers_` and `data` through the codec, then directly
// (in that order: decoding MLT data frees its bytes, and a tile sends its data
// before anything decodes it), checks that both layouts are the same, and
// returns the one that crossed. Free it with `layout_result_destroy`.
cross :: proc(
	t: ^testing.T,
	layers_: []^Erased_Evaluated_Layer,
	data: ^Tile_Tile_Data,
	loc := #caller_location,
) -> Layout_Result {
	registry_ := registry()
	defer support.arc_release(registry_)
	return cross_of(t, registry_, layers_, data, loc)
}

// `cross`, through the codec of `registry_`'s types. Borrows all it is given.
cross_of :: proc(
	t: ^testing.T,
	registry_: ^Registry,
	layers_: []^Erased_Evaluated_Layer,
	data: ^Tile_Tile_Data,
	loc := #caller_location,
) -> Layout_Result {
	codec := through_codec_of(registry_)
	defer through_codec_destroy(&codec)
	style_ := style(layers_)
	defer support.arc_release(style_)
	output := lay_out(t, style_, data, &codec, loc)
	defer dependencies_destroy(&output.deps)
	result := output.result
	testing.expect_value(t, layout_buckets_len(&result.layer_render_data), len(layers_), loc = loc)
	expect_as_direct(t, style_, data, &result, loc)
	// The tile attaches its own data.
	testing.expect(t, query_feature_index_data(result.feature_index) == nil, loc = loc)
	return result
}

cross_all :: proc(t: ^testing.T, jsons: []string, data: ^Tile_Tile_Data, loc := #caller_location) {
	layers_ := layers(t, jsons, loc)
	defer layers_destroy(&layers_)
	result := cross(t, layers_, data, loc)
	layout_result_destroy(&result)
}

FILL :: `{"id": "water", "type": "fill", "source": "s", "source-layer": "water",
    "paint": {"fill-color": ["case", ["has", "class"], "red", "rgba(0, 0, 255, 0.678)"], "fill-opacity": 0.5}}`
LEGACY_FILL :: `{"id": "water-legacy", "type": "fill", "source": "s", "source-layer": "water",
    "paint": {"fill-color": {"property": "class", "type": "categorical", "stops": [["ocean", "red"]]}}}`
LINE :: `{"id": "coast", "type": "line", "source": "s", "source-layer": "water",
    "layout": {"line-join": "round"},
    "paint": {"line-width": ["interpolate", ["linear"], ["zoom"], 0, ["get", "w"], 4, 2], "line-color": "red"}}`
LABELS :: `{"id": "labels", "type": "symbol", "source": "s", "source-layer": "admin",
    "layout": {"symbol-placement": "line", "text-field": ["to-string", ["get", "admin_level"]],
        "text-font": ["Open Sans Regular"], "text-size": ["interpolate", ["linear"], ["zoom"], 0, 10, 10, 20],
        "icon-image": "interstate_1", "icon-allow-overlap": true, "text-allow-overlap": true},
    "paint": {"text-color": ["case", ["==", ["get", "maritime"], 1], "blue", "black"]}}`
LABELS_HALO :: `{"id": "labels-halo", "type": "symbol", "source": "s", "source-layer": "admin",
    "layout": {"symbol-placement": "line", "text-field": ["to-string", ["get", "admin_level"]],
        "text-font": ["Open Sans Regular"], "text-size": ["interpolate", ["linear"], ["zoom"], 0, 10, 10, 20],
        "icon-image": "interstate_1", "icon-allow-overlap": true, "text-allow-overlap": true},
    "paint": {"text-halo-color": ["case", ["==", ["get", "disputed"], 1], "red", "white"], "text-halo-width": 1}}`
CIRCLE :: `{"id": "circles", "type": "circle", "source": "s", "source-layer": "admin",
    "paint": {"circle-radius": ["interpolate", ["linear"], ["zoom"], 0, ["get", "admin_level"], 10, 4],
        "circle-color": ["case", ["==", ["get", "maritime"], 1], "blue", "red"], "circle-stroke-width": 1}}`
HEATMAP :: `{"id": "heat", "type": "heatmap", "source": "s", "source-layer": "admin",
    "paint": {"heatmap-weight": ["get", "admin_level"], "heatmap-radius": 10}}`
EXTRUSION :: `{"id": "extrusion", "type": "fill-extrusion", "source": "s", "source-layer": "water",
    "paint": {"fill-extrusion-height": ["case", ["has", "class"], 10, 20], "fill-extrusion-color": "red"}}`
// The pattern variants: a constant pattern, a zoom function of patterns
// (a legacy function, whose literal images must stay runtime constant)
// and a data-driven one, which has the cross-faded binders' vertices. They
// all use one image: the atlas packs a layout's images in the order of a
// `HashMap`, which differs between two workers, so with two images their
// positions (and the binders' vertices) could differ between the worker
// behind the codec and the one reached directly.
FILL_PATTERN :: `{"id": "fill-pattern", "type": "fill", "source": "s", "source-layer": "water",
    "paint": {"fill-pattern": "grass_pattern"}}`
LINE_PATTERN :: `{"id": "line-pattern", "type": "line", "source": "s", "source-layer": "admin",
    "paint": {"line-width": 4, "line-pattern": {"stops": [[0, "grass_pattern"]], "type": "interval"}}}`
EXTRUSION_PATTERN :: `{"id": "extrusion-pattern", "type": "fill-extrusion", "source": "s",
    "source-layer": "water", "paint": {"fill-extrusion-height": 10,
        "fill-extrusion-pattern": ["coalesce", ["get", "pattern"], "grass_pattern"]}}`

// A job behind the codec lays the tile out as one run directly, for a layer
// of every type that takes geometry tiles (each type of the style
// specification whose layers do must have a layer here, and its buckets a
// wire form), and the layout comes back with the map side's own layer
// properties.
@(test)
worker__worker_codec__tests__every_geometry_layer_type_crosses :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The layer types of the style specification (v8.json).
	types := [?]string {
		"fill",
		"line",
		"symbol",
		"circle",
		"heatmap",
		"fill-extrusion",
		"raster",
		"hillshade",
		"color-relief",
		"background",
	}
	Layers_Of_Type :: struct {
		type:  string,
		jsons: []string,
	}
	layers_of_type := [?]Layers_Of_Type {
		{"fill", {FILL, LEGACY_FILL}},
		{"line", {LINE}},
		{"symbol", {LABELS}},
		{"circle", {CIRCLE}},
		{"heatmap", {HEATMAP}},
		{"fill-extrusion", {EXTRUSION}},
	}
	for kind in types {
		json_ := strings.concatenate(
			{`{"id": "l", "type": "`, kind, `", "source": "s", "source-layer": "sl"}`},
			context.temp_allocator,
		)
		layer_ := convert(t, json_)
		defer mln_style.layer_destroy(&layer_)
		takes_geometry_tiles := mln_style.layer_info(&layer_).source == .Geometry
		has_layers := false
		for of_type in layers_of_type {
			has_layers = has_layers || of_type.type == kind
		}
		testing.expectf(
			t,
			takes_geometry_tiles == has_layers,
			"%s layers need a test layer here, and their buckets a wire form",
			kind,
		)
	}

	layers_ := make([dynamic]^Erased_Evaluated_Layer)
	defer {
		list := layers_[:]
		layers_destroy(&list)
	}
	for of_type in layers_of_type {
		for json_ in of_type.jsons {
			append(&layers_, layer(t, json_, 0.0))
		}
	}
	data := tile_data(t)
	defer tile_tile_data_destroy(&data)
	result := cross(t, layers_[:], &data)
	defer layout_result_destroy(&result)
	for &laid in result.layer_render_data.laid {
		layer_id := laid.id
		render_data := layout_buckets_layer_bucket(&result.layer_render_data, &laid)
		sent: ^Erased_Evaluated_Layer
		for layer_ in layers_ {
			if mln_style.erased_layer_style_base(erased_evaluated_layer_style(layer_)).id == layer_id {
				sent = layer_
				break
			}
		}
		testing.expect(t, sent != nil, layer_id)
		testing.expect(t, render_data.layer == sent, layer_id)
		// A bucket read from a worker is new to the side that reads it.
		testing.expect(t, erased_bucket_needs_upload(render_data.bucket), layer_id)
	}
}

// Symbol layers cross too: the first job answers what it needs, the
// second carries the positions it resolved to, and the symbol buckets come
// back.
@(test)
worker__worker_codec__tests__symbol_layouts_cross_with_their_glyphs_and_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	codec := through_codec_make()
	defer through_codec_destroy(&codec)
	style_ := style_of(t, {LABELS, LABELS_HALO})
	defer support.arc_release(style_)
	data := tile_data(t)
	defer tile_tile_data_destroy(&data)
	first := run_owned(t, &codec, job(style_, full(&data), resolved_default()))
	defer job_result_destroy(&first)
	needs, needs_deps := &first.(Dependencies)
	if !testing.expect(t, needs_deps, "expected the dependencies") {
		return
	}
	testing.expect(t, mln_style.sorted_map_len(&needs.glyphs.glyphs) != 0)
	testing.expect(t, len(needs.images) == 1 && "interstate_1" in needs.images)

	resolved := answer(t, needs)
	testing.expect(t, mln_style.sorted_map_len(&resolved.glyphs.glyphs) != 0 && "interstate_1" in resolved.icons)
	second := run_owned(t, &codec, job(style_, key(1), resolved))
	defer job_result_destroy(&second)
	output, laid := &second.(Layout_Output)
	if !testing.expect(t, laid, "expected the layout") {
		return
	}
	testing.expect(t, len(output.deps.images) == 1 && "interstate_1" in output.deps.images)
	testing.expect_value(t, layout_buckets_len(&output.result.layer_render_data), 2)
}

// A text color in a format section overrides the paint property, which
// the symbol layer turns into a `Format_Section_Override` expression when it
// transitions: it crosses with the layer's properties and back with the
// binders.
@(test)
worker__worker_codec__tests__format_section_overrides_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_ := convert(
		t,
		`{"id": "formatted", "type": "symbol", "source": "s", "source-layer": "admin",
        "layout": {"symbol-placement": "line", "text-font": ["Open Sans Regular"], "text-allow-overlap": true,
            "text-field": ["format", ["to-string", ["get", "admin_level"]], {"text-color": "red"}]},
        "paint": {"text-color": "blue"}}`,
	)
	defer mln_style.layer_destroy(&layer_)
	render_layer_ := render_layer(layer_.style)
	defer render_layer_destroy(render_layer_)
	parameters := mln_style.Transition_Parameters {
		now        = nil,
		transition = {},
	}
	defer mln_style.transition_parameters_destroy(&parameters)
	render_layer_transition(render_layer_, &parameters)
	evaluate(render_layer_, 0.0)
	evaluated := evaluated_properties(render_layer_)
	defer erased_evaluated_layer_release(evaluated)
	data := tile_data(t)
	defer tile_tile_data_destroy(&data)
	result := cross(t, {evaluated}, &data)
	layout_result_destroy(&result)
}

when FEATURE_MLT {
	// MLT tile data crosses as its bytes too.
	@(test)
	worker__worker_codec__tests__mlt_tiles_cross :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The MLT decoder is the thread's.
		defer support.run_thread_destructors()
		bytes_ := fixture(t, "test/fixtures/map/issue12432/0-0-0.mlt")
		data := Tile_Tile_Data(mlt_tile_create(mln_wire.shared_bytes_create(bytes_)))
		defer tile_tile_data_destroy(&data)
		cross_all(t, {FILL, LINE}, &data)
	}
}

// Pattern layers cross with their images: the worker's image request
// reaches the tile, and the layout comes back as a job run directly makes
// it.
@(test)
worker__worker_codec__tests__pattern_layouts_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := tile_data(t)
	defer tile_tile_data_destroy(&data)
	cross_all(t, {FILL_PATTERN, LINE_PATTERN, EXTRUSION_PATTERN}, &data)
}

// GeoJSON tiles cross as their features: each geometry type, properties
// and identifiers come out as they went in, and the layout is the one a
// job run directly makes.
@(test)
worker__worker_codec__tests__geojson_tiles_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	Geometry :: geo_types.Geometry(i16)
	p :: proc(x, y: i16) -> geo_types.Point(i16) {
		return geo_types.point_make(x, y)
	}
	line :: proc(coords: [][2]i16) -> geo_types.Line_String(i16) {
		return geo_types.line_string_from_iter(coords)
	}
	square :: proc(x, y, size: i16) -> geo_types.Line_String(i16) {
		return line({{x, y}, {x + size, y}, {x + size, y + size}, {x, y + size}, {x, y}})
	}
	polygon :: proc(
		exterior: geo_types.Line_String(i16),
		interiors: ..geo_types.Line_String(i16),
	) -> geo_types.Polygon(i16) {
		return geo_types.polygon_make(exterior, slice.clone_to_dynamic(interiors))
	}
	feature :: proc(geometry: Maybe(Geometry), id_: mln_style.Identifier, class: string) -> Geo_Json_Feature {
		properties := mln_style.sorted_map_make(string, mln_style.Feature_Value, proc(key: ^string) {
			delete(key^)
		}, proc(value: ^mln_style.Feature_Value) {
			mln_style.feature_value_destroy(value)
		})
		mln_style.sorted_map_insert(&properties, strings.clone("class"), strings.clone(class))
		mln_style.sorted_map_insert(&properties, strings.clone("admin_level"), u64(2))
		nested := slice.clone_to_dynamic([]mln_style.Feature_Value{f64(0.5), mln_style.Feature_Value_Null{}})
		mln_style.sorted_map_insert(&properties, strings.clone("nested"), nested)
		return {
			geometry = geometry,
			properties = mln_style.shared_property_map_create(properties),
			id = id_,
			destroy_p = mln_style.shared_property_map_release,
		}
	}
	list := []Geo_Json_Feature {
		feature(nil, mln_style.Identifier_Null{}, "empty"),
		feature(Geometry(p(100, 100)), u64(1), "point"),
		feature(
			Geometry(
				geo_types.Multi_Point(i16){slice.clone_to_dynamic([]geo_types.Point(i16){p(200, 200), p(300, 300)})},
			),
			i64(-2),
			"points",
		),
		feature(Geometry(line({{0, 0}, {4096, 4096}})), f64(3.5), "line"),
		feature(
			Geometry(
				geo_types.Multi_Line_String(i16) {
					slice.clone_to_dynamic(
						[]geo_types.Line_String(i16){line({{0, 4096}, {4096, 0}}), line({{0, 2048}, {4096, 2048}})},
					),
				},
			),
			strings.clone("four"),
			"lines",
		),
		feature(Geometry(polygon(square(500, 500, 1000), square(700, 700, 200))), u64(5), "polygon"),
		feature(
			Geometry(
				geo_types.Multi_Polygon(i16) {
					slice.clone_to_dynamic(
						[]geo_types.Polygon(i16){polygon(square(2000, 2000, 500)), polygon(square(3000, 3000, 500))},
					),
				},
			),
			u64(6),
			"polygons",
		),
		feature(
			Geometry(
				geo_types.Geometry_Collection(i16) {
					slice.clone_to_dynamic([]Geometry{p(50, 50), line({{1, 1}, {9, 9}})}),
				},
			),
			u64(7),
			"collection",
		),
	}

	// Outside a codec, the features are written in full.
	features := shared_geo_json_features_create(slice.clone_to_dynamic(list))
	data := Tile_Tile_Data(features)
	defer tile_tile_data_destroy(&data)
	// What `data` reads as once it was written.
	w := mln_wire.writer_make()
	tile_tile_data_write(&data, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expectf(t, write_err == nil, "%v", write_err)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, read_ok := tile_tile_data_read(Tile_Tile_Data, &r)
	defer tile_tile_data_destroy(&read)
	decoded, is_features := read.(^Shared_Geo_Json_Features)
	if !testing.expect(t, read_ok && len(r.bytes) == 0 && is_features, "not features") {
		return
	}
	if testing.expect_value(t, len(decoded.geo_json_features), len(features.geo_json_features)) {
		for &left, i in decoded.geo_json_features {
			testing.expectf(
				t,
				mln_style.feature_equal(&left, &features.geo_json_features[i], mln_style.shared_property_map_equal),
				"feature %d differs",
				i,
			)
		}
	}

	// A GeoJSON tile's one layer is every source layer.
	cross_all(t, {FILL, LINE, CIRCLE}, &data)
}

// A `within` filter takes a tile's coordinates to lng/lat through the
// world of the map, which crosses to the worker by its projection's name:
// in the identity, the point three quarters across tile 0/0/0 and a
// quarter down is at 45 E, 45 N, inside the square around it, where Web
// Mercator's formulas put it at 90 E, 66.5 N, outside.
@(test)
worker__worker_codec__tests__filters_cross_in_the_world_of_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	point := Geo_Json_Feature {
		geometry   = geo_types.Geometry(i16)(geo_types.point_make(i16(6144), i16(2048))),
		properties = mln_style.shared_property_map_create({}),
		id         = mln_style.Identifier_Null{},
		destroy_p  = mln_style.shared_property_map_release,
	}
	data := Tile_Tile_Data(shared_geo_json_features_create(slice.clone_to_dynamic([]Geo_Json_Feature{point})))
	defer tile_tile_data_destroy(&data)
	within := layers(
		t,
		{
			`{"id": "within", "type": "circle", "source": "s", "filter": ["within",
        {"type": "Polygon", "coordinates": [[[44, 44], [46, 44], [46, 46], [44, 46], [44, 44]]]}]}`,
		},
	)
	defer layers_destroy(&within)
	registry_ := registry()
	defer support.arc_release(registry_)
	projection := mln_style.style_registry_projection(registry_.style, "identity")
	if !testing.expect(t, projection != nil, "the identity") {
		return
	}
	world := mln_style.map_projection_world(projection)
	identity := mln_style.world_mapping_clone(&world)

	style_ := style_in(within, identity)
	defer support.arc_release(style_)
	codec := through_codec_make()
	defer through_codec_destroy(&codec)
	output := lay_out(t, style_, &data, &codec)
	defer layout_output_destroy(&output)
	testing.expect_value(t, layout_buckets_len(&output.result.layer_render_data), 1)
	expect_as_direct(t, style_, &data, &output.result)

	mercator_style := style_in(within, {})
	defer support.arc_release(mercator_style)
	in_mercator := lay_out(t, mercator_style, &data, &codec)
	defer layout_output_destroy(&in_mercator)
	testing.expect_value(t, layout_buckets_len(&in_mercator.result.layer_render_data), 0)
}

// A fill layer whose color the tile's render layer is transitioning from
// data-driven to constant: the job gets the properties as the render layer
// evaluated them, mid-transition, and the layout's render data has them
// back.
@(test)
worker__worker_codec__tests__properties_cross_while_a_paint_property_transitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	constant_json, _ := strings.replace_all(
		FILL,
		`["case", ["has", "class"], "red", "rgba(0, 0, 255, 0.678)"]`,
		`"red"`,
		context.temp_allocator,
	)
	fill := convert(t, FILL)
	defer mln_style.layer_destroy(&fill)
	render_layer_ := render_layer(fill.style)
	defer render_layer_destroy(render_layer_)
	start := start_time()
	evaluate_at :: proc(render_layer_: ^Render_Layer, now: time.Tick) {
		parameters := mln_style.property_evaluation_parameters_with_zoom_history(
			mln_style.ZOOM_HISTORY_DEFAULT,
			now,
			0,
		)
		defer mln_style.property_evaluation_parameters_destroy(&parameters)
		render_layer_evaluate(render_layer_, &parameters)
	}
	begins := mln_style.Transition_Parameters {
		now        = start,
		transition = {},
	}
	defer mln_style.transition_parameters_destroy(&begins)
	render_layer_transition(render_layer_, &begins)
	evaluate_at(render_layer_, start)
	transition := mln_style.Property_Transition {
		duration = 300 * time.Millisecond,
		delay    = nil,
	}
	changes := mln_style.Transition_Parameters {
		now        = start,
		transition = transition,
	}
	defer mln_style.transition_parameters_destroy(&changes)
	constant := convert(t, constant_json)
	defer mln_style.layer_destroy(&constant)
	render_layer_restyle(render_layer_, &changes, constant.style)
	evaluate_at(render_layer_, time.tick_add(start, 100 * time.Millisecond))
	transitioning := evaluated_properties(render_layer_)
	defer erased_evaluated_layer_release(transitioning)
	recovered := evaluated_layer_recover(mln_style.Fill, transitioning)
	defer support.arc_release(recovered)
	if !testing.expect(t, recovered != nil) {
		return
	}
	testing.expect(t, !mln_style.evaluated_is_constant(&recovered.paint.fill_color))

	codec := through_codec_make()
	defer through_codec_destroy(&codec)
	style_ := style({transitioning})
	defer support.arc_release(style_)
	data := tile_data(t)
	defer tile_tile_data_destroy(&data)
	result := run_owned(t, &codec, job(style_, full(&data), resolved_default()))
	defer job_result_destroy(&result)
	output, laid := &result.(Layout_Output)
	if !testing.expect(t, laid, "not a layout") {
		return
	}
	water, has_water := layout_buckets_get(&output.result.layer_render_data, "water")
	testing.expect(t, has_water && water.layer == transitioning)
}

// A layout's render data has the layers of its job, not of a job sent
// since.
@(test)
worker__worker_codec__tests__layouts_have_the_layers_they_answer :: proc(t: ^testing.T) {
	testkit.begin(t)
	sent := style_of(t, {FILL, LINE})
	defer support.arc_release(sent)
	newer := style_of(t, {FILL, LINE})
	data := tile_data(t)
	defer tile_tile_data_destroy(&data)

	codec := through_codec_make()
	defer through_codec_destroy(&codec)
	request := encode_owned(t, &codec.map_, job(sent, full(&data), resolved_default()))
	reply := through_codec_reply(t, &codec, request)
	unanswered := encode_owned(t, &codec.map_, job(newer, full(&data), resolved_default()))
	encoded_destroy(&unanswered)
	support.arc_release(newer)

	_, result := through_codec_decode(t, &codec, reply)
	defer job_result_destroy(&result)
	output, laid := &result.(Layout_Output)
	if !testing.expect(t, laid, "not a layout") {
		return
	}
	for &laid in output.result.layer_render_data.laid {
		layer_id := laid.id
		render_data := layout_buckets_layer_bucket(&output.result.layer_render_data, &laid)
		testing.expect(t, slice.contains(sent.layers[:], render_data.layer), layer_id)
	}
}

// The bytes of a frame and its payloads.
frame_len :: proc(frame: ^Encoded) -> int {
	total := len(frame.bytes)
	for &payload in frame.payloads {
		total += mln_wire.payload_len(&payload)
	}
	return total
}

// The keys of each table that a job's frame tells the worker to forget, in
// the order of `tables_all`. Takes ownership of `request`; the caller frees the
// lists (`forgotten_destroy`).
forgotten :: proc(t: ^testing.T, request: Encoded, loc := #caller_location) -> [dynamic][dynamic]u64 {
	request := request
	defer encoded_destroy(&request)
	_, body, ok := read_job_id(request.bytes[:])
	if !ok {
		testing.fail_now(t, "a frame without a job id", loc)
	}
	keys, _, err := take([dynamic][dynamic]u64, body)
	if error, failed := err.?; failed {
		testing.fail_now(t, error, loc)
	}
	return keys
}

forgotten_destroy :: proc(tables: ^[dynamic][dynamic]u64) {
	for keys in tables {
		delete(keys)
	}
	delete(tables^)
	tables^ = nil
}

// A source's style travels once per worker instance, then by key; a new
// version of it brings only the layers it changed, and the instance
// forgets each value when it is gone on the map side.
@(test)
worker__worker_codec__tests__styles_and_layers_are_defined_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_codec_make(registry())
	defer map_codec_destroy(&map_)
	data := Data_Input(key(1))
	layers_ := layers(t, {FILL, LINE})
	defer layers_destroy(&layers_)
	first_style := style(layers_)
	defer support.arc_release(first_style)
	sent_bytes :: proc(t: ^testing.T, map_: ^Map_Codec, run: Job_Run) -> int {
		request := encode_owned(t, map_, run)
		defer encoded_destroy(&request)
		return len(request.bytes)
	}
	first := sent_bytes(t, &map_, job(first_style, data_input(&data), resolved_default()))
	second := sent_bytes(t, &map_, job(first_style, data_input(&data), resolved_default()))
	testing.expectf(t, second * 5 < first, "%d bytes, then %d", first, second)

	// Evaluated again (another zoom), the line layer's properties travel
	// again, but not the layer or its expressions, and the fill layer by key.
	line_style := erased_evaluated_layer_shared_style(layers_[1])
	line := render_layer(line_style)
	mln_style.erased_layer_style_release(line_style)
	evaluate(line, 1.0)
	line_again := evaluated_properties(line)
	again := style({layers_[0], line_again})
	defer support.arc_release(again)
	erased_evaluated_layer_release(line_again)
	render_layer_destroy(line)
	third := sent_bytes(t, &map_, job(again, data_input(&data), resolved_default()))
	testing.expect(t, third < first / 2 && third > second)

	// Once nothing holds the line layer, the instance forgets it, its
	// expression, its properties as evaluated twice, both styles, and the
	// last job's set of images (each job here has its own).
	support.arc_release(first_style)
	support.arc_release(again)
	first_style, again = nil, nil
	fill_only := style(layers_[:1])
	defer support.arc_release(fill_only)
	layers_destroy(&layers_)
	forget := forgotten(t, encode_owned(t, &map_, job(fill_only, data_input(&data), resolved_default())))
	defer forgotten_destroy(&forget)
	counts := make([dynamic]int, context.temp_allocator)
	for keys in forget {
		append(&counts, len(keys))
	}
	// Source styles, sets of images, layers, evaluated layers, expressions,
	// ancestors, layer resources.
	testing.expectf(t, slice.equal(counts[:], []int{2, 1, 1, 2, 1, 0, 0}), "%v", counts)
}

// Free it with `data_input_destroy`.
data_input :: proc(data: ^Data_Input) -> Data_Input {
	switch &input in data {
	case Data_Key:
		return input
	case Data_Input_Full:
		copied := Data_Input_Full {
			key = input.key,
		}
		if inner, ok := &input.data.?; ok {
			copied.data = tile_tile_data_clone(inner)
		}
		return copied
	}
	return {}
}

// A job's answer crosses as positions: no glyph bitmaps or image pixels, so
// a CJK tile's resume stays small.
@(test)
worker__worker_codec__tests__answers_cross_without_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_codec_make(registry())
	defer map_codec_destroy(&map_)
	ids: [256]Glyph_ID
	for &id, code in ids {
		id.code = u16(code)
	}
	font_stack := slice.clone_to_dynamic([]string{"Open Sans Regular"}, context.temp_allocator)
	dependencies := dependencies_default()
	defer dependencies_destroy(&dependencies)
	glyph_dependencies_record_pbf_glyphs(&dependencies.glyphs, &font_stack, 0, ids[:])
	dependencies.images[strings.clone("interstate_1")] = image_request(.Icon)
	style_ := style_of(t, {LABELS})
	defer support.arc_release(style_)
	empty := encode_owned(t, &map_, job(style_, key(1), resolved_default()))
	defer encoded_destroy(&empty)
	resumed := encode_owned(t, &map_, job(style_, key(1), answer(t, &dependencies)))
	defer encoded_destroy(&resumed)
	// Positions and metrics: tens of bytes a glyph, where its bitmap is
	// hundreds.
	extra := frame_len(&resumed) - frame_len(&empty)
	testing.expectf(t, extra < 256 * 40, "%d bytes", extra)
}

// Evaluated values without a wire form.
Unknown :: struct {
	using arc:              support.Arc,
	erased_evaluated_layer: Erased_Evaluated_Layer,
	style:                  ^mln_style.Erased_Layer_Style, // Strong.
	layer_type:             ^Erased_Layer_Type, // Strong.
}

@(rodata)
unknown_vtable := Erased_Evaluated_Layer_VTable {
	entry                               = unknown_entry,
	style                               = unknown_style,
	shared_style                        = unknown_shared_style,
	constants_mask                      = unknown_constants_mask,
	evaluated_dependencies              = unknown_evaluated_dependencies,
	collect_evaluated_global_state_refs = unknown_collect_evaluated_global_state_refs,
	write                               = unknown_write,
}

unknown_destroy :: proc(self: ^Unknown) {
	mln_style.erased_layer_style_release(self.style)
	erased_layer_type_release(self.layer_type)
}

unknown_entry :: proc(self: ^Erased_Evaluated_Layer) -> ^Erased_Layer_Type {
	return container_of(self, Unknown, "erased_evaluated_layer").layer_type
}

unknown_style :: proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
	return container_of(self, Unknown, "erased_evaluated_layer").style
}

unknown_shared_style :: proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
	return mln_style.erased_layer_style_retain(unknown_style(self))
}

unknown_constants_mask :: proc(_: ^Erased_Evaluated_Layer) -> u64 {
	return 0
}

unknown_evaluated_dependencies :: proc(_: ^Erased_Evaluated_Layer) -> mln_style.Dependencies {
	return {}
}

unknown_collect_evaluated_global_state_refs :: proc(_: ^Erased_Evaluated_Layer, _: ^mln_style.Sorted_Set(string)) {}

unknown_write :: proc(_: ^Erased_Evaluated_Layer, w: ^mln_wire.Writer) {
	allocator := w.allocator if w.allocator.procedure != nil else context.allocator
	mln_wire.writer_fail(w, strings.clone("no wire form", allocator))
}

// A job that can't be encoded defines nothing: a layer that was new in it
// is still defined with the next job.
@(test)
worker__worker_codec__tests__failed_jobs_define_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_codec_make(registry())
	defer map_codec_destroy(&map_)
	fill := layer(t, FILL, 0.0)
	defer erased_evaluated_layer_release(fill)
	line := layer(t, LINE, 0.0)
	defer erased_evaluated_layer_release(line)
	unknown := support.arc_create(
		Unknown {
			style = erased_evaluated_layer_shared_style(line),
			layer_type = layer_type_entry(&test_line_features_type),
		},
		unknown_destroy,
	)
	defer support.arc_release(unknown)
	unknown.erased_evaluated_layer = {&unknown.arc, &unknown_vtable}
	failed := style({fill, &unknown.erased_evaluated_layer})
	defer support.arc_release(failed)
	failed_run := job(failed, key(1), resolved_default())
	defer job_run_destroy(&failed_run)
	refused, encode_err := map_codec_encode_run(&map_, &failed_run)
	defer encoded_destroy(&refused)
	testing.expect(t, encode_err != nil)

	// Decoded without the failed job, the next one defines the layer.
	fill_only := style({fill})
	defer support.arc_release(fill_only)
	request := encode_owned(t, &map_, job(fill_only, key(1), resolved_default()))
	defer encoded_destroy(&request)
	_, body, has_id := read_job_id(request.bytes[:])
	if !testing.expect(t, has_id) {
		return
	}
	worker := worker_codec_make(registry())
	defer worker_codec_destroy(&worker)
	payloads := request.payloads
	request.payloads = nil
	decoded, decode_err := worker_codec_decode_job(&worker, body, payloads)
	defer job_destroy(&decoded)
	testing.expectf(t, decode_err == nil, "%v", decode_err)
	layout_job, is_layout := &decoded.(Layout_Job)
	if !testing.expect(t, decode_err == nil && is_layout, "not a layout job") {
		return
	}
	base := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layout_job.style.layers[0]))
	testing.expect_value(t, base.id, "water")
}

// A worker whose registry lacks a layer type that a job names fails that
// job's decoding.
@(test)
worker__worker_codec__tests__a_missing_layer_type_fails_its_job :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_codec_make(registry())
	defer map_codec_destroy(&map_)
	style_ := style_of(t, {FILL})
	defer support.arc_release(style_)
	request := encode_owned(t, &map_, job(style_, key(1), resolved_default()))
	defer encoded_destroy(&request)
	_, body, has_id := read_job_id(request.bytes[:])
	if !testing.expect(t, has_id) {
		return
	}

	builder := registry_builder_make()
	functions_err := mln_style.register_builtin_functions(&builder.functions)
	testing.expectf(t, functions_err == nil, "%v", functions_err)
	type_err := registry_builder_add_layer_type(&builder, &test_line_features_type)
	testing.expectf(t, type_err == nil, "%v", type_err)
	worker := worker_codec_make(registry_builder_build(builder))
	defer worker_codec_destroy(&worker)
	payloads := request.payloads
	request.payloads = nil
	decoded, err := worker_codec_decode_job(&worker, body, payloads)
	defer job_destroy(&decoded)
	error, failed := err.?
	if !testing.expect(t, failed, "decoded a fill layer without its type") {
		return
	}
	testing.expect(t, strings.contains(error, "unknown layer type"), error)
}

// The replies a host sent.
Reply_Log :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	replies:   [dynamic]Encoded, // guarded by mutex. Owned.
}

// Returns a strong reference.
reply_log_create :: proc() -> ^Reply_Log {
	return support.arc_create(Reply_Log{replies = make([dynamic]Encoded)}, proc(self: ^Reply_Log) {
		support.destroy_list(&self.replies, encoded_destroy)
	})
}

// The `Replies` of a host, which push to `log_`: a strong reference.
reply_log_sink :: proc(log_: ^Reply_Log) -> Replies {
	return support.arc_closure_create(support.arc_clone(log_), proc(env: rawptr, reply: Encoded) {
		sink := (^^Reply_Log)(env)^
		sync.guard(&sink.mutex)
		append(&sink.replies, reply)
	}, proc(env: ^^Reply_Log) {
		support.arc_release(env^)
	})
}

// The caller owns the reply.
reply_log_pop :: proc(self: ^Reply_Log) -> (reply: Encoded, ok: bool) {
	sync.guard(&self.mutex)
	return pop_safe(&self.replies)
}

// A host that can't decode a job's body replies `Job_Result_Failed` with the
// job's id, which the map side reads before the body.
@(test)
worker__worker_codec__tests__an_undecodable_body_fails_its_job :: proc(t: ^testing.T) {
	testkit.begin(t)
	replies := reply_log_create()
	defer support.arc_release(replies)
	host := tile_worker_host_make(registry(), reply_log_sink(replies))
	defer tile_worker_host_destroy(&host)
	request := make([dynamic]u8)
	id_ := id(4)
	write_job_header(&request, &id_)
	for _ in 0 ..< 16 {
		append(&request, 0xff)
	}
	tile_worker_host_handle(&host, encoded_from_dynamic(request))

	reply, replied := reply_log_pop(replies)
	if !testing.expect(t, replied, "a reply") {
		return
	}
	codec := through_codec_make()
	defer through_codec_destroy(&codec)
	job_, result := through_codec_decode(t, &codec, reply)
	defer job_result_destroy(&result)
	failed, is_failed := &result.(Job_Result_Failed)
	if !testing.expect(t, is_failed, "not a failure") {
		return
	}
	testing.expect_value(t, job_, id(4))
	text := error_text(failed.error)
	testing.expect(t, strings.contains(text, "a tile worker request"), text)

	// A frame without a job id can't be answered: the host replies with
	// nothing, which the map side takes as the instance lost.
	tile_worker_host_handle(&host, encoded_from_dynamic(slice.clone_to_dynamic([]u8{1, 2})))
	empty, sent := reply_log_pop(replies)
	defer encoded_destroy(&empty)
	nothing: Encoded
	testing.expect(t, sent && encoded_equal(&empty, &nothing))
}

// A worker keeps the data of its jobs up to its budget, least recently
// used first out, and a job that names data it no longer has answers
// `Job_Result_Needs_Data`.
@(test)
worker__worker_codec__tests__evicted_data_needs_sending_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := tile_data(t)
	defer tile_tile_data_destroy(&data)
	size := 0
	if tile, ok := data.(^Mvt_Tile); ok {
		size = len(tile.bytes.bytes)
	}
	style_ := style_of(t, {FILL})
	defer support.arc_release(style_)
	full_load :: proc(data: ^Tile_Tile_Data, load: u64) -> Data_Input {
		return Data_Input_Full{key = key(load), data = tile_tile_data_clone(data)}
	}
	// What a host's job with some data answers.
	Answer :: enum {
		Laid,
		Needs_Data,
		Other,
	}
	Hosted :: struct {
		map_:    Map_Codec, // Owned.
		host:    Tile_Worker_Host, // Owned.
		replies: ^Reply_Log, // Borrowed.
		style:   ^Source_Style, // Borrowed.
	}
	run :: proc(t: ^testing.T, self: ^Hosted, data: Data_Input) -> Answer {
		tile_worker_host_handle(&self.host, encode_owned(t, &self.map_, job(self.style, data, resolved_default())))
		reply, replied := reply_log_pop(self.replies)
		if !replied {
			testing.fail_now(t, "a reply")
		}
		defer encoded_destroy(&reply)
		_, _, body, ok := read_reply_header(reply.bytes[:])
		if !ok {
			testing.fail_now(t, "a reply without a header")
		}
		payloads := reply.payloads
		reply.payloads = nil
		result := map_codec_decode_result(&self.map_, body, payloads)
		defer job_result_destroy(&result)
		answered := Answer.Other
		#partial switch _ in result {
		case Layout_Output:
			answered = .Laid
		case Job_Result_Needs_Data:
			answered = .Needs_Data
		case:
		}
		return answered
	}
	Case :: struct {
		budget:        int,
		first_evicted: bool,
	}
	for c in ([?]Case{{0, true}, {size * 3 / 2, true}, {size * 2, false}}) {
		replies := reply_log_create()
		defer support.arc_release(replies)
		hosted := Hosted {
			map_    = map_codec_make(registry()),
			host    = tile_worker_host_with_cache_bytes(registry(), c.budget, reply_log_sink(replies)),
			replies = replies,
			style   = style_,
		}
		defer map_codec_destroy(&hosted.map_)
		defer tile_worker_host_destroy(&hosted.host)
		testing.expect_value(t, run(t, &hosted, full_load(&data, 1)), Answer.Laid)
		// Even a tile larger than the budget can resume from its cached data.
		testing.expect_value(t, run(t, &hosted, key(1)), Answer.Laid)
		testing.expect_value(t, run(t, &hosted, full_load(&data, 2)), Answer.Laid)
		testing.expect_value(t, run(t, &hosted, key(1)) == .Needs_Data, c.first_evicted)
		testing.expect_value(t, run(t, &hosted, key(2)), Answer.Laid)
	}
}

// The tiles cut from one ancestor share its data, which crosses to a worker
// once for them all, and goes when nothing on the map side holds it.
@(test)
worker__worker_codec__tests__an_ancestor_crosses_once_for_its_cut_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_codec_make(registry())
	defer map_codec_destroy(&map_)
	style_ := style_of(t, {FILL})
	defer support.arc_release(style_)
	ancestor := support.arc_create(ancestor_make(tile_data(t)), ancestor_destroy)
	sent :: proc(t: ^testing.T, map_: ^Map_Codec, style_: ^Source_Style, ancestor: ^Ancestor, x: u32) -> int {
		cut := support.arc_create(
			cut_data_make(support.arc_clone(ancestor), Cut{dz = 1, x = x, y = 0}),
			cut_data_destroy,
		)
		data := Tile_Tile_Data(cut)
		defer tile_tile_data_destroy(&data)
		request := encode_owned(t, map_, job(style_, full(&data), resolved_default()))
		defer encoded_destroy(&request)
		return frame_len(&request)
	}
	first := sent(t, &map_, style_, ancestor, 0)
	second := sent(t, &map_, style_, ancestor, 1)
	testing.expectf(t, second * 5 < first, "%d bytes, then %d", first, second)

	support.arc_release(ancestor)
	forget := forgotten(t, encode_owned(t, &map_, job(style_, key(1), resolved_default())))
	defer forgotten_destroy(&forget)
	testing.expect(t, len(forget) != 0 && len(forget[len(forget) - 1]) == 1)
}

// A PNG of opaque pixels that differ from their neighbours. A strong
// reference.
png_ :: proc(width, height: u32) -> ^mln_wire.Shared_Bytes {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {width, height})
	defer mln_style.bitmap_image_destroy(&image)
	for i in 0 ..< len(image.data) / 4 {
		image.data[i * 4 + 0] = u8(i % 251)
		image.data[i * 4 + 1] = u8(i / 7 % 253)
		image.data[i * 4 + 2] = u8(i * 3 % 255)
		image.data[i * 4 + 3] = 255
	}
	return mln_wire.shared_bytes_create(encode_png(&image))
}

// A decode job of tile 0/0/0. Takes ownership of `job_`.
decode_job :: proc(job_: Job) -> Job_Run {
	return {id = id(1), job = job_, superseded = support.arc_create(In_Flight_Superseded{})}
}

// Takes ownership of `run`.
run_through_new :: proc(t: ^testing.T, run: Job_Run, loc := #caller_location) -> Job_Result {
	codec := through_codec_make()
	defer through_codec_destroy(&codec)
	return run_owned(t, &codec, run, loc)
}

// A sprite's job crosses with the file that it is made from, and what the plugin
// made of it, or why it failed, crosses back.
@(test)
port__worker__worker_codec__sprites_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	Echo :: struct {}
	// An image of as many pixels as the file has bytes, or for a request without one a
	// recipe of its options.
	@(static) echo_type := mln_plugin.Sprite_Plugin_Type(Echo, struct {}) {
		name = "test.echo",
		prepare = proc(
			_plugin: ^Echo,
			request: ^mln_plugin.Sprite_Request,
			allocator: runtime.Allocator,
		) -> (
			mln_plugin.Prepared_Sprite,
			mln_plugin.Error,
		) {
			info := mln_plugin.Style_Image_Info {
				width       = 1,
				height      = 1,
				pixel_ratio = request.density,
				sdf         = true,
			}
			if request.name == "broken" {
				return {}, mln_plugin.error_invalid_argument("no such sprite")
			}
			data, has_file := request.data.?
			if !has_file {
				recipe := slice.clone(transmute([]u8)request.options, allocator)
				return mln_plugin.Prepared_Sprite_Render{info, recipe}, nil
			}
			info.width = u32(len(data))
			rgba := make([]u8, len(data) * 4, allocator)
			slice.fill(rgba, data[0])
			return mln_plugin.Prepared_Sprite_Pixels{info, rgba}, nil
		},
	}
	builder := registry_builder_make()
	testing.expect(t, registry_builder_add_sprite_plugin(&builder, Echo{}, &echo_type) == nil)
	registry_ := registry_builder_build(builder)
	defer support.arc_release(registry_)
	codec := through_codec_of(registry_)
	defer through_codec_destroy(&codec)

	file := make([dynamic]u8, 5000)
	slice.fill(file[:], 9)
	shared := mln_wire.shared_bytes_create(file)
	defer support.arc_release(shared)
	sprite :: proc(registry_: ^Registry, id: string, data: ^mln_wire.Shared_Bytes) -> Job_Run {
		return decode_job(
			Sprite_Prepare {
				provider = support.arc_clone(registry_sprite_type(registry_, "test.echo")),
				id = strings.clone(id),
				options = strings.clone(`{"a":1}`),
				scale = 2,
				file = data != nil,
				data = support.arc_clone(data),
				contents_allocator = context.allocator,
			},
		)
	}

	result := run_owned(t, &codec, sprite(registry_, "icons:file", shared))
	pixels, is_sprite := &result.(Sprite_Output)
	if testing.expect(t, is_sprite) {
		info := mln_plugin.Style_Image_Info{5000, 1, 2.0, true}
		testing.expect(t, pixels.info == info && !pixels.render)
		testing.expect(t, len(pixels.bytes) == 20000 && slice.all_of(pixels.bytes[:], 9))
	}
	job_result_destroy(&result)

	result = run_owned(t, &codec, sprite(registry_, "icons:drawn", nil))
	recipe, is_recipe := &result.(Sprite_Output)
	testing.expect(t, is_recipe && recipe.render && string(recipe.bytes[:]) == `{"a":1}`)
	job_result_destroy(&result)

	result = run_owned(t, &codec, sprite(registry_, "broken", nil))
	failure, failed := &result.(Job_Result_Failed)
	testing.expect(t, failed && failure.error.message == "no such sprite")
	job_result_destroy(&result)
}

// A raster tile's image crosses as it decodes directly, its encoded bytes
// and its pixels as payloads, and a decoding error crosses as the tile's.
@(test)
worker__worker_codec__tests__raster_decodes_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Borrows `data`, of which the job keeps a reference.
	raster :: proc(data: ^mln_wire.Shared_Bytes) -> Job_Run {
		return decode_job(Job_Raster{data = support.arc_clone(data), pixels = false})
	}
	sources := [?]^mln_wire.Shared_Bytes {
		mln_wire.shared_bytes_create(fixture(t, "test/fixtures/annotations/emerald.png")),
		png_(64, 64),
	}
	defer for source in sources {
		support.arc_release(source)
	}
	for source in sources {
		direct := direct_result(raster(source))
		defer job_result_destroy(&direct)
		through_ := run_through_new(t, raster(source))
		defer job_result_destroy(&through_)
		direct_image, direct_is := &direct.(Raster_Image)
		through_image, through_is := &through_.(Raster_Image)
		if !testing.expect(t, direct_is && through_is, "not images") {
			return
		}
		pixels := raster_image_pixels(direct_image)
		testing.expect(t, pixels != nil && mln_style.bitmap_image_valid(pixels))
		testing.expect(t, raster_image_equal(through_image, direct_image))
	}

	codec := through_codec_make()
	defer through_codec_destroy(&codec)
	data := png_(64, 64)
	defer support.arc_release(data)
	request := encode_owned(t, &codec.map_, raster(data))
	shared := mln_wire.Payload(data)
	testing.expect(
		t,
		len(request.payloads) == 1 && mln_wire.payload_equal(&request.payloads[0], &shared),
		"the encoded image travels as a payload, shared",
	)
	reply := through_codec_reply(t, &codec, request)
	defer encoded_destroy(&reply)
	testing.expectf(t, len(reply.payloads) == 1, "the pixels travel as a payload: %d", len(reply.payloads))
	testing.expect(t, len(reply.bytes) < 64)

	garbage :: proc() -> Job_Run {
		text := "not an image"
		return decode_job(Job_Raster{data = slice.clone_to_dynamic(transmute([]u8)text), pixels = false})
	}
	direct := direct_result(garbage())
	defer job_result_destroy(&direct)
	through_ := run_through_new(t, garbage())
	defer job_result_destroy(&through_)
	direct_error, direct_failed := &direct.(Job_Result_Failed)
	through_error, through_failed := &through_.(Job_Result_Failed)
	if !testing.expect(t, direct_failed && through_failed, "not errors") {
		return
	}
	testing.expect_value(t, error_text(through_error.error), error_text(direct_error.error))
}

// A raster-dem tile's DEM crosses with its border, as it decodes directly,
// and the `dem_data_make` error crosses as the tile's.
@(test)
worker__worker_codec__tests__dem_decodes_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	dem :: proc(width, height: u32, encoding: mln_style.Raster_Encoding) -> Job_Run {
		return decode_job(Job_Dem{data = png_(width, height), encoding = encoding})
	}
	custom := mln_style.Raster_Encoding_Custom {
		red_factor   = 0.0,
		green_factor = 25.6,
		blue_factor  = 0.1,
		base_shift   = 3446.4,
	}
	encodings := [?]mln_style.Raster_Encoding {
		mln_style.Raster_Encoding_Mapbox{},
		mln_style.Raster_Encoding_Terrarium{},
		custom,
	}
	for encoding in encodings {
		direct_ := direct_result(dem(16, 16, encoding))
		defer job_result_destroy(&direct_)
		through_ := run_through_new(t, dem(16, 16, encoding))
		defer job_result_destroy(&through_)
		direct, direct_is := &direct_.(DEM_Data)
		crossed, through_is := &through_.(DEM_Data)
		if !testing.expect(t, direct_is && through_is, "not DEMs") {
			return
		}
		testing.expect_value(t, crossed.dim, 16)
		testing.expect_value(t, crossed.stride, 20)
		testing.expect_value(t, crossed.encoding, encoding)
		low, high := dem_data_range(direct)
		crossed_low, crossed_high := dem_data_range(crossed)
		testing.expect_value(t, [2]f32{crossed_low, crossed_high}, [2]f32{low, high})
		testing.expectf(t, low < high, "%v: the pixels differ", encoding)
		testing.expect(
			t,
			slice.equal(crossed.image.premultiplied_image.data[:], direct.image.premultiplied_image.data[:]),
		)
		edge := dem_data_get(crossed, 0, 3)
		testing.expect(t, dem_data_get(crossed, -1, 3) == edge, "the inner border repeats the edge")
		testing.expect(t, dem_data_get(crossed, -2, 3) == edge, "the outer border repeats the edge")
	}

	result := run_through_new(t, dem(16, 8, mln_style.Raster_Encoding_Mapbox{}))
	defer job_result_destroy(&result)
	failed, is_failed := &result.(Job_Result_Failed)
	if !testing.expect(t, is_failed, "not an error") {
		return
	}
	testing.expect_value(t, error_text(failed.error), "raster-dem tiles must be square.")
}

// What a `Job_Result`'s DEM crosses as, with a `DEM_Data` of any members.
//
// Package-visible, as derive_gen's file names it.
// derive(Wire)
@(private = "package")
Malformed :: union #no_nil {
	Malformed_Laid,
	Malformed_Needs_Deps,
	Malformed_Needs_Data,
	Malformed_Raster,
	Malformed_Dem,
}

@(private = "package")
Malformed_Laid :: struct {}

@(private = "package")
Malformed_Needs_Deps :: struct {}

@(private = "package")
Malformed_Needs_Data :: struct {}

@(private = "package")
Malformed_Raster :: struct {}

@(private = "package")
Malformed_Dem :: struct {
	dim:      i32,
	stride:   i32,
	encoding: mln_style.Raster_Encoding,
	image:    mln_style.Premultiplied_Image `wire:"with=mln_style.bitmap_image"`, // Owned.
}

// A DEM the map side can't read back fails its job: sizes whose byte
// counts overflow 32 bits, or members `dem_data_make` can't make.
@(test)
worker__worker_codec__tests__malformed_dems_fail :: proc(t: ^testing.T) {
	testkit.begin(t)
	image :: proc(size: u32, bytes_: int) -> mln_style.Premultiplied_Image {
		return mln_style.Bitmap_Image(mln_style.Premultiplied){size = {size, size}, data = make([dynamic]u8, bytes_)}
	}
	// Takes ownership of `image_`.
	decode :: proc(t: ^testing.T, dim, stride: i32, image_: mln_style.Premultiplied_Image) -> Job_Result {
		image_ := image_
		defer mln_style.bitmap_image_destroy(&image_)
		bytes_ := make([dynamic]u8)
		defer delete(bytes_)
		malformed := Malformed(Malformed_Dem{dim, stride, mln_style.Raster_Encoding_Mapbox{}, image_})
		err := append_encoded(&bytes_, &malformed, nil)
		if error, failed := err.?; failed {
			testing.fail_now(t, error)
		}
		map_ := map_codec_make(registry())
		defer map_codec_destroy(&map_)
		return map_codec_decode_result(&map_, bytes_[:], nil)
	}
	Case :: struct {
		dim, stride: i32,
		image:       mln_style.Premultiplied_Image, // Owned: `decode` takes it.
	}
	dems := [?]Case {
		{4, 6, image(8, 8 * 8 * 4)},
		{-1, 3, image(3, 3 * 3 * 4)},
		{max(i32), 1, image(1, 4)},
		{32764, 32768, image(32768, 0)},
	}
	for c in dems {
		result := decode(t, c.dim, c.stride, c.image)
		defer job_result_destroy(&result)
		_, failed := result.(Job_Result_Failed)
		testing.expectf(t, failed, "dim %d, stride %d: not a failure", c.dim, c.stride)
	}
	// The members `dem_data_make` makes read back.
	result := decode(t, 2, 6, image(6, 6 * 6 * 4))
	defer job_result_destroy(&result)
	dem, is_dem := &result.(DEM_Data)
	if !testing.expect(t, is_dem, "a well-formed DEM fails") {
		return
	}
	testing.expect_value(t, dem.dim, 2)
	testing.expect_value(t, dem.stride, 6)
}

// The dynamic layer instances of the two tests below, which draw nothing.
Empty_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	allocator:              runtime.Allocator, // the handler's
}

@(rodata)
empty_instance_vtable := Dynamic_Layer_Instance_VTable {
	destroy = proc(instance: ^Dynamic_Layer_Instance) {
		self := container_of(instance, Empty_Instance, "dynamic_layer_instance")
		free(self, self.allocator)
	},
}

// The `create_instance` of both tests' handlers.
create_empty_instance :: proc(
	_: ^Dynamic_Layer_Handler,
	_: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := new_clone(Empty_Instance{{&empty_instance_vtable}, allocator}, allocator)
	return &self.dynamic_layer_instance
}

// A dynamic geometry layer type of one layout property, `model`, a URL whose
// default is `default` and which names a resource used as `resource` says.
// `name` is a constant. Takes ownership of a strong reference to `handler`. Free
// it with `support.arc_release`.
model_layer_type :: proc(
	t: ^testing.T,
	name, default: string,
	resource: mln_style.Resource_Spec,
	handler: ^Dynamic_Layer_Handler,
	loc := #caller_location,
) -> ^Dynamic_Layer_Type {
	property := mln_style.Dynamic_Property_Desc {
		name           = strings.clone("model"),
		scope          = .Layout,
		data_driven    = true,
		default        = strings.clone(default),
		attribute      = nil,
		paint_lays_out = false,
		resource       = resource,
		transitions    = false,
	}
	style_type, err := mln_style.dynamic_style_layer_type_create(
		{
			info = mln_style.Layer_Type_Info{name = name, source = .Geometry, from_json = true},
			properties = slice.clone_to_dynamic([]mln_style.Dynamic_Property_Desc{property}),
			reports_content_elevation = false,
		},
	)
	if err != nil {
		testing.fail_now(t, name, loc)
	}
	return dynamic_layer_type_create(Dynamic_Layer_Config{style = style_type}, handler)
}

// A registry with a clone of `layer_type`: a strong reference.
registry_with :: proc(t: ^testing.T, layer_type: ^Dynamic_Layer_Type, loc := #caller_location) -> ^Registry {
	builder := registry_builder_make()
	err := registry_builder_add_dynamic_layer_type(&builder, support.arc_clone(layer_type))
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	return registry_builder_build(builder)
}

Wire_Resource_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
}

@(rodata)
wire_resource_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = create_empty_instance,
	decode_resource = wire_resource_handler_decode_resource,
}

wire_resource_handler_decode_resource :: proc(
	_: ^Dynamic_Layer_Handler,
	kind: u32,
	url: string,
	bytes_: []u8,
	out: ^Resource_Decode_Builder,
) -> mln_style.Error {
	resource_decode_builder_set_layout(out, {u8(kind)})
	resource_decode_builder_add_buffer(out, transmute([]u8)url)
	large_buf := make([]u8, 8192)
	defer delete(large_buf)
	slice.fill(large_buf, 0xAB)
	copy(large_buf[:len(bytes_)], bytes_)
	resource_decode_builder_add_buffer(out, large_buf)
	encoded_png := png_(16, 16)
	defer support.arc_release(encoded_png)
	resource_decode_builder_add_encoded_image(out, encoded_png.bytes[:], true)
	resource_decode_builder_add_encoded_image(out, encoded_png.bytes[:], false)
	return nil
}

// A plugin resource decode job crosses the wire codec with sub-resource
// discovery, transferable large buffers, and host-decoded images.
@(test)
worker__worker_codec__tests__resource_decodes_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	handler := support.arc_create(Wire_Resource_Handler{})
	handler.dynamic_layer_handler = {&handler.arc, &wire_resource_handler_vtable}
	layer_type := model_layer_type(
		t,
		"test:wire-resource",
		"",
		{usage = {.Draw}, kind = 7},
		&handler.dynamic_layer_handler,
	)
	registry_ := registry_with(t, layer_type)
	defer support.arc_release(registry_)

	codec := through_codec_of(registry_)
	defer through_codec_destroy(&codec)
	geom := "GEOM"
	run := Job_Run {
		id = u64(1),
		job = Job_Resource {
			layer_type = layer_type,
			kind = 7,
			url = strings.clone("https://example.com/a.glb"),
			bytes = mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)geom)),
			allocator = context.allocator,
		},
		superseded = support.arc_create(In_Flight_Superseded{}),
	}
	request := encode_owned(t, &codec.map_, run)
	reply := through_codec_reply(t, &codec, request)
	testing.expect(t, len(reply.payloads) != 0, "large buffer / images travel as transferable payloads")
	reply_id, result := through_codec_decode(t, &codec, reply)
	defer job_result_destroy(&result)
	decoded, is_resource := &result.(Decoded_Resource)
	if !testing.expect(t, is_resource, "expected Resource") {
		return
	}
	testing.expect_value(t, reply_id, Job_Id(u64(1)))
	testing.expect(t, slice.equal(decoded.layout[:], []u8{7}))
	if !testing.expect_value(t, len(decoded.buffers), 2) {
		return
	}
	testing.expect_value(t, string(decoded.buffers[0].bytes[:]), "https://example.com/a.glb")
	if testing.expect_value(t, len(decoded.buffers[1].bytes), 8192) {
		testing.expect_value(t, string(decoded.buffers[1].bytes[:4]), "GEOM")
	}
	if !testing.expect_value(t, len(decoded.images), 2) {
		return
	}
	for premultiplied, i in ([2]bool{true, false}) {
		testing.expect_value(t, decoded.images[i].width, 16)
		testing.expect_value(t, decoded.images[i].height, 16)
		testing.expect_value(t, decoded.images[i].premultiplied, premultiplied)
	}
}

// The file that the layout of the test below reads.
BOX_URL :: "https://example.com/box.glb"

Layout_Only_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	decode_calls:          int, // atomic
	// What `build_bucket`'s assertion reports to.
	t:                     ^testing.T, // Borrowed: valid until the test ends.
}

@(rodata)
layout_only_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = create_empty_instance,
	decode_resource = layout_only_handler_decode_resource,
	build_bucket    = layout_only_handler_build_bucket,
}

layout_only_handler_decode_resource :: proc(
	handler: ^Dynamic_Layer_Handler,
	_: u32,
	_: string,
	_: []u8,
	_: ^Resource_Decode_Builder,
) -> mln_style.Error {
	self := container_of(handler, Layout_Only_Handler, "dynamic_layer_handler")
	sync.atomic_add_explicit(&self.decode_calls, 1, .Relaxed)
	return nil
}

layout_only_handler_build_bucket :: proc(
	handler: ^Dynamic_Layer_Handler,
	cx: ^Dynamic_Build_Cx,
) -> (
	bucket: Dynamic_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	self := container_of(handler, Layout_Only_Handler, "dynamic_layer_handler")
	layout := dynamic_build_cx_layer_resource(cx, 5, BOX_URL, .Style)
	// URL-only (`.Tile_Data`) lookup finds style-authored remote URLs too.
	by_url := dynamic_build_cx_layer_resource(cx, 5, BOX_URL, .Tile_Data)
	testing.expect(self.t, (layout == nil) == (by_url == nil) && (layout == nil || layout.id == by_url.id))
	bucket = dynamic_bucket_default()
	if layout != nil {
		delete(bucket.metadata)
		bucket.metadata = slice.clone_to_dynamic(layout.bytes[:])
	}
	return bucket, true, nil
}

// Resolved `Layout_Resource` data crosses the worker codec once per worker
// instance via `Shared_Layout_Resource` without calling `decode_resource` on
// the tile layout worker.
@(test)
worker__worker_codec__tests__layout_resources_cross_without_reparsing :: proc(t: ^testing.T) {
	testkit.begin(t)
	handler := support.arc_create(Layout_Only_Handler{t = t})
	defer support.arc_release(handler)
	handler.dynamic_layer_handler = {&handler.arc, &layout_only_handler_vtable}
	layer_type := model_layer_type(
		t,
		"test:wire-layout-resource",
		BOX_URL,
		{usage = {.Layout}, kind = 5},
		dynamic_layer_handler_retain(&handler.dynamic_layer_handler),
	)
	defer support.arc_release(layer_type)
	registry_ := registry_with(t, layer_type)
	defer support.arc_release(registry_)

	converted := convert_with(
		t,
		registry_,
		`{"id": "models", "type": "test:wire-layout-resource", "source": "s", "source-layer": "water"}`,
	)
	defer mln_style.layer_destroy(&converted)
	evaluated := evaluated_by(t, &layer_type.erased_layer_type, &converted, 0.0)
	defer erased_evaluated_layer_release(evaluated)
	source_style := style({evaluated})
	defer support.arc_release(source_style)
	data := tile_data(t)
	defer tile_tile_data_destroy(&data)

	codec := through_codec_of(registry_)
	defer through_codec_destroy(&codec)
	// Pass 1: discover layout resource dependency.
	first := run_owned(t, &codec, job(source_style, full(&data), resolved_default()))
	defer job_result_destroy(&first)
	deps, needs_deps := &first.(Dependencies)
	if !testing.expect(t, needs_deps, "expected NeedsDeps") {
		return
	}
	expected_key := layout_resource_key_make("test:wire-layout-resource", 5, BOX_URL, .Style)
	testing.expect(t, mln_style.sorted_set_contains(&deps.layer_resources, expected_key))

	// Pass 2: deliver pre-decoded Layout_Resource twice (reused via Shared_Layout_Resource).
	layout_bytes := "aabb-24-bytes"
	shared_layout := support.arc_create(
		Layout_Resource{id = 9, bytes = slice.clone_to_dynamic(transmute([]u8)layout_bytes)},
		layout_resource_destroy,
	)
	defer support.arc_release(shared_layout)
	resolved := resolved_default()
	mln_style.sorted_map_insert(&resolved.layer_resources, expected_key, support.arc_clone(shared_layout))

	second := run_owned(t, &codec, job(source_style, full(&data), resolved))
	defer job_result_destroy(&second)
	output, is_laid := &second.(Layout_Output)
	if !testing.expect(t, is_laid, "expected Laid") {
		return
	}
	testing.expect(
		t,
		sync.atomic_load_explicit(&handler.decode_calls, .Relaxed) == 0,
		"tile layout worker must not re-run decode_resource",
	)
	laid, has_laid := layout_buckets_laid(&output.result.layer_render_data, 0)
	if !testing.expect(t, has_laid, "laid bucket") {
		return
	}
	bucket := erased_bucket_downcast_ref(Dynamic_Bucket, laid.bucket)
	if !testing.expect(t, bucket != nil, "DynamicBucket") {
		return
	}
	testing.expect_value(t, string(bucket.metadata[:]), "aabb-24-bytes")
}

// While a zoom changes only paint values that no layout reads, the source keeps
// its style, and once a layer's pattern changes, the next one keeps the values
// of the other layers.
@(test)
worker__worker_codec__tests__source_style_stays_stable_across_zoom_only_constant_paint_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry_ := registry()
	defer support.arc_release(registry_)
	make_layer :: proc(t: ^testing.T, registry_: ^Registry, json_: string) -> ^Render_Layer {
		style_ := convert_with(t, registry_, json_)
		defer mln_style.layer_destroy(&style_)
		layer_type := registry_layer_type(registry_, mln_style.erased_layer_style_type_name(style_.style))
		defer erased_layer_type_release(layer_type)
		return erased_layer_type_create_render_layer(layer_type, style_.style)
	}
	fill := make_layer(
		t,
		registry_,
		`{
			"id": "water", "type": "fill", "source": "s", "source-layer": "water",
			"paint": {
				"fill-color": ["interpolate", ["linear"], ["zoom"], 10, "#112233", 15, "#445566"],
				"fill-opacity": ["interpolate", ["linear"], ["zoom"], 10, 0.2, 15, 1.0]
			}
		}`,
	)
	defer render_layer_destroy(fill)
	pattern := make_layer(
		t,
		registry_,
		`{
			"id": "patterned", "type": "fill", "source": "s", "source-layer": "land",
			"paint": {
				"fill-pattern": ["step", ["zoom"], "a", 12, "b"]
			}
		}`,
	)
	defer render_layer_destroy(pattern)
	evaluated_at :: proc(render_layer_: ^Render_Layer, z: f64) -> ^Erased_Evaluated_Layer {
		parameters := mln_style.property_evaluation_parameters_make(z)
		defer mln_style.property_evaluation_parameters_destroy(&parameters)
		parameters.zoom_changed = true
		render_layer_evaluate(render_layer_, &parameters)
		return evaluated_properties(render_layer_)
	}
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	world: mln_style.World_Mapping

	at_10 := [2]^Erased_Evaluated_Layer{evaluated_at(fill, 10.5), evaluated_at(pattern, 10.5)}
	defer support.destroy_all(at_10[:], layer_slot_release)
	first := source_style_resolve(nil, at_10[:], &transforms, nil, nil, "", &world)
	defer support.arc_release(first)

	// The fill's constants change, and the pattern doesn't.
	at_11 := [2]^Erased_Evaluated_Layer{evaluated_at(fill, 11.5), evaluated_at(pattern, 11.5)}
	defer support.destroy_all(at_11[:], layer_slot_release)
	testing.expect(t, at_10[0] != at_11[0])
	second := source_style_resolve(first, at_11[:], &transforms, nil, nil, "", &world)
	defer support.arc_release(second)
	testing.expect(t, first == second)

	// The pattern changes from "a" to "b".
	at_12 := [2]^Erased_Evaluated_Layer{evaluated_at(fill, 12.5), evaluated_at(pattern, 12.5)}
	defer support.destroy_all(at_12[:], layer_slot_release)
	third := source_style_resolve(second, at_12[:], &transforms, nil, nil, "", &world)
	defer support.arc_release(third)
	testing.expect(t, second != third)
	testing.expect_value(t, third.version, second.version + 1)
	testing.expect(t, third.layers[0] == first.layers[0])
	testing.expect(t, third.layers[1] != first.layers[1])
}

@(private = "file")
layer_slot_release :: proc(self: ^^Erased_Evaluated_Layer) {
	erased_evaluated_layer_release(self^)
}

// Destroying `Thread_Worker_Instances` waits for each thread, which handles
// what it was sent first: every job then has its reply.
@(test)
port__worker__worker_codec__transport__thread_instances_end_when_destroyed :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := inbox_make(support.arc_closure_from_proc(proc(_: rawptr) {}))
	defer inbox_destroy(&inbox)
	workers := remote_workers(2)
	defer remote_workers_destroy(&workers)
	tile_workers_connect(&workers.tile_workers, &inbox.sender)
	testing.expect_value(t, tile_workers_lanes(&workers.tile_workers), 2)
	for lane in 0 ..< 2 {
		for _ in 0 ..< 2 {
			run := decode_job(Job_Dem{data = png_(16, 16), encoding = mln_style.Raster_Encoding_Mapbox{}})
			tile_workers_submit(&workers.tile_workers, Tile_Workers_Lane(lane), run, &inbox.sender)
		}
	}
	remote_workers_destroy(&workers)
	replies: [2]int
	for {
		event := inbox_next(&inbox) or_break
		defer tile_event_destroy(&event)
		remote, is_remote := &event.(Remote_Event)
		is_reply := false
		if is_remote {
			_, is_reply = remote.payload.(Encoded)
		}
		if !testing.expect(t, is_reply, "a reply") {
			continue
		}
		replies[remote.lane] += 1
	}
	testing.expect_value(t, replies, [2]int{2, 2})
}

// Destroying `Remote_Workers` that never started discards what would have made
// their instances, without running it.
@(test)
port__worker__worker_codec__transport__workers_that_never_start_drop_their_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What the start captures.
	Started :: struct {
		using arc: support.Arc,
		started:   bool,
	}
	captured := support.arc_create(Started{})
	defer support.arc_release(captured)
	start := support.task_make(support.arc_clone(captured), proc(captured: ^^Started, _: ^Start_Call) {
		captured^.started = true
	}, proc(captured: ^^Started) {
		support.arc_release(captured^)
	})
	workers := remote_workers_make(registry(), start)
	testing.expect_value(t, support.arc_strong_count(captured), 2)
	remote_workers_destroy(&workers)
	testing.expect_value(t, support.arc_strong_count(captured), 1)
	testing.expect(t, !captured.started)
}

// The headers' layout, which a round trip can't show, and the frames' refusals.

tile_id :: proc(source: u64, overscaled_z, z: u8, x, y: u32, generation: u64) -> Job_Id {
	return Job_Id_Tile {
		tile = {source = Source_Key(source), id = {overscaled_z = overscaled_z, canonical = {z = z, x = x, y = y}}},
		generation = generation,
	}
}

// The headers' bytes are fixed: the tag, then the fields in little-endian
// order, and the stages' microseconds, which stop at the largest `u32`.
@(test)
port__worker__worker_codec__envelope__headers_have_rusts_layout :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := tile_id(0x0102_0304_0506_0708, 11, 10, 0x0000_0203, 0x0000_0104, 0x1112_1314_1516_1718)
	// The tag, the source, the overscaled zoom, z, x, y and the generation.
	tile_header := slice.concatenate(
		[][]u8 {
			{0},
			{8, 7, 6, 5, 4, 3, 2, 1},
			{11, 10},
			{3, 2, 0, 0},
			{4, 1, 0, 0},
			{0x18, 0x17, 0x16, 0x15, 0x14, 0x13, 0x12, 0x11},
		},
		context.temp_allocator,
	)
	resource := Job_Id(u64(0x2122_2324_2526_2728))
	resource_header := []u8{1, 0x28, 0x27, 0x26, 0x25, 0x24, 0x23, 0x22, 0x21}
	Case :: struct {
		id:     Job_Id,
		header: []u8,
	}
	for c in ([]Case{{tile, tile_header}, {resource, resource_header}}) {
		id := c.id
		bytes_ := make([dynamic]u8)
		defer delete(bytes_)
		// Appended to what is there.
		append(&bytes_, 0xaa)
		write_job_header(&bytes_, &id)
		testing.expectf(t, slice.equal(bytes_[1:], c.header), "%v", bytes_[1:])
		append(&bytes_, 0xbb)
		read, rest, ok := read_job_id(bytes_[1:])
		testing.expect(t, ok)
		testing.expect_value(t, read, id)
		testing.expect(t, slice.equal(rest, []u8{0xbb}))
		for length in 0 ..< len(c.header) {
			_, _, short_ok := read_job_id(c.header[:length])
			testing.expectf(t, !short_ok, "%d bytes of a header", length)
		}
	}

	Stage :: struct {
		duration: time.Duration,
		micros:   [4]u8,
	}
	stages := [?]Stage {
		{0, {0, 0, 0, 0}},
		{1999 * time.Nanosecond, {1, 0, 0, 0}},
		{0x0102_0304 * time.Microsecond, {4, 3, 2, 1}},
		{0xffff_ffff * time.Microsecond, {0xff, 0xff, 0xff, 0xff}},
		{0x1_0000_0000 * time.Microsecond, {0xff, 0xff, 0xff, 0xff}},
	}
	for stage in stages {
		bytes_ := make([dynamic]u8)
		defer delete(bytes_)
		times := Job_Times {
			discover = stage.duration,
			build    = 7 * time.Microsecond,
		}
		write_reply_header(&bytes_, &resource, &times)
		micros := stage.micros
		testing.expect(t, slice.equal(bytes_[:9], resource_header))
		testing.expectf(t, slice.equal(bytes_[9:13], micros[:]), "%v: %v", stage.duration, bytes_[9:13])
		testing.expect(t, slice.equal(bytes_[13:], []u8{7, 0, 0, 0}))
		read, read_times, rest, ok := read_reply_header(bytes_[:])
		testing.expect(t, ok && len(rest) == 0)
		testing.expect_value(t, read, resource)
		whole := min(stage.duration, 0xffff_ffff * time.Microsecond) / time.Microsecond * time.Microsecond
		testing.expect_value(t, read_times.discover, whole)
		testing.expect_value(t, read_times.build, 7 * time.Microsecond)
		for length in 0 ..< len(bytes_) {
			_, _, _, short_ok := read_reply_header(bytes_[:length])
			testing.expect(t, !short_ok)
		}
	}
}

// A header with another tag, or of a tile that can't be, isn't one.
@(test)
port__worker__worker_codec__envelope__headers_of_no_job_are_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, _, tag_ok := read_job_id({2, 0, 0, 0, 0, 0, 0, 0, 0})
	testing.expect(t, !tag_ok)
	Case :: struct {
		overscaled_z, z: u8,
		x, y:            u32,
		ok:              bool,
	}
	cases := [?]Case {
		{3, 3, 7, 7, true},
		{3, 3, 8, 7, false},
		{3, 3, 7, 8, false},
		{2, 3, 7, 7, false},
		{33, 33, 0, 0, false},
	}
	for c in cases {
		id := tile_id(1, c.overscaled_z, c.z, c.x, c.y, 1)
		bytes_ := make([dynamic]u8)
		defer delete(bytes_)
		write_job_header(&bytes_, &id)
		_, _, ok := read_job_id(bytes_[:])
		testing.expectf(t, ok == c.ok, "%v", c)
	}
}

@(test)
port__worker__worker_codec__envelope__frames_clone_and_compare_by_content :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame := encoded_from_dynamic(slice.clone_to_dynamic([]u8{1, 2, 3}))
	defer encoded_destroy(&frame)
	testing.expect_value(t, len(frame.payloads), 0)
	append(&frame.payloads, slice.clone_to_dynamic([]u8{4, 5}))
	copy_ := encoded_clone(&frame)
	defer encoded_destroy(&copy_)
	testing.expect(t, encoded_equal(&frame, &copy_))
	testing.expect(t, raw_data(frame.bytes) != raw_data(copy_.bytes))
	frame.bytes[0] = 9
	testing.expect(t, !encoded_equal(&frame, &copy_))
	frame.bytes[0] = 1
	testing.expect(t, encoded_equal(&frame, &copy_))
	(&frame.payloads[0].([dynamic]u8))[1] = 9
	testing.expect(t, !encoded_equal(&frame, &copy_))
	mln_wire.payload_destroy(&frame.payloads[0])
	pop(&frame.payloads)
	testing.expect(t, !encoded_equal(&frame, &copy_))
}

// A value read from too few or too many bytes is an error.
@(test)
port__worker__worker_codec__envelope__values_fill_their_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	keys := make([dynamic][dynamic]u64)
	defer {
		for list in keys {
			delete(list)
		}
		delete(keys)
	}
	append(&keys, slice.clone_to_dynamic([]u64{1, 300}))
	append(&keys, make([dynamic]u64))
	bytes_ := make([dynamic]u8)
	defer delete(bytes_)
	append(&bytes_, 0xaa)
	append_err := append_encoded(&bytes_, &keys, nil)
	testing.expect(t, append_err == nil)
	testing.expectf(t, slice.equal(bytes_[:], []u8{0xaa, 2, 2, 1, 0xac, 2, 0}), "%v", bytes_[:])
	append(&bytes_, 7, 8)

	context.allocator = context.temp_allocator
	taken, rest, take_err := take([dynamic][dynamic]u64, bytes_[1:])
	testing.expect(t, take_err == nil && len(taken) == 2 && slice.equal(taken[0][:], []u64{1, 300}))
	testing.expect(t, slice.equal(rest, []u8{7, 8}))
	_, exact_err := envelope_decode([dynamic][dynamic]u64, bytes_[1:len(bytes_) - 2], nil)
	testing.expect(t, exact_err == nil)
	_, long_err := envelope_decode([dynamic][dynamic]u64, bytes_[1:], nil)
	testing.expect_value(t, long_err.? or_else "", "malformed: 2 bytes after the end")
	_, short_err := envelope_decode([dynamic][dynamic]u64, bytes_[1:4], nil)
	_, _, short_take_err := take([dynamic][dynamic]u64, bytes_[1:4])
	testing.expect_value(t, short_err.? or_else "", short_take_err.? or_else "none")
	testing.expect(t, strings.has_prefix(short_err.? or_else "", "malformed: "), short_err.? or_else "")
}

// The frames of whole jobs and replies against the oracle's, and the tables
// that forget.

// A source's style of `layers`, each of which it retains.
style_of_layers :: proc(layers: []^Erased_Evaluated_Layer, glyph_url: string) -> Source_Style {
	kept := make([dynamic]^Erased_Evaluated_Layer, 0, len(layers))
	for item in layers {
		append(&kept, erased_evaluated_layer_retain(item))
	}
	return {
		layers = kept,
		transforms = support.arc_create(source_transforms_default(), source_transforms_destroy),
		glyph_url = strings.clone(glyph_url),
		contents_allocator = context.allocator,
	}
}

// `style_of_layers` with every part of a source's style.
full_style :: proc(layers: []^Erased_Evaluated_Layer) -> ^Source_Style {
	style_ := style_of_layers(layers, "https://host/{fontstack}/{range}.pbf")
	style_.version = 300
	global_state := mln_style.value_object_make()
	mln_style.sorted_map_insert(&global_state, strings.clone("b"), mln_style.Feature_Value(strings.clone("text")))
	mln_style.sorted_map_insert(&global_state, strings.clone("a"), mln_style.Feature_Value(f64(1.5)))
	style_.global_state = support.arc_create(
		mln_style.Shared_Global_State_Map{global_state_map = global_state},
		mln_style.shared_global_state_map_destroy,
	)
	face :: proc(name, url: string, ranges: []mln_style.Font_Face_Range) -> Font_Face {
		made := Font_Face {
			font = Glyph_Font_Font_PBF,
			name = strings.clone(name),
			url = strings.clone(url),
			ranges = make([dynamic]mln_style.Font_Face_Range),
			options = {weight = 700, italic = true},
			allocator = context.allocator,
		}
		append(&made.ranges, ..ranges)
		return made
	}
	faces := make(Font_Faces)
	append(&faces, face("Khmer", "https://host/khmer.ttf", {{0x1780, 0x17ff}, {0x19e0, 0x19ff}}))
	append(&faces, face("", "fallback", {}))
	style_.font_faces = shared_font_faces_create(faces)
	return support.arc_create(style_, source_style_destroy)
}

// Both sides of an instance, and the golden's lines, one of which each frame is
// compared with.
Frames :: struct {
	map_:   Map_Codec, // Owned.
	worker: Worker_Codec, // Owned.
	cache:  Data_Cache, // Owned.
	lines:  string, // Borrowed.
}

expect_frame :: proc(t: ^testing.T, self: ^Frames, name: string, frame: ^Encoded, loc := #caller_location) {
	hashed := u64(0xcbf2_9ce4_8422_2325)
	lengths := strings.builder_make(context.temp_allocator)
	for &payload in frame.payloads {
		bytes_: []u8
		switch &held in payload {
		case [dynamic]u8:
			bytes_ = held[:]
		case ^mln_wire.Shared_Bytes:
			bytes_ = held.bytes[:]
		case mln_wire.Host_Bytes, ^mln_wire.Host_Bitmap:
			testing.expect(t, false, "a payload that only a browser has", loc = loc)
		}
		hashed = hash.fnv64a(bytes_, hashed)
		fmt.sbprintf(&lengths, " %d", len(bytes_))
	}
	line := fmt.tprintf(
		"%s %d %016x %016x%s",
		name,
		len(frame.bytes),
		hash.fnv64a(frame.bytes[:]),
		hashed,
		strings.to_string(lengths),
	)
	golden, _ := support.lines_next(&self.lines)
	testing.expect_value(t, line, golden, loc = loc)
}

// Sends `run` through the codec and compares its two frames. Takes ownership of
// `run`; the map side reads the reply, as it defines nothing.
frames_run :: proc(t: ^testing.T, self: ^Frames, name: string, run: Job_Run, loc := #caller_location) {
	run := run
	defer job_run_destroy(&run)
	request, err := map_codec_encode_run(&self.map_, &run)
	defer encoded_destroy(&request)
	if text, failed := err.?; failed {
		testing.fail_now(t, text, loc)
	}
	expect_frame(t, self, fmt.tprintf("%s-job", name), &request, loc)
	id, body, _ := read_job_id(request.bytes[:])
	payloads := request.payloads
	request.payloads = nil
	job, job_err := worker_codec_decode_job(&self.worker, body, payloads)
	if text, failed := job_err.?; failed {
		testing.fail_now(t, text, loc)
	}
	Answer :: struct {
		worker: ^Worker_Codec, // Borrowed.
		reply:  ^Encoded, // Borrowed.
	}
	reply: Encoded
	defer encoded_destroy(&reply)
	run_job(
		Job_Run{id = id, job = job, superseded = support.arc_create(In_Flight_Superseded{})},
		&self.cache,
		nil,
		support.task_make(Answer{&self.worker, &reply}, proc(answer: ^Answer, done: Run_Job_Done) {
				done := done
				defer job_reply_destroy(&done.reply)
				times: Job_Times
				answer.reply^ = worker_codec_encode_reply(answer.worker, &done.reply, &times)
			}),
	)
	expect_frame(t, self, fmt.tprintf("%s-reply", name), &reply, loc)
	_, _, reply_body, _ := read_reply_header(reply.bytes[:])
	reply_payloads := reply.payloads
	reply.payloads = nil
	result := map_codec_decode_result(&self.map_, reply_body, reply_payloads)
	job_result_destroy(&result)
}

// The frames of a style's jobs through one instance, which defines its values,
// names them and forgets them, and of the jobs that decode: byte for byte the
// oracle's (testdata/engine-worker-02/README.md).
@(test)
port__worker__worker_codec__fields__frames_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, golden_err := os.read_entire_file(
		testkit.package_file("testdata/engine-worker-02/frames.txt"),
		context.allocator,
	)
	if !testing.expectf(t, golden_err == nil, "the golden: %v", golden_err) {
		return
	}
	defer delete(golden)
	self := Frames {
		map_   = map_codec_make(registry()),
		worker = worker_codec_make(registry()),
		cache  = data_cache_make(1 << 20),
		lines  = string(golden),
	}
	defer map_codec_destroy(&self.map_)
	defer worker_codec_destroy(&self.worker)
	defer data_cache_destroy(&self.cache)
	data := mvt_tile_create(mln_wire.shared_bytes_create(testdata("test/fixtures/map/issue12432/0-0-0.mvt")))
	full :: proc(data: ^Mvt_Tile) -> Data_Input {
		return Data_Input_Full{key = key(1), data = Tile_Tile_Data(support.arc_clone(data))}
	}
	defer support.arc_release(data)

	// Not in the order of their ids, which their buckets cross in.
	jsons := [?]string{FILL, LINE, CIRCLE, HEATMAP, EXTRUSION, LEGACY_FILL}
	evaluated: [len(jsons)]^Erased_Evaluated_Layer
	for json_, i in jsons {
		evaluated[i] = layer(t, json_, 0.0)
	}
	first := full_style(evaluated[:])
	frames_run(t, &self, "first", job(first, full(data), resolved_default()))
	frames_run(t, &self, "again", job(first, key(1), resolved_default()))
	frames_run(t, &self, "uncached", job(first, key(9), resolved_default()))
	line_style := erased_evaluated_layer_shared_style(evaluated[1])
	line := render_layer(line_style)
	mln_style.erased_layer_style_release(line_style)
	evaluate(line, 1.0)
	line_again := evaluated_properties(line)
	render_layer_destroy(line)
	for &item in evaluated[1:] {
		erased_evaluated_layer_release(item)
	}
	support.arc_release(first)
	second := support.arc_create(
		style_of_layers({line_again, evaluated[0]}, "glyphs/{fontstack}/{range}.pbf"),
		source_style_destroy,
	)
	erased_evaluated_layer_release(line_again)
	erased_evaluated_layer_release(evaluated[0])
	frames_run(t, &self, "zoomed", job(second, key(1), resolved_default()))
	support.arc_release(second)
	fill := layer(t, FILL, 0.0)
	third := support.arc_create(style_of_layers({fill}, "glyphs/{fontstack}/{range}.pbf"), source_style_destroy)
	defer support.arc_release(third)
	erased_evaluated_layer_release(fill)
	frames_run(t, &self, "forgotten", job(third, key(1), resolved_default()))

	garbage := make([dynamic]u8, 200)
	for &byte_, i in garbage {
		byte_ = u8(i)
	}
	frames_run(
		t,
		&self,
		"garbage",
		decode_job(Job_Raster{data = mln_wire.shared_bytes_create(garbage), pixels = false}),
	)
	emerald := mln_wire.shared_bytes_create(testdata("test/fixtures/annotations/emerald.png"))
	frames_run(t, &self, "raster", decode_job(Job_Raster{data = emerald, pixels = false}))
	testing.expect_value(t, self.lines, "")
}

// The tables of the two sides, of which one writes a source's style and the
// other reads it.
Exchange :: struct {
	sender, receiver: Tables, // Owned.
	registry:         ^Registry, // Strong.
}

// Writes `style_` in the sender's tables and reads it in the receiver's.
exchange :: proc(self: ^Exchange, style_: ^Source_Style) -> (read: ^Source_Style, frame: [dynamic]u8, ok: bool) {
	parts := frame_parts(nil, &self.sender, nil)
	w := mln_wire.writer_make()
	w.context_ = parts[:]
	mln_wire.write(&shared_source_style_type, style_, &w)
	frame, _ = mln_wire.writer_finish(w)
	tables_settle(&self.sender, true)
	read, ok = exchange_read(self, frame[:])
	return
}

exchange_read :: proc(self: ^Exchange, frame: []u8) -> (read: ^Source_Style, ok: bool) {
	parts := frame_parts(nil, &self.receiver, self.registry)
	r := mln_wire.Reader {
		bytes    = frame,
		context_ = parts[:],
	}
	return mln_wire.read(&shared_source_style_type, &r)
}

// A style reaches the other side whole, and stays there until the other side
// is told to forget it.
@(test)
port__worker__worker_codec__fields__a_style_crosses_whole_until_forgotten :: proc(t: ^testing.T) {
	testkit.begin(t)
	self := Exchange {
		sender   = tables_make(.Origin),
		receiver = tables_make(.Copies),
		registry = registry(),
	}
	defer support.arc_release(self.registry)
	defer tables_destroy(&self.receiver)
	defer tables_destroy(&self.sender)
	layer_ := layer(t, FILL, 0.0)
	style_ := full_style({layer_, layer_})
	erased_evaluated_layer_release(layer_)
	read, frame, ok := exchange(&self, style_)
	delete(frame)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, read.version, 300)
	testing.expect_value(t, len(read.layers), 2)
	testing.expect(t, read.layers[0] == read.layers[1], "a layer crosses once")
	testing.expect_value(t, read.glyph_url, "https://host/{fontstack}/{range}.pbf")
	testing.expect(
		t,
		mln_style.sorted_map_equal(
			&read.global_state.global_state_map,
			&style_.global_state.global_state_map,
			mln_style.feature_value_equal,
		),
	)
	faces := read.font_faces.font_faces
	if testing.expect_value(t, len(faces), 2) {
		testing.expect_value(t, faces[0].name, "Khmer")
		testing.expect_value(t, faces[0].url, "https://host/khmer.ttf")
		testing.expect_value(t, len(faces[0].ranges), 2)
		testing.expect_value(t, faces[0].ranges[1], mln_style.Font_Face_Range{0x19e0, 0x19ff})
		// What workers don't get.
		testing.expect_value(t, faces[0].options.weight, 400)
		testing.expect_value(t, faces[0].options.italic, false)
		testing.expect_value(t, faces[1].url, "fallback")
	}

	// By key, the other side gives what it has.
	again, reference, again_ok := exchange(&self, style_)
	defer delete(reference)
	testing.expect(t, again_ok && again == read)
	support.arc_release(again)

	support.arc_release(style_)
	dead := tables_forget_dead(&self.sender)
	defer {
		for keys in dead {
			delete(keys, context.allocator)
		}
		delete(dead, context.allocator)
	}
	// The style, its layer and the layer's values.
	testing.expect_value(t, len(dead), 7)
	testing.expect_value(t, len(dead[0]), 1)
	testing.expect_value(t, support.arc_strong_count(read), 2)
	tables_forget(&self.receiver, dead)
	testing.expect_value(t, support.arc_strong_count(read), 1)
	support.arc_release(read)
	_, known := exchange_read(&self, reference[:])
	testing.expect(t, !known, "the style's key is forgotten")
}

// A layout whose bucket no layer renders can't be read, and no layer without
// a registry to find its type in.
@(test)
port__worker__worker_codec__fields__malformed_layouts_are_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := mln_wire.Reader {
		bytes = {1, 0},
	}
	_, ok := layout_result_read(Layout_Result, &r)
	testing.expect(t, !ok)
	testing.expect_value(t, string(mln_wire.reader_error(&r)), "a bucket that no layer renders")
	r = {
		bytes = {1, 1, 1, 'a', 2, 1, 'b'},
	}
	_, ok = layout_result_read(Layout_Result, &r)
	testing.expect(t, !ok)
	testing.expect_value(
		t,
		string(mln_wire.reader_error(&r)),
		"a layer without a registry to resolve its type against",
	)
}

// Before a worker reads a job, it forgets what the map side lists in its frame:
// a job sent before that names it can't be read any more.
@(test)
port__worker__worker_codec__worker_side__a_job_forgets_before_it_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, worker := map_codec_make(registry()), worker_codec_make(registry())
	defer map_codec_destroy(&map_)
	defer worker_codec_destroy(&worker)
	encode :: proc(t: ^testing.T, map_: ^Map_Codec, style_: ^Source_Style) -> Encoded {
		run := job(style_, key(1), resolved_default())
		defer job_run_destroy(&run)
		request, err := map_codec_encode_run(map_, &run)
		testing.expect(t, err == nil)
		return request
	}
	// Takes ownership of `request`; gives the error's text.
	decode :: proc(worker: ^Worker_Codec, request: Encoded) -> string {
		request := request
		defer encoded_destroy(&request)
		_, body, _ := read_job_id(request.bytes[:])
		job, err := worker_codec_decode_job(worker, body, {})
		job_destroy(&job)
		return err.? or_else ""
	}
	fill := layer(t, FILL, 0.0)
	defer erased_evaluated_layer_release(fill)
	first := support.arc_create(style_of_layers({fill}, ""), source_style_destroy)
	testing.expect_value(t, decode(&worker, encode(t, &map_, first)), "")
	named := encode(t, &map_, first)
	testing.expect_value(t, decode(&worker, encoded_clone(&named)), "")
	support.arc_release(first)
	second := support.arc_create(style_of_layers({fill}, ""), source_style_destroy)
	defer support.arc_release(second)
	testing.expect_value(t, decode(&worker, encode(t, &map_, second)), "")
	testing.expect_value(t, decode(&worker, named), "malformed: a value by a key this side doesn't know")
}

// A host keeps the data of more than its latest tile.
@(test)
port__worker__worker_codec__host__the_default_cache_keeps_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	reply: Encoded
	host := tile_worker_host_make(registry(), support.arc_closure_create(&reply, proc(env: rawptr, sent: Encoded) {
			(^^Encoded)(env)^^ = sent
		}))
	defer tile_worker_host_destroy(&host)
	map_ := map_codec_make(registry())
	defer map_codec_destroy(&map_)
	fill := layer(t, FILL, 0.0)
	style_ := support.arc_create(style_of_layers({fill}, ""), source_style_destroy)
	defer support.arc_release(style_)
	erased_evaluated_layer_release(fill)
	data := mvt_tile_create(mln_wire.shared_bytes_create(testdata("test/fixtures/map/issue12432/0-0-0.mvt")))
	defer support.arc_release(data)
	inputs := [?]Data_Input {
		Data_Input_Full{key = key(1), data = Tile_Tile_Data(support.arc_clone(data))},
		Data_Input_Full{key = key(2), data = Tile_Tile_Data(support.arc_clone(data))},
		key(1),
		key(2),
		key(3),
	}
	for input, i in inputs {
		run := job(style_, input, resolved_default())
		defer job_run_destroy(&run)
		request, err := map_codec_encode_run(&map_, &run)
		testing.expect(t, err == nil)
		tile_worker_host_handle(&host, request)
		_, _, body, ok := read_reply_header(reply.bytes[:])
		testing.expect(t, ok)
		payloads := reply.payloads
		reply.payloads = nil
		result := map_codec_decode_result(&map_, body, payloads)
		defer job_result_destroy(&result)
		encoded_destroy(&reply)
		_, laid := result.(Layout_Output)
		testing.expectf(t, laid == (i < 4), "the job %d", i)
	}
}

// What `Remote_Workers` does for lost lanes, late replies and jobs that can't
// cross, over instances whose replies the test sends.

// Instances that keep the frames they are sent. Its strong references are the
// test's and its `Worker_Instances`'.
Recorder :: struct {
	using arc:        support.Arc,
	worker_instances: Worker_Instances,
	instance_count:   int,
	// Whether a lost instance gets a new one.
	replaces:         bool,
	replaced:         int,
	posted:           [dynamic]Recorder_Posted, // Owned, with the frames.
	starts:           int,
	sink:             Reply_Sink, // Owned.
}

Recorder_Posted :: struct {
	instance: int,
	request:  Encoded, // Owned.
}

recorder_create :: proc(count: int) -> ^Recorder {
	recorder := support.arc_create(
		Recorder{instance_count = count, replaces = true, posted = make([dynamic]Recorder_Posted)},
		proc(self: ^Recorder) {
			for &posted in self.posted {
				encoded_destroy(&posted.request)
			}
			delete(self.posted)
			reply_sink_destroy(&self.sink)
		},
	)
	recorder.worker_instances = {&recorder_vtable}
	return recorder
}

@(rodata)
recorder_vtable := Worker_Instances_VTable {
	count = proc(self: ^Worker_Instances) -> int {
		return container_of(self, Recorder, "worker_instances").instance_count
	},
	post = proc(self: ^Worker_Instances, instance: int, request: Encoded) {
		append(&container_of(self, Recorder, "worker_instances").posted, Recorder_Posted{instance, request})
	},
	replace = proc(self: ^Worker_Instances, instance: int) -> bool {
		recorder := container_of(self, Recorder, "worker_instances")
		recorder.replaced += 1
		return recorder.replaces
	},
	destroy = proc(self: ^Worker_Instances) {
		support.arc_release(container_of(self, Recorder, "worker_instances"))
	},
}

// Workers whose start gives them `recorder`'s instances.
recorder_workers :: proc(recorder: ^Recorder) -> Remote_Workers {
	start := support.task_make(support.arc_clone(recorder), proc(recorder: ^^Recorder, call: ^Start_Call) {
		recorder^.starts += 1
		recorder^.sink = call.replies
		call.replies = {}
		support.arc_retain(recorder^)
		call.instances = &recorder^.worker_instances
	}, proc(recorder: ^^Recorder) {
		support.arc_release(recorder^)
	})
	return remote_workers_make(registry(), start)
}

quiet_inbox :: proc() -> Inbox {
	return inbox_make(support.arc_closure_from_proc(proc(_: rawptr) {}))
}

// A job whose reply is `Job_Result_Failed`, with a payload of 5000 bytes.
garbage_job :: proc(generation: u64) -> Job_Run {
	bytes_ := make([dynamic]u8, 5000)
	id := Job_Id_Tile {
		tile = {source = Source_Key(1), id = data_tile_id_make(0, mln_style.canonical_tile_id_make(0, 0, 0))},
		generation = generation,
	}
	return {
		id = id,
		job = Job_Raster{data = bytes_, pixels = false},
		superseded = support.arc_create(In_Flight_Superseded{}),
	}
}

// What a host replies to a copy of `request`.
reply_to :: proc(t: ^testing.T, request: ^Encoded, loc := #caller_location) -> Encoded {
	reply: Encoded
	host := tile_worker_host_make(registry(), support.arc_closure_create(&reply, proc(env: rawptr, sent: Encoded) {
			(^^Encoded)(env)^^ = sent
		}))
	defer tile_worker_host_destroy(&host)
	tile_worker_host_handle(&host, encoded_clone(request))
	testing.expect(t, len(reply.bytes) != 0, "a reply", loc = loc)
	return reply
}

// The event that the workers make of the next one in `inbox`.
receive_next :: proc(
	t: ^testing.T,
	workers: ^Tile_Workers,
	inbox: ^Inbox,
	loc := #caller_location,
) -> (
	event: Tile_Event,
	ok: bool,
) {
	arrived := inbox_next(inbox) or_else testing.fail_now(t, "an event", loc)
	remote, is_remote := arrived.(Remote_Event)
	if !is_remote {
		testing.fail_now(t, "a remote event", loc)
	}
	return tile_workers_receive(workers, remote)
}

is_failed :: proc(result: ^Job_Result, text: string) -> bool {
	failed, ok := &result.(Job_Result_Failed)
	return ok && strings.contains(failed.error.message, text)
}

// A lane takes jobs while its instance lives, counts their bytes, and takes
// each reply once.
@(test)
port__worker__worker_codec__transport__a_lane_takes_each_reply_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorder := recorder_create(2)
	defer support.arc_release(recorder)
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	remote := recorder_workers(recorder)
	defer remote_workers_destroy(&remote)
	workers := &remote.tile_workers

	// Before they start, the workers have no lanes, and discard a job.
	testing.expect_value(t, tile_workers_lanes(workers), 0)
	testing.expect_value(t, tile_workers_capacity(workers, 0), 0)
	tile_workers_submit(workers, 0, garbage_job(1), &inbox.sender)
	tile_workers_connect(workers, &inbox.sender)
	tile_workers_connect(workers, &inbox.sender)
	testing.expect_value(t, recorder.starts, 1)
	testing.expect_value(t, len(recorder.posted), 0)
	testing.expect_value(t, tile_workers_lanes(workers), 2)
	testing.expect_value(t, tile_workers_capacity(workers, 0), 2)
	testing.expect_value(t, tile_workers_capacity(workers, 1), 2)
	testing.expect_value(t, tile_workers_capacity(workers, 2), 0)
	testing.expect(t, tile_workers_caches_data(workers))

	run := garbage_job(1)
	id := run.id
	tile_workers_submit(workers, 1, run, &inbox.sender)
	tile_workers_submit(workers, 2, garbage_job(2), &inbox.sender)
	if !testing.expect_value(t, len(recorder.posted), 1) {
		return
	}
	request := &recorder.posted[0]
	testing.expect_value(t, request.instance, 1)
	testing.expect(t, len(request.request.payloads) == 1 && frame_len(&request.request) > 5000)
	sent, received := tile_workers_bytes(workers)
	testing.expect_value(t, sent, u64(frame_len(&request.request)))
	testing.expect_value(t, received, 0)

	reply := reply_to(t, &request.request)
	defer encoded_destroy(&reply)
	// One of a lane that didn't have the job, and one of no lane.
	for lane in ([]int{0, 2}) {
		reply_sink_send(&recorder.sink, lane, encoded_clone(&reply))
		_, stray := receive_next(t, workers, &inbox)
		testing.expectf(t, !stray, "a reply of lane %d", lane)
	}
	reply_sink_send(&recorder.sink, 1, encoded_clone(&reply))
	event, arrived := receive_next(t, workers, &inbox)
	answer, is_reply := event.(Tile_Event_Reply)
	if !testing.expect(t, arrived && is_reply, "the job's reply") {
		tile_event_destroy(&event)
		return
	}
	testing.expect_value(t, answer.lane, Tile_Workers_Lane(1))
	testing.expect_value(t, answer.id, id)
	_, received = tile_workers_bytes(workers)
	testing.expect_value(t, received, u64(frame_len(&reply)))
	result, decoded := tile_workers_decode(workers, answer.lane, answer.body)
	defer job_result_destroy(&result)
	testing.expect(t, decoded && !is_failed(&result, "malformed") && is_failed(&result, ""))

	reply_sink_send(&recorder.sink, 1, encoded_clone(&reply))
	_, again := receive_next(t, workers, &inbox)
	testing.expect(t, !again, "the reply again")
	_, received = tile_workers_bytes(workers)
	testing.expect_value(t, received, u64(frame_len(&reply)))
}

// A lost instance takes its jobs and the replies not yet read with it. Its lane
// goes on with a new one, or takes no jobs without.
@(test)
port__worker__worker_codec__transport__a_lost_lane_starts_afresh :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorder := recorder_create(1)
	defer support.arc_release(recorder)
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	remote := recorder_workers(recorder)
	defer remote_workers_destroy(&remote)
	workers := &remote.tile_workers
	tile_workers_connect(workers, &inbox.sender)
	tile_workers_submit(workers, 0, garbage_job(1), &inbox.sender)
	tile_workers_submit(workers, 0, garbage_job(2), &inbox.sender)
	first, second := reply_to(t, &recorder.posted[0].request), reply_to(t, &recorder.posted[1].request)
	reply_sink_send(&recorder.sink, 0, first)
	event, arrived := receive_next(t, workers, &inbox)
	unread, is_reply := event.(Tile_Event_Reply)
	testing.expect(t, arrived && is_reply)

	reply_sink_lost(&recorder.sink, 0)
	lost, told := receive_next(t, workers, &inbox)
	lane, is_lane := lost.(Tile_Workers_Lane)
	testing.expect(t, told && is_lane && lane == 0, "the lane is lost")
	testing.expect_value(t, recorder.replaced, 1)
	testing.expect_value(t, tile_workers_capacity(workers, 0), 2)
	// The lost instance's reply can't be read with the new one's tables.
	_, decoded := tile_workers_decode(workers, 0, unread.body)
	testing.expect(t, !decoded, "a reply of the lost instance")
	reply_sink_send(&recorder.sink, 0, second)
	_, late := receive_next(t, workers, &inbox)
	testing.expect(t, !late, "a late reply of the lost instance")

	// No instance takes its place: an unreadable reply loses the lane for good.
	recorder.replaces = false
	reply_sink_send(&recorder.sink, 0, {})
	lost, told = receive_next(t, workers, &inbox)
	_, is_lane = lost.(Tile_Workers_Lane)
	testing.expect(t, told && is_lane)
	testing.expect_value(t, recorder.replaced, 2)
	testing.expect_value(t, tile_workers_capacity(workers, 0), 0)
	testing.expect_value(t, tile_workers_lanes(workers), 1)
	// A lane the workers don't have can't be lost.
	reply_sink_lost(&recorder.sink, 1)
	_, told = receive_next(t, workers, &inbox)
	testing.expect(t, !told)
}

// Instances that start none leave the workers without lanes, and are destroyed
// at once.
@(test)
port__worker__worker_codec__transport__no_instances_give_no_lanes :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorder := recorder_create(0)
	defer support.arc_release(recorder)
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	remote := recorder_workers(recorder)
	defer remote_workers_destroy(&remote)
	testing.expect_value(t, support.arc_strong_count(recorder), 2)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	tile_workers_connect(&remote.tile_workers, &inbox.sender)
	testing.expect_value(t, support.arc_strong_count(recorder), 1)
	testing.expect_value(t, tile_workers_lanes(&remote.tile_workers), 0)
	testing.expect_value(
		t,
		log_capture_count(&logs, .Error, LOG_TARGET_GENERAL, "RemoteWorkers started with zero worker instances"),
		1,
	)
}

// Evaluated values without a wire form, of a line layer: a strong reference.
unknown_layer :: proc(t: ^testing.T) -> ^Erased_Evaluated_Layer {
	line := layer(t, LINE, 0.0)
	defer erased_evaluated_layer_release(line)
	unknown := support.arc_create(
		Unknown {
			style = erased_evaluated_layer_shared_style(line),
			layer_type = layer_type_entry(&test_line_features_type),
		},
		unknown_destroy,
	)
	unknown.erased_evaluated_layer = {&unknown.arc, &unknown_vtable}
	return &unknown.erased_evaluated_layer
}

// A job that can't cross fails, as one that a worker can't decode, and its lane
// goes on.
@(test)
port__worker__worker_codec__transport__a_job_that_cant_cross_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorder := recorder_create(1)
	defer support.arc_release(recorder)
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	remote := recorder_workers(recorder)
	defer remote_workers_destroy(&remote)
	workers := &remote.tile_workers
	tile_workers_connect(workers, &inbox.sender)

	unknown := unknown_layer(t)
	unknown_style := style({unknown})
	erased_evaluated_layer_release(unknown)
	run := job(unknown_style, key(1), resolved_default())
	support.arc_release(unknown_style)
	id := run.id
	tile_workers_submit(workers, 0, run, &inbox.sender)
	testing.expect_value(t, len(recorder.posted), 0)
	sent, _ := tile_workers_bytes(workers)
	testing.expect_value(t, sent, 0)
	event, arrived := inbox_next(&inbox)
	defer tile_event_destroy(&event)
	reply, is_reply := &event.(Tile_Event_Reply)
	if !testing.expect(t, arrived && is_reply, "the job's reply") {
		return
	}
	testing.expect_value(t, reply.id, id)
	testing.expect_value(t, reply.lane, Tile_Workers_Lane(0))
	result, decoded := tile_workers_decode(workers, reply.lane, reply.body)
	reply.body = {}
	defer job_result_destroy(&result)
	testing.expect(t, decoded && is_failed(&result, "can't encode: no wire form"))

	tile_workers_submit(workers, 0, garbage_job(4), &inbox.sender)
	testing.expect_value(t, len(recorder.posted), 1)
}

// A result that can't cross back becomes a failure of its job.
@(test)
port__worker__worker_codec__worker_side__a_result_that_cant_cross_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	codec := worker_codec_make(registry())
	defer worker_codec_destroy(&codec)
	unknown := unknown_layer(t)
	defer erased_evaluated_layer_release(unknown)
	buckets := layout_buckets_with_capacity(1)
	layout_buckets_add(&buckets, erase(dynamic_bucket_default(), &dynamic_bucket_type), {{"id", unknown}})
	index := support.arc_create(
		feature_index_feature_index_builder_finish(feature_index_builder_make(nil)),
		query_feature_index_destroy,
	)
	reply := Job_Reply {
		id = u64(5),
		result = Layout_Output {
			result = Layout_Result{layer_render_data = buckets, feature_index = index},
			deps = dependencies_default(),
		},
	}
	defer job_reply_destroy(&reply)
	times: Job_Times
	frame := worker_codec_encode_reply(&codec, &reply, &times)
	defer encoded_destroy(&frame)
	id, _, body, ok := read_reply_header(frame.bytes[:])
	testing.expect(t, ok && id == reply.id)
	map_ := map_codec_make(registry())
	defer map_codec_destroy(&map_)
	result := map_codec_decode_result(&map_, body, {})
	defer job_result_destroy(&result)
	testing.expect(t, is_failed(&result, "can't encode: no wire form"))
}

// A thread instance that is replaced runs what it was sent, and the new one
// takes its place.
@(test)
port__worker__worker_codec__transport__thread_instances_replace :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	remote := remote_workers(2)
	defer remote_workers_destroy(&remote)
	tile_workers_connect(&remote.tile_workers, &inbox.sender)
	codec := map_codec_make(registry())
	defer map_codec_destroy(&codec)
	testing.expect_value(t, worker_instances_count(remote.instances), 2)
	for generation in u64(1) ..= 2 {
		run := garbage_job(generation)
		defer job_run_destroy(&run)
		request, err := map_codec_encode_run(&codec, &run)
		testing.expect(t, err == nil)
		worker_instances_post(remote.instances, 1, request)
		testing.expect(t, worker_instances_replace(remote.instances, 1))
		// The old thread ended, so its reply is there.
		event, arrived := inbox_next(&inbox)
		defer tile_event_destroy(&event)
		arrival, is_remote := &event.(Remote_Event)
		if !testing.expect(t, arrived && is_remote && arrival.lane == 1) {
			return
		}
		reply, has_reply := &arrival.payload.(Encoded)
		if !testing.expect(t, has_reply) {
			return
		}
		id, _, _, ok := read_reply_header(reply.bytes[:])
		testing.expect(t, ok && id == run.id)
	}
}

// An instance whose thread can't start is reported and lost: its lane takes no
// jobs, and a frame sent to it goes nowhere.
@(test)
port__worker__worker_codec__transport__a_thread_that_cannot_start_loses_its_lane :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		run, ran := testkit.child_run(t, {#procedure})
		if ran {
			testing.expectf(t, run.exited && run.exit_code == 0, "the child printed:\n%s", run.output)
		}
		return
	}
	AGAIN :: 35 when ODIN_OS == .Darwin else 11 // `EAGAIN`
	AGAIN_TEXT :: "Try again" when ODIN_PLATFORM_SUBTARGET == .Android else "Resource temporarily unavailable"
	exhausted: testkit.Exhausted_Threads
	if !testkit.threads_exhaust(t, &exhausted) {
		return
	}
	defer testkit.threads_restore(&exhausted)

	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	remote := remote_workers(1)
	defer remote_workers_destroy(&remote)
	workers := &remote.tile_workers
	tile_workers_connect(workers, &inbox.sender)
	event, told := receive_next(t, workers, &inbox)
	lane, is_lane := event.(Tile_Workers_Lane)
	testing.expect(t, told && is_lane && lane == 0, "the lane is lost")
	testing.expect_value(t, tile_workers_capacity(workers, 0), 0)
	// One for the instance, and one for the one to take its place.
	testing.expect_value(
		t,
		log_capture_count(
			&logs,
			.Error,
			LOG_TARGET_GENERAL,
			fmt.tprintf("A tile worker's thread didn't start instance=0 error=%s (os error %d)", AGAIN_TEXT, AGAIN),
		),
		2,
	)
	worker_instances_post(remote.instances, 0, {})
	_, told = inbox_next(&inbox)
	testing.expect(t, !told, "no answer")
}
