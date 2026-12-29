package mln_third_party_read_fonts

// Metrics in a caller's own units.

import "mln:support"
import font_types "mln:third_party/font_types"

// Converts a measurement in font units into a caller's own units.
//
// Written by whatever owns scaling in a text stack: a shaper, or the bridge
// between one and this package. Callers that want font units read them from
// `Glyph_Metrics`, `Metrics` and `Style_Metrics` and never implement this.
//
// An implementation chooses the number format, the rounding, and the order of
// operations for each axis. This package defines how measurements combine into
// a metric.
//
// The arithmetic is part of the table for the same reason: an implementation
// decides what an overflowing sum does and which way a halved odd number
// rounds.
//
// `S` is the scale's own data, which a view holds by value beside its table.
// `V` is what a scaled measurement is expressed as.
Scale_Type :: struct($S, $V: typeid) {
	// Returns `a` plus `b`.
	//
	// This and the two below take no scale. They describe
	// `V` itself, so every scale of that type answers
	// them alike.
	add:                 proc(a, b: V) -> V,
	// Returns `a` less `b`.
	sub:                 proc(a, b: V) -> V,
	// Returns half of `value`.
	half:                proc(value: V) -> V,
	// Scales a measurement along the x axis.
	scale_x:             proc(self: ^S, value: font_types.F48_Dot16) -> V,
	// Scales a measurement along the y axis.
	//
	// Separate from `scale_x` because the two axes need
	// not agree, and because a caller whose y runs down the page says so
	// here.
	scale_y:             proc(self: ^S, value: font_types.F48_Dot16) -> V,
	// Scales where a glyph's ink sits.
	//
	// One call rather than four, so that a scale running the other way up
	// settles in one place what that means for a bearing and a size. The
	// scale also decides whether to round the box's corners before scaling.
	scale_glyph_extents: proc(self: ^S, extents: Glyph_Extents(font_types.F48_Dot16)) -> Glyph_Extents(V),
	// Scales a region given by its corners.
	//
	// One call for the same reason as `scale_glyph_extents`:
	// a scale running the other way up decides here which corner ends up
	// least.
	scale_rect:          proc(
		self: ^S,
		bounds: font_types.Bounding_Box(font_types.F48_Dot16),
	) -> font_types.Bounding_Box(V),
	// Returns the size in pixels per em, if the scale has one.
	//
	// Embedded bitmaps are measured from the strike selected for this size. A
	// nil result, and a nil proc, select the largest strike.
	ppem:                proc(self: ^S) -> Maybe(f32),
}

@(private = "file")
scale_ppem :: proc(scale: ^$S, scale_type: ^Scale_Type(S, $V)) -> Maybe(f32) {
	if scale_type.ppem == nil {
		return nil
	}
	return scale_type.ppem(scale)
}

// Scales design-unit metrics to 26.6 pixels with 16.16 fixed-point arithmetic.
//
// Sums saturate and halves round toward negative infinity. A measurement with a
// fraction is rounded to a whole unit before it is scaled; `Metrics_Scale_F32`
// keeps the fraction.
//
// The outline loader scales with `Outline_Scale26_Dot6`.
Metrics_Scale26_Dot6 :: struct {
	x:    font_types.Fixed,
	y:    font_types.Fixed,
	ppem: f32,
}

// Creates a scale with a separate size for each axis.
metrics_scale26_dot6_make :: proc(x_ppem, y_ppem: f32, units_per_em: u16) -> Metrics_Scale26_Dot6 {
	return {
		x = metrics_scale26_dot6_factor(x_ppem, units_per_em),
		y = metrics_scale26_dot6_factor(y_ppem, units_per_em),
		ppem = support.max_num(x_ppem, y_ppem),
	}
}

// Creates a scale that maps `units_per_em` font units to `ppem` pixels.
metrics_scale26_dot6_from_ppem :: proc(ppem: f32, units_per_em: u16) -> Metrics_Scale26_Dot6 {
	return metrics_scale26_dot6_make(ppem, ppem, units_per_em)
}

// Returns the factor that converts whole font units to 26.6 pixels.
//
// The factor includes the conversion to 1/64 pixel, so a 16.16 multiply
// of a whole design unit produces 26.6 bits.
@(private = "file")
metrics_scale26_dot6_factor :: proc(ppem: f32, units_per_em: u16) -> font_types.Fixed {
	return font_types.fixed_div(
		font_types.Fixed(support.saturating_cast(i32, ppem * 64.0)),
		font_types.Fixed(i32(max(units_per_em, 1))),
	)
}

