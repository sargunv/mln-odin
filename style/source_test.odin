#+test
#+private file
package mln_style

import "core:fmt"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// A source type of no options, which style JSON can't create.
//
// Never a value: `Source_Data(Plain)` reads the type of its field.
Plain :: struct {
	options: struct{},
}

PLAIN_INFO :: Source_Type_Info {
	name       = "test:plain",
	layer_kind = .Raster,
	from_json  = false,
}

// Nil `from_json` and `serialize`, and options that own nothing.
@(rodata)
plain_style_vtable := Style_Source_Type_VTable(Plain) {
	info = PLAIN_INFO,
}

// `Plain`'s impl of `Style_Source_Type`, which the group
// `style_source_type_vtable` finds for `Plain` in test builds.
// impl(StyleSourceType)
@(private)
plain_vtable :: proc($T: typeid) -> ^Style_Source_Type_VTable(T) where T == Plain {
	return &plain_style_vtable
}

// Writes an overscale factor or a prefetch delta.
write_debug_u8 :: proc(b: ^strings.Builder, v: u8) {
	fmt.sbprintf(b, "%d", v)
}

@(test)
source__tests__an_overscale_factor_below_the_prefetch_delta_is_logged :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		max_overscale_factor: Maybe(u8),
		prefetch_zoom_delta:  Maybe(u8),
		warns:                bool,
	}
	cases := [?]Case {
		{nil, nil, false},
		{u8(3), nil, true},
		{DEFAULT_PREFETCH_ZOOM_DELTA, nil, false},
		{u8(3), u8(2), true},
		{u8(5), u8(6), true},
		{u8(6), u8(6), false},
	}
	for c in cases {
		log_ := log_capture_make()
		defer log_capture_destroy(&log_)
		context.logger = log_.logger
		common := Source_Common {
			prefetch_zoom_delta  = c.prefetch_zoom_delta,
			max_overscale_factor = c.max_overscale_factor,
		}
		plain: struct{}
		source := source_make("source", Source_Data(Plain){options = plain})
		with_common := source_with_common(&source, common)
		source_destroy(&with_common)
		source_destroy(&source)
		warning := fmt.tprintf(
			"Parent tile overscale factor caps the prefetch delta delta=%d",
			c.max_overscale_factor.? or_else 0,
		)
		b := strings.builder_make(context.temp_allocator)
		strings.write_byte(&b, '(')
		support.write_rust_debug_maybe(&b, c.max_overscale_factor, write_debug_u8)
		strings.write_string(&b, ", ")
		support.write_rust_debug_maybe(&b, c.prefetch_zoom_delta, write_debug_u8)
		strings.write_byte(&b, ')')
		case_ := strings.to_string(b)
		count := log_capture_count(&log_, .Warn, LOG_TARGET_STYLE, warning)
		testing.expectf(t, int(c.warns) == count, "%s: expected %d, got %d", case_, int(c.warns), count)
		unchecked := log_capture_unchecked(&log_)
		testing.expectf(t, len(unchecked) == 0, "%s: %v", case_, unchecked)
		support.destroy_all(unchecked[:], log_message_destroy)
		delete(unchecked, context.allocator)
	}
}

