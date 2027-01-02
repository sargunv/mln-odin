package mln_style

import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// A section of a symbol layer's text can override the foreground and single
// palette entries of its color: `symbol_paint_for_evaluation` installs a
// `format-section-override` in the paint properties where one may.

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
	paint_for_evaluation = symbol_paint_for_evaluation,
	paint_lays_out = symbol_paint_lays_out,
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
		has_same_constants = symbol_paint_properties_has_same_constants,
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

// The paint with each section's colors over the layer's `text-color` and palette
// entries; `changed` is false when no section has one. Returns memory from
// `context.allocator`.
@(private)
symbol_paint_for_evaluation :: proc(
	style: ^Layer_Style(Symbol),
) -> (
	paint: Symbol_Paint_Properties(.Transitionable),
	changed: bool,
) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	sections := section_overrides_of(property_value_as_formatted_value(&style.layout.text_field))
	if !section_overrides_any(&sections) {
		return
	}
	paint = symbol_paint_properties_clone(&style.paint)
	if sections.foreground {
		color := &paint.text_color.value
		override := format_section_override(color, "text-color")
		property_value_destroy(color)
		color^ = override
	}
	if sorted_set_len(&sections.palette) > 0 {
		colors := &paint.text_override_colors.value
		if property_map_value_is_undefined(colors) {
			colors^ = property_entries_make(Color)
		}
		entries := property_map_value_entries(colors)
		for key in sorted_set_iter(&sections.palette) {
			if color, found := sorted_map_get(entries, key); found {
				override := format_section_override(color, key)
				property_value_destroy(color)
				color^ = override
			} else {
				undefined: Property_Value(Color)
				sorted_map_insert(entries, strings.clone(key), format_section_override(&undefined, key))
			}
		}
	}
	return paint, true
}

// Whether `a` and `b` color other palette entries, which the coverage that the
// tiles draw depends on. Other colors don't change it.
@(private = "file")
symbol_paint_lays_out :: proc(a, b: ^Layer_Style(Symbol)) -> bool {
	keys :: proc(style: ^Layer_Style(Symbol)) -> []string {
		entries := property_map_value_entries(&style.paint.text_override_colors.value)
		if entries == nil {
			return nil
		}
		return sorted_map_keys(entries)
	}
	return !slice.equal(keys(a), keys(b))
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
// `Evaluated(Formatted)` that `section_overrides_of` reads. Borrows the value it was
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

// The overrides that any branch of a formatted text expression can supply.
@(private = "file")
Section_Overrides :: struct {
	foreground: bool,
	// The palette keys, in temp memory.
	palette:    Sorted_Set(string),
}

@(private = "file")
section_overrides_any :: proc(self: ^Section_Overrides) -> bool {
	return self.foreground || sorted_set_len(&self.palette) > 0
}

// The overrides of `formatted`. Borrows it, and temp memory.
@(private = "file", require_results)
section_overrides_of :: proc(formatted: Formatted_Value) -> Section_Overrides {
	add_literal :: proc(self: ^Section_Overrides, literal: ^Formatted) {
		for section in literal.sections {
			self.foreground ||= section.text_color != nil
			for color in section.override_colors {
				sorted_set_insert(&self.palette, color.key)
			}
		}
	}

	add_expression :: proc(self: ^Section_Overrides, e: ^Expr) {
		if format_expr := expr_as_format(e); format_expr != nil {
			for section in format_expr.sections {
				self.foreground ||= section.text_color != nil
				for color in section.override_colors {
					sorted_set_insert(&self.palette, color.key)
				}
			}
			return
		}
		if literal := expr_literal_value(e); literal != nil {
			ty := expr_ty(e, context.temp_allocator)
			if type_is(&ty, Type_Formatted) {
				if value, ok := from_expression_value(Formatted, literal, context.temp_allocator); ok {
					add_literal(self, &value)
				}
			}
			return
		}
		children := expr_children(e)
		for child in expr_children_next(&children) {
			add_expression(self, child)
		}
	}

	result := Section_Overrides {
		palette = sorted_set_make(string, nil, allocator = context.temp_allocator),
	}
	switch value in formatted {
	case ^Formatted:
		add_literal(&result, value)
	case ^Property_Expression(Formatted):
		add_expression(&result, &value.base.expression.expr)
	case Formatted_Value_Undefined:
	}
	return result
}

// Whether a section of `formatted` overrides an overridable property.
symbol_layer_paint_property_overrides_has_overrides :: proc(formatted: Formatted_Value) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	overrides := section_overrides_of(formatted)
	return section_overrides_any(&overrides)
}