@(private = "file")
metrics_scale26_dot6_scale :: proc(value: font_types.F48_Dot16, factor: font_types.Fixed) -> font_types.F26_Dot6 {
	return font_types.F26_Dot6(i32(font_types.fixed_mul(font_types.Fixed(font_types.f48_dot16_to_i32(value)), factor)))
}

// Scales to `font_types.F26_Dot6`.
@(rodata)
metrics_scale26_dot6_type := Scale_Type(Metrics_Scale26_Dot6, font_types.F26_Dot6) {
	add                 = font_types.f26_dot6_saturating_add,
	sub                 = font_types.f26_dot6_saturating_sub,
	half                = metrics_scale26_dot6_half,
	scale_x             = metrics_scale26_dot6_scale_x,
	scale_y             = metrics_scale26_dot6_scale_y,
	scale_glyph_extents = metrics_scale26_dot6_scale_glyph_extents,
	scale_rect          = metrics_scale26_dot6_scale_rect,
	ppem                = metrics_scale26_dot6_ppem,
}

metrics_scale26_dot6_half :: proc(value: font_types.F26_Dot6) -> font_types.F26_Dot6 {
	return font_types.F26_Dot6(i32(value) >> 1)
}

metrics_scale26_dot6_scale_x :: proc(self: ^Metrics_Scale26_Dot6, value: font_types.F48_Dot16) -> font_types.F26_Dot6 {
	return metrics_scale26_dot6_scale(value, self.x)
}

metrics_scale26_dot6_scale_y :: proc(self: ^Metrics_Scale26_Dot6, value: font_types.F48_Dot16) -> font_types.F26_Dot6 {
	return metrics_scale26_dot6_scale(value, self.y)
}

metrics_scale26_dot6_scale_glyph_extents :: proc(
	self: ^Metrics_Scale26_Dot6,
	e: Glyph_Extents(font_types.F48_Dot16),
) -> Glyph_Extents(font_types.F26_Dot6) {
	if e.width <= font_types.F48_DOT16_ZERO || e.height <= font_types.F48_DOT16_ZERO {
		return {}
	}
	// Match FreeType's FT_RoundFix: ties round away from zero.
	round_fix :: proc(value: font_types.F48_Dot16) -> font_types.F48_Dot16 {
		bits_ := i64(value)
		return font_types.F48_Dot16((bits_ + (0x8000 - (1 if bits_ < 0 else 0))) & ~i64(0xffff))
	}
	left := round_fix(e.x_bearing)
	top := round_fix(e.y_bearing)
	right := round_fix(e.x_bearing + e.width)
	bottom := round_fix(e.y_bearing - e.height)
	return {
		x_bearing = metrics_scale26_dot6_scale_x(self, left),
		y_bearing = metrics_scale26_dot6_scale_y(self, top),
		width = metrics_scale26_dot6_scale_x(self, right - left),
		height = metrics_scale26_dot6_scale_y(self, top - bottom),
	}
}

metrics_scale26_dot6_scale_rect :: proc(
	self: ^Metrics_Scale26_Dot6,
	b: font_types.Bounding_Box(font_types.F48_Dot16),
) -> font_types.Bounding_Box(font_types.F26_Dot6) {
	return {
		x_min = metrics_scale26_dot6_scale_x(self, b.x_min),
		y_min = metrics_scale26_dot6_scale_y(self, b.y_min),
		x_max = metrics_scale26_dot6_scale_x(self, b.x_max),
		y_max = metrics_scale26_dot6_scale_y(self, b.y_max),
	}
}

metrics_scale26_dot6_ppem :: proc(self: ^Metrics_Scale26_Dot6) -> Maybe(f32) {
	return self.ppem
}

// Scales font units to `f32` pixels.
//
// Nothing here rounds, so a measurement carrying a fraction keeps it, which
// `Metrics_Scale26_Dot6` does not.
//
// The outline loader scales with `Outline_Scale_F32`.
Metrics_Scale_F32 :: struct {
	x:    f32,
	y:    f32,
	ppem: f32,
}

// Creates a scale with a separate size for each axis.
metrics_scale_f32_make :: proc(x_ppem, y_ppem: f32, units_per_em: u16) -> Metrics_Scale_F32 {
	per_unit :: proc(ppem: f32, units_per_em: u16) -> f32 {
		return ppem / f32(max(units_per_em, 1))
	}
	return {
		x = per_unit(x_ppem, units_per_em),
		y = per_unit(y_ppem, units_per_em),
		ppem = support.max_num(x_ppem, y_ppem),
	}
}

// Creates a scale that maps `units_per_em` font units to `ppem` pixels.
metrics_scale_f32_from_ppem :: proc(ppem: f32, units_per_em: u16) -> Metrics_Scale_F32 {
	return metrics_scale_f32_make(ppem, ppem, units_per_em)
}

