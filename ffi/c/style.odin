package mln_ffi_c

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"

// `style.h`: the sources, layers, images, light and global state of a map's
// style.

// Inputs

// The text of a view that must hold at least one byte, as IDs, URLs and
// JSON must. A copy: returns memory from `allocator`.
//
// As for `buffer_text`.
@(private)
required_text :: proc(
	view: mln_buffer_view,
	name: string,
	allocator := context.allocator,
) -> (
	text: string,
	err: Error,
) {
	if view.size == 0 {
		return "", error_invalid_argumentf("%s must not be empty", name)
	}
	borrowed := buffer_text(view, name) or_return
	return strings.clone(borrowed, allocator), nil
}

// The text of a view that may be empty, nil when it is. A copy: returns memory
// from `allocator`.
//
// As for `buffer_text`.
@(private)
optional_text :: proc(
	view: mln_buffer_view,
	name: string,
	allocator := context.allocator,
) -> (
	text: Maybe(string),
	err: Error,
) {
	borrowed := buffer_text(view, name) or_return
	if borrowed == "" {
		return nil, nil
	}
	return strings.clone(borrowed, allocator), nil
}

// Fails a command in its place among the map's commands: the call
// succeeds, and the completion reports `error` once the commands sent
// before it have run. For inputs that the headers say a command, rather
// than its call, refuses.
//
// `completion` is null or valid for the header's use of it. Borrows `error`,
// which isn't nil.
@(private, require_results)
fail_in_order :: proc(map_: mln_map, completion: ^mln_completion, error: Error) -> Error {
	Captures :: struct {
		map_:      mln_runtime.Map, // Owned.
		err:       Error, // Owned, from `allocator`.
		allocator: runtime.Allocator,
	}
	object := map_resolve(map_) or_return
	defer support.arc_release(object)
	pending := pending_completion_optional(completion) or_return
	captures := Captures {
		map_      = mln_runtime.map_clone(&object.map_),
		err       = error_clone(error),
		allocator = context.allocator,
	}
	reply_ := reply(
		pending,
		support.task_make(
		captures,
		proc(captures: ^Captures, call: ^Reply_Call(struct {})) {
			// The captures are destroyed before the completion reads its error.
			call.err = error_clone(captures.err, context.temp_allocator)
			call.generations = snapshot_generations(&captures.map_)
		},
		proc(captures: ^Captures) {
			mln_runtime.map_destroy(&captures.map_)
			error_destroy(&captures.err, captures.allocator)
		},
		),
	)
	return error_from_error(
		mln_runtime.map_with_core(
			&object.map_,
			support.task_from_proc(proc(call: ^mln_runtime.Map_With_Core_Call(struct {})) {}),
			reply_,
			nil,
		),
	)
}

// Bounds whose corners are on the globe, southwest of each other, checked
// in the command.
@(private)
style_bounds :: proc(bounds: mln_lat_lng_bounds) -> (result: mln_style.Lat_Lng_Bounds, err: Error) {
	southwest := lat_lng(bounds.southwest) or_return
	northeast := lat_lng(bounds.northeast) or_return
	if southwest.lat > northeast.lat || southwest.lon > northeast.lon {
		return {}, error_invalid_argument("bounds southwest must be less than or equal to northeast")
	}
	return mln_style.lat_lng_bounds_hull(southwest, northeast), nil
}

// A copy of a caller's image, with its rows packed. Returns memory from
// `allocator`; free it with `mln_style.bitmap_image_destroy`.
//
// `image_` is null or points to a readable image of the size it declares,
// whose `pixels` hold `byte_length` readable bytes.
@(private)
image :: proc(
	image_: ^mln_premultiplied_rgba8_image,
	allocator := context.allocator,
) -> (
	result: mln_style.Premultiplied_Image,
	err: Error,
) {
	if image_ == nil {
		return {}, error_invalid_argument("image must not be null")
	}
	value := read_sized(image_) or_return
	return packed_image(&value, allocator)
}

