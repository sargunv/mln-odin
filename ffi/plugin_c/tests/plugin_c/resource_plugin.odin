#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of a plugin layer's resources over the C Plugin ABI
// (`mln_plugin` + `libmaplibre_native_c`): draw resources, layout resources,
// and paint resources load through the map's file source, decode once on a
// worker (including host image decoding), reach the tile/layer, and report
// liveness through `Weak_Resource`.
//
// The library can drop a plugin after the test has its result, so a record and
// what it holds are the process allocator's (`arc.allocator`).

import "base:runtime"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// What a plugin decoded: a resource's kind and URL.
Record_Decoded :: struct {
	kind: u32,
	url:  string, // Owned, from the array's allocator.
}

// Appends a copy of the decoded resource's kind and URL.
decoded_push :: proc(decoded: ^[dynamic]Record_Decoded, cx: ^mln_plugin.Resource_Decode_Cx) {
	url := strings.clone(mln_plugin.resource_decode_cx_url(cx), decoded.allocator)
	append(decoded, Record_Decoded{mln_plugin.resource_decode_cx_kind(cx), url})
}

decoded_destroy :: proc(decoded: ^[dynamic]Record_Decoded) {
	for item in decoded {
		delete(item.url, decoded.allocator)
	}
	delete(decoded^)
	decoded^ = nil
}

// The texts are Owned, from the array's allocator.
texts_destroy :: proc(texts: ^[dynamic]Maybe(string)) {
	for item in texts {
		if text, ok := item.?; ok {
			delete(text, texts.allocator)
		}
	}
	delete(texts^)
	texts^ = nil
}

// Whether the last of `texts` is `text`.
last_text_is :: proc(texts: []Maybe(string), text: string) -> bool {
	return len(texts) > 0 && slice.last(texts) == text
}

// Returns memory from `allocator`.
string_from_utf8 :: proc(bytes_: []u8, allocator: runtime.Allocator) -> string {
	_, ok := support.utf8_validate(bytes_)
	assert(ok, "UTF-8")
	return strings.clone(string(bytes_), allocator)
}

// The text of the resource's buffer 0, or nil for no resource. Takes ownership
// of `resource`. Returns memory from `allocator`.
first_buffer_text :: proc(resource: ^mln_plugin.Loaded_Resource, allocator: runtime.Allocator) -> Maybe(string) {
	if resource == nil {
		return nil
	}
	defer mln_plugin.loaded_resource_destroy(resource)
	return string_from_utf8(mln_plugin.loaded_resource_buffer(resource, 0), allocator)
}

Seen_Tile_Resource :: struct {
	meta:          string, // Owned.
	buffer:        []u8, // Owned.
	width, height: u32,
}

// `arc` is not `using`, as an `Arc` has a field `weak` too: release
// a record with `release_record`.
Record :: struct {
	arc:                  support.Arc,
	decoded_mutex:        sync.Mutex,
	decoded:              [dynamic]Record_Decoded, // guarded by decoded_mutex; Owned.
	tile_resources_mutex: sync.Mutex,
	// What each `create_tile_resources` saw of the tile's draw resource 0.
	tile_resources:       [dynamic]Maybe(Seen_Tile_Resource), // guarded by tile_resources_mutex; Owned.
	weak_mutex:           sync.Mutex,
	// Weak handle downgraded from the loaded resource.
	weak:                 Maybe(mln_plugin.Weak_Resource), // guarded by weak_mutex; Owned.
}

// Release it with `release_record`.
record_create :: proc() -> ^Record {
	allocator := support.process_allocator()
	return support.arc_create(
		Record {
			decoded = make([dynamic]Record_Decoded, allocator),
			tile_resources = make([dynamic]Maybe(Seen_Tile_Resource), allocator),
		},
		record_destroy,
		allocator,
	)
}

// What the refcount's `destroy` runs.
record_destroy :: proc(self: ^Record) {
	decoded_destroy(&self.decoded)
	for item in self.tile_resources {
		if seen, ok := item.?; ok {
			delete(seen.meta, self.arc.allocator)
			delete(seen.buffer, self.arc.allocator)
		}
	}
	delete(self.tile_resources)
	if weak, ok := &self.weak.?; ok {
		mln_plugin.weak_resource_destroy(weak)
	}
}

// Nil is allowed; leaves nil.
release_record :: proc(record: ^^Record) {
	if record^ != nil {
		support.arc_release(&record^.arc)
	}
	record^ = nil
}

