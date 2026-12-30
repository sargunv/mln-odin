package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// The format section overrides: the checks of where a symbol layer's
// properties take one, and `set_overrides`, which installs
// `format-section-override` in its paint properties. The only overridable
// property is `text-color`.

// The `symbol` layer type.
//
// A marker, never a value: `Layer_Style(Symbol)` reads the types of its fields.
Symbol :: struct {
	layout:        Symbol_Layout_Properties(.Unevaluated),
	paint:         Symbol_Paint_Properties(.Transitionable),
	transitioning: Symbol_Paint_Properties(.Transitioning),
	evaluated:     Symbol_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

SYMBOL_INFO :: Layer_Type_Info {
	name      = "symbol",
	source    = .Geometry,
	from_json = true,
}

SYMBOL_FILTER_READS_CAMERA :: true

// The type of a `symbol` layer. Not written after start.
symbol_style_layer_type := Style_Layer_Type_Type(Symbol) {
	INFO = SYMBOL_INFO,
	REPAINT_ROWS = true,
	FILTER_READS_CAMERA = SYMBOL_FILTER_READS_CAMERA,
	has_section_overrides = symbol_has_section_overrides,
	content_elevation = symbol_content_elevation,
	collision_groups = symbol_collision_groups,
	populate_font_stack = symbol_populate_font_stack,
	clone_layout = symbol_layout_properties_clone,
	destroy_layout = symbol_layout_properties_destroy,
	clone_paint = symbol_paint_properties_clone,
	destroy_paint = symbol_paint_properties_destroy,
	layout_set = {
		table = &symbol_layout_properties_table,
		field = symbol_layout_properties_field,
		dependencies = symbol_layout_properties_dependencies,
		collect_global_state_refs = symbol_layout_properties_collect_global_state_refs,
		collect_host_function_refs = symbol_layout_properties_collect_host_function_refs,
		write = symbol_layout_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Symbol_Layout_Properties(.Unevaluated), ok: bool) {
			return symbol_layout_properties_read(Symbol_Layout_Properties(.Unevaluated), r)
		},
	},
	paint_set = {
		table = &symbol_paint_properties_table,
		field = symbol_paint_properties_field,
		untransitioned = symbol_paint_properties_untransitioned,
		transitioned = symbol_paint_properties_transitioned,
		evaluate_with_previous = symbol_paint_properties_evaluate_with_previous,
		has_transition = symbol_paint_properties_has_transition,
		dependencies = symbol_paint_properties_dependencies,
		evaluated_dependencies = symbol_paint_properties_dependencies,
		constants_mask = symbol_paint_properties_constants_mask,
		has_feature_transition = symbol_paint_properties_has_feature_transition,
		same_for_layout = symbol_paint_properties_same_for_layout,
		equal_evaluated = symbol_paint_properties_equal,
		collect_evaluated_global_state_refs = symbol_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = symbol_paint_properties_collect_host_function_refs,
		write = symbol_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Symbol_Paint_Properties(.Transitionable), ok: bool) {
			return symbol_paint_properties_read(Symbol_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = symbol_paint_properties_clone,
		destroy_transitioning = symbol_paint_properties_destroy,
		clone_evaluated = symbol_paint_properties_clone,
		destroy_evaluated = symbol_paint_properties_destroy,
		write_evaluated = symbol_paint_properties_write,
		read_evaluated = proc(r: ^mln_wire.Reader) -> (value: Symbol_Paint_Properties(.Possibly_Evaluated), ok: bool) {
			return symbol_paint_properties_read(Symbol_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}

@(private = "file")
symbol_has_section_overrides :: proc(style: ^Layer_Style(Symbol)) -> bool {
	return symbol_layer_paint_property_overrides_has_overrides(
		property_value_as_formatted_value(&style.layout.text_field),
	)
}

// Borrows `style`.
@(private = "file")
symbol_content_elevation :: proc(style: ^Layer_Style(Symbol)) -> ^Property_Value(f32) {
	return &style.layout.symbol_height_offset
}

// Borrows `style`.
@(private = "file")
symbol_collision_groups :: proc(style: ^Layer_Style(Symbol)) -> ^Property_Value([dynamic]string) {
	return &style.layout.symbol_collision_groups
}

// Inserts into `font_stack` the font stacks the layer's text may use,
// allocated from the set's allocator.
@(private = "file")
symbol_populate_font_stack :: proc(style: ^Layer_Style(Symbol), font_stack: ^Sorted_Set(Layer_Font_Stack)) {
	if property_value_is_undefined(&style.layout.text_field) {
		return
	}

	// The set's allocator; a zero set grows from `context.allocator`.
	allocator := font_stack.allocator if font_stack.allocator.procedure != nil else context.allocator
	stack_of :: proc(fonts: []string, allocator: runtime.Allocator) -> Layer_Font_Stack {
		stack := make(Layer_Font_Stack, 0, len(fonts), allocator)
		for font in fonts {
			append(&stack, strings.clone(font, allocator))
		}
		return stack
	}
	switch &text_font in style.layout.text_font {
	case Property_Value_Undefined:
		sorted_set_insert(font_stack, stack_of({LAST_RESORT_ALPHABETIC_FONT, LAST_RESORT_PAN_UNICODE_FONT}, allocator))
	case [dynamic]string:
		sorted_set_insert(font_stack, stack_of(text_font[:], allocator))
	case Property_Expression([dynamic]string):
		outputs := property_expression_possible_outputs(&text_font, allocator)
		defer delete(outputs, allocator)
		for output, i in outputs {
			value, ok := output.?
			if !ok {
				support.log_event(
					.Warn,
					LOG_TARGET_PARSE_STYLE,
					"Layer has an invalid value for text-font and will not render text. Output " +
					"values must be contained as literals within the expression.",
					{"layer_id", style.id},
				)
				// Frees the values the loop leaves.
				for rest in outputs[i + 1:] {
					fonts, _ := rest.?
					for font in fonts {
						delete(font, allocator)
					}
					delete(fonts)
				}
				break
			}
			sorted_set_insert(font_stack, value)
		}
	}
}

// The alternatives of a `Property_Value(Formatted)` or an
// `Evaluated(Formatted)` that `has_override` reads. Borrows the value it was
// read from.
Formatted_Value :: union #no_nil {
	Formatted_Value_Undefined,
	^Formatted,
	^Property_Expression(Formatted),
}

Formatted_Value_Undefined :: struct {}

// The value's alternatives. Borrows `self`.
@(private)
@(require_results)
property_value_as_formatted_value :: proc(self: ^Property_Value(Formatted)) -> Formatted_Value {
	switch &value in self {
	case Property_Value_Undefined:
	case Formatted:
		return &value
	case Property_Expression(Formatted):
		return &value
	}
	return {}
}

// The value's alternatives. Borrows `self`.
@(require_results)
evaluated_as_formatted_value :: proc(self: ^Evaluated(Formatted)) -> Formatted_Value {
	switch &value in self {
	case Formatted:
		return &value
	case Faded(Formatted):
		return &value.to
	case Evaluated_Per_Feature(Formatted):
		return &value.expression
	case ^Evaluated_Transition(Formatted):
		return evaluated_as_formatted_value(&value.to)
	}
	return {}
}

// Whether a section of `formatted` overrides `text-color`, the only
// overridable property.
symbol_layer_paint_property_overrides_has_overrides :: proc(formatted: Formatted_Value) -> bool {
	check_literal :: proc(literal: ^Formatted) -> bool {
		for &section in literal.sections {
			if formatted_section_has_text_color(&section) {
				return true
			}
		}
		return false
	}

	check_expression :: proc(e: ^Expr) -> bool {
		if literal := expr_literal_value(e); literal != nil {
			ty := expr_ty(e, context.temp_allocator)
			if type_is(&ty, Type_Formatted) {
				value, ok := from_expression_value(Formatted, literal, context.temp_allocator)
				return ok && check_literal(&value)
			}
		}
		if format_expr := expr_as_format(e); format_expr != nil {
			for &section in format_expr.sections {
				if format_expression_section_has_text_color(&section) {
					return true
				}
			}
			return false
		}
		children := expr_children(e)
		for child in expr_children_next(&children) {
			if check_expression(child) {
				return true
			}
		}
		return false
	}

	switch value in formatted {
	case ^Formatted:
		return check_literal(value)
	case ^Property_Expression(Formatted):
		return check_expression(&value.base.expression.expr)
	case Formatted_Value_Undefined:
	}
	return false
}

// A `format-section-override` of the color property `property_name`, whose
// value is `default_value` where no section overrides it. The tree, in temp
// memory, borrows both.
@(private)
format_section_override :: proc(default_value: ^Evaluated(Color), property_name: string) -> Expr {
	override_default: Override_Default
	switch &value in default_value {
	case Color:
		override_default = value
	case Faded(Color):
		override_default = value.to
	case Evaluated_Per_Feature(Color):
		expression := &value.expression.base
		override_default = Override_Default_Expression {
			expression            = expression.expression,
			captured_global_state = expression.captured_global_state,
		}
	case ^Evaluated_Transition(Color):
		return format_section_override(&value.to, property_name)
	}
	return format_section_override_expr_make(override_default, property_name)
}

// Installs a `format-section-override` of `text-color` in `overridable` when a
// section of `overrides`' `text-field` overrides it. `global_state` (nil: none)
// is borrowed. The new value's memory comes from `allocator`; the value it
// replaces is destroyed.
set_overrides :: proc(
	overrides: ^Symbol_Layout_Properties(.Unevaluated),
	overridable: ^Symbol_Paint_Properties(.Possibly_Evaluated),
	transitioning: ^Symbol_Paint_Properties(.Transitioning),
	global_state: ^Shared_Global_State_Map,
	allocator := context.allocator,
) {
	text_field := property_value_as_formatted_value(&overrides.text_field)
	if !symbol_layer_paint_property_overrides_has_overrides(text_field) {
		return
	}
	value := &overridable.text_color
	// Wrapping a folded constant would drop the `.Global_State` dependency from
	// the wrapper and exempt the bucket from relayout tracking.
	if evaluated_is_constant(value) {
		transitioning_value := &transitioning.text_color.value
		expression := property_value_as_expression(transitioning_value)
		if expression != nil && .Global_State in property_value_dependencies(transitioning_value) {
			retained := property_expression_clone(expression, allocator)
			property_expression_base_capture_global_state(&retained.base, support.arc_clone(global_state))
			evaluated_destroy(value, allocator)
			value^ = Evaluated_Per_Feature(Color) {
				expression = retained,
				default    = SYMBOL_PAINT_PROPERTIES_DEFAULT_TEXT_COLOR,
			}
		}
	}
	override_text_color(value, allocator)
}

// Gives `value`, the text color, the sections' overrides of it; of a
// transition, gives them to both ends.
@(private = "file")
override_text_color :: proc(value: ^Evaluated(Color), allocator: runtime.Allocator) {
	if transition, ok := value.(^Evaluated_Transition(Color)); ok {
		override_text_color(&transition.from, allocator)
		override_text_color(&transition.to, allocator)
		return
	}
	override := shared_expr_create(format_section_override(value, "text-color"), allocator)
	evaluated_destroy(value, allocator)
	value^ = Evaluated_Per_Feature(Color) {
		expression = property_expression_make(Color, override, allocator),
		default    = SYMBOL_PAINT_PROPERTIES_DEFAULT_TEXT_COLOR,
	}
}
