#+test
#+private file
package mln_engine

// End-to-end integration tests for dynamic layer types, dynamic source types,
// and `Registry_Builder` dynamic registration hooks.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import glam "mln:third_party/glam"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// -- What the tests share --

// A locked value, which a test and its layers' callbacks share. What `value`
// owns comes from the block's allocator, `arc.allocator`.
Shared_Mutex :: struct($T: typeid) {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	value:     T, // guarded by mutex. Owned.
	destroy_t: proc(value: ^T), // nil: `T` owns nothing.
}

// Takes ownership of `value`; release the result with `support.arc_release`.
@(require_results)
shared_mutex_create :: proc(value: $T, destroy_t: proc(value: ^T) = nil) -> ^Shared_Mutex(T) {
	return support.arc_create(Shared_Mutex(T){value = value, destroy_t = destroy_t}, proc(self: ^Shared_Mutex(T)) {
		if self.destroy_t != nil {
			self.destroy_t(&self.value)
		}
	})
}

// Ends the test without `ok`.
require :: proc(t: ^testing.T, ok: bool, what: string, loc := #caller_location) {
	if !ok {
		testing.fail_now(t, what, loc)
	}
}

// An error ends the test with its text.
expect_no_error :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// A builder with the built-in functions. Use it up with
// `registry_builder_build`.
@(require_results)
builder_with_builtins :: proc(t: ^testing.T, loc := #caller_location) -> Registry_Builder {
	builder := registry_builder_make()
	err := mln_style.register_builtin_functions(&builder.functions)
	require(t, err == nil, "the builtin functions register", loc)
	return builder
}

// An error ends the test. Takes ownership of `layer_type`.
add_dynamic_layer_type :: proc(
	t: ^testing.T,
	builder: ^Registry_Builder,
	layer_type: ^Dynamic_Layer_Type,
	loc := #caller_location,
) {
	err := registry_builder_add_dynamic_layer_type(builder, layer_type)
	require(t, err == nil, "the dynamic layer type registers", loc)
}

// A layer type that doesn't report its content's elevation; an error ends the
// test. Takes ownership of what `properties` own.
@(require_results)
style_layer_type :: proc(
	t: ^testing.T,
	name: string,
	source: mln_style.Source_Kind,
	properties: []mln_style.Dynamic_Property_Desc,
	loc := #caller_location,
) -> ^mln_style.Dynamic_Style_Layer_Type {
	style_layer, err := mln_style.dynamic_style_layer_type_create(
		mln_style.Dynamic_Layer_Desc {
			info = mln_style.Layer_Type_Info{name = name, source = source, from_json = true},
			properties = slice.clone_to_dynamic(properties),
			reports_content_elevation = false,
		},
	)
	require(t, err == nil, "the dynamic style layer type", loc)
	return style_layer
}

// The style that the JSON text describes; an error ends the test. A strong
// reference; release it with `support.arc_release`.
@(require_results)
style_from :: proc(
	t: ^testing.T,
	registry: ^Registry,
	json_: string,
	loc := #caller_location,
) -> ^mln_style.Shared_Style {
	style, err := mln_style.style_from_json(registry.style, json_)
	expect_no_error(t, err, loc)
	return mln_style.shared_style_create(style)
}

// A transform that constrains the height only, resized to `size` and moved to
// `camera` at once. Free it with `transform_destroy`.
@(require_results)
transform_at :: proc(
	t: ^testing.T,
	size: mln_style.Size,
	camera: Camera_Options = {},
	loc := #caller_location,
) -> Transform {
	transform := transform_make(.Height_Only)
	expect_no_error(t, transform_resize(&transform, size), loc)
	camera := camera
	transform_jump_to(&transform, &camera)
	return transform
}

// Shares `style` and copies the view of the transform. Hand it to `frame_of` or
// `try_frame_of`, or free it with `update_parameters_destroy`.
@(require_results)
parameters_of :: proc(style: ^mln_style.Shared_Style, transform: ^Transform, mode: Map_Mode) -> Update_Parameters {
	return update_parameters(support.arc_clone(style), view_clone(&transform.state.view), mode)
}

// Draws a frame of `parameters`, whose update goes before this returns. Takes
// ownership of `parameters`; free the events with
// `test_renderer_events_destroy`.
@(require_results)
frame_of :: proc(renderer: ^Test_Renderer, parameters: Update_Parameters) -> [dynamic]Renderer_Event {
	update := support.arc_create(parameters, update_parameters_destroy)
	defer support.arc_release(update)
	return test_renderer_frame(renderer, update)
}

// As `frame_of`, for a frame that may fail.
@(require_results)
try_frame_of :: proc(
	renderer: ^Test_Renderer,
	parameters: Update_Parameters,
) -> (
	rendered: bool,
	events: [dynamic]Renderer_Event,
) {
	update := support.arc_create(parameters, update_parameters_destroy)
	defer support.arc_release(update)
	return test_renderer_try_frame(renderer, update)
}

// A copy of the text, which must be UTF-8. Returns memory from `allocator`.
@(require_results)
text_of :: proc(bytes_: []u8, allocator: runtime.Allocator) -> string {
	_, valid := support.utf8_validate(bytes_)
	assert(valid, "the bytes are UTF-8")
	return strings.clone(string(bytes_), allocator)
}

// The bytes of `cx` as text, or an error with `message` if they aren't UTF-8.
// Borrowed: valid while `cx` is.
@(require_results)
decoded_text :: proc(cx: ^mln_plugin.Resource_Decode_Cx, message: string) -> (text: string, err: mln_plugin.Error) {
	bytes_ := mln_plugin.resource_decode_cx_bytes(cx)
	if _, valid := support.utf8_validate(bytes_); !valid {
		return "", mln_plugin.error_invalid_argument(message)
	}
	return string(bytes_), nil
}

// The text in the resource's first buffer, or nil without a resource. Takes
// ownership of `resource`; the text is from `allocator`.
@(require_results)
buffer_text :: proc(resource: ^mln_plugin.Loaded_Resource, allocator: runtime.Allocator) -> Maybe(string) {
	if resource == nil {
		return nil
	}
	defer mln_plugin.loaded_resource_destroy(resource)
	return text_of(mln_plugin.loaded_resource_buffer(resource, 0), allocator)
}

// Loads the feature and frees its description.
load_feature :: proc(cx: ^mln_plugin.Tile_Build_Cx, index: int) -> (err: mln_plugin.Error) {
	info := mln_plugin.tile_build_cx_load_feature(cx, index) or_return
	mln_plugin.loaded_feature_info_destroy(&info)
	return nil
}

texts_destroy :: proc(texts: ^[dynamic]Maybe(string)) {
	for text in texts {
		if owned, ok := text.?; ok {
			delete(owned, texts.allocator)
		}
	}
	delete(texts^)
	texts^ = nil
}

expect_last_text :: proc(
	t: ^testing.T,
	texts: []Maybe(string),
	expected: Maybe(string),
	message: string,
	loc := #caller_location,
) {
	testing.expectf(
		t,
		len(texts) != 0 && texts[len(texts) - 1] == expected,
		"%s: the texts are %v, not ending in %v",
		message,
		texts,
		expected,
		loc = loc,
	)
}

// A file's kind and its URL.
Model_Probe_Decoded :: struct {
	kind: u32,
	url:  string, // Owned, from the list's allocator.
}

push_decoded :: proc(decoded: ^[dynamic]Model_Probe_Decoded, cx: ^mln_plugin.Resource_Decode_Cx) {
	append(
		decoded,
		Model_Probe_Decoded {
			kind = mln_plugin.resource_decode_cx_kind(cx),
			url = strings.clone(mln_plugin.resource_decode_cx_url(cx), decoded.allocator),
		},
	)
}

decoded_destroy :: proc(decoded: ^[dynamic]Model_Probe_Decoded) {
	for entry in decoded {
		delete(entry.url, decoded.allocator)
	}
	delete(decoded^)
	decoded^ = nil
}

expect_decoded_once :: proc(
	t: ^testing.T,
	decoded: []Model_Probe_Decoded,
	kind: u32,
	url: string,
	loc := #caller_location,
) {
	testing.expectf(
		t,
		len(decoded) == 1 && decoded[0] == Model_Probe_Decoded{kind, url},
		"decoded %v, not (%d, %s)",
		decoded,
		kind,
		url,
		loc = loc,
	)
}

// A copy of `bytes` as a response's body.
@(require_results)
body_of :: proc(text: string) -> Data {
	return mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)text))
}

// Applies `edit` to a copy of `style`, which takes its place. Takes ownership
// of `edit`.
edit_style :: proc(t: ^testing.T, style: ^^mln_style.Shared_Style, edit: mln_style.Edit, loc := #caller_location) {
	next_style := mln_style.style_clone(&style^.style)
	expect_no_error(t, mln_style.style_apply(&next_style, edit), loc)
	support.arc_release(style^)
	style^ = mln_style.shared_style_create(next_style)
}

// A style image whose bitmap of `size` holds `pixels`.
@(require_results)
style_image_of :: proc(
	t: ^testing.T,
	id: string,
	size: mln_style.Size,
	pixels: []u8,
	pixel_ratio: f32,
	sdf: bool,
	loc := #caller_location,
) -> ^mln_style.Style_Image {
	bitmap := mln_style.bitmap_image_make(mln_style.Premultiplied, size)
	require(t, len(bitmap.data) == len(pixels), "the pixels fill the image", loc)
	copy(bitmap.data[:], pixels)
	image, err := mln_style.style_image_make(strings.clone(id), bitmap, pixel_ratio, sdf, {}, {}, nil, nil, nil)
	expect_no_error(t, err, loc)
	return support.arc_create(image, mln_style.style_image_destroy)
}

// Adds the id of each image that an event reports missing. Takes ownership of
// `events`.
push_missing_images :: proc(ids: ^[dynamic]string, events: [dynamic]Renderer_Event) {
	defer test_renderer_events_destroy(events)
	for event in events {
		if id, missing := event.(string); missing {
			append(ids, strings.clone(id, ids.allocator))
		}
	}
}

strings_destroy :: proc(list: ^[dynamic]string) {
	for text in list {
		delete(text, list.allocator)
	}
	delete(list^)
	list^ = nil
}

// -- Dynamic Source_Kind.None layer (e.g., animated overlay / puck) --

// Made by `overlay_probe_default`.
Overlay_Probe :: struct {
	evaluate_times:   [dynamic]Maybe(time.Tick), // Owned.
	prepare_variants: [dynamic]mln_gfx.Projection_Variant, // Owned.
	repaint_until:    Maybe(time.Tick),
}

@(require_results)
overlay_probe_default :: proc() -> Overlay_Probe {
	return {
		evaluate_times = make([dynamic]Maybe(time.Tick)),
		prepare_variants = make([dynamic]mln_gfx.Projection_Variant),
	}
}

overlay_probe_destroy :: proc(self: ^Overlay_Probe) {
	delete(self.evaluate_times)
	delete(self.prepare_variants)
	self^ = {}
}

Overlay_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	probe:                 ^Shared_Mutex(Overlay_Probe), // Strong.
}

overlay_handler_destroy :: proc(self: ^Overlay_Handler) {
	support.arc_release(self.probe)
}

Overlay_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	probe:                  ^Shared_Mutex(Overlay_Probe), // Strong.
	allocator:              runtime.Allocator, // the box's
}

overlay_instance_destroy :: proc(self: ^Overlay_Instance) {
	support.arc_release(self.probe)
	self^ = {}
}

@(rodata)
overlay_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = overlay_handler_create_instance,
}

// Takes ownership of `probe`, a strong reference.
@(require_results)
overlay_handler_create :: proc(probe: ^Shared_Mutex(Overlay_Probe)) -> ^Dynamic_Layer_Handler {
	self := support.arc_create(Overlay_Handler{probe = probe}, overlay_handler_destroy)
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &overlay_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

overlay_handler_create_instance :: proc(
	handler: ^Dynamic_Layer_Handler,
	_values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := container_of(handler, Overlay_Handler, "dynamic_layer_handler")
	instance := new(Overlay_Instance, allocator)
	instance^ = {
		dynamic_layer_instance = {vtable = &overlay_instance_vtable},
		probe = support.arc_clone(self.probe),
		allocator = allocator,
	}
	return &instance.dynamic_layer_instance
}

@(rodata)
overlay_instance_vtable := Dynamic_Layer_Instance_VTable {
	evaluate = overlay_instance_evaluate,
	prepare = overlay_instance_prepare,
	destroy = proc(instance: ^Dynamic_Layer_Instance) {
		self := container_of(instance, Overlay_Instance, "dynamic_layer_instance")
		allocator := self.allocator
		overlay_instance_destroy(self)
		free(self, allocator)
	},
}

overlay_instance_evaluate :: proc(instance: ^Dynamic_Layer_Instance, cx: ^Dynamic_Evaluate_Cx) -> Evaluation {
	self := container_of(instance, Overlay_Instance, "dynamic_layer_instance")
	now := cx.parameters.now
	sync.mutex_guard(&self.probe.mutex)
	probe := &self.probe.value
	append(&probe.evaluate_times, now)
	evaluation := EVALUATION_TRANSLUCENT
	evaluation.repaint = Repaint_Idle{}
	at, has_time := now.?
	until, has_deadline := probe.repaint_until.?
	if has_time && has_deadline && time.tick_diff(at, until) > 0 {
		evaluation.repaint = Repaint_Now{}
	}
	return evaluation
}

overlay_instance_prepare :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	_tiles: []Dynamic_Frame_Tile,
	_out: ^Draws,
) {
	self := container_of(instance, Overlay_Instance, "dynamic_layer_instance")
	sync.mutex_guard(&self.probe.mutex)
	append(&self.probe.value.prepare_variants, cx.base.projection_variant)
}

// -- Dynamic Geometry Source + Dynamic Geometry Layer --

// The caller owns the data: free it with `tile_tile_data_destroy`.
@(require_results)
single_point_tile_data :: proc(radius: f64) -> Tile_Tile_Data {
	props := mln_style.sorted_map_make(string, mln_style.Feature_Value, proc(key: ^string) {
		delete(key^)
	}, proc(value: ^mln_style.Feature_Value) {
		mln_style.feature_value_destroy(value)
	})
	mln_style.sorted_map_insert(&props, strings.clone("r"), radius)
	feature := Geo_Json_Feature {
		geometry   = geo_types.Geometry(i16)(geo_types.point_make(i16(4096), i16(4096))),
		properties = mln_style.shared_property_map_create(props),
		id         = u64(1),
		destroy_p  = mln_style.shared_property_map_release,
	}
	return Tile_Tile_Data(shared_geo_json_features_create(slice.clone_to_dynamic([]Geo_Json_Feature{feature})))
}

// Made by `source_probe_default`.
Source_Probe :: struct {
	options_seen: [dynamic]string, // Owned.
	tiles_served: int,
}

@(require_results)
source_probe_default :: proc() -> Source_Probe {
	return {options_seen = make([dynamic]string)}
}

source_probe_destroy :: proc(self: ^Source_Probe) {
	strings_destroy(&self.options_seen)
	self^ = {}
}

// What a stub source's provider captures.
Stub_Provider :: struct {
	probe:  ^Shared_Mutex(Source_Probe), // Strong; may be nil.
	radius: f64,
}

// Takes ownership of `probe`, a strong reference, or nil.
register_stub_geometry_source :: proc(
	t: ^testing.T,
	builder: ^Registry_Builder,
	name: string,
	probe: ^Shared_Mutex(Source_Probe),
	loc := #caller_location,
) {
	create_source :: proc(
		env: rawptr,
		_id: string,
		json_: string,
		allocator: runtime.Allocator,
	) -> (
		options: Tile_Source_Options,
		provider: support.Closure(proc(env: rawptr, request: Tile_Request)),
		err: Maybe(string),
	) {
		probe := (^^Shared_Mutex(Source_Probe))(env)^
		radius := 10.0
		if parsed, parse_err := serde_json.from_str(json_, context.temp_allocator); parse_err == nil {
			if member, ok := serde_json.value_get(parsed, "radius"); ok {
				radius = serde_json.value_as_f64(member) or_else 10.0
			}
		}
		if probe != nil {
			sync.mutex_guard(&probe.mutex)
			append(&probe.value.options_seen, strings.clone(json_, probe.arc.allocator))
		}
		options = TILE_SOURCE_OPTIONS_DEFAULT
		options.tile_size = 512
		options.zoom_range = mln_style.Range(u8) {
			min = 0,
			max = 1,
		}
		provider = support.closure_create(
			Stub_Provider{probe = support.arc_clone(probe) if probe != nil else nil, radius = radius},
			provide_tile,
			proc(env: ^Stub_Provider) {
				support.arc_release(env.probe)
			},
			allocator,
		)
		return options, provider, nil
	}
	provide_tile :: proc(env: rawptr, request: Tile_Request) {
		self := (^Stub_Provider)(env)
		if self.probe != nil {
			sync.mutex_guard(&self.probe.mutex)
			self.probe.value.tiles_served += 1
		}
		tile_request_respond(request, Tile_Payload(Tile_Payload_Geometry{single_point_tile_data(self.radius)}))
	}
	type, err := tile_source_type_register_json(
		builder,
		name,
		.Geometry,
		support.closure_create(probe, create_source, proc(env: ^^Shared_Mutex(Source_Probe)) {
				support.arc_release(env^)
			}),
	)
	expect_no_error(t, err, loc)
	tile_source_type_destroy(&type)
}