Model_Plugin :: struct {
	record: ^Record, // Strong.
}

model_plugin_destroy :: proc(plugin: ^Model_Plugin) {
	release_record(&plugin.record)
	plugin^ = {}
}

Model_Instance :: struct {
	record: ^Record, // Strong.
}

model_instance_destroy :: proc(instance: ^Model_Instance) {
	release_record(&instance.record)
	instance^ = {}
}

model_properties := [?]mln_plugin.Property_Desc {
	{
		name = "model",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Resource{default_url = "", usage = {.Draw}, kind = 3},
	},
}

model_plugin_type := mln_plugin.Layer_Plugin_Type(Model_Plugin, Model_Instance, struct {}) {
	instance_type       = &model_instance_type,
	desc                = model_plugin_desc,
	create_instance     = model_plugin_create_instance,
	build_tile_geometry = model_plugin_build_tile_geometry,
	decode_resource     = model_plugin_decode_resource,
	destroy             = model_plugin_destroy,
}

model_plugin_desc :: proc(plugin: ^Model_Plugin) -> mln_plugin.Layer_Desc {
	return {name = "org.maplibre.test-model-layer", input = .Geometry_Tiles, properties = model_properties[:]}
}

model_plugin_create_instance :: proc(
	plugin: ^Model_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Model_Instance,
	err: mln_plugin.Error,
) {
	return {record = support.arc_clone(plugin.record)}, nil
}

model_plugin_decode_resource :: proc(
	plugin: ^Model_Plugin,
	cx: ^mln_plugin.Resource_Decode_Cx,
	out: ^mln_plugin.Resource_Builder,
) -> (
	err: mln_plugin.Error,
) {
	{
		sync.guard(&plugin.record.decoded_mutex)
		decoded_push(&plugin.record.decoded, cx)
	}
	_ = mln_plugin.resource_builder_add_buffer(out, transmute([]u8)string("car+tex")) or_return
	_ = mln_plugin.resource_builder_add_buffer(out, transmute([]u8)string("verts")) or_return
	_ = mln_plugin.resource_builder_add_encoded_image(
		out,
		mln_plugin.resource_decode_cx_bytes(cx),
		.Straight,
	) or_return
	return nil
}

model_plugin_build_tile_geometry :: proc(
	plugin: ^Model_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	_out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	for feature in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		info := mln_plugin.tile_build_cx_load_feature(cx, feature) or_return
		mln_plugin.loaded_feature_info_destroy(&info)
		_ = mln_plugin.tile_build_cx_eval_draw_resource(cx, 0, 0, true) or_return
	}
	return nil
}

@(rodata)
model_instance_type := mln_plugin.Layer_Instance_Type(Model_Instance, struct {}) {
	evaluate              = model_instance_evaluate,
	create_tile_resources = model_instance_create_tile_resources,
	destroy               = model_instance_destroy,
}