// A copy of `image_`, a caller's image, with its rows packed. Returns memory
// from `allocator`; free it with `mln_style.bitmap_image_destroy`.
//
// `image_.pixels` is null or holds `byte_length` readable bytes.
@(private = "file")
packed_image :: proc(
	image_: ^mln_premultiplied_rgba8_image,
	allocator := context.allocator,
) -> (
	result: mln_style.Premultiplied_Image,
	err: Error,
) {
	if image_.width == 0 || image_.height == 0 {
		return {}, error_invalid_argument("image dimensions must be positive")
	}
	// Computed as `uint`, which holds every product and sum of these `u32`s.
	row, stride := uint(image_.width) * 4, uint(image_.stride)
	if row > uint(max(u32)) {
		return {}, error_invalid_argument("image row byte length overflows")
	}
	if stride < row {
		return {}, error_invalid_argument("image stride must be at least width * 4")
	}
	if image_.pixels == nil {
		return {}, error_invalid_argument("image pixels must not be null")
	}
	required := (uint(image_.height) - 1) * stride + row
	if image_.byte_length < required {
		return {}, error_invalid_argument("image byte_length is too small")
	}
	pixels := slice.from_ptr(image_.pixels, int(image_.byte_length))
	packed := make([dynamic]u8, 0, int(row) * int(image_.height), allocator)
	for y in 0 ..< int(image_.height) {
		append(&packed, ..pixels[y * int(stride):][:int(row)])
	}
	return {size = {image_.width, image_.height}, data = packed}, nil
}

// The four corners of an image or video source, clockwise from the top left.
//
// `coordinates` is null or points to `count` readable coordinates.
@(private)
corners :: proc(kind: string, coordinates: ^mln_lat_lng, count: uint) -> (result: [4]mln_style.Lat_Lng, err: Error) {
	if count != 4 {
		return {}, error_invalid_argumentf("%s source coordinate_count must be 4", kind)
	}
	values := lat_lngs(coordinates, count, context.temp_allocator) or_return
	copy(result[:], values[:])
	return result, nil
}

@(private = "file")
text_fit :: proc(value: mln_style_image_text_fit, name: string) -> (fit: mln_style.Text_Fit, err: Error) {
	#partial switch value {
	case .STRETCH_OR_SHRINK:
		return .Stretch_Or_Shrink, nil
	case .STRETCH_ONLY:
		return .Stretch_Only, nil
	case .PROPORTIONAL:
		return .Proportional, nil
	}
	return {}, error_invalid_argumentf("%s is invalid", name)
}

@(private = "file", require_results)
from_text_fit :: proc(value: Maybe(mln_style.Text_Fit)) -> mln_style_image_text_fit {
	switch value.? or_else .Stretch_Or_Shrink {
	case .Stretch_Or_Shrink:
		return .STRETCH_OR_SHRINK
	case .Stretch_Only:
		return .STRETCH_ONLY
	case .Proportional:
		return .PROPORTIONAL
	}
	return {}
}

// The stretch intervals of one axis: finite, each wider than nothing, in
// increasing order without overlap. The map divides by their summed width.
// Returns memory from `allocator`; free it with `delete`.
//
// `stretches_` is null or points to `count` readable intervals.
@(private)
stretches :: proc(
	stretches_: ^mln_image_stretch,
	count: uint,
	name: string,
	allocator := context.allocator,
) -> (
	result: mln_style.Image_Stretches,
	err: Error,
) {
	if count == 0 {
		return make(mln_style.Image_Stretches, allocator), nil
	}
	if stretches_ == nil {
		return nil, error_invalid_argumentf("%s must not be null when its count is non-zero", name)
	}
	check :: proc(stretch: mln_image_stretch, last: f32, name: string) -> Error {
		if !support.is_finite(stretch.from) || !support.is_finite(stretch.to) {
			return error_invalid_argumentf("%s intervals must be finite", name)
		}
		if stretch.from >= stretch.to {
			return error_invalid_argumentf("%s intervals must have a positive width", name)
		}
		if stretch.from < last {
			return error_invalid_argumentf("%s intervals must increase and must not overlap", name)
		}
		return nil
	}
	last := math.NEG_INF_F32
	values := make(mln_style.Image_Stretches, 0, int(count), allocator)
	defer if err != nil {
		delete(values)
	}
	for stretch in slice.from_ptr(stretches_, int(count)) {
		check(stretch, last, name) or_return
		last = stretch.to
		append(&values, mln_style.Image_Stretch{stretch.from, stretch.to})
	}
	return values, nil
}

