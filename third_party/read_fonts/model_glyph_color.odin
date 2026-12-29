package mln_third_party_read_fonts

// Color glyphs.
//
// A `COLR` glyph is painted through a sequence of `Paint_Sink` callbacks
// for transforms, clips, fills and layers. Version 0 glyphs are layers of
// solid-filled outlines. Version 1 adds gradients, transforms and
// compositing. `color_glyph_paint` paints both versions in font units at
// the font's location.
//
// A brush names its colors by their index in a palette of the `CPAL` table,
// which `font_palettes` reads.

import font_types "mln:third_party/font_types"

// A color of a palette.
Color :: Color_Record

// A color stop of a gradient.
//
// Gradients passed to a `Paint_Sink` always have their stops normalized to
// the range 0 to 1.
//
// The layout is fixed, so a C caller can read a slice of these as an array.
Color_Stop :: struct {
	// The position of the stop along the gradient, from 0 to 1.
	offset:        f32,
	// The index of the color in a `CPAL` palette.
	palette_index: u16,
	// A multiplier applied to the alpha of the color.
	alpha:         f32,
}
#assert(size_of(Color_Stop) == 12)
#assert(offset_of(Color_Stop, offset) == 0)
#assert(offset_of(Color_Stop, palette_index) == 4)
#assert(offset_of(Color_Stop, alpha) == 8)

// A solid color or gradient used to fill a region.
//
// Gradients are normalized. A linear gradient is reduced to two points with
// its stops between them. Other gradients have their stops in the range 0
// to 1, with their geometry adjusted to match.
Brush :: union #no_nil {
	Brush_Solid,
	Brush_Linear_Gradient,
	Brush_Radial_Gradient,
	Brush_Sweep_Gradient,
}

// A solid fill with the color at `palette_index`, multiplied by `alpha`.
Brush_Solid :: struct {
	palette_index: u16,
	alpha:         f32,
}

// A linear gradient from `p0` to `p1`, reduced from the three points in
// the table.
//
// With one stop, the fill is the solid color of that stop.
Brush_Linear_Gradient :: struct {
	p0:          font_types.Point(f32),
	p1:          font_types.Point(f32),
	color_stops: []Color_Stop, // Borrowed: valid until the sink's callback returns.
	extend:      Extend,
}

// A radial gradient between two circles.
//
// Normalizing the stops can produce a negative radius. In that case, the
// color line is truncated where the interpolated radius reaches zero.
Brush_Radial_Gradient :: struct {
	c0:          font_types.Point(f32),
	r0:          f32,
	c1:          font_types.Point(f32),
	r1:          f32,
	color_stops: []Color_Stop, // Borrowed: valid until the sink's callback returns.
	extend:      Extend,
}

// A sweep gradient around `c0`, with angles in degrees clockwise.
//
// This is the reverse of the direction in the table. Normalizing the
// stops can move the angles outside 0 to 360. Only that range is drawn.
Brush_Sweep_Gradient :: struct {
	c0:          font_types.Point(f32),
	start_angle: f32,
	end_angle:   f32,
	color_stops: []Color_Stop, // Borrowed: valid until the sink's callback returns.
	extend:      Extend,
}

// Whether a sink painted a nested color glyph from its own cache.
//
// Returned from `paint_sink_paint_cached` when one color
// glyph paints another.
Paint_Cached :: enum u8 {
	// The sink painted the glyph itself.
	Ok,
	// The sink has no cached copy, so the paint graph of the glyph is
	// traversed.
	Unimplemented,
}

// Receives the operations that paint a color glyph.
//
// Each callback is one canvas operation. `color_glyph_paint` calls them
// with values in font units. A sink that draws at a specific size scales
// them by `size / upem`.
//
// An interface: an implementation embeds a `Paint_Sink` and finds itself from
// it with `container_of`; callers borrow `^Paint_Sink`.
Paint_Sink :: struct {
	vtable: ^Paint_Sink_VTable,
}

