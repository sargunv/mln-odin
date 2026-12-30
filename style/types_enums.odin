package mln_style

// The enums of the style's string values: each member has a name in a style, and a style property may have
// the type. The members are in the order of their wire indices, and the zero value is the default.

import "base:intrinsics"
import "core:slice"
import "core:strings"
import mln_wire "mln:wire"

// Style properties with the same values share one enum through aliases (`Raster_Resampling_Type`,
// `Circle_Pitch_Scale_Type`), so that generic property code is instantiated once per distinct set of values.

// Any of this file's enums. The `style_enum_*` procs take them all.
Style_Enum :: union {
	Visibility_Type,
	Line_Cap_Type,
	Line_Join_Type,
	Layer_Blend_Type,
	Resampling_Type,
	Heatmap_Geometry_Mode_Type,
	Hillshade_Method_Type,
	Fill_Extrusion_Roof_Shape_Type,
	Fill_Extrusion_Roof_Orientation_Type,
	Translate_Anchor_Type,
	Light_Anchor_Type,
	Symbol_Placement_Type,
	Height_Mode,
	Symbol_Z_Order_Type,
	Alignment_Type,
	Text_Rotation_Alignment_Type,
	Text_Justify_Type,
	Symbol_Anchor_Type,
	Text_Transform_Type,
	Icon_Text_Fit_Type,
	Icon_Overlap_Type,
	Vertical_Align,
	Text_Writing_Mode_Type,
}

// The names of `E`'s members in a style.
@(private = "file")
style_enum_names :: proc($E: typeid) -> []string where intrinsics.type_is_variant_of(Style_Enum, E) {
	when E == Visibility_Type {
		return slice.enumerated_array(&visibility_type_names)
	} else when E == Line_Cap_Type {
		return slice.enumerated_array(&line_cap_type_names)
	} else when E == Line_Join_Type {
		return slice.enumerated_array(&line_join_type_names)
	} else when E == Layer_Blend_Type {
		return slice.enumerated_array(&layer_blend_type_names)
	} else when E == Resampling_Type {
		return slice.enumerated_array(&resampling_type_names)
	} else when E == Heatmap_Geometry_Mode_Type {
		return slice.enumerated_array(&heatmap_geometry_mode_type_names)
	} else when E == Hillshade_Method_Type {
		return slice.enumerated_array(&hillshade_method_type_names)
	} else when E == Fill_Extrusion_Roof_Shape_Type {
		return slice.enumerated_array(&fill_extrusion_roof_shape_type_names)
	} else when E == Fill_Extrusion_Roof_Orientation_Type {
		return slice.enumerated_array(&fill_extrusion_roof_orientation_type_names)
	} else when E == Translate_Anchor_Type {
		return slice.enumerated_array(&translate_anchor_type_names)
	} else when E == Light_Anchor_Type {
		return slice.enumerated_array(&light_anchor_type_names)
	} else when E == Symbol_Placement_Type {
		return slice.enumerated_array(&symbol_placement_type_names)
	} else when E == Height_Mode {
		return slice.enumerated_array(&height_mode_names)
	} else when E == Symbol_Z_Order_Type {
		return slice.enumerated_array(&symbol_z_order_type_names)
	} else when E == Alignment_Type {
		return slice.enumerated_array(&alignment_type_names)
	} else when E == Text_Rotation_Alignment_Type {
		return slice.enumerated_array(&text_rotation_alignment_type_names)
	} else when E == Text_Justify_Type {
		return slice.enumerated_array(&text_justify_type_names)
	} else when E == Symbol_Anchor_Type {
		return slice.enumerated_array(&symbol_anchor_type_names)
	} else when E == Text_Transform_Type {
		return slice.enumerated_array(&text_transform_type_names)
	} else when E == Icon_Text_Fit_Type {
		return slice.enumerated_array(&icon_text_fit_type_names)
	} else when E == Icon_Overlap_Type {
		return slice.enumerated_array(&icon_overlap_type_names)
	} else when E == Vertical_Align {
		return slice.enumerated_array(&vertical_align_names)
	} else when E == Text_Writing_Mode_Type {
		return slice.enumerated_array(&text_writing_mode_type_names)
	}
}

