package mln_third_party_read_fonts

// Per-glyph metrics.
//
// The batched procs take a cursor, `glyphs`, by value and the proc that
// advances it: `next` yields the next glyph and the slot its measurement is
// written to, so a caller can lay the two out as it likes. `Glyph_Slots` is the
// cursor over a pair of slices. `convert` gets the caller's `data`, if it gives
// any, as its last argument.

import "mln:support"
import font_types "mln:third_party/font_types"

// Where a glyph's ink sits, relative to its origin.
//
// A bearing and a size rather than two corners, which is the shape the
// metrics built on it use.
Glyph_Extents :: struct($T: typeid) {
	// Distance from the origin to the left edge of the ink.
	x_bearing: T,
	// Distance from the origin to the top edge of the ink.
	y_bearing: T,
	// Width of the ink, rightward from `x_bearing`.
	width:     T,
	// Height of the ink, downward from `y_bearing`.
	//
	// Never negative. A caller whose own extents count upward negates it.
	height:    T,
}

// Converts the corners of a box into a bearing and a size.
//
// The corners can be in either order. A reversed box still produces a
// non-negative size.
glyph_extents_from_bounding_box :: proc(bounds: font_types.Bounding_Box($T)) -> Glyph_Extents(T) {
	left, right: T
	if bounds.x_min <= bounds.x_max {
		left, right = bounds.x_min, bounds.x_max
	} else {
		left, right = bounds.x_max, bounds.x_min
	}
	bottom, top: T
	if bounds.y_min <= bounds.y_max {
		bottom, top = bounds.y_min, bounds.y_max
	} else {
		bottom, top = bounds.y_max, bounds.y_min
	}
	return {x_bearing = left, y_bearing = top, width = right - left, height = top - bottom}
}

// A cursor over a slice of glyphs and the slots their measurements are
// written to, in step. It ends with the shorter of the two.
@(private)
Glyph_Slots :: struct($V: typeid) {
	glyphs: []font_types.Glyph_Id, // Borrowed: valid while the cursor is used.
	out:    []V, // Borrowed: valid while the cursor is used.
}

// The next glyph and its slot.
@(private)
glyph_slots_next :: proc(self: ^Glyph_Slots($V)) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool) {
	if len(self.glyphs) == 0 || len(self.out) == 0 {
		return {}, nil, false
	}
	glyph, out = self.glyphs[0], &self.out[0]
	self.glyphs, self.out = self.glyphs[1:], self.out[1:]
	return glyph, out, true
}

// Leaves an exact measurement as it is.
@(private = "file")
identity :: proc(value: font_types.F48_Dot16) -> font_types.F48_Dot16 {
	return value
}

// Measurements of individual glyphs at one location.
//
// Cheap to obtain, so it can be taken per query rather than held.
Glyph_Metrics :: struct {
	h_metrics:    ^Glyph_Metric_Records, // Borrowed: valid until the font is destroyed.
	font:         ^Font, // Borrowed: valid until the font is destroyed.
	global:       ^Metrics, // Borrowed: valid until the font is destroyed.
	coords:       []font_types.F2_Dot14, // Borrowed: valid until the font is destroyed.
	num_glyphs:   u32,
	units_per_em: u16,
	order:        Glyph_Source_Order,
	bitmap_ppem:  Maybe(f32),
}

// Creates metrics for `font` at the location in `coords`.
@(private)
glyph_metrics_make :: proc(font: ^Font, global: ^Metrics, coords: []font_types.F2_Dot14) -> Glyph_Metrics {
	return {
		h_metrics = font_h_metric_records(font),
		font = font,
		global = global,
		coords = coords,
		num_glyphs = global.num_glyphs,
		units_per_em = global.units_per_em,
		order = GLYPH_SOURCE_ORDER_DEFAULT,
	}
}

// Returns these metrics in the units `scale` describes.
//
// `scale_type` has the operations of `S`.
glyph_metrics_scaled :: proc(
	self: Glyph_Metrics,
	scale: $S,
	scale_type: ^Scale_Type(S, $V),
) -> Scaled_Glyph_Metrics(S, V) {
	return scaled_glyph_metrics_make(self, scale, scale_type)
}

// Returns these metrics in pixels at `ppem`, as `f32`.
glyph_metrics_scaled_f32 :: proc(self: Glyph_Metrics, ppem: f32) -> Scaled_Glyph_Metrics(Metrics_Scale_F32, f32) {
	return glyph_metrics_scaled(self, metrics_scale_f32_from_ppem(ppem, self.units_per_em), &metrics_scale_f32_type)
}

// Returns these metrics in pixels at `ppem`, in 26.6 fixed point.
glyph_metrics_scaled_26dot6 :: proc(
	self: Glyph_Metrics,
	ppem: f32,
) -> Scaled_Glyph_Metrics(Metrics_Scale26_Dot6, font_types.F26_Dot6) {
	return glyph_metrics_scaled(
		self,
		metrics_scale26_dot6_from_ppem(ppem, self.units_per_em),
		&metrics_scale26_dot6_type,
	)
}

// Measures ink using the sources in `order`.
//
// Each source in the font is tried in turn until one provides extents
// for the glyph. `GLYPH_SOURCE_ORDER_DEFAULT` tries bitmaps, then color,
// then outlines.
glyph_metrics_with_extents_source_order :: proc(self: Glyph_Metrics, order: Glyph_Source_Order) -> Glyph_Metrics {
	metrics := self
	metrics.order = order
	return metrics
}

// Measures bitmaps using the strike for `ppem`.
//
// This selects the smallest strike that is at least `ppem`, or the
// largest strike if none is that large. nil (the default) or a size
// that is not positive selects the largest strike. A glyph missing from
// that strike is measured by the next source in the order, even if
// another strike contains it. No other metric depends on the size.
@(private)
glyph_metrics_with_bitmap_ppem :: proc(self: Glyph_Metrics, ppem: Maybe(f32)) -> Glyph_Metrics {
	metrics := self
	metrics.bitmap_ppem = ppem
	return metrics
}

// Returns the advance width of `glyph`, in font units.
//
// See `glyph_metrics_h_advance_exact` for the width before
// it is narrowed to `f32`.
glyph_metrics_h_advance :: proc(self: ^Glyph_Metrics, glyph: font_types.Glyph_Id) -> f32 {
	return font_types.f48_dot16_to_f32(glyph_metrics_h_advance_exact(self, glyph))
}

// Returns the exact advance width of `glyph`, in font units.
//
// `hmtx` contains whole units and variations can add a fraction, so the
// result may not be a whole number. A varied advance below zero is
// clamped to zero before scaling. The caller decides how to round it.
glyph_metrics_h_advance_exact :: proc(self: ^Glyph_Metrics, glyph: font_types.Glyph_Id) -> font_types.F48_Dot16 {
	glyphs := [1]font_types.Glyph_Id{glyph}
	width := [1]font_types.F48_Dot16{font_types.F48_DOT16_ZERO}
	glyph_metrics_h_advance_batched(
		self,
		identity,
		Glyph_Slots(font_types.F48_Dot16){glyphs = glyphs[:], out = width[:]},
		glyph_slots_next,
	)
	return width[0]
}