// Scales to `f32`.
@(rodata)
metrics_scale_f32_type := Scale_Type(Metrics_Scale_F32, f32) {
	add                 = metrics_scale_f32_add,
	sub                 = metrics_scale_f32_sub,
	half                = metrics_scale_f32_half,
	scale_x             = metrics_scale_f32_scale_x,
	scale_y             = metrics_scale_f32_scale_y,
	scale_glyph_extents = metrics_scale_f32_scale_glyph_extents,
	scale_rect          = metrics_scale_f32_scale_rect,
	ppem                = metrics_scale_f32_ppem,
}

metrics_scale_f32_add :: proc(a, b: f32) -> f32 {
	return a + b
}

metrics_scale_f32_sub :: proc(a, b: f32) -> f32 {
	return a - b
}

metrics_scale_f32_half :: proc(value: f32) -> f32 {
	return value * 0.5
}

metrics_scale_f32_scale_x :: proc(self: ^Metrics_Scale_F32, value: font_types.F48_Dot16) -> f32 {
	return font_types.f48_dot16_to_f32(value) * self.x
}

metrics_scale_f32_scale_y :: proc(self: ^Metrics_Scale_F32, value: font_types.F48_Dot16) -> f32 {
	return font_types.f48_dot16_to_f32(value) * self.y
}

metrics_scale_f32_scale_glyph_extents :: proc(
	self: ^Metrics_Scale_F32,
	e: Glyph_Extents(font_types.F48_Dot16),
) -> Glyph_Extents(f32) {
	return {
		x_bearing = metrics_scale_f32_scale_x(self, e.x_bearing),
		y_bearing = metrics_scale_f32_scale_y(self, e.y_bearing),
		width = metrics_scale_f32_scale_x(self, e.width),
		height = metrics_scale_f32_scale_y(self, e.height),
	}
}

metrics_scale_f32_scale_rect :: proc(
	self: ^Metrics_Scale_F32,
	b: font_types.Bounding_Box(font_types.F48_Dot16),
) -> font_types.Bounding_Box(f32) {
	return {
		x_min = metrics_scale_f32_scale_x(self, b.x_min),
		y_min = metrics_scale_f32_scale_y(self, b.y_min),
		x_max = metrics_scale_f32_scale_x(self, b.x_max),
		y_max = metrics_scale_f32_scale_y(self, b.y_max),
	}
}

metrics_scale_f32_ppem :: proc(self: ^Metrics_Scale_F32) -> Maybe(f32) {
	return self.ppem
}

// Measurements of a font as a whole, in a caller's own units.
//
// A view rather than a set of scaled fields, so reading one measurement
// does not compute the rest. What carries no unit, such as the glyph count,
// is reported unchanged.
Scaled_Metrics :: struct($S, $V: typeid) {
	metrics:    ^Metrics, // Borrowed: valid until the metrics' owner is destroyed.
	scale:      S,
	scale_type: ^Scale_Type(S, V), // static
}

// Returns the box enclosing every glyph in the font.
scaled_metrics_bounds :: proc(self: ^Scaled_Metrics($S, $V)) -> font_types.Bounding_Box(V) {
	return self.scale_type.scale_rect(&self.scale, self.metrics.bounds)
}

// Returns the ascender, descender and gap for horizontal text.
//
// Resolved as `metrics_h_line` resolves it, with each end
// scaled on its own so that a caller subtracting them gets the height
// the glyph metrics report for a font that stacks by this line.
scaled_metrics_h_line :: proc(self: ^Scaled_Metrics($S, $V)) -> (line: Line_Box(V), ok: bool) {
	unscaled := metrics_h_line(self.metrics) or_return
	return scaled_metrics_scale_line_y(self, unscaled), true
}

// Returns the line `hhea` provides.
scaled_metrics_hhea_line :: proc(self: ^Scaled_Metrics($S, $V)) -> (line: Line_Box(V), ok: bool) {
	unscaled := self.metrics.hhea_line.? or_return
	return scaled_metrics_scale_line_y(self, unscaled), true
}

// Returns the typographic line `OS/2` provides.
scaled_metrics_typo_line :: proc(self: ^Scaled_Metrics($S, $V)) -> (line: Line_Box(V), ok: bool) {
	unscaled := self.metrics.typo_line.? or_return
	return scaled_metrics_scale_line_y(self, unscaled), true
}