@(private = "file")
style_enum_find :: proc($E: typeid, name: string) -> (value: E, ok: bool) {
	index := slice.linear_search(style_enum_names(E), name) or_return
	return E(index), true
}

// The value's name in a style.
@(require_results)
style_enum_name :: proc(self: $E) -> string where intrinsics.type_is_variant_of(Style_Enum, E) {
	return style_enum_names(E)[self]
}

// The value named `name`.
style_enum_from_name :: proc(
	$E: typeid,
	name: string,
) -> (
	value: E,
	err: Parse_Enum_Error,
) where intrinsics.type_is_variant_of(Style_Enum, E) {
	found, ok := style_enum_find(E, name)
	return found, .None if ok else .Invalid
}

// The member's index.
// impl(Wire)
style_enum_write :: proc(self: ^$E, w: ^mln_wire.Writer) where intrinsics.type_is_variant_of(Style_Enum, E) {
	mln_wire.write_tag(w, u32(self^))
}

// Fails on an index past the last member.
// impl(Wire)
style_enum_read :: proc(
	$E: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: E,
	ok: bool,
) where intrinsics.type_is_variant_of(Style_Enum, E) {
	tag := mln_wire.reader_tag(r) or_return
	if int(tag) >= len(E) {
		mln_wire.reader_fail_tag(r)
		return
	}
	return E(tag), true
}

// The value doesn't interpolate: the result is `self`.
// impl(Interpolate)
@(require_results)
style_enum_interpolate :: proc(self, _to: $E, _t: f64) -> E where intrinsics.type_is_variant_of(Style_Enum, E) {
	return self
}

// The value's name. Returns memory from `allocator`; free it with `feature_value_destroy`.
// impl(ValueFactory)
@(private)
style_enum_make_value :: proc(
	self: ^$E,
	allocator := context.allocator,
) -> Feature_Value where intrinsics.type_is_variant_of(Style_Enum, E) {
	return strings.clone(style_enum_name(self^), allocator)
}

// impl(ValueConverter)
style_enum_interpolated :: proc($E: typeid) -> bool where intrinsics.type_is_variant_of(Style_Enum, E) {
	return false
}

// `Type_String`. Returns memory from `allocator`; free it with `type_destroy`.
// impl(ValueConverter)
style_enum_expression_type :: proc(
	$E: typeid,
	allocator := context.allocator,
) -> Type where intrinsics.type_is_variant_of(Style_Enum, E) {
	return Type_String{}
}

// The value `expression` names; not ok when it names none.
// impl(ValueConverter)
style_enum_evaluate :: proc(
	$E: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: E,
	ok: bool,
) where intrinsics.type_is_variant_of(Style_Enum, E) {
	string_type := Type(Type_String{})
	if !expr_has_type(expression, &string_type) {
		value, err := expr_evaluate(expression, context_, context.temp_allocator)
		if err != nil {
			return
		}
		// A value in temp memory can still hold strong references.
		defer expression_value_destroy(&value, context.temp_allocator)
		return style_enum_from_expression_value(E, &value, allocator)
	}
	name, err := expr_eval_str(expression, context_)
	if err != nil {
		return
	}
	return style_enum_find(E, name)
}

// The value's name. Returns memory from `allocator`; free it with `expression_value_destroy`.
// impl(ValueConverter)
style_enum_to_expression_value :: proc(
	self: ^$E,
	allocator := context.allocator,
) -> Expression_Value where intrinsics.type_is_variant_of(Style_Enum, E) {
	return strings.clone(style_enum_name(self^), allocator)
}

// impl(ValueConverter)
style_enum_from_expression_value :: proc(
	$E: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: E,
	ok: bool,
) where intrinsics.type_is_variant_of(Style_Enum, E) {
	name := value.(string) or_return
	return style_enum_find(E, name)
}

