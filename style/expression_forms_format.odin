package mln_style

import "core:fmt"
import "core:slice"
import "core:strings"

// The operand, or nil when there is none. Borrows `e`.
@(private)
@(require_results)
maybe_expr_as_ref :: proc(e: ^Maybe(Expr)) -> ^Expr {
	expression, _ := &e.?
	return expression
}

// A copy of the operand, as `expr_clone` makes it.
@(private)
@(require_results)
maybe_expr_clone :: proc(e: ^Maybe(Expr), allocator := context.allocator) -> Maybe(Expr) {
	expression := maybe_expr_as_ref(e)
	if expression == nil {
		return nil
	}
	return expr_clone(expression, allocator)
}

// Both nil, or equal operands.
@(private)
@(require_results)
maybe_expr_equal :: proc(a, b: ^Maybe(Expr)) -> bool {
	x, y := maybe_expr_as_ref(a), maybe_expr_as_ref(b)
	if x == nil || y == nil {
		return x == y
	}
	return expr_equal(x, y)
}

// Inserts the serialized operand under a copy of `key`, both from
// `allocator`, the object's, when there is an operand.
@(private)
value_object_insert_option :: proc(
	options: ^Value_Object,
	key: string,
	option: ^Maybe(Expr),
	allocator := context.allocator,
) {
	if expression := maybe_expr_as_ref(option); expression != nil {
		sorted_map_insert(options, strings.clone(key, allocator), expr_serialize(expression, allocator))
	}
}

// A section of a `format` expression: its content and options.
// derive(Wire)
Format_Expression_Section :: struct {
	// Content can be expression that evaluates to String or Image.
	content:        Expr,

	// Text related section options.
	font_scale:     Maybe(Expr),
	text_font:      Maybe(Expr),
	text_color:     Maybe(Expr),

	// A string expression, for text and image sections.
	vertical_align: Maybe(Expr),
}

@(require_results)
format_expression_section_clone :: proc(
	s: ^Format_Expression_Section,
	allocator := context.allocator,
) -> Format_Expression_Section {
	return Format_Expression_Section {
		content = expr_clone(&s.content, allocator),
		font_scale = maybe_expr_clone(&s.font_scale, allocator),
		text_font = maybe_expr_clone(&s.text_font, allocator),
		text_color = maybe_expr_clone(&s.text_color, allocator),
		vertical_align = maybe_expr_clone(&s.vertical_align, allocator),
	}
}

@(require_results)
format_expression_section_equal :: proc(a, b: ^Format_Expression_Section) -> bool {
	return(
		expr_equal(&a.content, &b.content) &&
		maybe_expr_equal(&a.font_scale, &b.font_scale) &&
		maybe_expr_equal(&a.text_font, &b.text_font) &&
		maybe_expr_equal(&a.text_color, &b.text_color) &&
		maybe_expr_equal(&a.vertical_align, &b.vertical_align) \
	)
}

// Sets each option given (non-nil). The section borrows the options.
format_expression_section_set_text_section_options :: proc(
	self: ^Format_Expression_Section,
	font_scale: Maybe(Expr),
	text_font: Maybe(Expr),
	text_color: Maybe(Expr),
) {
	if font_scale != nil {
		self.font_scale = font_scale
	}
	if text_font != nil {
		self.text_font = text_font
	}
	if text_color != nil {
		self.text_color = text_color
	}
}

// Evaluates a section's `vertical-align` option (nil: none). A name that
// isn't one of the options aligns to the bottom, as when the option is
// missing. The error lives in temp memory.
@(private = "file")
evaluate_vertical_align :: proc(
	vertical_align: ^Expr,
	params: ^Evaluation_Context,
) -> (
	align: Maybe(Vertical_Align),
	err: Evaluation_Error,
) {
	if vertical_align == nil {
		return nil, nil
	}
	name: string
	ty: Type = Type_String{}
	if expr_has_type(vertical_align, &ty) {
		name = expr_eval_str(vertical_align, params) or_return
	} else {
		value := expr_evaluate_ref(vertical_align, params) or_return
		text, ok := expression_value_as_str(&value)
		if !ok {
			return nil, nil
		}
		name = text
	}
	parsed, parse_err := style_enum_from_name(Vertical_Align, name)
	if parse_err != .None {
		return nil, nil
	}
	return parsed, nil
}