model_instance_evaluate :: proc(instance: ^Model_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

model_instance_create_tile_resources :: proc(
	instance: ^Model_Instance,
	cx: ^mln_plugin.Tile_Cx,
	_previous: ^struct{},
) -> (
	resources: Maybe(struct {}),
	err: mln_plugin.Error,
) {
	record := instance.record
	model: Maybe(Seen_Tile_Resource)
	if resource := mln_plugin.tile_cx_resource(cx, 0); resource != nil {
		defer mln_plugin.loaded_resource_destroy(resource)
		{
			sync.guard(&record.weak_mutex)
			weak, weak_err := mln_plugin.loaded_resource_downgrade(resource)
			assert(weak_err == nil, "downgrade")
			if old, held := &record.weak.?; held {
				mln_plugin.weak_resource_destroy(old)
			}
			record.weak = weak
		}
		meta := string_from_utf8(mln_plugin.loaded_resource_buffer(resource, 0), record.arc.allocator)
		buf := slice.clone(mln_plugin.loaded_resource_buffer(resource, 1), record.arc.allocator)
		w, h: u32
		if img, has_image := mln_plugin.loaded_resource_image(resource, 0); has_image {
			w, h = img.width, img.height
		}
		model = Seen_Tile_Resource{meta, buf, w, h}
	}
	sync.guard(&record.tile_resources_mutex)
	append(&record.tile_resources, model)
	no_resources: struct{}
	return no_resources, nil
}

// Minimal valid 1x1 RGBA8 PNG (red pixel `[255, 0, 0, 255]`).
@(rodata)
png_1x1_red := [?]u8 {
	0x89,
	0x50,
	0x4E,
	0x47,
	0x0D,
	0x0A,
	0x1A,
	0x0A,
	0x00,
	0x00,
	0x00,
	0x0D,
	0x49,
	0x48,
	0x44,
	0x52,
	0x00,
	0x00,
	0x00,
	0x01,
	0x00,
	0x00,
	0x00,
	0x01,
	0x08,
	0x06,
	0x00,
	0x00,
	0x00,
	0x1F,
	0x15,
	0xC4,
	0x89,
	0x00,
	0x00,
	0x00,
	0x0D,
	0x49,
	0x44,
	0x41,
	0x54,
	0x78,
	0x9C,
	0x63,
	0xF8,
	0xCF,
	0xC0,
	0xF0,
	0x1F,
	0x00,
	0x05,
	0x00,
	0x01,
	0xFF,
	0x89,
	0x99,
	0x3D,
	0x1D,
	0x00,
	0x00,
	0x00,
	0x00,
	0x49,
	0x45,
	0x4E,
	0x44,
	0xAE,
	0x42,
	0x60,
	0x82,
}

// A temporary directory that holds the file `name`. Free it with
// `testkit.temp_dir_destroy`.
assets_make :: proc(name: string, contents: []u8) -> testkit.Temp_Dir {
	assets, dir_err := testkit.temp_dir_make()
	assert(dir_err == nil, "tempdir")
	path := strings.concatenate({assets.path, "/", name}, context.temp_allocator)
	write_err := os.write_entire_file(path, contents)
	assert(write_err == nil, "write asset")
	return assets
}

// Expects one decode, of the resource `url`. The mutex of `decoded` is held.
expect_decoded :: proc(
	t: ^testing.T,
	decoded: []Record_Decoded,
	kind: u32,
	url: string,
	message := "",
	loc := #caller_location,
) {
	testing.expectf(
		t,
		len(decoded) == 1 && decoded[0].kind == kind && decoded[0].url == url,
		"expected one decode of (%d, %s), got %v: %s",
		kind,
		url,
		decoded,
		message,
		loc = loc,
	)
}

@(test)
resource_plugin__a_still_image_draws_with_the_file_a_feature_names_through_the_c_abi :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	assets := assets_make("car.png", png_1x1_red[:])
	defer testkit.temp_dir_destroy(&assets)

	record := record_create()
	defer release_record(&record)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_layer(
		&builder,
		Model_Plugin{record = support.arc_clone(record)},
		&model_plugin_type,
	)
	expect_ok(register_err, "register_layer")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_with_asset_path(&registry, 64, 64, assets.path)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(
		&host,
		`{
  "version": 8,
  "center": [0, 0],
  "zoom": 0,
  "sources": {
    "points": {
      "type": "geojson",
      "data": {
        "type": "FeatureCollection",
        "features": [
          { "type": "Feature", "properties": { "kind": "car" },
            "geometry": { "type": "Point", "coordinates": [0, 0] } },
          { "type": "Feature", "properties": { "kind": "car" },
            "geometry": { "type": "Point", "coordinates": [10, 10] } }
        ]
      }
    }
  },
  "layers": [
    { "id": "models", "type": "org.maplibre.test-model-layer", "source": "points",
      "layout": { "model": ["match", ["get", "kind"], "car", "asset://car.png", ""] } }
  ]
}`,
	)

	// A still image waits for the resource, so its tile draws with it.
	c_map_host_render_still(&host)
	{
		sync.guard(&record.decoded_mutex)
		expect_decoded(t, record.decoded[:], 3, "asset://car.png", "one decode for every feature and tile")
	}
	{
		sync.guard(&record.tile_resources_mutex)
		if !testing.expect(t, len(record.tile_resources) > 0, "a tile's resources were created") do return
		last := slice.last(record.tile_resources[:])
		seen, ok := last.?
		testing.expectf(
			t,
			ok && seen.meta == "car+tex" && string(seen.buffer) == "verts" && seen.width == 1 && seen.height == 1,
			"expected (car+tex, verts, 1, 1), got %v",
			last,
		)
	}
	weak: mln_plugin.Weak_Resource
	defer mln_plugin.weak_resource_destroy(&weak)
	{
		sync.guard(&record.weak_mutex)
		recorded, ok := &record.weak.?
		if !testing.expect(t, ok, "weak handle recorded") do return
		weak = mln_plugin.weak_resource_clone(recorded)
	}
	testing.expect(t, mln_plugin.weak_resource_is_alive(&weak), "tiles still hold the model")

	// Without the source, no tile holds the model anymore, so `weak_resource_is_alive` turns false.
	c_map_host_set_style_json(&host, `{ "version": 8, "sources": {}, "layers": [] }`)
	c_map_host_render_still(&host)
	testing.expect(t, !mln_plugin.weak_resource_is_alive(&weak), "model released once no tile holds it")
}