// Writes the advance width of each glyph to its slot, in order.
//
// Each width passes through `convert`, so a caller working in another
// number type writes into that type directly.
glyph_metrics_h_advance_batched :: proc {
	glyph_metrics_h_advance_batched_plain,
	glyph_metrics_h_advance_batched_data,
}

glyph_metrics_h_advance_batched_plain :: proc(
	self: ^Glyph_Metrics,
	convert: proc(value: font_types.F48_Dot16) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
) {
	glyph_metrics_h_advance_batched_data(
		self,
		proc(value: font_types.F48_Dot16, convert: proc(value: font_types.F48_Dot16) -> V) -> V {
			return convert(value)
		},
		glyphs,
		next,
		convert,
	)
}

glyph_metrics_h_advance_batched_data :: proc(
	self: ^Glyph_Metrics,
	convert: proc(value: font_types.F48_Dot16, data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	raw := self.h_metrics
	if glyph_metric_records_is_empty(raw) {
		// A Type 1 font states its widths in the charstrings rather than
		// a table, so it reaches here and is measured another way. The
		// test sits inside this branch so that a font with `hmtx`, which
		// is nearly all of them, never makes it.
		kind := font_kind(self.font)
		#partial switch &k in kind {
		case ^Type1_Font:
			if font, ok := font_type1_instance(self.font); ok {
				glyph_metrics_h_advance_batched_type1(self, &font, convert, glyphs, next, data)
				return
			}
		case Kind_Cff:
			glyph_metrics_h_advance_batched_standalone_cff(self, &k.font, convert, glyphs, next, data)
			return
		}
		// Otherwise the font states no widths at all, and every glyph
		// gets half an em; no location can move that.
		half_em := font_types.f48_dot16_from_i32(i32(self.units_per_em) / 2)
		it := glyphs
		for _, out in next(&it) {
			out^ = convert(half_em, data)
		}
		return
	}
	coords := self.coords
	if len(coords) == 0 {
		glyph_metric_records_run(raw, self.num_glyphs, convert, glyphs, next, data)
		return
	}
	glyph_metrics_h_advance_batched_varied(self, raw, coords, convert, glyphs, next, data)
}

// Returns the advance height of `glyph`, in font units.
//
// See `glyph_metrics_v_advance_exact` for the height before
// it is narrowed to `f32`.
glyph_metrics_v_advance :: proc(self: ^Glyph_Metrics, glyph: font_types.Glyph_Id) -> f32 {
	return font_types.f48_dot16_to_f32(glyph_metrics_v_advance_exact(self, glyph))
}

// Returns the exact advance height of `glyph`, in font units.
//
// The height is non-negative, as stored in the font. A varied advance
// below zero is clamped to zero before scaling. A caller whose y axis
// points down must negate it.
glyph_metrics_v_advance_exact :: proc(self: ^Glyph_Metrics, glyph: font_types.Glyph_Id) -> font_types.F48_Dot16 {
	glyphs := [1]font_types.Glyph_Id{glyph}
	height := [1]font_types.F48_Dot16{font_types.F48_DOT16_ZERO}
	glyph_metrics_v_advance_batched(
		self,
		identity,
		Glyph_Slots(font_types.F48_Dot16){glyphs = glyphs[:], out = height[:]},
		glyph_slots_next,
	)
	return height[0]
}

// Writes the advance height of each glyph to its slot, in order.
//
// Each height passes through `convert`, so a caller working in another
// number type writes into that type directly.
glyph_metrics_v_advance_batched :: proc {
	glyph_metrics_v_advance_batched_plain,
	glyph_metrics_v_advance_batched_data,
}

glyph_metrics_v_advance_batched_plain :: proc(
	self: ^Glyph_Metrics,
	convert: proc(value: font_types.F48_Dot16) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
) {
	glyph_metrics_v_advance_batched_data(
		self,
		proc(value: font_types.F48_Dot16, convert: proc(value: font_types.F48_Dot16) -> V) -> V {
			return convert(value)
		},
		glyphs,
		next,
		convert,
	)
}

glyph_metrics_v_advance_batched_data :: proc(
	self: ^Glyph_Metrics,
	convert: proc(value: font_types.F48_Dot16, data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	raw := font_v_metric_records(self.font)
	if glyph_metric_records_is_empty(raw) {
		// Such a font stacks its glyphs by the line it lays horizontal
		// text on, so every glyph advances the same and no location
		// moves it.
		height := glyph_metrics_line_height(self)
		it := glyphs
		for _, out in next(&it) {
			out^ = convert(height, data)
		}
		return
	}
	coords := self.coords
	if len(coords) == 0 {
		glyph_metric_records_run(raw, self.num_glyphs, convert, glyphs, next, data)
		return
	}
	glyph_metrics_v_advance_batched_varied(self, raw, coords, convert, glyphs, next, data)
}

// Returns the y coordinate of `glyph`'s vertical origin, in font units.
//
// The x coordinate is half its advance width. See
// `glyph_metrics_v_origin_y_exact` for the value before it is
// narrowed to `f32`.
glyph_metrics_v_origin_y :: proc(self: ^Glyph_Metrics, glyph: font_types.Glyph_Id) -> f32 {
	return font_types.f48_dot16_to_f32(glyph_metrics_v_origin_y_exact(self, glyph))
}

// Returns the exact y coordinate of `glyph`'s vertical origin.
glyph_metrics_v_origin_y_exact :: proc(self: ^Glyph_Metrics, glyph: font_types.Glyph_Id) -> font_types.F48_Dot16 {
	glyphs := [1]font_types.Glyph_Id{glyph}
	origin := [1]font_types.F48_Dot16{font_types.F48_DOT16_ZERO}
	glyph_metrics_v_origin_y_batched(
		self,
		identity,
		Glyph_Slots(font_types.F48_Dot16){glyphs = glyphs[:], out = origin[:]},
		glyph_slots_next,
	)
	return origin[0]
}

// Writes the vertical origin of each glyph in font units to its slot.
//
// `VORG` answers first, followed by the glyf top phantom point. Other
// glyphs are centered in the horizontal line by their extents, or
// placed on the ascender when extents are unavailable.
glyph_metrics_v_origin_y_batched :: proc {
	glyph_metrics_v_origin_y_batched_plain,
	glyph_metrics_v_origin_y_batched_data,
}

glyph_metrics_v_origin_y_batched_plain :: proc(
	self: ^Glyph_Metrics,
	convert: proc(value: font_types.F48_Dot16) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
) {
	glyph_metrics_v_origin_y_batched_data(
		self,
		proc(value: font_types.F48_Dot16, convert: proc(value: font_types.F48_Dot16) -> V) -> V {
			return convert(value)
		},
		glyphs,
		next,
		convert,
	)
}

glyph_metrics_v_origin_y_batched_data :: proc(
	self: ^Glyph_Metrics,
	convert: proc(value: font_types.F48_Dot16, data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	Env :: struct {
		metrics: ^Glyph_Metrics,
		convert: proc(value: font_types.F48_Dot16, data: D) -> V,
		data:    D,
		next:    proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
		line:    Maybe(Line_Extents(font_types.F48_Dot16)),
	}
	env := Env {
		metrics = self,
		convert = convert,
		data    = data,
		next    = next,
	}
	glyph_metrics_v_origin_y_batched_with(
		self,
		proc(glyph: font_types.Glyph_Id, origin: Maybe(font_types.F48_Dot16), env: ^Env) -> V {
			value, ok := origin.?
			if !ok {
				line, measured := env.line.?
				if !measured {
					line = glyph_metrics_origin_line(env.metrics)
					env.line = line
				}
				value = glyph_metrics_origin_against_ink(env.metrics, glyph, line)
			}
			return env.convert(value, env.data)
		},
		proc(glyphs: I, env: ^Env) {
			env.line = glyph_metrics_origin_line(env.metrics)
			glyph_metrics_extents_batched(
				env.metrics,
				proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16)), env: ^Env) -> V {
					line := env.line.? or_else {}
					return env.convert(glyph_metrics_origin_from_extents(extents, line), env.data)
				},
				glyphs,
				env.next,
				env,
			)
		},
		glyphs,
		next,
		&env,
	)
}