// A style image named `id` from a caller's image and options. Takes ownership
// of `id` and `pixels`, which come from `allocator`, on every path. Returns
// memory from `allocator`; free it with `mln_style.style_image_destroy`.
//
// `options` is null or valid for the header's use of it.
@(private)
style_image :: proc(
	id: string,
	pixels: mln_style.Style_Image_Source,
	options: ^mln_style_image_options,
	allocator := context.allocator,
) -> (
	result: mln_style.Style_Image,
	err: Error,
) {
	id, pixels := id, pixels
	stretch_x := make(mln_style.Image_Stretches, allocator)
	stretch_y := make(mln_style.Image_Stretches, allocator)
	// What a failure leaves here; `style_image_make` takes the rest.
	defer {
		delete(id, allocator)
		mln_style.style_image_source_destroy(&pixels)
		delete(stretch_x)
		delete(stretch_y)
	}
	options_: mln_style_image_options
	if options != nil {
		options_ = read_sized(options) or_return
	}
	fields := check_fields(
		options_.fields,
		KNOWN_STYLE_IMAGE_OPTION_FIELDS,
		"mln_style_image_options.fields",
	) or_return
	// Without options, no field is set, so each setting below is its default.
	pixel_ratio := options_.pixel_ratio if .PIXEL_RATIO in fields else 1.0
	if !support.is_finite(pixel_ratio) || pixel_ratio <= 0.0 {
		return {}, error_invalid_argument("pixel_ratio must be finite and positive")
	}
	if .STRETCH_X in fields {
		stretch_x = stretches(options_.stretch_x, options_.stretch_x_count, "stretch_x", allocator) or_return
	}
	if .STRETCH_Y in fields {
		stretch_y = stretches(options_.stretch_y, options_.stretch_y_count, "stretch_y", allocator) or_return
	}
	content: Maybe(mln_style.Image_Content)
	if .CONTENT in fields {
		insets := options_.content
		for inset in ([4]f32{insets.left, insets.top, insets.right, insets.bottom}) {
			if !support.is_finite(inset) {
				return {}, error_invalid_argument("content insets must be finite")
			}
		}
		if insets.left > insets.right || insets.top > insets.bottom {
			return {}, error_invalid_argument("content insets must not run backwards")
		}
		content = mln_style.Image_Content {
			left   = insets.left,
			top    = insets.top,
			right  = insets.right,
			bottom = insets.bottom,
		}
	}
	text_fit_width, text_fit_height: Maybe(mln_style.Text_Fit)
	if .TEXT_FIT_WIDTH in fields {
		text_fit_width = text_fit(options_.text_fit_width, "text_fit_width") or_return
	}
	if .TEXT_FIT_HEIGHT in fields {
		text_fit_height = text_fit(options_.text_fit_height, "text_fit_height") or_return
	}
	sdf := options_.sdf if .SDF in fields else false
	image_, image_err := mln_style.style_image_make(
		id,
		pixels,
		pixel_ratio,
		sdf,
		stretch_x,
		stretch_y,
		content,
		text_fit_width,
		text_fit_height,
		allocator,
	)
	id, pixels, stretch_x, stretch_y = "", {}, nil, nil
	error_from_error(image_err) or_return
	image_.keep_unused = options_.keep_unused if .KEEP_UNUSED in fields else false
	return image_, nil
}

// The settings that a caller's source options set.
//
// `options` is null or points to a readable struct of the size it declares,
// whose members that `fields` marks are initialized.
@(private = "file")
source_options :: proc(options: ^mln_style_source_options) -> (result: mln_builtins.Source_Options, err: Error) {
	raw := read_sized(options) or_return
	fields := check_fields(raw.fields, KNOWN_STYLE_SOURCE_OPTION_FIELDS, "mln_style_source_options.fields") or_return
	result.volatile = raw.is_volatile if .VOLATILE in fields else nil
	result.synchronous_tiling = raw.synchronous_tiling if .SYNCHRONOUS_TILING in fields else nil
	return result, nil
}