// Made by `geom_layer_probe_default`.
Geom_Layer_Probe :: struct {
	buckets_built:          int,
	tiles_created:          int,
	prepared_metadata_lens: [dynamic]int, // Owned.
	hits_checked:           int,
}

@(require_results)
geom_layer_probe_default :: proc() -> Geom_Layer_Probe {
	return {prepared_metadata_lens = make([dynamic]int)}
}

geom_layer_probe_destroy :: proc(self: ^Geom_Layer_Probe) {
	delete(self.prepared_metadata_lens)
	self^ = {}
}

Geom_Layer_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	probe:                 ^Shared_Mutex(Geom_Layer_Probe), // Strong.
}

geom_layer_handler_destroy :: proc(self: ^Geom_Layer_Handler) {
	support.arc_release(self.probe)
}

Geom_Layer_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	probe:                  ^Shared_Mutex(Geom_Layer_Probe), // Strong.
	allocator:              runtime.Allocator, // the box's
}

geom_layer_instance_destroy :: proc(self: ^Geom_Layer_Instance) {
	support.arc_release(self.probe)
	self^ = {}
}

@(rodata)
geom_layer_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = geom_layer_handler_create_instance,
	build_bucket    = geom_layer_handler_build_bucket,
}

// Takes ownership of `probe`, a strong reference.
@(require_results)
geom_layer_handler_create :: proc(probe: ^Shared_Mutex(Geom_Layer_Probe)) -> ^Dynamic_Layer_Handler {
	self := support.arc_create(Geom_Layer_Handler{probe = probe}, geom_layer_handler_destroy)
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &geom_layer_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

geom_layer_handler_create_instance :: proc(
	handler: ^Dynamic_Layer_Handler,
	_values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := container_of(handler, Geom_Layer_Handler, "dynamic_layer_handler")
	instance := new(Geom_Layer_Instance, allocator)
	instance^ = {
		dynamic_layer_instance = {vtable = &geom_layer_instance_vtable},
		probe = support.arc_clone(self.probe),
		allocator = allocator,
	}
	return &instance.dynamic_layer_instance
}

take_binders :: proc(bucket: ^Dynamic_Bucket, cx: ^Dynamic_Build_Cx) {
	layer_binders_destroy(&bucket.binders)
	bucket.binders = dynamic_build_cx_take_binders(cx)
}

geom_layer_handler_build_bucket :: proc(
	handler: ^Dynamic_Layer_Handler,
	cx: ^Dynamic_Build_Cx,
) -> (
	bucket: Dynamic_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	self := container_of(handler, Geom_Layer_Handler, "dynamic_layer_handler")
	layer := dynamic_build_cx_source_layer(cx) or_return
	defer tile_layer_destroy(&layer)
	selected := cx.selected_features
	fmt.assertf(len(selected) == 1, "selected %v", selected)
	for feature_index in selected {
		feature, feature_err := tile_layer_feature(&layer, feature_index)
		assert(feature_err == nil, "selected feature exists")
		defer tile_data_feature_destroy(&feature)
		geometry, geometry_err := mln_style.geometry_tile_feature_geometries(&feature.geometry_tile_feature)
		assert(geometry_err == nil, "valid geometry")
		dynamic_build_cx_populate_binders(cx, feature_index, &feature.geometry_tile_feature, 3)
		dynamic_build_cx_index_feature(cx, feature_index, geometry)
	}
	bucket = dynamic_bucket_default()
	take_binders(&bucket, cx)
	append(&bucket.ranges, draw_range_indexes(0))
	append(&bucket.metadata, 1, 2, 3, 4)
	bucket.max_elevation = 0.0
	dynamic_bucket_add_vertices(&bucket, slice.clone_to_dynamic([]u8{0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1}), 3, 4)
	dynamic_bucket_add_indexes(&bucket, slice.clone_to_dynamic([]u16{0, 1, 2}))
	sync.mutex_guard(&self.probe.mutex)
	self.probe.value.buckets_built += 1
	return bucket, true, nil
}

@(rodata)
geom_layer_instance_vtable := Dynamic_Layer_Instance_VTable {
	evaluate = geom_layer_instance_evaluate,
	tile = geom_layer_instance_tile,
	prepare = geom_layer_instance_prepare,
	hit = geom_layer_instance_hit,
	destroy = proc(instance: ^Dynamic_Layer_Instance) {
		self := container_of(instance, Geom_Layer_Instance, "dynamic_layer_instance")
		allocator := self.allocator
		geom_layer_instance_destroy(self)
		free(self, allocator)
	},
}

geom_layer_instance_evaluate :: proc(instance: ^Dynamic_Layer_Instance, _cx: ^Dynamic_Evaluate_Cx) -> Evaluation {
	return EVALUATION_TRANSLUCENT
}

geom_layer_instance_tile :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Tile_Cx,
	tile: ^Dynamic_Frame_Tile,
	previous: support.Erased,
) -> support.Erased {
	self := container_of(instance, Geom_Layer_Instance, "dynamic_layer_instance")
	previous := previous
	defer support.erased_destroy(&previous)
	_ = cx.base.projection_variant
	geometry, ok := tile.data.(Dynamic_Tile_Data_Geometry)
	assert(ok, "expected geometry tile data")
	if sync.mutex_guard(&self.probe.mutex) {
		self.probe.value.tiles_created += 1
	}
	return support.erased_make(len(geometry.bucket.metadata))
}

geom_layer_instance_prepare :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	tiles: []Dynamic_Frame_Tile,
	_out: ^Draws,
) {
	self := container_of(instance, Geom_Layer_Instance, "dynamic_layer_instance")
	sync.mutex_guard(&self.probe.mutex)
	for &tile in tiles {
		state := dynamic_prepare_cx_tile_state(cx, dynamic_frame_tile_id(&tile))
		if length, ok := &state.(int); ok {
			append(&self.probe.value.prepared_metadata_lens, length^)
		}
	}
}

geom_layer_instance_hit :: proc(
	instance: ^Dynamic_Layer_Instance,
	_values: ^Dynamic_Layer_Values,
	_region: ^Query_Region,
	_feature: ^mln_style.Geometry_Tile_Feature,
	_geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	_feature_state: ^mln_style.Feature_State,
) -> Hit {
	self := container_of(instance, Geom_Layer_Instance, "dynamic_layer_instance")
	sync.mutex_guard(&self.probe.mutex)
	self.probe.value.hits_checked += 1
	return Hit_In_Place{}
}

// Draws a frame, which must not fail, and returns its report's repaint.
render_frame :: proc(
	t: ^testing.T,
	renderer: ^Test_Renderer,
	style: ^mln_style.Shared_Style,
	transform: ^Transform,
	mode: Map_Mode,
	time_point: Maybe(time.Tick),
	loc := #caller_location,
) -> Repaint {
	parameters := parameters_of(style, transform, mode)
	parameters.time_point = time_point
	parameters.fade_duration = time.Duration(0)
	events := frame_of(renderer, parameters)
	defer test_renderer_events_destroy(events)
	repaint: Maybe(Repaint)
	for &event in events {
		if finished, is := &event.(Renderer_Event_Render_Frame_Finished); is {
			testing.expectf(t, finished.error == nil, "frame failed: %v", finished.error, loc = loc)
			repaint = finished.repaint
			break
		}
	}
	reported, ok := repaint.?
	require(t, ok, "the frame's report", loc)
	return reported
}

@(test)
render__tests__dynamic_plugins__registry_builder_tracks_and_deduplicates_dynamic_types_and_rejects_source_kind_none :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	style_layer := style_layer_type(t, "test:reg-layer", .None, {})
	engine_layer := dynamic_layer_type_create(
		Dynamic_Layer_Config{style = style_layer},
		overlay_handler_create(shared_mutex_create(overlay_probe_default(), overlay_probe_destroy)),
	)

	registers :: proc(builder: ^Registry_Builder, name: string, kind: mln_style.Source_Kind) -> bool {
		type, err := tile_source_type_register(builder, name, kind)
		defer tile_source_type_destroy(&type)
		return err == nil
	}

	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	testing.expect(t, !registers(&builder, "test:none-src", .None))
	testing.expect(t, !registry_builder_has_layer_type(&builder, "test:reg-layer"))
	testing.expect(t, !registry_builder_has_source_type(&builder, "test:reg-src"))

	add_dynamic_layer_type(t, &builder, support.arc_clone(engine_layer))
	require(t, registers(&builder, "test:reg-src", .Geometry), "the source type registers")
	testing.expect(t, registry_builder_has_layer_type(&builder, "test:reg-layer"))
	testing.expect(t, registry_builder_has_source_type(&builder, "test:reg-src"))

	// Duplicate registrations are rejected.
	testing.expect(t, registry_builder_add_dynamic_layer_type(&builder, engine_layer) != nil)
	testing.expect(t, !registers(&builder, "test:reg-src", .Geometry))
}

@(test)
render__tests__dynamic_plugins__dynamic_overlay_layer_receives_time_point_and_signals_repaints_through_renderer :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	probe := shared_mutex_create(overlay_probe_default(), overlay_probe_destroy)
	defer support.arc_release(probe)
	t0 := start_time()
	until := time.tick_add(t0, 200 * time.Millisecond)
	if sync.mutex_guard(&probe.mutex) {
		probe.value.repaint_until = until
	}

	style_layer := style_layer_type(
		t,
		"test:dyn-overlay",
		.None,
		{
			{
				name = strings.clone("pulse"),
				scope = .Paint,
				data_driven = false,
				default = f32(1.0),
				attribute = nil,
				paint_lays_out = false,
				resource = nil,
				transitions = true,
			},
		},
	)
	engine_layer := dynamic_layer_type_create(
		Dynamic_Layer_Config{style = style_layer},
		overlay_handler_create(support.arc_clone(probe)),
	)

	builder := builder_with_builtins(t)
	add_dynamic_layer_type(t, &builder, engine_layer)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{"version":8,"transition":{"duration":0},"sources":{},"layers":[{"id":"ov","type":"test:dyn-overlay","paint":{"pulse":2}}]}`,
	)
	defer support.arc_release(style)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	repaint_0 := render_frame(t, &renderer, style, &transform, .Continuous, t0)
	testing.expectf(
		t,
		repaint_0 == Repaint(Repaint_Now{}),
		"before deadline should request repaint, got %v",
		repaint_0,
	)
	repaint_1 := render_frame(t, &renderer, style, &transform, .Continuous, until)
	testing.expectf(
		t,
		repaint_1 == Repaint(Repaint_Idle{}),
		"at deadline should stop requesting repaint, got %v",
		repaint_1,
	)

	sync.mutex_guard(&probe.mutex)
	recorded := &probe.value
	testing.expectf(
		t,
		slice.equal(recorded.evaluate_times[:], []Maybe(time.Tick){t0, until}),
		"the times are %v",
		recorded.evaluate_times,
	)
	testing.expectf(
		t,
		slice.equal(recorded.prepare_variants[:], []mln_gfx.Projection_Variant{.Mercator, .Mercator}),
		"the variants are %v",
		recorded.prepare_variants,
	)
}

@(test)
render__tests__dynamic_plugins__dynamic_geometry_source_and_layer_deliver_tiles_build_buckets_and_prepare :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	src_probe := shared_mutex_create(source_probe_default(), source_probe_destroy)
	defer support.arc_release(src_probe)
	layer_probe := shared_mutex_create(geom_layer_probe_default(), geom_layer_probe_destroy)
	defer support.arc_release(layer_probe)

	style_layer := style_layer_type(
		t,
		"test:dyn-geom-layer",
		.Geometry,
		{
			{
				name = strings.clone("dot-radius"),
				scope = .Paint,
				data_driven = true,
				default = f32(4.0),
				attribute = "a_radius",
				paint_lays_out = false,
				resource = nil,
				transitions = true,
			},
		},
	)
	engine_layer := dynamic_layer_type_create(
		Dynamic_Layer_Config{style = style_layer},
		geom_layer_handler_create(support.arc_clone(layer_probe)),
	)

	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:dyn-geom-src", support.arc_clone(src_probe))
	add_dynamic_layer_type(t, &builder, engine_layer)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "sources": { "s": { "type": "test:dyn-geom-src", "radius": 14 } },
                "layers": [{
                    "id": "dots",
                    "type": "test:dyn-geom-layer",
                    "source": "s",
                    "source-layer": "pts",
                    "paint": { "dot-radius": ["get", "r"] }
                }]
            }`,
	)
	defer support.arc_release(style)

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	// Drive frames + local worker pool until tile delivery, bucket build, and prepare run.
	for _ in 0 ..< 4 {
		render_frame(t, &renderer, style, &transform, .Continuous, nil)
		pool_run_all(&pool_)
	}

	if sync.mutex_guard(&src_probe.mutex) {
		saw_radius := false
		for options in src_probe.value.options_seen {
			saw_radius ||= strings.contains(options, `"radius":14`)
		}
		testing.expectf(t, saw_radius, "the options are %v", src_probe.value.options_seen)
		testing.expect(t, src_probe.value.tiles_served >= 1, "Tile_Source_Type provider must serve tile requests")
	}
	sync.mutex_guard(&layer_probe.mutex)
	testing.expect(
		t,
		layer_probe.value.buckets_built >= 1,
		"Dynamic_Layer_Handler's build_bucket must run on delivered geometry",
	)
	testing.expect(t, layer_probe.value.tiles_created >= 1, "Dynamic_Layer_Instance's tile must create per-tile state")
	testing.expect(
		t,
		slice.contains(layer_probe.value.prepared_metadata_lens[:], 4),
		"Dynamic_Layer_Instance's prepare must read tile state back",
	)
}

// -- A plugin layer's draw resources --

// Made by `model_probe_default`.
Model_Probe :: struct {
	decoded:        [dynamic]Model_Probe_Decoded, // Owned.
	// What each `create_tile_resources` saw of the tile's draw resource 0.
	tile_resources: [dynamic]Maybe(string), // Owned.
	// Weak handles recorded when tiles saw their resources, to verify when
	// those are released.
	weak_handles:   [dynamic]mln_plugin.Weak_Resource, // Owned.
}

@(require_results)
model_probe_default :: proc() -> Model_Probe {
	return {
		decoded = make([dynamic]Model_Probe_Decoded),
		tile_resources = make([dynamic]Maybe(string)),
		weak_handles = make([dynamic]mln_plugin.Weak_Resource),
	}
}

model_probe_destroy :: proc(self: ^Model_Probe) {
	decoded_destroy(&self.decoded)
	texts_destroy(&self.tile_resources)
	support.destroy_list(&self.weak_handles, mln_plugin.weak_resource_destroy)
	self^ = {}
}

Model_Plugin :: struct {
	probe: ^Shared_Mutex(Model_Probe), // Strong.
}

model_plugin_destroy :: proc(self: ^Model_Plugin) {
	support.arc_release(self.probe)
	self^ = {}
}

Model_Instance :: struct {
	probe: ^Shared_Mutex(Model_Probe), // Strong.
}

model_instance_destroy :: proc(self: ^Model_Instance) {
	support.arc_release(self.probe)
	self^ = {}
}

model_properties := [?]mln_plugin.Property_Desc {
	{
		name = "model",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Resource{default_url = "", usage = {.Draw}, kind = 0},
	},
}

model_plugin_type := mln_plugin.Layer_Plugin_Type(Model_Plugin, Model_Instance, struct {}) {
	instance_type       = &model_instance_type,
	desc                = model_plugin_desc,
	create_instance     = model_plugin_create_instance,
	decode_resource     = model_plugin_decode_resource,
	build_tile_geometry = model_plugin_build_tile_geometry,
	destroy             = model_plugin_destroy,
}

