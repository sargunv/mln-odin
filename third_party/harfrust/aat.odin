package mln_third_party_harfrust

// Apple Advanced Typography data: the types and the empty data. aat_2.odin
// builds and reads them.

import "base:runtime"
import "core:sync"
import "mln:support"
import read_fonts "mln:third_party/read_fonts"

// A font's AAT tables and the accelerators each builds on first use. Owned
// by a `Layout_Cache`; free it with `aat_cache_destroy`. Crosses
// threads.
@(private)
Aat_Cache :: struct {
	allocator: runtime.Allocator, // The boxes below come from it.
	// Keep uninitialized caches small, including in fonts without AAT tables.
	morx_once: sync.Once,
	morx:      ^Morph_Table_Cache_Yoke, // Owned; set once by `morx_once`.
	mort_once: sync.Once,
	mort:      ^Morph_Table_Cache_Yoke, // Owned; set once by `mort_once`.
	kern_once: sync.Once,
	kern:      ^Kern_Table_Cache_Yoke, // Owned; set once by `kern_once`.
	kerx_once: sync.Once,
	kerx:      ^Kerx_Table_Cache_Yoke, // Owned; set once by `kerx_once`.
	tables:    ^Cached_Aat_Tables_Yoke, // Owned; nil for a font without tables.
	// The allowance shared by the accelerators above, as the layout
	// lookups share theirs.
	budget:    Budget,
}

@(private)
aat_cache_destroy :: proc(self: ^Aat_Cache) {
	if morx := self.morx; morx != nil {
		morph_table_cache_destroy(&morx.yoke)
		support.arc_release(morx.cart)
		free(morx, self.allocator)
	}
	if mort := self.mort; mort != nil {
		morph_table_cache_destroy(&mort.yoke)
		support.arc_release(mort.cart)
		free(mort, self.allocator)
	}
	if kern := self.kern; kern != nil {
		kern_table_cache_destroy(&kern.yoke, self.allocator)
		support.arc_release(kern.cart)
		free(kern, self.allocator)
	}
	if kerx := self.kerx; kerx != nil {
		kerx_table_cache_destroy(&kerx.yoke, self.allocator)
		support.arc_release(kerx.cart)
		free(kerx, self.allocator)
	}
	if tables := self.tables; tables != nil {
		support.arc_release(tables.cart) // the parsed tables own nothing
		free(tables, self.allocator)
	}
	self^ = {}
}

// The parsed tables, and the reference that keeps what they borrow alive.
@(private)
Cached_Aat_Tables_Yoke :: struct {
	cart: ^read_fonts.Tables, // Strong.
	yoke: Cached_Aat_Tables,
}

// `morx` or `mort` accelerators, and the reference that keeps what they borrow
// alive.
@(private)
Morph_Table_Cache_Yoke :: struct {
	cart: ^read_fonts.Tables, // Strong.
	yoke: Morph_Table_Cache,
}

// `kern` accelerators, and the reference that keeps what they borrow alive.
@(private)
Kern_Table_Cache_Yoke :: struct {
	cart: ^read_fonts.Tables, // Strong.
	yoke: Kern_Table_Cache,
}

// `kerx` accelerators, and the reference that keeps what they borrow alive.
@(private)
Kerx_Table_Cache_Yoke :: struct {
	cart: ^read_fonts.Tables, // Strong.
	yoke: Kerx_Table_Cache,
}

// The AAT tables a font has, borrowed from its `Tables`.
@(private)
Cached_Aat_Tables :: struct {
	morx:       Maybe(read_fonts.Morx),
	mort:       Maybe(read_fonts.Mort),
	ankr:       Maybe(read_fonts.Ankr),
	kern:       Maybe(read_fonts.Kern),
	kerx:       Maybe(read_fonts.Kerx),
	trak:       Maybe(read_fonts.Trak),
	feat:       Maybe(read_fonts.Feat),
	ltag:       Maybe(read_fonts.Ltag),
	num_glyphs: u32,
}

@(private)
Morph_Table_Cache :: struct {
	safe_to_break: Safe_To_Break_Accel, // Owned.
	subtables:     [dynamic]Morph_Subtable_Cache, // Owned.
	descriptors:   [dynamic]Morph_Subtable_Descriptor, // Owned.
}

@(private)
morph_table_cache_destroy :: proc(self: ^Morph_Table_Cache) {
	safe_to_break_accel_destroy(&self.safe_to_break)
	support.destroy_list(&self.subtables, morph_subtable_cache_destroy)
	delete(self.descriptors)
	self^ = {}
}

@(private)
Kern_Table_Cache :: struct {
	safe_to_break: Safe_To_Break_Accel, // Owned.
	subtables:     [dynamic]Kern_Subtable_Cache, // Owned.
}

// `allocator` is the one the subtables' class caches came from.
@(private)
kern_table_cache_destroy :: proc(self: ^Kern_Table_Cache, allocator := context.allocator) {
	safe_to_break_accel_destroy(&self.safe_to_break)
	support.destroy_list(&self.subtables, kern_subtable_cache_destroy, allocator)
	self^ = {}
}

@(private)
Kerx_Table_Cache :: struct {
	safe_to_break: Safe_To_Break_Accel, // Owned.
	subtables:     [dynamic]Kerx_Subtable_Cache, // Owned.
}

// `allocator` is the one the subtables' class caches came from.
@(private)
kerx_table_cache_destroy :: proc(self: ^Kerx_Table_Cache, allocator := context.allocator) {
	safe_to_break_accel_destroy(&self.safe_to_break)
	support.destroy_list(&self.subtables, kerx_subtable_cache_destroy, allocator)
	self^ = {}
}

// A shaping call's view of a font's AAT data, borrowed from the
// `Shaper_Font` and its cache.
@(private)
Aat_Data :: struct {
	cache:  ^Aat_Cache, // Borrowed; nil for none.
	tables: ^Cached_Aat_Tables, // Borrowed.
}

// The tables of a font without AAT tables. Not written after start.
@(private)
empty_aat_tables: Cached_Aat_Tables

// The AAT data of a font without AAT tables. Not written after start.
@(private)
empty_aat_data := Aat_Data {
	tables = &empty_aat_tables,
}
