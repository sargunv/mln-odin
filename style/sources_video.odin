package mln_style

import "base:runtime"
import "core:slice"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Video sources: a video, from the first of the source's URLs that a player
// plays, drawn between four corner coordinates, as an image source's image
// is.
//
// The style only describes the video. The engine's map opens a player of
// it, whose frames raster layers draw.

// The video source type.
//
// Never a value: `Source_Data(Video_Source_Type)` reads the type of its field.
Video_Source_Type :: struct {
	options: Video_Source_Options,
}

// A video source's options.
//
// Free one with `video_source_options_destroy`.
Video_Source_Options :: struct {
	// The video's URLs, in the order a player tries them: it plays the
	// first it can, such as the first of a format it decodes.
	urls:        ^support.Shared_Slice(string), // Strong, with the strings.
	// The video's corners: top left, top right, bottom right, bottom left.
	coordinates: [4]Lat_Lng,
}

// The copy shares the URLs.
@(require_results)
video_source_options_clone :: proc(self: ^Video_Source_Options) -> Video_Source_Options {
	return Video_Source_Options{urls = support.arc_clone(self.urls), coordinates = self.coordinates}
}

video_source_options_destroy :: proc(self: ^Video_Source_Options) {
	support.arc_release(self.urls)
	self^ = {}
}

// Whether the URLs' texts and the corners are equal.
@(require_results)
video_source_options_equal :: proc(a, b: ^Video_Source_Options) -> bool {
	return(
		slice.equal(support.shared_slice_items(a.urls), support.shared_slice_items(b.urls)) &&
		a.coordinates == b.coordinates \
	)
}

VIDEO_SOURCE_TYPE_INFO :: Source_Type_Info {
	name       = "video",
	layer_kind = .Raster,
	from_json  = true,
}

@(private = "file", rodata)
video_style_vtable := Style_Source_Type_VTable(Video_Source_Type) {
	info            = VIDEO_SOURCE_TYPE_INFO,
	from_json       = video_source_type_from_json,
	serialize       = video_source_type_serialize,
	clone_options   = video_source_type_clone_options,
	destroy_options = video_source_options_destroy,
}

// The video source type's style half, which the group
// `style_source_type_vtable` finds for `Video_Source_Type`.
// impl(StyleSourceType)
@(private)
video_source_type_vtable :: proc($T: typeid) -> ^Style_Source_Type_VTable(T) where T == Video_Source_Type {
	return &video_style_vtable
}

@(private = "file")
video_source_type_serialize :: proc(options: ^Video_Source_Options, out: ^Json_Object) {
	urls := make(serde_json.Array, 0, len(support.shared_slice_items(options.urls)), out.allocator)
	for url in support.shared_slice_items(options.urls) {
		append(&urls, serde_json.value_from_str(url, out.allocator))
	}
	json_object_put(out, "urls", urls)
	json_object_put(out, "coordinates", corners_to_json(options.coordinates, out.allocator))
}

@(private = "file")
video_source_type_from_json :: proc(
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator: runtime.Allocator,
) -> (
	data: Source_Data(Video_Source_Type),
	ok: bool,
) {
	return convert_video_source(value, error, allocator)
}

@(private = "file")
video_source_type_clone_options :: proc(
	options: ^Video_Source_Options,
	allocator: runtime.Allocator,
) -> Video_Source_Options {
	return video_source_options_clone(options)
}

// The edit that moves the corners of the video source `id`: top left, top
// right, bottom right, bottom left. The video keeps playing. Copies `id`
// into memory from `allocator`; free the result with `edit_destroy`.
@(require_results)
video_source_type_set_coordinates :: proc(
	id: string,
	coordinates: [4]Lat_Lng,
	allocator := context.allocator,
) -> Edit {
	return edit_update_source(
		Video_Source_Type,
		id,
		"a video source",
		coordinates,
		proc(coordinates: ^[4]Lat_Lng, data: ^Source_Data(Video_Source_Type)) -> bool {
			data.options.coordinates = coordinates^
			return true
		},
		allocator = allocator,
	)
}

// A video source of the video at the first of `urls` a player plays, with
// its corners at `coordinates`: top left, top right, bottom right, bottom
// left. Copies `id`; takes ownership of `urls`, which must come from
// `allocator`, with their strings. Returns memory from `allocator`; free it
// with `source_destroy`.
@(require_results)
video_source :: proc(
	id: string,
	urls: [dynamic]string,
	coordinates: [4]Lat_Lng,
	allocator := context.allocator,
) -> Source {
	options := Video_Source_Options {
		urls        = support.shared_slice_from_dynamic(urls, proc(url: ^string) {delete(url^)}, allocator),
		coordinates = coordinates,
	}
	return source_make(id, Source_Data(Video_Source_Type){options = options}, allocator)
}
