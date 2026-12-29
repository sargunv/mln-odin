package mln_third_party_read_fonts

// Parsing for CFF FDSelect tables.
//
// The raw formats, `Fd_Select` and its members, are in generated_cff.odin.

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// Returns the associated font DICT index for the given glyph identifier; `ok`
// is false if the table has none for it.
fd_select_font_index :: proc(self: ^Fd_Select, glyph_id: font_types.Glyph_Id) -> (index: u16, ok: bool) {
	switch &fds in self {
	// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-11-fdselect-format-0>
	case Fd_Select_Format0:
		fd_indices := fd_select_format0_fds(&fds)
		gid := int(glyph_id)
		if gid >= len(fd_indices) {
			return
		}
		return u16(fd_indices[gid]), true
	// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-12-fdselect-format-3>
	case Fd_Select_Format3:
		ranges := fd_select_format3_ranges(&fds)
		gid := u32(glyph_id)
		found_ix, found := support.binary_search_by(
			ranges,
			gid,
			proc(range: Fd_Select_Range3, gid: u32) -> slice.Ordering {
				return slice.cmp(u32(fd_select_range3_first(range)), gid)
			},
		)
		ix := found_ix if found else max(found_ix - 1, 0)
		if ix >= len(ranges) {
			return
		}
		range := ranges[ix]
		if !(u32(fd_select_range3_first(range)) <= gid && gid < u32(fd_select_format3_sentinel(&fds))) {
			return
		}
		return u16(range.fd), true
	// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-14-fdselect-format-4>
	case Fd_Select_Format4:
		ranges := fd_select_format4_ranges(&fds)
		gid := u32(glyph_id)
		found_ix, found := support.binary_search_by(
			ranges,
			gid,
			proc(range: Fd_Select_Range4, gid: u32) -> slice.Ordering {
				return slice.cmp(fd_select_range4_first(range), gid)
			},
		)
		ix := found_ix if found else max(found_ix - 1, 0)
		if ix >= len(ranges) {
			return
		}
		range := ranges[ix]
		if !(fd_select_range4_first(range) <= gid && gid < fd_select_format4_sentinel(&fds)) {
			return
		}
		return fd_select_range4_fd(range), true
	}
	return
}
