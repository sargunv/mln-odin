#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
@(require) import "core:time" // feature: video
import mln_engine "mln:engine"
@(require) import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// An image over `bytes_`, which it borrows.
pixels :: proc(width, height, stride: u32, bytes_: []u8) -> mln_premultiplied_rgba8_image {
	return mln_premultiplied_rgba8_image {
		size = size_of(mln_premultiplied_rgba8_image),
		width = width,
		height = height,
		stride = stride,
		pixels = raw_data(bytes_),
		byte_length = uint(len(bytes_)),
	}
}

// The message of `err`. Fails the test and returns "" when `err` is nil.
message_of_failure :: proc(t: ^testing.T, err: Error, loc := #caller_location) -> string {
	if !testing.expect(t, err != nil, "the call succeeded", loc = loc) {
		return ""
	}
	return err.message
}

@(test)
style__tests__padded_rows_pack_and_short_buffers_fail :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The error of `image` for `image_`. Frees the copy.
	pack :: proc(image_: mln_premultiplied_rgba8_image) -> Error {
		image_ := image_
		packed, err := image(&image_)
		mln_style.bitmap_image_destroy(&packed)
		return err
	}
	padded := [?]u8{1, 2, 3, 4, 9, 9, 5, 6, 7, 8, 9, 9}
	whole := pixels(1, 2, 6, padded[:])
	packed, err := image(&whole)
	defer mln_style.bitmap_image_destroy(&packed)
	testing.expect(t, err == nil)
	testing.expect(t, slice.equal(packed.data[:], []u8{1, 2, 3, 4, 5, 6, 7, 8}))
	// The last row needs no padding.
	testing.expect(t, pack(pixels(1, 2, 6, padded[:10])) == nil)
	testing.expect_value(t, message_of_failure(t, pack(pixels(1, 2, 6, padded[:9]))), "image byte_length is too small")
	testing.expect(t, strings.contains(message_of_failure(t, pack(pixels(1, 2, 3, padded[:]))), "stride"))
	testing.expect(t, strings.contains(message_of_failure(t, pack(pixels(0, 2, 6, padded[:]))), "dimensions"))
	no_pixels := pixels(1, 1, 4, padded[:])
	no_pixels.pixels = nil
	testing.expect_value(t, message_of_failure(t, pack(no_pixels)), "image pixels must not be null")
}

@(test)
style__tests__stretches_widen_and_increase :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(intervals: []mln_image_stretch) -> (values: mln_style.Image_Stretches, err: Error) {
		return stretches(raw_data(intervals), uint(len(intervals)), "stretch_x")
	}
	values, err := check({{0.0, 1.0}, {1.0, 2.0}})
	defer delete(values)
	testing.expect(t, err == nil)
	testing.expect(t, slice.equal(values[:], []mln_style.Image_Stretch{{0.0, 1.0}, {1.0, 2.0}}))
	_, err = check({{2.0, 1.0}})
	testing.expect_value(t, message_of_failure(t, err), "stretch_x intervals must have a positive width")
	_, err = check({{0.0, 2.0}, {1.0, 3.0}})
	testing.expect_value(t, message_of_failure(t, err), "stretch_x intervals must increase and must not overlap")
	_, err = check({{0.0, math.nan_f32()}})
	testing.expect_value(t, message_of_failure(t, err), "stretch_x intervals must be finite")
}

@(test)
style__tests__bounds_stay_on_the_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	corner :: proc(latitude, longitude: f64) -> mln_lat_lng {
		return mln_lat_lng{latitude = latitude, longitude = longitude}
	}
	_, err := style_bounds(mln_lat_lng_bounds{southwest = corner(-1.0, -1.0), northeast = corner(1.0, 1.0)})
	testing.expect(t, err == nil)
	_, inverted := style_bounds(mln_lat_lng_bounds{southwest = corner(1.0, 1.0), northeast = corner(-1.0, -1.0)})
	testing.expect(t, strings.contains(message_of_failure(t, inverted), "southwest must be less than or equal"))
}

@(test)
style__tests__video_corners_require_four_valid_coordinates :: proc(t: ^testing.T) {
	testkit.begin(t)
	valid := [?]mln_lat_lng {
		{latitude = 1.0, longitude = 0.0},
		{latitude = 1.0, longitude = 1.0},
		{latitude = 0.0, longitude = 1.0},
		{latitude = 0.0, longitude = 0.0},
	}
	_, err := corners("video", raw_data(valid[:]), 4)
	testing.expect(t, err == nil)
	_, err = corners("video", raw_data(valid[:]), 3)
	testing.expect_value(t, message_of_failure(t, err), "video source coordinate_count must be 4")
	_, err = corners("video", nil, 4)
	testing.expect(t, err != nil)
}

// What the oracle answered (testdata/style/README.md), by case.
Refusals :: struct {
	t:       ^testing.T,
	answers: map[string]string,
	seen:    map[string]bool,
}

// Reads the answers of the cases whose name begins with one of `prefixes`, or
// with none of them when `others`. Returns temp memory.
refusals_read :: proc(t: ^testing.T, prefixes: []string, others: bool) -> Refusals {
	path := testkit.package_file("testdata/style/checks.txt")
	golden, err := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, err == nil, "could not read %s: %v", path, err)
	result := Refusals {
		t       = t,
		answers = make(map[string]string, context.temp_allocator),
		seen    = make(map[string]bool, context.temp_allocator),
	}
	for line in strings.split_lines(string(golden), context.temp_allocator) {
		if line == "" {
			continue
		}
		name, _, answer := strings.partition(line, "\t")
		when !FEATURE_VIDEO {
			if strings.has_prefix(name, "video source ") {
				continue
			}
		}
		listed := false
		for prefix in prefixes {
			listed ||= strings.has_prefix(name, prefix)
		}
		if listed != others {
			result.answers[name] = answer
		}
	}
	return result
}

// Checks the answer of the case `name`: `status_` and `diagnostic`'s message.
expect_refusal :: proc(
	self: ^Refusals,
	name: string,
	status_: mln_status,
	diagnostic: ^mln_diagnostic,
	loc := #caller_location,
) {
	expected, known := self.answers[name]
	testing.expectf(self.t, known, "%s: the golden has no such case", name, loc = loc)
	got := fmt.tprintf("%d %s", i32(status_), string(cstring(&diagnostic.message[0])))
	testing.expectf(self.t, got == expected, "%s: got %s, expected %s", name, got, expected, loc = loc)
	self.seen[name] = true
	diagnostic.message[0] = 0
}

// Every case that was read must have been checked.
expect_all_refusals :: proc(self: ^Refusals, loc := #caller_location) {
	for name in self.answers {
		testing.expectf(self.t, name in self.seen, "%s: not checked", name, loc = loc)
	}
	testing.expect(self.t, len(self.answers) > 0, loc = loc)
}

// Borrows `text`; the null view when it is empty.
text_view :: proc(text: string) -> mln_buffer_view {
	return mln_buffer_view{data = raw_data(text) if text != "" else nil, size = uint(len(text))}
}

INVALID_UTF_8 :: "a\xffb"