Paint_Sink_VTable :: struct {
	// Concatenates `transform` to the current transformation matrix.
	push_transform:      proc(sink: ^Paint_Sink, transform: font_types.Matrix(f32)),
	// Restores the transformation matrix from before the last
	// `push_transform`.
	pop_transform:       proc(sink: ^Paint_Sink),
	// Clips to the outline of `glyph`.
	push_clip_glyph:     proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id),
	// Clips to `clip_box`.
	push_clip_box:       proc(sink: ^Paint_Sink, clip_box: font_types.Bounding_Box(f32)),
	// Restores the clip from before the last `push_clip_glyph` or
	// `push_clip_box`.
	pop_clip:            proc(sink: ^Paint_Sink),
	// Fills the current clip with `brush`.
	fill:                proc(sink: ^Paint_Sink, brush: Brush),
	// Clips to the outline of `glyph` and fills it with `brush`, with
	// `brush_transform` applied to the brush alone.
	//
	// The default implementation (nil) uses the other callbacks. Override it
	// if the graphics library can fill a path in one call.
	fill_glyph:          proc(
		sink: ^Paint_Sink,
		glyph: font_types.Glyph_Id,
		brush_transform: Maybe(font_types.Matrix(f32)),
		brush: Brush,
	),
	// Paints a nested color glyph from the sink's cache, if it has one.
	//
	// The glyph is painted unscaled under the current transformation
	// matrix. The default implementation (nil) has no cache, so the paint
	// graph of the glyph is traversed.
	paint_cached:        proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id) -> (painted: Paint_Cached, err: Error),
	// Pushes a new layer that `pop_layer` composites onto the layer below
	// with `composite_mode`.
	push_layer:          proc(sink: ^Paint_Sink, composite_mode: Composite_Mode),
	// Composites the last layer onto the layer below, using the mode passed
	// to the matching `push_layer`. The default (nil) does nothing.
	pop_layer:           proc(sink: ^Paint_Sink),
	// Same as `pop_layer`, but also receives the composite mode.
	//
	// Use this for a graphics library that needs the mode when the layer is
	// popped. Only one of the two methods needs an implementation. The
	// default (nil) calls `pop_layer`.
	pop_layer_with_mode: proc(sink: ^Paint_Sink, composite_mode: Composite_Mode),
}

// Concatenates `transform` to the current transformation matrix.
paint_sink_push_transform :: proc(sink: ^Paint_Sink, transform: font_types.Matrix(f32)) {
	sink.vtable.push_transform(sink, transform)
}

// Restores the transformation matrix from before the last
// `paint_sink_push_transform`.
paint_sink_pop_transform :: proc(sink: ^Paint_Sink) {
	sink.vtable.pop_transform(sink)
}

// Clips to the outline of `glyph`.
paint_sink_push_clip_glyph :: proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id) {
	sink.vtable.push_clip_glyph(sink, glyph)
}

// Clips to `clip_box`.
paint_sink_push_clip_box :: proc(sink: ^Paint_Sink, clip_box: font_types.Bounding_Box(f32)) {
	sink.vtable.push_clip_box(sink, clip_box)
}

// Restores the clip from before the last `paint_sink_push_clip_glyph` or
// `paint_sink_push_clip_box`.
paint_sink_pop_clip :: proc(sink: ^Paint_Sink) {
	sink.vtable.pop_clip(sink)
}

// Fills the current clip with `brush`.
paint_sink_fill :: proc(sink: ^Paint_Sink, brush: Brush) {
	sink.vtable.fill(sink, brush)
}

// Clips to the outline of `glyph` and fills it with `brush`, with
// `brush_transform` applied to the brush alone.
//
// Without an override, it uses the other callbacks: the clip, then the
// transform (if there is one) around the fill.
paint_sink_fill_glyph :: proc(
	sink: ^Paint_Sink,
	glyph: font_types.Glyph_Id,
	brush_transform: Maybe(font_types.Matrix(f32)),
	brush: Brush,
) {
	if sink.vtable.fill_glyph != nil {
		sink.vtable.fill_glyph(sink, glyph, brush_transform, brush)
		return
	}
	paint_sink_push_clip_glyph(sink, glyph)
	if wrap_in_transform, ok := brush_transform.?; ok {
		paint_sink_push_transform(sink, wrap_in_transform)
		paint_sink_fill(sink, brush)
		paint_sink_pop_transform(sink)
	} else {
		paint_sink_fill(sink, brush)
	}
	paint_sink_pop_clip(sink)
}

