#+test
#+private file
package mln_style

import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

@(test)
types__enums__tests__visibility_parses_and_prints_its_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	visible, visible_err := style_enum_from_name(Visibility_Type, "visible")
	testing.expect(t, visible_err == .None && visible == .Visible)
	none, none_err := style_enum_from_name(Visibility_Type, "none")
	testing.expect(t, none_err == .None && none == .None)
	_, hidden_err := style_enum_from_name(Visibility_Type, "hidden")
	testing.expect_value(t, hidden_err, Parse_Enum_Error.Invalid)
	testing.expect_value(t, style_enum_name(Visibility_Type.None), "none")
}

@(test)
types__enums__tests__anchors_parse_and_print_their_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	bottom_right, bottom_right_err := style_enum_from_name(Symbol_Anchor_Type, "bottom-right")
	testing.expect(t, bottom_right_err == .None && bottom_right == .Bottom_Right)
	testing.expect_value(t, style_enum_name(Text_Variable_Anchor_Type.Top_Left), "top-left")
}

@(test)
types__enums__tests__aliased_enums_share_parsing_and_wire_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `Raster_Resampling_Type` is `Resampling_Type`.
	nearest, nearest_err := style_enum_from_name(Resampling_Type, "nearest")
	testing.expect(t, nearest_err == .None && nearest == Raster_Resampling_Type.Nearest)
	testing.expect_value(t, Raster_Resampling_Type.Nearest, Resampling_Type.Nearest)
	viewport, viewport_err := style_enum_from_name(Light_Anchor_Type, "viewport")
	testing.expect(t, viewport_err == .None && viewport == .Viewport)
	planet, planet_err := style_enum_from_name(Light_Anchor_Type, "org.maplibre.mlnrs:planet")
	testing.expect(t, planet_err == .None && planet == .Planet)
	testing.expect_value(t, style_enum_name(Light_Anchor_Type.Planet), "org.maplibre.mlnrs:planet")
	testing.expect_value(t, Circle_Pitch_Scale_Type.Map, Translate_Anchor_Type.Map)
	testing.expect_value(t, Hillshade_Illumination_Anchor_Type.Viewport, Translate_Anchor_Type.Viewport)

	// Through this package's `wire_write` and `wire_read` groups, which hold
	// the enums' procs.
	saturation := Layer_Blend_Type.Saturation
	w := mln_wire.writer_make()
	wire_write(&saturation, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	if !testing.expect_value(t, err, nil) {
		return
	}
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, read_ok := wire_read(Layer_Blend_Type, &r)
	testing.expect(t, read_ok)
	testing.expect_value(t, len(r.bytes), 0)
	testing.expect_value(t, read, Layer_Blend_Type.Saturation)
}

// The members of `E` are, in order, the values named `names`, which it
// parses, prints and writes to the wire by their indices.
check_names :: proc($E: typeid, t: ^testing.T, names: []string, loc := #caller_location) {
	testing.expect_value(t, len(E), len(names), loc = loc)
	for name, i in names {
		value := E(i)
		testing.expect_value(t, style_enum_name(value), name, loc = loc)
		parsed, err := style_enum_from_name(E, name)
		testing.expectf(t, err == .None && parsed == value, "%s", name, loc = loc)
		w := mln_wire.writer_make(context.temp_allocator)
		wire_write(&value, &w)
		testing.expectf(t, len(w.bytes) == 1 && w.bytes[0] == u8(i), "%s", name, loc = loc)
		r := mln_wire.Reader {
			bytes = w.bytes[:],
		}
		read, ok := wire_read(E, &r)
		testing.expectf(t, ok && read == value, "%s", name, loc = loc)
	}
	r := mln_wire.Reader {
		bytes = []u8{u8(len(names))},
	}
	_, ok := wire_read(E, &r)
	testing.expect(t, !ok && mln_wire.reader_error(&r) == "unknown variant", loc = loc)
	_, err := style_enum_from_name(E, "")
	testing.expect_value(t, err, Parse_Enum_Error.Invalid, loc = loc)
}