// Returns the line `vhea` provides, where the font has one.
//
// A vertical line runs across the page, so its measurements scale along
// x where a horizontal line's scale along y.
scaled_metrics_vhea_line :: proc(self: ^Scaled_Metrics($S, $V)) -> (line: Line_Box(V), ok: bool) {
	unscaled := self.metrics.vhea_line.? or_return
	return {
			ascender = self.scale_type.scale_x(&self.scale, unscaled.ascender),
			descender = self.scale_type.scale_x(&self.scale, unscaled.descender),
			line_gap = self.scale_type.scale_x(&self.scale, unscaled.line_gap),
		},
		true
}

// Returns the height of a lowercase letter, where the font provides one.
scaled_metrics_x_height :: proc(self: ^Scaled_Metrics($S, $V)) -> (height: V, ok: bool) {
	return scaled_metrics_scaled_y(self, self.metrics.x_height)
}

// Returns the height of a capital letter, where the font provides one.
scaled_metrics_cap_height :: proc(self: ^Scaled_Metrics($S, $V)) -> (height: V, ok: bool) {
	return scaled_metrics_scaled_y(self, self.metrics.cap_height)
}

// Returns the widest advance in the font, where it provides one.
scaled_metrics_max_h_advance :: proc(self: ^Scaled_Metrics($S, $V)) -> (advance: V, ok: bool) {
	unscaled := self.metrics.max_h_advance.? or_return
	return self.scale_type.scale_x(&self.scale, unscaled), true
}

// Returns the tallest advance in the font, where it provides one.
scaled_metrics_max_v_advance :: proc(self: ^Scaled_Metrics($S, $V)) -> (advance: V, ok: bool) {
	return scaled_metrics_scaled_y(self, self.metrics.max_v_advance)
}

// Returns the average advance in the font, where it provides one.
scaled_metrics_average_char_width :: proc(self: ^Scaled_Metrics($S, $V)) -> (value: V, ok: bool) {
	unscaled := self.metrics.average_char_width.? or_return
	return self.scale_type.scale_x(&self.scale, unscaled), true
}

// Returns the line outside which the font asks not to be clipped.
scaled_metrics_win_line :: proc(self: ^Scaled_Metrics($S, $V)) -> (line: Line_Extents(V), ok: bool) {
	unscaled := self.metrics.win_line.? or_return
	return scaled_metrics_scale_line(self, unscaled), true
}

@(private = "file")
scaled_metrics_scale_line_y :: proc(
	self: ^Scaled_Metrics($S, $V),
	line: Line_Box(font_types.F48_Dot16),
) -> Line_Box(V) {
	return {
		ascender = self.scale_type.scale_y(&self.scale, line.ascender),
		descender = self.scale_type.scale_y(&self.scale, line.descender),
		line_gap = self.scale_type.scale_y(&self.scale, line.line_gap),
	}
}

@(private = "file")
scaled_metrics_scale_line :: proc(
	self: ^Scaled_Metrics($S, $V),
	line: Line_Extents(font_types.F48_Dot16),
) -> Line_Extents(V) {
	return {
		ascender = self.scale_type.scale_y(&self.scale, line.ascender),
		descender = self.scale_type.scale_y(&self.scale, line.descender),
	}
}

@(private = "file")
scaled_metrics_scaled_y :: proc(
	self: ^Scaled_Metrics($S, $V),
	unscaled: Maybe(font_types.F48_Dot16),
) -> (
	value: V,
	ok: bool,
) {
	unscaled := unscaled.? or_return
	return self.scale_type.scale_y(&self.scale, unscaled), true
}

// Returns these metrics in the units `scale` describes, as `scale_type`
// converts to them.
metrics_scaled :: proc(self: ^Metrics, scale: $S, scale_type: ^Scale_Type(S, $V)) -> Scaled_Metrics(S, V) {
	return {metrics = self, scale = scale, scale_type = scale_type}
}

// Returns these metrics in pixels at `ppem`, as `f32`.
metrics_scaled_f32 :: proc(self: ^Metrics, ppem: f32) -> Scaled_Metrics(Metrics_Scale_F32, f32) {
	return metrics_scaled(self, metrics_scale_f32_from_ppem(ppem, self.units_per_em), &metrics_scale_f32_type)
}

// Returns these metrics in pixels at `ppem`, in 26.6 fixed point.
metrics_scaled_26dot6 :: proc(self: ^Metrics, ppem: f32) -> Scaled_Metrics(Metrics_Scale26_Dot6, font_types.F26_Dot6) {
	return metrics_scaled(self, metrics_scale26_dot6_from_ppem(ppem, self.units_per_em), &metrics_scale26_dot6_type)
}

// Style measurements in a caller's own units.
//
// Scaling is done when a measurement is requested. The italic angle and
// fixed-pitch flag have no length to scale and are returned unchanged.
Scaled_Style_Metrics :: struct($S, $V: typeid) {
	metrics:    ^Style_Metrics, // Borrowed: valid until the metrics' owner is destroyed.
	scale:      S,
	scale_type: ^Scale_Type(S, V), // static
}

