package mln_third_party_harfrust

// Reading a lookup and deriving the data its subtables apply with. This file
// holds the module's types and constants; ot_lookup_build_2.odin builds.

import read_fonts "mln:third_party/read_fonts"

// Subtables past this many in a lookup get no glyph lookup caches.
@(private)
MAX_CACHED_SUBTABLES :: 8

// Coverages of fewer than 8 glyphs or ranges get no cache: searching them
// costs about as much as a cache hit, and a cache takes 512 bytes.
@(private)
MIN_CACHED_COVERAGE_COST :: u32(4)

// The same for a cache that only says whether a glyph is covered, which takes
// half as much: three cost bits means at least four glyph or range records.
@(private)
MIN_CACHED_MEMBERSHIP_COST :: u32(3)

// A malformed subtable is skipped; exhausted preprocessing aborts its lookup.
// `.None` is success.
@(private)
Build_Error :: enum u8 {
	None,
	Invalid,
	Exhausted,
}

// A subtable together with what its lookup needs to know about it.
@(private)
Built_Subtable :: struct {
	subtable:            Cached_Subtable, // Owned.
	digest_second:       Set_Digest,
	cache_cost:          u32,
	// Whether the subtable adjusts pairs and shares the second glyph.
	shares_second_glyph: bool,
}

// Where a subtable is and how to cache it.
@(private)
Source :: struct {
	table_data:  read_fonts.Font_Data,
	offset:      int,
	is_subst:    bool,
	// Whether the lookup is applied backward, as its first subtable says.
	is_reversed: bool,
	with_caches: bool,
	budget:      ^Budget, // Borrowed.
}
