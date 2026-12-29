package mln_builtins

import "base:runtime"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Image sources: one image at four coordinates, from the source's URL or
// the API. The image is the source's description.

// The engine half of the image source type, whose style half is
// `mln_style.Image_Source_Type`. Its description is a strong
// `^mln_style.Shared_Premultiplied_Image`, which a `mln_engine.Source_Pixels`
// can hold.
@(rodata)
image_source_type := mln_engine.Source_Type_Type(mln_style.Image_Source_Type, ^mln_style.Shared_Premultiplied_Image) {
	load                = image_source_load,
	describe_image      = image_source_describe_image,
	offline             = image_source_offline,
	supply              = image_source_supply,
	destroy_description = image_source_destroy_description,
}

// The image at the source's URL, if it has one.
@(private = "file")
image_source_load :: proc(
	source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
	allocator: runtime.Allocator,
) -> mln_engine.Source_Loading_Load(^mln_style.Shared_Premultiplied_Image) {
	if url, ok := source.options.url.?; ok {
		return mln_engine.Fetch(mln_engine.Fetch_Image(strings.clone(url, allocator)))
	}
	return mln_engine.Source_Loading_Load_Done{}
}

// Takes ownership of `image`.
@(private = "file")
image_source_describe_image :: proc(
	options: ^mln_style.Image_Source_Options,
	image: mln_style.Premultiplied_Image,
	allocator: runtime.Allocator,
) -> mln_engine.Described(^mln_style.Shared_Premultiplied_Image) {
	return {value = mln_style.shared_premultiplied_image_create(image, allocator)}
}

@(private = "file")
image_source_offline :: proc(
	source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
	allocator: runtime.Allocator,
) -> mln_engine.Offline_Resources {
	if url, ok := source.options.url.?; ok {
		return mln_engine.Offline_Resources_Image{url = strings.clone(url, allocator)}
	}
	return mln_engine.Offline_Resources_None{}
}

@(private = "file")
image_source_supply :: proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> mln_engine.Supply {
	return mln_engine.supply_image(image_of)
}

@(private = "file")
image_source_destroy_description :: proc(description: ^^mln_style.Shared_Premultiplied_Image) {
	support.arc_release(description^)
	description^ = nil
}

// The image of `source`, if it is an image source. The result holds a new
// reference to the image; free it with `mln_engine.source_image_destroy`.
@(private = "file")
image_of :: proc(source: ^mln_style.Source) -> Maybe(mln_engine.Source_Image) {
	data := mln_style.source_data_recover(mln_style.Image_Source_Type, source)
	if data == nil {
		return nil
	}
	result := mln_engine.Source_Image {
		coordinates = data.options.coordinates,
	}
	if image := mln_style.source_data_description(data, ^mln_style.Shared_Premultiplied_Image); image != nil {
		result.image = mln_engine.Source_Pixels(support.arc_clone(image^))
	}
	return result
}

// The edit that replaces the image of the image source `id`, which no
// longer loads it from a URL.
//
// Copies `id`; takes ownership of `image`. Returns memory from `allocator`,
// which any thread may free to, as the source shares the image; free the edit
// with `mln_style.edit_destroy`.
@(require_results)
set_image :: proc(id: string, image: mln_style.Premultiplied_Image, allocator := context.allocator) -> mln_style.Edit {
	return mln_style.edit_update_source(
		mln_style.Image_Source_Type,
		id,
		"an image source",
		mln_style.shared_premultiplied_image_create(image, allocator),
		proc(
			image: ^^mln_style.Shared_Premultiplied_Image,
			data: ^mln_style.Source_Data(mln_style.Image_Source_Type),
		) -> bool {
			options := &data.options
			if replaced, ok := options.url.?; ok {
				delete(replaced, options.allocator)
			}
			options.url = nil
			// The description takes the edit's reference to the image.
			description := support.arc_erased_create(
				support.erased_make(image^, image_source_destroy_description, options.allocator),
				options.allocator,
			)
			image^ = nil
			support.arc_release(data.description)
			data.description = description
			data.load += 1
			return true
		},
		image_source_destroy_description,
		allocator,
	)
}
