package mln_third_party_harfrust

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

@(private = "file")
Digest_Mask :: u64

@(private = "file", rodata)
hb_set_digest_shifts := [3]u32{4, 0, 6}
@(private = "file")
N :: len(hb_set_digest_shifts)
@(private = "file")
MASK_BITS :: u32(8 * size_of(Digest_Mask))
@(private = "file")
MB1 :: MASK_BITS - 1
@(private = "file")
ONE :: Digest_Mask(1)
@(private = "file")
ALL :: max(Digest_Mask)

// A small bloom-like filter over glyph ids. The zero value is empty.
@(private)
Set_Digest :: struct {
	masks: [N]Digest_Mask,
}

@(private)
set_digest_from_coverage :: proc(coverage: ^read_fonts.Coverage_Table) -> (digest: Set_Digest) {
	set_digest_add_coverage(&digest, coverage)
	return digest
}

@(private)
SET_DIGEST_FULL :: Set_Digest {
	masks = {ALL, ALL, ALL},
}

@(private)
set_digest_union :: proc "contextless" (self: ^Set_Digest, other: ^Set_Digest) {
	for &mask, i in self.masks {
		mask |= other.masks[i]
	}
}

@(private)
set_digest_add :: proc "contextless" (self: ^Set_Digest, g: u32) {
	for shift, i in hb_set_digest_shifts {
		self.masks[i] |= ONE << ((g >> shift) & MB1)
	}
}

@(private)
set_digest_add_range :: proc "contextless" (self: ^Set_Digest, a: u32, b: u32) -> bool {
	a := Digest_Mask(a)
	b := Digest_Mask(b)

	if self^ == SET_DIGEST_FULL {
		return false
	}

	changed := false
	for shift, i in hb_set_digest_shifts {
		if (b >> shift) - (a >> shift) >= Digest_Mask(MB1) { 	// Wraps when `b` is less than `a`.
			self.masks[i] = ALL
		} else {
			ma := ONE << ((a >> shift) & Digest_Mask(MB1))
			mb := ONE << ((b >> shift) & Digest_Mask(MB1))
			self.masks[i] |= mb + (mb - ma) - Digest_Mask(mb < ma) // The bits from `ma` to `mb`, around the end if `mb` is the lower one.
			changed = true
		}
	}
	return changed
}

@(private)
set_digest_add_coverage :: proc(self: ^Set_Digest, coverage: ^read_fonts.Coverage_Table) {
	switch &table in coverage {
	case read_fonts.Coverage_Format1:
		for glyph in read_fonts.coverage_format1_glyph_array(&table) {
			set_digest_add(self, u32(font_types.big_endian_get(glyph)))
		}
	case read_fonts.Coverage_Format2:
		for range in read_fonts.coverage_format2_range_records(&table) {
			set_digest_add_range(
				self,
				u32(read_fonts.range_record_start_glyph_id(range)),
				u32(read_fonts.range_record_end_glyph_id(range)),
			)
		}
	case read_fonts.Coverage_Format3:
		for glyph in read_fonts.coverage_format3_glyph_array(&table) {
			set_digest_add(self, font_types.glyph_id24_to_u32(font_types.big_endian_get(glyph)))
		}
	case read_fonts.Coverage_Format4:
		for range in read_fonts.coverage_format4_range_records(&table) {
			set_digest_add_range(
				self,
				font_types.glyph_id24_to_u32(read_fonts.range_record2_start_glyph_id(range)),
				font_types.glyph_id24_to_u32(read_fonts.range_record2_end_glyph_id(range)),
			)
		}
	}
}

@(private)
set_digest_may_have :: proc "contextless" (self: ^Set_Digest, g: u32) -> bool {
	for shift, i in hb_set_digest_shifts {
		if self.masks[i] & (ONE << ((g >> shift) & MB1)) == 0 {
			return false
		}
	}
	return true
}

@(private)
set_digest_may_intersect :: proc "contextless" (self: ^Set_Digest, other: ^Set_Digest) -> bool {
	for mask, i in self.masks {
		if mask & other.masks[i] == 0 {
			return false
		}
	}
	return true
}
