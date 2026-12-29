package mln_third_party_skrifa

// Metrics scaling.
//
// Uses the widths and blues computations to generate unscaled metrics for a
// given style/script.
//
// Then applies a scaling factor to those metrics, computes a potentially
// modified scale, and tags active blue zones.

// Computes unscaled metrics for the Latin writing system.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1134>
//
// Returns memory from `allocator`; free with
// `unscaled_style_metrics_destroy`.
@(private)
compute_unscaled_style_metrics :: proc(
	shaper: ^Shaper,
	style: ^Style_Class,
	quirks: Quirks_Mode,
	allocator := context.allocator,
) -> Unscaled_Style_Metrics {
	context_ := shaper.context_
	// We don't attempt to produce any metrics if we don't have a Unicode
	// cmap
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1146>
	if autohint_context_is_symbol(context_) {
		return {
			class_ix = u16(style.index),
			axes = {
				{
					dim = .Horizontal,
					widths = make(Unscaled_Widths, allocator),
					blues = make(Unscaled_Blues, allocator),
				},
				{dim = .Vertical, widths = make(Unscaled_Widths, allocator), blues = make(Unscaled_Blues, allocator)},
			},
		}
	}
	widths := compute_widths(shaper, style, quirks, allocator)
	blues := compute_unscaled_blues(shaper, style, allocator)
	digit_advance: Maybe(f32)
	digits_have_same_width := true
	for ch in '0' ..= '9' {
		glyph := autohint_context_map(context_, u32(ch)) or_continue
		advance := autohint_context_advance_width(context_, glyph) or_continue
		if digit_advance != nil && digit_advance != advance {
			digits_have_same_width = false
			break
		}
		digit_advance = advance
	}
	return {
		class_ix = u16(style.index),
		digits_have_same_width = digits_have_same_width,
		axes = {
			{dim = .Horizontal, blues = blues[0], width_metrics = widths[0].metrics, widths = widths[0].widths},
			{dim = .Vertical, blues = blues[1], width_metrics = widths[1].metrics, widths = widths[1].widths},
		},
	}
}

// Computes scaled metrics for the Latin writing system.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1491>
//
// Returns memory from `allocator`; free with `scaled_style_metrics_destroy`.
@(private)
scale_style_metrics :: proc(
	unscaled_metrics: ^Unscaled_Style_Metrics,
	scale: Scale,
	quirks: Quirks_Mode,
	allocator := context.allocator,
) -> Scaled_Style_Metrics {
	scale_axis_fn :=
		scale_default_axis_metrics if unscaled_style_metrics_style_class(unscaled_metrics).script.group == .Default else scale_cjk_axis_metrics
	scale := scale
	axes: [2]Scaled_Axis_Metrics
	for &axis, i in unscaled_metrics.axes {
		axes[i] = scale_axis_fn(axis.dim, axis.widths[:], axis.width_metrics, axis.blues[:], &scale, quirks, allocator)
	}
	return {scale = scale, axes = axes}
}

