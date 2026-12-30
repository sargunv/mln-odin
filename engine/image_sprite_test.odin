#+test
#+private file
package mln_engine

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// In temp memory.
read_file :: proc(t: ^testing.T, name: string) -> []u8 {
	path := strings.concatenate({"testdata/test/fixtures/annotations/", name}, context.temp_allocator)
	data, _ := testkit.read_crate_file(t, "crates/core/engine", path, context.temp_allocator)
	return data
}

// The caller owns the image.
read_image :: proc(t: ^testing.T, name: string) -> mln_style.Premultiplied_Image {
	image, err := decode_image(read_file(t, name))
	testing.expect(t, err == nil, name)
	return image
}

// The 200x299 sprite sheet. The caller owns it.
emerald :: proc(t: ^testing.T) -> mln_style.Premultiplied_Image {
	return read_image(t, "emerald.png")
}

create :: proc(
	image: ^mln_style.Premultiplied_Image,
	x, y, width, height: i32,
	ratio: f64,
) -> (
	style_image: mln_style.Style_Image,
	ok: bool,
) {
	return create_style_image("test", image, {x = x, y = y, width = width, height = height, ratio = ratio})
}

sprite_error :: proc(logs: ^Log_Capture, msg: string) -> int {
	return log_capture_count(logs, .Error, LOG_TARGET_SPRITE, msg)
}

sprite_warning :: proc(logs: ^Log_Capture, msg: string) -> int {
	return log_capture_count(logs, .Warn, LOG_TARGET_SPRITE, msg)
}

// A sprite of one image, `interstate_1`, 40x42 at 100,44, with `extra`
// members. In temp memory.
interstate :: proc(extra: string) -> []u8 {
	text := strings.concatenate(
		{`{ "interstate_1": { "width": 40, "height": 42, "x": 100, "y": 44, "pixelRatio": 1, `, extra, ` } }`},
		context.temp_allocator,
	)
	return transmute([]u8)text
}

// Frees what `parse_sprite` returns.
destroy_images :: proc(images: [dynamic]^mln_style.Style_Image) {
	for image in images {
		support.arc_release(image)
	}
	delete(images)
}

// The error's message, in temp memory.
error_text :: proc(err: mln_style.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return strings.to_string(b)
}

// Whether `image` has the pixels of the file `expected`.
has_pixels_of :: proc(t: ^testing.T, image: ^mln_style.Style_Image, expected: string) -> bool {
	want := read_image(t, expected)
	defer mln_style.bitmap_image_destroy(&want)
	pixels := mln_style.style_image_pixels(image)
	return pixels != nil && mln_style.bitmap_image_equal(pixels, &want)
}

