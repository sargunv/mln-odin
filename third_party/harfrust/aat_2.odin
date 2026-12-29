package mln_third_party_harfrust

// Building a font's AAT tables and caches, and reading them. Their types are in
// aat.odin.
//
// A cache borrows the font's `Tables` through its own strong reference, so the
// tables outlive it. Each accelerator is built at most once, by the first
// shaping call that applies its table.

import "core:slice"
import "core:sync"
import "mln:support"
import read_fonts "mln:third_party/read_fonts"

// Takes ownership of `tables`, a strong reference; nil is a font without SFNT
// tables. Returns memory from `allocator`, which the accelerators built later
// use too; free it with `aat_cache_destroy`.
@(private)
aat_cache_make :: proc(tables: ^read_fonts.Tables, ot_cache: ^Ot_Cache, allocator := context.allocator) -> Aat_Cache {
	active_gdef_len := ot_cache.gdef_len if ot_cache.has_gdef else 0
	gsub_len := ot_cache.gsub_len
	cache := Aat_Cache {
		allocator = allocator,
	}
	if tables != nil {
		cache.tables = new(Cached_Aat_Tables_Yoke, allocator)
		cache.tables.cart = tables
		cache.tables.yoke = cached_aat_tables_make(tables, gsub_len, active_gdef_len)
	}
	return cache
}

// The tables borrow `tables`: valid while a reference to it is held.
@(private = "file")
cached_aat_tables_make :: proc(tables: ^read_fonts.Tables, gsub_len: u32, gdef_len: u32) -> Cached_Aat_Tables {
	self: Cached_Aat_Tables
	if morx, err := read_fonts.tables_morx(tables); err == nil {
		morx_len := u32(len(read_fonts.morx_offset_data(&morx).bytes))
		if !is_morx_blocklisted(morx_len, gsub_len, gdef_len) {
			self.morx = morx
		}
	}
	if mort, err := read_fonts.tables_mort(tables); err == nil {
		self.mort = mort
	}
	if ankr, err := read_fonts.tables_ankr(tables); err == nil {
		self.ankr = ankr
	}
	if kern, err := read_fonts.tables_kern(tables); err == nil {
		self.kern = kern
	}
	if kerx, err := read_fonts.tables_kerx(tables); err == nil {
		self.kerx = kerx
	}
	if trak, err := read_fonts.tables_trak(tables); err == nil {
		self.trak = trak
	}
	if feat, err := read_fonts.tables_feat(tables); err == nil {
		self.feat = feat
	}
	if ltag, err := read_fonts.tables_ltag(tables); err == nil {
		self.ltag = ltag
	}
	if maxp, err := read_fonts.table_provider_selected_maxp(tables); err == nil {
		self.num_glyphs = read_fonts.selected_maxp_num_glyphs(&maxp)
	}
	return self
}

// ---- The subtable caches ----

// A cache without subtables, whose memory will come from `allocator`. Free it with
// `morph_table_cache_destroy`.
@(private)
morph_table_cache_default :: proc(allocator := context.allocator) -> Morph_Table_Cache {
	return Morph_Table_Cache {
		safe_to_break = safe_to_break_accel_default(allocator),
		subtables = make([dynamic]Morph_Subtable_Cache, allocator),
		descriptors = make([dynamic]Morph_Subtable_Descriptor, allocator),
	}
}

// Leaves out the chains and subtables that can't be read. Returns memory from
// `allocator`; free it with `morph_table_cache_destroy`.
@(private)
morph_table_cache_make_morx :: proc(
	morx: ^read_fonts.Morx,
	num_glyphs: u32,
	allocator := context.allocator,
) -> Morph_Table_Cache {
	cache := morph_table_cache_default(allocator)
	chains := read_fonts.morx_chains(morx)
	chain_it := read_fonts.var_len_array_iter(&chains)
	for chain_index := 0; true; chain_index += 1 {
		chain, chain_err := read_fonts.var_len_array_iter_next(&chain_it) or_break
		if chain_err != nil {
			continue
		}
		subtables := read_fonts.morx_chain_subtables(&chain)
		subtable_it := read_fonts.var_len_array_iter(&subtables)
		for subtable, err in read_fonts.var_len_array_iter_next(&subtable_it) {
			if err != nil {
				continue
			}
			subtable := subtable
			entry := morph_subtable_cache_make_morx(&subtable, num_glyphs, &cache.safe_to_break, allocator)
			append(&cache.descriptors, morph_subtable_cache_descriptor_morx(chain_index, &subtable))
			append(&cache.subtables, entry)
		}
	}
	return cache
}