// The IDs, JSON texts and documents that the functions of style.h, and the
// cluster functions of query.h, refuse before they look up the map.
@(test)
port__style__refuses_as_the_rust_api :: proc(t: ^testing.T) {
	testkit.begin(t)
	refusals := refusals_read(t, {"image ", "dynamic image ", "update image ", "image source ", "video source "}, true)
	diagnostic := mln_diagnostic {
		size = size_of(mln_diagnostic),
	}
	ok := text_view("a")
	empty := text_view("")
	Kind :: struct {
		name:  string,
		value: mln_buffer_view,
	}
	kinds := [?]Kind{{"empty", empty}, {"null", {data = nil, size = 1}}, {"utf-8", text_view(INVALID_UTF_8)}}

	Texts :: struct {
		name:  string,
		count: int,
		call:  proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status,
	}
	calls := [?]Texts{{"set_global_state_property", 2, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_set_global_state_property(NULL, v[0], v[1], nil, d)
			}}, {"add_style_source_json", 2, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_add_style_source_json(NULL, v[0], v[1], nil, d)
			}}, {"remove_style_source", 1, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_remove_style_source(NULL, v[0], nil, d)
			}}, {"get_style_source_json", 1, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_get_style_source_json(NULL, v[0], nil, d)
			}}, {"remove_style_image", 1, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_remove_style_image(NULL, v[0], nil, d)
			}}, {"get_style_image", 1, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_get_style_image(NULL, v[0], nil, d)
			}}, {"add_style_layer_json", 2, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_add_style_layer_json(NULL, v[0], v[1], nil, d)
			}}, {"remove_style_layer", 1, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_remove_style_layer(NULL, v[0], nil, d)
			}}, {"move_style_layer", 2, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_move_style_layer(NULL, v[0], v[1], nil, d)
			}}, {"get_style_layer_json", 1, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_get_style_layer_json(NULL, v[0], nil, d)
			}}, {"set_style_layer_property", 3, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_set_style_layer_property(NULL, v[0], v[1], v[2], nil, d)
			}}, {"get_style_layer_property", 2, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_get_style_layer_property(NULL, v[0], v[1], nil, d)
			}}, {"set_style_root_property", 2, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_set_style_root_property(NULL, v[0], v[1], nil, d)
			}}, {"get_style_root_property", 1, proc(v: [3]mln_buffer_view, d: ^mln_diagnostic) -> mln_status {
				return _export_mln_map_get_style_root_property(NULL, v[0], nil, d)
			}}}
	for call in calls {
		status_ := call.call({ok, ok, ok}, &diagnostic)
		expect_refusal(&refusals, fmt.tprintf("%s ok", call.name), status_, &diagnostic)
		for at in 0 ..< call.count {
			for kind in kinds {
				// The arguments from `at` on are bad: the first is the one named.
				args: [3]mln_buffer_view
				for &arg, i in args {
					arg = ok if i < at else kind.value
				}
				status_ = call.call(args, &diagnostic)
				expect_refusal(&refusals, fmt.tprintf("%s %d %s", call.name, at, kind.name), status_, &diagnostic)
			}
		}
	}
	d := &diagnostic
	expect_refusal(&refusals, "get_global_state", _export_mln_map_get_global_state(NULL, nil, d), d)
	expect_refusal(&refusals, "list_style_sources", _export_mln_map_list_style_sources(NULL, nil, d), d)
	expect_refusal(&refusals, "list_style_layers", _export_mln_map_list_style_layers(NULL, nil, d), d)

	source_options_ :: proc(
		refusals: ^Refusals,
		name: string,
		id: mln_buffer_view,
		options: ^mln_style_source_options,
		d: ^mln_diagnostic,
		loc := #caller_location,
	) {
		status_ := _export_mln_map_set_style_source_options(NULL, id, options, nil, d)
		expect_refusal(refusals, fmt.tprintf("source options %s", name), status_, d, loc)
	}
	source := mln_style_source_options {
		size        = size_of(mln_style_source_options),
		fields      = {.VOLATILE, .SYNCHRONOUS_TILING},
		is_volatile = true,
	}
	source_options_(&refusals, "ok", ok, &source, d)
	source_options_(&refusals, "null", ok, nil, d)
	source_options_(&refusals, "id", empty, nil, d)
	source.fields = transmute(mln_style_source_option_fields)u32(4)
	source_options_(&refusals, "bit", ok, &source, d)
	source = {
		size = 3,
	}
	source_options_(&refusals, "size", ok, &source, d)

	geojson_ :: proc(
		refusals: ^Refusals,
		name: string,
		id: mln_buffer_view,
		kind: mln_json_document_kind,
		text: mln_buffer_view,
		d: ^mln_diagnostic,
		loc := #caller_location,
	) {
		document := mln_json_document {
			size = size_of(mln_json_document),
			kind = kind,
			data = {text = text},
		}
		status_ := _export_mln_map_set_geo_json_source_data(NULL, id, &document, nil, d)
		expect_refusal(refusals, fmt.tprintf("geojson %s", name), status_, d, loc)
	}
	geojson_(&refusals, "url", ok, .URL, ok, d)
	geojson_(&refusals, "url empty", ok, .URL, empty, d)
	geojson_(&refusals, "url utf-8", ok, .URL, kinds[2].value, d)
	geojson_(&refusals, "text", ok, .TEXT, ok, d)
	geojson_(&refusals, "text empty", ok, .TEXT, empty, d)
	geojson_(&refusals, "text null", ok, .TEXT, kinds[1].value, d)
	geojson_(&refusals, "text utf-8", ok, .TEXT, kinds[2].value, d)
	geojson_(&refusals, "kind", ok, mln_json_document_kind(3), ok, d)
	geojson_(&refusals, "id", empty, mln_json_document_kind(3), ok, d)
	expect_refusal(&refusals, "geojson null", _export_mln_map_set_geo_json_source_data(NULL, ok, nil, nil, d), d)

	cluster_ :: proc(
		refusals: ^Refusals,
		name: string,
		id: mln_buffer_view,
		selection: ^mln_cluster_feature_selection,
		d: ^mln_diagnostic,
		loc := #caller_location,
	) {
		status_ := _export_mln_map_get_cluster_features(NULL, id, 1, selection, nil, d)
		expect_refusal(refusals, fmt.tprintf("cluster %s", name), status_, d, loc)
	}
	selection := mln_cluster_feature_selection {
		size = size_of(mln_cluster_feature_selection),
		kind = .CHILDREN,
	}
	cluster_(&refusals, "children", ok, &selection, d)
	selection.kind = .LEAVES
	selection.data.leaves.limit = 10
	cluster_(&refusals, "leaves", ok, &selection, d)
	selection.kind = mln_cluster_feature_kind(3)
	cluster_(&refusals, "kind", ok, &selection, d)
	selection.kind = mln_cluster_feature_kind(0)
	cluster_(&refusals, "kind 0", ok, &selection, d)
	cluster_(&refusals, "null", ok, nil, d)
	cluster_(&refusals, "id", empty, nil, d)
	selection.size = 3
	cluster_(&refusals, "size", ok, &selection, d)
	expect_refusal(&refusals, "expansion zoom ok", _export_mln_map_get_cluster_expansion_zoom(NULL, ok, 1, nil, d), d)
	for kind in kinds {
		status_ := _export_mln_map_get_cluster_expansion_zoom(NULL, kind.value, 1, nil, d)
		expect_refusal(&refusals, fmt.tprintf("expansion zoom %s", kind.name), status_, d)
	}
	// These parse their filter against the map's functions, so they look up the
	// map first.
	expect_refusal(&refusals, "rendered map first", _export_mln_map_query_rendered_features(NULL, nil, nil, nil, d), d)
	expect_refusal(&refusals, "source map first", _export_mln_map_query_source_features(NULL, empty, nil, nil, d), d)
	expect_all_refusals(&refusals)
}