// Paints a nested color glyph from the sink's cache, if it has one.
//
// The glyph is painted unscaled under the current transformation matrix.
// Without an override there is no cache, and the result is `.Unimplemented`:
// the paint graph of the glyph is traversed.
paint_sink_paint_cached :: proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id) -> (painted: Paint_Cached, err: Error) {
	if sink.vtable.paint_cached != nil {
		return sink.vtable.paint_cached(sink, glyph)
	}
	return .Unimplemented, .None
}

// Pushes a new layer that `paint_sink_pop_layer` composites onto the layer
// below with `composite_mode`.
paint_sink_push_layer :: proc(sink: ^Paint_Sink, composite_mode: Composite_Mode) {
	sink.vtable.push_layer(sink, composite_mode)
}

// Composites the last layer onto the layer below, using the mode passed
// to the matching `paint_sink_push_layer`. Without an override, it does
// nothing.
paint_sink_pop_layer :: proc(sink: ^Paint_Sink) {
	if sink.vtable.pop_layer != nil {
		sink.vtable.pop_layer(sink)
	}
}

// Same as `paint_sink_pop_layer`, but also gives the sink the composite
// mode. Without an override, it calls `paint_sink_pop_layer`.
paint_sink_pop_layer_with_mode :: proc(sink: ^Paint_Sink, composite_mode: Composite_Mode) {
	if sink.vtable.pop_layer_with_mode != nil {
		sink.vtable.pop_layer_with_mode(sink, composite_mode)
		return
	}
	paint_sink_pop_layer(sink)
}

// The version of the `COLR` table.
Color_Version :: enum u8 {
	// Layered outlines, each filled with a solid color.
	V0,
	// A paint graph.
	V1,
}

// Provides access to the color glyphs in a font.
//
// Glyphs are painted at the location of the font. This type is cheap to
// create and copy because it borrows tables that the font has already
// parsed.
Color_Glyphs :: struct {
	font:   ^Font, // Borrowed: valid until the font is destroyed.
	tables: ^Colr_Tables, // Borrowed: valid until the font is destroyed; nil for none.
}

// Returns true if the font has no `COLR` table.
color_glyphs_is_empty :: proc(self: Color_Glyphs) -> bool {
	return self.tables == nil
}

// Returns the version of the `COLR` table. `ok` is false if the font has
// no `COLR` table, or one of a version that the format doesn't define.
color_glyphs_version :: proc(self: Color_Glyphs) -> (version: Color_Version, ok: bool) {
	if self.tables == nil {
		return {}, false
	}
	switch colr_version(&self.tables.colr) {
	case 0:
		return .V0, true
	case 1:
		return .V1, true
	}
	return {}, false
}

// Returns the color glyph for `glyph` painted with the given `version`
// of `COLR`, if the table has one. It borrows the font.
color_glyphs_get_with_version :: proc(
	self: Color_Glyphs,
	glyph: font_types.Glyph_Id,
	version: Color_Version,
) -> (
	color_glyph: Color_Glyph,
	ok: bool,
) {
	if self.tables == nil {
		return {}, false
	}
	colr := &self.tables.colr
	root: Root
	switch version {
	case .V0:
		root = colr_v0_base_glyph(colr, glyph) or_return
	case .V1:
		paint, paint_id := colr_v1_base_glyph(colr, glyph) or_return
		root = Root_V1{paint, paint_id}
	}
	return {glyphs = self, glyph = glyph, root = root}, true
}

// Returns the color glyph for `glyph`. It borrows the font.
//
// Uses version 1 of the table if it has the glyph, and version 0
// otherwise.
color_glyphs_get :: proc(self: Color_Glyphs, glyph: font_types.Glyph_Id) -> (color_glyph: Color_Glyph, ok: bool) {
	color_glyph, ok = color_glyphs_get_with_version(self, glyph, .V1)
	if !ok {
		color_glyph, ok = color_glyphs_get_with_version(self, glyph, .V0)
	}
	return color_glyph, ok
}

// Returns the ink bounds of `glyph` in font units, measured as HarfBuzz
// measures a color glyph.
//
// Uses the clip box of a version 1 glyph if it has one. Otherwise the
// glyph is painted, from either version, and its fills are measured.
// `ok` is false if the table has no color glyph for `glyph` or
// painting it fails. A fill clipped to an outline measures the outline
// in `outlines`.
@(private)
color_glyphs_extents :: proc(
	self: Color_Glyphs,
	glyph: font_types.Glyph_Id,
	outlines: Outline_Glyphs,
) -> (
	extents: Glyph_Extents(f32),
	ok: bool,
) {
	color_glyph := color_glyphs_get(self, glyph) or_return
	measured, err := color_glyph_extents_with(&color_glyph, outlines)
	if err != .None {
		return
	}
	return measured, true
}