Layout_Record :: struct {
	using arc:          support.Arc,
	decoded_mutex:      sync.Mutex,
	decoded:            [dynamic]Record_Decoded, // guarded by decoded_mutex; Owned.
	layout_bytes_mutex: sync.Mutex,
	layout_bytes:       [dynamic]Maybe(string), // guarded by layout_bytes_mutex; Owned.
	draw_meta_mutex:    sync.Mutex,
	draw_meta:          [dynamic]Maybe(string), // guarded by draw_meta_mutex; Owned.
}

// Release it with `support.arc_release`.
layout_record_create :: proc() -> ^Layout_Record {
	allocator := support.process_allocator()
	return support.arc_create(
		Layout_Record {
			decoded = make([dynamic]Record_Decoded, allocator),
			layout_bytes = make([dynamic]Maybe(string), allocator),
			draw_meta = make([dynamic]Maybe(string), allocator),
		},
		layout_record_destroy,
		allocator,
	)
}

// What the refcount's `destroy` runs.
layout_record_destroy :: proc(self: ^Layout_Record) {
	decoded_destroy(&self.decoded)
	texts_destroy(&self.layout_bytes)
	texts_destroy(&self.draw_meta)
}

Layout_Plugin :: struct {
	record: ^Layout_Record, // Strong.
}

layout_plugin_destroy :: proc(plugin: ^Layout_Plugin) {
	support.arc_release(plugin.record)
	plugin^ = {}
}

Layout_Instance :: struct {
	record: ^Layout_Record, // Strong.
}

layout_instance_destroy :: proc(instance: ^Layout_Instance) {
	support.arc_release(instance.record)
	instance^ = {}
}

layout_properties := [?]mln_plugin.Property_Desc {
	{
		name = "model",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Resource{default_url = "", usage = {.Layout, .Draw}, kind = 5},
	},
}

layout_plugin_type := mln_plugin.Layer_Plugin_Type(Layout_Plugin, Layout_Instance, struct {}) {
	instance_type       = &layout_instance_type,
	desc                = layout_plugin_desc,
	create_instance     = layout_plugin_create_instance,
	build_tile_geometry = layout_plugin_build_tile_geometry,
	decode_resource     = layout_plugin_decode_resource,
	destroy             = layout_plugin_destroy,
}

layout_plugin_desc :: proc(plugin: ^Layout_Plugin) -> mln_plugin.Layer_Desc {
	return {name = "org.maplibre.test-layout-model-layer", input = .Geometry_Tiles, properties = layout_properties[:]}
}

layout_plugin_create_instance :: proc(
	plugin: ^Layout_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Layout_Instance,
	err: mln_plugin.Error,
) {
	return {record = support.arc_clone(plugin.record)}, nil
}

// `prefix` and the resource's text. Returns temp memory.
prefixed_text :: proc(cx: ^mln_plugin.Resource_Decode_Cx, prefix: string) -> (bytes_: []u8, err: mln_plugin.Error) {
	contents := mln_plugin.resource_decode_cx_bytes(cx)
	if _, ok := support.utf8_validate(contents); !ok {
		return nil, mln_plugin.error_invalid_argument("not UTF-8")
	}
	return transmute([]u8)strings.concatenate({prefix, string(contents)}, context.temp_allocator), nil
}

layout_plugin_decode_resource :: proc(
	plugin: ^Layout_Plugin,
	cx: ^mln_plugin.Resource_Decode_Cx,
	out: ^mln_plugin.Resource_Builder,
) -> (
	err: mln_plugin.Error,
) {
	{
		sync.guard(&plugin.record.decoded_mutex)
		decoded_push(&plugin.record.decoded, cx)
	}
	layout := prefixed_text(cx, "lay:") or_return
	mln_plugin.resource_builder_set_layout(out, layout) or_return
	draw := prefixed_text(cx, "drw:") or_return
	_ = mln_plugin.resource_builder_add_buffer(out, draw) or_return
	return nil
}