// The images and the options of images and sources that the functions of style.h
// refuse before they look up the map.
@(test)
port__style__refuses_options_as_the_rust_api :: proc(t: ^testing.T) {
	testkit.begin(t)
	refusals := refusals_read(
		t,
		{"image ", "dynamic image ", "update image ", "image source ", "video source "},
		false,
	)
	diagnostic := mln_diagnostic {
		size = size_of(mln_diagnostic),
	}
	d := &diagnostic
	ok := text_view("a")
	empty := text_view("")
	bytes_: [64]u8
	nan, inf := math.nan_f32(), math.inf_f32(1)

	image_ :: proc(
		refusals: ^Refusals,
		name: string,
		picture: mln_premultiplied_rgba8_image,
		options: ^mln_style_image_options,
		loc := #caller_location,
	) {
		picture := picture
		diagnostic := mln_diagnostic {
			size = size_of(mln_diagnostic),
		}
		status_ := _export_mln_map_set_style_image(NULL, text_view("a"), &picture, options, nil, &diagnostic)
		expect_refusal(refusals, fmt.tprintf("image %s", name), status_, &diagnostic, loc)
	}
	sized_pixels :: proc(width, height, stride: u32, data: []u8, length: uint) -> mln_premultiplied_rgba8_image {
		result := pixels(width, height, stride, data)
		result.byte_length = length
		return result
	}
	one := pixels(1, 1, 4, bytes_[:4])
	image_(&refusals, "ok", one, nil)
	picture := pixels(0, 1, 4, bytes_[:4])
	expect_refusal(&refusals, "image id", _export_mln_map_set_style_image(NULL, empty, &picture, nil, nil, d), d)
	image_(&refusals, "width", pixels(0, 1, 4, {}), nil)
	image_(&refusals, "height", pixels(1, 0, 4, {}), nil)
	image_(&refusals, "row overflow", pixels(0x40000000, 1, 0xFFFFFFFF, bytes_[:4]), nil)
	image_(&refusals, "row overflow before stride", pixels(0x40000000, 1, 0, bytes_[:4]), nil)
	image_(&refusals, "widest row", pixels(0x3FFFFFFF, 1, 0xFFFFFFFB, bytes_[:4]), nil)
	image_(&refusals, "stride", sized_pixels(2, 1, 7, nil, 4), nil)
	image_(&refusals, "pixels", sized_pixels(1, 1, 4, nil, 0), nil)
	image_(&refusals, "length", pixels(1, 2, 8, bytes_[:11]), nil)
	image_(&refusals, "length without padding", pixels(1, 2, 8, bytes_[:12]), nil)
	image_(&refusals, "tall length", pixels(1, 0xFFFFFFFF, 0xFFFFFFFF, bytes_[:]), nil)
	image_(&refusals, "size", {size = 3}, nil)
	expect_refusal(&refusals, "image null", _export_mln_map_set_style_image(NULL, ok, nil, nil, nil, d), d)

	Options :: mln_style_image_options
	SIZE :: size_of(mln_style_image_options)
	Fields :: mln_style_image_option_fields
	all := transmute(Fields)u32(0xFF)
	Case :: struct {
		name:    string,
		options: Options,
	}
	stretch :: proc(pairs: ..mln_image_stretch) -> ^mln_image_stretch {
		return raw_data(slice.clone(pairs, context.temp_allocator))
	}
	cases := [?]Case {
		{"no options", {size = SIZE}},
		{"bit", {size = SIZE, fields = transmute(Fields)u32(0x100), pixel_ratio = nan}},
		{"options size", {size = 3}},
		{"pixel_ratio 0.0", {size = SIZE, fields = {.PIXEL_RATIO}, pixel_ratio = 0}},
		{"pixel_ratio -1.0", {size = SIZE, fields = {.PIXEL_RATIO}, pixel_ratio = -1}},
		{"pixel_ratio nan", {size = SIZE, fields = {.PIXEL_RATIO}, pixel_ratio = nan}},
		{"pixel_ratio inf", {size = SIZE, fields = {.PIXEL_RATIO}, pixel_ratio = inf}},
		{"pixel_ratio 0.5", {size = SIZE, fields = {.PIXEL_RATIO}, pixel_ratio = 0.5}},
		{"pixel_ratio unset", {size = SIZE, pixel_ratio = nan}},
		{"both stretches", {size = SIZE, fields = {.STRETCH_X, .STRETCH_Y}, stretch_x_count = 1, stretch_y_count = 1}},
		{"content ok", {size = SIZE, fields = {.CONTENT}, content = {0, 0, 1, 1}}},
		{"content point", {size = SIZE, fields = {.CONTENT}, content = {0.5, 0.5, 0.5, 0.5}}},
		{"content x", {size = SIZE, fields = {.CONTENT}, content = {1, 0, 0, 1}}},
		{"content y", {size = SIZE, fields = {.CONTENT}, content = {0, 1, 1, 0}}},
		{"content left nan", {size = SIZE, fields = {.CONTENT}, content = {nan, 0, 1, 1}}},
		{"content top inf", {size = SIZE, fields = {.CONTENT}, content = {0, inf, 1, 1}}},
		{"content right inf", {size = SIZE, fields = {.CONTENT}, content = {0, 0, inf, 1}}},
		{"content bottom nan", {size = SIZE, fields = {.CONTENT}, content = {0, 0, 1, nan}}},
		{"content negative", {size = SIZE, fields = {.CONTENT}, content = {-1, 0, 1, 1}}},
		{"content outside", {size = SIZE, fields = {.CONTENT}, content = {0, 0, 2, 1}}},
		{"content unset", {size = SIZE, content = {1, 0, 0, nan}}},
		{
			"text fits",
			{
				size = SIZE,
				fields = {.TEXT_FIT_WIDTH, .TEXT_FIT_HEIGHT},
				text_fit_width = mln_style_image_text_fit(3),
				text_fit_height = mln_style_image_text_fit(3),
			},
		},
		{
			"text fits unset",
			{size = SIZE, text_fit_width = mln_style_image_text_fit(3), text_fit_height = mln_style_image_text_fit(3)},
		},
		{"flags", {size = SIZE, fields = {.SDF, .KEEP_UNUSED}, sdf = true, keep_unused = true}},
		{
			"order",
			{
				size = SIZE,
				fields = all,
				pixel_ratio = 0,
				stretch_x_count = 1,
				content = {left = nan},
				text_fit_width = mln_style_image_text_fit(9),
			},
		},
		{
			"order stretch",
			{
				size = SIZE,
				fields = all,
				pixel_ratio = 1,
				stretch_y_count = 1,
				content = {left = nan},
				text_fit_width = mln_style_image_text_fit(9),
			},
		},
		{
			"order content",
			{
				size = SIZE,
				fields = all,
				pixel_ratio = 1,
				content = {left = nan},
				text_fit_width = mln_style_image_text_fit(9),
			},
		},
	}
	for &c in cases {
		image_(&refusals, c.name, one, &c.options)
	}
	before := Options {
		size   = SIZE,
		fields = transmute(Fields)u32(0x100),
	}
	image_(&refusals, "before options", pixels(0, 1, 4, bytes_[:4]), &before)
	for fit in 0 ..< 4 {
		options := Options {
			size           = SIZE,
			fields         = {.TEXT_FIT_WIDTH},
			text_fit_width = mln_style_image_text_fit(fit),
		}
		image_(&refusals, fmt.tprintf("text_fit_width %d", fit), one, &options)
		options = {
			size            = SIZE,
			fields          = {.TEXT_FIT_HEIGHT},
			text_fit_height = mln_style_image_text_fit(fit),
		}
		image_(&refusals, fmt.tprintf("text_fit_height %d", fit), one, &options)
	}
	Stretch_Case :: struct {
		name:  string,
		first: ^mln_image_stretch,
		count: uint,
		set:   bool,
	}
	stretch_cases := [?]Stretch_Case {
		{"ok", stretch({0, 0.5}, {0.5, 1}), 2, true},
		{"same", stretch({1, 1}), 1, true},
		{"backwards", stretch({2, 1}), 1, true},
		{"overlap", stretch({0, 0.5}, {0.25, 1}), 2, true},
		{"from nan", stretch({nan, 1}), 1, true},
		{"to inf", stretch({0, inf}), 1, true},
		{"negative", stretch({-1, 1}), 1, true},
		{"outside", stretch({0, 1.5}), 1, true},
		{"second backwards", stretch({0, 0.5}, {1, 0.75}), 2, true},
		{"null", nil, 1, true},
		{"none", nil, 0, true},
		{"unset", nil, 1, false},
	}
	for c in stretch_cases {
		x := Options {
			size            = SIZE,
			fields          = {.STRETCH_X} if c.set else {},
			stretch_x       = c.first,
			stretch_x_count = c.count,
		}
		image_(&refusals, fmt.tprintf("stretch_x %s", c.name), one, &x)
		y := Options {
			size            = SIZE,
			fields          = {.STRETCH_Y} if c.set else {},
			stretch_y       = c.first,
			stretch_y_count = c.count,
		}
		image_(&refusals, fmt.tprintf("stretch_y %s", c.name), one, &y)
	}

	dynamic_ :: proc(
		refusals: ^Refusals,
		name: string,
		id: mln_buffer_view,
		width, height: u32,
		options: ^mln_style_image_options,
		d: ^mln_diagnostic,
		loc := #caller_location,
	) {
		status_ := _export_mln_map_set_dynamic_style_image(NULL, id, width, height, options, nil, d)
		expect_refusal(refusals, fmt.tprintf("dynamic image %s", name), status_, d, loc)
	}
	dynamic_(&refusals, "ok", ok, 2, 3, nil, d)
	dynamic_(&refusals, "id", empty, 0, 3, nil, d)
	dynamic_(&refusals, "utf-8", text_view(INVALID_UTF_8), 0, 3, nil, d)
	dynamic_(&refusals, "width", ok, 0, 3, nil, d)
	dynamic_(&refusals, "height", ok, 2, 0, nil, d)
	dynamic_(&refusals, "huge", ok, max(u32), max(u32), nil, d)
	no_ratio := Options {
		size   = SIZE,
		fields = {.PIXEL_RATIO},
	}
	dynamic_(&refusals, "options", ok, 0, 3, &no_ratio, d)

	expect_refusal(&refusals, "update image ok", _export_mln_map_update_style_image(NULL, ok, &one, nil, d), d)
	expect_refusal(&refusals, "update image id", _export_mln_map_update_style_image(NULL, empty, nil, nil, d), d)
	expect_refusal(&refusals, "update image null", _export_mln_map_update_style_image(NULL, ok, nil, nil, d), d)
	expect_refusal(&refusals, "update image width", _export_mln_map_update_style_image(NULL, ok, &picture, nil, d), d)

	source_ :: proc(
		refusals: ^Refusals,
		name: string,
		options: mln_image_source_options,
		id := "a",
		loc := #caller_location,
	) {
		options := options
		options.size = size_of(mln_image_source_options)
		diagnostic := mln_diagnostic {
			size = size_of(mln_diagnostic),
		}
		status_ := _export_mln_map_update_image_source(NULL, text_view(id), &options, nil, &diagnostic)
		expect_refusal(refusals, fmt.tprintf("image source %s", name), status_, &diagnostic, loc)
	}
	corners_ := [?]mln_lat_lng{{1, 0}, {1, 1}, {0, 1}, {0, 0}, {0, 0}}
	nan_corner := [?]mln_lat_lng{{1, 0}, {1, 1}, {0, math.nan_f64()}, {91, 0}}
	steep_corner := [?]mln_lat_lng{{1, 0}, {1, 1}, {91, 0}, {0, math.nan_f64()}}
	unknown := transmute(mln_image_source_option_fields)u32(8)
	source_(&refusals, "ok", {})
	source_(
		&refusals,
		"all",
		{fields = {.COORDINATES, .URL}, coordinates = &corners_[0], coordinate_count = 4, url = ok},
	)
	source_(&refusals, "id", {fields = unknown}, id = "")
	source_(&refusals, "bit", {fields = unknown})
	expect_refusal(&refusals, "image source null", _export_mln_map_update_image_source(NULL, ok, nil, nil, d), d)
	source_(&refusals, "corners", {fields = {.COORDINATES}, coordinates = &corners_[0], coordinate_count = 4})
	source_(&refusals, "3 corners", {fields = {.COORDINATES}, coordinates = &corners_[0], coordinate_count = 3})
	source_(&refusals, "5 corners", {fields = {.COORDINATES}, coordinates = &corners_[0], coordinate_count = 5})
	source_(&refusals, "null corners", {fields = {.COORDINATES}, coordinate_count = 4})
	source_(&refusals, "nan corner", {fields = {.COORDINATES}, coordinates = &nan_corner[0], coordinate_count = 4})
	source_(&refusals, "steep corner", {fields = {.COORDINATES}, coordinates = &steep_corner[0], coordinate_count = 4})
	source_(&refusals, "corners unset", {coordinate_count = 3})
	source_(&refusals, "url empty", {fields = {.URL}})
	source_(&refusals, "url utf-8", {fields = {.URL}, url = text_view(INVALID_UTF_8)})
	source_(&refusals, "image", {fields = {.IMAGE}, image = one})
	source_(&refusals, "image width", {fields = {.IMAGE}, image = picture})
	source_(&refusals, "image stride", {fields = {.IMAGE}, image = pixels(1, 1, 3, bytes_[:4])})
	source_(&refusals, "both", {fields = {.URL, .IMAGE}, image = picture})
	source_(&refusals, "corners before both", {fields = {.COORDINATES, .URL, .IMAGE}, coordinate_count = 3})

	when FEATURE_VIDEO {
		video_ :: proc(
			refusals: ^Refusals,
			name: string,
			options: mln_video_source_options,
			id := "a",
			loc := #caller_location,
		) {
			options := options
			options.size = size_of(mln_video_source_options)
			diagnostic := mln_diagnostic {
				size = size_of(mln_diagnostic),
			}
			status_ := _export_mln_map_update_video_source(NULL, text_view(id), &options, nil, &diagnostic)
			expect_refusal(refusals, fmt.tprintf("video source %s", name), status_, &diagnostic, loc)
		}
		playback := mln_video_playback(2)
		no_ms := math.nan_f64()
		video_unknown := transmute(mln_video_source_option_fields)u32(8)
		video_(&refusals, "ok", {})
		video_(
			&refusals,
			"all",
			{
				fields = {.COORDINATES, .PLAYBACK, .POSITION_MS},
				coordinates = &corners_[0],
				coordinate_count = 4,
				playback = .PAUSED,
				position_ms = 1.5,
			},
		)
		video_(&refusals, "id", {fields = video_unknown}, id = "")
		video_(&refusals, "bit", {fields = video_unknown})
		expect_refusal(&refusals, "video source null", _export_mln_map_update_video_source(NULL, ok, nil, nil, d), d)
		video_(&refusals, "3 corners", {fields = {.COORDINATES}, coordinates = &corners_[0], coordinate_count = 3})
		video_(&refusals, "playback", {fields = {.PLAYBACK}, playback = playback})
		video_(&refusals, "playback unset", {playback = playback, position_ms = no_ms})
		video_(&refusals, "position 0.0", {fields = {.POSITION_MS}})
		video_(&refusals, "position -1.0", {fields = {.POSITION_MS}, position_ms = -1})
		video_(&refusals, "position nan", {fields = {.POSITION_MS}, position_ms = no_ms})
		video_(&refusals, "position inf", {fields = {.POSITION_MS}, position_ms = math.inf_f64(1)})
		video_(&refusals, "position 1e+300", {fields = {.POSITION_MS}, position_ms = 1e300})
		video_(&refusals, "position 1e+17", {fields = {.POSITION_MS}, position_ms = 1e17})
		video_(
			&refusals,
			"order",
			{
				fields = {.COORDINATES, .PLAYBACK, .POSITION_MS},
				coordinate_count = 3,
				playback = playback,
				position_ms = no_ms,
			},
		)
		video_(
			&refusals,
			"order playback",
			{fields = {.PLAYBACK, .POSITION_MS}, playback = playback, position_ms = no_ms},
		)
	}
	expect_all_refusals(&refusals)
}