// The corners and image that a caller's image source options set, nil for one
// they don't. Returns memory from `allocator`, which `mln_runtime`'s
// `map_update_image_source` takes over.
//
// `options` is null or points to a readable struct of the size it declares,
// whose members that `fields` marks are initialized and valid for the
// header's use of them.
@(private = "file")
image_source_options :: proc(
	options: ^mln_image_source_options,
	allocator := context.allocator,
) -> (
	coordinates: Maybe([4]mln_style.Lat_Lng),
	content: Maybe(mln_builtins.Image_Source_Content),
	err: Error,
) {
	raw := read_sized(options) or_return
	fields := check_fields(raw.fields, KNOWN_IMAGE_SOURCE_OPTION_FIELDS, "mln_image_source_options.fields") or_return
	corners_: Maybe([4]mln_style.Lat_Lng)
	if .COORDINATES in fields {
		corners_ = corners("image", raw.coordinates, raw.coordinate_count) or_return
	}
	has_url, has_image := .URL in fields, .IMAGE in fields
	switch {
	case has_url && has_image:
		return nil, nil, error_invalid_argument("image source options must not set both a url and an image")
	case has_url:
		content = mln_builtins.Image_Source_Content(required_text(raw.url, "url", allocator) or_return)
	case has_image:
		content = mln_builtins.Image_Source_Content(packed_image(&raw.image, allocator) or_return)
	}
	return corners_, content, nil
}

when FEATURE_VIDEO {
	@(private = "file")
	video_playback :: proc(value: mln_video_playback) -> (playback: mln_runtime.Video_Playback, err: Error) {
		#partial switch value {
		case .PLAYING:
			return .Playing, nil
		case .PAUSED:
			return .Paused, nil
		}
		return {}, error_invalid_argument("video source playback is invalid")
	}

	// The corners, playback state and position that a caller's video source
	// options set.
	//
	// `options` is null or points to a readable struct of the size it declares,
	// whose members that `fields` marks are initialized and valid for the
	// header's use of them.
	@(private)
	video_source_options :: proc(
		options: ^mln_video_source_options,
	) -> (
		update: mln_runtime.Video_Source_Update,
		err: Error,
	) {
		raw := read_sized(options) or_return
		fields := check_fields(
			raw.fields,
			KNOWN_VIDEO_SOURCE_OPTION_FIELDS,
			"mln_video_source_options.fields",
		) or_return
		value: mln_runtime.Video_Source_Update
		if .COORDINATES in fields {
			value.coordinates = corners("video", raw.coordinates, raw.coordinate_count) or_return
		}
		if .PLAYBACK in fields {
			value.playback = video_playback(raw.playback) or_return
		}
		if .POSITION_MS in fields {
			value.position = duration_ms(raw.position_ms, "position_ms") or_return
		}
		return value, nil
	}
}

// Results

// A layer and the text its `mln_style_layer_info` lends. Free it with
// `lent_layer_destroy`.
@(private)
Lent_Layer :: struct {
	info:         mln_engine.Layer_Info, // Owned.
	id:           Lent_Text, // Owned.
	layer_type:   Lent_Text, // Owned.
	source_id:    Lent_Text, // Owned.
	source_layer: Lent_Text, // Owned.
	// What `info`'s strings are from.
	allocator:    runtime.Allocator,
}

// Takes ownership of `info`, whose strings come from `allocator`. Returns memory
// from `allocator`; free it with `lent_layer_destroy`.
@(private, require_results)
lent_layer_make :: proc(info: mln_engine.Layer_Info, allocator := context.allocator) -> Lent_Layer {
	return {
		info = info,
		id = lent_text_make(info.id, allocator),
		layer_type = lent_text_make(info.layer_type, allocator),
		source_id = lent_text_make(info.source_id.? or_else "", allocator),
		source_layer = lent_text_make(info.source_layer.? or_else "", allocator),
		allocator = allocator,
	}
}

// The C struct, whose views are valid while `self` is.
@(private, require_results)
lent_layer_item :: proc(self: ^Lent_Layer) -> mln_style_layer_info {
	return {
		id = lent_text_view(&self.id),
		type = lent_text_view(&self.layer_type),
		source_id = lent_text_view(&self.source_id),
		source_layer = lent_text_view(&self.source_layer),
		min_zoom = self.info.min_zoom.? or_else math.NEG_INF_F64,
		max_zoom = self.info.max_zoom.? or_else math.INF_F64,
		visibility = .VISIBLE if self.info.visible else .NONE,
	}
}

@(private)
lent_layer_destroy :: proc(self: ^Lent_Layer) {
	mln_engine.layer_info_destroy(&self.info, self.allocator)
	lent_text_destroy(&self.id)
	lent_text_destroy(&self.layer_type)
	lent_text_destroy(&self.source_id)
	lent_text_destroy(&self.source_layer)
	self^ = {}
}

@(private = "file")
Lent_Layers :: distinct [dynamic]Lent_Layer // Owned.