// Returns where `glyph`'s ink sits, in font units.
//
// An empty glyph has zero extents. nil means the glyph is unavailable
// or its extents could not be read. A bitmap is measured from the font's
// largest strike; `glyph_metrics_scaled` metrics use the strike for
// the scale's size.
//
// See `glyph_metrics_extents_exact` for the values before they
// are narrowed to `f32`.
glyph_metrics_extents :: proc(self: ^Glyph_Metrics, glyph: font_types.Glyph_Id) -> Maybe(Glyph_Extents(f32)) {
	extents, ok := glyph_metrics_extents_exact(self, glyph).?
	if !ok {
		return nil
	}
	return Glyph_Extents(f32) {
		x_bearing = font_types.f48_dot16_to_f32(extents.x_bearing),
		y_bearing = font_types.f48_dot16_to_f32(extents.y_bearing),
		width = font_types.f48_dot16_to_f32(extents.width),
		height = font_types.f48_dot16_to_f32(extents.height),
	}
}

// Returns the exact extents of `glyph` in font units.
//
// See `glyph_metrics_extents_batched` to compute several
// glyphs' extents with one choice of source for the batch.
glyph_metrics_extents_exact :: proc(
	self: ^Glyph_Metrics,
	glyph: font_types.Glyph_Id,
) -> Maybe(Glyph_Extents(font_types.F48_Dot16)) {
	Extents :: Maybe(Glyph_Extents(font_types.F48_Dot16))
	glyphs := [1]font_types.Glyph_Id{glyph}
	extents: [1]Extents
	glyph_metrics_extents_batched(
		self,
		proc(extents: Extents) -> Extents {return extents},
		Glyph_Slots(Extents){glyphs = glyphs[:], out = extents[:]},
		glyph_slots_next,
	)
	return extents[0]
}

// Writes where each glyph's ink sits to its slot, in order.
//
// Each measurement passes through `convert`, so a caller working in
// another number type writes into that type directly.
//
// The sources are resolved once for the batch, because the available
// tables depend on the font rather than on the glyph. Each glyph then
// tries them in order until one provides extents.
glyph_metrics_extents_batched :: proc {
	glyph_metrics_extents_batched_plain,
	glyph_metrics_extents_batched_data,
}

glyph_metrics_extents_batched_plain :: proc(
	self: ^Glyph_Metrics,
	convert: proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16))) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
) {
	glyph_metrics_extents_batched_data(
		self,
		proc(
			extents: Maybe(Glyph_Extents(font_types.F48_Dot16)),
			convert: proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16))) -> V,
		) -> V {
			return convert(extents)
		},
		glyphs,
		next,
		convert,
	)
}

glyph_metrics_extents_batched_data :: proc(
	self: ^Glyph_Metrics,
	convert: proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16)), data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	// Nearly every font has one source, its outlines, and a run over
	// them is kept free of the per-glyph dispatch below.
	if base, is_only := glyph_metrics_only_base_source(self); is_only {
		glyph_metrics_extents_batched_one(self, base, convert, glyphs, next, data)
		return
	}
	sources := extents_sources_make(self)
	if only, has_one := extents_sources_only(&sources); has_one {
		glyph_metrics_extents_batched_one(self, only, convert, glyphs, next, data)
		return
	}
	if extents_sources_is_empty(&sources) {
		// A font stating its glyphs in a way none of the order reads.
		it := glyphs
		for _, out in next(&it) {
			out^ = convert(nil, data)
		}
		return
	}
	glyph_metrics_extents_batched_mixed(self, &sources, convert, glyphs, next, data)
}

// Returns the base outline source, where it is the only source in the
// order that the font has.
//
// This needs no list of sources: the font's answers about its bitmap,
// color and composite tables are kept, and the base is chosen as
// `Outline_Glyphs` chooses it.
@(private = "file")
glyph_metrics_only_base_source :: proc(self: ^Glyph_Metrics) -> (Extents_Source, bool) {
	font := self.font
	if font_has_layered_source_in(font, self.order) {
		return {}, false
	}
	if type1, ok := font_type1_instance(font); ok {
		if glyph_source_order_contains(self.order, .Type1) {
			return type1, true
		}
		return {}, false
	}
	order := glyph_source_order_iter(self.order)
	for source in glyph_source_order_iter_next(&order) {
		#partial switch source {
		case .Glyf:
			if tables := font_selected_glyf_loca(font); tables != nil {
				return Extents_Source_Glyf{&tables.glyf, &tables.loca}, true
			}
		case .Cff2:
			if cff := font_charstrings(font, .Cff2); cff != nil {
				return Extents_Source_Cff{cff, .Cff2}, true
			}
		case .Cff:
			if cff := font_charstrings(font, .Cff); cff != nil {
				return Extents_Source_Cff{cff, .Cff}, true
			}
		case:
		}
	}
	return {}, false
}

// Measures every glyph from the one source that answers for them all.
@(private = "file")
glyph_metrics_extents_batched_one :: proc(
	self: ^Glyph_Metrics,
	source: Extents_Source,
	convert: proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16)), data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	source := source
	#partial switch &s in source {
	case Extents_Source_Glyf:
		if len(self.coords) == 0 {
			it := glyphs
			for glyph, out in next(&it) {
				out^ = convert(glyph_metrics_stated_glyf_extents(self, s.glyf, s.loca, glyph), data)
			}
		} else {
			glyph_metrics_extents_batched_glyf_varied(self, convert, glyphs, next, data)
		}
	case Extents_Source_Cff:
		glyph_metrics_extents_batched_cff(self, s.font, s.source, convert, glyphs, next, data)
	case Type1_Instance:
		glyph_metrics_extents_batched_type1(self, &s, convert, glyphs, next, data)
	case:
		it := glyphs
		for glyph, out in next(&it) {
			out^ = convert(glyph_metrics_extents_from_source(self, &source, glyph), data)
		}
	}
}

