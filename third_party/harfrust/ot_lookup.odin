package mln_third_party_harfrust

// The types of cached GSUB and GPOS lookups. ot_lookup_2.odin builds and walks
// them.

import "base:runtime"
import "core:sync"
import "mln:support"
import read_fonts "mln:third_party/read_fonts"

// One lookup's slot in a `Lookup_Cache`.
@(private)
Lookup_Cache_Slot :: struct {
	once:  sync.Once,
	value: ^Shared_Lookup, // Owned; nil when the lookup failed to parse.
}

// The lookups of GSUB or GPOS, each parsed on first use. Crosses threads.
@(private)
Lookup_Cache :: struct {
	allocator: runtime.Allocator, // The lookups come from it.
	// Sized once: a slot holds a `sync.Once`, so it never moves.
	lookups:   [dynamic]Lookup_Cache_Slot, // Owned.
	// The font's shared tables, which lookups are cached against.
	tables:    ^read_fonts.Tables, // Strong; nil for none.
	is_subst:  bool,
	budget:    ^Shared_Budget, // Strong; nil for none.
}

// The budget that a font's two lookup caches share.
@(private)
Shared_Budget :: struct {
	using arc: support.Arc,
	budget:    Budget,
}

@(private)
LOOKUP_CACHE_EMPTY :: Lookup_Cache{}

@(private)
lookup_cache_destroy :: proc(self: ^Lookup_Cache) {
	for slot in self.lookups {
		if slot.value != nil {
			shared_lookup_destroy(slot.value, self.allocator)
			free(slot.value, self.allocator)
		}
	}
	delete(self.lookups)
	support.arc_release(self.tables)
	support.arc_release(self.budget)
	self^ = {}
}

// A cached lookup kept with the data it borrows: the font's tables, or the
// bytes of a lookup made up for a font that lacks one.
@(private)
Shared_Lookup :: struct {
	owner:  ^support.Arc, // Strong: a `read_fonts.Tables` or synthesized bytes.
	lookup: Cached_Lookup,
}

// `allocator` is the one the lookup was built with.
@(private)
shared_lookup_destroy :: proc(self: ^Shared_Lookup, allocator := context.allocator) {
	cached_lookup_destroy(&self.lookup, allocator)
	support.arc_release(self.owner)
	self^ = {}
}

// A lookup with its subtables parsed.
@(private)
Cached_Lookup :: struct {
	props:            u32,
	is_subst:         bool,
	is_reversed:      bool,
	digest:           Set_Digest,
	digest_second:    Set_Digest,
	// The subtable that uses the buffer's glyph-info cache, if any.
	hot_subtable:     Maybe(int),
	// Whether the hot subtable keeps glyph classes in the glyph-info cache.
	uses_class_cache: bool,
	// Applies the subtables in turn, chosen for their number and kinds.
	walk:             Walk_Fn,
	subtables:        [dynamic]Cached_Subtable, // Owned.
}

@(private)
cached_lookup_destroy :: proc(self: ^Cached_Lookup, allocator := context.allocator) {
	support.destroy_list(&self.subtables, cached_subtable_destroy, allocator)
	self^ = {}
}

// Applies the subtables of a lookup until one applies. `ok` is false if none
// did.
@(private)
Walk_Fn :: #type proc(lookup: ^Cached_Lookup, ctx: ^Apply_Context, use_cache: bool) -> (ok: bool)

// A parsed subtable and the functions that apply it.
@(private)
Cached_Subtable :: struct {
	kind:           Cached_Subtable_Kind, // Owned.
	// The glyphs the subtable may apply to.
	digest:         Set_Digest,
	// The coverage of the glyph that a match starts at.
	coverage:       Coverage,
	coverage_cache: Coverage_Cache, // Owned.
	// How `kind` applies.
	fns:            ^Kind_Fns, // Borrowed: a static table.
	// `fns.apply_sharing`, kept here for the pair walk.
	apply_sharing:  Apply_Sharing_Fn,
}

@(private)
cached_subtable_destroy :: proc(self: ^Cached_Subtable, allocator := context.allocator) {
	cached_subtable_kind_destroy(&self.kind, allocator)
	coverage_cache_destroy(&self.coverage_cache, allocator)
	self^ = {}
}

// Remembers whether a glyph is covered: 0 if it is, else 1.
@(private)
Binary_Cache :: Cache(
	14, // KEY_BITS
	1, // VALUE_BITS
	256, // CACHE_SIZE
	u8, // STORAGE_BITS: 8
)