// The value that `value`'s string names. A roof with a name that isn't one of the spec's has the default
// value, so that a style with a value of a later spec still draws; else says why there is none in `error`.
// impl(Converter)
style_enum_convert :: proc(
	$E: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: E,
	ok: bool,
) where intrinsics.type_is_variant_of(Style_Enum, E) {
	name, is_string := convertible_to_string(value, context.temp_allocator)
	if !is_string {
		convertible_error_set(error, "value must be a string")
		return
	}
	result, ok = style_enum_find(E, name)
	when E == Fill_Extrusion_Roof_Shape_Type || E == Fill_Extrusion_Roof_Orientation_Type {
		return result, true
	} else {
		if !ok {
			convertible_error_set(error, "value must be a valid enumeration value")
		}
		return
	}
}

// derive(Debug)
Visibility_Type :: enum u8 {
	Visible,
	None,
}

@(private = "file", rodata)
visibility_type_names := [Visibility_Type]string {
	.Visible = "visible",
	.None    = "none",
}

Line_Cap_Type :: enum u8 {
	Round,
	Butt,
	Square,
}

@(private = "file", rodata)
line_cap_type_names := [Line_Cap_Type]string {
	.Round  = "round",
	.Butt   = "butt",
	.Square = "square",
}

Line_Join_Type :: enum u8 {
	Miter,
	Bevel,
	Round,
}

@(private = "file", rodata)
line_join_type_names := [Line_Join_Type]string {
	.Miter = "miter",
	.Bevel = "bevel",
	.Round = "round",
}

// How a layer composites onto what's drawn beneath it: `*-layer-blend`.
// derive(Debug)
Layer_Blend_Type :: enum u8 {
	Normal,
	Multiply,
	Color,
	Luminosity,
	Plus_Lighter,
	Screen,
	Overlay,
	Difference,
	Exclusion,
	Soft_Light,
	Hard_Light,
	Darken,
	Lighten,
	Color_Dodge,
	Color_Burn,
	Hue,
	Saturation,
}

@(private = "file", rodata)
layer_blend_type_names := [Layer_Blend_Type]string {
	.Normal       = "normal",
	.Multiply     = "multiply",
	.Color        = "color",
	.Luminosity   = "luminosity",
	.Plus_Lighter = "plus-lighter",
	.Screen       = "screen",
	.Overlay      = "overlay",
	.Difference   = "difference",
	.Exclusion    = "exclusion",
	.Soft_Light   = "soft-light",
	.Hard_Light   = "hard-light",
	.Darken       = "darken",
	.Lighten      = "lighten",
	.Color_Dodge  = "color-dodge",
	.Color_Burn   = "color-burn",
	.Hue          = "hue",
	.Saturation   = "saturation",
}

Resampling_Type :: enum u8 {
	Linear,
	Nearest,
}

@(private = "file", rodata)
resampling_type_names := [Resampling_Type]string {
	.Linear  = "linear",
	.Nearest = "nearest",
}

Raster_Resampling_Type :: Resampling_Type

// `heatmap-geometry-mode`: the most a line or a polygon is spread out as.
Heatmap_Geometry_Mode_Type :: enum u8 {
	// Every vertex as a point.
	Point,
	// Lines and polygon outlines along their length.
	Line,
	// Lines along their length, and polygons over their area.
	Polygon,
}

@(private = "file", rodata)
heatmap_geometry_mode_type_names := [Heatmap_Geometry_Mode_Type]string {
	.Point   = "point",
	.Line    = "line",
	.Polygon = "polygon",
}

Hillshade_Method_Type :: enum u8 {
	Standard,
	Combined,
	Igor,
	Multidirectional,
	Basic,
}

@(private = "file", rodata)
hillshade_method_type_names := [Hillshade_Method_Type]string {
	.Standard         = "standard",
	.Combined         = "combined",
	.Igor             = "igor",
	.Multidirectional = "multidirectional",
	.Basic            = "basic",
}