@(private = "file")
lent_layers_destroy :: proc(self: ^Lent_Layers) {
	support.destroy_all(self[:], lent_layer_destroy)
	delete(self^)
	self^ = nil
}

// `value` points to the `mln_style_layer_info`s. `data` is a `^Lent_Layers`.
@(private = "file")
lent_layers_lend :: proc(data: rawptr) -> Strided {
	layers := (^Lent_Layers)(data)
	items := make([dynamic]mln_style_layer_info, 0, len(layers), context.temp_allocator)
	for &layer in layers {
		append(&items, lent_layer_item(&layer))
	}
	return strided_make(items[:])
}

// `completion_value_make(layers, &lent_layers_vtable, allocator)` is the
// completion's value.
@(private = "file", rodata)
lent_layers_vtable := Completion_Value_VTable {
	lend = lent_layers_lend,
	destroy = proc(data: rawptr) {lent_layers_destroy((^Lent_Layers)(data))},
}

// A style image, whose pixels and intervals its `mln_style_image_info`
// lends. Free it with `lent_image_destroy`.
@(private)
Lent_Image :: struct {
	image:     ^mln_style.Style_Image, // Strong.
	stretch_x: [dynamic]mln_image_stretch, // Owned.
	stretch_y: [dynamic]mln_image_stretch, // Owned.
}

// The first of `stretches_`, or nil for none. Borrowed: valid while they are.
@(private = "file", require_results)
lend_stretches :: proc(stretches_: []mln_image_stretch) -> ^mln_image_stretch {
	return raw_data(stretches_) if len(stretches_) > 0 else nil
}

// Takes ownership of the strong reference `image_`. Returns memory from
// `allocator`; free it with `lent_image_destroy`.
@(private, require_results)
lent_image_make :: proc(image_: ^mln_style.Style_Image, allocator := context.allocator) -> Lent_Image {
	intervals :: proc(
		stretches_: []mln_style.Image_Stretch,
		allocator: runtime.Allocator,
	) -> [dynamic]mln_image_stretch {
		values := make([dynamic]mln_image_stretch, 0, len(stretches_), allocator)
		for stretch in stretches_ {
			append(&values, mln_image_stretch{from = stretch.start, to = stretch.end})
		}
		return values
	}
	return {
		stretch_x = intervals(image_.stretch_x[:], allocator),
		stretch_y = intervals(image_.stretch_y[:], allocator),
		image = image_,
	}
}

// The C struct, whose pointers are valid while `self` is.
@(private, require_results)
lent_image_item :: proc(self: ^Lent_Image) -> mln_style_image_info {
	image_ := self.image
	fields: mln_style_image_info_fields
	if image_.content != nil {
		fields += {.CONTENT}
	}
	if image_.text_fit_width != nil {
		fields += {.TEXT_FIT_WIDTH}
	}
	if image_.text_fit_height != nil {
		fields += {.TEXT_FIT_HEIGHT}
	}
	content := image_.content.? or_else {}
	pixels: []u8
	if source := mln_style.style_image_pixels(image_); source != nil {
		pixels = source.data[:]
	}
	size := mln_style.style_image_size(image_)
	return {
		width = size.width,
		height = size.height,
		fields = fields,
		pixels = mln_buffer_view{data = raw_data(pixels) if len(pixels) > 0 else nil, size = uint(len(pixels))},
		stretch_x = lend_stretches(self.stretch_x[:]),
		stretch_x_count = uint(len(self.stretch_x)),
		stretch_y = lend_stretches(self.stretch_y[:]),
		stretch_y_count = uint(len(self.stretch_y)),
		content = mln_image_content {
			left = content.left,
			top = content.top,
			right = content.right,
			bottom = content.bottom,
		},
		text_fit_width = from_text_fit(image_.text_fit_width),
		text_fit_height = from_text_fit(image_.text_fit_height),
		pixel_ratio = image_.pixel_ratio,
		sdf = image_.sdf,
		keep_unused = image_.keep_unused,
		dynamic_ = mln_style.style_image_is_dynamic(image_),
	}
}

@(private)
lent_image_destroy :: proc(self: ^Lent_Image) {
	support.arc_release(self.image)
	delete(self.stretch_x)
	delete(self.stretch_y)
	self^ = {}
}

@(private = "file")
Lent_Style_Image :: struct {
	image: Maybe(Lent_Image), // Owned.
}