// Returns the bounding box in a `glyf` glyph's header, with its bearing
// from `hmtx`.
//
// The glyph is not loaded. The header contains the box at the default
// location, so this is used only at that location.
@(private = "file")
glyph_metrics_stated_glyf_extents :: proc(
	self: ^Glyph_Metrics,
	glyf: ^Glyf,
	loca: ^Loca,
	glyph: font_types.Glyph_Id,
) -> Maybe(Glyph_Extents(font_types.F48_Dot16)) {
	if u32(glyph) >= self.num_glyphs {
		return nil
	}
	found, err := loca_get_glyf(loca, glyph, glyf)
	if err != nil {
		return nil
	}
	outline, ok := found.?
	if !ok || glyph_number_of_contours(&outline) == 0 {
		return Glyph_Extents(font_types.F48_Dot16){}
	}
	extents := extents_from_corners(
		font_types.f48_dot16_from_i32(i32(glyph_x_min(&outline))),
		font_types.f48_dot16_from_i32(i32(glyph_y_min(&outline))),
		font_types.f48_dot16_from_i32(i32(glyph_x_max(&outline))),
		font_types.f48_dot16_from_i32(i32(glyph_y_max(&outline))),
	)
	extents.x_bearing =
		glyph_metric_records_stated_side_bearing(self.h_metrics, glyph) or_else font_types.F48_DOT16_ZERO
	return extents
}

// Returns the bounding box of a charstring.
@(private = "file")
glyph_metrics_cff_extents :: proc(
	self: ^Glyph_Metrics,
	cff: ^Cff_Font,
	source: Outline_Source,
	glyph: font_types.Glyph_Id,
) -> Maybe(Glyph_Extents(font_types.F48_Dot16)) {
	index, index_ok := cff_font_subfont_index(cff, glyph)
	if !index_ok {
		return nil
	}
	subfont, subfont_ok := font_cff_subfont(self.font, source, index)
	if !subfont_ok {
		return nil
	}
	found, err := cff_font_evaluate_extents(cff, &subfont, glyph, self.coords)
	if err != .None {
		return nil
	}
	bounds, ok := found.?
	return extents_from_bounds(bounds) if ok else Glyph_Extents(font_types.F48_Dot16){}
}

// Returns the bounding box of a Type 1 charstring.
@(private = "file")
glyph_metrics_type1_extents :: proc(
	self: ^Glyph_Metrics,
	font: ^Type1_Instance,
	glyph: font_types.Glyph_Id,
) -> Maybe(Glyph_Extents(font_types.F48_Dot16)) {
	found, err := type1_instance_evaluate_extents(font, glyph)
	if err != .None {
		return nil
	}
	bounds, ok := found.?
	return extents_from_bounds(bounds) if ok else Glyph_Extents(font_types.F48_Dot16){}
}

// Returns the box that `source` measures for `glyph`, or nil if the
// source does not contain the glyph.
@(private)
glyph_metrics_extents_from_source :: proc(
	self: ^Glyph_Metrics,
	source: ^Extents_Source,
	glyph: font_types.Glyph_Id,
) -> Maybe(Glyph_Extents(font_types.F48_Dot16)) {
	switch &s in source {
	case Bitmap_Strikes:
		// As in HarfBuzz, the strike selected for the size answers
		// for every glyph, and a glyph it lacks is measured by the
		// next source.
		strike := bitmap_strikes_select(&s, self.bitmap_ppem) or_break
		bitmap := bitmap_strike_get(&strike, glyph) or_break
		return exact_extents(bitmap_glyph_extents(&bitmap))
	case Extents_Source_Color:
		if extents, ok := color_glyphs_extents(s.color_glyphs, glyph, s.outline_glyphs); ok {
			return exact_extents(extents)
		}
	case Outline_Glyphs:
		// Only the composites: the outlines underneath them answer
		// for themselves, through their own source.
		if !outline_glyphs_varc_covers(&s, glyph) {
			break
		}
		outline := outline_glyphs_get(&s, glyph) or_break
		if extents, err := outline_glyph_extents(&outline); err == .None {
			return exact_extents(extents)
		}
	case Extents_Source_Glyf:
		if len(self.coords) == 0 {
			return glyph_metrics_stated_glyf_extents(self, s.glyf, s.loca, glyph)
		}
		if u32(glyph) >= self.num_glyphs {
			break
		}
		ctx := font_outline_context(self.font)
		return varied_control_box(&ctx.outline_context, glyph)
	case Extents_Source_Cff:
		return glyph_metrics_cff_extents(self, s.font, s.source, glyph)
	case Type1_Instance:
		return glyph_metrics_type1_extents(self, &s, glyph)
	}
	return nil
}

// Runs `glyph_metrics_extents_batched` over more than one
// source.
//
// Never inlined because fonts with bitmaps or color are
// uncommon, and the loop over outlines alone should not include this
// code.
@(private = "file")
glyph_metrics_extents_batched_mixed :: #force_no_inline proc(
	self: ^Glyph_Metrics,
	sources: ^Extents_Sources,
	convert: proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16)), data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	it := glyphs
	for glyph, out in next(&it) {
		extents: Maybe(Glyph_Extents(font_types.F48_Dot16))
		if u32(glyph) < self.num_glyphs {
			sources_it := extents_sources_iter(sources)
			for source in extents_sources_iter_next(&sources_it) {
				extents = glyph_metrics_extents_from_source(self, source, glyph)
				if extents != nil {
					break
				}
			}
		}
		out^ = convert(extents, data)
	}
}

// Returns the line this font's glyphs stack by, where it provides one.
@(private)
glyph_metrics_line_extents :: proc(self: ^Glyph_Metrics) -> (line: Line_Extents(font_types.F48_Dot16), ok: bool) {
	h_line := metrics_h_line(self.global) or_return
	return line_box_extents(&h_line), true
}

when ODIN_TEST {
	// Returns the vertical origin of `glyph` from `VORG`, in font units.
	//
	// `ok` is false if the font has no `VORG`, as for every font with `glyf`
	// outlines.
	@(private)
	glyph_metrics_stated_v_origin :: proc(
		self: ^Glyph_Metrics,
		glyph: font_types.Glyph_Id,
	) -> (
		origin: font_types.F48_Dot16,
		ok: bool,
	) {
		vorg := font_vorg(self.font)
		if vorg == nil {
			return {}, false
		}
		stated := font_types.f48_dot16_from_i32(i32(vorg_vertical_origin_y(vorg, glyph)))
		delta := font_types.F48_DOT16_ZERO
		if len(self.coords) != 0 {
			if vvar := font_vvar(self.font); vvar != nil {
				delta =
					vvar_v_origin_y_delta_with_scalars(
						vvar,
						glyph,
						self.coords,
						font_vvar_scalars(self.font),
					) or_else font_types.F48_DOT16_ZERO
			}
		}
		return font_types.f48_dot16_saturating_add(stated, delta), true
	}

	// The top side bearing `vmtx` states for `glyph`, before any location.
	//
	// `ok` is false for a font that states none and past the last glyph one covers.
	@(private)
	glyph_metrics_stated_v_bearing :: proc(
		self: ^Glyph_Metrics,
		glyph: font_types.Glyph_Id,
	) -> (
		bearing: font_types.F48_Dot16,
		ok: bool,
	) {
		return glyph_metric_records_stated_side_bearing(font_v_metric_records(self.font), glyph)
	}

	// The top phantom point of a glyf glyph with its vertical metrics.
	// Loading the outline also handles composite `USE_MY_METRICS` and gvar.
	@(private)
	glyph_metrics_glyf_v_origin :: proc(
		self: ^Glyph_Metrics,
		glyph: font_types.Glyph_Id,
	) -> (
		origin: font_types.F48_Dot16,
		ok: bool,
	) {
		if glyph_metric_records_is_empty(font_v_metric_records(self.font)) ||
		   font_selected_glyf_loca(self.font) == nil {
			return {}, false
		}
		ctx := font_outline_context(self.font)
		scale := outline_scale_f32_make(nil, self.units_per_em)
		return glyf_v_origin_from_context(&ctx.outline_context, &scale, glyph).?
	}
}