layout_plugin_build_tile_geometry :: proc(
	plugin: ^Layout_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	record := plugin.record
	for feature in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		info := mln_plugin.tile_build_cx_load_feature(cx, feature) or_return
		mln_plugin.loaded_feature_info_destroy(&info)
		_ = mln_plugin.tile_build_cx_eval_draw_resource(cx, 0, 0, true) or_return
		resource := mln_plugin.tile_build_cx_eval_layout_resource(cx, 0, 0, true) or_return
		main_text: Maybe(string)
		if r, ok := resource.?; ok {
			main_text = string_from_utf8(r.bytes, record.arc.allocator)
		}
		if sync.guard(&record.layout_bytes_mutex) {
			append(&record.layout_bytes, main_text)
		}
		// The record keeps `text` as long as the plugin lives.
		if text, ok := main_text.?; ok {
			mln_plugin.tile_geometry_builder_set_metadata(out, transmute([]u8)text) or_return
		}
	}
	return nil
}

@(rodata)
layout_instance_type := mln_plugin.Layer_Instance_Type(Layout_Instance, struct {}) {
	evaluate              = layout_instance_evaluate,
	create_tile_resources = layout_instance_create_tile_resources,
	destroy               = layout_instance_destroy,
}

layout_instance_evaluate :: proc(instance: ^Layout_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

layout_instance_create_tile_resources :: proc(
	instance: ^Layout_Instance,
	cx: ^mln_plugin.Tile_Cx,
	_previous: ^struct{},
) -> (
	resources: Maybe(struct {}),
	err: mln_plugin.Error,
) {
	record := instance.record
	meta := first_buffer_text(mln_plugin.tile_cx_resource(cx, 0), record.arc.allocator)
	sync.guard(&record.draw_meta_mutex)
	append(&record.draw_meta, meta)
	no_resources: struct{}
	return no_resources, nil
}

@(test)
resource_plugin__layout_resources_cross_the_c_abi :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	assets := assets_make("car.txt", transmute([]u8)string("car"))
	defer testkit.temp_dir_destroy(&assets)

	record := layout_record_create()
	defer support.arc_release(record)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_layer(
		&builder,
		Layout_Plugin{record = support.arc_clone(record)},
		&layout_plugin_type,
	)
	expect_ok(register_err, "register_layer")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_with_asset_path(&registry, 64, 64, assets.path)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(
		&host,
		`{
  "version": 8,
  "center": [0, 0],
  "zoom": 0,
  "sources": {
    "points": {
      "type": "geojson",
      "data": {
        "type": "FeatureCollection",
        "features": [
          { "type": "Feature", "properties": { "kind": "car" },
            "geometry": { "type": "Point", "coordinates": [0, 0] } }
        ]
      }
    }
  },
  "layers": [
    { "id": "models", "type": "org.maplibre.test-layout-model-layer", "source": "points",
      "layout": { "model": ["match", ["get", "kind"], "car", "asset://car.txt", ""] } }
  ]
}`,
	)

	c_map_host_render_still(&host)
	{
		sync.guard(&record.decoded_mutex)
		expect_decoded(t, record.decoded[:], 5, "asset://car.txt")
	}
	{
		sync.guard(&record.layout_bytes_mutex)
		testing.expectf(t, last_text_is(record.layout_bytes[:], "lay:car"), "got %v", record.layout_bytes)
	}
	{
		sync.guard(&record.draw_meta_mutex)
		testing.expectf(t, last_text_is(record.draw_meta[:], "drw:car"), "got %v", record.draw_meta)
	}
}

Paint_Record :: struct {
	using arc:        support.Arc,
	decoded_mutex:    sync.Mutex,
	decoded:          [dynamic]Record_Decoded, // guarded by decoded_mutex; Owned.
	seen_paint_mutex: sync.Mutex,
	seen_paint:       [dynamic]Maybe(string), // guarded by seen_paint_mutex; Owned.
}

// Release it with `support.arc_release`.
paint_record_create :: proc() -> ^Paint_Record {
	allocator := support.process_allocator()
	return support.arc_create(
		Paint_Record {
			decoded = make([dynamic]Record_Decoded, allocator),
			seen_paint = make([dynamic]Maybe(string), allocator),
		},
		paint_record_destroy,
		allocator,
	)
}

// What the refcount's `destroy` runs.
paint_record_destroy :: proc(self: ^Paint_Record) {
	decoded_destroy(&self.decoded)
	texts_destroy(&self.seen_paint)
}

Paint_Resource_Plugin :: struct {
	record: ^Paint_Record, // Strong.
}

paint_resource_plugin_destroy :: proc(plugin: ^Paint_Resource_Plugin) {
	support.arc_release(plugin.record)
	plugin^ = {}
}