@(test)
image__sprite__tests__an_image_outside_its_sheet_or_of_invalid_metrics_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	Case :: struct {
		x, y, width, height: i32,
		ratio:               f64,
	}
	cases := [13]Case {
		{0, 0, 0, 16, 1.0},
		{0, 0, 16, 0, 1.0},
		{0, 0, -1, 16, 1.0},
		{0, 0, 16, -1, 1.0},
		{0, 0, 1, 1, 0.0},
		{0, 0, 1, 1, -1.0},
		{0, 0, 1, 1, 23.0},
		{0, 0, 2048, 16, 1.0},
		{0, 0, 16, 1025, 1.0},
		{-1, 0, 16, 16, 1.0},
		{0, -1, 16, 16, 1.0},
		{0, 0, 201, 16, 1.0},
		{0, 0, 16, 300, 1.0},
	}
	for c_ in cases {
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "width=%d height=%d x=%d y=%d ", c_.width, c_.height, c_.x, c_.y)
		strings.write_string(&b, "image_width=200 image_height=299 ratio=")
		support.write_rust_display_f64(&b, c_.ratio)
		metrics := strings.to_string(b)
		created, ok := create(&sheet, c_.x, c_.y, c_.width, c_.height, c_.ratio)
		defer mln_style.style_image_destroy(&created)
		testing.expect(t, !ok, metrics)
		error := fmt.tprintf("Can't create an image with invalid metrics %s", metrics)
		testing.expect(t, 1 == sprite_error(&logs, error), metrics)
		testing.expect(t, 0 == log_capture_unchecked_count(&logs), metrics)
	}

	stretch, stretch_some := create_style_image(
		"test",
		&sheet,
		{
			width = 16,
			height = 16,
			ratio = 1.0,
			stretch_x = slice.clone_to_dynamic([]mln_style.Image_Stretch{{-1.0, 3.0}}),
		},
	)
	defer mln_style.style_image_destroy(&stretch)
	testing.expect(t, !stretch_some)
	error :: "Can't create an image with invalid metadata error=stretchX is out of bounds or overlapping"
	testing.expect_value(t, sprite_error(&logs, error), 1)

	content, content_some := create_style_image(
		"test",
		&sheet,
		{
			width = 16,
			height = 16,
			ratio = 1.0,
			content = mln_style.Image_Content{left = 14.0, top = 14.0, right = 12.0, bottom = 10.0},
		},
	)
	defer mln_style.style_image_destroy(&content)
	testing.expect(t, !content_some)
	testing.expect_value(
		t,
		sprite_error(&logs, "Can't create an image with invalid metadata error=content area is invalid"),
		1,
	)
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
}

@(test)
image__sprite__tests__an_image_takes_its_pixels_from_its_sheet_at_any_ratio :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		sheet:      string,
		x, y, size: i32,
		ratio:      f64,
		// The file of the expected pixels.
		expected:   string,
	}
	cases := [4]Case {
		{"emerald.png", 177, 187, 18, 1.0, "result-spriteimagecreation1x-museum.png"},
		{"emerald@2x.png", 354, 374, 36, 2.0, "result-spriteimagecreation2x.png"},
		{"emerald@2x.png", 354, 374, 36, 1.5, "result-spriteimagecreation1_5x-museum.png"},
		{"emerald@2x.png", 314, 518, 35, 1.5, "result-spriteimagecreation1_5x-hospital.png"},
	}
	for c_ in cases {
		sheet := read_image(t, c_.sheet)
		defer mln_style.bitmap_image_destroy(&sheet)
		image, ok := create(&sheet, c_.x, c_.y, c_.size, c_.size, c_.ratio)
		defer mln_style.style_image_destroy(&image)
		if !testing.expect(t, ok, c_.expected) {
			continue
		}
		testing.expect(t, f64(image.pixel_ratio) == c_.ratio, c_.expected)
		testing.expect(t, has_pixels_of(t, &image, c_.expected), c_.expected)
	}
}

@(test)
image__sprite__tests__a_sprite_has_an_image_for_each_entry :: proc(t: ^testing.T) {
	testkit.begin(t)
	json_ := read_file(t, "emerald.json")
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	images, err := parse_sprite("default", &sheet, json_)
	defer destroy_images(images)
	testing.expect(t, err == nil)

	doc, json_err := serde_json.from_slice(json_, context.temp_allocator)
	testing.expect(t, json_err == nil)
	entries, is_object := doc.(serde_json.Object)
	testing.expect(t, is_object)
	names := make([dynamic]string, context.temp_allocator)
	for image in images {
		append(&names, image.id)
	}
	slice.sort(names[:])
	keys := make([dynamic]string, context.temp_allocator)
	for entry in entries {
		append(&keys, entry.key)
	}
	slice.sort(keys[:])
	testing.expectf(t, slice.equal(names[:], keys[:]), "expected %v, got %v", keys[:], names[:])
	metro: ^mln_style.Style_Image
	for image in images {
		if image.id == "generic-metro" {
			metro = image
			break
		}
	}
	if testing.expect(t, metro != nil) {
		testing.expect(t, has_pixels_of(t, metro, "result-spriteparsing.png"))
	}
}

