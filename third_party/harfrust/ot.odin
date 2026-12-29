package mln_third_party_harfrust

// OpenType layout data. This file holds the module's types, constants and
// statics; ot_2.odin builds and reads them.

import "base:runtime"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The bits of a lookup's flags, as fonts store them.
@(private)
LOOKUP_FLAGS_RIGHT_TO_LEFT :: u16(0x0001)
@(private)
LOOKUP_FLAGS_IGNORE_BASE_GLYPHS :: u16(0x0002)
@(private)
LOOKUP_FLAGS_IGNORE_LIGATURES :: u16(0x0004)
@(private)
LOOKUP_FLAGS_IGNORE_MARKS :: u16(0x0008)
@(private)
LOOKUP_FLAGS_IGNORE_FLAGS :: u16(0x000E)
@(private)
LOOKUP_FLAGS_USE_MARK_FILTERING_SET :: u16(0x0010)
@(private)
LOOKUP_FLAGS_MARK_ATTACHMENT_TYPE_MASK :: u16(0xFF00)

// A font's GSUB/GPOS/GDEF lookups and caches, built once per font. Owned by
// a `Layout_Cache`; free it with `ot_cache_destroy`. Its caches are atomic, so
// one cache serves concurrent shaping. Crosses threads.
@(private)
Ot_Cache :: struct {
	allocator:              runtime.Allocator, // `tables` comes from it.
	gsub:                   Lookup_Cache,
	gpos:                   Lookup_Cache,
	gdef_glyph_props_cache: Mapping_Cache,
	// Nil for none.
	tables:                 ^Cached_Tables_Yoke, // Owned.
	has_gdef:               bool,
	gsub_len:               u32,
	gdef_len:               u32,
}

// `yoke` borrows from the tables that `cart` keeps alive.
@(private)
Cached_Tables_Yoke :: struct {
	cart: ^read_fonts.Tables, // Strong.
	yoke: Cached_Tables,
}

@(private)
ot_cache_destroy :: proc(self: ^Ot_Cache) {
	lookup_cache_destroy(&self.gsub)
	lookup_cache_destroy(&self.gpos)
	if tables := self.tables; tables != nil {
		cached_tables_destroy(&tables.yoke)
		support.arc_release(tables.cart)
		free(tables, self.allocator)
	}
	self^ = {}
}

@(private)
MARK_GLYPH_SET_PAGE_BITS :: u32(512)

@(private)
Mark_Glyph_Set_Bitmap_Page :: struct {
	bias: u32,
	bits: [8]u64,
}

@(private)
Mark_Glyph_Set_Bitmap :: union #no_nil {
	Mark_Glyph_Set_Bitmap_Page,
	Set_Digest,
}

// The tables a font's layout reads, borrowed from the font's `Tables`.
@(private)
Cached_Tables :: struct {
	gsub:     Maybe(read_fonts.Gsub),
	gpos:     Maybe(read_fonts.Gpos),
	gdef:     Cached_Gdef,
	has_gdef: bool,
	gsub_len: u32,
	gdef_len: u32,
}

@(private)
CACHED_TABLES_EMPTY :: Cached_Tables{}

@(private)
cached_tables_destroy :: proc(self: ^Cached_Tables) {
	cached_gdef_destroy(&self.gdef)
	self^ = {}
}

@(private)
Cached_Gdef :: struct {
	classes:      Class_Def,
	mark_classes: Class_Def,
	mark_sets:    [dynamic]Mark_Set, // Owned.
	var_store:    Maybe(read_fonts.Item_Variation_Store),
}

@(private)
CACHED_GDEF_EMPTY :: Cached_Gdef{}

@(private)
cached_gdef_destroy :: proc(self: ^Cached_Gdef) {
	delete(self.mark_sets) // its bitmaps are inline and its coverages borrow from the font
	self^ = {}
}

@(private)
Mark_Set :: struct {
	bitmap:   Mark_Glyph_Set_Bitmap,
	coverage: Coverage,
}

// A view of a font's GSUB lookups, borrowed from its `Ot_Cache`.
@(private)
Gsub_Table :: struct {
	lookups: ^Lookup_Cache, // Borrowed.
}

// impl(LayoutTable)
@(private)
gsub_table_kind :: proc "contextless" ($T: typeid) -> Layout_Table_Kind where T == Gsub_Table {
	return .Gsub
}

// impl(LayoutTable)
@(private)
gsub_table_in_place :: proc "contextless" ($T: typeid) -> bool where T == Gsub_Table {
	return false
}

// A view of a font's GPOS lookups, borrowed from its `Ot_Cache`.
@(private)
Gpos_Table :: struct {
	lookups: ^Lookup_Cache, // Borrowed.
}

// impl(LayoutTable)
@(private)
gpos_table_kind :: proc "contextless" ($T: typeid) -> Layout_Table_Kind where T == Gpos_Table {
	return .Gpos
}

// impl(LayoutTable)
@(private)
gpos_table_in_place :: proc "contextless" ($T: typeid) -> bool where T == Gpos_Table {
	return true
}

// A shaping call's view of a font's OpenType data: every pointer borrows
// from the `Shaper_Font` and its cache.
@(private)
Ot_Data :: struct {
	cache:                 ^Ot_Cache, // Borrowed.
	tables:                ^Cached_Tables, // Borrowed.
	var_store:             ^read_fonts.Item_Variation_Store, // Borrowed; nil for none.
	coords:                []font_types.F2_Dot14, // Borrowed.
	feature_variations:    [Layout_Table_Kind]Maybe(u32),
	has_lookup_variations: bool,
}

// Not written after start.
@(private = "file")
empty_ot_cache := Ot_Cache {
	gsub                   = LOOKUP_CACHE_EMPTY,
	gpos                   = LOOKUP_CACHE_EMPTY,
	gdef_glyph_props_cache = cache_empty(16, 8, 256),
}

// The tables of a font without layout tables. Not written after start.
@(private)
empty_tables := CACHED_TABLES_EMPTY

// The OpenType data of a font without layout tables. Not written after start.
@(private)
empty_ot_data := Ot_Data {
	cache  = &empty_ot_cache,
	tables = &empty_tables,
}

// A font's GSUB or GPOS table.
@(private)
Layout_Table :: union #no_nil {
	read_fonts.Gsub,
	read_fonts.Gpos,
}