@(test)
source__tests__custom_style_source_rejects_empty_name_and_parses_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	rejected, rejected_err := custom_style_source_type_create(
		Source_Type_Info{name = "", layer_kind = .Geometry, from_json = true},
		nil,
	)
	support.arc_release(rejected)
	testing.expect_value(t, rejected_err, Custom_Source_Error.Empty_Source_Name)

	// The type copies the name it is given.
	custom_type, custom_err := custom_style_source_type_create(
		Source_Type_Info{name = "test:custom", layer_kind = .Geometry, from_json = true},
		nil,
	)
	if custom_err != .None {
		testing.fail_now(t, "a custom source type")
	}
	// The custom type's own interface, to which `custom_type` hands its strong
	// reference.
	custom: ^Erased_Style_Source_Type = &custom_type.erased_style_source_type
	source_types := [1]^Erased_Style_Source_Type{custom}
	registry := support.arc_create(
		style_registry_make(functions_with_builtins(), {}, source_types[:], {}, {}),
		style_registry_destroy,
	)
	defer support.arc_release(registry)
	json_ := `{"version":8,"sources":{"s":{"type":"test:custom","url":"x","volatile":true}},"layers":[]}`
	style, style_err := style_from_json(registry, json_)
	if style_err != nil {
		testing.fail_now(t, style_err.message)
	}
	defer style_destroy(&style)
	source := source_list_get(style.sources, "s")
	if source == nil {
		testing.fail_now(t, "source parsed")
	}
	info := source_info(source)
	testing.expect_value(t, info.name, "test:custom")
	testing.expect(t, source.common.volatile)
	data := custom_source_data_recover(source)
	if data == nil {
		testing.fail_now(t, "custom data")
	}
	testing.expect(t, strings.contains(custom_source_data_options_json(data), `"url":"x"`))
	serialized := source_serialize(source)
	defer serde_json.value_destroy(&serialized)
	testing.expect(t, serde_json.value_equal(serde_json.value_index(serialized, "type"), "test:custom"))
	serialized_again := source_serialize(source)
	defer serde_json.value_destroy(&serialized_again)
	testing.expect(t, serde_json.value_equal(serde_json.value_index(serialized_again, "volatile"), true))
}

// A custom source keeps the options JSON it was given, whatever it is, but for
// a `volatile` of its own.
@(test)
port__source__custom_options_json_serializes_as_it_is :: proc(t: ^testing.T) {
	testkit.begin(t)
	released: int
	parser :: proc(released: ^int) -> Custom_Source_Parser {
		return support.arc_closure_create(
			released,
			proc(
				env: rawptr,
				id: string,
				options_json: string,
			) -> (
				description: Erased_Description,
				err: Maybe(string),
			) {return nil, nil},
			proc(env: ^^int) {env^^ += 1},
		)
	}
	_, empty := custom_style_source_type_create({"", .Geometry, true}, parser(&released))
	testing.expect_value(t, empty, Custom_Source_Error.Empty_Source_Name)
	testing.expect_value(t, released, 1)
	b := strings.builder_make(context.temp_allocator)
	custom_source_error_format(&b, empty)
	testing.expect_value(t, strings.to_string(b), "custom source type name must not be empty")

	custom, err := custom_style_source_type_create({"test:custom", .Geometry, true}, parser(&released))
	testing.expect_value(t, err, Custom_Source_Error.None)
	cases := [][3]string {
		// (the options, what they serialize to, and when the source is volatile)
		{`{"type":"mine","a":["b"]}`, `{"type":"mine","a":["b"]}`, `{"type":"mine","a":["b"],"volatile":true}`},
		{`{"volatile":["yes"],"a":1}`, `{"a":1,"type":"test:custom"}`, `{"volatile":true,"a":1,"type":"test:custom"}`},
		{`["text"]`, `{"type":"test:custom"}`, `{"type":"test:custom","volatile":true}`},
		{`{"a":`, `{"type":"test:custom"}`, `{"type":"test:custom","volatile":true}`},
	}
	for c in cases {
		source := custom_style_source_type_create_source(custom, "source", c[0])
		defer source_destroy(&source)
		volatile_source := source_with_common(&source, {volatile = true})
		defer source_destroy(&volatile_source)
		for s, i in ([]^Source{&source, &volatile_source}) {
			json := source_serialize(s)
			defer serde_json.value_destroy(&json)
			testing.expect_value(t, serde_json.to_string(json, context.temp_allocator), c[i + 1])
		}
		data := custom_source_data_clone(custom_source_data_recover(&source))
		defer custom_source_data_destroy(&data)
		testing.expect_value(t, custom_source_data_options_json(&data), c[0])
		testing.expect(t, source_data_recover(Image_Source_Type, &source) == nil)
	}
	support.arc_release(custom)
	testing.expect_value(t, released, 2)
}