@(test)
image__sprite__tests__an_entry_s_metadata_parses :: proc(t: ^testing.T) {
	testkit.begin(t)
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	{
		json_ := interstate(
			`"stretchX": [[2, 14]], "stretchY": [[0, 4], [12, 16]], "content": [2, 2, 14, 14],
        "textFitWidth": "stretchOrShrink", "textFitHeight": "proportional"`,
		)
		images, err := parse_sprite("default", &sheet, json_)
		defer destroy_images(images)
		if !testing.expect(t, err == nil) || !testing.expect(t, len(images) > 0) {
			return
		}
		image := images[0]
		testing.expect(t, slice.equal(image.stretch_x[:], []mln_style.Image_Stretch{{2.0, 14.0}}))
		testing.expect(t, slice.equal(image.stretch_y[:], []mln_style.Image_Stretch{{0.0, 4.0}, {12.0, 16.0}}))
		testing.expect(t, image.content == mln_style.Image_Content{left = 2.0, top = 2.0, right = 14.0, bottom = 14.0})
		testing.expect(t, image.text_fit_width == mln_style.Text_Fit.Stretch_Or_Shrink)
		testing.expect(t, image.text_fit_height == mln_style.Text_Fit.Proportional)
	}

	images, err := parse_sprite("default", &sheet, interstate(`"textFitHeight": "stretchOnly"`))
	defer destroy_images(images)
	if !testing.expect(t, err == nil) || !testing.expect(t, len(images) > 0) {
		return
	}
	testing.expect(t, images[0].text_fit_width == nil)
	testing.expect(t, images[0].text_fit_height == mln_style.Text_Fit.Stretch_Only)
}

@(test)
image__sprite__tests__invalid_json_fails_to_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	images, err := parse_sprite("default", &sheet, transmute([]u8)string(`{ "image": " }`))
	defer destroy_images(images)
	if !testing.expect(t, err != nil, "invalid JSON") {
		return
	}
	text := error_text(err)
	testing.expect(t, strings.has_prefix(text, "Failed to parse JSON: "), text)
}

@(test)
port__image__sprite__json_that_is_not_utf8_fails_to_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	images, err := parse_sprite("default", &sheet, transmute([]u8)string("{ \"\xff"))
	defer destroy_images(images)
	if testing.expect(t, err != nil) {
		expected := "Failed to parse JSON: invalid utf-8 sequence of 1 bytes from index 3"
		testing.expect_value(t, error_text(err), expected)
	}
}