// What a completion of `session.txt` answers, as the golden writes it.
Answer_Fn :: #type proc(result: ^mln_completion_result) -> string

// The callback that sends `$SHOW`'s text, which the receiver frees.
answer_callback :: proc($SHOW: Answer_Fn) -> proc "c" (user_data: rawptr, result: ^mln_completion_result) {
	return proc "c" (user_data: rawptr, result: ^mln_completion_result) {
			context = entry_context()
			// The sender that `channel_completion` boxed, and the library's result.
			sender := (^support.Sender(string))(user_data)
			text := lent_string(result.diagnostic) if result.status != .OK else SHOW(result)
			text = strings.trim_right_space(fmt.tprintf("%d %s", i32(result.status), text))
			support.sender_send(sender^, strings.clone(text, support.process_allocator()))
		}
}

lent_string :: proc(view: mln_buffer_view) -> string {
	return string(([^]u8)(view.data)[:view.size])
}

// A number as Python's `format(value, "g")` writes the golden's.
number_text :: proc(value: f64) -> string {
	if math.is_inf(value) {
		return "inf" if value > 0 else "-inf"
	}
	buffer := make([]u8, 64, context.temp_allocator)
	return strings.trim_prefix(strconv.write_float(buffer, value, 'g', -1, 64), "+")
}

