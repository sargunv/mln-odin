// Two style expressions of colors:
//
// - `Mix_Color_Plugin` (`org.maplibre.mlnrs.plugin.mix-color`) blends two
//   colors.
// - `Contrast_Color_Plugin` (`org.maplibre.mlnrs.plugin.contrast-color`) picks
//   black or white, or the candidate of higher contrast, for an opaque
//   background, by the contrast ratio of WCAG 2.1.
//
// They are built solely on the plugin SDK, so they register alike on an
// in-process registry and over the C plugin ABI.
package mln_plugins_color_expressions

import "base:runtime"
import "core:math"
import "core:slice"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// Style expression name for `Mix_Color_Plugin`.
MIX_COLOR_EXPRESSION :: "org.maplibre.mlnrs.plugin.mix-color"

// Style expression name for `Contrast_Color_Plugin`.
CONTRAST_COLOR_EXPRESSION :: "org.maplibre.mlnrs.plugin.contrast-color"

// `["org.maplibre.mlnrs.plugin.mix-color", colorA, colorB, t] -> color`.
//
// Linearly blends two straight-RGBA colors with `t` clamped to `[0, 1]`.
Mix_Color_Plugin :: struct {}

// The type of `Mix_Color_Plugin`, which `register` adds. It owns nothing, so
// `destroy` is nil.
@(rodata)
mix_color_plugin_type := mln_plugin.Expression_Plugin_Type(Mix_Color_Plugin) {
	name      = MIX_COLOR_EXPRESSION,
	overloads = mix_color_plugin_overloads,
	evaluate  = mix_color_plugin_evaluate,
}

// Returns memory from `allocator`; the caller frees each descriptor with
// `expr_overload_desc_destroy`, then the array.
@(private = "file")
mix_color_plugin_overloads :: proc(
	plugin: ^Mix_Color_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	overloads := make([dynamic]mln_plugin.Expr_Overload_Desc, 0, 1, allocator)
	params := slice.clone_to_dynamic(
		[]mln_plugin.Expr_Type {
			mln_plugin.Expr_Type_Color{},
			mln_plugin.Expr_Type_Color{},
			mln_plugin.Expr_Type_Number{},
		},
		allocator,
	)
	append(&overloads, mln_plugin.Expr_Overload_Desc{params = params, result = mln_plugin.Expr_Type_Color{}})
	return overloads[:]
}

// The error text is a constant.
@(private = "file")
mix_color_plugin_evaluate :: proc(
	plugin: ^Mix_Color_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	MISMATCH :: "org.maplibre.mlnrs.plugin.mix-color expects (color, color, number)"
	if len(args) != 3 {
		return {}, MISMATCH
	}
	a, a_ok := args[0].(mln_plugin.Color)
	b, b_ok := args[1].(mln_plugin.Color)
	factor, factor_ok := args[2].(f64)
	if !a_ok || !b_ok || !factor_ok {
		return {}, MISMATCH
	}
	if !support.is_finite(factor) {
		return {}, "org.maplibre.mlnrs.plugin.mix-color factor must be finite"
	}
	t := f32(support.clamp_nan(factor, 0.0, 1.0))
	inv := 1.0 - t
	return mln_plugin.Color{a.r * inv + b.r * t, a.g * inv + b.g * t, a.b * inv + b.b * t, a.a * inv + b.a * t}, nil
}

// `["org.maplibre.mlnrs.plugin.contrast-color", bg]` / `["org.maplibre.mlnrs.plugin.contrast-color", bg, a, b] -> color`.
//
// Picks the color with the higher WCAG 2.1 contrast ratio against an opaque
// background `bg`. Translucent candidates are alpha-composited over `bg`
// (after clamping extended-sRGB channels to `[0, 1]`, matching renderer
// premultiplication) before scoring.
Contrast_Color_Plugin :: struct {}

// The type of `Contrast_Color_Plugin`, which `register` adds. It owns nothing,
// so `destroy` is nil.
@(rodata)
contrast_color_plugin_type := mln_plugin.Expression_Plugin_Type(Contrast_Color_Plugin) {
	name      = CONTRAST_COLOR_EXPRESSION,
	overloads = contrast_color_plugin_overloads,
	evaluate  = contrast_color_plugin_evaluate,
}