@(private = "file")
lent_style_image_destroy :: proc(self: ^Lent_Style_Image) {
	if image_, ok := &self.image.?; ok {
		lent_image_destroy(image_)
	}
	self^ = {}
}

// `value` points to one `mln_style_image_info`, or is null without an image.
// `data` is a `^Lent_Style_Image`.
@(private = "file")
lent_style_image_lend :: proc(data: rawptr) -> Strided {
	image_, ok := &(^Lent_Style_Image)(data).image.?
	return strided_temp(lent_image_item(image_)) if ok else {}
}

// `completion_value_make(image, &lent_style_image_vtable, allocator)` is the
// completion's value.
@(private = "file", rodata)
lent_style_image_vtable := Completion_Value_VTable {
	lend = lent_style_image_lend,
	destroy = proc(data: rawptr) {lent_style_image_destroy((^Lent_Style_Image)(data))},
}

// Text that a query may have none of.
@(private = "file")
Optional_Text :: struct {
	text: Maybe(Lent_Text), // Owned.
}

@(private = "file")
optional_text_destroy :: proc(self: ^Optional_Text) {
	if text, ok := &self.text.?; ok {
		lent_text_destroy(text)
	}
	self^ = {}
}

// `value` points to one `mln_buffer_view`, or is null without text. `data` is a
// `^Optional_Text`.
@(private = "file")
optional_text_lend :: proc(data: rawptr) -> Strided {
	text, ok := &(^Optional_Text)(data).text.?
	return strided_temp(lent_text_view(text)) if ok else {}
}

// `completion_value_make(optional_text_value(text), &optional_text_vtable,
// allocator)` is the completion's value.
@(private = "file", rodata)
optional_text_vtable := Completion_Value_VTable {
	lend = optional_text_lend,
	destroy = proc(data: rawptr) {optional_text_destroy((^Optional_Text)(data))},
}

// Copies `text`. Returns memory from `allocator`; free it with
// `optional_text_destroy`.
@(private = "file", require_results)
optional_text_value :: proc(text: Maybe(string), allocator := context.allocator) -> Optional_Text {
	if text_, ok := text.?; ok {
		return {lent_text_make(text_, allocator)}
	}
	return {}
}

// `optional_text_value` of a query's result as the completion's value. Takes
// ownership of `text`, which comes from `context.allocator`.
@(private = "file", require_results)
optional_text_completion_value :: proc(text: Maybe(string)) -> Completion_Value {
	defer delete(text.? or_else "")
	return completion_value_make(optional_text_value(text), &optional_text_vtable)
}

// Global state

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_set_global_state_property :: proc(
	map_: mln_map,
	property_name: mln_buffer_view,
	value: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	name := buffer_text(property_name, "property_name") or_return
	value := required_text(value, "value", context.temp_allocator) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_set_global_state_property(&object.map_, name, value, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_global_state :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(string, map_, completion, proc(json_: string) -> Completion_Value {
		defer delete(json_)
		return lent_text_completion_value(lent_text_make(json_))
	}) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_global_state(&object.map_, reply))
}