// Selects the source of vertical origins once for the whole run.
//
// `fallback` receives the whole run when neither table answers. A
// malformed glyf glyph can still reach `convert` with nil.
@(private)
glyph_metrics_v_origin_y_batched_with :: proc(
	self: ^Glyph_Metrics,
	convert: proc(glyph: font_types.Glyph_Id, origin: Maybe(font_types.F48_Dot16), data: $D) -> $V,
	fallback: proc(glyphs: $I, data: D),
	glyphs: I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	it := glyphs
	if vorg := font_vorg(self.font); vorg != nil {
		vvar := font_vvar(self.font) if len(self.coords) != 0 else nil
		scalars := font_vvar_scalars(self.font) if vvar != nil else nil
		for glyph, out in next(&it) {
			origin := font_types.f48_dot16_from_i32(i32(vorg_vertical_origin_y(vorg, glyph)))
			delta := font_types.F48_DOT16_ZERO
			if vvar != nil {
				delta =
					vvar_v_origin_y_delta_with_scalars(
						vvar,
						glyph,
						self.coords,
						scalars,
					) or_else font_types.F48_DOT16_ZERO
			}
			out^ = convert(glyph, font_types.f48_dot16_saturating_add(origin, delta), data)
		}
		return
	}
	if !glyph_metric_records_is_empty(font_v_metric_records(self.font)) && font_selected_glyf_loca(self.font) != nil {
		ctx := font_outline_context(self.font)
		scale := outline_scale_f32_make(nil, self.units_per_em)
		for glyph, out in next(&it) {
			out^ = convert(glyph, glyf_v_origin_from_context(&ctx.outline_context, &scale, glyph), data)
		}
		return
	}
	fallback(glyphs, data)
}

// Returns `true` where the font provides vertical metrics of its own.
//
// One that does not stacks its glyphs by the line, which is the only
// part of a vertical advance a caller can supply.
@(private)
glyph_metrics_states_vertical_advances :: proc(self: ^Glyph_Metrics) -> bool {
	return !glyph_metric_records_is_empty(font_v_metric_records(self.font))
}

@(private)
glyph_metrics_origin_line :: proc(self: ^Glyph_Metrics) -> Line_Extents(font_types.F48_Dot16) {
	if line, ok := glyph_metrics_line_extents(self); ok {
		return line
	}
	em := f64(self.units_per_em)
	ascender := font_types.f48_dot16_from_f64(em * 0.8)
	return {ascender = ascender, descender = ascender - font_types.f48_dot16_from_i32(i32(self.units_per_em))}
}

@(private = "file")
glyph_metrics_origin_against_ink :: proc(
	self: ^Glyph_Metrics,
	glyph: font_types.Glyph_Id,
	line: Line_Extents(font_types.F48_Dot16),
) -> font_types.F48_Dot16 {
	return glyph_metrics_origin_from_extents(glyph_metrics_extents_exact(self, glyph), line)
}

@(private = "file")
glyph_metrics_origin_from_extents :: proc(
	extents: Maybe(Glyph_Extents(font_types.F48_Dot16)),
	line: Line_Extents(font_types.F48_Dot16),
) -> font_types.F48_Dot16 {
	ink, ok := extents.?
	if !ok {
		return line.ascender
	}
	height := line.ascender - line.descender
	return ink.y_bearing + font_types.F48_Dot16(i64(height - ink.height) >> 1)
}

// The varied half of `glyph_metrics_extents_batched`.
//
// A location moves the points, and the box a glyph states is the one it
// has at the default location, so the answer comes from loading the
// outline. Floating-point deltas are kept until the four bounds are
// measured; the scale decides how to round them.
// Never inlined because that pulls in the loader, whose size no
// unvaried measurement should pay for.
@(private = "file")
glyph_metrics_extents_batched_glyf_varied :: #force_no_inline proc(
	self: ^Glyph_Metrics,
	convert: proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16)), data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	ctx := font_outline_context(self.font)
	it := glyphs
	for glyph, out in next(&it) {
		extents: Maybe(Glyph_Extents(font_types.F48_Dot16))
		if u32(glyph) < self.num_glyphs {
			extents = varied_control_box(&ctx.outline_context, glyph)
		}
		out^ = convert(extents, data)
	}
}

// The charstring half of `glyph_metrics_extents_batched`.
//
// A charstring states no box, so reading one means running it.
// Never inlined for the same reason as the varied arm.
@(private = "file")
glyph_metrics_extents_batched_cff :: #force_no_inline proc(
	self: ^Glyph_Metrics,
	cff: ^Cff_Font,
	source: Outline_Source,
	convert: proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16)), data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	it := glyphs
	for glyph, out in next(&it) {
		out^ = convert(glyph_metrics_cff_extents(self, cff, source, glyph), data)
	}
}

// The Type 1 half of `glyph_metrics_extents_batched`.
//
// Never inlined for the same reason as
// `glyph_metrics_h_advance_batched_type1`.
@(private = "file")
glyph_metrics_extents_batched_type1 :: #force_no_inline proc(
	self: ^Glyph_Metrics,
	font: ^Type1_Instance,
	convert: proc(extents: Maybe(Glyph_Extents(font_types.F48_Dot16)), data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	it := glyphs
	for glyph, out in next(&it) {
		out^ = convert(glyph_metrics_type1_extents(self, font, glyph), data)
	}
}

// The height a glyph advances where the font has no `vmtx`.
//
// The extent of the line, without the gap after it, as HarfBuzz and
// FreeType both take it. A font that states no line at all measures one
// em.
@(private = "file")
glyph_metrics_line_height :: proc(self: ^Glyph_Metrics) -> font_types.F48_Dot16 {
	if line, ok := metrics_h_line(self.global); ok {
		return line.ascender - line.descender
	}
	return font_types.f48_dot16_from_i32(i32(self.units_per_em))
}

// What the two `gvar` closures of the varied advances capture.
@(private = "file")
Phantom_Env :: struct {
	gvar:    ^Selected_Gvar, // Borrowed: valid until the font is destroyed.
	tables:  ^Glyf_Loca, // Borrowed: valid until the font is destroyed.
	coords:  []font_types.F2_Dot14, // Borrowed: valid until the font is destroyed.
	scalars: []font_types.Fixed, // Borrowed: valid until the font is destroyed.
}