answer_items :: proc(result: ^mln_completion_result, $T: typeid) -> []T {
	if result.value_count == 0 {
		return nil
	}
	fmt.assertf(result.value_size == size_of(T), "%d bytes", result.value_size)
	return slice.from_ptr((^T)(result.value), int(result.value_count))
}

answer_nothing :: proc(result: ^mln_completion_result) -> string {
	return "" if result.value_count == 0 else "a value"
}

answer_text :: proc(result: ^mln_completion_result) -> string {
	items := answer_items(result, mln_buffer_view)
	return lent_string(items[0]) if len(items) == 1 else "none"
}

answer_u32 :: proc(result: ^mln_completion_result) -> string {
	items := answer_items(result, u32)
	return fmt.tprint(items[0]) if len(items) == 1 else "none"
}

answer_layers :: proc(result: ^mln_completion_result) -> string {
	texts := make([dynamic]string, context.temp_allocator)
	for layer in answer_items(result, mln_style_layer_info) {
		text := fmt.tprintf(
			"%s|%s|%s|%s|%s|%s|%d",
			lent_string(layer.id),
			lent_string(layer.type),
			lent_string(layer.source_id),
			lent_string(layer.source_layer),
			number_text(layer.min_zoom),
			number_text(layer.max_zoom),
			u32(layer.visibility),
		)
		append(&texts, text)
	}
	return strings.join(texts[:], " ", context.temp_allocator) if len(texts) > 0 else "none"
}

answer_image :: proc(result: ^mln_completion_result) -> string {
	pairs :: proc(first: ^mln_image_stretch, count: uint) -> string {
		texts := make([dynamic]string, context.temp_allocator)
		for stretch in slice.from_ptr(first, int(count)) {
			append(&texts, fmt.tprintf("%s:%s", number_text(f64(stretch.from)), number_text(f64(stretch.to))))
		}
		return strings.join(texts[:], ",", context.temp_allocator)
	}
	items := answer_items(result, mln_style_image_info)
	if len(items) != 1 {
		return "none"
	}
	info := items[0]
	pixels_ := strings.builder_make(context.temp_allocator)
	for byte_ in transmute([]u8)lent_string(info.pixels) {
		fmt.sbprintf(&pixels_, "%02x", byte_)
	}
	return fmt.tprintf(
		"%dx%d %d [%s] [%s] [%s] %s,%s,%s,%s %d %d %s %d%d%d",
		info.width,
		info.height,
		transmute(u32)info.fields,
		strings.to_string(pixels_),
		pairs(info.stretch_x, info.stretch_x_count),
		pairs(info.stretch_y, info.stretch_y_count),
		number_text(f64(info.content.left)),
		number_text(f64(info.content.top)),
		number_text(f64(info.content.right)),
		number_text(f64(info.content.bottom)),
		u32(info.text_fit_width),
		u32(info.text_fit_height),
		number_text(f64(info.pixel_ratio)),
		int(info.sdf),
		int(info.keep_unused),
		int(info.dynamic_),
	)
}

