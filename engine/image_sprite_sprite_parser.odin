package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// The index's members come in document order. Of duplicate keys the last one
// counts, and invalid UTF-8 fails to parse.

// Metrics and metadata describing one image in a spritesheet. Free one with
// `sprite_image_spec_destroy`.
@(private)
Sprite_Image_Spec :: struct {
	x:               i32,
	y:               i32,
	width:           i32,
	height:          i32,
	ratio:           f64,
	sdf:             bool,
	stretch_x:       mln_style.Image_Stretches, // Owned.
	stretch_y:       mln_style.Image_Stretches, // Owned.
	content:         Maybe(mln_style.Image_Content),
	text_fit_width:  Maybe(mln_style.Text_Fit),
	text_fit_height: Maybe(mln_style.Text_Fit),
}

@(private)
sprite_image_spec_destroy :: proc(self: ^Sprite_Image_Spec) {
	delete(self.stretch_x)
	delete(self.stretch_y)
	self^ = {}
}

// What `load_sprite` answers with. It crosses threads, so it owns its error
// too. Free it with `style_images_result_destroy`.
@(private)
Style_Images_Result :: struct {
	value: [dynamic]^mln_style.Style_Image, // Owned, its items Strong.
	err:   mln_style.Error, // Owned (`error_clone`); nil is success.
}

// The error came from `allocator`.
@(private)
style_images_result_destroy :: proc(self: ^Style_Images_Result, allocator := context.allocator) {
	for image in self.value {
		support.arc_release(image)
	}
	delete(self.value)
	mln_style.error_destroy(&self.err, allocator)
	self^ = {}
}

// Extracts an individual image from a spritesheet at the given location.
// Logs and returns false for invalid metrics or metadata. Copies `id`; takes
// ownership of `spec`, whose stretches come from `allocator`. Returns memory
// from `allocator`; free it with `mln_style.style_image_destroy`.
@(private, require_results)
create_style_image :: proc(
	id: string,
	image: ^mln_style.Premultiplied_Image,
	spec: Sprite_Image_Spec,
	allocator := context.allocator,
) -> (
	style_image: mln_style.Style_Image,
	ok: bool,
) {
	spec := spec
	defer sprite_image_spec_destroy(&spec)
	// Disallow invalid parameter configurations.
	if spec.width <= 0 ||
	   spec.height <= 0 ||
	   spec.width > 1024 ||
	   spec.height > 1024 ||
	   spec.ratio <= 0.0 ||
	   spec.ratio > 10.0 ||
	   spec.x < 0 ||
	   spec.y < 0 ||
	   i64(spec.x) + i64(spec.width) > i64(image.size.width) ||
	   i64(spec.y) + i64(spec.height) > i64(image.size.height) {
		support.log_event(
			.Error,
			LOG_TARGET_SPRITE,
			"Can't create an image with invalid metrics",
			{"width", i64(spec.width)},
			{"height", i64(spec.height)},
			{"x", i64(spec.x)},
			{"y", i64(spec.y)},
			{"image_width", u64(image.size.width)},
			{"image_height", u64(image.size.height)},
			{"ratio", mln_style.to_string_double(spec.ratio, context.temp_allocator)},
		)
		return
	}

	size := mln_style.Size{u32(spec.width), u32(spec.height)}
	dst_image := mln_style.bitmap_image_make(mln_style.Premultiplied, size, allocator)

	// Copy from the source image into our individual sprite image
	if err := mln_style.bitmap_image_copy(image, &dst_image, {u32(spec.x), u32(spec.y)}, {0, 0}, size); err != nil {
		error := strings.builder_make(context.temp_allocator)
		mln_style.image_error_format(&error, err)
		support.log_event(.Error, LOG_TARGET_SPRITE, "Can't copy sprite image", {"error", strings.to_string(error)})
		mln_style.bitmap_image_destroy(&dst_image)
		return
	}

	// The image takes the stretches.
	stretch_x, stretch_y := spec.stretch_x, spec.stretch_y
	spec.stretch_x, spec.stretch_y = nil, nil
	made, err := mln_style.style_image_make(
		strings.clone(id, allocator),
		dst_image,
		f32(spec.ratio),
		spec.sdf,
		stretch_x,
		stretch_y,
		spec.content,
		spec.text_fit_width,
		spec.text_fit_height,
		allocator,
	)
	if err != nil {
		error := strings.builder_make(context.temp_allocator)
		mln_style.error_format(&error, err)
		support.log_event(
			.Error,
			LOG_TARGET_SPRITE,
			"Can't create an image with invalid metadata",
			{"error", strings.to_string(error)},
		)
		return
	}
	return made, true
}