// A roof shape that isn't one of the spec's is a flat roof, so that a style
// with a shape of a later spec still draws.
// derive(Debug)
Fill_Extrusion_Roof_Shape_Type :: enum u8 {
	Flat,
	Skillion,
	Gabled,
	Hipped,
	Half_Hipped,
	Pyramidal,
	Mansard,
	Gambrel,
	Saltbox,
	Round,
	Dome,
	Side_Hipped,
	Side_Half_Hipped,
	Double_Saltbox,
	Quadruple_Saltbox,
	Cone,
	Onion,
}

// The shapes that only styles with experimental features read; the others
// have `Flat` in their place.
@(private)
EXPERIMENTAL_ROOF_SHAPES :: bit_set[Fill_Extrusion_Roof_Shape_Type] {
	.Side_Hipped,
	.Side_Half_Hipped,
	.Double_Saltbox,
	.Quadruple_Saltbox,
	.Cone,
	.Onion,
}

@(private = "file", rodata)
fill_extrusion_roof_shape_type_names := [Fill_Extrusion_Roof_Shape_Type]string {
	.Flat              = "flat",
	.Skillion          = "skillion",
	.Gabled            = "gabled",
	.Hipped            = "hipped",
	.Half_Hipped       = "half_hipped",
	.Pyramidal         = "pyramidal",
	.Mansard           = "mansard",
	.Gambrel           = "gambrel",
	.Saltbox           = "saltbox",
	.Round             = "round",
	.Dome              = "dome",
	.Side_Hipped       = "side_hipped",
	.Side_Half_Hipped  = "side_half_hipped",
	.Double_Saltbox    = "double_saltbox",
	.Quadruple_Saltbox = "quadruple_saltbox",
	.Cone              = "cone",
	.Onion             = "onion",
}

// How a roof ridge is oriented relative to its footprint when
// `fill-extrusion-roof-direction` is omitted. Unknown values fall back to
// `along`.
Fill_Extrusion_Roof_Orientation_Type :: enum u8 {
	Along,
	Across,
}

@(private = "file", rodata)
fill_extrusion_roof_orientation_type_names := [Fill_Extrusion_Roof_Orientation_Type]string {
	.Along  = "along",
	.Across = "across",
}

Translate_Anchor_Type :: enum u8 {
	Map,
	Viewport,
}

@(private = "file", rodata)
translate_anchor_type_names := [Translate_Anchor_Type]string {
	.Map      = "map",
	.Viewport = "viewport",
}

Circle_Pitch_Scale_Type :: Translate_Anchor_Type

Hillshade_Illumination_Anchor_Type :: Translate_Anchor_Type

// Coordinate frame that the style's directional `light` is anchored to.
Light_Anchor_Type :: enum u8 {
	// Aligned to the map's local compass (north and zenith at the center).
	Map,
	// Aligned to the viewport's rotation.
	Viewport,
	// Experimental: fixed in Earth's 3D planetary frame (subsolar direction
	// referenced at 0°N, 0°E), independent of camera position and rotation.
	Planet,
}

@(private = "file", rodata)
light_anchor_type_names := [Light_Anchor_Type]string {
	.Map      = "map",
	.Viewport = "viewport",
	.Planet   = "org.maplibre.mlnrs:planet",
}

Symbol_Placement_Type :: enum u8 {
	Point,
	Line,
	Line_Center,
}

@(private = "file", rodata)
symbol_placement_type_names := [Symbol_Placement_Type]string {
	.Point       = "point",
	.Line        = "line",
	.Line_Center = "line-center",
}

// What a height in meters is measured from.
Height_Mode :: enum u8 {
	// The terrain beneath the position, or zero without terrain.
	Ground,
	// Zero, independently of the terrain.
	Absolute,
}

@(private = "file", rodata)
height_mode_names := [Height_Mode]string {
	.Ground   = "ground",
	.Absolute = "absolute",
}

// What `symbol-height-offset` is measured from.
Symbol_Height_Anchor_Type :: Height_Mode

Symbol_Z_Order_Type :: enum u8 {
	Auto,
	Viewport_Y,
	Source,
}