answer_rendered :: proc(result: ^mln_completion_result) -> string {
	texts := make([dynamic]string, context.temp_allocator)
	for feature in answer_items(result, mln_rendered_feature) {
		text := fmt.tprintf(
			"%s|%s|%s|%s|%s",
			lent_string(feature.feature),
			lent_string(feature.layer_id),
			lent_string(feature.source_id),
			lent_string(feature.source_layer_id),
			lent_string(feature.state),
		)
		append(&texts, text)
	}
	return strings.join(texts[:], " ", context.temp_allocator) if len(texts) > 0 else "none"
}

answer_source :: proc(result: ^mln_completion_result) -> string {
	texts := make([dynamic]string, context.temp_allocator)
	for feature in answer_items(result, mln_source_feature) {
		append(&texts, fmt.tprintf("%s|%s", lent_string(feature.feature), lent_string(feature.source_layer_id)))
	}
	return strings.join(texts[:], " ", context.temp_allocator) if len(texts) > 0 else "none"
}

// Every command and query of style.h and query.h on a map, in order, with what
// each completes with.
@(test)
port__style__a_session_answers_as_the_rust_api :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_METAL, "the Metal backend") {
		return
	}
	path := testkit.package_file("testdata/style/session.txt")
	golden, read_err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return
	}
	numbers :: proc(text: string, separators: string) -> []f64 {
		values := make([dynamic]f64, context.temp_allocator)
		words := strings.fields_proc(text, is_space if separators == " " else is_mark, context.temp_allocator)
		for word in words {
			value, ok := strconv.parse_f64(word)
			fmt.assertf(ok, "%q is not a number", word)
			append(&values, value)
		}
		return values[:]
	}
	is_space :: proc(r: rune) -> bool {return r == ' '}
	is_mark :: proc(r: rune) -> bool {return r == ',' || r == ':'}
	// An image of `width height padding`, whose bytes count up by 7.
	picture_ :: proc(size: string) -> mln_premultiplied_rgba8_image {
		n := numbers(size, " ")
		width, height, padding := u32(n[0]), u32(n[1]), u32(n[2])
		stride := width * 4 + padding
		data := make([]u8, stride * height, context.temp_allocator)
		for &byte_, i in data {
			byte_ = u8(i * 7 + 1)
		}
		return pixels(width, height, stride, data)
	}
	options_ :: proc(text: string) -> ^mln_style_image_options {
		if text == "" {
			return nil
		}
		stretch :: proc(text: string) -> (first: ^mln_image_stretch, count: uint) {
			if text == "-" {
				return nil, 0
			}
			n := numbers(text, ",:")
			result := make([]mln_image_stretch, len(n) / 2, context.temp_allocator)
			for &pair, i in result {
				pair = {f32(n[2 * i]), f32(n[2 * i + 1])}
			}
			return raw_data(result), uint(len(result))
		}
		words := strings.fields(text, context.temp_allocator)
		first := numbers(strings.join(words[:4], " ", context.temp_allocator), " ")
		box := numbers(words[6], ",")
		fits := numbers(strings.join(words[7:], " ", context.temp_allocator), " ")
		result := new(mln_style_image_options, context.temp_allocator)
		result.size = size_of(mln_style_image_options)
		result.fields = transmute(mln_style_image_option_fields)u32(first[0])
		result.pixel_ratio = f32(first[1])
		result.sdf = first[2] != 0
		result.keep_unused = first[3] != 0
		result.stretch_x, result.stretch_x_count = stretch(words[4])
		result.stretch_y, result.stretch_y_count = stretch(words[5])
		result.content = {f32(box[0]), f32(box[1]), f32(box[2]), f32(box[3])}
		result.text_fit_width = mln_style_image_text_fit(u32(fits[0]))
		result.text_fit_height = mln_style_image_text_fit(u32(fits[1]))
		return result
	}
	// The views of `ids`, `null` for a null pointer to one.
	ids_ :: proc(ids: string) -> (first: ^mln_buffer_view, count: uint) {
		if ids == "null" {
			return nil, 1
		}
		if ids == "" {
			return nil, 0
		}
		words := strings.split(ids, ",", context.temp_allocator)
		result := make([]mln_buffer_view, len(words), context.temp_allocator)
		for word, i in words {
			result[i] = text_view(word)
		}
		return raw_data(result), uint(len(result))
	}

	runtime_ := create()
	map_options := tests_options(1.0)
	map_options.initial_extent = {
		width        = 64,
		height       = 64,
		scale_factor = 1,
	}
	map_ := create_map(runtime_, &map_options)
	for line in strings.split_lines(string(golden), context.temp_allocator) {
		if line == "" {
			continue
		}
		if line == "static_map" {
			release_map(map_)
			map_options.map_mode = .STATIC
			map_ = create_map(runtime_, &map_options)
			continue
		}
		parts := strings.split(line, "\t", context.temp_allocator)
		function, expected := parts[0], parts[len(parts) - 1]
		args: [5]string
		copy(args[:], parts[1:len(parts) - 1])
		a, b, c := text_view(args[0]), text_view(args[1]), text_view(args[2])

		show := answer_callback(answer_nothing)
		switch function {
		case "get_global_state",
		     "list_style_sources",
		     "get_style_source_json",
		     "get_style_layer_json",
		     "get_style_layer_property",
		     "get_style_root_property",
		     "cluster":
			show = answer_callback(answer_text)
		case "list_style_layers":
			show = answer_callback(answer_layers)
		case "get_style_image":
			show = answer_callback(answer_image)
		case "expansion":
			show = answer_callback(answer_u32)
		case "query_rendered":
			show = answer_callback(answer_rendered)
		case "query_source":
			show = answer_callback(answer_source)
		}
		completion, receiver := channel_completion(string, show)
		defer support.receiver_destroy(&receiver)
		done := &completion
		diagnostic := mln_diagnostic {
			size = size_of(mln_diagnostic),
		}
		d := &diagnostic
		status_: mln_status
		switch function {
		case "get_global_state":
			status_ = _export_mln_map_get_global_state(map_, done, d)
		case "set_global_state_property":
			status_ = _export_mln_map_set_global_state_property(map_, a, b, done, d)
		case "list_style_sources":
			status_ = _export_mln_map_list_style_sources(map_, done, d)
		case "list_style_layers":
			status_ = _export_mln_map_list_style_layers(map_, done, d)
		case "get_style_source_json":
			status_ = _export_mln_map_get_style_source_json(map_, a, done, d)
		case "add_style_source_json":
			status_ = _export_mln_map_add_style_source_json(map_, a, b, done, d)
		case "remove_style_source":
			status_ = _export_mln_map_remove_style_source(map_, a, done, d)
		case "add_style_layer_json":
			status_ = _export_mln_map_add_style_layer_json(map_, a, b, done, d)
		case "move_style_layer":
			status_ = _export_mln_map_move_style_layer(map_, a, b, done, d)
		case "remove_style_layer":
			status_ = _export_mln_map_remove_style_layer(map_, a, done, d)
		case "get_style_layer_json":
			status_ = _export_mln_map_get_style_layer_json(map_, a, done, d)
		case "set_style_layer_property":
			status_ = _export_mln_map_set_style_layer_property(map_, a, b, c, done, d)
		case "get_style_layer_property":
			status_ = _export_mln_map_get_style_layer_property(map_, a, b, done, d)
		case "set_style_root_property":
			status_ = _export_mln_map_set_style_root_property(map_, a, b, done, d)
		case "get_style_root_property":
			status_ = _export_mln_map_get_style_root_property(map_, a, done, d)
		case "get_style_image":
			status_ = _export_mln_map_get_style_image(map_, a, done, d)
		case "remove_style_image":
			status_ = _export_mln_map_remove_style_image(map_, a, done, d)
		case "style":
			style := mln_json_document {
				size = size_of(mln_json_document),
				kind = .TEXT,
				data = {text = a},
			}
			status_ = _export_mln_map_set_style(map_, &style, done, d)
		case "geojson":
			document := mln_json_document {
				size = size_of(mln_json_document),
				kind = mln_json_document_kind(u32(numbers(args[1], " ")[0])),
				data = {text = c},
			}
			status_ = _export_mln_map_set_geo_json_source_data(map_, a, &document, done, d)
		case "source_options":
			n := numbers(args[1], " ")
			options := mln_style_source_options {
				size               = size_of(mln_style_source_options),
				fields             = transmute(mln_style_source_option_fields)u32(n[0]),
				is_volatile        = n[1] != 0,
				synchronous_tiling = n[2] != 0,
			}
			status_ = _export_mln_map_set_style_source_options(map_, a, &options, done, d)
		case "image":
			picture := picture_(args[1])
			status_ = _export_mln_map_set_style_image(map_, a, &picture, options_(args[2]), done, d)
		case "dynamic":
			n := numbers(args[1], " ")
			status_ = _export_mln_map_set_dynamic_style_image(
				map_,
				a,
				u32(n[0]),
				u32(n[1]),
				options_(args[2]),
				done,
				d,
			)
		case "update_image":
			picture := picture_(args[1])
			status_ = _export_mln_map_update_style_image(map_, a, &picture, done, d)
		case "image_source":
			options := mln_image_source_options {
				size   = size_of(mln_image_source_options),
				fields = transmute(mln_image_source_option_fields)u32(numbers(args[1], " ")[0]),
				url    = text_view(args[3]),
			}
			n := numbers(args[2], ",:")
			corners_ := make([]mln_lat_lng, len(n) / 2, context.temp_allocator)
			for &corner, i in corners_ {
				corner = {n[2 * i], n[2 * i + 1]}
			}
			options.coordinates, options.coordinate_count = raw_data(corners_), uint(len(corners_))
			if args[4] != "" {
				options.image = picture_(args[4])
			}
			status_ = _export_mln_map_update_image_source(map_, a, &options, done, d)
		case "video_source":
			n := numbers(args[1], " ")
			options := mln_video_source_options {
				size        = size_of(mln_video_source_options),
				fields      = transmute(mln_video_source_option_fields)u32(n[0]),
				playback    = mln_video_playback(u32(n[1])),
				position_ms = n[2],
			}
			status_ = _export_mln_map_update_video_source(map_, a, &options, done, d)
			when !FEATURE_VIDEO {
				expected = "refused -4 video source support is not enabled in this build"
			}
		case "attach":
			target := offscreen_target(64, 64)
			attach := tests_attach_options()
			status_ = _export_mln_map_attach_target(map_, &target, 0, &attach, done, d)
		case "feature_state":
			selector := mln_feature_state_selector {
				size = size_of(mln_feature_state_selector),
				fields = {.FEATURE_ID},
				source_id = a,
				feature_id = {type = .STRING, data = {string_value = b}},
			}
			status_ = _export_mln_map_set_feature_state(map_, &selector, c, done, d)
		case "still":
			status_ = _export_mln_map_request_still_image(map_, done, d)
		case "query_source":
			options := mln_source_feature_query_options {
				size   = size_of(mln_source_feature_query_options),
				filter = text_view(args[3]),
			}
			options.source_layer_ids, options.source_layer_id_count = ids_(args[2])
			if args[1] != "" {
				options.fields = transmute(mln_source_feature_query_option_fields)u32(numbers(args[1], " ")[0])
			}
			status_ = _export_mln_map_query_source_features(map_, a, &options if args[1] != "" else nil, done, d)
		case "query_rendered":
			n := numbers(args[1], ",")
			geometry := mln_rendered_query_geometry {
				size = size_of(mln_rendered_query_geometry),
				type = mln_rendered_query_geometry_type(u32(numbers(args[0], " ")[0])),
			}
			#partial switch geometry.type {
			case .BOX:
				geometry.data.box = {
					min = {n[0], n[1]},
					max = {n[2], n[3]},
				}
			case .LINE_STRING:
				geometry.data.line_string = {
					points      = (^mln_screen_point)(raw_data(n)),
					point_count = uint(len(n) / 2),
				}
			case:
				geometry.data.point = {n[0], n[1]}
			}
			options := mln_rendered_feature_query_options {
				size   = size_of(mln_rendered_feature_query_options),
				filter = text_view(args[4]),
			}
			options.layer_ids, options.layer_id_count = ids_(args[3])
			if args[2] != "" {
				options.fields = transmute(mln_rendered_feature_query_option_fields)u32(numbers(args[2], " ")[0])
			}
			status_ = _export_mln_map_query_rendered_features(
				map_,
				&geometry,
				&options if args[2] != "" else nil,
				done,
				d,
			)
		case "cluster":
			n := numbers(args[1], " ")
			selection := mln_cluster_feature_selection {
				size = size_of(mln_cluster_feature_selection),
				kind = mln_cluster_feature_kind(u32(n[1])),
				data = {leaves = {limit = u32(n[2]), offset = u32(n[3])}},
			}
			status_ = _export_mln_map_get_cluster_features(map_, a, u32(n[0]), &selection, done, d)
		case "expansion":
			status_ = _export_mln_map_get_cluster_expansion_zoom(map_, a, u32(numbers(args[1], " ")[0]), done, d)
		case:
			testing.expectf(t, false, "unknown call %q", line)
			continue
		}
		got: string
		if status_ != .OK {
			got = fmt.tprintf("refused %d %s", i32(status_), string(cstring(&diagnostic.message[0])))
			// A refused completion stays with the caller.
			completion.release_user_data(completion.user_data)
		} else {
			answer, answered := support.receiver_recv(receiver)
			testing.expectf(t, answered, "%s: no answer", line)
			got = strings.clone(answer, context.temp_allocator)
			delete(answer, support.process_allocator())
		}
		testing.expectf(t, got == expected, "%s: got %s", line, got)
	}
	release_map(map_)
	release(runtime_)
}