@(private = "file")
warn :: proc(name: string, message: string) {
	support.log_event(
		.Warn,
		LOG_TARGET_SPRITE,
		"Invalid sprite image",
		{"name", support.Str(name)},
		{"error", message},
	)
}

// The member `property` of the sprite entry `name`, as `read` takes it. A
// member that `read` rejects is logged as one that `must` hold something
// else, and treated as absent. A result that isn't a copy borrows `entry`.
@(private = "file")
member :: proc(
	entry: serde_json.Object,
	name: string,
	property: string,
	must: string,
	$read: proc(value: serde_json.Value) -> ($T, bool),
) -> (
	value: T,
	ok: bool,
) {
	value, ok = read(serde_json.object_get(entry, property) or_return)
	if !ok {
		warn(name, fmt.tprintf("value of '%s' must be %s", property, must))
	}
	return value, ok
}

@(private = "file")
integer :: proc(entry: serde_json.Object, name: string, property: string) -> u16 {
	as_u16 :: proc(value: serde_json.Value) -> (integer: u16, ok: bool) {
		return support.try_int_cast(u16, serde_json.value_as_u64(value) or_return)
	}
	return member(entry, name, property, "an integer between 0 and 65535", as_u16) or_else 0
}

// Returns memory from `allocator`.
@(private = "file")
stretches :: proc(
	entry: serde_json.Object,
	name: string,
	property: string,
	allocator := context.allocator,
) -> mln_style.Image_Stretches {
	as_array :: proc(value: serde_json.Value) -> (array: serde_json.Array, ok: bool) {
		return value.(serde_json.Array)
	}
	stretches_ := make(mln_style.Image_Stretches, allocator)
	pairs := member(entry, name, property, "an array", as_array) or_else nil
	// The two numbers of `pair`.
	stretch_of :: proc(pair: serde_json.Value) -> (stretch: mln_style.Image_Stretch, ok: bool) {
		sides := pair.(serde_json.Array) or_return
		if len(sides) != 2 {
			return
		}
		start := serde_json.value_as_f64(sides[0]) or_return
		end := serde_json.value_as_f64(sides[1]) or_return
		return {f32(start), f32(end)}, true
	}
	for pair in pairs {
		stretch, ok := stretch_of(pair)
		if !ok {
			warn(name, fmt.tprintf("members of '%s' must be an array of two numbers", property))
			continue
		}
		append(&stretches_, stretch)
	}
	return stretches_
}

@(private = "file")
content :: proc(entry: serde_json.Object, name: string, property: string) -> Maybe(mln_style.Image_Content) {
	content_, ok := member(
		entry,
		name,
		property,
		"an array of four numbers",
		proc(value: serde_json.Value) -> (content: mln_style.Image_Content, ok: bool) {
			sides := value.(serde_json.Array) or_return
			if len(sides) != 4 {
				return
			}
			left := serde_json.value_as_f64(sides[0]) or_return
			top := serde_json.value_as_f64(sides[1]) or_return
			right := serde_json.value_as_f64(sides[2]) or_return
			bottom := serde_json.value_as_f64(sides[3]) or_return
			return {left = f32(left), top = f32(top), right = f32(right), bottom = f32(bottom)}, true
		},
	)
	return content_ if ok else nil
}

@(private = "file")
text_fit :: proc(entry: serde_json.Object, name: string, property: string) -> Maybe(mln_style.Text_Fit) {
	value, ok := member(entry, name, property, "a string", serde_json.value_as_str)
	if !ok {
		return nil
	}
	switch value {
	case "stretchOrShrink":
		return .Stretch_Or_Shrink
	case "stretchOnly":
		return .Stretch_Only
	case "proportional":
		return .Proportional
	}
	warn(name, fmt.tprintf("value of '%s' is an invalid value '%s'", property, value))
	return nil
}

