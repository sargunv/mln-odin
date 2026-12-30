package mln_third_party_harfrust

// This file holds the map's types and constants; ot_map_2.odin builds and
// reads maps.

import "base:runtime"
import "core:slice"
import font_types "mln:third_party/font_types"

// The features and lookups a plan applies, per layout table and stage.
// Owned by its `Shape_Plan`; free it with `ot_map_destroy`.
@(private)
Ot_Map :: struct {
	allocator:          runtime.Allocator,
	found_script:       [Layout_Table_Kind]bool,
	chosen_script:      [Layout_Table_Kind]Maybe(font_types.Tag),
	global_mask:        Mask,
	features:           [dynamic]Feature_Map, // Owned.
	lookups:            [Layout_Table_Kind][dynamic]Lookup_Map, // Owned.
	stages:             [Layout_Table_Kind][dynamic]Stage_Map, // Owned.
	feature_variations: [Layout_Table_Kind]Maybe(u32),
	// The location lookup variations were resolved at, if the font has any.
	lookup_coords:      Maybe([]font_types.F2_Dot14), // Owned (from `allocator`).
}

@(private)
ot_map_destroy :: proc(self: ^Ot_Map) {
	delete(self.features)
	for lookups in self.lookups {
		delete(lookups)
	}
	for stages in self.stages {
		delete(stages)
	}
	if coords, ok := self.lookup_coords.?; ok {
		delete(coords, self.allocator)
	}
	self^ = {}
}

@(private)
Feature_Map :: struct {
	tag:            font_types.Tag,
	// GSUB/GPOS
	index:          [Layout_Table_Kind]Maybe(u16),
	stage:          [Layout_Table_Kind]int,
	shift:          u32,
	mask:           Mask,
	// mask for value=1, for quick access
	one_mask:       Mask,
	needs_fallback: bool,
	is_global:      bool,
	auto_zwnj:      bool,
	auto_zwj:       bool,
	random:         bool,
	per_syllable:   bool,
}

@(private)
Lookup_Map :: struct {
	index:        u16,
	// TODO: to bitflags
	auto_zwnj:    bool,
	auto_zwj:     bool,
	random:       bool,
	mask:         Mask,
	per_syllable: bool,
}

// By index, then by the other fields, so that equal lookups are neighbors.
@(private)
lookup_map_cmp :: proc(a, b: Lookup_Map) -> slice.Ordering {
	if c := slice.cmp(a.index, b.index); c != .Equal {
		return c
	}
	if c := slice.cmp(u8(a.auto_zwnj), u8(b.auto_zwnj)); c != .Equal {
		return c
	}
	if c := slice.cmp(u8(a.auto_zwj), u8(b.auto_zwj)); c != .Equal {
		return c
	}
	if c := slice.cmp(u8(a.random), u8(b.random)); c != .Equal {
		return c
	}
	if c := slice.cmp(a.mask, b.mask); c != .Equal {
		return c
	}
	return slice.cmp(u8(a.per_syllable), u8(b.per_syllable))
}

@(private)
Stage_Map :: struct {
	// Cumulative
	last_lookup: int,
	pause_func:  Pause_Fn, // nil for none
}

// Pause functions return true if new glyph indices might have been added to
// the buffer. This is used to update buffer digest. `ok` is false when an index
// fell outside the buffer.
@(private)
Pause_Fn :: #type proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (added: bool, ok: bool)

@(private)
OT_MAP_MAX_BITS :: u32(8)
@(private)
OT_MAP_MAX_VALUE :: u32((1 << OT_MAP_MAX_BITS) - 1)

@(private)
Map_Feature_Flag :: enum u32 {
	Global, // Feature applies to all characters; results in no mask allocated for it.
	Has_Fallback, // Has fallback implementation, so include mask bit even if feature not found.
	Manual_ZWNJ, // Don't skip over ZWNJ when matching **context**.
	Manual_ZWJ, // Don't skip over ZWJ when matching **input**.
	Global_Search, // If feature not found in LangSys, look for it in global feature list and pick one.
	Random, // Randomly select a glyph from an AlternateSubstFormat1 subtable.
	Per_Syllable, // Contain lookup application to within syllable.
}