// The property traits of `E`, whose first member an unknown name converts to
// when `falls_back`.
check_property :: proc($E: typeid, t: ^testing.T, falls_back: bool, loc := #caller_location) {
	testing.expect(t, !value_converter_interpolated(E), loc = loc)
	type := value_converter_expression_type(E, context.temp_allocator)
	testing.expect(t, type_is(&type, Type_String), loc = loc)
	first, last := E(0), max(E)
	testing.expect_value(t, interpolate(last, first, 0.75), last, loc = loc)
	zoom := Evaluation_Context {
		zoom = 0.0,
	}
	for value in E {
		value := value
		made := value_factory_make_value(&value, context.temp_allocator)
		testing.expect_value(t, made.(string) or_else "", style_enum_name(value), loc = loc)
		text := value_converter_to_expression_value(&value, context.temp_allocator)
		testing.expect_value(t, text.(string) or_else "", style_enum_name(value), loc = loc)
		from, from_ok := value_converter_from_expression_value(E, &text, context.temp_allocator)
		testing.expect(t, from_ok && from == value, loc = loc)
		literal := expr_literal(text)
		evaluated, evaluated_ok := value_converter_evaluate(E, &literal, &zoom, context.temp_allocator)
		testing.expect(t, evaluated_ok && evaluated == value, loc = loc)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		convertible := convertible_from_t(&made)
		converted, converted_ok := converter_convert(E, &convertible, &error)
		testing.expect(t, converted_ok && converted == value && error.message == "", loc = loc)
	}

	unknown, number := Expression_Value("no such name"), Expression_Value(f64(1))
	_, ok := value_converter_from_expression_value(E, &unknown, context.temp_allocator)
	testing.expect(t, !ok, loc = loc)
	_, ok = value_converter_from_expression_value(E, &number, context.temp_allocator)
	testing.expect(t, !ok, loc = loc)

	error: Convertible_Error
	defer convertible_error_destroy(&error)
	unknown_json, number_json := Feature_Value("no such name"), Feature_Value(f64(1))
	convertible := convertible_from_t(&unknown_json)
	converted: E
	converted, ok = converter_convert(E, &convertible, &error)
	testing.expect_value(t, ok, falls_back, loc = loc)
	testing.expect_value(t, converted, first, loc = loc)
	testing.expect_value(t, error.message, "" if falls_back else "value must be a valid enumeration value", loc = loc)
	convertible = convertible_from_t(&number_json)
	_, ok = converter_convert(E, &convertible, &error)
	testing.expect(t, !ok && error.message == "value must be a string", loc = loc)
}

