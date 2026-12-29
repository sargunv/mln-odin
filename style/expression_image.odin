package mln_style

import "core:strings"

// An image ID plus whether it is available.
//
// Free it with `expression_image_destroy`, passing the allocator it was made
// in.
// derive(Wire)
Expression_Image :: struct {
	image_id:  string, // Owned.
	available: bool,
}

// Returns memory from `allocator`; free it with `expression_image_destroy`.
@(require_results)
expression_image_clone :: proc(self: ^Expression_Image, allocator := context.allocator) -> Expression_Image {
	return Expression_Image{image_id = strings.clone(self.image_id, allocator), available = self.available}
}

// Frees the ID, which came from `allocator`.
expression_image_destroy :: proc(self: ^Expression_Image, allocator := context.allocator) {
	delete(self.image_id, allocator)
	self^ = {}
}

@(require_results)
expression_image_equal :: proc(a, b: ^Expression_Image) -> bool {
	return a.image_id == b.image_id && a.available == b.available
}

// An unavailable image with a copy of `image_id`. Returns memory from
// `allocator`; free it with `expression_image_destroy`.
@(require_results)
expression_image_make :: proc(image_id: string, allocator := context.allocator) -> Expression_Image {
	return expression_image_with_available(image_id, false, allocator)
}

// An image with a copy of `image_id`. Returns memory from `allocator`; free
// it with `expression_image_destroy`.
@(private, require_results)
expression_image_with_available :: proc(
	image_id: string,
	available: bool,
	allocator := context.allocator,
) -> Expression_Image {
	return Expression_Image{image_id = strings.clone(image_id, allocator), available = available}
}

// `{"name": <id>, "available": <bool>}`. Returns memory from `allocator`;
// free it with `feature_value_destroy`.
@(require_results)
expression_image_to_value :: proc(self: ^Expression_Image, allocator := context.allocator) -> Feature_Value {
	object := value_object_make(allocator)
	sorted_map_insert(
		&object,
		strings.clone("name", allocator),
		Feature_Value(strings.clone(self.image_id, allocator)),
	)
	sorted_map_insert(&object, strings.clone("available", allocator), Feature_Value(self.available))
	return feature_value_from_object(object, allocator)
}

@(require_results)
expression_image_is_empty :: proc(self: ^Expression_Image) -> bool {
	return self.image_id == ""
}

// Converts an image ID. An array is an expression, which the property value
// conversion parses before this. Not ok, with `error`'s message set, for
// anything but a string. Returns memory from `allocator`; free it with
// `expression_image_destroy`.
convert_image :: proc(
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	image: Expression_Image,
	ok: bool,
) {
	if result, is_string := convertible_to_string(value, context.temp_allocator); is_string {
		return expression_image_make(result, allocator), true
	}
	convertible_error_set(error, "value must be a string")
	return
}

// Images don't interpolate: the result is a copy of `self`. Returns memory
// from `allocator`; free it with `expression_image_destroy`.
// impl(Interpolate)
expression_image_interpolate :: proc(
	self, _to: Expression_Image,
	_t: f64,
	allocator := context.allocator,
) -> Expression_Image {
	self := self
	return expression_image_clone(&self, allocator)
}