// Sources

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_add_style_source_json :: proc(
	map_: mln_map,
	source_id_: mln_buffer_view,
	source_json: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	id := required_text(source_id_, "source_id", context.temp_allocator) or_return
	json_ := required_text(source_json, "source_json", context.temp_allocator) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_add_style_source_json(&object.map_, id, json_, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_remove_style_source :: proc(map_: mln_map, source_id_: mln_buffer_view, completion: ^mln_completion) -> Error {
	id := required_text(source_id_, "source_id", context.temp_allocator) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_remove_style_source(&object.map_, id, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_style_source_json :: proc(
	map_: mln_map,
	source_id_: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	id := required_text(source_id_, "source_id", context.temp_allocator) or_return
	object, reply := query_begin(Maybe(string), map_, completion, optional_text_completion_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_style_source_json(&object.map_, id, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_list_style_sources :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(string, map_, completion, proc(json_: string) -> Completion_Value {
		defer delete(json_)
		return lent_text_completion_value(lent_text_make(json_))
	}) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_style_sources_json(&object.map_, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_set_style_source_options :: proc(
	map_: mln_map,
	source_id_: mln_buffer_view,
	options: ^mln_style_source_options,
	completion: ^mln_completion,
) -> Error {
	id := required_text(source_id_, "source_id", context.temp_allocator) or_return
	options := source_options(options) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_set_style_source_options(&object.map_, id, options, reply))
}

// GeoJSON sources

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_set_geo_json_source_data :: proc(
	map_: mln_map,
	source_id_: mln_buffer_view,
	data: ^mln_json_document,
	completion: ^mln_completion,
) -> Error {
	id := required_text(source_id_, "source_id", context.temp_allocator) or_return
	document := json_document(data, "data") or_return
	defer json_document_destroy(&document)
	switch document_ in document {
	case string:
		object, reply := command_begin(map_, completion) or_return
		defer support.arc_release(object)
		return error_from_error(mln_runtime.map_set_geojson_source_url(&object.map_, id, document_, reply))
	case mln_buffer_view:
		// Borrowed, as the command copies it.
		text := bytes_(document_, "data") or_return
		// Text that isn't UTF-8 isn't JSON, which the command reports.
		if utf8_err, valid := support.utf8_validate(text); !valid {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "GeoJSON data is not valid JSON: ")
			support.utf8_error_format(&b, utf8_err)
			return fail_in_order(map_, completion, error_invalid_argument(strings.to_string(b)))
		}
		object, reply := command_begin(map_, completion) or_return
		defer support.arc_release(object)
		return error_from_error(mln_runtime.map_set_geojson_source_data(&object.map_, id, string(text), reply))
	}
	return nil
}

// Images

// The command that `mln_map_set_style_image()` and
// `mln_map_set_dynamic_style_image()` send. Takes ownership of `styled` on every
// path, and leaves it zero.
@(private = "file", require_results)
send_style_image :: proc(map_: mln_map, styled: ^mln_style.Style_Image, completion: ^mln_completion) -> Error {
	defer mln_style.style_image_destroy(styled)
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	taken := styled^
	styled^ = {}
	return error_from_error(mln_runtime.map_set_style_image(&object.map_, taken, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_set_style_image :: proc(
	map_: mln_map,
	image_id: mln_buffer_view,
	image_: ^mln_premultiplied_rgba8_image,
	options: ^mln_style_image_options,
	completion: ^mln_completion,
) -> Error {
	id := required_text(image_id, "image_id") or_return
	pixels, pixels_err := image(image_)
	if pixels_err != nil {
		delete(id)
		return pixels_err
	}
	styled := style_image(id, pixels, options) or_return
	return send_style_image(map_, &styled, completion)
}

// All views and pointers follow the contract of
// `mln_map_set_dynamic_style_image`.
@(private)
mln_map_set_dynamic_style_image :: proc(
	map_: mln_map,
	image_id: mln_buffer_view,
	width: u32,
	height: u32,
	options: ^mln_style_image_options,
	completion: ^mln_completion,
) -> Error {
	source := mln_style.Size {
		width  = width,
		height = height,
	}
	id := required_text(image_id, "image_id") or_return
	styled := style_image(id, source, options) or_return
	return send_style_image(map_, &styled, completion)
}

// All views and pointers follow the contract of `mln_map_update_style_image`.
@(private)
mln_map_update_style_image :: proc(
	map_: mln_map,
	image_id: mln_buffer_view,
	pixels: ^mln_premultiplied_rgba8_image,
	completion: ^mln_completion,
) -> Error {
	id := required_text(image_id, "image_id", context.temp_allocator) or_return
	frame: mln_engine.Image_Frame = image(pixels) or_return
	defer mln_engine.image_frame_destroy(&frame)
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	taken := frame
	frame = {}
	return error_from_error(mln_runtime.map_update_style_image(&object.map_, id, taken, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_remove_style_image :: proc(map_: mln_map, image_id: mln_buffer_view, completion: ^mln_completion) -> Error {
	id := required_text(image_id, "image_id", context.temp_allocator) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_remove_style_image(&object.map_, id, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_style_image :: proc(map_: mln_map, image_id: mln_buffer_view, completion: ^mln_completion) -> Error {
	id := required_text(image_id, "image_id", context.temp_allocator) or_return
	object, reply := query_begin(
		^mln_style.Style_Image,
		map_,
		completion,
		proc(image_: ^mln_style.Style_Image) -> Completion_Value {
			image: Lent_Style_Image
			if image_ != nil {
				image.image = lent_image_make(image_)
			}
			return completion_value_make(image, &lent_style_image_vtable)
		},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_style_image(&object.map_, id, reply))
}

// Image sources

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_update_image_source :: proc(
	map_: mln_map,
	source_id_: mln_buffer_view,
	options: ^mln_image_source_options,
	completion: ^mln_completion,
) -> Error {
	id := required_text(source_id_, "source_id", context.temp_allocator) or_return
	coordinates, content := image_source_options(options) or_return
	defer if owned, ok := &content.?; ok {
		mln_builtins.image_source_content_destroy(owned)
	}
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	taken := content
	content = nil
	return error_from_error(mln_runtime.map_update_image_source(&object.map_, id, coordinates, taken, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_update_video_source :: proc(
	map_: mln_map,
	source_id_: mln_buffer_view,
	options: ^mln_video_source_options,
	completion: ^mln_completion,
) -> Error {
	when FEATURE_VIDEO {
		id := required_text(source_id_, "source_id", context.temp_allocator) or_return
		update := video_source_options(options) or_return
		object, reply := command_begin(map_, completion) or_return
		defer support.arc_release(object)
		return error_from_error(mln_runtime.map_update_video_source(&object.map_, id, update, reply))
	} else {
		return error_make(.Unsupported, "video source support is not enabled in this build")
	}
}

// Layers

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_add_style_layer_json :: proc(
	map_: mln_map,
	layer_json: mln_buffer_view,
	before_layer_id: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	json_ := required_text(layer_json, "layer_json", context.temp_allocator) or_return
	before := optional_text(before_layer_id, "before_layer_id", context.temp_allocator) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_add_style_layer_json(&object.map_, json_, before, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_remove_style_layer :: proc(map_: mln_map, layer_id: mln_buffer_view, completion: ^mln_completion) -> Error {
	id := required_text(layer_id, "layer_id", context.temp_allocator) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_remove_style_layer(&object.map_, id, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_list_style_layers :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(
	[dynamic]mln_engine.Layer_Info,
	map_,
	completion,
	proc(layers: [dynamic]mln_engine.Layer_Info) -> Completion_Value {
		// Each layer moves to its `Lent_Layer`; only the list is left to free.
		defer delete(layers)
		lent := make([dynamic]Lent_Layer, 0, len(layers))
		for info in layers {
			append(&lent, lent_layer_make(info))
		}
		return completion_value_make(Lent_Layers(lent), &lent_layers_vtable)
	},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_style_layers(&object.map_, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_move_style_layer :: proc(
	map_: mln_map,
	layer_id: mln_buffer_view,
	before_layer_id: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	id := required_text(layer_id, "layer_id", context.temp_allocator) or_return
	before := optional_text(before_layer_id, "before_layer_id", context.temp_allocator) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_move_style_layer(&object.map_, id, before, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_style_layer_json :: proc(map_: mln_map, layer_id: mln_buffer_view, completion: ^mln_completion) -> Error {
	id := required_text(layer_id, "layer_id", context.temp_allocator) or_return
	object, reply := query_begin(Maybe(string), map_, completion, optional_text_completion_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_style_layer_json(&object.map_, id, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_set_style_layer_property :: proc(
	map_: mln_map,
	layer_id: mln_buffer_view,
	property_name: mln_buffer_view,
	value: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	id := required_text(layer_id, "layer_id", context.temp_allocator) or_return
	name := required_text(property_name, "property_name", context.temp_allocator) or_return
	value := required_text(value, "value", context.temp_allocator) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_set_style_layer_property(&object.map_, id, name, value, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_style_layer_property :: proc(
	map_: mln_map,
	layer_id: mln_buffer_view,
	property_name: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	id := required_text(layer_id, "layer_id", context.temp_allocator) or_return
	name := required_text(property_name, "property_name", context.temp_allocator) or_return
	object, reply := query_begin(Maybe(string), map_, completion, optional_text_completion_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_style_layer_property(&object.map_, id, name, reply))
}

// Root properties and the light

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_set_style_root_property :: proc(
	map_: mln_map,
	property_name: mln_buffer_view,
	value: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	name := required_text(property_name, "property_name", context.temp_allocator) or_return
	value := required_text(value, "value", context.temp_allocator) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_set_style_root_property(&object.map_, name, value, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_style_root_property :: proc(
	map_: mln_map,
	property_name: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	name := required_text(property_name, "property_name", context.temp_allocator) or_return
	object, reply := query_begin(Maybe(string), map_, completion, optional_text_completion_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_style_root_property(&object.map_, name, reply))
}