// The varied half of `glyph_metrics_v_advance_batched`.
//
// Never inlined for the same reason as the horizontal one.
@(private = "file")
glyph_metrics_v_advance_batched_varied :: #force_no_inline proc(
	self: ^Glyph_Metrics,
	raw: ^Glyph_Metric_Records,
	coords: []font_types.F2_Dot14,
	convert: proc(value: font_types.F48_Dot16, data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	// Ask the table that answers directly, and stop there if it does.
	if vvar := font_vvar(self.font); vvar != nil {
		Env :: struct {
			vvar:    ^Vvar,
			coords:  []font_types.F2_Dot14,
			scalars: []font_types.Fixed,
		}
		env := Env{vvar, coords, font_vvar_scalars(self.font)}
		glyph_metric_records_run_varied(
			raw,
			self.num_glyphs,
			proc(gid: font_types.Glyph_Id, env: ^Env) -> font_types.F48_Dot16 {
				return(
					vvar_advance_delta_with_scalars(
						env.vvar,
						gid,
						env.coords,
						env.scalars,
					) or_else font_types.F48_DOT16_ZERO \
				)
			},
			convert,
			glyphs,
			next,
			&env,
			data,
		)
		return
	}
	// Without `VVAR`, the phantom points answer. The vertical pair runs
	// downward from the origin, so the height is the top less the
	// bottom, the reverse of the width.
	gvar := font_selected_gvar(self.font)
	tables := font_selected_glyf_loca(self.font)
	if gvar != nil && tables != nil {
		env := Phantom_Env{gvar, tables, coords, font_gvar_scalars(self.font)}
		glyph_metric_records_run_varied(
			raw,
			self.num_glyphs,
			proc(gid: font_types.Glyph_Id, env: ^Phantom_Env) -> font_types.F48_Dot16 {
				// A glyph the table says nothing readable about does
				// not move.
				deltas, ok := selected_gvar_phantom_point_deltas_with_scalars(
					env.gvar,
					&env.tables.glyf,
					&env.tables.loca,
					env.coords,
					env.scalars,
					gid,
				)
				if !ok {
					return font_types.F48_DOT16_ZERO
				}
				return font_types.fixed_to_f48dot16(deltas[2].y - deltas[3].y)
			},
			convert,
			glyphs,
			next,
			&env,
			data,
		)
		return
	}
	// A location, but nothing stating what it changes.
	glyph_metric_records_run(raw, self.num_glyphs, convert, glyphs, next, data)
}

// The varied half of `glyph_metrics_h_advance_batched`.
//
// Never inlined because reading `gvar` pulls in a large amount of
// code, whose size would otherwise be charged to every unvaried
// measurement.
@(private = "file")
glyph_metrics_h_advance_batched_varied :: #force_no_inline proc(
	self: ^Glyph_Metrics,
	raw: ^Glyph_Metric_Records,
	coords: []font_types.F2_Dot14,
	convert: proc(value: font_types.F48_Dot16, data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	// Ask the table that answers directly, and stop there if it does.
	if hvar := font_hvar(self.font); hvar != nil {
		Env :: struct {
			hvar:    ^Hvar,
			coords:  []font_types.F2_Dot14,
			scalars: []font_types.Fixed,
		}
		env := Env{hvar, coords, font_hvar_scalars(self.font)}
		glyph_metric_records_run_varied(
			raw,
			self.num_glyphs,
			proc(gid: font_types.Glyph_Id, env: ^Env) -> font_types.F48_Dot16 {
				return(
					hvar_advance_delta_with_scalars(
						env.hvar,
						gid,
						env.coords,
						env.scalars,
					) or_else font_types.F48_DOT16_ZERO \
				)
			},
			convert,
			glyphs,
			next,
			&env,
			data,
		)
		return
	}
	// Without `HVAR`, the answer comes from the phantom points on the
	// outline: an advance spans the two horizontal ones, so a change in
	// it is a change in that span.
	gvar := font_selected_gvar(self.font)
	tables := font_selected_glyf_loca(self.font)
	if gvar != nil && tables != nil {
		env := Phantom_Env{gvar, tables, coords, font_gvar_scalars(self.font)}
		glyph_metric_records_run_varied(
			raw,
			self.num_glyphs,
			proc(gid: font_types.Glyph_Id, env: ^Phantom_Env) -> font_types.F48_Dot16 {
				// A glyph the table says nothing readable about does
				// not move.
				deltas, ok := selected_gvar_phantom_point_deltas_with_scalars(
					env.gvar,
					&env.tables.glyf,
					&env.tables.loca,
					env.coords,
					env.scalars,
					gid,
				)
				if !ok {
					return font_types.F48_DOT16_ZERO
				}
				return font_types.fixed_to_f48dot16(deltas[1].x - deltas[0].x)
			},
			convert,
			glyphs,
			next,
			&env,
			data,
		)
		return
	}
	// A location, but nothing stating what it changes.
	glyph_metric_records_run(raw, self.num_glyphs, convert, glyphs, next, data)
}

// The width of one glyph of a standalone CFF font: zero for a glyph past the
// end, one whose charstring cannot be read, and a negative width.
@(private = "file")
glyph_metrics_standalone_cff_width :: proc(
	self: ^Glyph_Metrics,
	cff: ^Cff_Font,
	glyph: font_types.Glyph_Id,
) -> font_types.F48_Dot16 {
	if u32(glyph) >= self.num_glyphs {
		return font_types.F48_DOT16_ZERO
	}
	index, index_ok := cff_font_subfont_index(cff, glyph)
	if !index_ok {
		return font_types.F48_DOT16_ZERO
	}
	subfont, subfont_ok := font_cff_subfont(self.font, .Cff, index)
	if !subfont_ok {
		return font_types.F48_DOT16_ZERO
	}
	stated, err := cff_font_evaluate_width(cff, &subfont, glyph, self.coords)
	if err != .None {
		return font_types.F48_DOT16_ZERO
	}
	width := stated.? or_else font_types.FIXED_ZERO
	return max(font_types.fixed_to_f48dot16(width), font_types.F48_DOT16_ZERO)
}

// Reads widths from standalone CFF charstrings.
@(private = "file")
glyph_metrics_h_advance_batched_standalone_cff :: #force_no_inline proc(
	self: ^Glyph_Metrics,
	cff: ^Cff_Font,
	convert: proc(value: font_types.F48_Dot16, data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	it := glyphs
	for glyph, out in next(&it) {
		out^ = convert(glyph_metrics_standalone_cff_width(self, cff, glyph), data)
	}
}

// The width is all that is wanted, so the outline is discarded.
@(private = "file")
Width_Only :: struct {
	command_sink: Command_Sink,
}

@(private = "file", rodata)
width_only_vtable := Command_Sink_VTable {
	move_to = proc(sink: ^Command_Sink, _x, _y: font_types.Fixed) {},
	line_to = proc(sink: ^Command_Sink, _x, _y: font_types.Fixed) {},
	curve_to = proc(sink: ^Command_Sink, _cx0, _cy0, _cx1, _cy1, _x, _y: font_types.Fixed) {},
	close = proc(sink: ^Command_Sink) {},
}

// The Type 1 half of `glyph_metrics_h_advance_batched`.
//
// A Type 1 charstring states its own width, so reading one means
// running it. Never inlined because that has nothing in common with
// reading a table, and no `sfnt` should pay for its presence.
@(private = "file")
glyph_metrics_h_advance_batched_type1 :: #force_no_inline proc(
	self: ^Glyph_Metrics,
	font: ^Type1_Instance,
	convert: proc(value: font_types.F48_Dot16, data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	// A charstring states its width in its own space, which the font
	// matrix maps to design units. No size is applied: that is the
	// caller's to do.
	transform := type1_font_transform(font.font, nil)
	it := glyphs
	for gid, out in next(&it) {
		// A charstring states its width before it draws anything, so one
		// that states none is malformed and measures as nothing.
		width := font_types.F48_DOT16_ZERO
		sink := Width_Only {
			command_sink = {vtable = &width_only_vtable},
		}
		if stated, err := type1_instance_evaluate_charstring(font, gid, &sink.command_sink); err == .None {
			if w, ok := stated.?; ok {
				width = font_types.fixed_to_f48dot16(ps_transform_h_metric(&transform, w))
			}
		}
		width = max(width, font_types.F48_DOT16_ZERO)
		out^ = convert(width, data)
	}
}

