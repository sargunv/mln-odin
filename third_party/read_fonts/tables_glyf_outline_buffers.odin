package mln_third_party_read_fonts

// Scratch space for loading an outline, and how much to supply.

import font_types "mln:third_party/font_types"

// Scratch space for `outline_plan_load`.
//
// Every buffer comes from the caller. Size them with
// `outline_plan_buffer_lengths`; a buffer shorter than that is reported as
// `Error.Insufficient_Memory`, not overrun.
//
// `C` and `D` are the types of the scale's coordinates and deltas: `F26_Dot6`
// and `Fixed` for `Outline_Scale26_Dot6`, `f32` and `f32` for
// `Outline_Scale_F32`, and `i32` and `Fixed` for `Unscaled`.
Buffers :: struct($C, $D: typeid) {
	// Receives the loaded points.
	points:           []font_types.Point(C), // Borrowed: valid until the load returns.
	// Receives the point flags.
	flags:            []Point_Flags, // Borrowed: valid until the load returns.
	// Receives the contour end point indices.
	contours:         []u16, // Borrowed: valid until the load returns.
	// Font unit coordinates. Read only when `outline_scale_needs_unscaled`,
	// and may be empty otherwise.
	unscaled:         []font_types.Point(i32), // Borrowed: valid until the load returns.
	// Variation delta scratch. May be empty for a static instance.
	deltas:           []font_types.Point(D), // Borrowed: valid until the load returns.
	// Delta interpolation scratch. May be empty for a static instance.
	iup:              []font_types.Point(D), // Borrowed: valid until the load returns.
	// Per-component delta stack. May be empty for a static instance.
	composite_deltas: []font_types.Point(D), // Borrowed: valid until the load returns.
}

// How long each scratch buffer an outline needs has to be.
//
// These are element counts, not byte lengths: the element types differ per
// buffer and, for the coordinate buffers, per scale. For the bytes one
// block needs to hold them all, see `buffer_lengths_packed_len`.
//
// Created by `outline_plan_buffer_lengths`.
Buffer_Lengths :: struct {
	// Scaled points, including phantom points. The flag buffer is this long
	// too, since there is one flag per point.
	points:           u32,
	// Contour end point indices.
	contours:         u32,
	// Points in font units, or zero when the scale does not keep them.
	unscaled:         u32,
	// Accumulated variation deltas, or zero for a non-variable draw.
	deltas:           u32,
	// Working space for interpolating sparse deltas.
	iup:              u32,
	// Per-component deltas for composite glyphs.
	composite_deltas: u32,
}

// The number of bytes `buffers_from_bytes` needs to carve every buffer from
// one block, for the scale `S`.
//
// Includes room to align the block, which need not be aligned already.
// Zero when the outline needs no storage.
buffer_lengths_packed_len :: proc(
	self: ^Buffer_Lengths,
	$S: typeid,
) -> int where S == Outline_Scale26_Dot6 ||
	S == Outline_Scale_F32 ||
	S == Unscaled {
	// The types of the scale's coordinates and deltas.
	when S == Outline_Scale26_Dot6 {
		Coord :: font_types.F26_Dot6
		Delta :: font_types.Fixed
	} else when S == Outline_Scale_F32 {
		Coord :: f32
		Delta :: f32
	} else {
		Coord :: i32
		Delta :: font_types.Fixed
	}
	coord := size_of(font_types.Point(Coord))
	delta := size_of(font_types.Point(Delta))
	size :=
		int(self.points) * (coord + size_of(Point_Flags)) +
		int(self.contours) * size_of(u16) +
		int(self.unscaled) * size_of(font_types.Point(i32)) +
		int(self.deltas + self.iup + self.composite_deltas) * delta
	if size == 0 {
		return 0
	}
	// Buffers are carved out in descending order of alignment, so only the
	// first one can need padding, and one alignment's worth covers it.
	return(
		size +
		max(align_of(font_types.Point(Coord)), align_of(font_types.Point(Delta)), align_of(font_types.Point(i32))) \
	)
}

// Carves all seven buffers out of one block of bytes.
//
// For a caller with its own allocator, or one that prefers a single
// allocation per draw. `bytes` must be at least `buffer_lengths_packed_len`
// long and need not be aligned. The buffers borrow `bytes`.
buffers_from_bytes :: proc(
	$C, $D: typeid,
	bytes_: []u8,
	lengths: ^Buffer_Lengths,
) -> (
	buffers: Buffers(C, D),
	err: Error,
) {
	// Descending alignment, so only the first allocation can need padding.
	points, bytes_1 := take(font_types.Point(C), bytes_, lengths.points) or_return
	unscaled, bytes_2 := take(font_types.Point(i32), bytes_1, lengths.unscaled) or_return
	deltas, bytes_3 := take(font_types.Point(D), bytes_2, lengths.deltas) or_return
	iup, bytes_4 := take(font_types.Point(D), bytes_3, lengths.iup) or_return
	composite_deltas, bytes_5 := take(font_types.Point(D), bytes_4, lengths.composite_deltas) or_return
	contours, bytes_6 := take(u16, bytes_5, lengths.contours) or_return
	flags, _ := take(Point_Flags, bytes_6, lengths.points) or_return
	return {
			points = points,
			flags = flags,
			contours = contours,
			unscaled = unscaled,
			deltas = deltas,
			iup = iup,
			composite_deltas = composite_deltas,
		},
		.None
}

// Takes a `len_` element slice of `T` off the front of `bytes`, in the terms
// an outline reports.
@(private = "file")
take :: proc($T: typeid, bytes_: []u8, len_: u32) -> (mine: []T, rest: []u8, err: Error) {
	ok: bool
	mine, rest, ok = take_slice(T, bytes_, int(len_))
	if !ok {
		return nil, nil, .Insufficient_Memory
	}
	return mine, rest, .None
}