// Leaves out the chains and subtables that can't be read. Returns memory from
// `allocator`; free it with `morph_table_cache_destroy`.
@(private)
morph_table_cache_make_mort :: proc(
	mort: ^read_fonts.Mort,
	num_glyphs: u32,
	allocator := context.allocator,
) -> Morph_Table_Cache {
	cache := morph_table_cache_default(allocator)
	chains := read_fonts.mort_chains(mort)
	chain_it := read_fonts.var_len_array_iter(&chains)
	for chain_index := 0; true; chain_index += 1 {
		chain, chain_err := read_fonts.var_len_array_iter_next(&chain_it) or_break
		if chain_err != nil {
			continue
		}
		subtables := read_fonts.mort_chain_subtables(&chain)
		subtable_it := read_fonts.var_len_array_iter(&subtables)
		for subtable, err in read_fonts.var_len_array_iter_next(&subtable_it) {
			if err != nil {
				continue
			}
			subtable := subtable
			entry := morph_subtable_cache_make_mort(&subtable, num_glyphs, &cache.safe_to_break, allocator)
			append(&cache.descriptors, morph_subtable_cache_descriptor_mort(chain_index, &subtable))
			append(&cache.subtables, entry)
		}
	}
	return cache
}

// A cache without subtables, whose memory will come from `allocator`. Free it with
// `kern_table_cache_destroy`.
@(private)
kern_table_cache_default :: proc(allocator := context.allocator) -> Kern_Table_Cache {
	return Kern_Table_Cache {
		safe_to_break = safe_to_break_accel_default(allocator),
		subtables = make([dynamic]Kern_Subtable_Cache, allocator),
	}
}

// Leaves out the subtables that can't be read. Returns memory from
// `allocator`; free it with `kern_table_cache_destroy`.
@(private)
kern_table_cache_make :: proc(
	kern: ^read_fonts.Kern,
	num_glyphs: u32,
	allocator := context.allocator,
) -> Kern_Table_Cache {
	cache := kern_table_cache_default(allocator)
	it := read_fonts.kern_subtables(kern)
	for subtable, err in read_fonts.kern_subtables_next(&it) {
		if err != nil {
			continue
		}
		subtable := subtable
		entry := kern_subtable_cache_make(&subtable, num_glyphs, &cache.safe_to_break, allocator)
		append(&cache.subtables, entry)
	}
	return cache
}

// A cache without subtables, whose memory will come from `allocator`. Free it with
// `kerx_table_cache_destroy`.
@(private)
kerx_table_cache_default :: proc(allocator := context.allocator) -> Kerx_Table_Cache {
	return Kerx_Table_Cache {
		safe_to_break = safe_to_break_accel_default(allocator),
		subtables = make([dynamic]Kerx_Subtable_Cache, allocator),
	}
}

// Leaves out the subtables that can't be read. Returns memory from
// `allocator`; free it with `kerx_table_cache_destroy`.
@(private)
kerx_table_cache_make :: proc(
	kerx: ^read_fonts.Kerx,
	num_glyphs: u32,
	allocator := context.allocator,
) -> Kerx_Table_Cache {
	cache := kerx_table_cache_default(allocator)
	subtables := read_fonts.kerx_subtables(kerx)
	it := read_fonts.var_len_array_iter(&subtables)
	for subtable, err in read_fonts.var_len_array_iter_next(&it) {
		if err != nil {
			continue
		}
		subtable := subtable
		entry := kerx_subtable_cache_make(&subtable, num_glyphs, &cache.safe_to_break, allocator)
		append(&cache.subtables, entry)
	}
	return cache
}

// ---- The accelerators ----

// Blocklist specific broken morx tables identified by the combination of
// morx, GSUB, and GDEF table lengths.
@(private)
is_morx_blocklisted :: proc(morx_len: u32, gsub_len: u32, gdef_len: u32) -> bool {
	blocklist := [?]u64 {
		// AALMAGHRIBI.ttf — https://github.com/harfbuzz/harfbuzz/issues/4108
		HB_CODEPOINT_ENCODE3(19892, 2794, 340),
	}
	key := HB_CODEPOINT_ENCODE3(morx_len, gsub_len, gdef_len)
	return slice.contains(blocklist[:], key)
}