// Every enum's names in order, and what the `style_enum_*` procs make of them.
@(test)
port__types__enums__every_enum_has_rusts_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_names(Visibility_Type, t, {"visible", "none"})
	check_property(Visibility_Type, t, falls_back = false)
	check_names(Line_Cap_Type, t, {"round", "butt", "square"})
	check_property(Line_Cap_Type, t, falls_back = false)
	check_names(Line_Join_Type, t, {"miter", "bevel", "round"})
	check_property(Line_Join_Type, t, falls_back = false)
	check_names(
		Layer_Blend_Type,
		t,
		{
			"normal",
			"multiply",
			"color",
			"luminosity",
			"plus-lighter",
			"screen",
			"overlay",
			"difference",
			"exclusion",
			"soft-light",
			"hard-light",
			"darken",
			"lighten",
			"color-dodge",
			"color-burn",
			"hue",
			"saturation",
		},
	)
	check_property(Layer_Blend_Type, t, falls_back = false)
	check_names(Resampling_Type, t, {"linear", "nearest"})
	check_property(Resampling_Type, t, falls_back = false)
	check_names(Heatmap_Geometry_Mode_Type, t, {"point", "line", "polygon"})
	check_property(Heatmap_Geometry_Mode_Type, t, falls_back = false)
	check_names(Hillshade_Method_Type, t, {"standard", "combined", "igor", "multidirectional", "basic"})
	check_property(Hillshade_Method_Type, t, falls_back = false)
	check_names(
		Fill_Extrusion_Roof_Shape_Type,
		t,
		{
			"flat",
			"skillion",
			"gabled",
			"hipped",
			"half_hipped",
			"pyramidal",
			"mansard",
			"gambrel",
			"saltbox",
			"round",
			"dome",
			"side_hipped",
			"side_half_hipped",
			"double_saltbox",
			"quadruple_saltbox",
			"cone",
			"onion",
		},
	)
	check_property(Fill_Extrusion_Roof_Shape_Type, t, falls_back = true)
	check_names(Fill_Extrusion_Roof_Orientation_Type, t, {"along", "across"})
	check_property(Fill_Extrusion_Roof_Orientation_Type, t, falls_back = true)
	check_names(Translate_Anchor_Type, t, {"map", "viewport"})
	check_property(Translate_Anchor_Type, t, falls_back = false)
	check_names(Light_Anchor_Type, t, {"map", "viewport", "org.maplibre.mlnrs:planet"})
	check_property(Light_Anchor_Type, t, falls_back = false)
	check_names(Symbol_Placement_Type, t, {"point", "line", "line-center"})
	check_property(Symbol_Placement_Type, t, falls_back = false)
	check_names(Symbol_Height_Anchor_Type, t, {"ground", "absolute"})
	check_property(Symbol_Height_Anchor_Type, t, falls_back = false)
	check_names(Symbol_Z_Order_Type, t, {"auto", "viewport-y", "source"})
	check_property(Symbol_Z_Order_Type, t, falls_back = false)
	check_names(Alignment_Type, t, {"map", "viewport", "auto"})
	check_property(Alignment_Type, t, falls_back = false)
	check_names(Text_Rotation_Alignment_Type, t, {"map", "viewport", "viewport-glyph", "auto"})
	check_property(Text_Rotation_Alignment_Type, t, falls_back = false)
	check_names(Text_Justify_Type, t, {"auto", "center", "left", "right"})
	check_property(Text_Justify_Type, t, falls_back = false)
	check_names(
		Symbol_Anchor_Type,
		t,
		{"center", "left", "right", "top", "bottom", "top-left", "top-right", "bottom-left", "bottom-right"},
	)
	check_property(Symbol_Anchor_Type, t, falls_back = false)
	check_names(Text_Transform_Type, t, {"none", "uppercase", "lowercase"})
	check_property(Text_Transform_Type, t, falls_back = false)
	check_names(Icon_Text_Fit_Type, t, {"none", "both", "width", "height"})
	check_property(Icon_Text_Fit_Type, t, falls_back = false)
	check_names(Icon_Overlap_Type, t, {"undefined", "never", "always", "cooperative"})
	check_property(Icon_Overlap_Type, t, falls_back = false)
	check_names(Vertical_Align, t, {"bottom", "center", "top"})
	check_names(Text_Writing_Mode_Type, t, {"horizontal", "vertical"})
	check_property(Text_Writing_Mode_Type, t, falls_back = false)
}

// `evaluate` of an expression whose type isn't known to be a string: the name
// it evaluates to, and none for another value or a failed evaluation.
@(test)
port__types__enums__evaluates_an_expression_of_any_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	json, json_err := serde_json.from_str(`["get", "k"]`, context.temp_allocator)
	testing.expect_value(t, json_err, nil)
	expression, parse_err := parse_expression(&json)
	defer support.arc_release(expression)
	if !testing.expect_value(t, parse_err, nil) {
		return
	}
	for value in ([]Feature_Value{"viewport", "no such name", f64(1)}) {
		feature := stub_geometry_tile_feature_make(property_map({{"k", value}}))
		defer stub_geometry_tile_feature_destroy(&feature)
		evaluation_context := Evaluation_Context {
			zoom    = 0.0,
			feature = &feature.geometry_tile_feature,
		}
		evaluated, ok := value_converter_evaluate(Alignment_Type, &expression.expr, &evaluation_context)
		name, _ := value.(string)
		testing.expectf(t, ok == (name == "viewport"), "%v", value)
		testing.expectf(t, !ok || evaluated == .Viewport, "%v", value)
	}
	no_feature := Evaluation_Context {
		zoom = 0.0,
	}
	_, ok := value_converter_evaluate(Alignment_Type, &expression.expr, &no_feature)
	testing.expect(t, !ok)
}