@(test)
image__sprite__tests__a_member_of_the_wrong_kind_is_left_out_with_a_warning :: proc(t: ^testing.T) {
	testkit.begin(t)
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)

	Case :: struct {
		member, message: string,
	}
	cases := [?]Case {
		{`"width": 32.5`, "value of 'width' must be an integer between 0 and 65535"},
		{`"x": "1"`, "value of 'x' must be an integer between 0 and 65535"},
		{`"y": 1e3`, "value of 'y' must be an integer between 0 and 65535"},
		{`"height": 18446744073709551616`, "value of 'height' must be an integer between 0 and 65535"},
		{`"pixelRatio": "2"`, "value of 'pixelRatio' must be a number"},
		{`"pixelRatio": null`, "value of 'pixelRatio' must be a number"},
		{`"sdf": 1`, "value of 'sdf' must be a boolean"},
		{`"stretchX": {}`, "value of 'stretchX' must be an array"},
		{`"stretchX": [[[]]]`, "members of 'stretchX' must be an array of two numbers"},
		{`"stretchX": [[4, false]]`, "members of 'stretchX' must be an array of two numbers"},
		{`"stretchY": [[1, 2, 3]]`, "members of 'stretchY' must be an array of two numbers"},
		{`"stretchY": "[[1, 2]]"`, "value of 'stretchY' must be an array"},
		{`"content": []`, "value of 'content' must be an array of four numbers"},
		{`"content": [4, 4, 4, true]`, "value of 'content' must be an array of four numbers"},
		{`"content": [1, 2, 3, 4, 5]`, "value of 'content' must be an array of four numbers"},
		{`"content": {"left": 1}`, "value of 'content' must be an array of four numbers"},
		{`"textFitWidth": null`, "value of 'textFitWidth' must be a string"},
		{`"textFitHeight": 0`, "value of 'textFitHeight' must be a string"},
		{`"textFitWidth": "invalid"`, "value of 'textFitWidth' is an invalid value 'invalid'"},
	}
	for c_ in cases {
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		images, err := parse_sprite("default", &sheet, interstate(c_.member))
		defer destroy_images(images)
		testing.expect(t, err == nil, c_.member)
		message := fmt.tprintf("Invalid sprite image name=interstate_1 error=%s", c_.message)
		testing.expect(t, 1 == sprite_warning(&logs, message), c_.member)
		// A width or height of the wrong kind is 0, which the metrics reject.
		rejected: Maybe(string)
		if strings.contains(c_.member, "width") {
			rejected = "width=0 height=42 x=100 y=44"
		} else if strings.contains(c_.member, "height") {
			rejected = "width=40 height=0 x=100 y=44"
		}
		if metrics, ok := rejected.?; ok {
			error := fmt.tprintf(
				"Can't create an image with invalid metrics %s image_width=200 image_height=299 ratio=1",
				metrics,
			)
			testing.expect(t, 1 == sprite_error(&logs, error), c_.member)
		}
		testing.expect(t, 0 == log_capture_unchecked_count(&logs), c_.member)
	}
}

// An entry takes 0 for a missing or invalid number, which the metrics may
// reject.
@(test)
image__sprite__tests__an_entry_without_valid_metrics_is_left_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	WIDTH :: "Invalid sprite image name=image error=value of 'width' must be an integer between 0 and 65535"
	Case :: struct {
		entry:    string,
		// How many images the sprite has.
		count:    int,
		warning:  Maybe(string),
		// The metrics an error rejects.
		rejected: Maybe(string),
	}
	cases := [4]Case {
		{`{ "width": 32, "height": 32 }`, 1, nil, nil},
		{"{}", 0, nil, "width=0 height=0 x=0 y=0"},
		{`{ "width": 65536, "height": 32 }`, 0, WIDTH, "width=0 height=32 x=0 y=0"},
		{`{ "width": -1, "height": 32 }`, 0, WIDTH, "width=0 height=32 x=0 y=0"},
	}
	for c_ in cases {
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		json_ := strings.concatenate({`{ "image": `, c_.entry, ` }`}, context.temp_allocator)
		images, err := parse_sprite("default", &sheet, transmute([]u8)json_)
		defer destroy_images(images)
		testing.expect(t, err == nil, c_.entry)
		testing.expect(t, len(images) == c_.count, c_.entry)
		if warning, ok := c_.warning.?; ok {
			testing.expect(t, 1 == sprite_warning(&logs, warning), c_.entry)
		}
		if metrics, ok := c_.rejected.?; ok {
			error := fmt.tprintf(
				"Can't create an image with invalid metrics %s image_width=200 image_height=299 ratio=1",
				metrics,
			)
			testing.expect(t, 1 == sprite_error(&logs, error), c_.entry)
		}
		testing.expect(t, 0 == log_capture_unchecked_count(&logs), c_.entry)
	}

	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	images, err := parse_sprite(
		"default",
		&sheet,
		transmute([]u8)string(`{ "image": { "width": 32, "height": 32, "pixelRatio": 0 } }`),
	)
	defer destroy_images(images)
	testing.expect(t, err == nil)
	testing.expect(t, len(images) == 0)
	error :: "Can't create an image with invalid metrics width=32 height=32 x=0 y=0 image_width=200 image_height=299 ratio=0"
	testing.expect_value(t, sprite_error(&logs, error), 1)
}