// Returns the suggested subscript em box and placement.
scaled_style_metrics_subscript :: proc(self: ^Scaled_Style_Metrics($S, $V)) -> (script: Script_Metrics(V), ok: bool) {
	unscaled := self.metrics.subscript.? or_return
	return scaled_style_metrics_scale_script(self, unscaled), true
}

// Returns the suggested superscript em box and placement.
scaled_style_metrics_superscript :: proc(
	self: ^Scaled_Style_Metrics($S, $V),
) -> (
	script: Script_Metrics(V),
	ok: bool,
) {
	unscaled := self.metrics.superscript.? or_return
	return scaled_style_metrics_scale_script(self, unscaled), true
}

// Returns the suggested underline position and thickness.
scaled_style_metrics_underline :: proc(self: ^Scaled_Style_Metrics($S, $V)) -> (decoration: Decoration(V), ok: bool) {
	unscaled := self.metrics.underline.? or_return
	return scaled_style_metrics_scale_decoration(self, unscaled), true
}

// Returns the suggested strikethrough position and thickness.
scaled_style_metrics_strike_through :: proc(
	self: ^Scaled_Style_Metrics($S, $V),
) -> (
	decoration: Decoration(V),
	ok: bool,
) {
	unscaled := self.metrics.strike_through.? or_return
	return scaled_style_metrics_scale_decoration(self, unscaled), true
}

@(private = "file")
scaled_style_metrics_scale_script :: proc(
	self: ^Scaled_Style_Metrics($S, $V),
	script: Script_Metrics(font_types.F48_Dot16),
) -> Script_Metrics(V) {
	return {
		x_size = self.scale_type.scale_x(&self.scale, script.x_size),
		y_size = self.scale_type.scale_y(&self.scale, script.y_size),
		x_offset = self.scale_type.scale_x(&self.scale, script.x_offset),
		y_offset = self.scale_type.scale_y(&self.scale, script.y_offset),
	}
}

@(private = "file")
scaled_style_metrics_scale_decoration :: proc(
	self: ^Scaled_Style_Metrics($S, $V),
	decoration: Decoration(font_types.F48_Dot16),
) -> Decoration(V) {
	return {
		position = self.scale_type.scale_y(&self.scale, decoration.position),
		thickness = self.scale_type.scale_y(&self.scale, decoration.thickness),
	}
}

// Returns these style measurements in the units `scale` describes, as
// `scale_type` converts to them.
style_metrics_scaled :: proc(
	self: ^Style_Metrics,
	scale: $S,
	scale_type: ^Scale_Type(S, $V),
) -> Scaled_Style_Metrics(S, V) {
	return {metrics = self, scale = scale, scale_type = scale_type}
}

// Returns these style measurements in pixels at `ppem`, as `f32`.
style_metrics_scaled_f32 :: proc(self: ^Style_Metrics, ppem: f32) -> Scaled_Style_Metrics(Metrics_Scale_F32, f32) {
	return style_metrics_scaled(self, metrics_scale_f32_from_ppem(ppem, self.units_per_em), &metrics_scale_f32_type)
}

// Returns these style measurements in pixels at `ppem`, in 26.6 fixed
// point.
style_metrics_scaled_26dot6 :: proc(
	self: ^Style_Metrics,
	ppem: f32,
) -> Scaled_Style_Metrics(Metrics_Scale26_Dot6, font_types.F26_Dot6) {
	return style_metrics_scaled(
		self,
		metrics_scale26_dot6_from_ppem(ppem, self.units_per_em),
		&metrics_scale26_dot6_type,
	)
}

// Measurements of individual glyphs, in a caller's own units.
//
// Holds borrows and a scale, so it is as cheap to make as the metrics it
// scales and can be taken per query. It remembers nothing between calls: a
// caller wanting measurements kept holds them itself.
Scaled_Glyph_Metrics :: struct($S, $V: typeid) {
	metrics:    Glyph_Metrics,
	scale:      S,
	scale_type: ^Scale_Type(S, V), // static
	line:       Maybe(Line_Extents(V)),
	// Measures ink in place of the font; its `call` is nil when the font does.
	// Borrowed: valid while the view is used.
	extents:    support.Closure(proc(env: rawptr, glyph: font_types.Glyph_Id) -> Maybe(Glyph_Extents(V))),
}

@(private)
scaled_glyph_metrics_make :: proc(
	metrics: Glyph_Metrics,
	scale: $S,
	scale_type: ^Scale_Type(S, $V),
) -> Scaled_Glyph_Metrics(S, V) {
	scale := scale
	return {
		metrics = glyph_metrics_with_bitmap_ppem(metrics, scale_ppem(&scale, scale_type)),
		scale = scale,
		scale_type = scale_type,
	}
}

