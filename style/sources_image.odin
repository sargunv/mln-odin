package mln_style

import "base:runtime"
import "core:strings"
import serde_json "mln:third_party/serde_json"

// Image sources: an image, from the source's URL or the API, drawn between
// four corner coordinates.

// The image source type.
//
// Never a value: `Source_Data(Image_Source_Type)` reads the type of its field.
Image_Source_Type :: struct {
	options: Image_Source_Options,
}

// An image source's options.
//
// Free one with `image_source_options_destroy`.
Image_Source_Options :: struct {
	// The URL of the source's image, if it loads it from one.
	url:         Maybe(string), // Owned.
	// The image's corners: top left, top right, bottom right, bottom left.
	coordinates: [4]Lat_Lng,
	allocator:   runtime.Allocator,
}

// Returns memory from `allocator`; free it with `image_source_options_destroy`.
@(require_results)
image_source_options_clone :: proc(
	self: ^Image_Source_Options,
	allocator := context.allocator,
) -> Image_Source_Options {
	options := Image_Source_Options {
		coordinates = self.coordinates,
		allocator   = allocator,
	}
	if url, ok := self.url.?; ok {
		options.url = strings.clone(url, allocator)
	}
	return options
}

image_source_options_destroy :: proc(self: ^Image_Source_Options) {
	if url, ok := self.url.?; ok {
		delete(url, self.allocator)
	}
	self^ = {}
}

@(require_results)
image_source_options_equal :: proc(a, b: ^Image_Source_Options) -> bool {
	return a.url == b.url && a.coordinates == b.coordinates
}

IMAGE_SOURCE_TYPE_INFO :: Source_Type_Info {
	name       = "image",
	layer_kind = .Raster,
	from_json  = true,
}

@(private = "file", rodata)
image_style_vtable := Style_Source_Type_VTable(Image_Source_Type) {
	info            = IMAGE_SOURCE_TYPE_INFO,
	from_json       = image_source_type_from_json,
	serialize       = image_source_type_serialize,
	clone_options   = image_source_options_clone,
	destroy_options = image_source_options_destroy,
}

// The image source type's style half, which the group
// `style_source_type_vtable` finds for `Image_Source_Type`.
// impl(StyleSourceType)
@(private)
image_source_type_vtable :: proc($T: typeid) -> ^Style_Source_Type_VTable(T) where T == Image_Source_Type {
	return &image_style_vtable
}

@(private = "file")
image_source_type_from_json :: proc(
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator: runtime.Allocator,
) -> (
	data: Source_Data(Image_Source_Type),
	ok: bool,
) {
	return convert_image_source(value, error, allocator)
}

@(private = "file")
image_source_type_serialize :: proc(options: ^Image_Source_Options, out: ^Json_Object) {
	if url, ok := options.url.?; ok {
		json_object_put(out, "url", serde_json.value_from_str(url, out.allocator))
	}
	json_object_put(out, "coordinates", corners_to_json(options.coordinates, out.allocator))
}

// The `coordinates` of an image or video source in style JSON: the
// `[longitude, latitude]` pair of each corner. Returns memory from
// `allocator`; free it with `serde_json.value_destroy`.
@(private)
corners_to_json :: proc(coordinates: [4]Lat_Lng, allocator: runtime.Allocator) -> serde_json.Value {
	corners := make(serde_json.Array, 0, len(coordinates), allocator)
	for corner in coordinates {
		append(
			&corners,
			serde_json.json_array(
				serde_json.value_from_f64(corner.lon),
				serde_json.value_from_f64(corner.lat),
				allocator = allocator,
			),
		)
	}
	return corners
}

// The edit that makes the image source `id` load its image from `url`. Its
// image stays until the URL's arrives. Copies `id` and `url` into memory
// from `allocator`; free the result with `edit_destroy`.
@(require_results)
image_source_type_set_url :: proc(id: string, url: string, allocator := context.allocator) -> Edit {
	Url :: struct {
		url:       string, // Owned.
		allocator: runtime.Allocator,
	}
	return edit_update_source(
		Image_Source_Type,
		id,
		"an image source",
		Url{strings.clone(url, allocator), allocator},
		proc(captured: ^Url, data: ^Source_Data(Image_Source_Type)) -> bool {
			options := &data.options
			if replaced, ok := options.url.?; ok {
				delete(replaced, options.allocator)
			}
			options.url = strings.clone(captured.url, options.allocator)
			data.load += 1
			return true
		},
		proc(captured: ^Url) {delete(captured.url, captured.allocator)},
		allocator,
	)
}

// The edit that moves the corners of the image source `id`: top left, top
// right, bottom right, bottom left. Copies `id` into memory from
// `allocator`; free the result with `edit_destroy`.
@(require_results)
image_source_type_set_coordinates :: proc(
	id: string,
	coordinates: [4]Lat_Lng,
	allocator := context.allocator,
) -> Edit {
	return edit_update_source(
		Image_Source_Type,
		id,
		"an image source",
		coordinates,
		proc(coordinates: ^[4]Lat_Lng, data: ^Source_Data(Image_Source_Type)) -> bool {
			data.options.coordinates = coordinates^
			return true
		},
		allocator = allocator,
	)
}

// An image source with its corners at `coordinates` and no image until it
// gets one or a URL. Copies `id`; returns memory from `allocator`, free it
// with `source_destroy`.
@(require_results)
image_source :: proc(id: string, coordinates: [4]Lat_Lng, allocator := context.allocator) -> Source {
	options := Image_Source_Options {
		coordinates = coordinates,
		allocator   = allocator,
	}
	return source_make(id, Source_Data(Image_Source_Type){options = options}, allocator)
}