// Returns memory from `allocator`; the caller frees each descriptor with
// `expr_overload_desc_destroy`, then the array.
@(private = "file")
contrast_color_plugin_overloads :: proc(
	plugin: ^Contrast_Color_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	overloads := make([dynamic]mln_plugin.Expr_Overload_Desc, 0, 2, allocator)
	background := slice.clone_to_dynamic([]mln_plugin.Expr_Type{mln_plugin.Expr_Type_Color{}}, allocator)
	append(&overloads, mln_plugin.Expr_Overload_Desc{params = background, result = mln_plugin.Expr_Type_Color{}})
	candidates := slice.clone_to_dynamic(
		[]mln_plugin.Expr_Type {
			mln_plugin.Expr_Type_Color{},
			mln_plugin.Expr_Type_Color{},
			mln_plugin.Expr_Type_Color{},
		},
		allocator,
	)
	append(&overloads, mln_plugin.Expr_Overload_Desc{params = candidates, result = mln_plugin.Expr_Type_Color{}})
	return overloads[:]
}

// The error text is a constant.
@(private = "file")
contrast_color_plugin_evaluate :: proc(
	plugin: ^Contrast_Color_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	switch {
	case overload_index == 0 && len(args) == 1:
		bg := args[0].(mln_plugin.Color) or_break
		if bg.a < 1.0 {
			return {}, "org.maplibre.mlnrs.plugin.contrast-color background must be opaque"
		}
		black := contrast_ratio(bg, mln_plugin.COLOR_BLACK)
		white := contrast_ratio(bg, mln_plugin.COLOR_WHITE)
		return mln_plugin.COLOR_WHITE if white >= black else mln_plugin.COLOR_BLACK, nil
	case overload_index == 1 && len(args) == 3:
		bg := args[0].(mln_plugin.Color) or_break
		a := args[1].(mln_plugin.Color) or_break
		b := args[2].(mln_plugin.Color) or_break
		if bg.a < 1.0 {
			return {}, "org.maplibre.mlnrs.plugin.contrast-color background must be opaque"
		}
		ra := contrast_ratio(bg, composite_over(a, bg))
		rb := contrast_ratio(bg, composite_over(b, bg))
		return a if ra >= rb else b, nil
	}
	return {}, "org.maplibre.mlnrs.plugin.contrast-color expects (color) or (color, color, color)"
}

// WCAG 2.1 relative luminance for an sRGB color.
@(private = "file")
relative_luminance :: proc(c_: mln_plugin.Color) -> f64 {
	channel :: proc(channel_value: f32) -> f64 {
		v := f64(support.clamp_nan(channel_value, 0.0, 1.0))
		return v / 12.92 if v <= 0.03928 else math.pow((v + 0.055) / 1.055, 2.4)
	}
	return 0.2126 * channel(c_.r) + 0.7152 * channel(c_.g) + 0.0722 * channel(c_.b)
}

// Composites straight-RGBA `fg` over opaque `bg` after clipping extended-sRGB
// channels to `[0, 1]` (matching renderer premultiplication) so translucent
// candidates are scored by their actual rendered color.
@(private = "file")
composite_over :: proc(fg: mln_plugin.Color, bg: mln_plugin.Color) -> mln_plugin.Color {
	a := support.clamp_nan(fg.a, 0.0, 1.0)
	inv := 1.0 - a
	return {
		support.clamp_nan(fg.r, 0.0, 1.0) * a + support.clamp_nan(bg.r, 0.0, 1.0) * inv,
		support.clamp_nan(fg.g, 0.0, 1.0) * a + support.clamp_nan(bg.g, 0.0, 1.0) * inv,
		support.clamp_nan(fg.b, 0.0, 1.0) * a + support.clamp_nan(bg.b, 0.0, 1.0) * inv,
		1.0,
	}
}

@(private = "file")
contrast_ratio :: proc(a: mln_plugin.Color, b: mln_plugin.Color) -> f64 {
	la := relative_luminance(a)
	lb := relative_luminance(b)
	hi, lo := lb, la
	if la >= lb {
		hi, lo = la, lb
	}
	return (hi + 0.05) / (lo + 0.05)
}

// Registers `Mix_Color_Plugin` and `Contrast_Color_Plugin` on `registrar`.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> (err: mln_plugin.Error) {
	mln_plugin.plugin_registrar_add_expression_plugin(registrar, Mix_Color_Plugin{}, &mix_color_plugin_type) or_return
	return mln_plugin.plugin_registrar_add_expression_plugin(
		registrar,
		Contrast_Color_Plugin{},
		&contrast_color_plugin_type,
	)
}