// Decodes `image` and cuts it into the images that `json_`, a sprite index,
// lists, as `parse_sprite` does. Answers through `respond`, at once or,
// where the platform decodes images asynchronously (the browser), later.
//
// Takes ownership of `id` (from `allocator`), `image`, `json_` and `respond`,
// as a job owns its inputs. `respond` owns the result, which comes from
// `allocator`.
load_sprite :: proc(
	id: string,
	image, json_: Data,
	respond: support.Task(Style_Images_Result),
	allocator := context.allocator,
) {
	Captures :: struct {
		id:        string, // Owned.
		json:      Data, // Strong.
		respond:   support.Task(Style_Images_Result), // Owned.
		allocator: runtime.Allocator,
	}
	captures := Captures {
		id        = id,
		json      = json_,
		respond   = respond,
		allocator = allocator,
	}
	done := support.task_make(captures, proc(captured: ^Captures, raster: Decode_Result) {
			raster := raster
			result: Style_Images_Result
			err := raster.err
			if err == nil {
				result.value, err = parse_sprite(
					captured.id,
					&raster.value,
					captured.json.bytes[:],
					captured.allocator,
				)
			}
			mln_style.bitmap_image_destroy(&raster.value)
			result.err = mln_style.error_clone(err, captured.allocator)
			support.task_run(&captured.respond, result)
		}, proc(captured: ^Captures) {
			delete(captured.id, captured.allocator)
			support.arc_release(captured.json)
			support.task_discard(&captured.respond)
		}, allocator)
	decode_source(image.bytes[:], done, allocator)
	support.arc_release(image)
}

// Cuts `image`, a decoded sprite sheet, into the images that `json_`, a
// sprite index, lists, in the index's order. An image named `name` is
// `name` in the sprite `default` and `id:name` in another. Fails when `json_`
// isn't JSON or isn't an object. An entry that isn't an object is skipped, a
// member of the wrong type is logged and treated as absent, and an image whose
// metrics don't fit the sheet is logged and skipped.
//
// Returns strong references and their list from `allocator`; the error lives
// in temp memory.
parse_sprite :: proc(
	id: string,
	image: ^mln_style.Premultiplied_Image,
	json_: []u8,
	allocator := context.allocator,
) -> (
	images: [dynamic]^mln_style.Style_Image,
	err: mln_style.Error,
) {
	if utf8_err, ok := support.utf8_validate(json_); !ok {
		return nil, mln_style.error_failedf("Failed to parse JSON: %s", support.utf8_error_text(utf8_err))
	}
	doc, json_err := serde_json.from_str(string(json_), allocator)
	defer serde_json.value_destroy(&doc, allocator)
	if json_err != nil {
		return nil, mln_style.error_failedf("Failed to parse JSON: %s", serde_json.error_text(json_err))
	}
	entries, is_object := doc.(serde_json.Object)
	if !is_object {
		return nil, mln_style.error_failed("Sprite JSON root must be an object")
	}

	images = make([dynamic]^mln_style.Style_Image, 0, len(entries), allocator)
	for member_ in entries {
		name := member_.key
		entry := member_.value.(serde_json.Object) or_continue
		complete_name := name if id == "default" else fmt.tprintf("%s:%s", id, name)
		// The members are read, and their warnings logged, in this order.
		spec: Sprite_Image_Spec
		spec.x = i32(integer(entry, name, "x"))
		spec.y = i32(integer(entry, name, "y"))
		spec.width = i32(integer(entry, name, "width"))
		spec.height = i32(integer(entry, name, "height"))
		spec.ratio = member(entry, name, "pixelRatio", "a number", serde_json.value_as_f64) or_else 1.0
		spec.sdf = member(entry, name, "sdf", "a boolean", serde_json.value_as_bool) or_else false
		spec.stretch_x = stretches(entry, name, "stretchX", allocator)
		spec.stretch_y = stretches(entry, name, "stretchY", allocator)
		spec.content = content(entry, name, "content")
		spec.text_fit_width = text_fit(entry, name, "textFitWidth")
		spec.text_fit_height = text_fit(entry, name, "textFitHeight")
		if style_image, ok := create_style_image(complete_name, image, spec, allocator); ok {
			append(&images, support.arc_create(style_image, mln_style.style_image_destroy, allocator))
		}
	}
	return images, nil
}