// Returns `true` if the table states no metrics.
@(private)
glyph_metric_records_is_empty :: proc(self: ^Glyph_Metric_Records) -> bool {
	return len(self.metrics) == 0
}

// Writes the table's value for each glyph.
//
// A stored advance is a `u16`, so this needs neither the saturating sum
// nor the lower bound of `glyph_metric_records_run_varied`.
@(private = "file")
glyph_metric_records_run :: proc(
	self: ^Glyph_Metric_Records,
	num_glyphs: u32,
	convert: proc(value: font_types.F48_Dot16, data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	data: D,
) {
	it := glyphs
	for gid, out in next(&it) {
		out^ = convert(glyph_metric_records_stated_advance(self, num_glyphs, gid), data)
	}
}

// Writes each glyph's advance with `delta` applied.
//
// `delta` is settled before the run, leaving only the branches that turn
// on the glyph. The sum saturates rather than wrapping, and is clamped
// to zero before conversion or scaling.
//
// Glyphs beyond the end of the font measure zero here, as they do
// unvaried.
@(private = "file")
glyph_metric_records_run_varied :: proc(
	self: ^Glyph_Metric_Records,
	num_glyphs: u32,
	delta: proc(gid: font_types.Glyph_Id, data: $E) -> font_types.F48_Dot16,
	convert: proc(value: font_types.F48_Dot16, data: $D) -> $V,
	glyphs: $I,
	next: proc(glyphs: ^I) -> (glyph: font_types.Glyph_Id, out: ^V, ok: bool),
	delta_data: E,
	data: D,
) {
	it := glyphs
	for gid, out in next(&it) {
		// Glyphs beyond the end of the font measure zero, and no
		// delta applies to them. The index map clamps an out of range
		// glyph onto its last entry, so asking would answer with some
		// other glyph's delta.
		advance := font_types.F48_DOT16_ZERO
		if u32(gid) < num_glyphs {
			advance = max(
				font_types.f48_dot16_saturating_add(
					glyph_metric_records_stated_advance(self, num_glyphs, gid),
					delta(gid, delta_data),
				),
				font_types.F48_DOT16_ZERO,
			)
		}
		out^ = convert(advance, data)
	}
}

// Returns the advance the table states for `glyph`, before any location.
//
// A glyph past the end of the font advances by nothing. The last record
// covers every glyph after it, and clamping the index rather than
// falling back on a failed lookup keeps that bound provable, so a run
// compiles without a branch per glyph.
//
// `self.metrics` is never empty here: a caller settles that font before
// the run starts.
@(private)
glyph_metric_records_stated_advance :: proc(
	self: ^Glyph_Metric_Records,
	num_glyphs: u32,
	glyph: font_types.Glyph_Id,
) -> font_types.F48_Dot16 {
	if u32(glyph) >= num_glyphs || len(self.metrics) == 0 {
		return font_types.F48_DOT16_ZERO
	}
	index := min(int(glyph), len(self.metrics) - 1)
	return font_types.f48_dot16_from_i32(i32(long_metric_advance(self.metrics[index])))
}

// Returns the side bearing stated for `glyph`, including the bare
// bearings following the last long metric.
@(private)
glyph_metric_records_stated_side_bearing :: proc(
	self: ^Glyph_Metric_Records,
	glyph: font_types.Glyph_Id,
) -> (
	bearing: font_types.F48_Dot16,
	ok: bool,
) {
	index := int(glyph)
	if index < len(self.metrics) {
		return font_types.f48_dot16_from_i32(i32(long_metric_side_bearing(self.metrics[index]))), true
	}
	tail := index - len(self.metrics)
	if tail >= len(self.bearings) {
		return {}, false
	}
	return font_types.f48_dot16_from_i32(i32(font_types.big_endian_get(self.bearings[tail]))), true
}

// A table that can measure a glyph's ink.
@(private)
Extents_Source :: union #no_nil {
	// A bitmap table. The strike selected for the size measures every glyph.
	Bitmap_Strikes,
	// A `COLR` table of either version.
	// The outlines provide the clip glyphs.
	Extents_Source_Color,
	// A `VARC` table, used for the glyphs it covers.
	Outline_Glyphs,
	Extents_Source_Glyf,
	Extents_Source_Cff,
	Type1_Instance,
}
@(private)
Extents_Source_Color :: struct {
	color_glyphs:   Color_Glyphs,
	outline_glyphs: Outline_Glyphs,
}
@(private)
Extents_Source_Glyf :: struct {
	glyf: ^Glyf, // Borrowed: valid until the font is destroyed.
	loca: ^Loca, // Borrowed: valid until the font is destroyed.
}
@(private)
Extents_Source_Cff :: struct {
	font:   ^Cff_Font, // Borrowed: valid until the font is destroyed.
	source: Outline_Source,
}

// The sources available in a font, in the order they are tried.
//
// The three bitmap tables, `COLR` and `VARC` take an entry each, and the
// four outline sources share one, so six entries always suffice.
@(private)
Extents_Sources :: struct {
	items: [MAX_EXTENTS_SOURCES]Maybe(Extents_Source),
	len:   int,
}

// The most entries `Extents_Sources` holds.
@(private = "file")
MAX_EXTENTS_SOURCES :: 6

@(private)
extents_sources_make :: proc(metrics: ^Glyph_Metrics) -> Extents_Sources {
	font := metrics.font
	sources: Extents_Sources
	// `VARC` composites are drawn over the base the order chooses, so
	// both come from one view of the outlines.
	outlines := font_outline_glyphs_with(font, metrics.order)
	base_taken := false
	order := glyph_source_order_iter(metrics.order)
	for format in glyph_source_order_iter_next(&order) {
		source: Maybe(Extents_Source)
		switch format {
		case .Sbix, .Cbdt, .Ebdt:
			bitmaps := font_bitmap_strikes_with(font, glyph_source_order_make({format}))
			if !bitmap_strikes_is_empty(&bitmaps) {
				source = Extents_Source(bitmaps)
			}
		case .Colr:
			colors := font_color_glyphs(font)
			// Clips are outlines whatever the order says, so an
			// order with no outline source clips with the font's
			// default outlines, as `color_glyph_extents` does.
			clips := font_outline_glyphs(font) if outline_glyphs_is_empty(&outlines) else outlines
			if !color_glyphs_is_empty(colors) {
				source = Extents_Source(Extents_Source_Color{colors, clips})
			}
		case .Varc:
			if outline_glyphs_has_varc(&outlines) {
				source = Extents_Source(outlines)
			}
		case .Glyf, .Cff2, .Cff, .Type1:
			// Only the base the outlines chose answers, at its own
			// place in the order.
			base, has_base := outline_glyphs_underlying_source(&outlines)
			if !has_base || base_taken || glyph_source_from_outline_source(base) != format {
				continue
			}
			base_taken = true
			switch base {
			case .Glyf:
				if tables := font_selected_glyf_loca(font); tables != nil {
					source = Extents_Source(Extents_Source_Glyf{&tables.glyf, &tables.loca})
				}
			// The outlines found the charstrings, in the tables
			// or standing alone.
			case .Cff2, .Cff:
				if cff := outline_glyphs_cff_font(&outlines); cff != nil {
					source = Extents_Source(Extents_Source_Cff{cff, base})
				}
			case .Type1:
				if type1, ok := font_type1_instance(font); ok {
					source = Extents_Source(type1)
				}
			case .Varc:
			}
		}
		if source != nil {
			sources.items[sources.len] = source
			sources.len += 1
		}
	}
	return sources
}