// `["format", content, options, ...]`.
// derive(Wire)
Format_Expression :: struct {
	sections: []Format_Expression_Section,
}

@(require_results)
format_expression_clone :: proc(s: ^Format_Expression, allocator := context.allocator) -> Format_Expression {
	sections := make([]Format_Expression_Section, len(s.sections), allocator)
	for &section, i in s.sections {
		sections[i] = format_expression_section_clone(&section, allocator)
	}
	return Format_Expression{sections = sections}
}

@(require_results)
format_expression_equal :: proc(a, b: ^Format_Expression) -> bool {
	if len(a.sections) != len(b.sections) {
		return false
	}
	for &section, i in a.sections {
		format_expression_section_equal(&section, &b.sections[i]) or_return
	}
	return true
}

// The tree, in temp memory, borrows `sections`.
@(require_results)
format_expression_expr_make :: proc(sections: []Format_Expression_Section) -> Expr {
	return expr_make(new_clone(Format_Expression{sections = sections}, context.temp_allocator))
}

// Parses `["format", ...]`; `ok` is false once the errors are in `ctx`.
@(private)
format_expression_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	args_length := convertible_array_length(value)
	if args_length < 2 {
		parsing_context_error(ctx, "Expected at least one argument.")
		return {}, false
	}

	first := convertible_array_member(value, 1)
	if convertible_is_object(&first) {
		parsing_context_error(ctx, "First argument must be an image or text section.")
		return {}, false
	}

	sections := make([dynamic]Format_Expression_Section, context.temp_allocator)
	next_token_may_be_object := false
	for i in 1 ..< args_length {
		arg := convertible_array_member(value, i)

		if next_token_may_be_object && convertible_is_object(&arg) {
			next_token_may_be_object = false

			// The options parsed so far, without content.
			options: Format_Expression_Section

			if option, given := convertible_object_member(&arg, K_FORMATTED_SECTION_FONT_SCALE); given {
				options.font_scale = parsing_context_parse(ctx, &option, 1, Type(Type_Number{}), nil) or_return
			}

			if option, given := convertible_object_member(&arg, K_FORMATTED_SECTION_TEXT_FONT); given {
				options.text_font = parsing_context_parse(
					ctx,
					&option,
					1,
					type_array(Type_String{}, context.temp_allocator),
					nil,
				) or_return
			}

			if option, given := convertible_object_member(&arg, K_FORMATTED_SECTION_TEXT_COLOR); given {
				options.text_color = parsing_context_parse(ctx, &option, 1, Type(Type_Color{}), nil) or_return
			}

			if option, given := convertible_object_member(&arg, K_FORMATTED_SECTION_VERTICAL_ALIGN); given {
				if name, is_string := convertible_to_string(&option, context.temp_allocator); is_string {
					if _, err := style_enum_from_name(Vertical_Align, name); err != .None {
						parsing_context_error(
							ctx,
							fmt.tprintf(
								"'vertical-align' must be one of: 'bottom', 'center', 'top' but found '%s' instead.",
								name,
							),
						)
						return {}, false
					}
				}
				options.vertical_align = parsing_context_parse(ctx, &option, 1, Type(Type_String{}), nil) or_return
			}

			if len(sections) == 0 {
				parsing_context_error(ctx, "First argument must be an image or text section.")
				return {}, false
			}
			section := &sections[len(sections) - 1]
			format_expression_section_set_text_section_options(
				section,
				options.font_scale,
				options.text_font,
				options.text_color,
			)
			section.vertical_align = options.vertical_align
		} else {
			parsed_arg, parsed := parsing_context_parse(ctx, &arg, 1, Type(Type_Value{}), nil)
			if !parsed {
				parsing_context_error(ctx, "Cannot parse formatted section.")
				return {}, false
			}

			next_token_may_be_object = true
			append(&sections, Format_Expression_Section{content = parsed_arg})
		}
	}

	return format_expression_expr_make(sections[:]), true
}