// A view of `cache`, which must outlive it.
@(private)
aat_data_make :: proc(cache: ^Aat_Cache) -> Aat_Data {
	return Aat_Data{cache = cache, tables = &cache.tables.yoke if cache.tables != nil else &empty_aat_tables}
}

// Access accelerators only when applying the corresponding table, so
// planning can select GPOS or a preferred AAT table without building them.
// The accelerators borrow the parsed tables, so each keeps a reference to the
// font's `Tables` too.
//
// Each of these four returns nil when the font has no such table. Borrowed:
// valid until the font is freed.

@(private)
aat_data_morx_cache :: proc(self: ^Aat_Data) -> ^Morph_Table_Cache {
	if self.tables.morx == nil {
		return nil
	}
	cache := self.cache
	if cache == nil || cache.tables == nil {
		return nil
	}
	sync.once_do(&cache.morx_once, proc(data: rawptr) {
			cache := (^Aat_Cache)(data)
			tables := &cache.tables.yoke
			yoke := new(Morph_Table_Cache_Yoke, cache.allocator)
			yoke.cart = support.arc_clone(cache.tables.cart)
			if morx, ok := &tables.morx.?; ok {
				yoke.yoke = morph_table_cache_make_morx(morx, tables.num_glyphs, cache.allocator)
			} else {
				yoke.yoke = morph_table_cache_default(cache.allocator)
			}
			cache.morx = yoke
		}, cache)
	return &cache.morx.yoke
}

@(private)
aat_data_mort_cache :: proc(self: ^Aat_Data) -> ^Morph_Table_Cache {
	if self.tables.mort == nil {
		return nil
	}
	cache := self.cache
	if cache == nil || cache.tables == nil {
		return nil
	}
	sync.once_do(&cache.mort_once, proc(data: rawptr) {
			cache := (^Aat_Cache)(data)
			tables := &cache.tables.yoke
			yoke := new(Morph_Table_Cache_Yoke, cache.allocator)
			yoke.cart = support.arc_clone(cache.tables.cart)
			if mort, ok := &tables.mort.?; ok {
				yoke.yoke = morph_table_cache_make_mort(mort, tables.num_glyphs, cache.allocator)
			} else {
				yoke.yoke = morph_table_cache_default(cache.allocator)
			}
			cache.mort = yoke
		}, cache)
	return &cache.mort.yoke
}

@(private)
aat_data_kern_cache :: proc(self: ^Aat_Data) -> ^Kern_Table_Cache {
	if self.tables.kern == nil {
		return nil
	}
	cache := self.cache
	if cache == nil || cache.tables == nil {
		return nil
	}
	sync.once_do(&cache.kern_once, proc(data: rawptr) {
			cache := (^Aat_Cache)(data)
			tables := &cache.tables.yoke
			yoke := new(Kern_Table_Cache_Yoke, cache.allocator)
			yoke.cart = support.arc_clone(cache.tables.cart)
			if kern, ok := &tables.kern.?; ok {
				yoke.yoke = kern_table_cache_make(kern, tables.num_glyphs, cache.allocator)
			} else {
				yoke.yoke = kern_table_cache_default(cache.allocator)
			}
			cache.kern = yoke
		}, cache)
	return &cache.kern.yoke
}

@(private)
aat_data_kerx_cache :: proc(self: ^Aat_Data) -> ^Kerx_Table_Cache {
	if self.tables.kerx == nil {
		return nil
	}
	cache := self.cache
	if cache == nil || cache.tables == nil {
		return nil
	}
	sync.once_do(&cache.kerx_once, proc(data: rawptr) {
			cache := (^Aat_Cache)(data)
			tables := &cache.tables.yoke
			yoke := new(Kerx_Table_Cache_Yoke, cache.allocator)
			yoke.cart = support.arc_clone(cache.tables.cart)
			if kerx, ok := &tables.kerx.?; ok {
				yoke.yoke = kerx_table_cache_make(kerx, tables.num_glyphs, cache.allocator)
			} else {
				yoke.yoke = kerx_table_cache_default(cache.allocator)
			}
			cache.kerx = yoke
		}, cache)
	return &cache.kerx.yoke
}