Paint_Resource_Instance :: struct {
	record: ^Paint_Record, // Strong.
}

paint_resource_instance_destroy :: proc(instance: ^Paint_Resource_Instance) {
	support.arc_release(instance.record)
	instance^ = {}
}

paint_properties := [?]mln_plugin.Property_Desc {
	{
		name = "model",
		scope = .Paint,
		default = mln_plugin.Property_Default_Resource{default_url = "", usage = {.Draw}, kind = 21},
	},
}

paint_resource_plugin_type := mln_plugin.Layer_Plugin_Type(Paint_Resource_Plugin, Paint_Resource_Instance, struct {}) {
	instance_type   = &paint_resource_instance_type,
	desc            = paint_resource_plugin_desc,
	create_instance = paint_resource_plugin_create_instance,
	decode_resource = paint_resource_plugin_decode_resource,
	destroy         = paint_resource_plugin_destroy,
}

paint_resource_plugin_desc :: proc(plugin: ^Paint_Resource_Plugin) -> mln_plugin.Layer_Desc {
	return {name = "org.maplibre.test-paint-resource-layer", input = .Frame, properties = paint_properties[:]}
}

paint_resource_plugin_create_instance :: proc(
	plugin: ^Paint_Resource_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Paint_Resource_Instance,
	err: mln_plugin.Error,
) {
	return {record = support.arc_clone(plugin.record)}, nil
}

paint_resource_plugin_decode_resource :: proc(
	plugin: ^Paint_Resource_Plugin,
	cx: ^mln_plugin.Resource_Decode_Cx,
	out: ^mln_plugin.Resource_Builder,
) -> (
	err: mln_plugin.Error,
) {
	{
		sync.guard(&plugin.record.decoded_mutex)
		decoded_push(&plugin.record.decoded, cx)
	}
	paint := prefixed_text(cx, "paint:") or_return
	_ = mln_plugin.resource_builder_add_buffer(out, paint) or_return
	return nil
}

@(rodata)
paint_resource_instance_type := mln_plugin.Layer_Instance_Type(Paint_Resource_Instance, struct {}) {
	evaluate = paint_resource_instance_evaluate,
	prepare  = paint_resource_instance_prepare,
	destroy  = paint_resource_instance_destroy,
}

paint_resource_instance_evaluate :: proc(
	instance: ^Paint_Resource_Instance,
	_cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

paint_resource_instance_prepare :: proc(
	instance: ^Paint_Resource_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	_out: ^mln_plugin.Draws,
) {
	record := instance.record
	paint := first_buffer_text(mln_plugin.prepare_cx_paint_resource(cx, 0), record.arc.allocator)
	sync.guard(&record.seen_paint_mutex)
	append(&record.seen_paint, paint)
}

@(test)
resource_plugin__paint_resources_cross_the_c_abi :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	assets := assets_make("puck.txt", transmute([]u8)string("puck"))
	defer testkit.temp_dir_destroy(&assets)

	record := paint_record_create()
	defer support.arc_release(record)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_layer(
		&builder,
		Paint_Resource_Plugin{record = support.arc_clone(record)},
		&paint_resource_plugin_type,
	)
	expect_ok(register_err, "register_layer")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_with_asset_path(&registry, 64, 64, assets.path)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(
		&host,
		`{
  "version": 8,
  "center": [0, 0],
  "zoom": 0,
  "sources": {},
  "layers": [
    { "id": "puck", "type": "org.maplibre.test-paint-resource-layer",
      "paint": { "model": "asset://puck.txt" } }
  ]
}`,
	)

	c_map_host_render_still(&host)
	{
		sync.guard(&record.decoded_mutex)
		expect_decoded(t, record.decoded[:], 21, "asset://puck.txt")
	}
	{
		sync.guard(&record.seen_paint_mutex)
		testing.expectf(t, last_text_is(record.seen_paint[:], "paint:puck"), "got %v", record.seen_paint)
	}
}

Prepared_Entry :: struct {
	draw:   Maybe(string), // Owned.
	pixels: Maybe([]u8), // Owned.
}

Composed_Record :: struct {
	using arc:                support.Arc,
	build_count_mutex:        sync.Mutex,
	build_count:              int, // guarded by build_count_mutex
	layout_image_names_mutex: sync.Mutex,
	layout_image_names:       [dynamic]Maybe(string), // guarded by layout_image_names_mutex; Owned.
	prepared_mutex:           sync.Mutex,
	prepared:                 [dynamic]Prepared_Entry, // guarded by prepared_mutex; Owned.
}

