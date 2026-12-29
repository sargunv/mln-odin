package mln_plugins_debug_overlays

import "base:runtime"
import "core:math"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// Style expression name for `Tile_Debug_Color_Plugin`.
TILE_DEBUG_COLOR_EXPRESSION :: "org.maplibre.mlnrs.plugin.tile-debug-color"

// `["org.maplibre.mlnrs.plugin.tile-debug-color"]` / `["org.maplibre.mlnrs.plugin.tile-debug-color", alpha] -> color`
// (`TILE` capability).
//
// Produces a deterministic per-tile color hashed from canonical `(z, x, y)`.
Tile_Debug_Color_Plugin :: struct {}

// The type of `Tile_Debug_Color_Plugin`, which `register` adds. It owns
// nothing, so `destroy` is nil.
@(rodata)
tile_debug_color_plugin_type := mln_plugin.Expression_Plugin_Type(Tile_Debug_Color_Plugin) {
	name      = TILE_DEBUG_COLOR_EXPRESSION,
	overloads = tile_debug_color_plugin_overloads,
	evaluate  = tile_debug_color_plugin_evaluate,
}

// Returns memory from `allocator`; the caller frees each descriptor with
// `mln_plugin.expr_overload_desc_destroy`, then the array.
@(private = "file")
tile_debug_color_plugin_overloads :: proc(
	plugin: ^Tile_Debug_Color_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	alpha := make([dynamic]mln_plugin.Expr_Type, 0, 1, allocator)
	append(&alpha, mln_plugin.Expr_Type_Number{})
	overloads := make([dynamic]mln_plugin.Expr_Overload_Desc, 0, 2, allocator)
	append(
		&overloads,
		mln_plugin.Expr_Overload_Desc {
			params = make([dynamic]mln_plugin.Expr_Type, allocator),
			result = mln_plugin.Expr_Type_Color{},
			capabilities = {.Tile},
		},
		mln_plugin.Expr_Overload_Desc{params = alpha, result = mln_plugin.Expr_Type_Color{}, capabilities = {.Tile}},
	)
	return overloads[:]
}

// The error text is a constant.
@(private = "file")
tile_debug_color_plugin_evaluate :: proc(
	plugin: ^Tile_Debug_Color_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	MISMATCH :: "org.maplibre.mlnrs.plugin.tile-debug-color expects () or (number)"
	alpha := f32(1.0)
	switch {
	case overload_index == 0 && len(args) == 0:
	case overload_index == 1 && len(args) == 1:
		number, is_number := args[0].(f64)
		if !is_number {
			return {}, MISMATCH
		}
		if !support.is_finite(number) {
			return {}, "org.maplibre.mlnrs.plugin.tile-debug-color alpha must be finite"
		}
		alpha = f32(support.clamp_nan(number, 0.0, 1.0))
	case:
		return {}, MISMATCH
	}
	tile, ok := cx.tile.?
	if !ok {
		return {}, "org.maplibre.mlnrs.plugin.tile-debug-color requires canonical tile context"
	}
	// Mix (z, x, y) with splitmix64 so neighboring tiles get well-separated hues.
	h := (u64(tile.z) << 48) ~ (u64(tile.x) << 24) ~ u64(tile.y)
	h += 0x9E37_79B9_7F4A_7C15
	h = (h ~ (h >> 30)) * 0xBF58_476D_1CE4_E5B9
	h = (h ~ (h >> 27)) * 0x94D0_49BB_1331_11EB
	h ~= h >> 31

	hue := (f32(h & 0xFFFF) / 65536.0) * 6.0
	sat := f32(0.65)
	val := f32(0.85)
	c_ := val * sat
	x := c_ * (1.0 - abs(math.mod(hue, 2.0) - 1.0))
	m := val - c_
	r, g, b: f32
	switch support.saturating_cast(u32, hue) {
	case 0:
		r, g, b = c_, x, 0.0
	case 1:
		r, g, b = x, c_, 0.0
	case 2:
		r, g, b = 0.0, c_, x
	case 3:
		r, g, b = 0.0, x, c_
	case 4:
		r, g, b = x, 0.0, c_
	case:
		r, g, b = c_, 0.0, x
	}
	return mln_plugin.Color{r + m, g + m, b + m, alpha}, nil
}
