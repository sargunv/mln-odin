#+test
package mln_engine

// The tests' engine half of the image source type: the image at the source's
// URL or the test's own, which is the source's description.

import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Its description is the shared image itself, so that a `Source_Pixels` can
// hold it.
@(private, rodata)
test_image_source_type := Source_Type_Type(mln_style.Image_Source_Type, ^mln_style.Shared_Premultiplied_Image) {
	load                = test_image_source_load,
	describe_image      = test_image_source_describe_image,
	offline             = test_image_source_offline,
	supply              = test_image_source_supply,
	destroy_description = test_image_source_destroy_description,
}

@(private = "file")
test_image_source_load :: proc(
	source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
	allocator: runtime.Allocator,
) -> Source_Loading_Load(^mln_style.Shared_Premultiplied_Image) {
	if url, ok := source.options.url.?; ok {
		return Fetch(Fetch_Image(strings.clone(url, allocator)))
	}
	return Source_Loading_Load_Done{}
}

// Takes ownership of `image`.
@(private = "file")
test_image_source_describe_image :: proc(
	options: ^mln_style.Image_Source_Options,
	image: mln_style.Premultiplied_Image,
	allocator: runtime.Allocator,
) -> Described(^mln_style.Shared_Premultiplied_Image) {
	return {value = mln_style.shared_premultiplied_image_create(image, allocator)}
}

@(private = "file")
test_image_source_offline :: proc(
	source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
	allocator: runtime.Allocator,
) -> Offline_Resources {
	if url, ok := source.options.url.?; ok {
		return Offline_Resources_Image{strings.clone(url, allocator)}
	}
	return Offline_Resources_None{}
}

@(private = "file")
test_image_source_supply :: proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> Supply {
	return supply_image(image_of)
}

@(private = "file")
test_image_source_destroy_description :: proc(description: ^^mln_style.Shared_Premultiplied_Image) {
	support.arc_release(description^)
	description^ = nil
}

// The image of `source`, if it is an image source. The result holds a new
// reference to the image; free it with `source_image_destroy`.
@(private = "file")
image_of :: proc(source: ^mln_style.Source) -> Maybe(Source_Image) {
	data := mln_style.source_data_recover(mln_style.Image_Source_Type, source)
	if data == nil {
		return nil
	}
	result := Source_Image {
		coordinates = data.options.coordinates,
	}
	if image := mln_style.source_data_description(data, ^mln_style.Shared_Premultiplied_Image); image != nil {
		result.image = Source_Pixels(support.arc_clone(image^))
	}
	return result
}

// The edit that replaces the image of the image source `id`, which no
// longer loads it from a URL. Copies `id`; takes ownership of `image`. Returns
// memory from `allocator`; free it with `mln_style.edit_destroy`.
@(private, require_results)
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
			description := support.arc_erased_create(
				support.erased_make(image^, test_image_source_destroy_description, options.allocator),
				options.allocator,
			)
			image^ = nil
			support.arc_release(data.description)
			data.description = description
			data.load += 1
			return true
		},
		test_image_source_destroy_description,
		allocator,
	)
}