model_plugin_desc :: proc(_plugin: ^Model_Plugin) -> mln_plugin.Layer_Desc {
	desc: mln_plugin.Layer_Desc
	desc.name = "test:model"
	desc.input = .Geometry_Tiles
	desc.properties = model_properties[:]
	return desc
}

model_plugin_create_instance :: proc(
	plugin: ^Model_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Model_Instance,
	err: mln_plugin.Error,
) {
	return Model_Instance{probe = support.arc_clone(plugin.probe)}, nil
}

model_plugin_decode_resource :: proc(
	plugin: ^Model_Plugin,
	cx: ^mln_plugin.Resource_Decode_Cx,
	out: ^mln_plugin.Resource_Builder,
) -> (
	err: mln_plugin.Error,
) {
	if sync.mutex_guard(&plugin.probe.mutex) {
		push_decoded(&plugin.probe.value.decoded, cx)
	}
	text := decoded_text(cx, "not UTF-8") or_return
	_ = mln_plugin.resource_builder_add_buffer(out, transmute([]u8)text) or_return
	return nil
}

model_plugin_build_tile_geometry :: proc(
	_plugin: ^Model_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	_out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	for feature in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		load_feature(cx, feature) or_return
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

model_instance_evaluate :: proc(_instance: ^Model_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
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
	probe := instance.probe
	resource := mln_plugin.tile_cx_resource(cx, 0)
	if resource != nil {
		weak, weak_err := mln_plugin.loaded_resource_downgrade(resource)
		assert(weak_err == nil, "downgrade")
		sync.mutex_guard(&probe.mutex)
		append(&probe.value.weak_handles, weak)
	}
	model := buffer_text(resource, probe.arc.allocator)
	sync.mutex_guard(&probe.mutex)
	append(&probe.value.tile_resources, model)
	no_resources: struct{}
	return no_resources, nil
}

// Draws frames of `style` with `file_source` until the renderer's work
// settles, and returns the last frame's mode.
@(require_results)
render_until_settled :: proc(
	t: ^testing.T,
	renderer: ^Test_Renderer,
	pool_: ^Pool,
	style: ^mln_style.Shared_Style,
	transform: ^Transform,
	file_source: ^File_Source,
	loc := #caller_location,
) -> Render_Mode {
	mode: Maybe(Render_Mode)
	for _ in 0 ..< 8 {
		parameters := parameters_of(style, transform, .Continuous)
		parameters.fade_duration = time.Duration(0)
		parameters.file_source = file_source_retain(file_source)
		events := frame_of(renderer, parameters)
		for &event in events {
			if finished, is := &event.(Renderer_Event_Render_Frame_Finished); is {
				mode = finished.mode
			}
		}
		test_renderer_events_destroy(events)
		pool_run_all(pool_)
	}
	last, ok := mode.?
	require(t, ok, "a frame", loc)
	return last
}

@(test)
render__tests__dynamic_plugins__a_draw_resource_loads_after_its_tile_draws_and_remakes_the_tiles_resources :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	probe := shared_mutex_create(model_probe_default(), model_probe_destroy)
	defer support.arc_release(probe)
	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:model-src", nil)
	plugin_err := registry_builder_add_layer_plugin(
		&builder,
		Model_Plugin{probe = support.arc_clone(probe)},
		&model_plugin_type,
	)
	require(t, plugin_err == nil, "the layer plugin registers")
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)
	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "sources": { "s": { "type": "test:model-src", "radius": 14 } },
                "layers": [{
                    "id": "models",
                    "type": "test:model",
                    "source": "s",
                    "source-layer": "pts",
                    "layout": { "model": ["concat", "https://example.com/", ["to-string", ["get", "r"]], ".glb"] }
                }]
            }`,
	)
	defer support.arc_release(style)

	stub := stub_file_source_create(.Manual)
	defer support.arc_release(stub)
	requests := shared_mutex_create(make([dynamic]string), strings_destroy)
	defer support.arc_release(requests)
	stub_file_source_set_response(
		stub,
		.Plugin,
		support.closure_create(support.arc_clone(requests), proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				recorded := (^^Shared_Mutex([dynamic]string))(env)^
				if sync.mutex_guard(&recorded.mutex) {
					append(&recorded.value, strings.clone(resource.url, recorded.arc.allocator))
				}
				return response_ok(body_of("car"))
			}, proc(env: ^^Shared_Mutex([dynamic]string)) {
				support.arc_release(env^)
			}),
	)
	file_source := &stub.file_source

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	// The tile draws while its file loads, and the map hasn't loaded yet.
	mode := render_until_settled(t, &renderer, &pool_, style, &transform, file_source)
	if sync.mutex_guard(&probe.mutex) {
		tile_resources := probe.value.tile_resources
		testing.expectf(
			t,
			len(tile_resources) != 0 && tile_resources[0] == nil,
			"the tile draws before its file arrives: %v",
			tile_resources,
		)
	}
	testing.expect_value(t, mode, Render_Mode.Partial)

	stub_file_source_respond_to_all(stub)
	mode = render_until_settled(t, &renderer, &pool_, style, &transform, file_source)
	if sync.mutex_guard(&probe.mutex) {
		recorded := &probe.value
		if sync.mutex_guard(&requests.mutex) {
			testing.expectf(
				t,
				slice.equal(requests.value[:], []string{"https://example.com/14.glb"}),
				"the requests are %v",
				requests.value,
			)
		}
		expect_decoded_once(t, recorded.decoded[:], 0, "https://example.com/14.glb")
		expect_last_text(t, recorded.tile_resources[:], "car", "the tile's resources are made again")
		handles := recorded.weak_handles[:]
		testing.expect(
			t,
			len(handles) != 0 && mln_plugin.weak_resource_is_alive(&handles[len(handles) - 1]),
			"tile still holds the resource",
		)
	}
	testing.expect_value(t, mode, Render_Mode.Full)

	// Clearing the style lets go of the tile and releases the resource
	// synchronously on the render thread, before the workers destroy what is
	// deferred to them.
	empty_style := style_from(t, registry, `{ "version": 8, "sources": {}, "layers": [] }`)
	defer support.arc_release(empty_style)
	parameters := parameters_of(empty_style, &transform, .Continuous)
	parameters.fade_duration = time.Duration(0)
	parameters.file_source = file_source_retain(file_source)
	test_renderer_events_destroy(frame_of(&renderer, parameters))
	sync.mutex_guard(&probe.mutex)
	handles := probe.value.weak_handles[:]
	testing.expect(
		t,
		len(handles) != 0 && !mln_plugin.weak_resource_is_alive(&handles[len(handles) - 1]),
		"resource drops synchronously on the same frame before workers drain deferred drops",
	)
}

@(test)
render__tests__dynamic_plugins__literal_match_over_file_url_is_trusted :: proc(t: ^testing.T) {
	testkit.begin(t)
	probe_match := shared_mutex_create(model_probe_default(), model_probe_destroy)
	defer support.arc_release(probe_match)
	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:model-src-match", nil)
	plugin_err := registry_builder_add_layer_plugin(
		&builder,
		Model_Plugin{probe = support.arc_clone(probe_match)},
		&model_plugin_type,
	)
	require(t, plugin_err == nil, "the layer plugin registers")
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "sources": { "s": { "type": "test:model-src-match", "radius": 14 } },
                "layers": [{
                    "id": "models",
                    "type": "test:model",
                    "source": "s",
                    "source-layer": "pts",
                    "layout": {
                        "model": ["match", ["get", "r"], 14, "file:///models/car.glb", "file:///models/fallback.glb"]
                    }
                }]
            }`,
	)
	defer support.arc_release(style)

	stub := stub_file_source_create(.Synchronous)
	defer support.arc_release(stub)
	stub_file_source_set_response(stub, .Plugin, {
		call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
			return response_ok(body_of(resource.url))
		},
	})
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	mode := render_until_settled(t, &renderer, &pool_, style, &transform, &stub.file_source)
	testing.expect_value(t, mode, Render_Mode.Full)
	sync.mutex_guard(&probe_match.mutex)
	expect_last_text(
		t,
		probe_match.value.tile_resources[:],
		"file:///models/car.glb",
		"style-authored match over file:// literals must be allowed",
	)
}

// -- Layout resources --

// Made by `layout_model_probe_default`.
Layout_Model_Probe :: struct {
	decoded:        [dynamic]Model_Probe_Decoded, // Owned.
	seen_in_layout: [dynamic]Maybe(string), // Owned.
	seen_in_draw:   [dynamic]Maybe(string), // Owned.
}

@(require_results)
layout_model_probe_default :: proc() -> Layout_Model_Probe {
	return {
		decoded = make([dynamic]Model_Probe_Decoded),
		seen_in_layout = make([dynamic]Maybe(string)),
		seen_in_draw = make([dynamic]Maybe(string)),
	}
}

layout_model_probe_destroy :: proc(self: ^Layout_Model_Probe) {
	decoded_destroy(&self.decoded)
	texts_destroy(&self.seen_in_layout)
	texts_destroy(&self.seen_in_draw)
	self^ = {}
}

Layout_Model_Plugin :: struct {
	probe: ^Shared_Mutex(Layout_Model_Probe), // Strong.
}

layout_model_plugin_destroy :: proc(self: ^Layout_Model_Plugin) {
	support.arc_release(self.probe)
	self^ = {}
}

Layout_Model_Instance :: struct {
	probe: ^Shared_Mutex(Layout_Model_Probe), // Strong.
}

layout_model_instance_destroy :: proc(self: ^Layout_Model_Instance) {
	support.arc_release(self.probe)
	self^ = {}
}

layout_model_properties := [?]mln_plugin.Property_Desc {
	{
		name = "model",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Resource{default_url = "", usage = {.Layout, .Draw}, kind = 9},
	},
}

layout_model_plugin_type := mln_plugin.Layer_Plugin_Type(Layout_Model_Plugin, Layout_Model_Instance, struct {}) {
	instance_type       = &layout_model_instance_type,
	desc                = layout_model_plugin_desc,
	create_instance     = layout_model_plugin_create_instance,
	decode_resource     = layout_model_plugin_decode_resource,
	build_tile_geometry = layout_model_plugin_build_tile_geometry,
	destroy             = layout_model_plugin_destroy,
}

layout_model_plugin_desc :: proc(_plugin: ^Layout_Model_Plugin) -> mln_plugin.Layer_Desc {
	desc: mln_plugin.Layer_Desc
	desc.name = "test:layout-model"
	desc.input = .Geometry_Tiles
	desc.properties = layout_model_properties[:]
	return desc
}

layout_model_plugin_create_instance :: proc(
	plugin: ^Layout_Model_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Layout_Model_Instance,
	err: mln_plugin.Error,
) {
	return Layout_Model_Instance{probe = support.arc_clone(plugin.probe)}, nil
}

layout_model_plugin_decode_resource :: proc(
	plugin: ^Layout_Model_Plugin,
	cx: ^mln_plugin.Resource_Decode_Cx,
	out: ^mln_plugin.Resource_Builder,
) -> (
	err: mln_plugin.Error,
) {
	if sync.mutex_guard(&plugin.probe.mutex) {
		push_decoded(&plugin.probe.value.decoded, cx)
	}
	text := decoded_text(cx, "not UTF-8") or_return
	mln_plugin.resource_builder_set_layout(out, transmute([]u8)fmt.tprintf("bbox:%s", text)) or_return
	_ = mln_plugin.resource_builder_add_buffer(out, transmute([]u8)fmt.tprintf("mesh:%s", text)) or_return
	return nil
}

// The text of the resource in the layout slot 0 of the layer 0, for the current
// feature, in temp memory.
@(require_results)
layout_resource_text :: proc(cx: ^mln_plugin.Tile_Build_Cx) -> (text: Maybe(string), err: mln_plugin.Error) {
	resource := mln_plugin.tile_build_cx_eval_layout_resource(cx, 0, 0, true) or_return
	if r, ok := resource.?; ok {
		text = text_of(r.bytes, context.temp_allocator)
	}
	return text, nil
}

// Adds a copy from the list's allocator.
push_text :: proc(texts: ^[dynamic]Maybe(string), text: Maybe(string)) {
	copied: Maybe(string)
	if borrowed, ok := text.?; ok {
		copied = strings.clone(borrowed, texts.allocator)
	}
	append(texts, copied)
}

layout_model_plugin_build_tile_geometry :: proc(
	plugin: ^Layout_Model_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	for feature in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		load_feature(cx, feature) or_return
		_ = mln_plugin.tile_build_cx_eval_draw_resource(cx, 0, 0, true) or_return
		layout_text := layout_resource_text(cx) or_return
		if sync.mutex_guard(&plugin.probe.mutex) {
			push_text(&plugin.probe.value.seen_in_layout, layout_text)
		}
		if text, ok := layout_text.?; ok {
			mln_plugin.tile_geometry_builder_set_metadata(out, transmute([]u8)text) or_return
		}
	}
	return nil
}

@(rodata)
layout_model_instance_type := mln_plugin.Layer_Instance_Type(Layout_Model_Instance, struct {}) {
	evaluate              = layout_model_instance_evaluate,
	create_tile_resources = layout_model_instance_create_tile_resources,
	destroy               = layout_model_instance_destroy,
}

