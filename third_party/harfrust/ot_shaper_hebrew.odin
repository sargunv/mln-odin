package mln_third_party_harfrust

// The shaper of Hebrew: presentation forms for fonts without mark
// positioning, and the order of three marks under one letter.

import "core:slice"
import font_types "mln:third_party/font_types"

@(private, rodata)
hebrew_shaper := Ot_Shaper {
	normalization_preference = .Auto,
	compose                  = hebrew_compose,
	gpos_tag                 = font_types.Tag{'h', 'e', 'b', 'r'},
	reorder_marks            = reorder_marks_hebrew,
	zero_width_marks         = .By_Gdef_Late,
	fallback_position        = true,
}

@(private = "file")
reorder_marks_hebrew :: proc(_: ^Shape_Plan, buffer: ^Buffer, start: int, end: int) {
	marks: []Glyph_Info
	if start <= end && end <= len(buffer.info) {
		marks = buffer.info[start:end]
	}
	for offset in 0 ..< len(marks) - 2 {
		c0 := glyph_info_modified_combining_class(&marks[offset])
		c1 := glyph_info_modified_combining_class(&marks[offset + 1])
		c2 := glyph_info_modified_combining_class(&marks[offset + 2])

		// patach or qamats
		if (c0 == MODIFIED_COMBINING_CLASS_CCC17 || c0 == MODIFIED_COMBINING_CLASS_CCC18) &&
		   // sheva or hiriq
		   (c1 == MODIFIED_COMBINING_CLASS_CCC10 || c1 == MODIFIED_COMBINING_CLASS_CCC14) &&
		   // meteg or below
		   (c2 == MODIFIED_COMBINING_CLASS_CCC22 || c2 == COMBINING_CLASS_BELOW) {
			i := start + offset + 2
			buffer_merge_clusters(buffer, i - 1, i + 1)
			slice.swap(buffer.info[:], i - 1, i)
			break
		}
	}
}

@(private = "file", rodata)
s_dagesh_forms := [27]Codepoint {
	0xFB30, // ALEF
	0xFB31, // BET
	0xFB32, // GIMEL
	0xFB33, // DALET
	0xFB34, // HE
	0xFB35, // VAV
	0xFB36, // ZAYIN
	0x0000, // HET
	0xFB38, // TET
	0xFB39, // YOD
	0xFB3A, // FINAL KAF
	0xFB3B, // KAF
	0xFB3C, // LAMED
	0x0000, // FINAL MEM
	0xFB3E, // MEM
	0x0000, // FINAL NUN
	0xFB40, // NUN
	0xFB41, // SAMEKH
	0x0000, // AYIN
	0xFB43, // FINAL PE
	0xFB44, // PE
	0x0000, // FINAL TSADI
	0xFB46, // TSADI
	0xFB47, // QOF
	0xFB48, // RESH
	0xFB49, // SHIN
	0xFB4A, // TAV
}

// Composes as Unicode does, and to the presentation forms that Unicode leaves
// out of composition when the font has no mark positioning. `ok` is false when
// the two do not compose.
@(private = "file")
hebrew_compose :: proc(ctx: ^Normalize_Context, a: Codepoint, b: Codepoint) -> (ab: Codepoint, ok: bool) {
	// Hebrew presentation-form shaping.
	// https://bugzilla.mozilla.org/show_bug.cgi?id=728866
	// Hebrew presentation forms with dagesh, for characters U+05D0..05EA;
	// Note that some letters do not have a dagesh presForm encoded.
	if ab, ok = compose_impl(a, b); ok {
		return
	}
	if ctx.plan.has_gpos_mark {
		return 0, false
	}
	// Special-case Hebrew presentation forms that are excluded from
	// standard normalization, but wanted for old fonts.
	switch b {
	case 0x05B4:
		// HIRIQ
		if a == 0x05D9 {
			return 0xFB1D, true // YOD
		}
	case 0x05B7:
		// PATAH
		switch a {
		case 0x05D9:
			return 0xFB1F, true // YIDDISH YOD YOD
		case 0x05D0:
			return 0xFB2E, true // ALEF
		}
	case 0x05B8:
		// QAMATS
		if a == 0x05D0 {
			return 0xFB2F, true // ALEF
		}
	case 0x05B9:
		// HOLAM
		if a == 0x05D5 {
			return 0xFB4B, true // VAV
		}
	case 0x05BC:
		// DAGESH
		switch a {
		case 0x05D0 ..= 0x05EA:
			if c_ := s_dagesh_forms[a - 0x05D0]; c_ != 0 {
				return c_, true
			}
		case 0xFB2A:
			return 0xFB2C, true // SHIN WITH SHIN DOT
		case 0xFB2B:
			return 0xFB2D, true // SHIN WITH SIN DOT
		}
	case 0x05BF:
		// RAFE
		switch a {
		case 0x05D1:
			return 0xFB4C, true // BET
		case 0x05DB:
			return 0xFB4D, true // KAF
		case 0x05E4:
			return 0xFB4E, true // PE
		}
	case 0x05C1:
		// SHIN DOT
		switch a {
		case 0x05E9:
			return 0xFB2A, true // SHIN
		case 0xFB49:
			return 0xFB2C, true // SHIN WITH DAGESH
		}
	case 0x05C2:
		// SIN DOT
		switch a {
		case 0x05E9:
			return 0xFB2B, true // SHIN
		case 0xFB49:
			return 0xFB2D, true // SHIN WITH DAGESH
		}
	}
	return 0, false
}
