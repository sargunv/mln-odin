package mln_third_party_harfrust

// The types of the AAT map. aat_map_2.odin builds maps.

import "base:runtime"

// The `morx` subtable flags each cluster range gets, per chain. Owned by its
// `Shape_Plan`; free it with `aat_map_destroy`.
// HB: hb_aat_map_t
@(private)
Aat_Map :: struct {
	allocator:   runtime.Allocator,
	chain_flags: [dynamic][dynamic]Range_Flags, // Owned.
	// Remaining allowance for this compilation; see `BUDGET_AAT_MAP`.
	budget:      i64,
}

// Starting allowance for compiling one AAT feature map. The morx/mort chains
// come from the font and the feature ranges from the caller, so neither input
// bounds their product; compilation stops once this is spent and the last
// ranges compiled extend to the end of the text (best-effort degradation).
@(private)
BUDGET_AAT_MAP :: i64(1 << 24)

// HB: hb_aat_map_t::range_flags_t
@(private)
Range_Flags :: struct {
	flags:         Mask,
	cluster_first: u32,
	cluster_last:  u32, // end - 1
}

// Collects AAT features, then compiles them into an `Aat_Map`. A stack value
// inside a `Shape_Planner`; free it with `aat_map_builder_destroy`.
// HB: hb_aat_map_builder_t
@(private)
Aat_Map_Builder :: struct {
	allocator:        runtime.Allocator,
	language:         Maybe(Language), // Owned.
	current_features: [dynamic]Aat_Map_Feature_Info, // Owned.
	features:         [dynamic]Feature_Range, // Owned.
	range_first:      int,
	range_last:       int,
}

// HB: hb_aat_map_builder_t::FeatureInfo
@(private)
Aat_Map_Feature_Info :: struct {
	kind:         u16,
	setting:      u16,
	is_exclusive: bool,
	// The feature's place among the added ones; the last of two settings of a
	// kind wins.
	seq:          int,
}

// HB: hb_aat_map_builder_t::feature_range_t
@(private)
Feature_Range :: struct {
	info:  Aat_Map_Feature_Info,
	start: u32,
	end:   u32,
}

// HB: hb_aat_map_builder_t::feature_event_t
@(private)
Feature_Event :: struct {
	index:   int,
	start:   bool,
	// Order of addition, which breaks ties between otherwise equal events.
	seq:     int,
	feature: Aat_Map_Feature_Info,
}

@(private)
aat_map_destroy :: proc(self: ^Aat_Map) {
	for flags in self.chain_flags {
		delete(flags)
	}
	delete(self.chain_flags)
	self^ = {}
}

@(private)
aat_map_builder_destroy :: proc(self: ^Aat_Map_Builder) {
	if language, ok := self.language.?; ok {
		language_destroy(&language, self.allocator)
	}
	delete(self.current_features)
	delete(self.features)
	self^ = {}
}