layout_model_instance_evaluate :: proc(
	_instance: ^Layout_Model_Instance,
	_cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

layout_model_instance_create_tile_resources :: proc(
	instance: ^Layout_Model_Instance,
	cx: ^mln_plugin.Tile_Cx,
	_previous: ^struct{},
) -> (
	resources: Maybe(struct {}),
	err: mln_plugin.Error,
) {
	draw := buffer_text(mln_plugin.tile_cx_resource(cx, 0), instance.probe.arc.allocator)
	sync.mutex_guard(&instance.probe.mutex)
	append(&instance.probe.value.seen_in_draw, draw)
	no_resources: struct{}
	return no_resources, nil
}

@(test)
render__tests__dynamic_plugins__layout_resources_wait_for_decode_once_and_supply_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	decl_probe := shared_mutex_create(layout_model_probe_default(), layout_model_probe_destroy)
	defer support.arc_release(decl_probe)
	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:layout-model-src", nil)
	plugin_err := registry_builder_add_layer_plugin(
		&builder,
		Layout_Model_Plugin{probe = support.arc_clone(decl_probe)},
		&layout_model_plugin_type,
	)
	require(t, plugin_err == nil, "the layer plugin registers")
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "sources": { "s": { "type": "test:layout-model-src", "radius": 7 } },
                "layers": [
                    {
                        "id": "decl",
                        "type": "test:layout-model",
                        "source": "s",
                        "source-layer": "pts",
                        "layout": { "model": "https://example.com/tree.glb" }
                    }
                ]
            }`,
	)
	defer support.arc_release(style)

	stub := stub_file_source_create(.Manual)
	defer support.arc_release(stub)
	stub_file_source_set_response(stub, .Plugin, {
		call = proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
			return response_ok(body_of("oak"))
		},
	})
	file_source := &stub.file_source
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	// Tile waits for layout resources before calling build_tile_geometry.
	mode := render_until_settled(t, &renderer, &pool_, style, &transform, file_source)
	testing.expect_value(t, mode, Render_Mode.Partial)
	if sync.mutex_guard(&decl_probe.mutex) {
		testing.expect(t, len(decl_probe.value.seen_in_layout) == 0, "layout waits for declarative resource")
	}

	// Once files arrive, it decodes once and supplies both layout bytes and draw buffers.
	stub_file_source_respond_to_all(stub)
	mode = render_until_settled(t, &renderer, &pool_, style, &transform, file_source)
	testing.expect_value(t, mode, Render_Mode.Full)
	sync.mutex_guard(&decl_probe.mutex)
	expect_decoded_once(t, decl_probe.value.decoded[:], 9, "https://example.com/tree.glb")
	testing.expectf(
		t,
		slice.equal(decl_probe.value.seen_in_layout[:], []Maybe(string){"bbox:oak"}),
		"the layout saw %v",
		decl_probe.value.seen_in_layout,
	)
	expect_last_text(t, decl_probe.value.seen_in_draw[:], "mesh:oak", "what drawing saw")
}

// Made by `paint_resource_probe_default`.
Paint_Resource_Probe :: struct {
	decoded:    [dynamic]Model_Probe_Decoded, // Owned.
	seen_paint: [dynamic]Maybe(string), // Owned.
}

@(require_results)
paint_resource_probe_default :: proc() -> Paint_Resource_Probe {
	return {decoded = make([dynamic]Model_Probe_Decoded), seen_paint = make([dynamic]Maybe(string))}
}

paint_resource_probe_destroy :: proc(self: ^Paint_Resource_Probe) {
	decoded_destroy(&self.decoded)
	texts_destroy(&self.seen_paint)
	self^ = {}
}

Paint_Resource_Plugin :: struct {
	probe: ^Shared_Mutex(Paint_Resource_Probe), // Strong.
}

paint_resource_plugin_destroy :: proc(self: ^Paint_Resource_Plugin) {
	support.arc_release(self.probe)
	self^ = {}
}

Paint_Resource_Instance :: struct {
	probe: ^Shared_Mutex(Paint_Resource_Probe), // Strong.
}

paint_resource_instance_destroy :: proc(self: ^Paint_Resource_Instance) {
	support.arc_release(self.probe)
	self^ = {}
}

paint_resource_props := [?]mln_plugin.Property_Desc {
	{
		name = "model",
		scope = .Paint,
		data_driven = false,
		default = mln_plugin.Property_Default_Resource{default_url = "", usage = {.Draw}, kind = 13},
	},
}

paint_resource_plugin_type := mln_plugin.Layer_Plugin_Type(Paint_Resource_Plugin, Paint_Resource_Instance, struct {}) {
	instance_type   = &paint_resource_instance_type,
	desc            = paint_resource_plugin_desc,
	create_instance = paint_resource_plugin_create_instance,
	decode_resource = paint_resource_plugin_decode_resource,
	destroy         = paint_resource_plugin_destroy,
}

paint_resource_plugin_desc :: proc(_plugin: ^Paint_Resource_Plugin) -> mln_plugin.Layer_Desc {
	desc: mln_plugin.Layer_Desc
	desc.name = "test:paint-resource-layer"
	desc.input = .Frame
	desc.properties = paint_resource_props[:]
	return desc
}

paint_resource_plugin_create_instance :: proc(
	plugin: ^Paint_Resource_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Paint_Resource_Instance,
	err: mln_plugin.Error,
) {
	return Paint_Resource_Instance{probe = support.arc_clone(plugin.probe)}, nil
}

paint_resource_plugin_decode_resource :: proc(
	plugin: ^Paint_Resource_Plugin,
	cx: ^mln_plugin.Resource_Decode_Cx,
	out: ^mln_plugin.Resource_Builder,
) -> (
	err: mln_plugin.Error,
) {
	if sync.mutex_guard(&plugin.probe.mutex) {
		push_decoded(&plugin.probe.value.decoded, cx)
	}
	text := decoded_text(cx, "not utf8") or_return
	_ = mln_plugin.resource_builder_add_buffer(out, transmute([]u8)fmt.tprintf("p:%s", text)) or_return
	return nil
}

@(rodata)
paint_resource_instance_type := mln_plugin.Layer_Instance_Type(Paint_Resource_Instance, struct {}) {
	evaluate = paint_resource_instance_evaluate,
	prepare  = paint_resource_instance_prepare,
	destroy  = paint_resource_instance_destroy,
}

paint_resource_instance_evaluate :: proc(
	_instance: ^Paint_Resource_Instance,
	_cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

paint_resource_instance_prepare :: proc(
	instance: ^Paint_Resource_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	_out: ^mln_plugin.Draws,
) {
	paint := buffer_text(mln_plugin.prepare_cx_paint_resource(cx, 0), instance.probe.arc.allocator)
	sync.mutex_guard(&instance.probe.mutex)
	append(&instance.probe.value.seen_paint, paint)
}

// Whether requests fail, in
// `paint_resources_load_switch_hide_and_retry_on_new_still`.
Fail_Down :: struct {
	using arc: support.Arc,
	fails:     bool, // atomic
}

@(test)
render__tests__dynamic_plugins__paint_resources_load_switch_hide_and_retry_on_new_still :: proc(t: ^testing.T) {
	testkit.begin(t)
	probe := shared_mutex_create(paint_resource_probe_default(), paint_resource_probe_destroy)
	defer support.arc_release(probe)
	builder := builder_with_builtins(t)
	plugin_err := registry_builder_add_layer_plugin(
		&builder,
		Paint_Resource_Plugin{probe = support.arc_clone(probe)},
		&paint_resource_plugin_type,
	)
	require(t, plugin_err == nil, "the layer plugin registers")
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style_with :: proc(
		t: ^testing.T,
		registry: ^Registry,
		visibility, model: string,
		loc := #caller_location,
	) -> ^mln_style.Shared_Style {
		json_ := strings.concatenate(
			{
				`{
                        "version": 8,
                        "sources": {},
                        "layers": [{
                            "id": "puck",
                            "type": "test:paint-resource-layer",
                            "layout": { "visibility": "`,
				visibility,
				`" },
                            "paint": { "model": "`,
				model,
				`" }
                        }]
                    }`,
			},
			context.temp_allocator,
		)
		return style_from(t, registry, json_, loc)
	}

	fail_down := support.arc_create(Fail_Down{fails = true})
	defer support.arc_release(fail_down)
	stub := stub_file_source_create(.Manual)
	defer support.arc_release(stub)
	stub_file_source_set_response(
		stub,
		.Plugin,
		support.closure_create(
			support.arc_clone(fail_down),
			proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				fail_down := (^^Fail_Down)(env)^
				if strings.contains(resource.url, "down") && sync.atomic_load_explicit(&fail_down.fails, .Relaxed) {
					return response_error(resource_error_make(.Connection, "connection failed"))
				}
				body := "recovered"
				if strings.contains(resource.url, "puck") {
					body = "puck"
				} else if strings.contains(resource.url, "ring") {
					body = "ring"
				}
				return response_ok(body_of(body))
			},
			proc(env: ^^Fail_Down) {
				support.arc_release(env^)
			},
		),
	)
	file_source := &stub.file_source
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	// Hidden layer fetches nothing and renders Full immediately.
	hidden := style_with(t, registry, "none", "https://example.com/puck.glb")
	defer support.arc_release(hidden)
	testing.expect_value(
		t,
		render_until_settled(t, &renderer, &pool_, hidden, &transform, file_source),
		Render_Mode.Full,
	)
	if sync.mutex_guard(&probe.mutex) {
		testing.expect(t, len(probe.value.decoded) == 0, "hidden layer loads nothing")
	}

	// Visible layer fetches its paint resource and stays Partial until it settles.
	visible := style_with(t, registry, "visible", "https://example.com/puck.glb")
	defer support.arc_release(visible)
	testing.expect_value(
		t,
		render_until_settled(t, &renderer, &pool_, visible, &transform, file_source),
		Render_Mode.Partial,
	)
	stub_file_source_respond_to_all(stub)
	testing.expect_value(
		t,
		render_until_settled(t, &renderer, &pool_, visible, &transform, file_source),
		Render_Mode.Full,
	)
	if sync.mutex_guard(&probe.mutex) {
		expect_last_text(t, probe.value.seen_paint[:], "p:puck", "the visible layer's paint")
	}

	// Switching the paint URL loads the new file without a transition.
	switched := style_with(t, registry, "visible", "https://example.com/ring.glb")
	defer support.arc_release(switched)
	testing.expect_value(
		t,
		render_until_settled(t, &renderer, &pool_, switched, &transform, file_source),
		Render_Mode.Partial,
	)
	stub_file_source_respond_to_all(stub)
	testing.expect_value(
		t,
		render_until_settled(t, &renderer, &pool_, switched, &transform, file_source),
		Render_Mode.Full,
	)
	if sync.mutex_guard(&probe.mutex) {
		expect_last_text(t, probe.value.seen_paint[:], "p:ring", "the switched paint")
	}

	// A transient failure in one still image request retries on the next still request.
	down_style := style_with(t, registry, "visible", "https://example.com/down.glb")
	defer support.arc_release(down_style)
	still1 := parameters_of(down_style, &transform, .Static)
	still1.fade_duration = time.Duration(0)
	still1.file_source = file_source_retain(file_source)
	still1.still_image = still(1)
	first_rendered, first_events := try_frame_of(&renderer, update_parameters_clone(&still1))
	test_renderer_events_destroy(first_events)
	testing.expect(t, !first_rendered, "first still waits on down.glb")
	stub_file_source_respond_to_all(stub)
	_, fail_events := try_frame_of(&renderer, still1)
	defer test_renderer_events_destroy(fail_events)
	failed := false
	for &event in fail_events {
		_, ok := &event.(Renderer_Event_Resource_Error)
		failed ||= ok
	}
	testing.expect(t, failed)

	sync.atomic_store_explicit(&fail_down.fails, false, .Relaxed)
	still2 := parameters_of(down_style, &transform, .Static)
	defer update_parameters_destroy(&still2)
	still2.fade_duration = time.Duration(0)
	still2.file_source = file_source_retain(file_source)
	still2.still_image = still(2)
	second_rendered, second_events := try_frame_of(&renderer, update_parameters_clone(&still2))
	test_renderer_events_destroy(second_events)
	testing.expect(t, !second_rendered, "second still retries down.glb")
	stub_file_source_respond_to_all(stub)
	// Whether an event of any step reports a full frame.
	drew_full := false
	for _ in 0 ..< 8 {
		rendered, step := try_frame_of(&renderer, update_parameters_clone(&still2))
		for &event in step {
			if finished, is := &event.(Renderer_Event_Render_Frame_Finished); is {
				drew_full ||= finished.mode == .Full
			}
		}
		test_renderer_events_destroy(step)
		if rendered {
			break
		}
		pool_run_all(&pool_)
	}
	testing.expect(t, drew_full)
	sync.mutex_guard(&probe.mutex)
	expect_last_text(t, probe.value.seen_paint[:], "p:recovered", "the recovered paint")
}

// What
// `feature_state_change_updates_dynamic_paint_binders_and_signals_tile_paint_change`
// records. Made by `fs_probe_default`.
Fs_Probe :: struct {
	eval_count:    int,
	paint_changes: [dynamic]bool, // Owned.
}

@(require_results)
fs_probe_default :: proc() -> Fs_Probe {
	return {paint_changes = make([dynamic]bool)}
}

fs_probe_destroy :: proc(self: ^Fs_Probe) {
	delete(self.paint_changes)
	self^ = {}
}

Fs_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	probe:                 ^Shared_Mutex(Fs_Probe), // Strong.
}

Fs_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	probe:                  ^Shared_Mutex(Fs_Probe), // Strong.
	allocator:              runtime.Allocator, // the box's
}

@(rodata)
fs_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = fs_handler_create_instance,
	build_bucket    = fs_handler_build_bucket,
}

// Takes ownership of `probe`, a strong reference.
@(require_results)
fs_handler_create :: proc(probe: ^Shared_Mutex(Fs_Probe)) -> ^Dynamic_Layer_Handler {
	self := support.arc_create(Fs_Handler{probe = probe}, proc(self: ^Fs_Handler) {
		support.arc_release(self.probe)
	})
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &fs_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

fs_handler_create_instance :: proc(
	handler: ^Dynamic_Layer_Handler,
	_values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := container_of(handler, Fs_Handler, "dynamic_layer_handler")
	instance := new(Fs_Instance, allocator)
	instance^ = {
		dynamic_layer_instance = {vtable = &fs_instance_vtable},
		probe = support.arc_clone(self.probe),
		allocator = allocator,
	}
	return &instance.dynamic_layer_instance
}

fs_handler_build_bucket :: proc(
	_handler: ^Dynamic_Layer_Handler,
	cx: ^Dynamic_Build_Cx,
) -> (
	bucket: Dynamic_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	source_layer := dynamic_build_cx_source_layer(cx) or_return
	defer tile_layer_destroy(&source_layer)
	bucket = dynamic_bucket_default()
	count := 0
	for idx in cx.selected_features {
		feature, feature_err := tile_layer_feature(&source_layer, idx)
		if feature_err != nil {
			dynamic_bucket_destroy(&bucket)
			return {}, false, error_from_tile_error(feature_err)
		}
		defer tile_data_feature_destroy(&feature)
		count += 1
		dynamic_build_cx_populate_binders(cx, idx, &feature.geometry_tile_feature, count)
	}
	dynamic_bucket_add_vertices(&bucket, make([dynamic]u8, count * 8), count, 8)
	indexes := make([dynamic]u16, 0, count)
	for i in 0 ..< count {
		append(&indexes, u16(i))
	}
	dynamic_bucket_add_indexes(&bucket, indexes)
	append(&bucket.ranges, draw_range_indexes(count))
	take_binders(&bucket, cx)
	return bucket, true, nil
}

@(rodata)
fs_instance_vtable := Dynamic_Layer_Instance_VTable {
	evaluate = fs_instance_evaluate,
	tile = fs_instance_tile,
	prepare = fs_instance_prepare,
	destroy = proc(instance: ^Dynamic_Layer_Instance) {
		self := container_of(instance, Fs_Instance, "dynamic_layer_instance")
		support.arc_release(self.probe)
		free(self, self.allocator)
	},
}

fs_instance_evaluate :: proc(instance: ^Dynamic_Layer_Instance, _cx: ^Dynamic_Evaluate_Cx) -> Evaluation {
	self := container_of(instance, Fs_Instance, "dynamic_layer_instance")
	sync.mutex_guard(&self.probe.mutex)
	self.probe.value.eval_count += 1
	return EVALUATION_TRANSLUCENT
}

fs_instance_tile :: proc(
	_instance: ^Dynamic_Layer_Instance,
	_cx: ^Dynamic_Tile_Cx,
	_tile: ^Dynamic_Frame_Tile,
	previous: support.Erased,
) -> support.Erased {
	previous := previous
	support.erased_destroy(&previous)
	nothing: struct{}
	return support.erased_make(nothing)
}

fs_instance_prepare :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	tiles: []Dynamic_Frame_Tile,
	_out: ^Draws,
) {
	self := container_of(instance, Fs_Instance, "dynamic_layer_instance")
	for &tile in tiles {
		changes := dynamic_prepare_cx_take_tile_changes(cx, dynamic_frame_tile_id(&tile))
		sync.mutex_guard(&self.probe.mutex)
		append(&self.probe.value.paint_changes, changes.paint)
	}
}