@(private = "file")
color_glyphs_instance :: proc(self: Color_Glyphs) -> (instance: Colr_Instance, ok: bool) {
	if self.tables == nil {
		return {}, false
	}
	return {tables = self.tables, coords = font_normalized_coords(self.font), scalars = font_colr_scalars(self.font)},
		true
}

// A color glyph, ready to paint through a `Paint_Sink`.
//
// It borrows the font.
Color_Glyph :: struct {
	glyphs: Color_Glyphs,
	glyph:  font_types.Glyph_Id,
	root:   Root,
}

@(private = "file")
Root :: union #no_nil {
	// Version 0: a range of layer indices.
	Range(int),
	Root_V1,
}

// Version 1: the root of the paint graph.
@(private = "file")
Root_V1 :: struct {
	paint:    Paint,
	paint_id: Paint_Id,
}

// Returns the `COLR` version used to paint this glyph.
color_glyph_version :: proc(self: ^Color_Glyph) -> Color_Version {
	switch _ in self.root {
	case Range(int):
		return .V0
	case Root_V1:
		return .V1
	}
	return {}
}

// Returns the clip box for the glyph, in font units at the font's
// location, if the table defines one.
//
// Only version 1 tables define clip boxes.
color_glyph_clip_box :: proc(self: ^Color_Glyph) -> (box: font_types.Bounding_Box(f32), ok: bool) {
	instance := color_glyphs_instance(self.glyphs) or_return
	return get_clipbox_font_units(&instance, self.glyph)
}

// Returns the clip box used by `color_glyph_extents`, with
// variation deltas rounded to whole units as in HarfBuzz.
@(private = "file")
color_glyph_clip_box_for_extents :: proc(self: ^Color_Glyph) -> (box: font_types.Bounding_Box(f32), ok: bool) {
	instance := color_glyphs_instance(self.glyphs) or_return
	clip_box := colr_v1_clip_box(&instance.tables.colr, self.glyph) or_return
	return resolve_clip_box_for_extents(&instance, &clip_box), true
}

// Paints the glyph into `sink`, in font units at the font's location.
//
// A version 1 glyph is clipped to its clip box, if it has one, and its
// paint graph is traversed from the root. A version 0 glyph fills each
// of its layers in order.
color_glyph_paint :: proc(self: ^Color_Glyph, sink: ^Paint_Sink) -> Error {
	instance, ok := color_glyphs_instance(self.glyphs)
	if !ok {
		return .Malformed
	}
	switch &root in self.root {
	case Root_V1:
		clip_box, has_clip_box := get_clipbox_font_units(&instance, self.glyph)
		if has_clip_box {
			paint_sink_push_clip_box(sink, clip_box)
		}
		decycler: Paint_Decycler
		cycle_guard, enter_err := decycler_enter(&decycler, root.paint_id)
		error_from_decycler_error(enter_err) or_return
		state := traversal_state_make(instance, sink)
		resolved, err := traversal_state_resolve_paint(&state, &root.paint)
		if err == .None {
			err = traverse_with_callbacks(&resolved, &state, cycle_guard.decycler, 0)
		}
		if has_clip_box {
			paint_sink_pop_clip(sink)
		}
		return err
	case Range(int):
		return traverse_v0_range(root, &instance, sink)
	}
	return .None
}

// Returns the ink bounds of the glyph in font units.
//
// Uses the clip box if the table defines one. Otherwise the glyph is
// painted and the bounds of its fills are returned. A fill clipped to an
// outline is measured by the control box of that outline. A glyph that
// paints nothing has zero extents.
color_glyph_extents :: proc(self: ^Color_Glyph) -> (extents: Glyph_Extents(f32), err: Error) {
	return color_glyph_extents_with(self, font_outline_glyphs(self.glyphs.font))
}