@(private)
Map_Feature_Flags :: distinct bit_set[Map_Feature_Flag;u32]

@(private)
F_MANUAL_JOINERS :: Map_Feature_Flags{.Manual_ZWNJ, .Manual_ZWJ}
@(private)
F_GLOBAL_MANUAL_JOINERS :: Map_Feature_Flags{.Global, .Manual_ZWNJ, .Manual_ZWJ}

// Collects features and pauses, then compiles them into an `Ot_Map`. A
// stack value inside a `Shape_Planner`; free it with
// `ot_map_builder_destroy`.
@(private)
Ot_Map_Builder :: struct {
	allocator:     runtime.Allocator,
	layout:        Layout_Data,
	found_script:  [Layout_Table_Kind]bool,
	script_index:  [Layout_Table_Kind]Maybe(u16),
	chosen_script: [Layout_Table_Kind]Maybe(font_types.Tag),
	lang_index:    [Layout_Table_Kind]Maybe(u16),
	current_stage: [Layout_Table_Kind]int,
	feature_infos: [dynamic]Ot_Map_Feature_Info, // Owned.
	stages:        [Layout_Table_Kind][dynamic]Stage_Info, // Owned.
	is_simple:     bool,
}

@(private)
ot_map_builder_destroy :: proc(self: ^Ot_Map_Builder) {
	delete(self.feature_infos)
	for stages in self.stages {
		delete(stages)
	}
	self^ = {}
}

@(private)
Ot_Map_Feature_Info :: struct {
	tag:           font_types.Tag,
	// sequence number, used for stable sorting only
	seq:           int,
	max_value:     u32,
	flags:         Map_Feature_Flags,
	// for non-global features, what should the unset glyphs take
	default_value: u32,
	// GSUB/GPOS
	stage:         [Layout_Table_Kind]int,
}

// By tag, then in the order the features were added.
@(private)
ot_map_feature_info_cmp :: proc(a, b: Ot_Map_Feature_Info) -> slice.Ordering {
	if c := font_types.tag_cmp(a.tag, b.tag); c != .Equal {
		return c
	}
	if c := slice.cmp(a.seq, b.seq); c != .Equal {
		return c
	}
	if c := slice.cmp(a.max_value, b.max_value); c != .Equal {
		return c
	}
	if c := slice.cmp(transmute(u32)a.flags, transmute(u32)b.flags); c != .Equal {
		return c
	}
	if c := slice.cmp(a.default_value, b.default_value); c != .Equal {
		return c
	}
	if c := slice.cmp(a.stage[.Gsub], b.stage[.Gsub]); c != .Equal {
		return c
	}
	return slice.cmp(a.stage[.Gpos], b.stage[.Gpos])
}

@(private)
Stage_Info :: struct {
	index:      int,
	pause_func: Pause_Fn, // nil for none
}

// The lookups of a table, collected stage by stage. Its memory is temporary.
//
// Features may share lookups and list one any number of times, so the
// references of a stage are merged as they are added: a stage holds each
// lookup of the table at most once, whatever the features list.
@(private)
Lookup_Collector :: struct {
	lookups:     ^[dynamic]Lookup_Map, // Borrowed: where the lookups go.
	// Where the current stage starts in `lookups`.
	stage_start: int,
	// Per lookup index of the table: its entry in `lookups`, and what
	// merging its references of the current stage so far gives.
	merged:      []Merged_Lookup,
}

@(private)
Merged_Lookup :: struct {
	position:  int, // -1 for none
	mask:      Mask,
	auto_zwnj: bool,
	auto_zwj:  bool,
}

// The most lookup indices the lookup variations of a feature may add:
// one for each value a lookup index can take.
@(private)
MAX_LOOKUP_VARIATION_INDICES :: 1 << 16

@(private)
GLOBAL_BIT_SHIFT :: u32(8 * size_of(u32) - 1)
@(private)
GLOBAL_BIT_MASK :: Mask(1 << GLOBAL_BIT_SHIFT)