@(test)
render__tests__dynamic_plugins__feature_state_change_updates_dynamic_paint_binders_and_signals_tile_paint_change :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	style_layer := style_layer_type(
		t,
		"test:fs-wake-layer",
		.Geometry,
		{
			{
				name = strings.clone("alpha"),
				scope = .Paint,
				data_driven = true,
				default = f32(1.0),
				attribute = "a_alpha",
				paint_lays_out = false,
				resource = nil,
				transitions = false,
			},
		},
	)
	probe := shared_mutex_create(fs_probe_default(), fs_probe_destroy)
	defer support.arc_release(probe)
	engine_layer := dynamic_layer_type_create(
		Dynamic_Layer_Config{style = style_layer},
		fs_handler_create(support.arc_clone(probe)),
	)

	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:fs-wake-src", nil)
	add_dynamic_layer_type(t, &builder, engine_layer)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "transition": { "duration": 0 },
                "sources": { "s": { "type": "test:fs-wake-src" } },
                "layers": [{
                    "id": "fs-layer",
                    "type": "test:fs-wake-layer",
                    "source": "s",
                    "source-layer": "pts",
                    "paint": { "alpha": ["case", ["boolean", ["feature-state", "active"], false], 1.0, 0.2] }
                }]
            }`,
	)
	defer support.arc_release(style)

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	t0 := start_time()
	// Drive frames until the tile is built and prepared.
	for i in 0 ..< 4 {
		at := time.tick_add(t0, time.Duration(i * 16) * time.Millisecond)
		render_frame(t, &renderer, style, &transform, .Continuous, at)
		pool_run_all(&pool_)
	}
	if sync.mutex_guard(&probe.mutex) {
		testing.expect_value(t, probe.value.eval_count, 1)
		clear(&probe.value.paint_changes)
	}

	// Update feature state for source "s": tile paint binders update in place
	// and report `changes.paint == true` without re-evaluating the whole layer.
	state_map := feature_state_make()
	mln_style.sorted_map_insert(&state_map, strings.clone("active"), true)
	by_feature := make(Feature_States)
	by_feature[strings.clone("1")] = state_map
	by_layer := make(Layer_Feature_States)
	by_layer[strings.clone("pts")] = by_feature
	by_source := feature_states_by_source_default()
	mln_style.sorted_map_insert(&by_source, strings.clone("s"), source_feature_states_make(by_layer))

	parameters := parameters_of(style, &transform, .Continuous)
	parameters.time_point = time.tick_add(t0, 80 * time.Millisecond)
	parameters.fade_duration = time.Duration(0)
	support.arc_release(parameters.feature_states)
	parameters.feature_states = shared_feature_states_by_source_create(by_source)
	test_renderer_events_destroy(frame_of(&renderer, parameters))
	sync.mutex_guard(&probe.mutex)
	testing.expectf(
		t,
		probe.value.eval_count == 1,
		"per-tile feature-state updates should not invalidate whole-layer evaluation, got %d",
		probe.value.eval_count,
	)
	testing.expect(
		t,
		slice.contains(probe.value.paint_changes[:], true),
		"feature-state change must mark affected dynamic tile paint binders changed",
	)
}

// What `prepare_request_repaint_and_repaint_after_drive_frames`' layer asks for
// next.
Mode :: union #no_nil {
	Mode_Immediate,
	Mode_After,
	Mode_Idle,
}

Mode_Immediate :: struct {}

Mode_After :: distinct time.Duration

Mode_Idle :: struct {}

Prep_Repaint_Probe :: struct {
	mode:          Mode,
	eval_count:    int,
	prepare_count: int,
}

Prep_Repaint_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	probe:                 ^Shared_Mutex(Prep_Repaint_Probe), // Strong.
}

Prep_Repaint_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	probe:                  ^Shared_Mutex(Prep_Repaint_Probe), // Strong.
	allocator:              runtime.Allocator, // the box's
}

@(rodata)
prep_repaint_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = prep_repaint_handler_create_instance,
}

// Takes ownership of `probe`, a strong reference.
@(require_results)
prep_repaint_handler_create :: proc(probe: ^Shared_Mutex(Prep_Repaint_Probe)) -> ^Dynamic_Layer_Handler {
	self := support.arc_create(Prep_Repaint_Handler{probe = probe}, proc(self: ^Prep_Repaint_Handler) {
		support.arc_release(self.probe)
	})
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &prep_repaint_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

prep_repaint_handler_create_instance :: proc(
	handler: ^Dynamic_Layer_Handler,
	_values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := container_of(handler, Prep_Repaint_Handler, "dynamic_layer_handler")
	instance := new(Prep_Repaint_Instance, allocator)
	instance^ = {
		dynamic_layer_instance = {vtable = &prep_repaint_instance_vtable},
		probe = support.arc_clone(self.probe),
		allocator = allocator,
	}
	return &instance.dynamic_layer_instance
}

@(rodata)
prep_repaint_instance_vtable := Dynamic_Layer_Instance_VTable {
	evaluate = prep_repaint_instance_evaluate,
	prepare = prep_repaint_instance_prepare,
	destroy = proc(instance: ^Dynamic_Layer_Instance) {
		self := container_of(instance, Prep_Repaint_Instance, "dynamic_layer_instance")
		support.arc_release(self.probe)
		free(self, self.allocator)
	},
}

prep_repaint_instance_evaluate :: proc(instance: ^Dynamic_Layer_Instance, _cx: ^Dynamic_Evaluate_Cx) -> Evaluation {
	self := container_of(instance, Prep_Repaint_Instance, "dynamic_layer_instance")
	sync.mutex_guard(&self.probe.mutex)
	self.probe.value.eval_count += 1
	// Intentionally return no repaint here; `prepare` drives repaints.
	return EVALUATION_TRANSLUCENT
}

prep_repaint_instance_prepare :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	_tiles: []Dynamic_Frame_Tile,
	_out: ^Draws,
) {
	self := container_of(instance, Prep_Repaint_Instance, "dynamic_layer_instance")
	mode: Mode
	if sync.mutex_guard(&self.probe.mutex) {
		self.probe.value.prepare_count += 1
		mode = self.probe.value.mode
	}
	switch delay in mode {
	case Mode_Immediate:
		dynamic_prepare_cx_request_repaint(cx)
	case Mode_After:
		dynamic_prepare_cx_request_repaint_after(cx, time.Duration(delay))
	case Mode_Idle:
	}
}

@(test)
render__tests__dynamic_plugins__prepare_request_repaint_and_repaint_after_drive_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	probe := shared_mutex_create(Prep_Repaint_Probe{mode = Mode_Immediate{}, eval_count = 0, prepare_count = 0})
	defer support.arc_release(probe)
	style_layer := style_layer_type(t, "test:prep-repaint", .None, {})
	engine_layer := dynamic_layer_type_create(
		Dynamic_Layer_Config{style = style_layer},
		prep_repaint_handler_create(support.arc_clone(probe)),
	)

	builder := builder_with_builtins(t)
	add_dynamic_layer_type(t, &builder, engine_layer)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{"version":8,"transition":{"duration":0},"sources":{},"layers":[{"id":"pr","type":"test:prep-repaint"}]}`,
	)
	defer support.arc_release(style)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	set_mode :: proc(probe: ^Shared_Mutex(Prep_Repaint_Probe), mode: Mode) {
		sync.mutex_guard(&probe.mutex)
		probe.value.mode = mode
	}
	eval_count :: proc(probe: ^Shared_Mutex(Prep_Repaint_Probe)) -> int {
		sync.mutex_guard(&probe.mutex)
		return probe.value.eval_count
	}

	t0 := start_time()
	repaint_0 := render_frame(t, &renderer, style, &transform, .Continuous, t0)
	testing.expectf(
		t,
		repaint_0 == Repaint(Repaint_Now{}),
		"request_repaint in prepare must repaint now, got %v",
		repaint_0,
	)
	testing.expect_value(t, eval_count(probe), 1)

	// Switch to delayed repaint from prepare: next frame must re-evaluate (due to previous immediate repaint)
	// and report At(t1 + 100ms).
	t1 := time.tick_add(t0, 16 * time.Millisecond)
	deadline := time.tick_add(t1, 100 * time.Millisecond)
	set_mode(probe, Mode_After(100 * time.Millisecond))
	repaint_1 := render_frame(t, &renderer, style, &transform, .Continuous, t1)
	testing.expect_value(t, repaint_1, Repaint(Repaint_At(deadline)))
	testing.expect_value(t, eval_count(probe), 2)

	// Before the deadline: evaluate must NOT run, deadline stays scheduled.
	t2 := time.tick_add(t1, 50 * time.Millisecond)
	set_mode(probe, Mode_Idle{})
	repaint_2 := render_frame(t, &renderer, style, &transform, .Continuous, t2)
	testing.expect_value(t, repaint_2, Repaint(Repaint_At(deadline)))
	testing.expect_value(t, eval_count(probe), 2)

	// At the deadline: evaluate runs and clears the schedule.
	t3 := deadline
	repaint_3 := render_frame(t, &renderer, style, &transform, .Continuous, t3)
	testing.expect_value(t, repaint_3, Repaint(Repaint_Idle{}))
	testing.expect_value(t, eval_count(probe), 3)
}

// What `reads_style_images_triggers_missing_event_and_exposes_cpu_images`
// records. Made by `img_probe_default`.
Img_Probe :: struct {
	builds:        int,
	seen_versions: [dynamic]u64, // Owned.
	seen_pixels:   [dynamic]Maybe([dynamic]u8), // Owned.
}

@(require_results)
img_probe_default :: proc() -> Img_Probe {
	return {seen_versions = make([dynamic]u64), seen_pixels = make([dynamic]Maybe([dynamic]u8))}
}

img_probe_destroy :: proc(self: ^Img_Probe) {
	delete(self.seen_versions)
	pixels_destroy(&self.seen_pixels)
	self^ = {}
}

pixels_destroy :: proc(list: ^[dynamic]Maybe([dynamic]u8)) {
	for pixels in list {
		if owned, ok := pixels.?; ok {
			delete(owned)
		}
	}
	delete(list^)
	list^ = nil
}

Img_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	probe:                 ^Shared_Mutex(Img_Probe), // Strong.
}

Img_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	probe:                  ^Shared_Mutex(Img_Probe), // Strong.
	allocator:              runtime.Allocator, // the box's
}

@(rodata)
img_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = img_handler_create_instance,
	build_bucket    = img_handler_build_bucket,
}

// Takes ownership of `probe`, a strong reference.
@(require_results)
img_handler_create :: proc(probe: ^Shared_Mutex(Img_Probe)) -> ^Dynamic_Layer_Handler {
	self := support.arc_create(Img_Handler{probe = probe}, proc(self: ^Img_Handler) {
		support.arc_release(self.probe)
	})
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &img_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

img_handler_create_instance :: proc(
	handler: ^Dynamic_Layer_Handler,
	_values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := container_of(handler, Img_Handler, "dynamic_layer_handler")
	instance := new(Img_Instance, allocator)
	instance^ = {
		dynamic_layer_instance = {vtable = &img_instance_vtable},
		probe = support.arc_clone(self.probe),
		allocator = allocator,
	}
	return &instance.dynamic_layer_instance
}

img_handler_build_bucket :: proc(
	handler: ^Dynamic_Layer_Handler,
	cx: ^Dynamic_Build_Cx,
) -> (
	bucket: Dynamic_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	self := container_of(handler, Img_Handler, "dynamic_layer_handler")
	if sync.mutex_guard(&self.probe.mutex) {
		self.probe.value.builds += 1
	}
	dynamic_build_cx_depend_on_image(cx, "anim-sheet")
	bucket = dynamic_bucket_default()
	dynamic_bucket_add_vertices(&bucket, make([dynamic]u8, 16), 1, 16)
	dynamic_bucket_add_indexes(&bucket, slice.clone_to_dynamic([]u16{0}))
	append(&bucket.ranges, draw_range_indexes(1))
	take_binders(&bucket, cx)
	return bucket, true, nil
}

@(rodata)
img_instance_vtable := Dynamic_Layer_Instance_VTable {
	prepare = img_instance_prepare,
	destroy = proc(instance: ^Dynamic_Layer_Instance) {
		self := container_of(instance, Img_Instance, "dynamic_layer_instance")
		support.arc_release(self.probe)
		free(self, self.allocator)
	},
}

img_instance_prepare :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	_tiles: []Dynamic_Frame_Tile,
	_out: ^Draws,
) {
	self := container_of(instance, Img_Instance, "dynamic_layer_instance")
	sync.mutex_guard(&self.probe.mutex)
	p := &self.probe.value
	append(&p.seen_versions, cx.images.images_version)
	seen: Maybe([dynamic]u8)
	if image := image_store_image(cx.images, "anim-sheet"); image != nil {
		if pixels := mln_style.style_image_pixels(image); pixels != nil {
			seen = slice.clone_to_dynamic(pixels.data[:], self.probe.arc.allocator)
		}
	}
	append(&p.seen_pixels, seen)
}