@(test)
image__sprite__tests__a_lenient_entry_keeps_its_valid_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	json_ := interstate(`"sdf": "yes", "stretchX": [[2, 4], [6], [8.5, 10]], "content": [1, 2, 3, 4.25]`)
	images, err := parse_sprite("default", &sheet, json_)
	defer destroy_images(images)
	if !testing.expect(t, err == nil) || !testing.expect(t, len(images) > 0) {
		return
	}
	image := images[0]
	testing.expect(t, !image.sdf)
	testing.expect(t, slice.equal(image.stretch_x[:], []mln_style.Image_Stretch{{2.0, 4.0}, {8.5, 10.0}}))
	testing.expect(t, image.content == mln_style.Image_Content{left = 1.0, top = 2.0, right = 3.0, bottom = 4.25})
	testing.expect_value(
		t,
		sprite_warning(&logs, "Invalid sprite image name=interstate_1 error=value of 'sdf' must be a boolean"),
		1,
	)
	stretch :: "Invalid sprite image name=interstate_1 error=members of 'stretchX' must be an array of two numbers"
	testing.expect_value(t, sprite_warning(&logs, stretch), 1)
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
}

@(test)
image__sprite__tests__entries_that_arent_objects_are_skipped :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	json_ := transmute([]u8)string(`{ "a": 1, "b": [], "c": null, "image": { "width": 16, "height": 16 } }`)
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	images, err := parse_sprite("default", &sheet, json_)
	defer destroy_images(images)
	testing.expect(t, err == nil)
	names := make([dynamic]string, context.temp_allocator)
	for image in images {
		append(&names, image.id)
	}
	testing.expectf(t, slice.equal(names[:], []string{"image"}), "got %v", names[:])
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
}

@(test)
image__sprite__tests__the_images_of_another_sprite_take_its_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	images, err := parse_sprite("extra", &sheet, transmute([]u8)string(`{ "image": { "width": 16, "height": 16 } }`))
	defer destroy_images(images)
	if !testing.expect(t, err == nil) || !testing.expect(t, len(images) > 0) {
		return
	}
	testing.expect_value(t, images[0].id, "extra:image")
}

@(test)
image__sprite__tests__a_root_that_isnt_an_object_fails_to_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	for json_ in ([]string{"[]", "null", "1"}) {
		sheet := emerald(t)
		defer mln_style.bitmap_image_destroy(&sheet)
		images, err := parse_sprite("default", &sheet, transmute([]u8)json_)
		defer destroy_images(images)
		if !testing.expect(t, err != nil, "a root that isn't an object") {
			continue
		}
		testing.expect(t, "Sprite JSON root must be an object" == err.message, json_)
	}
}

@(test)
image__sprite__tests__the_last_of_duplicate_entries_wins :: proc(t: ^testing.T) {
	testkit.begin(t)
	json_ := transmute([]u8)string(`{ "image": { "width": 16, "height": 16 }, "image": { "width": 8, "height": 8 } }`)
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	images, err := parse_sprite("default", &sheet, json_)
	defer destroy_images(images)
	testing.expect(t, err == nil)
	if !testing.expect_value(t, len(images), 1) {
		return
	}
	testing.expect_value(t, mln_style.style_image_size(images[0]).width, 8)
}