// What `style_image` keeps of its options, which the map functions can't show
// without a map.
@(test)
port__style__image_options_reach_the_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_ := [16]u8{}
	whole := pixels(2, 2, 8, bytes_[:])
	make_image :: proc(
		t: ^testing.T,
		picture: ^mln_premultiplied_rgba8_image,
		options: ^mln_style_image_options,
	) -> ^mln_style.Style_Image {
		packed, image_err := image(picture)
		testing.expect(t, image_err == nil)
		result, err := style_image(strings.clone("a"), mln_style.Style_Image_Source(packed), options)
		testing.expect(t, err == nil)
		return support.arc_create(result, mln_style.style_image_destroy)
	}
	x := [?]mln_image_stretch{{0, 0.5}, {1, 2}}
	y := [?]mln_image_stretch{{0.25, 1.5}}
	options := mln_style_image_options {
		size = size_of(mln_style_image_options),
		fields = transmute(mln_style_image_option_fields)u32(0xFF),
		stretch_x = &x[0],
		stretch_x_count = 2,
		stretch_y = &y[0],
		stretch_y_count = 1,
		content = {left = 0.25, top = 0.5, right = 1.25, bottom = 1.5},
		text_fit_width = .STRETCH_ONLY,
		text_fit_height = .PROPORTIONAL,
		pixel_ratio = 2,
		sdf = true,
		keep_unused = true,
	}
	lent := lent_image_make(make_image(t, &whole, &options))
	defer lent_image_destroy(&lent)
	item := lent_image_item(&lent)
	testing.expect_value(t, [2]u32{item.width, item.height}, [2]u32{2, 2})
	testing.expect_value(t, item.fields, mln_style_image_info_fields{.CONTENT, .TEXT_FIT_WIDTH, .TEXT_FIT_HEIGHT})
	testing.expect_value(t, item.pixels.size, 16)
	testing.expect(t, slice.equal(slice.from_ptr(item.stretch_x, int(item.stretch_x_count)), x[:]))
	testing.expect(t, slice.equal(slice.from_ptr(item.stretch_y, int(item.stretch_y_count)), y[:]))
	testing.expect_value(t, item.content, options.content)
	testing.expect_value(t, item.text_fit_width, options.text_fit_width)
	testing.expect_value(t, item.text_fit_height, options.text_fit_height)
	testing.expect_value(t, item.pixel_ratio, 2)
	testing.expect(t, item.sdf && item.keep_unused && !item.dynamic_)

	// No option bit: the members are unread.
	options.fields = {}
	for unset in ([?]^mln_style_image_options{&options, nil}) {
		plain := lent_image_make(make_image(t, &whole, unset))
		defer lent_image_destroy(&plain)
		item = lent_image_item(&plain)
		testing.expect_value(t, item.fields, mln_style_image_info_fields{})
		testing.expect(t, item.stretch_x == nil && item.stretch_x_count == 0)
		testing.expect(t, item.stretch_y == nil && item.stretch_y_count == 0)
		testing.expect_value(t, item.content, mln_image_content{})
		testing.expect_value(t, item.text_fit_width, mln_style_image_text_fit.STRETCH_OR_SHRINK)
		testing.expect_value(t, item.pixel_ratio, 1)
		testing.expect(t, !item.sdf && !item.keep_unused)
	}
}