// Release it with `support.arc_release`.
composed_record_create :: proc() -> ^Composed_Record {
	allocator := support.process_allocator()
	return support.arc_create(
		Composed_Record {
			layout_image_names = make([dynamic]Maybe(string), allocator),
			prepared = make([dynamic]Prepared_Entry, allocator),
		},
		composed_record_destroy,
		allocator,
	)
}

// What the refcount's `destroy` runs.
composed_record_destroy :: proc(self: ^Composed_Record) {
	texts_destroy(&self.layout_image_names)
	for entry in self.prepared {
		if text, ok := entry.draw.?; ok {
			delete(text, self.arc.allocator)
		}
		if pixels, ok := entry.pixels.?; ok {
			delete(pixels, self.arc.allocator)
		}
	}
	delete(self.prepared)
}

Composed_Plugin :: struct {
	record: ^Composed_Record, // Strong.
}

composed_plugin_destroy :: proc(plugin: ^Composed_Plugin) {
	support.arc_release(plugin.record)
	plugin^ = {}
}

Composed_Instance :: struct {
	record: ^Composed_Record, // Strong.
}

composed_instance_destroy :: proc(instance: ^Composed_Instance) {
	support.arc_release(instance.record)
	instance^ = {}
}

composed_properties := [?]mln_plugin.Property_Desc {
	{
		name = "model",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Resource{default_url = "", usage = {.Layout, .Draw}, kind = 9},
	},
}

composed_plugin_type := mln_plugin.Layer_Plugin_Type(Composed_Plugin, Composed_Instance, struct {}) {
	instance_type       = &composed_instance_type,
	desc                = composed_plugin_desc,
	create_instance     = composed_plugin_create_instance,
	build_tile_geometry = composed_plugin_build_tile_geometry,
	decode_resource     = composed_plugin_decode_resource,
	destroy             = composed_plugin_destroy,
}

composed_plugin_desc :: proc(plugin: ^Composed_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = "org.maplibre.test-layout-and-style-image-layer",
		input = .Geometry_Tiles,
		properties = composed_properties[:],
		reads_style_images = true,
	}
}

composed_plugin_create_instance :: proc(
	plugin: ^Composed_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Composed_Instance,
	err: mln_plugin.Error,
) {
	return {record = support.arc_clone(plugin.record)}, nil
}

composed_plugin_decode_resource :: proc(
	plugin: ^Composed_Plugin,
	cx: ^mln_plugin.Resource_Decode_Cx,
	out: ^mln_plugin.Resource_Builder,
) -> (
	err: mln_plugin.Error,
) {
	mln_plugin.resource_builder_set_layout(out, mln_plugin.resource_decode_cx_bytes(cx)) or_return
	_ = mln_plugin.resource_builder_add_buffer(out, transmute([]u8)string("composed-mesh")) or_return
	return nil
}

composed_plugin_build_tile_geometry :: proc(
	plugin: ^Composed_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	record := plugin.record
	{
		sync.guard(&record.build_count_mutex)
		record.build_count += 1
	}
	for i in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		info := mln_plugin.tile_build_cx_load_feature(cx, i) or_return
		mln_plugin.loaded_feature_info_destroy(&info)
		_ = mln_plugin.tile_build_cx_eval_draw_resource(cx, 0, 0, true) or_return
		resource := mln_plugin.tile_build_cx_eval_layout_resource(cx, 0, 0, true) or_return
		image_name: Maybe(string)
		// Until the record takes it.
		defer if name, ok := image_name.?; ok {
			delete(name, record.arc.allocator)
		}
		if r, ok := resource.?; ok {
			image_name = string_from_utf8(r.bytes, record.arc.allocator)
		}
		if name, ok := image_name.?; ok {
			mln_plugin.tile_build_cx_depend_on_image(cx, name) or_return
			mln_plugin.tile_geometry_builder_set_metadata(out, transmute([]u8)name) or_return
		}
		sync.guard(&record.layout_image_names_mutex)
		append(&record.layout_image_names, image_name)
		image_name = nil
	}
	return nil
}

@(rodata)
composed_instance_type := mln_plugin.Layer_Instance_Type(Composed_Instance, struct {}) {
	evaluate = composed_instance_evaluate,
	prepare  = composed_instance_prepare,
	destroy  = composed_instance_destroy,
}