@(private = "file", rodata)
symbol_z_order_type_names := [Symbol_Z_Order_Type]string {
	.Auto       = "auto",
	.Viewport_Y = "viewport-y",
	.Source     = "source",
}

Alignment_Type :: enum u8 {
	Map,
	Viewport,
	Auto,
}

@(private = "file", rodata)
alignment_type_names := [Alignment_Type]string {
	.Map      = "map",
	.Viewport = "viewport",
	.Auto     = "auto",
}

// `text-rotation-alignment`: `Alignment_Type` plus `viewport-glyph`, which
// places line labels' glyphs along the line but keeps each one level with
// the viewport.
Text_Rotation_Alignment_Type :: enum u8 {
	Map,
	Viewport,
	Viewport_Glyph,
	Auto,
}

@(private = "file", rodata)
text_rotation_alignment_type_names := [Text_Rotation_Alignment_Type]string {
	.Map            = "map",
	.Viewport       = "viewport",
	.Viewport_Glyph = "viewport-glyph",
	.Auto           = "auto",
}

Text_Justify_Type :: enum u8 {
	Auto,
	Center,
	Left,
	Right,
}

@(private = "file", rodata)
text_justify_type_names := [Text_Justify_Type]string {
	.Auto   = "auto",
	.Center = "center",
	.Left   = "left",
	.Right  = "right",
}

// derive(Debug)
Symbol_Anchor_Type :: enum u8 {
	Center,
	Left,
	Right,
	Top,
	Bottom,
	Top_Left,
	Top_Right,
	Bottom_Left,
	Bottom_Right,
}

@(private = "file", rodata)
symbol_anchor_type_names := [Symbol_Anchor_Type]string {
	.Center       = "center",
	.Left         = "left",
	.Right        = "right",
	.Top          = "top",
	.Bottom       = "bottom",
	.Top_Left     = "top-left",
	.Top_Right    = "top-right",
	.Bottom_Left  = "bottom-left",
	.Bottom_Right = "bottom-right",
}

Text_Variable_Anchor_Type :: Symbol_Anchor_Type

Text_Transform_Type :: enum u8 {
	None,
	Uppercase,
	Lowercase,
}

@(private = "file", rodata)
text_transform_type_names := [Text_Transform_Type]string {
	.None      = "none",
	.Uppercase = "uppercase",
	.Lowercase = "lowercase",
}

Icon_Text_Fit_Type :: enum u8 {
	None,
	Both,
	Width,
	Height,
}

@(private = "file", rodata)
icon_text_fit_type_names := [Icon_Text_Fit_Type]string {
	.None   = "none",
	.Both   = "both",
	.Width  = "width",
	.Height = "height",
}

// The `icon-overlap` and `text-overlap` layout properties.
Icon_Overlap_Type :: enum u8 {
	// The property isn't set: `icon-allow-overlap` or `text-allow-overlap`
	// decides instead.
	Undefined,
	// Hidden when it collides with any symbol placed before it.
	Never,
	// Shown even when it collides with symbols placed before it.
	Always,
	// Hidden only when it collides with a symbol placed before it with
	// `Never`.
	Cooperative,
}

@(private = "file", rodata)
icon_overlap_type_names := [Icon_Overlap_Type]string {
	.Undefined   = "undefined",
	.Never       = "never",
	.Always      = "always",
	.Cooperative = "cooperative",
}

Text_Overlap_Type :: Icon_Overlap_Type

// The `vertical-align` option of a `format` section: where a text or image
// section sits in a line that's taller than it.
// derive(Debug)
Vertical_Align :: enum u8 {
	// On the line's baseline.
	Bottom,
	Center,
	Top,
}

@(private = "file", rodata)
vertical_align_names := [Vertical_Align]string {
	.Bottom = "bottom",
	.Center = "center",
	.Top    = "top",
}

Text_Writing_Mode_Type :: enum u8 {
	Horizontal,
	Vertical,
}

@(private = "file", rodata)
text_writing_mode_type_names := [Text_Writing_Mode_Type]string {
	.Horizontal = "horizontal",
	.Vertical   = "vertical",
}
