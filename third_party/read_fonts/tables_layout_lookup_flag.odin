package mln_third_party_read_fonts

// The lookup flag type.
//
// This is kind-of-but-not-quite-exactly a bit enumeration: the high byte is a
// number, so it is not a `bit_set`.

// The [LookupFlag](https://learn.microsoft.com/en-us/typography/opentype/spec/chapter2#lookupFlag) bit enumeration.
//
// NOTE: `|` makes garbage of two flags whose mark attachment classes differ.
Lookup_Flag :: distinct u16

// This bit relates only to the correct processing of GPOS type 3 (cursive attachment) lookups
//
// When this bit is set, the last glyph in a given sequence to which the cursive
// attachment lookup is applied, will be positioned on the baseline.
LOOKUP_FLAG_RIGHT_TO_LEFT :: Lookup_Flag(0x0001)
// If set, skips over base glyphs
LOOKUP_FLAG_IGNORE_BASE_GLYPHS :: Lookup_Flag(0x002)
// If set, skips over ligatures
LOOKUP_FLAG_IGNORE_LIGATURES :: Lookup_Flag(0x004)
// If set, skips over all combining marks
LOOKUP_FLAG_IGNORE_MARKS :: Lookup_Flag(0x008)
// If set, indicates that the lookup table structure is followed by a MarkFilteringSet field.
//
// The layout engine skips over all mark glyphs not in the mark filtering set indicated.
LOOKUP_FLAG_USE_MARK_FILTERING_SET :: Lookup_Flag(0x010)

// union of all flags, above
@(private = "file")
LOOKUP_FLAG_FLAG_MASK :: Lookup_Flag(0x1F)

// Returns the difference between the flags in `self` and `other`.
lookup_flag_sub :: #force_inline proc "contextless" (self, rhs: Lookup_Flag) -> Lookup_Flag {
	return Lookup_Flag(u16(self) & ~u16(rhs))
}

// Construct a LookupFlag from a raw value, discarding invalid bits
lookup_flag_from_bits_truncate :: proc "contextless" (bits_: u16) -> Lookup_Flag {
	VALID_BITS :: ~u16(0x00E0)
	return Lookup_Flag(bits_ & VALID_BITS)
}

// Returns `true` if all of the flags in `other` are contained within `self`.
lookup_flag_contains :: #force_inline proc "contextless" (self: Lookup_Flag, other: Lookup_Flag) -> bool {
	// only count flag bits
	other := u16(other) & u16(LOOKUP_FLAG_FLAG_MASK)
	return (u16(self) & other) == other
}

// If not zero, skips over all marks of attachment type different from specified.
lookup_flag_mark_attachment_class :: proc "contextless" (self: Lookup_Flag) -> (class: u16, ok: bool) {
	val := u16(self) & 0xff00
	if val == 0 {
		return {}, false
	}
	return val >> 8, true
}

// If not zero, skips over all marks of attachment type different from specified.
lookup_flag_set_mark_attachment_class :: proc "contextless" (self: ^Lookup_Flag, val: u16) {
	shifted := (val & 0xff) << 8
	self^ = Lookup_Flag((u16(self^) & 0xff) | shifted)
}

// Reads the flag from its big-endian bytes.
lookup_flag_from_raw :: #force_inline proc "contextless" (raw: [2]u8) -> Lookup_Flag {
	return Lookup_Flag(u16(raw[0]) << 8 | u16(raw[1]))
}