// Measures against a line the caller supplies rather than the font's own.
//
// A caller that reads its line from elsewhere supplies it here, so the
// metrics built on it agree with the rest of its layout. The line is in
// the same units as everything else this type reports, so nothing is
// converted back into font units.
//
// nil leaves the font's own line in place, so a caller can pass
// whatever it happens to have without first checking.
scaled_glyph_metrics_with_line_extents :: proc(
	self: Scaled_Glyph_Metrics($S, $V),
	line: Maybe(Line_Extents(V)),
) -> Scaled_Glyph_Metrics(S, V) {
	metrics := self
	metrics.line = line
	return metrics
}

// Measures ink using the sources in `order`.
//
// See `glyph_metrics_with_extents_source_order`.
scaled_glyph_metrics_with_extents_source_order :: proc(
	self: Scaled_Glyph_Metrics($S, $V),
	order: Glyph_Source_Order,
) -> Scaled_Glyph_Metrics(S, V) {
	metrics := self
	metrics.metrics = glyph_metrics_with_extents_source_order(self.metrics, order)
	return metrics
}

// Measures ink by a function the caller supplies rather than the font.
//
// A caller that measures glyphs elsewhere supplies that here, so the
// metrics built on ink agree with the rest of what it reports. The
// function answers in the same units as everything else this type
// reports, so nothing is converted back into font units. nil from
// the function means extents are unavailable; return
// a zero `Glyph_Extents` for a present glyph with no ink.
//
// The zero closure leaves the font's own measurement in place, so a caller can
// pass whatever it happens to have without first checking.
//
// The function is borrowed only for the lifetime of the returned view.
scaled_glyph_metrics_with_glyph_extents :: proc(
	self: Scaled_Glyph_Metrics($S, $V),
	extents: support.Closure(proc(env: rawptr, glyph: font_types.Glyph_Id) -> Maybe(Glyph_Extents(V))),
) -> Scaled_Glyph_Metrics(S, V) {
	metrics := self
	metrics.extents = extents
	return metrics
}

// Returns the advance width of `glyph`.
scaled_glyph_metrics_h_advance :: proc(self: ^Scaled_Glyph_Metrics($S, $V), glyph: font_types.Glyph_Id) -> V {
	return self.scale_type.scale_x(&self.scale, glyph_metrics_h_advance_exact(&self.metrics, glyph))
}

// Writes the advance width of each glyph to its slot, in order.
//
// `next` advances the cursor `glyphs`, as for `Glyph_Metrics`, and `convert`
// makes what a slot holds of a scaled measurement.
scaled_glyph_metrics_h_advance_batched :: proc(
	self: ^Scaled_Glyph_Metrics($S, $V),
	convert: proc(value: V, data: $D) -> $W,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^W, ok: bool),
	data: D,
) {
	Env :: struct {
		metrics: ^Scaled_Glyph_Metrics(S, V),
		convert: proc(value: V, data: D) -> W,
		data:    D,
	}
	env := Env{self, convert, data}
	glyph_metrics_h_advance_batched(&self.metrics, proc(value: font_types.F48_Dot16, env: ^Env) -> W {
			scaled := env.metrics.scale_type.scale_x(&env.metrics.scale, value)
			return env.convert(scaled, env.data)
		}, glyphs, next, &env)
}

// Returns the advance height of `glyph`.
//
// A font with no vertical metrics stacks its glyphs by the line, the
// only measurement here a caller can supply. One that has them is
// measured by what it says, and a supplied line changes nothing.
scaled_glyph_metrics_v_advance :: proc(self: ^Scaled_Glyph_Metrics($S, $V), glyph: font_types.Glyph_Id) -> V {
	// Only a font with no vertical metrics stacks by the line; one
	// that has them is read below, supplied line or not.
	if height, ok := scaled_glyph_metrics_line_height_fallback(self); ok {
		return height
	}
	return self.scale_type.scale_y(&self.scale, glyph_metrics_v_advance_exact(&self.metrics, glyph))
}