@(test)
render__tests__dynamic_plugins__reads_style_images_triggers_missing_event_and_exposes_cpu_images :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	style_layer := style_layer_type(t, "test:img-layer", .Geometry, {})
	probe := shared_mutex_create(img_probe_default(), img_probe_destroy)
	defer support.arc_release(probe)
	config := Dynamic_Layer_Config {
		style = style_layer,
	}
	config.reads_style_images = true
	engine_layer := dynamic_layer_type_create(config, img_handler_create(support.arc_clone(probe)))

	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:img-src", nil)
	add_dynamic_layer_type(t, &builder, engine_layer)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "sources": { "s": { "type": "test:img-src" } },
                "layers": [{
                    "id": "imgs",
                    "type": "test:img-layer",
                    "source": "s",
                    "source-layer": "pts"
                }]
            }`,
	)
	defer support.arc_release(style)

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	missing_events := make([dynamic]string)
	defer strings_destroy(&missing_events)
	for _ in 0 ..< 4 {
		parameters := parameters_of(style, &transform, .Continuous)
		parameters.sprite_loaded = true
		parameters.fade_duration = time.Duration(0)
		push_missing_images(&missing_events, frame_of(&renderer, parameters))
		pool_run_all(&pool_)
	}
	testing.expectf(
		t,
		slice.contains(missing_events[:], "anim-sheet"),
		"depend_on_image must trigger StyleImageMissing when absent; got %v",
		missing_events,
	)
	builds_before_add: int
	if sync.mutex_guard(&probe.mutex) {
		builds_before_add = probe.value.builds
	}

	// Now add the missing style image; the tile must relayout and prepare must see the pixels.
	pixels := [?]u8{10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255, 100, 110, 120, 255}
	edit_style(t, &style, style_image_of(t, "anim-sheet", {2, 2}, pixels[:], 2.0, true))
	for _ in 0 ..< 4 {
		parameters := parameters_of(style, &transform, .Continuous)
		parameters.sprite_loaded = true
		parameters.fade_duration = time.Duration(0)
		test_renderer_events_destroy(frame_of(&renderer, parameters))
		pool_run_all(&pool_)
	}

	sync.mutex_guard(&probe.mutex)
	p := &probe.value
	testing.expect(t, p.builds > builds_before_add, "adding depended-on image must trigger tile relayout")
	saw_version := false
	for version in p.seen_versions {
		saw_version ||= version >= 1
	}
	testing.expect(t, saw_version, "images_version must reflect added image")
	saw_pixels := false
	for seen in p.seen_pixels {
		if data, ok := seen.?; ok {
			saw_pixels ||= slice.equal(data[:], pixels[:])
		}
	}
	testing.expect(t, saw_pixels, "Dynamic_Prepare_Cx must expose exact premultiplied pixels of the added style image")
}

@(test)
render__tests__dynamic_plugins__map_time_point_ns_matches_frame_clock_and_shared_epoch :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	registry := registry_builder_build(registry_builder_make())
	map_, err := map_make(MAP_OPTIONS_DEFAULT, registry, &pool_)
	expect_no_error(t, err)
	defer map_destroy(&map_)
	now_before := mln_style.clock_now_ns()
	map_now := map_time_point_ns(&map_)
	now_after := mln_style.clock_now_ns()
	testing.expectf(
		t,
		map_now >= now_before && map_now <= now_after,
		"map_time_point_ns (%d) should sit within [%d, %d]",
		map_now,
		now_before,
		now_after,
	)

	// Held frame clock overrides `map_time_point_ns` deterministically.
	held := time.tick_add(start_time(), 5 * time.Second)
	clock := map_frame_clock(&map_)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_hold(&clock, held)
	testing.expect_value(t, map_time_point_ns(&map_), mln_style.instant_to_ns(held))
}

// What `dynamic_placement_collides_by_sort_key_overlap_and_cross_tile_key`
// records. Made by `placement_probe_default`.
Placement_Probe :: struct {
	states_by_layer:       map[string][dynamic]Dynamic_Placement_State, // Owned, with its keys.
	versions_by_layer:     map[string]u64, // Owned, with its keys.
	collision_shape_count: int,
}

@(require_results)
placement_probe_default :: proc() -> Placement_Probe {
	return {
		states_by_layer = make(map[string][dynamic]Dynamic_Placement_State),
		versions_by_layer = make(map[string]u64),
	}
}

placement_probe_destroy :: proc(self: ^Placement_Probe) {
	for id, states in self.states_by_layer {
		delete(id)
		delete(states)
	}
	delete(self.states_by_layer)
	for id in self.versions_by_layer {
		delete(id)
	}
	delete(self.versions_by_layer)
	self^ = {}
}

Placing_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	probe:                 ^Shared_Mutex(Placement_Probe), // Strong.
}

Placing_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	layer_id:               string, // Owned.
	probe:                  ^Shared_Mutex(Placement_Probe), // Strong.
	allocator:              runtime.Allocator, // the box's and `layer_id`'s
}

@(rodata)
placing_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = placing_handler_create_instance,
	build_bucket    = placing_handler_build_bucket,
}

// Takes ownership of `probe`, a strong reference.
@(require_results)
placing_handler_create :: proc(probe: ^Shared_Mutex(Placement_Probe)) -> ^Dynamic_Layer_Handler {
	self := support.arc_create(Placing_Handler{probe = probe}, proc(self: ^Placing_Handler) {
		support.arc_release(self.probe)
	})
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &placing_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

placing_handler_create_instance :: proc(
	handler: ^Dynamic_Layer_Handler,
	values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := container_of(handler, Placing_Handler, "dynamic_layer_handler")
	instance := new(Placing_Instance, allocator)
	instance^ = {
		dynamic_layer_instance = {vtable = &placing_instance_vtable},
		layer_id = strings.clone(values.evaluated.style.id, allocator),
		probe = support.arc_clone(self.probe),
		allocator = allocator,
	}
	return &instance.dynamic_layer_instance
}

placing_handler_build_bucket :: proc(
	_handler: ^Dynamic_Layer_Handler,
	cx: ^Dynamic_Build_Cx,
) -> (
	bucket: Dynamic_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	is_top := false
	for layer in cx.layers {
		is_top ||= layer.style.id == "top"
	}
	bucket = dynamic_bucket_default()
	if is_top {
		// Single box at tile center (4096, 4096), colliding with bottom's center items.
		append(
			&bucket.collision_items,
			Dynamic_Collision_Item {
				anchor = {4096.0, 4096.0},
				elevation = 0.0,
				base_box_px = {-12.0, -12.0, 12.0, 12.0},
				sort_key = 0.0,
				cross_tile_key = 0,
				feature_index = 0,
			},
		)
	} else {
		append(
			&bucket.collision_items,
			// Item 0: center, sort_key 20.0 (loses to item 1)
			Dynamic_Collision_Item {
				anchor = {4096.0, 4096.0},
				elevation = 0.0,
				base_box_px = {-12.0, -12.0, 12.0, 12.0},
				sort_key = 20.0,
				cross_tile_key = 0,
				feature_index = 0,
			},
			// Item 1: center, sort_key 5.0 (wins within bottom layer)
			Dynamic_Collision_Item {
				anchor = {4096.0, 4096.0},
				elevation = 0.0,
				base_box_px = {-12.0, -12.0, 12.0, 12.0},
				sort_key = 5.0,
				cross_tile_key = 0,
				feature_index = 1,
			},
			// Item 2: distant, cross_tile_key 999 (places)
			Dynamic_Collision_Item {
				anchor = {2048.0, 2048.0},
				elevation = 0.0,
				base_box_px = {-8.0, -8.0, 8.0, 8.0},
				sort_key = 1.0,
				cross_tile_key = 999,
				feature_index = 2,
			},
			// Item 3: another distant location with the SAME cross_tile_key 999 (deduped)
			Dynamic_Collision_Item {
				anchor = {6144.0, 6144.0},
				elevation = 0.0,
				base_box_px = {-8.0, -8.0, 8.0, 8.0},
				sort_key = 2.0,
				cross_tile_key = 999,
				feature_index = 3,
			},
		)
	}
	return bucket, true, nil
}

@(rodata)
placing_instance_vtable := Dynamic_Layer_Instance_VTable {
	evaluate = placing_instance_evaluate,
	prepare = placing_instance_prepare,
	destroy = proc(instance: ^Dynamic_Layer_Instance) {
		self := container_of(instance, Placing_Instance, "dynamic_layer_instance")
		delete(self.layer_id, self.allocator)
		support.arc_release(self.probe)
		free(self, self.allocator)
	},
}

// The slot's value if it is a uniform bool, else false.
uniform_bool_or_false :: proc(paint: ^mln_style.Dynamic_Evaluated_Paint, slot: int) -> bool {
	value := mln_style.dynamic_evaluated_paint_get(paint, slot)
	return value != nil && (mln_style.dynamic_value_uniform_bool(value) or_else false)
}

placing_instance_evaluate :: proc(instance: ^Dynamic_Layer_Instance, cx: ^Dynamic_Evaluate_Cx) -> Evaluation {
	self := container_of(instance, Placing_Instance, "dynamic_layer_instance")
	is_top := self.layer_id == "top"
	named := "never"
	if value := mln_style.dynamic_evaluated_paint_get(&cx.evaluated.paint, 0); value != nil {
		named = mln_style.dynamic_evaluated_uniform_str(value) or_else "never"
	}
	overlap := Overlap.Never
	switch named {
	case "always":
		overlap = .Always
	case "cooperative":
		overlap = .Cooperative
	}
	placement := DYNAMIC_PLACEMENT_PARAMS_DEFAULT
	placement.overlap = overlap
	placement.ignore_placement = uniform_bool_or_false(&cx.evaluated.paint, 1)
	evaluation := EVALUATION_TRANSLUCENT
	evaluation.draws = true
	evaluation.reads_collision_shapes = is_top
	evaluation.placement = placement
	return evaluation
}

placing_instance_prepare :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	tiles: []Dynamic_Frame_Tile,
	_out: ^Draws,
) {
	self := container_of(instance, Placing_Instance, "dynamic_layer_instance")
	allocator := self.probe.arc.allocator
	sync.mutex_guard(&self.probe.mutex)
	p := &self.probe.value
	if self.layer_id == "top" {
		p.collision_shape_count = len(cx.frame.collision_shapes)
	}
	for &tile in tiles {
		if _, ok := tile.data.(Dynamic_Tile_Data_Geometry); !ok {
			continue
		}
		states := slice.clone_to_dynamic(tile.placement_states, allocator)
		if held, seen := &p.states_by_layer[self.layer_id]; seen {
			delete(held^)
			held^ = states
		} else {
			p.states_by_layer[strings.clone(self.layer_id, allocator)] = states
		}
		version := tile.placement_version
		if held, seen := &p.versions_by_layer[self.layer_id]; seen {
			held^ = version
		} else {
			p.versions_by_layer[strings.clone(self.layer_id, allocator)] = version
		}
	}
}

// What the placement test's `make_style` and `step` closures capture. Borrowed.
Placing :: struct {
	registry:   ^Registry,
	pool:       ^Pool,
	t0:         time.Tick,
	step_index: u64,
}

// A strong reference; release it with `support.arc_release`.
@(require_results)
placing_make_style :: proc(
	t: ^testing.T,
	self: ^Placing,
	bottom_overlap, top_overlap: string,
	top_ignore: bool,
	loc := #caller_location,
) -> ^mln_style.Shared_Style {
	json_ := strings.concatenate(
		{
			`{
                        "version": 8,
                        "sources": { "s": { "type": "test:place-src" } },
                        "layers": [
                            {
                                "id": "bottom",
                                "type": "test:place-layer",
                                "source": "s",
                                "source-layer": "pts",
                                "layout": { "role": "bottom" },
                                "paint": { "overlap": "`,
			bottom_overlap,
			`" }
                            },
                            {
                                "id": "top",
                                "type": "test:place-layer",
                                "source": "s",
                                "source-layer": "pts",
                                "layout": { "role": "top" },
                                "paint": { "overlap": "`,
			top_overlap,
			`", "ignore-placement": `,
			"true" if top_ignore else "false",
			` }
                            }
                        ]
                    }`,
		},
		context.temp_allocator,
	)
	return style_from(t, self.registry, json_, loc)
}

placing_step :: proc(self: ^Placing, renderer: ^Test_Renderer, style: ^mln_style.Shared_Style, transform: ^Transform) {
	for _ in 0 ..< 4 {
		self.step_index += 1
		parameters := parameters_of(style, transform, .Continuous)
		parameters.time_point = time.tick_add(self.t0, time.Duration(self.step_index) * time.Second)
		parameters.fade_duration = time.Duration(0)
		test_renderer_events_destroy(frame_of(renderer, parameters))
		pool_run_all(self.pool)
	}
}

// The states of the layer `id`; fewer than `count` end the test. Borrowed:
// valid while the probe is locked.
@(require_results)
states_of :: proc(
	t: ^testing.T,
	probe: ^Placement_Probe,
	id: string,
	count: int,
	loc := #caller_location,
) -> []Dynamic_Placement_State {
	states, found := probe.states_by_layer[id]
	require(t, found, fmt.tprintf("%s states", id), loc)
	require(t, len(states) >= count, "a state for each item", loc)
	return states[:]
}

@(test)
render__tests__dynamic_plugins__dynamic_placement_collides_by_sort_key_overlap_and_cross_tile_key :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	style_layer := style_layer_type(
		t,
		"test:place-layer",
		.Geometry,
		{
			{
				name = strings.clone("role"),
				scope = .Layout,
				data_driven = false,
				default = strings.clone("bottom"),
				attribute = nil,
				paint_lays_out = false,
				resource = nil,
				transitions = false,
			},
			{
				name = strings.clone("overlap"),
				scope = .Paint,
				data_driven = false,
				default = strings.clone("never"),
				attribute = nil,
				paint_lays_out = false,
				resource = nil,
				transitions = false,
			},
			{
				name = strings.clone("ignore-placement"),
				scope = .Paint,
				data_driven = false,
				default = false,
				attribute = nil,
				paint_lays_out = false,
				resource = nil,
				transitions = false,
			},
		},
	)
	probe := shared_mutex_create(placement_probe_default(), placement_probe_destroy)
	defer support.arc_release(probe)
	config := Dynamic_Layer_Config {
		style = style_layer,
	}
	config.participates_in_placement = true
	engine_layer := dynamic_layer_type_create(config, placing_handler_create(support.arc_clone(probe)))

	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:place-src", nil)
	add_dynamic_layer_type(t, &builder, engine_layer)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({256, 256}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {256, 256})
	defer transform_destroy(&transform)

	placing := Placing {
		registry = registry,
		pool     = &pool_,
		t0       = start_time(),
	}

	// Case 1: Both Never, top does not ignore placement -> top blocks bottom's center items (0 and 1);
	// item 2 places; item 3 is deduplicated by cross_tile_key 999.
	both_never := placing_make_style(t, &placing, "never", "never", false)
	defer support.arc_release(both_never)
	placing_step(&placing, &renderer, both_never, &transform)
	if sync.mutex_guard(&probe.mutex) {
		p := &probe.value
		top := states_of(t, p, "top", 1)
		bot := states_of(t, p, "bottom", 4)
		testing.expect_value(t, len(top), 1)
		testing.expect(t, top[0].placed && top[0].opacity == 1.0)
		testing.expect_value(t, len(bot), 4)
		testing.expect(t, !bot[0].placed, "top must block bottom item 0")
		testing.expect(t, !bot[1].placed, "top must block bottom item 1")
		testing.expect(t, bot[2].placed, "distant item 2 must place")
		testing.expect(t, !bot[3].placed, "item 3 sharing cross_tile_key 999 must be deduplicated")
		testing.expect(t, p.collision_shape_count >= 4, "reads_collision_shapes must expose dynamic tested shapes")
	}

	// Case 2: top ignores placement -> within bottom, sort_key 5.0 (item 1) wins over sort_key 20.0 (item 0).
	top_ignores := placing_make_style(t, &placing, "never", "never", true)
	defer support.arc_release(top_ignores)
	placing_step(&placing, &renderer, top_ignores, &transform)
	if sync.mutex_guard(&probe.mutex) {
		bot := states_of(t, &probe.value, "bottom", 4)
		testing.expect(t, !bot[0].placed, "item 0 (sort_key 20) must lose to item 1 (sort_key 5)")
		testing.expect(t, bot[1].placed, "item 1 (sort_key 5) must win when top ignores placement")
		testing.expect(t, bot[2].placed)
		testing.expect(t, !bot[3].placed)
	}

	// Case 3: Cooperative bottom vs Never top -> collides; vs Always top -> overlaps.
	cooperative_never := placing_make_style(t, &placing, "cooperative", "never", false)
	defer support.arc_release(cooperative_never)
	placing_step(&placing, &renderer, cooperative_never, &transform)
	if sync.mutex_guard(&probe.mutex) {
		bot := states_of(t, &probe.value, "bottom", 4)
		testing.expect(t, !bot[1].placed, "Cooperative bottom must still collide with Never top")
	}

	cooperative_always := placing_make_style(t, &placing, "cooperative", "always", false)
	defer support.arc_release(cooperative_always)
	placing_step(&placing, &renderer, cooperative_always, &transform)
	if sync.mutex_guard(&probe.mutex) {
		bot := states_of(t, &probe.value, "bottom", 4)
		testing.expect(t, bot[1].placed, "Cooperative bottom must overlap Always top")
		testing.expect(t, bot[0].placed, "Cooperative item 0 overlaps Cooperative item 1 and Always top")
	}

	// Case 4: Always bottom -> both center items place (item 3 still deduplicated by cross_tile_key).
	both_always := placing_make_style(t, &placing, "always", "always", false)
	defer support.arc_release(both_always)
	placing_step(&placing, &renderer, both_always, &transform)
	if sync.mutex_guard(&probe.mutex) {
		bot := states_of(t, &probe.value, "bottom", 4)
		testing.expect(t, bot[0].placed && bot[1].placed && bot[2].placed)
		testing.expect(t, !bot[3].placed, "cross_tile_key deduplication still applies under Overlap.Always")
	}
}

// What `dynamic_placement_continuous_fade_and_opacity_change` records. Made by
// `fade_probe_default`.
Fade_Probe :: struct {
	fades:           [dynamic]f32, // Owned.
	states:          [dynamic]Dynamic_Placement_State, // Owned.
	versions:        [dynamic]u64, // Owned.
	opacity_changes: int,
}

@(require_results)
fade_probe_default :: proc() -> Fade_Probe {
	return {fades = make([dynamic]f32), states = make([dynamic]Dynamic_Placement_State), versions = make([dynamic]u64)}
}

fade_probe_destroy :: proc(self: ^Fade_Probe) {
	delete(self.fades)
	delete(self.states)
	delete(self.versions)
	self^ = {}
}

Fade_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	probe:                 ^Shared_Mutex(Fade_Probe), // Strong.
}

Fade_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	layer_id:               string, // Owned.
	probe:                  ^Shared_Mutex(Fade_Probe), // Strong.
	allocator:              runtime.Allocator, // the box's and `layer_id`'s
}

@(rodata)
fade_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = fade_handler_create_instance,
	build_bucket    = fade_handler_build_bucket,
}