// `color_glyph_extents`, measuring clip glyphs in `outlines`.
@(private = "file")
color_glyph_extents_with :: proc(
	self: ^Color_Glyph,
	outlines: Outline_Glyphs,
) -> (
	extents: Glyph_Extents(f32),
	err: Error,
) {
	if clip_box, ok := color_glyph_clip_box_for_extents(self); ok {
		return glyph_extents_from_bounding_box(clip_box), .None
	}
	sink := bounds_sink_make(outlines)
	color_glyph_paint(self, &sink.paint_sink) or_return
	return glyph_extents_from_bounding_box(bounds_sink_bounds(&sink)), .None
}

// A single color palette.
Palette :: struct {
	cpal:   ^Cpal, // Borrowed: valid until the font is destroyed.
	// The color records for this palette.
	colors: []Color, // Borrowed: valid until the font is destroyed.
	// The palette index in the table.
	index:  u32,
}

// Returns the colors in the palette. They borrow the font.
palette_colors :: proc(self: Palette) -> []Color {
	return self.colors
}

// Returns whether the palette is meant for a light or dark background,
// if the table provides this.
palette_palette_type :: proc(self: Palette) -> (type: Palette_Type, ok: bool) {
	types, err := cpal_palette_types_array(self.cpal) or_return
	if err != nil || int(self.index) >= len(types) {
		return {}, false
	}
	return palette_type_from_raw(Palette_Type, types[self.index].raw), true
}

// Returns the name ID for the palette label, if the table has one.
palette_label :: proc(self: Palette) -> (name_id: font_types.Name_Id, ok: bool) {
	labels, err := cpal_palette_labels_array(self.cpal) or_return
	if err != nil {
		return {}, false
	}
	return palette_name_id(labels, self.index)
}

// Returns the palette index in the table.
palette_index :: proc(self: Palette) -> u32 {
	return self.index
}

// The name ID at `index` of a `CPAL` table's label array, unless it is the one
// that stands for no label.
@(private = "file")
palette_name_id :: proc(
	labels: []font_types.Big_Endian(font_types.Name_Id),
	index: u32,
) -> (
	name_id: font_types.Name_Id,
	ok: bool,
) {
	if int(index) >= len(labels) {
		return {}, false
	}
	name_id = font_types.big_endian_get(labels[index])
	if u16(name_id) == 0xFFFF {
		return {}, false
	}
	return name_id, true
}

// Provides access to the color palettes in a font.
Palettes :: struct {
	cpal: ^Cpal, // Borrowed: valid until the font is destroyed; nil for none.
}

// Returns the number of palettes, or zero if the font has no `CPAL`
// table.
palettes_len :: proc(self: Palettes) -> u32 {
	if self.cpal == nil {
		return 0
	}
	return u32(cpal_num_palettes(self.cpal))
}

// Returns true if there are no palettes.
palettes_is_empty :: proc(self: Palettes) -> bool {
	return palettes_len(self) == 0
}

// Returns the palette at `index`. Index zero is the default palette.
palettes_get :: proc(self: Palettes, index: u32) -> (palette: Palette, ok: bool) {
	if self.cpal == nil {
		return {}, false
	}
	indices := cpal_color_record_indices(self.cpal)
	if int(index) >= len(indices) {
		return {}, false
	}
	start := int(font_types.big_endian_get(indices[index]))
	end := start + int(cpal_num_palette_entries(self.cpal))
	colors, err := cpal_color_records_array(self.cpal) or_return
	if err != nil || end > len(colors) {
		return {}, false
	}
	return {cpal = self.cpal, colors = colors[start:end], index = index}, true
}

// Returns the next palette at or after `index`, in index order, and moves
// `index` past it. Skips a palette whose colors the table does not hold.
palettes_iter_next :: proc(self: Palettes, index: ^u32) -> (palette: Palette, ok: bool) {
	for index^ < palettes_len(self) {
		palette, ok = palettes_get(self, index^)
		index^ += 1
		if ok {
			return palette, true
		}
	}
	return {}, false
}

// Returns the name ID for the label of the color at `color_index`, if
// the table has one.
//
// The label applies to that color in every palette.
palettes_color_label :: proc(self: Palettes, color_index: u32) -> (name_id: font_types.Name_Id, ok: bool) {
	if self.cpal == nil {
		return {}, false
	}
	labels, err := cpal_palette_entry_labels_array(self.cpal) or_return
	if err != nil {
		return {}, false
	}
	return palette_name_id(labels, color_index)
}