@(private = "file")
extents_sources_is_empty :: proc(self: ^Extents_Sources) -> bool {
	return self.len == 0
}

// Returns the source if there is exactly one.
@(private = "file")
extents_sources_only :: proc(self: ^Extents_Sources) -> (Extents_Source, bool) {
	if self.len != 1 {
		return {}, false
	}
	return self.items[0].?
}

// The cursor of `extents_sources_iter`.
@(private)
Extents_Sources_Iter :: struct {
	sources: ^Extents_Sources, // Borrowed: valid while the cursor is used.
	index:   int,
}

@(private)
extents_sources_iter :: proc(self: ^Extents_Sources) -> Extents_Sources_Iter {
	return {sources = self}
}

// The next source. Borrowed: valid while the sources are.
@(private)
extents_sources_iter_next :: proc(it: ^Extents_Sources_Iter) -> (source: ^Extents_Source, ok: bool) {
	for it.index < it.sources.len {
		item := &it.sources.items[it.index]
		it.index += 1
		if found, has_source := &item.?; has_source {
			return found, true
		}
	}
	return nil, false
}

// Widens floating-point extents to the fixed-point type the metrics report.
@(private)
exact_extents :: proc(extents: Glyph_Extents(f32)) -> Glyph_Extents(font_types.F48_Dot16) {
	exact :: proc(value: f32) -> font_types.F48_Dot16 {
		return font_types.f48_dot16_from_f64(f64(value))
	}
	return {
		x_bearing = exact(extents.x_bearing),
		y_bearing = exact(extents.y_bearing),
		width = exact(extents.width),
		height = exact(extents.height),
	}
}

// The metrics of a font that states none.
@(private, rodata)
empty_glyph_metrics := Glyph_Metric_Records{}

// Turns the corners of a box into a bearing and a size.
//
// The corners can be in either order. A reversed box still has a
// non-negative size.
@(private)
extents_from_corners :: proc(x_min, y_min, x_max, y_max: font_types.F48_Dot16) -> Glyph_Extents(font_types.F48_Dot16) {
	return glyph_extents_from_bounding_box(
		font_types.Bounding_Box(font_types.F48_Dot16){x_min = x_min, y_min = y_min, x_max = x_max, y_max = y_max},
	)
}

// Turns a charstring's box into a bearing and a size.
@(private = "file")
extents_from_bounds :: proc(bounds: font_types.Bounding_Box(font_types.Fixed)) -> Glyph_Extents(font_types.F48_Dot16) {
	return extents_from_corners(
		font_types.fixed_to_f48dot16(bounds.x_min),
		font_types.fixed_to_f48dot16(bounds.y_min),
		font_types.fixed_to_f48dot16(bounds.x_max),
		font_types.fixed_to_f48dot16(bounds.y_max),
	)
}

// The box a loaded outline's points stay within.
//
// The control points count, so this is what the glyph states as its own box
// rather than the tighter box its curves keep to. A scale can round the
// finished bounds after applying floating-point variation deltas.
@(private = "file")
control_box :: proc(points: []font_types.Point(f32)) -> (extents: Glyph_Extents(font_types.F48_Dot16), ok: bool) {
	if len(points) == 0 {
		return {}, false
	}
	first := points[0]
	x_min, y_min := first.x, first.y
	x_max, y_max := first.x, first.y
	for point in points[1:] {
		x_min = support.min_num(x_min, point.x)
		y_min = support.min_num(y_min, point.y)
		x_max = support.max_num(x_max, point.x)
		y_max = support.max_num(y_max, point.y)
	}
	as_fixed :: proc(value: f32) -> font_types.F48_Dot16 {
		return font_types.f48_dot16_from_f64(f64(value))
	}
	return extents_from_corners(as_fixed(x_min), as_fixed(y_min), as_fixed(x_max), as_fixed(y_max)), true
}

// What the two `with_scratch` closures below capture.
@(private = "file")
Load_Env :: struct {
	ctx:     ^Outline_Context, // Borrowed: valid for the call.
	plan:    Outline_Plan,
	scale:   Outline_Scale_F32,
	lengths: Buffer_Lengths,
}

// Loads the outline into `block`, which the result borrows.
@(private = "file")
load_env_load :: proc(self: ^Load_Env, block: []u8) -> (outline: Outline_Ref(f32), ok: bool) {
	buffers, buffers_err := buffers_from_bytes(f32, f32, block, &self.lengths)
	if buffers_err != .None {
		return {}, false
	}
	loaded, err := outline_plan_load(&self.plan, self.ctx, &self.scale, buffers, nil)
	return loaded, err == .None
}

// The box a glyph's points stay within, at the location `tables` states.
//
// How much scratch space a glyph takes is known only once its plan is read,
// and it is finished with by the time this returns, so the space comes from
// `with_scratch` rather than an allocation per glyph.
@(private = "file")
varied_control_box :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> Maybe(Glyph_Extents(font_types.F48_Dot16)) {
	Extents :: Maybe(Glyph_Extents(font_types.F48_Dot16))
	plan, err := outline_plan_make(ctx, glyph)
	if err != .None {
		return nil
	}
	env := Load_Env {
		ctx     = ctx,
		plan    = plan,
		scale   = outline_scale_f32_make(nil, outline_context_units_per_em(ctx)),
		lengths = outline_plan_buffer_lengths(&plan, Outline_Scale_F32),
	}
	return with_scratch(
		buffer_lengths_packed_len(&env.lengths, Outline_Scale_F32),
		proc(block: []u8, env: ^Load_Env) -> Extents {
			outline, ok := load_env_load(env, block)
			if !ok {
				return nil
			}
			return control_box(outline.points) or_else {}
		},
		&env,
	)
}

// The loaded top phantom point, retaining fractional gvar deltas.
@(private = "file")
glyf_v_origin_from_context :: proc(
	ctx: ^Outline_Context,
	scale: ^Outline_Scale_F32,
	glyph: font_types.Glyph_Id,
) -> Maybe(font_types.F48_Dot16) {
	Origin :: Maybe(font_types.F48_Dot16)
	plan, err := outline_plan_make(ctx, glyph)
	if err != .None {
		return nil
	}
	env := Load_Env {
		ctx     = ctx,
		plan    = plan,
		scale   = scale^,
		lengths = outline_plan_buffer_lengths(&plan, Outline_Scale_F32),
	}
	return with_scratch(
		buffer_lengths_packed_len(&env.lengths, Outline_Scale_F32),
		proc(block: []u8, env: ^Load_Env) -> Origin {
			outline, ok := load_env_load(env, block)
			if !ok {
				return nil
			}
			return font_types.f48_dot16_from_f64(f64(outline.phantom[2].y))
		},
		&env,
	)
}