// `load_sprite` owns its inputs and answers once, with images or an owned
// error, whichever input is wrong; the test's allocator sees what it leaks.
@(test)
port__image__sprite__load_sprite_answers_once_and_frees_its_inputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	Answer :: struct {
		answers, images: int,
		error:           string, // In temp memory.
	}
	Case :: struct {
		image, json_: []u8,
		images:       int,
		// What the error starts with.
		error:        string,
	}
	sheet := read_file(t, "emerald.png")
	json_ := transmute([]u8)string(`{ "image": { "width": 16, "height": 16 } }`)
	cases := [3]Case {
		{sheet, json_, 1, ""},
		{sheet, transmute([]u8)string("[]"), 0, "Sprite JSON root must be an object"},
		{transmute([]u8)string("no image"), json_, 0, ""},
	}
	for c_, i in cases {
		answer: Answer
		respond := support.task_make(&answer, proc(answer: ^^Answer, result: Style_Images_Result) {
			result := result
			answer^.answers += 1
			answer^.images = len(result.value)
			answer^.error = strings.clone(error_text(result.err), context.temp_allocator)
			style_images_result_destroy(&result)
		})
		load_sprite(
			strings.clone("default"),
			mln_wire.shared_bytes_create(slice.clone_to_dynamic(c_.image)),
			mln_wire.shared_bytes_create(slice.clone_to_dynamic(c_.json_)),
			respond,
		)
		testing.expect_value(t, answer.answers, 1)
		testing.expect_value(t, answer.images, c_.images)
		testing.expect(t, strings.has_prefix(answer.error, c_.error), answer.error)
		testing.expectf(t, (answer.error == "") == (i == 0), "case %d: %q", i, answer.error)
	}
}

// The bounds of an image's metrics are in reach: the largest side and ratio,
// and an image that ends at its sheet's edge.
@(test)
port__image__sprite__metrics_up_to_their_bounds_are_valid :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	sheet := mln_style.bitmap_image_make(mln_style.Premultiplied, {1025, 1030})
	defer mln_style.bitmap_image_destroy(&sheet)
	image, ok := create(&sheet, 1, 6, 1024, 1024, 10.0)
	defer mln_style.style_image_destroy(&image)
	testing.expect(t, ok)
	testing.expect_value(t, image.pixel_ratio, 10.0)
	testing.expect_value(t, mln_style.style_image_size(&image), {1024, 1024})
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)

	wide, wide_ok := create(&sheet, 0, 0, 1025, 1, 1.0)
	defer mln_style.style_image_destroy(&wide)
	testing.expect(t, !wide_ok)
	past, past_ok := create(&sheet, 2, 6, 1024, 1024, 10.5)
	defer mln_style.style_image_destroy(&past)
	testing.expect(t, !past_ok)
	for metrics in ([]string{"width=1025 height=1 x=0 y=0", "width=1024 height=1024 x=2 y=6"}) {
		error := fmt.tprintf(
			"Can't create an image with invalid metrics %s image_width=1025 image_height=1030 ratio=%s",
			metrics,
			"1" if strings.has_suffix(metrics, "y=0") else "10.5",
		)
		testing.expect(t, sprite_error(&logs, error) == 1, error)
	}
}

// The images come in the index's order, a duplicate in its first place.
@(test)
port__image__sprite__images_keep_the_indexs_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	sheet := emerald(t)
	defer mln_style.bitmap_image_destroy(&sheet)
	json_ := `{ "z": { "width": 1, "height": 1 }, "a": { "width": 2, "height": 2, "x": 7, "x": 3 },
		"m": { "width": 3, "height": 3, "sdf": true }, "z": { "width": 4, "height": 4 } }`
	images, err := parse_sprite("default", &sheet, transmute([]u8)json_)
	defer destroy_images(images)
	testing.expect(t, err == nil)
	expected := [?]struct {
		id:    string,
		width: u32,
	}{{"z", 4}, {"a", 2}, {"m", 3}}
	if !testing.expect_value(t, len(images), len(expected)) {
		return
	}
	for image, i in images {
		testing.expect_value(t, image.id, expected[i].id)
		testing.expect_value(t, mln_style.style_image_size(image).width, expected[i].width)
		testing.expect_value(t, image.sdf, image.id == "m")
	}
	// Of a member named twice the last counts too.
	at_3, ok := create(&sheet, 3, 0, 2, 2, 1.0)
	defer mln_style.style_image_destroy(&at_3)
	testing.expect(
		t,
		ok &&
		mln_style.bitmap_image_equal(mln_style.style_image_pixels(images[1]), mln_style.style_image_pixels(&at_3)),
	)
}
