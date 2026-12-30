package mln_third_party_harfrust

// Applying the `trak` table: extra advances that depend on the point size,
// interpolated between the table's sizes and tracks.

import "base:intrinsics"
import "core:math"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Adds the tracking of the font's `trak` table at `point_size` to the first
// glyph of every grapheme. Returns false when the font has no table.
@(private)
trak_apply :: proc(
	_: ^Shape_Plan,
	layout: Layout_Data,
	scale: Scale,
	point_size: Maybe(f32),
	buffer: ^Buffer,
) -> (
	ok: bool,
) {
	trak := (&layout.aat.tables.trak.?) or_return
	ptem := point_size.? or_else 0.0
	if ptem <= 0.0 {
		ptem = 12.0 // CoreText fallback
	}

	if !buffer.have_positions {
		buffer_clear_positions(buffer)
	}

	scale := scale
	horizontal := direction_is_horizontal(buffer.direction)
	advance_to_add :=
		scale_x_f(&scale, trak_get_h_tracking(trak, ptem, 0.0)) if horizontal else scale_y_f(&scale, trak_get_v_tracking(trak, ptem, 0.0))

	count := buffer.len
	for start, end := 0, 0; start < count; start = end {
		end = buffer_next_grapheme(buffer, start)
		if start < len(buffer.pos) {
			pos := &buffer.pos[start]
			if horizontal {
				pos.x_advance = intrinsics.saturating_add(pos.x_advance, advance_to_add)
			} else {
				pos.y_advance = intrinsics.saturating_sub(pos.y_advance, advance_to_add)
			}
		}
	}

	return true
}

// Keep tracking fractional; scale_x_f rounds once, matching HarfBuzz's
// em_scalef (the interpolated value is generally not a whole font unit).
@(private = "file")
trak_get_h_tracking :: proc(self: ^read_fonts.Trak, ptem: f32, track: f32) -> f32 {
	data, err, ok := read_fonts.trak_horiz(self)
	if err != nil || !ok {
		return 0.0
	}
	return track_data_get_tracking(&data, read_fonts.trak_offset_data(self), ptem, track)
}

@(private = "file")
trak_get_v_tracking :: proc(self: ^read_fonts.Trak, ptem: f32, track: f32) -> f32 {
	data, err, ok := read_fonts.trak_vert(self)
	if err != nil || !ok {
		return 0.0
	}
	return track_data_get_tracking(&data, read_fonts.trak_offset_data(self), ptem, track)
}

// `offset_data` is the `trak` table's data. 0 when the sizes or the tracks
// are missing.
@(private = "file")
track_data_get_tracking :: proc(
	self: ^read_fonts.Track_Data,
	offset_data: read_fonts.Font_Data,
	ptem: f32,
	track: f32,
) -> f32 {
	sizes := read_fonts.track_data_size_table(self, offset_data)
	if len(sizes) == 0 {
		return 0.0
	}

	tracks := read_fonts.track_data_track_table(self)
	if len(tracks) == 0 {
		return 0.0
	}

	get_value :: proc(
		entry: read_fonts.Track_Table_Entry,
		offset_data: read_fonts.Font_Data,
		ptem: f32,
		sizes: []font_types.Big_Endian(font_types.Fixed),
	) -> f32 {
		values := read_fonts.track_table_entry_per_size_values(entry, offset_data, u16(len(sizes)))
		if values == nil {
			return 0.0
		}
		return track_table_entry_get_value(entry, ptem, sizes, values)
	}
	track_at :: proc(tracks: []read_fonts.Track_Table_Entry, i: int) -> f32 {
		return font_types.fixed_to_f32(read_fonts.track_table_entry_track(tracks[i]))
	}

	if len(tracks) == 1 {
		return get_value(tracks[0], offset_data, ptem, sizes)
	}

	i := 0
	j := len(tracks) - 1

	for i + 1 < len(tracks) && track_at(tracks, i + 1) <= track {
		i += 1
	}
	for j > 0 && track_at(tracks, j - 1) >= track {
		j -= 1
	}

	if i == j {
		return get_value(tracks[i], offset_data, ptem, sizes)
	}

	t0 := track_at(tracks, i)
	t1 := track_at(tracks, j)
	a := get_value(tracks[i], offset_data, ptem, sizes)
	b := get_value(tracks[j], offset_data, ptem, sizes)

	if t0 == t1 { 	// The same track twice.
		return support.midpoint(a, b)
	}

	interp := (track - t0) / (t1 - t0)
	return a + interp * (b - a)
}

// The entry's value at `ptem`, interpolated between the sizes around it.
@(private = "file")
track_table_entry_get_value :: proc(
	self: read_fonts.Track_Table_Entry,
	ptem: f32,
	sizes: []font_types.Big_Endian(font_types.Fixed),
	values: []font_types.Big_Endian(i16),
) -> f32 {
	n := min(len(sizes), len(values))
	if n == 0 {
		return 0.0
	}

	for i in 0 ..< n {
		size_pt := font_types.fixed_to_f32(font_types.big_endian_get(sizes[i]))
		if size_pt >= ptem {
			if i == 0 {
				return f32(font_types.big_endian_get(values[0]))
			}

			s0 := font_types.fixed_to_f32(font_types.big_endian_get(sizes[i - 1]))
			s1 := size_pt
			v0 := f32(font_types.big_endian_get(values[i - 1]))
			v1 := f32(font_types.big_endian_get(values[i]))

			if abs(s1 - s0) < math.F32_EPSILON {
				return support.midpoint(v0, v1)
			}

			t := (ptem - s0) / (s1 - s0)
			return v0 + t * (v1 - v0)
		}
	}

	return f32(font_types.big_endian_get(values[n - 1]))
}