// Sources are the same only with the same id, instance, common members and
// data.
@(test)
port__source__each_part_tells_sources_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := image_source("source", {})
	defer source_destroy(&source)
	others := [?]Source {
		image_source("source", {}),
		source_from_erased("source", erased_source_retain(source.data)),
		source_from_erased("other", erased_source_retain(source.data)),
		source_with_data(&source, Source_Data(Image_Source_Type){options = Image_Source_Options{}}),
		source_with_common(&source, {prefetch_zoom_delta = u8(0)}),
		source_with_common(&source, {max_overscale_factor = u8(9)}),
		source_with_common(&source, {minimum_tile_update_interval = 1}),
		source_with_common(&source, {volatile = true}),
	}
	for &other, i in others {
		testing.expectf(t, !source_ptr_eq(&source, &other), "%d", i)
		source_destroy(&other)
	}
	again := source_with_common(&source, {})
	defer source_destroy(&again)
	testing.expect(t, source_ptr_eq(&source, &again))
}

// A list keeps its sources in the order they were added.
@(test)
port__source__list__a_list_keeps_the_order_of_its_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids :: proc(list: ^Source_List) -> string {
		b := strings.builder_make(context.temp_allocator)
		source_list_debug_format(&b, list)
		return strings.to_string(b)
	}
	list: Source_List
	defer source_list_destroy(&list)
	testing.expect(t, source_list_is_empty(&list) && source_list_get(&list, "a") == nil)
	for id in ([]string{"a", "b", "c", "d"}) {
		source_list_set(&list, image_source(id, {}))
	}
	before := source_list_clone(&list)
	defer source_list_destroy(&before)
	source_list_set(&list, video_source("b", nil, {}))
	removed, ok := source_list_remove(&list, "a")
	defer source_destroy(&removed)
	testing.expect(t, ok && source_id(&removed) == "a")
	_, again := source_list_remove(&list, "a")
	testing.expect(t, !again)
	testing.expect_value(t, ids(&list), `["b", "c", "d"]`)
	testing.expect_value(t, ids(&before), `["a", "b", "c", "d"]`)
	testing.expect_value(t, source_info(source_list_get(&list, "b")).name, "video")
	testing.expect_value(t, source_info(source_list_get(&before, "b")).name, "image")
	count := 0
	it := source_list_iter(&list)
	for source in source_list_iter_next(&it) {
		testing.expect(t, source == source_list_get(&list, source_id(source)))
		count += 1
	}
	testing.expect_value(t, count, source_list_len(&list))
}

// The options' `_equal` and `_clone` procs.
@(test)
port__source__options_compare_by_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := Image_Source_Options {
		url = strings.clone("a"),
		coordinates = {0 = {1, 2}},
		allocator = context.allocator,
	}
	defer image_source_options_destroy(&image)
	image_copy := image_source_options_clone(&image)
	defer image_source_options_destroy(&image_copy)
	testing.expect(t, image_source_options_equal(&image, &image_copy))
	image_copy.coordinates[3] = {1, 0}
	testing.expect(t, !image_source_options_equal(&image, &image_copy))
	image_copy.coordinates = image.coordinates
	delete(image_copy.url.?)
	image_copy.url = nil
	testing.expect(t, !image_source_options_equal(&image, &image_copy))

	urls :: proc(urls: ..string) -> [dynamic]string {
		owned := make([dynamic]string)
		for url in urls {
			append(&owned, strings.clone(url))
		}
		return owned
	}
	videos := [?]Source {
		video_source("v", urls("a", "b"), {}),
		video_source("v", urls("a", "b"), {}),
		video_source("v", urls("a"), {}),
		video_source("v", urls("a", "b"), {3 = {1, 1}}),
	}
	defer for &video in videos {
		source_destroy(&video)
	}
	first := &source_data_recover(Video_Source_Type, &videos[0]).options
	for &video, i in videos {
		options := &source_data_recover(Video_Source_Type, &video).options
		testing.expectf(t, video_source_options_equal(first, options) == (i <= 1), "%d", i)
	}
}
