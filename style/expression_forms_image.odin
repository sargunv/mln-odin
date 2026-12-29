package mln_style

import "core:strings"

// Collects the images that `image` expressions find unavailable. An
// evaluation whose `Evaluation_Context` carries both the available images
// and a collector records each non-empty id it doesn't find. A tile layout
// asks for these images too, so that it is redone when one is added, even
// where a `coalesce` fell back past it.
//
// Made by `unavailable_images_make`. Free it with `unavailable_images_destroy`,
// unless the caller took its `ids`.
Unavailable_Images :: struct {
	ids: Sorted_Set(string), // Owned, with its strings. Not synchronized: one evaluation at a time.
}

unavailable_images_destroy :: proc(self: ^Unavailable_Images) {
	sorted_set_destroy(&self.ids)
	self^ = {}
}

// A collector with nothing recorded, whose set comes from `allocator`; free
// it with `unavailable_images_destroy`.
@(require_results)
unavailable_images_make :: proc(allocator := context.allocator) -> Unavailable_Images {
	return Unavailable_Images{ids = sorted_set_make(string, proc(id: ^string) {delete(id^)}, allocator = allocator)}
}

// Records `id` (a copy from the set's allocator) unless it is recorded.
@(private = "file")
unavailable_images_record :: proc(self: ^Unavailable_Images, id: string) {
	if !sorted_set_contains(&self.ids, id) {
		sorted_set_insert(&self.ids, strings.clone(id, self.ids.allocator))
	}
}

// `["image", id]`: the image of an id, and whether it is available.
// derive(Wire)
Image_Expression :: struct {
	image_id: Expr,
}

@(require_results)
image_expression_clone :: proc(s: ^Image_Expression, allocator := context.allocator) -> Image_Expression {
	return Image_Expression{image_id = expr_clone(&s.image_id, allocator)}
}

@(require_results)
image_expression_equal :: proc(a, b: ^Image_Expression) -> bool {
	return expr_equal(&a.image_id, &b.image_id)
}

// The tree, in temp memory, borrows `image_id`.
@(require_results)
image_expression_expr_make :: proc(image_id: Expr) -> Expr {
	return expr_make(new_clone(Image_Expression{image_id = image_id}, context.temp_allocator))
}

// Parses `["image", id]`; `ok` is false once the errors are in `ctx`.
@(private)
image_expression_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	if convertible_array_length(value) != 2 {
		parsing_context_error(ctx, "Expected two arguments.")
		return {}, false
	}

	// Parse expression that evaluates to image id.
	image_id_arg := convertible_array_member(value, 1)
	image_id_expr := parsing_context_parse(ctx, &image_id_arg, 1, Type(Type_String{}), nil) or_return

	return image_expression_expr_make(image_id_expr), true
}

// The image of the evaluated id, recording it in `ctx.unavailable_images`
// when `ctx` has available images that lack it. The value is from
// `allocator` (free it with `expression_value_destroy`); an error lives in
// temp memory.
@(private)
image_expression_evaluate :: proc(
	self: ^Image_Expression,
	ctx: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	evaluated_image_id: string
	string_type: Type = Type_String{}
	if expr_has_type(&self.image_id, &string_type) {
		evaluated_image_id = expr_eval_str(&self.image_id, ctx) or_return
	} else {
		id := expr_evaluate_ref(&self.image_id, ctx) or_return
		evaluated_image_id = id.(string) or_else value_to_string(&id, context.temp_allocator)
	}

	if ctx.available_images == nil {
		return expression_image_with_available(evaluated_image_id, false, allocator), nil
	}
	available := sorted_set_contains(ctx.available_images, evaluated_image_id)
	if !available && len(evaluated_image_id) != 0 && ctx.unavailable_images != nil {
		unavailable_images_record(ctx.unavailable_images, evaluated_image_id)
	}
	return expression_image_with_available(evaluated_image_id, available, allocator), nil
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
image_expression_serialize :: proc(self: ^Image_Expression, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	append(&serialized, feature_value_from_string("image", allocator), expr_serialize(&self.image_id, allocator))
	return serialized
}