// Writes the advance height of each glyph to its slot, in order.
scaled_glyph_metrics_v_advance_batched :: proc(
	self: ^Scaled_Glyph_Metrics($S, $V),
	convert: proc(value: V, data: $D) -> $W,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^W, ok: bool),
	data: D,
) {
	// Settled before the run, as the table to read is. Only a font
	// with no vertical metrics reaches this, and then all its glyphs
	// advance the same; one that has them is read below, supplied line
	// or not.
	if height, ok := scaled_glyph_metrics_line_height_fallback(self); ok {
		it := glyphs
		for _, out in next(&it) {
			out^ = convert(height, data)
		}
		return
	}
	Env :: struct {
		metrics: ^Scaled_Glyph_Metrics(S, V),
		convert: proc(value: V, data: D) -> W,
		data:    D,
	}
	env := Env{self, convert, data}
	glyph_metrics_v_advance_batched(&self.metrics, proc(value: font_types.F48_Dot16, env: ^Env) -> W {
			scaled := env.metrics.scale_type.scale_y(&env.metrics.scale, value)
			return env.convert(scaled, env.data)
		}, glyphs, next, &env)
}

// Returns the y coordinate of `glyph`'s vertical origin.
//
// This places the glyph relative to the pen in vertical text. The x
// coordinate is half the advance width, so only y is returned.
//
// The origin comes from the first available of: `VORG`, the `glyf` top
// phantom point when the font has vertical metrics, the ink centered in
// the line, and the ascender. The last two use the supplied ink
// measurement.
scaled_glyph_metrics_v_origin_y :: proc(self: ^Scaled_Glyph_Metrics($S, $V), glyph: font_types.Glyph_Id) -> V {
	glyphs := [1]font_types.Glyph_Id{glyph}
	origin := [1]V{self.scale_type.scale_y(&self.scale, font_types.F48_DOT16_ZERO)}
	scaled_glyph_metrics_v_origin_y_batched(
		self,
		proc(value: V) -> V {return value},
		Glyph_Slots(V){glyphs = glyphs[:], out = origin[:]},
		glyph_slots_next,
	)
	return origin[0]
}

// Writes the vertical origin of each glyph to its slot, in order.
//
// The line is measured only if a glyph reaches the extents fallback, and
// then reused for the rest of the run.
scaled_glyph_metrics_v_origin_y_batched :: proc {
	scaled_glyph_metrics_v_origin_y_batched_plain,
	scaled_glyph_metrics_v_origin_y_batched_data,
}

scaled_glyph_metrics_v_origin_y_batched_plain :: proc(
	self: ^Scaled_Glyph_Metrics($S, $V),
	convert: proc(value: V) -> $W,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^W, ok: bool),
) {
	scaled_glyph_metrics_v_origin_y_batched_data(self, proc(value: V, convert: proc(value: V) -> W) -> W {
			return convert(value)
		}, glyphs, next, convert)
}

scaled_glyph_metrics_v_origin_y_batched_data :: proc(
	self: ^Scaled_Glyph_Metrics($S, $V),
	convert: proc(value: V, data: $D) -> $W,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^W, ok: bool),
	data: D,
) {
	Env :: struct {
		metrics: ^Scaled_Glyph_Metrics(S, V),
		convert: proc(value: V, data: D) -> W,
		data:    D,
		next:    proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^W, ok: bool),
		line:    Maybe(Line_Extents(V)),
	}
	env := Env {
		metrics = self,
		convert = convert,
		data    = data,
		next    = next,
	}
	glyph_metrics_v_origin_y_batched_with(
		&self.metrics,
		proc(glyph: font_types.Glyph_Id, origin: Maybe(font_types.F48_Dot16), env: ^Env) -> W {
			if stated, ok := origin.?; ok {
				return env.convert(env.metrics.scale_type.scale_y(&env.metrics.scale, stated), env.data)
			}
			line, measured := env.line.?
			if !measured {
				line = scaled_glyph_metrics_origin_line(env.metrics)
				env.line = line
			}
			return env.convert(scaled_glyph_metrics_origin_against_ink(env.metrics, glyph, line), env.data)
		},
		proc(glyphs: I, env: ^Env) {
			env.line = scaled_glyph_metrics_origin_line(env.metrics)
			scaled_glyph_metrics_extents_batched(env.metrics, proc(extents: Maybe(Glyph_Extents(V)), env: ^Env) -> W {
					line := env.line.? or_else {}
					return env.convert(scaled_glyph_metrics_origin_from_extents(env.metrics, extents, line), env.data)
				}, glyphs, env.next, env)
		},
		glyphs,
		next,
		&env,
	)
}