composed_instance_evaluate :: proc(
	instance: ^Composed_Instance,
	_cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

composed_instance_prepare :: proc(
	instance: ^Composed_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	_out: ^mln_plugin.Draws,
) {
	record := instance.record
	tile := mln_plugin.prepare_cx_tile(cx, 0)
	if tile == nil {
		return
	}
	draw := first_buffer_text(mln_plugin.tile_resource(tile, 0), record.arc.allocator)
	pixels: Maybe([]u8)
	if borrowed := mln_plugin.prepare_cx_style_image_pixels(cx, "badge-icon"); borrowed != nil {
		pixels = slice.clone(borrowed, record.arc.allocator)
	}
	sync.guard(&record.prepared_mutex)
	append(&record.prepared, Prepared_Entry{draw, pixels})
}

// Expects that the last frame drew the composed mesh and saw `expected_pixels`.
expect_last_prepared :: proc(t: ^testing.T, record: ^Composed_Record, expected_pixels: []u8, loc := #caller_location) {
	sync.guard(&record.prepared_mutex)
	if !testing.expect(t, len(record.prepared) > 0, "a frame was prepared", loc = loc) do return
	last := slice.last(record.prepared[:])
	pixels, has_pixels := last.pixels.?
	testing.expectf(
		t,
		last.draw == "composed-mesh" && has_pixels && slice.equal(pixels, expected_pixels),
		"expected (composed-mesh, %v), got %v",
		expected_pixels,
		last,
		loc = loc,
	)
}

@(test)
resource_plugin__layout_resources_compose_with_reads_style_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	assets := assets_make("manifest.txt", transmute([]u8)string("badge-icon"))
	defer testkit.temp_dir_destroy(&assets)

	record := composed_record_create()
	defer support.arc_release(record)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_layer(
		&builder,
		Composed_Plugin{record = support.arc_clone(record)},
		&composed_plugin_type,
	)
	expect_ok(register_err, "register_layer")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_with_asset_path(&registry, 64, 64, assets.path)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(
		&host,
		`{
  "version": 8,
  "center": [0, 0],
  "zoom": 0,
  "sources": {
    "points": {
      "type": "geojson",
      "data": {
        "type": "FeatureCollection",
        "features": [
          { "type": "Feature", "properties": {},
            "geometry": { "type": "Point", "coordinates": [0, 0] } }
        ]
      }
    }
  },
  "layers": [
    { "id": "composed", "type": "org.maplibre.test-layout-and-style-image-layer", "source": "points",
      "layout": { "model": "asset://manifest.txt" } }
  ]
}`,
	)

	px_v1 := [?]u8{10, 20, 30, 255}
	c_map_host_set_style_image(&host, "badge-icon", 1, 1, px_v1[:], 1.0, false)
	c_map_host_render_still(&host)

	{
		sync.guard(&record.layout_image_names_mutex)
		testing.expectf(
			t,
			last_text_is(record.layout_image_names[:], "badge-icon"),
			"build_tile_geometry must observe resolved layout resources even when reads_style_images is true, got %v",
			record.layout_image_names,
		)
	}
	expect_last_prepared(t, record, px_v1[:])
	builds_v1: int
	{
		sync.guard(&record.build_count_mutex)
		builds_v1 = record.build_count
	}

	// Same-size update exposes new pixels in prepare() without forcing relayout.
	px_v2 := [?]u8{90, 80, 70, 255}
	c_map_host_set_style_image(&host, "badge-icon", 1, 1, px_v2[:], 1.0, false)
	c_map_host_render_still(&host)
	expect_last_prepared(t, record, px_v2[:])

	// Changing dimensions of the depended style image must trigger tile relayout
	// (still seeing the resolved layout resource) and expose the new pixels.
	px_v3 := [?]u8 {
		1,
		2,
		3,
		255,
		4,
		5,
		6,
		255, // row 0
		7,
		8,
		9,
		255,
		10,
		11,
		12,
		255, // row 1
	}
	c_map_host_set_style_image(&host, "badge-icon", 2, 2, px_v3[:], 1.0, false)
	c_map_host_render_still(&host)
	{
		sync.guard(&record.build_count_mutex)
		testing.expect(
			t,
			record.build_count > builds_v1,
			"changing depended style image dimensions must trigger relayout",
		)
	}
	{
		sync.guard(&record.layout_image_names_mutex)
		testing.expectf(
			t,
			last_text_is(record.layout_image_names[:], "badge-icon"),
			"got %v",
			record.layout_image_names,
		)
	}
	expect_last_prepared(t, record, px_v3[:])
}
