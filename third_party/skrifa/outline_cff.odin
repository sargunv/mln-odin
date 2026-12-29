package mln_third_party_skrifa

// Support for scaling CFF outlines.
//
// What the scaler's PostScript hinter needs besides its hints: the hinting
// scale, and the sink that applies a font matrix to hinted coordinates. The
// scaler reads fonts through read_fonts' `Cff_Font`.

import "base:intrinsics"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// When hinting, use a modified scale factor.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psft.c#L279>
@(private)
scale_for_hinting :: proc(scale: Maybe(font_types.Fixed)) -> font_types.Fixed {
	bits := i32(scale.? or_else font_types.FIXED_ONE)
	return font_types.Fixed(intrinsics.saturating_add(bits, 32) / 64)
}

// Command sink adapter that applies a transform to hinted coordinates.
@(private)
Hinted_Transforming_Sink :: struct {
	command_sink: read_fonts.Command_Sink,
	inner:        ^read_fonts.Command_Sink, // Borrowed: valid while this sink is used.
	matrix_:      read_fonts.Font_Matrix `debug:"matrix"`,
}

@(private)
hinted_transforming_sink_make :: proc(
	sink: ^read_fonts.Command_Sink,
	matrix_: read_fonts.Font_Matrix,
) -> Hinted_Transforming_Sink {
	return {command_sink = {vtable = &hinted_transforming_sink_vtable}, inner = sink, matrix_ = matrix_}
}

@(private)
hinted_transforming_sink_transform :: proc(
	self: ^Hinted_Transforming_Sink,
	x, y: font_types.Fixed,
) -> (
	font_types.Fixed,
	font_types.Fixed,
) {
	// FreeType applies the transform to 26.6 values but we maintain
	// values in 16.16 so convert, transform and then convert back
	tx, ty := font_types.matrix_transform(
		&self.matrix_,
		font_types.Fixed(i32(x) >> 10),
		font_types.Fixed(i32(y) >> 10),
	)
	return font_types.Fixed(i32(tx) << 10), font_types.Fixed(i32(ty) << 10)
}

@(private = "file", rodata)
hinted_transforming_sink_vtable := read_fonts.Command_Sink_VTable {
	hstem        = hinted_transforming_sink_hstem,
	vstem        = hinted_transforming_sink_vstem,
	hint_mask    = hinted_transforming_sink_hint_mask,
	counter_mask = hinted_transforming_sink_counter_mask,
	clear_hints  = hinted_transforming_sink_clear_hints,
	move_to      = hinted_transforming_sink_move_to,
	line_to      = hinted_transforming_sink_line_to,
	curve_to     = hinted_transforming_sink_curve_to,
	close        = hinted_transforming_sink_close,
	finish       = hinted_transforming_sink_finish,
}

@(private = "file")
hinted_transforming_sink_hstem :: proc(sink: ^read_fonts.Command_Sink, y, dy: font_types.Fixed) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	read_fonts.command_sink_hstem(self.inner, y, dy)
}

@(private = "file")
hinted_transforming_sink_vstem :: proc(sink: ^read_fonts.Command_Sink, x, dx: font_types.Fixed) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	read_fonts.command_sink_vstem(self.inner, x, dx)
}

@(private = "file")
hinted_transforming_sink_hint_mask :: proc(sink: ^read_fonts.Command_Sink, mask: []u8) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	read_fonts.command_sink_hint_mask(self.inner, mask)
}

@(private = "file")
hinted_transforming_sink_counter_mask :: proc(sink: ^read_fonts.Command_Sink, mask: []u8) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	read_fonts.command_sink_counter_mask(self.inner, mask)
}

@(private = "file")
hinted_transforming_sink_clear_hints :: proc(sink: ^read_fonts.Command_Sink) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	read_fonts.command_sink_clear_hints(self.inner)
}

@(private = "file")
hinted_transforming_sink_move_to :: proc(sink: ^read_fonts.Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	tx, ty := hinted_transforming_sink_transform(self, x, y)
	read_fonts.command_sink_move_to(self.inner, tx, ty)
}

@(private = "file")
hinted_transforming_sink_line_to :: proc(sink: ^read_fonts.Command_Sink, x, y: font_types.Fixed) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	tx, ty := hinted_transforming_sink_transform(self, x, y)
	read_fonts.command_sink_line_to(self.inner, tx, ty)
}

@(private = "file")
hinted_transforming_sink_curve_to :: proc(sink: ^read_fonts.Command_Sink, cx1, cy1, cx2, cy2, x, y: font_types.Fixed) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	tcx1, tcy1 := hinted_transforming_sink_transform(self, cx1, cy1)
	tcx2, tcy2 := hinted_transforming_sink_transform(self, cx2, cy2)
	tx, ty := hinted_transforming_sink_transform(self, x, y)
	read_fonts.command_sink_curve_to(self.inner, tcx1, tcy1, tcx2, tcy2, tx, ty)
}

@(private = "file")
hinted_transforming_sink_close :: proc(sink: ^read_fonts.Command_Sink) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	read_fonts.command_sink_close(self.inner)
}

@(private = "file")
hinted_transforming_sink_finish :: proc(sink: ^read_fonts.Command_Sink) {
	self := container_of(sink, Hinted_Transforming_Sink, "command_sink")
	read_fonts.command_sink_finish(self.inner)
}