// A layer's strings, and what the C API gives for each value that it leaves out.
@(test)
port__style__layers_lend_their_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_text :: proc(t: ^testing.T, view: mln_buffer_view, expected: string, loc := #caller_location) {
		testing.expect_value(t, string(slice.from_ptr((^u8)(view.data), int(view.size))), expected, loc = loc)
	}
	full := lent_layer_make(
		mln_engine.Layer_Info {
			id = strings.clone("the id"),
			layer_type = strings.clone("fill"),
			source_id = strings.clone("the source"),
			source_layer = strings.clone("its layer"),
			min_zoom = 1.5,
			max_zoom = 2.5,
			visible = true,
		},
	)
	defer lent_layer_destroy(&full)
	item := lent_layer_item(&full)
	expect_text(t, item.id, "the id")
	expect_text(t, item.type, "fill")
	expect_text(t, item.source_id, "the source")
	expect_text(t, item.source_layer, "its layer")
	testing.expect_value(t, [2]f64{item.min_zoom, item.max_zoom}, [2]f64{1.5, 2.5})
	testing.expect_value(t, item.visibility, mln_style_layer_visibility.VISIBLE)

	bare := lent_layer_make(
		mln_engine.Layer_Info{id = strings.clone("b"), layer_type = strings.clone("background"), visible = false},
	)
	defer lent_layer_destroy(&bare)
	item = lent_layer_item(&bare)
	expect_text(t, item.source_id, "")
	expect_text(t, item.source_layer, "")
	testing.expect_value(t, [2]f64{item.min_zoom, item.max_zoom}, [2]f64{math.NEG_INF_F64, math.INF_F64})
	testing.expect_value(t, item.visibility, mln_style_layer_visibility.NONE)
}

when FEATURE_VIDEO {
	@(test)
	style__tests__video_source_options_validates_fields_playback_and_position :: proc(t: ^testing.T) {
		testkit.begin(t)
		valid_corners := [?]mln_lat_lng {
			{latitude = 1.0, longitude = 0.0},
			{latitude = 1.0, longitude = 1.0},
			{latitude = 0.0, longitude = 1.0},
			{latitude = 0.0, longitude = 0.0},
		}
		base := mln_video_source_options {
			size             = size_of(mln_video_source_options),
			fields           = {},
			coordinates      = nil,
			coordinate_count = 0,
			playback         = .PLAYING,
			position_ms      = 0.0,
		}
		parsed, err := video_source_options(&base)
		testing.expect(t, err == nil)
		testing.expect_value(t, parsed, mln_runtime.Video_Source_Update{})

		all := base
		all.fields = {.COORDINATES, .PLAYBACK, .POSITION_MS}
		all.coordinates = raw_data(valid_corners[:])
		all.coordinate_count = 4
		all.playback = .PAUSED
		all.position_ms = 250.0
		parsed, err = video_source_options(&all)
		testing.expect(t, err == nil)
		testing.expect(t, parsed.coordinates != nil)
		testing.expect_value(t, parsed.playback, mln_runtime.Video_Playback.Paused)
		testing.expect_value(t, parsed.position, 250 * time.Millisecond)

		unknown_field := base
		unknown_field.fields = transmute(mln_video_source_option_fields)(u32(1 << 30))
		_, err = video_source_options(&unknown_field)
		testing.expect(t, err != nil)

		bad_playback := base
		bad_playback.fields = {.PLAYBACK}
		bad_playback.playback = mln_video_playback(99)
		_, err = video_source_options(&bad_playback)
		testing.expect_value(t, message_of_failure(t, err), "video source playback is invalid")

		_, err = video_source_options(nil)
		testing.expect(t, err != nil)
	}
} else {
	@(test)
	style__tests__update_video_source_returns_unsupported_without_video_feature :: proc(t: ^testing.T) {
		testkit.begin(t)
		text := "v"
		id := mln_buffer_view {
			data = raw_data(text),
			size = 1,
		}
		options := mln_video_source_options {
			size             = size_of(mln_video_source_options),
			fields           = {},
			coordinates      = nil,
			coordinate_count = 0,
			playback         = .PLAYING,
			position_ms      = 0.0,
		}
		status_ := _export_mln_map_update_video_source(NULL, id, &options, nil, nil)
		testing.expect_value(t, status_, mln_status.UNSUPPORTED)
	}
}