// Remembers the coverage index of a glyph, or only whether it has one, for a
// kind that ignores the index: a covered glyph then has index 0. nil for none.
@(private)
Coverage_Cache :: union {
	^Mapping_Cache, // Owned.
	^Binary_Cache, // Owned.
}

@(private)
coverage_cache_destroy :: proc(self: ^Coverage_Cache, allocator := context.allocator) {
	switch cache in self {
	case ^Mapping_Cache:
		free(cache, allocator)
	case ^Binary_Cache:
		free(cache, allocator)
	}
	self^ = nil
}

// Applies a subtable of one kind at the given coverage index, returning false
// for any other kind.
@(private)
Apply_Fn :: #type proc(subtable: ^Cached_Subtable, ctx: ^Apply_Context, index: u32) -> (ok: bool)

// Applies a subtable of one kind, sharing the search for a pair's second
// glyph with the other subtables of its lookup.
@(private)
Apply_Sharing_Fn :: #type proc(
	subtable: ^Cached_Subtable,
	ctx: ^Apply_Context,
	index: u32,
	second: ^Second_Glyph,
) -> (
	ok: bool,
)

// How a kind of subtable applies.
@(private)
Kind_Fns :: struct {
	// Applies without and with the glyph-info class cache.
	apply:               [2]Apply_Fn,
	apply_sharing:       Apply_Sharing_Fn,
	// Whether the kind adjusts pairs and uses the shared second glyph.
	shares_second_glyph: bool,
}

// A parsed subtable with the data derived from it. Kinds whose data is much
// larger than the rest are boxed (Owned pointers), so that they don't set
// the size of every subtable.
@(private)
Cached_Subtable_Kind :: union #no_nil {
	Single_Subst1,
	Single_Subst2,
	Multiple_Subst1,
	Alternate_Subst1,
	Ligature_Subst1,
	Reverse_Chain_Subst1,
	Single_Pos1,
	Single_Pos2,
	Pair_Pos1,
	^Pair_Pos2,
	Pair_Kern1,
	^Pair_Kern2,
	Cursive_Pos1,
	^Mark_Base_Pos1,
	^Mark_Lig_Pos1,
	^Mark_Mark_Pos1,
	Chain_Context1,
	^Chain_Context2,
	Chain_Context3,
}

@(private)
cached_subtable_kind_destroy :: proc(self: ^Cached_Subtable_Kind, allocator := context.allocator) {
	switch &data in self {
	case Single_Subst1, Single_Subst2, Multiple_Subst1, Alternate_Subst1, Ligature_Subst1:
	case Reverse_Chain_Subst1:
		reverse_chain_subst1_destroy(&data, allocator)
	case Single_Pos1, Single_Pos2:
	case Pair_Pos1:
		pair_pos1_destroy(&data, allocator)
	case ^Pair_Pos2:
		pair_pos2_destroy(data, allocator)
		free(data, allocator)
	case Pair_Kern1:
		pair_kern1_destroy(&data, allocator)
	case ^Pair_Kern2:
		pair_kern2_destroy(data, allocator)
		free(data, allocator)
	case Cursive_Pos1:
	case ^Mark_Base_Pos1:
		free(data, allocator)
	case ^Mark_Lig_Pos1:
		free(data, allocator)
	case ^Mark_Mark_Pos1:
		free(data, allocator)
	case Chain_Context1:
	case ^Chain_Context2:
		chain_context2_destroy(data, allocator)
		free(data, allocator)
	case Chain_Context3:
		chain_context3_destroy(&data, allocator)
	}
	self^ = {}
}

// Big-endian unsigned integers of one width, two or three bytes, read from
// an array in place. Glyph IDs, offsets and rule values of the original and
// extended formats share code through it.
@(private)
Uints :: struct {
	bytes: []u8, // Borrowed from the font.
	len:   u32,
	width: u8,
}

// Unsigned integers of `W` bytes, read in place: glyph IDs, classes or
// offsets whose width a hot path fixes at compile time.
@(private)
Values :: struct($W: int) {
	values: [][W]u8, // Borrowed from the font.
}

// An array of offsets to child tables, with the data they are relative to.
@(private)
Offsets :: struct {
	data:    read_fonts.Font_Data,
	offsets: Uints,
}