// Sets `name`, `TEXT_OVERRIDE_COLORS` or `text-field`, of a symbol layer in a
// style with experimental features, once the palette entries of the layer and its
// sections together are valid: a shared style is neither copied nor changed
// before that.
//
// `known` is false for another type's style or another scope's property; else
// `err` says why the value doesn't convert (nil for success; its message is in
// temp memory).
@(private)
set_palette_property :: proc(
	style: ^^Erased_Layer_Style,
	name: string,
	scope: Maybe(Property_Scope),
	value: ^Convertible,
	functions: ^Functions,
) -> (
	err: Maybe(Convertible_Error),
	known: bool,
) {
	// The new value is the style data's, so it comes from its block's allocator.
	context.allocator = style^.owner.allocator
	slot := Erased_Slot(Symbol){style}
	current := erased_slot_get(&slot)
	if current == nil {
		return
	}
	table := properties_table(Layer_Style(Symbol))
	property := property_table_find(table, name, scope) or_return
	info := property_table_info(table, property)
	if name == "text-field" {
		return set_palette_text_field(&slot, current, value, info, functions), true
	}
	return set_palette_colors(&slot, current, value, info, functions), true
}

// `set_palette_property` of `text-field`.
@(private = "file", require_results)
set_palette_text_field :: proc(
	slot: ^Erased_Slot(Symbol),
	current: ^Layer_Style(Symbol),
	value: ^Convertible,
	info: ^Property_Info,
	functions: ^Functions,
) -> Maybe(Convertible_Error) {
	field := property_value_parse(Property_Value(Formatted), value, info, functions, true) or_return
	err := validate_palette(&field, &current.paint.text_override_colors.value)
	if err != nil || property_value_equal(&field, &current.layout.text_field) {
		property_value_destroy(&field)
		return err
	}
	target := &erased_slot_make_unique(slot).layout.text_field
	property_value_destroy(target)
	target^ = field
	return nil
}

// `set_palette_property` of `TEXT_OVERRIDE_COLORS`.
@(private = "file", require_results)
set_palette_colors :: proc(
	slot: ^Erased_Slot(Symbol),
	current: ^Layer_Style(Symbol),
	value: ^Convertible,
	info: ^Property_Info,
	functions: ^Functions,
) -> Maybe(Convertible_Error) {
	if convertible_is_object(value) {
		// A key must be valid even where its value is null, which drops it.
		members := convertible_members(value)
		for key in convertible_members_next(&members) {
			_ = palette_index(key) or_return
		}
	}
	colors := property_map_value_convert(Color, value, info, functions) or_return
	err := validate_palette(&current.layout.text_field, &colors)
	if err != nil || property_map_value_equal(&colors, &current.paint.text_override_colors.value) {
		property_map_value_destroy(&colors)
		return err
	}
	target := &erased_slot_make_unique(slot).paint.text_override_colors.value
	property_map_value_destroy(target)
	target^ = colors
	return nil
}

// The palette entries that a symbol layer and its sections can color together.
MAX_PALETTE_COLORS :: 3

// The layer and all sections share the three RGB coverage channels. A section
// that omits a key which only sections have leaves its font color baked in.
@(private = "file")
validate_palette :: proc(
	text: ^Property_Value(Formatted),
	paint: ^Property_Map_Value(Color),
) -> Maybe(Convertible_Error) {
	sections := section_overrides_of(property_value_as_formatted_value(text))
	if entries := property_map_value_entries(paint); entries != nil {
		for key in sorted_map_keys(entries) {
			sorted_set_insert(&sections.palette, key)
		}
	}
	if sorted_set_len(&sections.palette) > MAX_PALETTE_COLORS {
		return convertible_error_make(
			"'" + TEXT_OVERRIDE_COLORS + "' supports at most three distinct indices across the layer and its sections",
			context.temp_allocator,
		)
	}
	return nil
}

// The color of the palette entry whose coverage is in `channel`; black for an
// unused one. Paint rows and coverage masks use the same sorted key order.
// Borrows `self`.
@(require_results)
symbol_paint_properties_palette_color :: proc(
	self: ^Symbol_Paint_Properties(.Possibly_Evaluated),
	channel: int,
) -> ^Evaluated(Color) {
	color, found := slice.get_ptr(sorted_map_values(&self.text_override_colors.entries), channel)
	return color if found else &unused_palette_color
}

// Never written.
@(private = "file")
unused_palette_color: Evaluated(Color) = COLOR_BLACK

// `value` with a `format-section-override` of the property or palette entry
// `key`: a section's color wherever it supplies one. Returns memory from
// `allocator`; free it with `property_value_destroy`.
@(private, require_results)
format_section_override :: proc(
	value: ^Property_Value(Color),
	key: string,
	allocator := context.allocator,
) -> Property_Value(Color) {
	default: Override_Default
	switch &v in value {
	case Property_Value_Undefined:
	case Color:
		default = v
	case Property_Expression(Color):
		default = Override_Default_Expression {
			expression            = v.base.expression,
			captured_global_state = v.base.captured_global_state,
		}
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	override := shared_expr_create(format_section_override_expr_make(default, key), allocator)
	return property_expression_make(Color, override, allocator)
}