// Computes scaled metrics for a single axis.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1168>
//
// Returns memory from `allocator`; free with `scaled_axis_metrics_destroy`.
@(private = "file")
scale_default_axis_metrics :: proc(
	dim: Dimension,
	widths: []i32,
	width_metrics: Width_Metrics,
	blues: []Unscaled_Blue,
	scale: ^Scale,
	quirks: Quirks_Mode,
	allocator := context.allocator,
) -> Scaled_Axis_Metrics {
	axis := Scaled_Axis_Metrics {
		dim    = dim,
		widths = make(Scaled_Widths, allocator),
		blues  = make(Scaled_Blues, allocator),
	}
	if dim == .Horizontal {
		axis.scale = scale.x_scale
		axis.delta = scale.x_delta
	} else {
		axis.scale = scale.y_scale
		axis.delta = scale.y_delta
	}
	// Correct Y scale to optimize alignment
	for unscaled_blue in blues {
		if .Adjustment not_in unscaled_blue.zones {
			continue
		}
		scaled := fixed_mul(axis.scale, unscaled_blue.overshoot)
		fitted := (scaled + 40) &~ 63
		if scaled != fitted && dim == .Vertical {
			new_scale := fixed_mul_div(axis.scale, fitted, scaled)
			// Scaling should not adjust by more than 2 pixels
			max_height := scale.units_per_em
			for blue in blues {
				max_height = max(max_height, blue.ascender, -blue.descender)
			}
			dist := abs(fixed_mul(max_height, new_scale - axis.scale))
			dist &~= 127
			if dist == 0 {
				axis.scale = new_scale
				scale.y_scale = new_scale
			}
		}
		break
	}
	// Now scale the widths. FreeType ensures there is always at least one
	// width entry (the standard width), even if width extraction found none.
	axis.width_metrics = width_metrics
	if len(widths) == 0 && quirks == .Aot {
		scaled := fixed_mul(axis.scale, axis.width_metrics.standard_width)
		append(&axis.widths, Scaled_Width{scaled = scaled, fitted = scaled})
	} else {
		for unscaled_width in widths {
			scaled := fixed_mul(axis.scale, unscaled_width)
			append(&axis.widths, Scaled_Width{scaled = scaled, fitted = scaled})
		}
	}
	// Compute extra light property: this is a standard width that is
	// less than 5/8 pixels
	axis.width_metrics.is_extra_light = fixed_mul(axis.width_metrics.standard_width, axis.scale) < (32 + 8)
	if dim == .Vertical {
		// And scale the blue zones
		for unscaled_blue in blues {
			scaled_position := fixed_mul(axis.scale, unscaled_blue.position) + axis.delta
			scaled_overshoot := fixed_mul(axis.scale, unscaled_blue.overshoot) + axis.delta
			blue := Scaled_Blue {
				position = {scaled = scaled_position, fitted = scaled_position},
				overshoot = {scaled = scaled_overshoot, fitted = scaled_overshoot},
				zones = unscaled_blue.zones,
			}
			// Only activate blue zones less than 3/4 pixel tall
			dist := fixed_mul(unscaled_blue.position - unscaled_blue.overshoot, axis.scale)
			if -48 <= dist && dist <= 48 {
				delta := abs(dist)
				if delta < 32 {
					delta = 0
				} else if delta < 48 {
					delta = 32
				} else {
					delta = 64
				}
				if dist < 0 {
					delta = -delta
				}
				blue.position.fitted = pix_round(blue.position.scaled)
				blue.overshoot.fitted = blue.position.fitted - delta
				blue.is_active = true
			}
			append(&axis.blues, blue)
		}
		// Use sub-top blue zone if it doesn't overlap with another
		// non-sub-top blue zone
		for &blue in axis.blues {
			if !blue_zones_is_sub_top(blue.zones) || !blue.is_active {
				continue
			}
			for blue2 in axis.blues {
				if blue_zones_is_sub_top(blue2.zones) || !blue2.is_active {
					continue
				}
				if blue2.position.fitted <= blue.overshoot.fitted && blue2.overshoot.fitted >= blue.position.fitted {
					blue.is_active = false
					break
				}
			}
		}
	}
	return axis
}

// Computes scaled metrics for a single axis for the CJK script group.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L661>
//
// Returns memory from `allocator`; free with `scaled_axis_metrics_destroy`.
@(private = "file")
scale_cjk_axis_metrics :: proc(
	dim: Dimension,
	widths: []i32,
	width_metrics: Width_Metrics,
	blues: []Unscaled_Blue,
	scale: ^Scale,
	_: Quirks_Mode,
	allocator := context.allocator,
) -> Scaled_Axis_Metrics {
	axis := Scaled_Axis_Metrics {
		dim    = dim,
		widths = make(Scaled_Widths, allocator),
		blues  = make(Scaled_Blues, allocator),
	}
	if dim == .Horizontal {
		axis.scale = scale.x_scale
		axis.delta = scale.x_delta
	} else {
		axis.scale = scale.y_scale
		axis.delta = scale.y_delta
	}
	axis_scale := axis.scale
	// Scale the blue zones
	for unscaled_blue in blues {
		position := fixed_mul(unscaled_blue.position, axis_scale) + axis.delta
		overshoot := fixed_mul(unscaled_blue.overshoot, axis_scale) + axis.delta
		blue := Scaled_Blue {
			position = {scaled = position, fitted = position},
			overshoot = {scaled = overshoot, fitted = overshoot},
			zones = unscaled_blue.zones,
		}
		// A blue zone is only active if it is less than 3/4 pixels tall
		dist := fixed_mul(unscaled_blue.position - unscaled_blue.overshoot, axis_scale)
		if -48 <= dist && dist <= 48 {
			blue.position.fitted = pix_round(blue.position.scaled)
			// For CJK, "overshoot" is actually undershoot
			delta1 := fixed_div(blue.position.fitted, axis_scale) - unscaled_blue.overshoot
			delta2 := fixed_mul(abs(delta1), axis_scale)
			delta2 = 0 if delta2 < 32 else pix_round(delta2)
			if delta1 < 0 {
				delta2 = -delta2
			}
			blue.overshoot.fitted = blue.position.fitted - delta2
			blue.is_active = true
		}
		append(&axis.blues, blue)
	}
	// FreeType never seems to compute scaled width values. We'll just
	// match this behavior for now.
	// <https://github.com/googlefonts/fontations/issues/1129>
	resize(&axis.widths, len(widths))
	axis.width_metrics = width_metrics
	return axis
}