// A `Formatted` value of the evaluated sections. The value is from
// `allocator` (free it with `expression_value_destroy`); an error lives in
// temp memory.
@(private)
format_expression_evaluate :: proc(
	self: ^Format_Expression,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	formatted := Formatted {
		sections = make([dynamic]Formatted_Section, 0, len(self.sections), allocator),
	}
	defer formatted_destroy(&formatted, allocator)
	string_type: Type = Type_String{}
	number_type: Type = Type_Number{}
	color_type: Type = Type_Color{}
	for &section in self.sections {
		// A text section, until it is appended.
		evaluated: Formatted_Section
		defer formatted_section_destroy(&evaluated, allocator)
		if expr_has_type(&section.content, &string_type) {
			text := expr_eval_str(&section.content, params) or_return
			evaluated.text = strings.clone(text, allocator)
		} else {
			content := expr_evaluate(&section.content, params, allocator) or_return
			defer expression_value_destroy(&content, allocator)
			#partial switch &other in content {
			case Expression_Image:
				// Omit sections with empty image ids.
				if len(other.image_id) != 0 {
					vertical_align := evaluate_vertical_align(
						maybe_expr_as_ref(&section.vertical_align),
						params,
					) or_return
					append(&formatted.sections, Formatted_Section{image = other, vertical_align = vertical_align})
					content = {}
				}
				// Image sections take no text options.
				continue
			case string:
				evaluated.text = other
				content = {}
			case:
				evaluated.text = value_to_string(&content, allocator)
			}
		}

		if font_scale := maybe_expr_as_ref(&section.font_scale); font_scale != nil {
			if expr_has_type(font_scale, &number_type) {
				evaluated.font_scale = expr_eval_num(font_scale, params) or_return
			} else {
				font_scale_result := expr_evaluate(font_scale, params, allocator) or_return
				defer expression_value_destroy(&font_scale_result, allocator)
				font_scale_value, ok := expression_value_as_number(&font_scale_result)
				if !ok {
					return {}, evaluation_error_type_mismatch(&number_type, &font_scale_result)
				}
				evaluated.font_scale = font_scale_value
			}
		}

		if text_font := maybe_expr_as_ref(&section.text_font); text_font != nil {
			text_font_result := expr_evaluate_ref(text_font, params) or_return
			text_font_value, ok := from_expression_value([dynamic]string, &text_font_result, allocator)
			if !ok {
				return {}, evaluation_error_make("Format text-font option must evaluate to an array of strings")
			}
			evaluated.font_stack = text_font_value
		}

		if text_color := maybe_expr_as_ref(&section.text_color); text_color != nil {
			if expr_has_type(text_color, &color_type) {
				evaluated.text_color = expr_eval_color(text_color, params) or_return
			} else {
				text_color_result := expr_evaluate_ref(text_color, params) or_return
				color, ok := from_expression_value(Color, &text_color_result, context.temp_allocator)
				if !ok {
					return {}, evaluation_error_make("Format text-color option must evaluate to Color")
				}
				evaluated.text_color = color
			}
		}
		evaluated.vertical_align = evaluate_vertical_align(
			maybe_expr_as_ref(&section.vertical_align),
			params,
		) or_return
		append(&formatted.sections, evaluated)
		evaluated = {}
	}
	value = formatted
	formatted = {}
	return value, nil
}

// The operand at `i`: each section's content, then its options in declaration
// order, nil for one that isn't given.
@(private, require_results)
format_expression_operand :: proc(self: ^Format_Expression, i: int) -> (operand: ^Expr, ok: bool) {
	OPERANDS :: 5
	section := slice.get_ptr(self.sections[:], i / OPERANDS) or_return
	operands := [OPERANDS]^Expr {
		&section.content,
		maybe_expr_as_ref(&section.font_scale),
		maybe_expr_as_ref(&section.text_font),
		maybe_expr_as_ref(&section.text_color),
		maybe_expr_as_ref(&section.vertical_align),
	}
	return operands[i % OPERANDS], true
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
format_expression_serialize :: proc(self: ^Format_Expression, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	append(&serialized, feature_value_from_string("format", allocator))
	for &section in self.sections {
		append(&serialized, expr_serialize(&section.content, allocator))
		options := value_object_make(allocator)
		value_object_insert_option(&options, K_FORMATTED_SECTION_FONT_SCALE, &section.font_scale, allocator)
		value_object_insert_option(&options, K_FORMATTED_SECTION_TEXT_FONT, &section.text_font, allocator)
		value_object_insert_option(&options, K_FORMATTED_SECTION_TEXT_COLOR, &section.text_color, allocator)
		value_object_insert_option(&options, K_FORMATTED_SECTION_VERTICAL_ALIGN, &section.vertical_align, allocator)
		append(&serialized, feature_value_from_object(options, allocator))
	}
	return serialized
}