// Returns where `glyph`'s ink sits.
//
// An empty glyph has zero extents. nil means the glyph is unavailable
// or its extents could not be read. A supplied extents function may use
// nil for any glyph it does not measure.
scaled_glyph_metrics_extents :: proc(
	self: ^Scaled_Glyph_Metrics($S, $V),
	glyph: font_types.Glyph_Id,
) -> Maybe(Glyph_Extents(V)) {
	if self.extents.call != nil {
		return self.extents.call(self.extents.env, glyph)
	}
	glyphs := [1]font_types.Glyph_Id{glyph}
	extents: [1]Maybe(Glyph_Extents(V))
	glyph_metrics_extents_batched(
		&self.metrics,
		proc(
			value: Maybe(Glyph_Extents(font_types.F48_Dot16)),
			view: ^Scaled_Glyph_Metrics(S, V),
		) -> Maybe(Glyph_Extents(V)) {
			if unscaled, ok := value.?; ok {
				return view.scale_type.scale_glyph_extents(&view.scale, unscaled)
			}
			return nil
		},
		Glyph_Slots(Maybe(Glyph_Extents(V))){glyphs = glyphs[:], out = extents[:]},
		glyph_slots_next,
		self,
	)
	return extents[0]
}

// Writes where each glyph's ink sits to its slot, in order.
scaled_glyph_metrics_extents_batched :: proc(
	self: ^Scaled_Glyph_Metrics($S, $V),
	convert: proc(extents: Maybe(Glyph_Extents(V)), data: $D) -> $W,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^W, ok: bool),
	data: D,
) {
	// Settled before the run, as the source to read is: a supplied
	// function answers for every glyph, and the font is never read.
	if self.extents.call != nil {
		it := glyphs
		for glyph, out in next(&it) {
			out^ = convert(self.extents.call(self.extents.env, glyph), data)
		}
		return
	}
	Env :: struct {
		metrics: ^Scaled_Glyph_Metrics(S, V),
		convert: proc(extents: Maybe(Glyph_Extents(V)), data: D) -> W,
		data:    D,
	}
	env := Env{self, convert, data}
	glyph_metrics_extents_batched(
		&self.metrics,
		proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16)), env: ^Env) -> W {
			scaled: Maybe(Glyph_Extents(V))
			if unscaled, ok := extents.?; ok {
				scaled = env.metrics.scale_type.scale_glyph_extents(&env.metrics.scale, unscaled)
			}
			return env.convert(scaled, env.data)
		},
		glyphs,
		next,
		&env,
	)
}

// The height a glyph takes from the line, where it takes one.
//
// nil for two reasons that mean the same thing here: the font has
// vertical metrics of its own, so the line is not what its glyphs stack
// by; or it has no line either, which the unscaled metrics answer with
// an em. A supplied line applies only in the first case, so supplying
// one never overrides what a font says about itself.
//
// Each end is scaled before the two are subtracted, so a scale that
// rounds rounds them as a caller supplying its own line would, and the
// answer does not turn on whether one was supplied.
@(private = "file")
scaled_glyph_metrics_line_height_fallback :: proc(self: ^Scaled_Glyph_Metrics($S, $V)) -> (height: V, ok: bool) {
	if glyph_metrics_states_vertical_advances(&self.metrics) {
		return {}, false
	}
	line := scaled_glyph_metrics_origin_line(self)
	return self.scale_type.sub(line.ascender, line.descender), true
}

// The line a glyph stacks by, in the units this type reports.
//
// The supplied line if there is one, and the font's otherwise. A font
// with no line metrics gets one proportioned to its em.
@(private)
scaled_glyph_metrics_origin_line :: proc(self: ^Scaled_Glyph_Metrics($S, $V)) -> Line_Extents(V) {
	// A supplied line is reported as it was given: a caller stating its
	// own has already decided which way its ends run.
	if line, ok := self.line.?; ok {
		return line
	}
	line := glyph_metrics_origin_line(&self.metrics)
	// Each end is scaled, rather than the height between them, so a scale
	// that rounds reports ends a caller can lay out against.
	return {
		ascender = self.scale_type.scale_y(&self.scale, line.ascender),
		descender = self.scale_type.scale_y(&self.scale, line.descender),
	}
}

// The last two rungs of `scaled_glyph_metrics_v_origin_y`, which measure
// against the ink.
@(private = "file")
scaled_glyph_metrics_origin_against_ink :: proc(
	self: ^Scaled_Glyph_Metrics($S, $V),
	glyph: font_types.Glyph_Id,
	line: Line_Extents(V),
) -> V {
	return scaled_glyph_metrics_origin_from_extents(self, scaled_glyph_metrics_extents(self, glyph), line)
}

@(private = "file")
scaled_glyph_metrics_origin_from_extents :: proc(
	self: ^Scaled_Glyph_Metrics($S, $V),
	extents: Maybe(Glyph_Extents(V)),
	line: Line_Extents(V),
) -> V {
	ink, ok := extents.?
	if !ok {
		return line.ascender
	}
	line_height := self.scale_type.sub(line.ascender, line.descender)
	return self.scale_type.add(ink.y_bearing, self.scale_type.half(self.scale_type.sub(line_height, ink.height)))
}