// Takes ownership of `probe`, a strong reference.
@(require_results)
fade_handler_create :: proc(probe: ^Shared_Mutex(Fade_Probe)) -> ^Dynamic_Layer_Handler {
	self := support.arc_create(Fade_Handler{probe = probe}, proc(self: ^Fade_Handler) {
		support.arc_release(self.probe)
	})
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &fade_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

fade_handler_create_instance :: proc(
	handler: ^Dynamic_Layer_Handler,
	values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := container_of(handler, Fade_Handler, "dynamic_layer_handler")
	instance := new(Fade_Instance, allocator)
	instance^ = {
		dynamic_layer_instance = {vtable = &fade_instance_vtable},
		layer_id = strings.clone(values.evaluated.style.id, allocator),
		probe = support.arc_clone(self.probe),
		allocator = allocator,
	}
	return &instance.dynamic_layer_instance
}

fade_handler_build_bucket :: proc(
	_handler: ^Dynamic_Layer_Handler,
	_cx: ^Dynamic_Build_Cx,
) -> (
	bucket: Dynamic_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	bucket = dynamic_bucket_default()
	append(
		&bucket.collision_items,
		Dynamic_Collision_Item {
			anchor = {4096.0, 4096.0},
			elevation = 0.0,
			base_box_px = {-10.0, -10.0, 10.0, 10.0},
			sort_key = 1.0,
			cross_tile_key = 0,
			feature_index = 0,
		},
	)
	return bucket, true, nil
}

@(rodata)
fade_instance_vtable := Dynamic_Layer_Instance_VTable {
	evaluate = fade_instance_evaluate,
	tile = fade_instance_tile,
	prepare = fade_instance_prepare,
	destroy = proc(instance: ^Dynamic_Layer_Instance) {
		self := container_of(instance, Fade_Instance, "dynamic_layer_instance")
		delete(self.layer_id, self.allocator)
		support.arc_release(self.probe)
		free(self, self.allocator)
	},
}

fade_instance_evaluate :: proc(instance: ^Dynamic_Layer_Instance, cx: ^Dynamic_Evaluate_Cx) -> Evaluation {
	self := container_of(instance, Fade_Instance, "dynamic_layer_instance")
	block := uniform_bool_or_false(&cx.evaluated.paint, 0)
	placement := DYNAMIC_PLACEMENT_PARAMS_DEFAULT
	placement.overlap = .Never
	placement.ignore_placement = self.layer_id == "blocker" && !block
	evaluation := EVALUATION_TRANSLUCENT
	evaluation.draws = true
	evaluation.placement = placement
	return evaluation
}

fade_instance_tile :: proc(
	_instance: ^Dynamic_Layer_Instance,
	_cx: ^Dynamic_Tile_Cx,
	_tile: ^Dynamic_Frame_Tile,
	previous: support.Erased,
) -> support.Erased {
	nothing: struct{}
	return previous if previous.ptr != nil else support.erased_make(nothing)
}

fade_instance_prepare :: proc(
	instance: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	tiles: []Dynamic_Frame_Tile,
	_out: ^Draws,
) {
	self := container_of(instance, Fade_Instance, "dynamic_layer_instance")
	if self.layer_id != "fader" {
		return
	}
	sync.mutex_guard(&self.probe.mutex)
	p := &self.probe.value
	append(&p.fades, cx.frame.placement_fade)
	for &tile in tiles {
		if dynamic_prepare_cx_take_tile_changes(cx, dynamic_frame_tile_id(&tile)).opacity {
			p.opacity_changes += 1
		}
		_, is_geometry := tile.data.(Dynamic_Tile_Data_Geometry)
		states := tile.placement_states
		if is_geometry && len(states) != 0 {
			append(&p.states, states[0])
			append(&p.versions, tile.placement_version)
		}
	}
}

@(test)
render__tests__dynamic_plugins__dynamic_placement_continuous_fade_and_opacity_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_layer := style_layer_type(
		t,
		"test:fade-layer",
		.Geometry,
		{
			{
				name = strings.clone("role"),
				scope = .Layout,
				data_driven = false,
				default = strings.clone("fader"),
				attribute = nil,
				paint_lays_out = false,
				resource = nil,
				transitions = false,
			},
			{
				name = strings.clone("block"),
				scope = .Paint,
				data_driven = false,
				default = false,
				attribute = nil,
				paint_lays_out = false,
				resource = nil,
				transitions = false,
			},
		},
	)
	probe := shared_mutex_create(fade_probe_default(), fade_probe_destroy)
	defer support.arc_release(probe)
	config := Dynamic_Layer_Config {
		style = style_layer,
	}
	config.participates_in_placement = true
	engine_layer := dynamic_layer_type_create(config, fade_handler_create(support.arc_clone(probe)))

	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:fade-src", nil)
	add_dynamic_layer_type(t, &builder, engine_layer)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "sources": { "s": { "type": "test:fade-src" } },
                "layers": [
                    {
                        "id": "fader",
                        "type": "test:fade-layer",
                        "source": "s",
                        "source-layer": "pts",
                        "layout": { "role": "fader" }
                    },
                    {
                        "id": "blocker",
                        "type": "test:fade-layer",
                        "source": "s",
                        "source-layer": "pts",
                        "layout": { "role": "blocker" },
                        "paint": { "block": false }
                    }
                ]
            }`,
	)
	defer support.arc_release(style)

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({256, 256}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {256, 256})
	defer transform_destroy(&transform)

	t0 := start_time()
	fade_dur := 300 * time.Millisecond
	// Load and place fader initially at t0 (blocker has ignore_placement = true),
	// before the map fades, as a map that hasn't gone idle yet doesn't.
	first_placement_repaint: Maybe(Repaint)
	for step_ms in ([?]time.Duration{0, 0, 400, 400}) {
		parameters := parameters_of(style, &transform, .Continuous)
		parameters.time_point = time.tick_add(t0, step_ms * time.Millisecond)
		parameters.fade_duration = fade_dur
		parameters.fades = false
		events := frame_of(&renderer, parameters)
		for &event in events {
			finished, is := &event.(Renderer_Event_Render_Frame_Finished)
			if is && finished.placement_changed && first_placement_repaint == nil {
				first_placement_repaint = finished.repaint
			}
		}
		test_renderer_events_destroy(events)
		pool_run_all(&pool_)
	}
	// The first placement shows its item at once, but the item hasn't
	// faded in, so it places again one fade later: the frame that commits
	// it says so rather than leaving the map idle.
	first_repaint, placed_once := first_placement_repaint.?
	_, places_again := first_repaint.(Repaint_At)
	testing.expectf(t, placed_once && places_again, "%v", first_placement_repaint)
	version_placed: u64
	if sync.mutex_guard(&probe.mutex) {
		versions := probe.value.versions[:]
		require(t, len(versions) != 0, "placement version after initial placement")
		version_placed = versions[len(versions) - 1]
	}
	testing.expect(t, version_placed >= 1)

	// Enable `block` on the upper `"blocker"` layer: `"fader"` itself does NOT restyle, so its
	// live tile receives `Bucket_Changes.opacity` when placement hides its item!
	edit_style(
		t,
		&style,
		mln_style.Edit_Set_Layer_Property {
			layer = strings.clone("blocker"),
			name = strings.clone("block"),
			value = true,
		},
	)
	// Trigger placement commit at t0 + 800ms (past the 300ms throttle window), then step to
	// t0 + 950ms (halfway through the 300ms fade).
	for step_ms in ([?]time.Duration{800, 950}) {
		parameters := parameters_of(style, &transform, .Continuous)
		parameters.time_point = time.tick_add(t0, step_ms * time.Millisecond)
		parameters.fade_duration = fade_dur
		test_renderer_events_destroy(frame_of(&renderer, parameters))
		pool_run_all(&pool_)
	}

	sync.mutex_guard(&probe.mutex)
	p := &probe.value
	require(t, len(p.states) != 0, "state after hide")
	last_state := p.states[len(p.states) - 1]
	require(t, len(p.versions) != 0, "version after hide")
	last_version := p.versions[len(p.versions) - 1]
	testing.expect(t, !last_state.placed, "fader item must become unplaced once blocker activates")
	testing.expect(t, last_version > version_placed, "placement_version must increment when item state changes")
	testing.expect(
		t,
		p.opacity_changes >= 1,
		"placement state change on a live tile must signal Bucket_Changes.opacity",
	)
	fading := false
	for f in p.fades {
		fading ||= f > 0.0 && f < 1.0
	}
	testing.expectf(t, fading, "continuous mode must report intermediate placement_fade in (0, 1); got %v", p.fades)
}

// What `layout_resource_and_late_style_image_dependency_resolve_in_two_stages`
// records. Made by `stage_probe_default`.
Stage_Probe :: struct {
	seen_names:      [dynamic]Maybe(string), // Owned.
	prepared_images: [dynamic]Maybe([dynamic]u8), // Owned.
}

@(require_results)
stage_probe_default :: proc() -> Stage_Probe {
	return {seen_names = make([dynamic]Maybe(string)), prepared_images = make([dynamic]Maybe([dynamic]u8))}
}

stage_probe_destroy :: proc(self: ^Stage_Probe) {
	texts_destroy(&self.seen_names)
	pixels_destroy(&self.prepared_images)
	self^ = {}
}

Stage_Plugin :: struct {
	probe: ^Shared_Mutex(Stage_Probe), // Strong.
}

Stage_Instance :: struct {
	probe: ^Shared_Mutex(Stage_Probe), // Strong.
}

stage_props := [?]mln_plugin.Property_Desc {
	{
		name = "manifest",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Resource{default_url = "", usage = {.Layout}, kind = 0},
	},
}

stage_plugin_type := mln_plugin.Layer_Plugin_Type(Stage_Plugin, Stage_Instance, struct {}) {
	instance_type = &stage_instance_type,
	desc = proc(_plugin: ^Stage_Plugin) -> mln_plugin.Layer_Desc {
		desc: mln_plugin.Layer_Desc
		desc.name = "test:two-stage-layer"
		desc.input = .Geometry_Tiles
		desc.properties = stage_props[:]
		desc.reads_style_images = true
		return desc
	},
	create_instance = proc(
		plugin: ^Stage_Plugin,
		_evaluated: ^mln_plugin.Evaluated_Layer,
	) -> (
		instance: Stage_Instance,
		err: mln_plugin.Error,
	) {
		return Stage_Instance{support.arc_clone(plugin.probe)}, nil
	},
	decode_resource = proc(
		_plugin: ^Stage_Plugin,
		cx: ^mln_plugin.Resource_Decode_Cx,
		out: ^mln_plugin.Resource_Builder,
	) -> mln_plugin.Error {
		return mln_plugin.resource_builder_set_layout(out, mln_plugin.resource_decode_cx_bytes(cx))
	},
	build_tile_geometry = stage_plugin_build_tile_geometry,
	destroy = proc(plugin: ^Stage_Plugin) {
		support.arc_release(plugin.probe)
		plugin^ = {}
	},
}

stage_plugin_build_tile_geometry :: proc(
	plugin: ^Stage_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	for i in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		load_feature(cx, i) or_return
		name := layout_resource_text(cx) or_return
		if image, ok := name.?; ok {
			mln_plugin.tile_build_cx_depend_on_image(cx, image) or_return
			mln_plugin.tile_geometry_builder_set_metadata(out, transmute([]u8)image) or_return
		}
		sync.mutex_guard(&plugin.probe.mutex)
		push_text(&plugin.probe.value.seen_names, name)
	}
	return nil
}

@(rodata)
stage_instance_type := mln_plugin.Layer_Instance_Type(Stage_Instance, struct {}) {
	evaluate = proc(_instance: ^Stage_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
		return {passes = {.Translucent}}
	},
	prepare = stage_instance_prepare,
	destroy = proc(instance: ^Stage_Instance) {
		support.arc_release(instance.probe)
		instance^ = {}
	},
}

stage_instance_prepare :: proc(
	instance: ^Stage_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	_out: ^mln_plugin.Draws,
) {
	if mln_plugin.prepare_cx_tile_count(cx) > 0 {
		pixels: Maybe([dynamic]u8)
		if borrowed := mln_plugin.prepare_cx_style_image_pixels(cx, "late-badge"); borrowed != nil {
			pixels = slice.clone_to_dynamic(borrowed, instance.probe.arc.allocator)
		}
		sync.mutex_guard(&instance.probe.mutex)
		append(&instance.probe.value.prepared_images, pixels)
	}
}

@(test)
render__tests__dynamic_plugins__layout_resource_and_late_style_image_dependency_resolve_in_two_stages :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	probe := shared_mutex_create(stage_probe_default(), stage_probe_destroy)
	defer support.arc_release(probe)
	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:two-stage-src", nil)
	plugin_err := registry_builder_add_layer_plugin(
		&builder,
		Stage_Plugin{support.arc_clone(probe)},
		&stage_plugin_type,
	)
	require(t, plugin_err == nil, "the layer plugin registers")
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "sources": { "s": { "type": "test:two-stage-src" } },
                "layers": [{
                    "id": "two-stage",
                    "type": "test:two-stage-layer",
                    "source": "s",
                    "source-layer": "pts",
                    "layout": { "manifest": "https://example.com/manifest.txt" }
                }]
            }`,
	)
	defer support.arc_release(style)

	stub := stub_file_source_create(.Manual)
	defer support.arc_release(stub)
	stub_file_source_set_response(stub, .Plugin, {
		call = proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
			return response_ok(body_of("late-badge"))
		},
	})
	file_source := &stub.file_source
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	missing_images := make([dynamic]string)
	defer strings_destroy(&missing_images)
	for _ in 0 ..< 8 {
		parameters := parameters_of(style, &transform, .Static)
		parameters.fade_duration = time.Duration(0)
		parameters.file_source = file_source_retain(file_source)
		_, events := try_frame_of(&renderer, parameters)
		push_missing_images(&missing_images, events)
		stub_file_source_respond_to_all(stub)
		pool_run_all(&pool_)
		if len(missing_images) != 0 {
			break
		}
	}
	testing.expectf(
		t,
		slice.equal(missing_images[:], []string{"late-badge"}),
		"build-phase depend_on_image after layout-resource resolution must emit StyleImageMissing, got %v",
		missing_images,
	)

	// Supply the missing style image; the waiting tile must resolve both the
	// cached layout resource and the newly added image and settle cleanly.
	badge_px := [4]u8{12, 34, 56, 255}
	edit_style(t, &style, style_image_of(t, "late-badge", {1, 1}, badge_px[:], 1.0, false))

	testing.expect_value(
		t,
		render_until_settled(t, &renderer, &pool_, style, &transform, file_source),
		Render_Mode.Full,
	)
	sync.mutex_guard(&probe.mutex)
	expect_last_text(t, probe.value.seen_names[:], "late-badge", "the names layout saw")
	prepared := probe.value.prepared_images[:]
	require(t, len(prepared) != 0, "prepared images")
	last_pixels, ok := prepared[len(prepared) - 1].?
	testing.expectf(t, ok && slice.equal(last_pixels[:], badge_px[:]), "the pixels are %v", last_pixels)
}

// The size that a hit test saw last, if any.
Seen_Size :: Shared_Mutex(Maybe(f32))

Global_State_Hit_Plugin :: struct {
	seen: ^Seen_Size, // Strong.
}

Global_State_Hit_Instance :: struct {
	seen: ^Seen_Size, // Strong.
}

hit_props := [?]mln_plugin.Property_Desc {
	{name = "hit-size", scope = .Layout, default = mln_plugin.Property_Default_Float(1.0)},
}

global_state_hit_plugin_type := mln_plugin.Layer_Plugin_Type(
	Global_State_Hit_Plugin,
	Global_State_Hit_Instance,
	struct {},
) {
	instance_type = &global_state_hit_instance_type,
	desc = proc(_plugin: ^Global_State_Hit_Plugin) -> mln_plugin.Layer_Desc {
		desc: mln_plugin.Layer_Desc
		desc.name = "test:global-state-hit-layer"
		desc.input = .Geometry_Tiles
		desc.properties = hit_props[:]
		return desc
	},
	create_instance = proc(
		plugin: ^Global_State_Hit_Plugin,
		_evaluated: ^mln_plugin.Evaluated_Layer,
	) -> (
		instance: Global_State_Hit_Instance,
		err: mln_plugin.Error,
	) {
		return Global_State_Hit_Instance{support.arc_clone(plugin.seen)}, nil
	},
	build_tile_geometry = proc(
		_plugin: ^Global_State_Hit_Plugin,
		cx: ^mln_plugin.Tile_Build_Cx,
		out: ^mln_plugin.Tile_Geometry_Builder,
	) -> mln_plugin.Error {
		return index_every_feature(cx, out)
	},
	destroy = proc(plugin: ^Global_State_Hit_Plugin) {
		support.arc_release(plugin.seen)
		plugin^ = {}
	},
}

// The body of both hit plugins' `build_tile_geometry`: indexes each feature and
// marks the geometry as not empty.
index_every_feature :: proc(
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	for i in 0 ..< mln_plugin.tile_build_cx_feature_count(cx) {
		load_feature(cx, i) or_return
		mln_plugin.tile_build_cx_index_current_feature(cx) or_return
	}
	mln_plugin.tile_geometry_builder_set_metadata(out, transmute([]u8)string("hit")) or_return
	return nil
}

@(rodata)
global_state_hit_instance_type := mln_plugin.Layer_Instance_Type(Global_State_Hit_Instance, struct {}) {
	evaluate = proc(_instance: ^Global_State_Hit_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
		return {passes = {.Translucent}}
	},
	prepare = proc(
		_instance: ^Global_State_Hit_Instance,
		_cx: ^mln_plugin.Prepare_Cx(struct {}),
		_out: ^mln_plugin.Draws,
	) {},
	hit = proc(instance: ^Global_State_Hit_Instance, cx: ^mln_plugin.Hit_Cx) -> mln_plugin.Hit {
		sync.mutex_guard(&instance.seen.mutex)
		value, err := mln_plugin.hit_cx_eval_layout_f32(cx, 0)
		instance.seen.value = value if err == nil else nil
		return mln_plugin.Hit_In_Place{}
	},
	destroy = proc(instance: ^Global_State_Hit_Instance) {
		support.arc_release(instance.seen)
		instance^ = {}
	},
}

// How many features of the layer a query of the box from (0, 0) to (64, 64)
// finds.
@(require_results)
count_hits :: proc(t: ^testing.T, renderer: ^Test_Renderer, id: string, loc := #caller_location) -> int {
	query := Rendered_Query_Options {
		layer_ids = slice.clone_to_dynamic([]string{strings.clone(id)}),
		filter    = nil,
		allocator = context.allocator,
	}
	defer rendered_query_options_destroy(&query)
	hits, err := renderer_query_rendered_features(
		&renderer.renderer,
		{Screen_Coordinate{0.0, 0.0}, Screen_Coordinate{64.0, 64.0}},
		&query,
	)
	defer {
		support.destroy_list(&hits, tile_feature_destroy)
	}
	expect_no_error(t, err, loc)
	return len(hits)
}

// Four continuous frames without fades, each followed by the pool's work.
draw_four_frames :: proc(
	renderer: ^Test_Renderer,
	pool_: ^Pool,
	style: ^mln_style.Shared_Style,
	transform: ^Transform,
) {
	for _ in 0 ..< 4 {
		parameters := parameters_of(style, transform, .Continuous)
		parameters.fade_duration = time.Duration(0)
		test_renderer_events_destroy(frame_of(renderer, parameters))
		pool_run_all(pool_)
	}
}

@(test)
render__tests__dynamic_plugins__hit_cx_evaluates_global_state_layout_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	seen := shared_mutex_create(Maybe(f32)(nil))
	defer support.arc_release(seen)
	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:gs-hit-src", nil)
	plugin_err := registry_builder_add_layer_plugin(
		&builder,
		Global_State_Hit_Plugin{support.arc_clone(seen)},
		&global_state_hit_plugin_type,
	)
	require(t, plugin_err == nil, "the layer plugin registers")
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "state": { "hitSize": { "default": 17.5 } },
                "sources": { "s": { "type": "test:gs-hit-src" } },
                "layers": [{
                    "id": "gs-hit",
                    "type": "test:global-state-hit-layer",
                    "source": "s",
                    "source-layer": "pts",
                    "layout": { "hit-size": ["global-state", "hitSize"] }
                }]
            }`,
	)
	defer support.arc_release(style)

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)

	draw_four_frames(&renderer, &pool_, style, &transform)

	hits := count_hits(t, &renderer, "gs-hit")
	testing.expectf(t, hits == 1, "expected feature hit from plugin layer, got %d", hits)
	sync.mutex_guard(&seen.mutex)
	testing.expectf(
		t,
		seen.value == Maybe(f32)(17.5),
		"hit_cx_eval_layout_f32 must evaluate global-state expressions, got %v",
		seen.value,
	)
}

// What `hit_cx_evaluates_layout_at_tile_zoom_and_paint_at_camera_zoom` records.
Zoom_Hit_Probe :: struct {
	layout_size: Maybe(f32),
	paint_size:  Maybe(f32),
}

Zoom_Hit_Plugin :: struct {
	probe: ^Shared_Mutex(Zoom_Hit_Probe), // Strong.
}

Zoom_Hit_Instance :: struct {
	probe: ^Shared_Mutex(Zoom_Hit_Probe), // Strong.
}

zoom_hit_props := [?]mln_plugin.Property_Desc {
	{name = "l-size", scope = .Layout, default = mln_plugin.Property_Default_Float(1.0)},
	{name = "p-size", scope = .Paint, default = mln_plugin.Property_Default_Float(1.0), transitions = true},
}

zoom_hit_plugin_type := mln_plugin.Layer_Plugin_Type(Zoom_Hit_Plugin, Zoom_Hit_Instance, struct {}) {
	instance_type = &zoom_hit_instance_type,
	desc = proc(_plugin: ^Zoom_Hit_Plugin) -> mln_plugin.Layer_Desc {
		desc: mln_plugin.Layer_Desc
		desc.name = "test:zoom-hit-layer"
		desc.input = .Geometry_Tiles
		desc.properties = zoom_hit_props[:]
		return desc
	},
	create_instance = proc(
		plugin: ^Zoom_Hit_Plugin,
		_evaluated: ^mln_plugin.Evaluated_Layer,
	) -> (
		instance: Zoom_Hit_Instance,
		err: mln_plugin.Error,
	) {
		return Zoom_Hit_Instance{support.arc_clone(plugin.probe)}, nil
	},
	build_tile_geometry = proc(
		_plugin: ^Zoom_Hit_Plugin,
		cx: ^mln_plugin.Tile_Build_Cx,
		out: ^mln_plugin.Tile_Geometry_Builder,
	) -> mln_plugin.Error {
		return index_every_feature(cx, out)
	},
	destroy = proc(plugin: ^Zoom_Hit_Plugin) {
		support.arc_release(plugin.probe)
		plugin^ = {}
	},
}

@(rodata)
zoom_hit_instance_type := mln_plugin.Layer_Instance_Type(Zoom_Hit_Instance, struct {}) {
	evaluate = proc(_instance: ^Zoom_Hit_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
		return {passes = {.Translucent}}
	},
	prepare = proc(_instance: ^Zoom_Hit_Instance, _cx: ^mln_plugin.Prepare_Cx(struct {}), _out: ^mln_plugin.Draws) {},
	hit = proc(instance: ^Zoom_Hit_Instance, cx: ^mln_plugin.Hit_Cx) -> mln_plugin.Hit {
		sync.mutex_guard(&instance.probe.mutex)
		probe := &instance.probe.value
		layout_size, layout_err := mln_plugin.hit_cx_eval_layout_f32(cx, 0)
		probe.layout_size = layout_size if layout_err == nil else nil
		paint_size, paint_err := mln_plugin.hit_cx_eval_paint_f32(cx, 0)
		probe.paint_size = paint_size if paint_err == nil else nil
		return mln_plugin.Hit_In_Place{}
	},
	destroy = proc(instance: ^Zoom_Hit_Instance) {
		support.arc_release(instance.probe)
		instance^ = {}
	},
}

@(test)
render__tests__dynamic_plugins__hit_cx_evaluates_layout_at_tile_zoom_and_paint_at_camera_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	probe := shared_mutex_create(Zoom_Hit_Probe{})
	defer support.arc_release(probe)
	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:zoom-hit-src", nil)
	plugin_err := registry_builder_add_layer_plugin(
		&builder,
		Zoom_Hit_Plugin{support.arc_clone(probe)},
		&zoom_hit_plugin_type,
	)
	require(t, plugin_err == nil, "the layer plugin registers")
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                "version": 8,
                "sources": { "s": { "type": "test:zoom-hit-src" } },
                "layers": [{
                    "id": "zoom-hit",
                    "type": "test:zoom-hit-layer",
                    "source": "s",
                    "source-layer": "pts",
                    "layout": { "l-size": ["interpolate", ["linear"], ["zoom"], 0, 10, 1, 20] },
                    "paint": { "p-size": ["interpolate", ["linear"], ["zoom"], 0, 10, 1, 20] }
                }]
            }`,
	)
	defer support.arc_release(style)

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	// Camera at fractional zoom 0.5 renders overscaled_z = 0 tiles.
	transform := transform_at(t, {64, 64}, {zoom = 0.5})
	defer transform_destroy(&transform)

	draw_four_frames(&renderer, &pool_, style, &transform)

	testing.expect_value(t, count_hits(t, &renderer, "zoom-hit"), 1)
	sync.mutex_guard(&probe.mutex)
	p := &probe.value
	testing.expectf(
		t,
		p.layout_size == Maybe(f32)(10.0),
		"layout property in hit must evaluate at tile overscaled_z (0), got %v",
		p.layout_size,
	)
	testing.expectf(
		t,
		p.paint_size == Maybe(f32)(15.0),
		"paint property in hit must evaluate at camera zoom (0.5), got %v",
		p.paint_size,
	)
}

// What `update_elevation_bounds_fit_shadow_slab` records.
Shadow_Slab_Probe :: struct {
	tall_vertex_clip_z: Maybe(f32),
}

Tall_Shadow_Plugin :: struct {
	report_bounds: bool,
	probe:         ^Shared_Mutex(Shadow_Slab_Probe), // Strong.
}

Tall_Shadow_Instance :: struct {
	report_bounds: bool,
	probe:         ^Shared_Mutex(Shadow_Slab_Probe), // Strong.
}

tall_shadow_plugin_type := mln_plugin.Layer_Plugin_Type(Tall_Shadow_Plugin, Tall_Shadow_Instance, struct {}) {
	instance_type = &tall_shadow_instance_type,
	desc = proc(_plugin: ^Tall_Shadow_Plugin) -> mln_plugin.Layer_Desc {
		desc: mln_plugin.Layer_Desc
		desc.name = "test:tall-shadow-layer"
		desc.input = .Geometry_Tiles
		desc.is_volume = true
		desc.reports_content_elevation = true
		return desc
	},
	create_instance = proc(
		plugin: ^Tall_Shadow_Plugin,
		_evaluated: ^mln_plugin.Evaluated_Layer,
	) -> (
		instance: Tall_Shadow_Instance,
		err: mln_plugin.Error,
	) {
		return Tall_Shadow_Instance{report_bounds = plugin.report_bounds, probe = support.arc_clone(plugin.probe)}, nil
	},
	build_tile_geometry = tall_shadow_plugin_build_tile_geometry,
	destroy = proc(plugin: ^Tall_Shadow_Plugin) {
		support.arc_release(plugin.probe)
		plugin^ = {}
	},
}

tall_shadow_plugin_build_tile_geometry :: proc(
	_plugin: ^Tall_Shadow_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	if mln_plugin.tile_build_cx_feature_count(cx) > 0 {
		// Intentionally report a small tile-worker heuristic (10 m),
		// mimicking a model whose true height is only known after its
		// draw resource loads.
		vertex: [16]u8
		_ = mln_plugin.tile_geometry_builder_add_vertices(out, vertex[:], 1, 16) or_return
		mln_plugin.tile_geometry_builder_set_max_elevation(out, 10.0) or_return
	}
	return nil
}

@(rodata)
tall_shadow_instance_type := mln_plugin.Layer_Instance_Type(Tall_Shadow_Instance, struct {}) {
	evaluate = proc(_instance: ^Tall_Shadow_Instance, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
		evaluation := mln_plugin.Evaluation {
			passes = {.Translucent},
		}
		evaluation.casts_shadow = true
		return evaluation
	},
	update = proc(instance: ^Tall_Shadow_Instance, cx: ^mln_plugin.Update_Cx) {
		if instance.report_bounds && mln_plugin.update_cx_tile_count(cx) > 0 {
			_ = mln_plugin.update_cx_set_elevation_bounds(cx, 0.0, 200.0)
		}
	},
	prepare = tall_shadow_instance_prepare,
	destroy = proc(instance: ^Tall_Shadow_Instance) {
		support.arc_release(instance.probe)
		instance^ = {}
	},
}

tall_shadow_instance_prepare :: proc(
	instance: ^Tall_Shadow_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	_out: ^mln_plugin.Draws,
) {
	shadow, has_shadow := mln_plugin.frame_shadow(cx.frame)
	if !has_shadow {
		return
	}
	tile := mln_plugin.prepare_cx_tile(cx, 0)
	if tile == nil {
		return
	}
	projection, err := mln_plugin.frame_shadow_caster_projection(&shadow, mln_plugin.tile_draw_id(tile), {})
	if err == nil {
		m := glam.mat4_from_cols_array(projection.matrix_)
		clip := glam.mat4_mul_vec4(m, [4]f32{4096.0, 4096.0, 180.0, 1.0})
		sync.mutex_guard(&instance.probe.mutex)
		instance.probe.value.tall_vertex_clip_z = clip.z / clip.w
	}
}

// The depth of a vertex 180 m up in the shadow map's clip space.
@(require_results)
tall_vertex_depth :: proc(t: ^testing.T, report_bounds: bool, loc := #caller_location) -> f32 {
	probe := shared_mutex_create(Shadow_Slab_Probe{})
	defer support.arc_release(probe)
	builder := builder_with_builtins(t)
	register_stub_geometry_source(t, &builder, "test:tall-shadow-src", nil)
	plugin_err := registry_builder_add_layer_plugin(
		&builder,
		Tall_Shadow_Plugin{report_bounds = report_bounds, probe = support.arc_clone(probe)},
		&tall_shadow_plugin_type,
	)
	require(t, plugin_err == nil, "the layer plugin registers", loc)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
                    "version": 8,
                    "light": {
                        "anchor": "map",
                        "position": [1.5, 210, 45],
                        "intensity": 0.6,
                        "shadow-intensity": 1.0
                    },
                    "sources": { "s": { "type": "test:tall-shadow-src" } },
                    "layers": [{
                        "id": "tall-shadow",
                        "type": "test:tall-shadow-layer",
                        "source": "s",
                        "source-layer": "pts"
                    }]
                }`,
	)
	defer support.arc_release(style)

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({128, 128}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {128, 128}, {zoom = 15.0})
	defer transform_destroy(&transform)

	draw_four_frames(&renderer, &pool_, style, &transform)

	sync.mutex_guard(&probe.mutex)
	depth, observed := probe.value.tall_vertex_clip_z.?
	require(t, observed, "shadow caster projection was observed", loc)
	return depth
}

@(test)
render__tests__dynamic_plugins__update_elevation_bounds_fit_shadow_slab :: proc(t: ^testing.T) {
	testkit.begin(t)
	without_bounds := tall_vertex_depth(t, false)
	with_bounds := tall_vertex_depth(t, true)
	testing.expectf(
		t,
		without_bounds < 0.0 || without_bounds > 1.0,
		"180 m vertex should clip outside [0, 1] with only a 10 m bucket estimate, got %v",
		without_bounds,
	)
	testing.expectf(
		t,
		with_bounds >= 0.0 && with_bounds <= 1.0,
		"180 m vertex must stay inside [0, 1] when update reports 200 m elevation bounds, got %v",
		with_bounds,
	)
}

Blend_Destination :: Shared_Mutex(Maybe([2]u32))

Blend_Layer :: struct {
	blend:       mln_plugin.Layer_Blend,
	// Set to the size of what the layer last drew into.
	destination: ^Blend_Destination, // Strong.
}

blend_layer_destroy :: proc(self: ^Blend_Layer) {
	support.arc_release(self.destination)
	self^ = {}
}

blend_layer_type := mln_plugin.Layer_Plugin_Type(Blend_Layer, Blend_Layer, struct {}) {
	instance_type = &blend_layer_instance_type,
	desc = proc(_plugin: ^Blend_Layer) -> mln_plugin.Layer_Desc {
		return {name = "test:blend", input = .Frame}
	},
	create_instance = proc(
		plugin: ^Blend_Layer,
		_evaluated: ^mln_plugin.Evaluated_Layer,
	) -> (
		instance: Blend_Layer,
		err: mln_plugin.Error,
	) {
		return {blend = plugin.blend, destination = support.arc_clone(plugin.destination)}, nil
	},
	destroy = blend_layer_destroy,
}

@(rodata)
blend_layer_instance_type := mln_plugin.Layer_Instance_Type(Blend_Layer, struct {}) {
	evaluate = proc(instance: ^Blend_Layer, _cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
		return {passes = {.Translucent}, blend = instance.blend}
	},
	prepare = proc(instance: ^Blend_Layer, cx: ^mln_plugin.Prepare_Cx(struct {}), _out: ^mln_plugin.Draws) {
		width, height := mln_plugin.prepare_cx_destination_size(cx)
		sync.mutex_guard(&instance.destination.mutex)
		instance.destination.value = [2]u32{width, height}
	},
	destroy = blend_layer_destroy,
}

// The size of what a layer of `blend` draws into, routed to a target at half
// the map's scale.
@(require_results)
blend_destination :: proc(t: ^testing.T, blend: mln_plugin.Layer_Blend, loc := #caller_location) -> [2]u32 {
	destination := shared_mutex_create(Maybe([2]u32)(nil))
	defer support.arc_release(destination)
	builder := registry_builder_make()
	registry_builder_enable_experimental_style(&builder)
	plugin_err := registry_builder_add_layer_plugin(
		&builder,
		Blend_Layer{blend = blend, destination = support.arc_clone(destination)},
		&blend_layer_type,
	)
	require(t, plugin_err == nil, "the layer plugin registers", loc)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	style := style_from(
		t,
		registry,
		`{
            "version": 8,
            "sources": {},
            "org.maplibre.mlnrs:targets": [{ "id": "half", "max-scale": 0.5 }],
            "layers": [{ "id": "l", "type": "test:blend", "org.maplibre.mlnrs:destination-target": "half" }]
        }`,
		loc,
	)
	defer support.arc_release(style)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_at(t, {64, 64})
	defer transform_destroy(&transform)
	events := frame_of(&renderer, parameters_of(style, &transform, .Continuous))
	test_renderer_events_destroy(events)

	sync.mutex_guard(&destination.mutex)
	size, prepared := destination.value.?
	require(t, prepared, "the layer was prepared", loc)
	return size
}

@(test)
render__tests__dynamic_plugins__a_plugin_layer_whose_blend_reads_the_backdrop_draws_on_the_map_not_its_shared_target :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	testing.expect_value(t, blend_destination(t, .Normal), [2]u32{32, 32})
	testing.expect_value(t, blend_destination(t, .Screen), [2]u32{32, 32})
	testing.expect_value(t, blend_destination(t, .Multiply), [2]u32{64, 64})
}
