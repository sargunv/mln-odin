#+test
#+private file
#+feature dynamic-literals
package mln_engine

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// How far a stored tile got.
State :: union #no_nil {
	// Nothing to show, and no source tried yet.
	State_Pending,
	// Nothing to show; the cache was tried.
	State_Tried,
	// Nothing to show; loaded, so the network has nothing for it either.
	State_Loaded,
	// Loaded, and the source doesn't have it: only a parent (from a zoom
	// up, or any parent if nil) stands in for it.
	State_Missing,
	// Ready to render.
	State_Ready,
}

State_Pending :: struct {}

State_Tried :: struct {}

State_Loaded :: struct {}

State_Missing :: struct {
	lowest_zoom: Maybe(u8),
}

State_Ready :: struct {}

state_status :: proc(self: State) -> Tile_Status {
	status: Tile_Status
	switch v in self {
	case State_Pending:
		status = {
			renderable     = false,
			tried_optional = false,
			loaded         = false,
			stand_in       = Stand_In_Normal{},
		}
	case State_Tried:
		status = {
			renderable     = false,
			tried_optional = true,
			loaded         = false,
			stand_in       = Stand_In_Normal{},
		}
	case State_Loaded:
		status = {
			renderable     = false,
			tried_optional = true,
			loaded         = true,
			stand_in       = Stand_In_Normal{},
		}
	case State_Missing:
		status = {
			renderable = false,
			tried_optional = true,
			loaded = true,
			stand_in = Stand_In_Missing{lowest_zoom = v.lowest_zoom},
		}
	case State_Ready:
		status = {
			renderable     = true,
			tried_optional = true,
			loaded         = true,
			stand_in       = Stand_In_Normal{},
		}
	}
	return status
}

// Tiny in-memory cover backed by a map of `Tile_Status`es. Free it with
// `tiles_destroy`.
Tiles :: struct {
	cover_storage: Cover_Storage,
	tiles:         map[Data_Tile_ID]Tile_Status, // Owned.
	created:       [dynamic]Data_Tile_ID, // Owned.
}

@(rodata)
tiles_vtable := Cover_Storage_VTable {
	status              = tiles_status,
	ensure              = tiles_ensure,
	for_each_renderable = tiles_for_each_renderable,
}

// A stored tile and its state: an element of `tiles_from_states`' `stored`.
Tiles_From_States_Stored :: struct {
	id:    Data_Tile_ID,
	state: State,
}

tiles_from_states :: proc(stored: []Tiles_From_States_Stored) -> Tiles {
	tiles := make(map[Data_Tile_ID]Tile_Status)
	for entry in stored {
		tiles[entry.id] = state_status(entry.state)
	}
	return {cover_storage = {vtable = &tiles_vtable}, tiles = tiles, created = make([dynamic]Data_Tile_ID)}
}

tiles_destroy :: proc(self: ^Tiles) {
	delete(self.tiles)
	delete(self.created)
	self^ = {}
}

tiles_status :: proc(self: ^Cover_Storage, id: Data_Tile_ID) -> (status: Tile_Status, ok: bool) {
	self := container_of(self, Tiles, "cover_storage")
	return self.tiles[id]
}

tiles_ensure :: proc(
	self: ^Cover_Storage,
	id: Data_Tile_ID,
	_necessity: Tile_Necessity,
	_order: Tile_Load_Order,
) -> (
	status: Tile_Status,
	ok: bool,
) {
	self := container_of(self, Tiles, "cover_storage")
	if status, ok = self.tiles[id]; ok {
		return
	}
	status = state_status(State_Pending{})
	self.tiles[id] = status
	append(&self.created, id)
	return status, true
}

tiles_for_each_renderable :: proc(
	self: ^Cover_Storage,
	max_zoom: u8,
	f: support.Closure(proc(env: rawptr, id: Data_Tile_ID)),
) {
	self := container_of(self, Tiles, "cover_storage")
	for id, status in self.tiles {
		if status.renderable && id.canonical.z <= max_zoom {
			f.call(f.env, id)
		}
	}
}

// Canonical tile `z/x/y`.
d :: data_tile_id_from_zxy

// Ideal tile `z/x/y` at wrap 0.
t :: overscaled_tile_id_from_zxy

// Tile `z/x/y`, overscaled to `overscaled_z`, at wrap 0.
o :: proc(overscaled_z: u8, z: u8, x, y: u32) -> Overscaled_Tile_ID {
	return overscaled_tile_id_with_zxy(overscaled_z, 0, z, x, y)
}

// Tile `z/x/y` of the world copy `wrap`.
w :: proc(wrap: i16, z: u8, x, y: u32) -> Overscaled_Tile_ID {
	return overscaled_tile_id_with_zxy(z, wrap, z, x, y)
}

// Sorts `list` in place by `cmp` and returns it.
sorted :: proc(list: []$T, cmp: proc(a, b: T) -> slice.Ordering) -> []T {
	slice.sort_by_cmp(list, cmp)
	return list
}

// In temp memory.
rendered_ids :: proc(tt: ^testing.T, plan: ^Cover_Plan, loc := #caller_location) -> []Overscaled_Tile_ID {
	it := mln_style.sorted_map_iter(&plan.rendered)
	for unwrapped, key in mln_style.sorted_map_iter_next(&it) {
		testing.expectf(
			tt,
			unwrapped.canonical == key.canonical,
			"a tile renders its canonical position: %v at %v",
			key.canonical,
			unwrapped.canonical,
			loc = loc,
		)
	}
	ids := make([dynamic]Overscaled_Tile_ID, context.temp_allocator)
	it = mln_style.sorted_map_iter(&plan.rendered)
	for unwrapped, key in mln_style.sorted_map_iter_next(&it) {
		append(&ids, data_tile_id_unwrap_to(key^, unwrapped.wrap))
	}
	return sorted(ids[:], overscaled_tile_id_cmp)
}

// In temp memory.
retained_by_necessity :: proc(plan: ^Cover_Plan, necessity: Tile_Necessity) -> []Data_Tile_ID {
	ids := make([dynamic]Data_Tile_ID, context.temp_allocator)
	for entry in plan.retained {
		if entry.tile.necessity == necessity {
			append(&ids, entry.id)
		}
	}
	return sorted(ids[:], data_tile_id_cmp)
}

Case :: struct {
	what:                        string,
	zoom_range:                  [2]u8,
	max_parent_overscale_factor: Maybe(u8),
	ideal:                       [dynamic]Overscaled_Tile_ID, // Owned.
	stored:                      [dynamic]Case_Stored, // Owned.
	rendered:                    [dynamic]Overscaled_Tile_ID, // Owned.
	required:                    [dynamic]Overscaled_Tile_ID, // Owned.
	optional:                    [dynamic]Overscaled_Tile_ID, // Owned.
	created:                     [dynamic]Overscaled_Tile_ID, // Owned.
}

// A stored tile and its state.
Case_Stored :: struct {
	id:    Overscaled_Tile_ID,
	state: State,
}

// Every field but `zoom_range` is zero, so a literal need only set `zoom_range`
// from it.
CASE_DEFAULT :: Case {
	what                        = "",
	zoom_range                  = {0, 16},
	max_parent_overscale_factor = nil,
}

case_destroy :: proc(self: ^Case) {
	delete(self.ideal)
	delete(self.stored)
	delete(self.rendered)
	delete(self.required)
	delete(self.optional)
	delete(self.created)
	self^ = {}
}

// Each ideal tile renders itself once it's ready. Until then, it's
// required, and what's ready of its children, or else of its nearest
// parent, renders in its place, retained as optional; a missing parent is
// created once the tile below it tried the cache, and is required once
// that tile loaded without data. Only a parent stands in for a tile its
// source doesn't have, from the zoom level its source allows.
@(test)
tile_store__update_renderables__tests__renderables_stand_in_for_the_ideal_tiles_that_arent_ready :: proc(
	tt: ^testing.T,
) {
	testkit.begin(tt)
	defaults := CASE_DEFAULT
	cases := [?]Case {
		{
			what = "a ready ideal tile",
			zoom_range = defaults.zoom_range,
			ideal = {t(1, 1, 1)},
			stored = {{t(1, 1, 1), State_Ready{}}},
			rendered = {t(1, 1, 1)},
			required = {t(1, 1, 1)},
		},
		{
			what = "a missing ideal tile, without parents",
			zoom_range = defaults.zoom_range,
			ideal = {t(1, 0, 1)},
			required = {t(1, 0, 1)},
			created = {t(1, 0, 1)},
		},
		{
			what = "an ideal tile that tried the cache",
			zoom_range = defaults.zoom_range,
			ideal = {t(1, 0, 1)},
			stored = {{t(1, 0, 1), State_Tried{}}},
			required = {t(1, 0, 1)},
			optional = {t(0, 0, 0)},
			created = {t(0, 0, 0)},
		},
		{
			what = "a parent that isn't ready",
			zoom_range = defaults.zoom_range,
			ideal = {t(2, 0, 0)},
			stored = {{t(1, 0, 0), State_Pending{}}, {t(2, 0, 0), State_Pending{}}},
			required = {t(2, 0, 0)},
			optional = {t(1, 0, 0)},
		},
		{
			what = "a ready parent",
			zoom_range = defaults.zoom_range,
			ideal = {t(1, 0, 1), t(1, 1, 0)},
			stored = {{t(0, 0, 0), State_Ready{}}, {t(1, 0, 1), State_Pending{}}},
			rendered = {t(0, 0, 0)},
			required = {t(1, 0, 1), t(1, 1, 0)},
			optional = {t(0, 0, 0)},
			created = {t(1, 1, 0)},
		},
		{
			what = "a ready parent beside a ready ideal tile",
			zoom_range = defaults.zoom_range,
			ideal = {t(1, 0, 0), t(1, 0, 1)},
			stored = {{t(0, 0, 0), State_Ready{}}, {t(1, 0, 1), State_Ready{}}},
			rendered = {t(0, 0, 0), t(1, 0, 1)},
			required = {t(1, 0, 0), t(1, 0, 1)},
			optional = {t(0, 0, 0)},
			created = {t(1, 0, 0)},
		},
		{
			what = "a ready tile that isn't a parent",
			zoom_range = defaults.zoom_range,
			ideal = {t(2, 0, 0)},
			stored = {{t(1, 1, 0), State_Ready{}}, {t(2, 0, 0), State_Tried{}}},
			required = {t(2, 0, 0)},
			optional = {t(1, 0, 0)},
			created = {t(1, 0, 0)},
		},
		{
			what = "the ready parent of the next ideal tile",
			zoom_range = defaults.zoom_range,
			ideal = {t(2, 0, 0), t(2, 2, 0)},
			stored = {{t(1, 1, 0), State_Ready{}}, {t(1, 0, 0), State_Pending{}}, {t(2, 0, 0), State_Tried{}}},
			rendered = {t(1, 1, 0)},
			required = {t(2, 0, 0), t(2, 2, 0)},
			optional = {t(1, 0, 0), t(1, 1, 0)},
			created = {t(2, 2, 0)},
		},
		{
			what = "a parent below the zoom range",
			zoom_range = {2, 16},
			ideal = {t(2, 0, 0)},
			stored = {{t(1, 0, 0), State_Ready{}}, {t(2, 0, 0), State_Tried{}}},
			required = {t(2, 0, 0)},
		},
		{
			what = "some ready children, and no parent",
			zoom_range = defaults.zoom_range,
			ideal = {t(0, 0, 0)},
			stored = {{t(1, 0, 0), State_Ready{}}, {t(1, 1, 0), State_Ready{}}},
			rendered = {t(1, 0, 0), t(1, 1, 0)},
			required = {t(0, 0, 0)},
			optional = {t(1, 0, 0), t(1, 1, 0)},
			created = {t(0, 0, 0)},
		},
		{
			what = "ready grandchildren, and no child or parent",
			zoom_range = defaults.zoom_range,
			ideal = {t(0, 0, 0)},
			stored = {{t(0, 0, 0), State_Pending{}}, {t(2, 0, 0), State_Ready{}}, {t(2, 1, 0), State_Ready{}}},
			rendered = {t(2, 0, 0), t(2, 1, 0)},
			required = {t(0, 0, 0)},
			optional = {t(2, 0, 0), t(2, 1, 0)},
		},
		{
			what = "some ready children and a ready parent",
			zoom_range = defaults.zoom_range,
			ideal = {t(1, 0, 0)},
			stored = {
				{t(0, 0, 0), State_Ready{}},
				{t(2, 0, 0), State_Ready{}},
				{t(2, 0, 1), State_Ready{}},
				{t(2, 1, 0), State_Ready{}},
			},
			rendered = {t(0, 0, 0), t(2, 0, 0), t(2, 0, 1), t(2, 1, 0)},
			required = {t(1, 0, 0)},
			optional = {t(0, 0, 0), t(2, 0, 0), t(2, 0, 1), t(2, 1, 0)},
			created = {t(1, 0, 0)},
		},
		{
			what = "every child ready, and a ready parent",
			zoom_range = defaults.zoom_range,
			ideal = {t(1, 0, 0)},
			stored = {
				{t(0, 0, 0), State_Ready{}},
				{t(1, 0, 0), State_Pending{}},
				{t(2, 0, 0), State_Ready{}},
				{t(2, 0, 1), State_Ready{}},
				{t(2, 1, 0), State_Ready{}},
				{t(2, 1, 1), State_Ready{}},
			},
			rendered = {t(2, 0, 0), t(2, 0, 1), t(2, 1, 0), t(2, 1, 1)},
			required = {t(1, 0, 0)},
			optional = {t(2, 0, 0), t(2, 0, 1), t(2, 1, 0), t(2, 1, 1)},
		},
		{
			what = "a parent that two ideal tiles share",
			zoom_range = defaults.zoom_range,
			ideal = {t(8, 0, 0), t(8, 1, 0)},
			stored = {{t(4, 0, 0), State_Ready{}}},
			rendered = {t(4, 0, 0)},
			required = {t(8, 0, 0), t(8, 1, 0)},
			optional = {t(4, 0, 0)},
			created = {t(8, 0, 0), t(8, 1, 0)},
		},
		{
			what = "a parent shared across world copies",
			zoom_range = defaults.zoom_range,
			ideal = {w(-1, 1, 1, 0), t(1, 0, 0), t(1, 1, 0), w(1, 1, 0, 0)},
			stored = {{t(0, 0, 0), State_Ready{}}},
			rendered = {w(-1, 0, 0, 0), t(0, 0, 0), w(1, 0, 0, 0)},
			required = {t(1, 0, 0), t(1, 1, 0)},
			optional = {t(0, 0, 0)},
			created = {t(1, 0, 0), t(1, 1, 0)},
		},
		{
			what = "a parent that tried the cache, and its missing parent",
			zoom_range = defaults.zoom_range,
			ideal = {t(6, 0, 0)},
			stored = {{t(6, 0, 0), State_Tried{}}, {t(5, 0, 0), State_Tried{}}},
			required = {t(6, 0, 0)},
			optional = {t(5, 0, 0), t(4, 0, 0)},
			created = {t(4, 0, 0)},
		},
		{
			what = "parents that tried the cache, up to a ready one",
			zoom_range = defaults.zoom_range,
			ideal = {t(6, 0, 0)},
			stored = {
				{t(6, 0, 0), State_Tried{}},
				{t(5, 0, 0), State_Tried{}},
				{t(4, 0, 0), State_Tried{}},
				{t(3, 0, 0), State_Ready{}},
			},
			rendered = {t(3, 0, 0)},
			required = {t(6, 0, 0)},
			optional = {t(5, 0, 0), t(4, 0, 0), t(3, 0, 0)},
		},
		{
			what = "a parent's ascent stops at the maximum overscale factor",
			zoom_range = defaults.zoom_range,
			max_parent_overscale_factor = 3,
			ideal = {t(4, 0, 0)},
			stored = {{t(0, 0, 0), State_Ready{}}},
			required = {t(4, 0, 0)},
			created = {t(4, 0, 0)},
		},
		{
			what = "a parent at the maximum overscale factor",
			zoom_range = defaults.zoom_range,
			max_parent_overscale_factor = 4,
			ideal = {t(4, 0, 0)},
			stored = {{t(0, 0, 0), State_Ready{}}},
			rendered = {t(0, 0, 0)},
			required = {t(4, 0, 0)},
			optional = {t(0, 0, 0)},
			created = {t(4, 0, 0)},
		},
		{
			what = "a missing tile's parents stop at its lowest stand-in",
			zoom_range = defaults.zoom_range,
			ideal = {t(6, 0, 0)},
			stored = {
				{t(6, 0, 0), State_Missing{4}},
				{t(5, 0, 0), State_Loaded{}},
				{t(4, 0, 0), State_Loaded{}},
				{t(3, 0, 0), State_Ready{}},
			},
			required = {t(6, 0, 0), t(5, 0, 0), t(4, 0, 0)},
		},
		{
			what = "a missing tile's parent rather than its children",
			zoom_range = defaults.zoom_range,
			ideal = {t(6, 0, 0)},
			stored = {
				{t(6, 0, 0), State_Missing{4}},
				{t(7, 0, 0), State_Ready{}},
				{t(7, 1, 0), State_Ready{}},
				{t(7, 0, 1), State_Ready{}},
				{t(7, 1, 1), State_Ready{}},
				{t(5, 0, 0), State_Ready{}},
			},
			rendered = {t(5, 0, 0)},
			required = {t(6, 0, 0), t(5, 0, 0)},
		},
		{
			what = "an unbounded missing tile suppresses children and prefetched descendants",
			zoom_range = defaults.zoom_range,
			ideal = {t(6, 0, 0)},
			stored = {
				{t(6, 0, 0), State_Missing{nil}},
				{t(7, 0, 0), State_Ready{}},
				{t(8, 0, 0), State_Ready{}},
				{t(5, 0, 0), State_Loaded{}},
				{t(4, 0, 0), State_Ready{}},
			},
			rendered = {t(4, 0, 0)},
			required = {t(6, 0, 0), t(5, 0, 0), t(4, 0, 0)},
		},
		{
			what = "no children of a missing tile without a parent in reach",
			zoom_range = defaults.zoom_range,
			ideal = {t(6, 0, 0)},
			stored = {{t(6, 0, 0), State_Missing{6}}, {t(7, 0, 0), State_Ready{}}},
			required = {t(6, 0, 0)},
		},
		{
			what = "a missing tile's parent at its lowest stand-in",
			zoom_range = defaults.zoom_range,
			ideal = {t(6, 0, 0)},
			stored = {
				{t(6, 0, 0), State_Missing{3}},
				{t(5, 0, 0), State_Loaded{}},
				{t(4, 0, 0), State_Loaded{}},
				{t(3, 0, 0), State_Ready{}},
			},
			rendered = {t(3, 0, 0)},
			required = {t(6, 0, 0), t(5, 0, 0), t(4, 0, 0), t(3, 0, 0)},
		},
		{
			what = "a parent past another missing tile's lowest stand-in",
			zoom_range = defaults.zoom_range,
			ideal = {t(6, 0, 0), t(5, 1, 0)},
			stored = {
				{t(6, 0, 0), State_Missing{4}},
				{t(5, 0, 0), State_Loaded{}},
				{t(4, 0, 0), State_Loaded{}},
				{t(5, 1, 0), State_Missing{2}},
				{t(3, 0, 0), State_Ready{}},
			},
			rendered = {t(3, 0, 0)},
			required = {t(6, 0, 0), t(5, 0, 0), t(4, 0, 0), t(5, 1, 0), t(3, 0, 0)},
		},
		{
			what = "an ideal tile that loaded without data",
			zoom_range = {0, 6},
			ideal = {t(6, 0, 0)},
			stored = {{t(6, 0, 0), State_Loaded{}}},
			required = {t(6, 0, 0), t(5, 0, 0)},
			created = {t(5, 0, 0)},
		},
		{
			what = "a pending ideal tile whose existing parent tried cache probes its grandparent",
			zoom_range = {0, 6},
			ideal = {t(6, 0, 0)},
			stored = {{t(5, 0, 0), State_Tried{}}},
			required = {t(6, 0, 0)},
			optional = {t(5, 0, 0), t(4, 0, 0)},
			created = {t(6, 0, 0), t(4, 0, 0)},
		},
		{
			what = "overscaled tiles that loaded without data",
			zoom_range = {0, 2},
			ideal = {o(4, 2, 0, 0)},
			stored = {
				{o(4, 2, 0, 0), State_Loaded{}},
				{o(3, 2, 0, 0), State_Loaded{}},
				{t(2, 0, 0), State_Loaded{}},
				{t(1, 0, 0), State_Ready{}},
			},
			rendered = {t(1, 0, 0)},
			required = {o(4, 2, 0, 0), o(3, 2, 0, 0), t(2, 0, 0), t(1, 0, 0)},
		},
		{
			what = "a deeper tile past the maximum zoom",
			zoom_range = {0, 2},
			ideal = {t(2, 0, 0)},
			stored = {{t(3, 0, 0), State_Ready{}}, {t(2, 0, 0), State_Tried{}}},
			required = {t(2, 0, 0)},
			optional = {t(1, 0, 0)},
			created = {t(1, 0, 0)},
		},
		{
			what = "the tile an overscaled ideal tile is cut from",
			zoom_range = {0, 2},
			ideal = {o(3, 2, 0, 0)},
			stored = {{t(2, 0, 0), State_Ready{}}},
			rendered = {t(2, 0, 0)},
			required = {o(3, 2, 0, 0)},
			optional = {t(2, 0, 0)},
			created = {o(3, 2, 0, 0)},
		},
		{
			what = "a ready overscaled ideal tile",
			zoom_range = {0, 2},
			ideal = {o(3, 2, 0, 0)},
			stored = {{t(2, 0, 0), State_Ready{}}, {o(3, 2, 0, 0), State_Ready{}}},
			rendered = {o(3, 2, 0, 0)},
			required = {o(3, 2, 0, 0)},
		},
		{
			what = "a tile and the same tile overscaled",
			zoom_range = {0, 2},
			ideal = {t(2, 0, 0)},
			stored = {{t(2, 0, 0), State_Ready{}}, {o(3, 2, 0, 0), State_Ready{}}},
			rendered = {t(2, 0, 0)},
			required = {t(2, 0, 0)},
		},
		{
			what = "the overscaled tile of a missing one at the maximum zoom",
			zoom_range = {0, 2},
			ideal = {t(2, 0, 0)},
			stored = {{o(3, 2, 0, 0), State_Ready{}}},
			rendered = {o(3, 2, 0, 0)},
			required = {t(2, 0, 0)},
			optional = {o(3, 2, 0, 0)},
			created = {t(2, 0, 0)},
		},
		{
			what = "a parent of an overscaled ideal tile that tried the cache",
			zoom_range = {0, 2},
			ideal = {o(3, 2, 0, 0)},
			stored = {{o(3, 2, 0, 0), State_Tried{}}, {t(1, 0, 0), State_Ready{}}},
			rendered = {t(1, 0, 0)},
			required = {o(3, 2, 0, 0)},
			optional = {t(2, 0, 0), t(1, 0, 0)},
			created = {t(2, 0, 0)},
		},
	}
	defer for &case_ in cases {
		case_destroy(&case_)
	}

	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)
	for &case_ in cases {
		stored := make([dynamic]Tiles_From_States_Stored, context.temp_allocator)
		for entry in case_.stored {
			append(&stored, Tiles_From_States_Stored{overscaled_tile_id_data_id(entry.id), entry.state})
		}
		tiles := tiles_from_states(stored[:])
		defer tiles_destroy(&tiles)
		request := Cover_Request {
			ideal = case_.ideal[:],
			coarse = {},
			terrain_reads = {},
			aux_reads = {},
			zoom_range = mln_style.Range(u8){min = case_.zoom_range[0], max = case_.zoom_range[1]},
			max_parent_overscale_factor = case_.max_parent_overscale_factor,
			tile_range = nil,
		}
		plan_cover(&tiles.cover_storage, &request, &plan)
		what := case_.what
		expect_ids(tt, sorted(case_.rendered[:], overscaled_tile_id_cmp), rendered_ids(tt, &plan), what, "rendered")
		expect_ids(tt, data_ids(case_.required[:]), retained_by_necessity(&plan, .Required), what, "required")
		expect_ids(tt, data_ids(case_.optional[:]), retained_by_necessity(&plan, .Optional), what, "optional")
		expect_ids(tt, data_ids(case_.created[:]), sorted(tiles.created[:], data_tile_id_cmp), what, "created")
	}
}

// The data tiles of `ids`, sorted, in temp memory.
data_ids :: proc(ids: []Overscaled_Tile_ID) -> []Data_Tile_ID {
	list := make([]Data_Tile_ID, len(ids), context.temp_allocator)
	for id, i in ids {
		list[i] = overscaled_tile_id_data_id(id)
	}
	return sorted(list, data_tile_id_cmp)
}

expect_ids :: proc(tt: ^testing.T, expected, actual: []$T, what, list: string, loc := #caller_location) {
	testing.expectf(
		tt,
		slice.equal(expected, actual),
		"%s: %s: expected %v, got %v",
		what,
		list,
		expected,
		actual,
		loc = loc,
	)
}

@(test)
tile_store__update_renderables__tests__uncovered_ideal_tiles_emit_occluders_regardless_of_order :: proc(
	tt: ^testing.T,
) {
	testkit.begin(tt)

	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)

	// Missing z6 tile capped at z4 shares z3 ancestor with a missing z5 tile
	// capped at z2. Whether z6 or z5 runs first, z6 is occluded and z3 renders.
	ideals := [?][2]Overscaled_Tile_ID{{t(6, 0, 0), t(5, 1, 0)}, {t(5, 1, 0), t(6, 0, 0)}}
	for &ideal in ideals {
		tiles := tiles_from_states(
			{
				{d(6, 0, 0), State_Missing{4}},
				{d(5, 0, 0), State_Loaded{}},
				{d(4, 0, 0), State_Loaded{}},
				{d(5, 1, 0), State_Missing{2}},
				{d(3, 0, 0), State_Ready{}},
			},
		)
		defer tiles_destroy(&tiles)
		request := Cover_Request {
			ideal = ideal[:],
			coarse = {},
			terrain_reads = {},
			aux_reads = {},
			zoom_range = mln_style.Range(u8){min = 0, max = 16},
			max_parent_overscale_factor = nil,
			tile_range = nil,
		}
		plan_cover(&tiles.cover_storage, &request, &plan)
		rendered := rendered_ids(tt, &plan)
		testing.expectf(
			tt,
			slice.equal([]Overscaled_Tile_ID{t(3, 0, 0)}, rendered),
			"rendered %v, ideal = %v",
			rendered,
			ideal,
		)
		testing.expectf(
			tt,
			slice.equal([]Unwrapped_Tile_ID{overscaled_tile_id_to_unwrapped(t(6, 0, 0))}, plan.occluders[:]),
			"occluders %v, ideal = %v",
			plan.occluders,
			ideal,
		)
	}

	// When the cached ancestor hit IS within the second tile's reach (z4 >= 4),
	// the second tile is covered—not occluded—and doesn't fall back to
	// prefetched children.
	{
		tiles := tiles_from_states(
			{
				{d(5, 1, 0), State_Missing{2}},
				{d(6, 0, 0), State_Pending{}},
				{d(5, 0, 0), State_Loaded{}},
				{d(4, 0, 0), State_Ready{}},
				{d(8, 0, 0), State_Ready{}},
			},
		)
		defer tiles_destroy(&tiles)
		request := Cover_Request {
			ideal = {t(5, 1, 0), t(6, 0, 0)},
			coarse = {},
			terrain_reads = {},
			aux_reads = {},
			zoom_range = mln_style.Range(u8){min = 0, max = 16},
			max_parent_overscale_factor = 2,
			tile_range = nil,
		}
		plan_cover(&tiles.cover_storage, &request, &plan)
		testing.expect(tt, slice.equal([]Overscaled_Tile_ID{t(4, 0, 0)}, rendered_ids(tt, &plan)))
		testing.expect_value(tt, len(plan.occluders), 0)
	}

	// Non-sparse max_parent_overscale_factor cap: z6 capped at z5 is occluded
	// while z5 capped at z4 renders z4.
	{
		tiles := tiles_from_states(
			{
				{d(6, 0, 0), State_Pending{}},
				{d(5, 0, 0), State_Pending{}},
				{d(5, 1, 0), State_Pending{}},
				{d(4, 0, 0), State_Ready{}},
			},
		)
		defer tiles_destroy(&tiles)
		request := Cover_Request {
			ideal = {t(5, 1, 0), t(6, 0, 0)},
			coarse = {},
			terrain_reads = {},
			aux_reads = {},
			zoom_range = mln_style.Range(u8){min = 0, max = 16},
			max_parent_overscale_factor = 1,
			tile_range = nil,
		}
		plan_cover(&tiles.cover_storage, &request, &plan)
		testing.expect(tt, slice.equal([]Overscaled_Tile_ID{t(4, 0, 0)}, rendered_ids(tt, &plan)))
		testing.expect(
			tt,
			slice.equal([]Unwrapped_Tile_ID{overscaled_tile_id_to_unwrapped(t(6, 0, 0))}, plan.occluders[:]),
		)
	}
}

@(test)
tile_store__update_renderables__tests__terrain_reads_need_one_tile_even_when_all_four_children_are_ready :: proc(
	tt: ^testing.T,
) {
	testkit.begin(tt)
	read := d(2, 0, 0)
	parent := d(1, 0, 0)
	tiles := tiles_from_states(
		{
			{read, State_Pending{}},
			{parent, State_Ready{}},
			{d(3, 0, 0), State_Ready{}},
			{d(3, 0, 1), State_Ready{}},
			{d(3, 1, 0), State_Ready{}},
			{d(3, 1, 1), State_Ready{}},
		},
	)
	defer tiles_destroy(&tiles)
	request := Cover_Request {
		ideal = {},
		coarse = {},
		terrain_reads = {read},
		aux_reads = {},
		zoom_range = mln_style.Range(u8){min = 0, max = 16},
		max_parent_overscale_factor = nil,
		tile_range = nil,
	}
	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)
	plan_cover(&tiles.cover_storage, &request, &plan)
	selected, found := plan.terrain[read]
	testing.expect(tt, found)
	testing.expect_value(tt, selected, parent)
	testing.expect(tt, cover_plan_is_retained(&plan, parent))
}

@(test)
tile_store__update_renderables__tests__monotonic_merge_upgrades_necessity_and_preserves_higher_priority :: proc(
	tt: ^testing.T,
) {
	testkit.begin(tt)

	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)

	// `coarse` is load-only at coarse priority; `aux_reads` retains its
	// ready child `d(3, 0, 0)` as Optional at coarse priority and its ready
	// ancestor `d(1, 0, 0)` as Optional via shared ascent cache; `ideal` then
	// upgrades `d(3, 0, 0)` to Required while preserving coarse priority and
	// still renders `d(1, 0, 0)` via the cached ascent hit.
	tiles := tiles_from_states(
		{
			{d(0, 0, 0), State_Pending{}},
			{d(1, 0, 0), State_Ready{}},
			{d(2, 0, 0), State_Pending{}},
			{d(3, 0, 0), State_Ready{}},
			{d(3, 1, 0), State_Pending{}},
		},
	)
	defer tiles_destroy(&tiles)
	request := Cover_Request {
		ideal = {t(3, 0, 0), t(3, 1, 0)},
		coarse = {d(0, 0, 0)},
		terrain_reads = {},
		aux_reads = {d(2, 0, 0)},
		zoom_range = mln_style.Range(u8){min = 0, max = 16},
		max_parent_overscale_factor = nil,
		tile_range = nil,
	}
	plan_cover(&tiles.cover_storage, &request, &plan)

	// `coarse` `d(0, 0, 0)` is Required at coarse(0) and does not render.
	coarse := cover_plan_get_retained(&plan, d(0, 0, 0))
	if testing.expect(tt, coarse != nil, "coarse retained") {
		testing.expect_value(tt, coarse^, Retained_Tile{necessity = .Required, order = tile_load_order_coarse(0)})
	}

	// `d(3, 0, 0)` was touched Optional by `aux_reads` and upgraded to
	// Required by `ideal`, keeping its coarse priority.
	child := cover_plan_get_retained(&plan, d(3, 0, 0))
	if !testing.expect(tt, child != nil, "child retained") {
		return
	}
	testing.expect_value(tt, child.necessity, Tile_Necessity.Required)
	testing.expect(tt, child.order < tile_load_order_ideal(0))

	// `d(1, 0, 0)` was discovered by `aux_reads` (non-rendering) and still
	// rendered when `ideal` tile `t(3, 1, 0)` ascended to it.
	testing.expect(tt, slice.equal([]Overscaled_Tile_ID{t(1, 0, 0), t(3, 0, 0)}, rendered_ids(tt, &plan)))
	testing.expect_value(tt, len(plan.occluders), 0)
}

@(test)
tile_store__update_renderables__tests__two_world_copies_render_shared_descendant_fallback_under_each_wrap :: proc(
	tt: ^testing.T,
) {
	testkit.begin(tt)

	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)
	tiles := tiles_from_states({{d(2, 0, 0), State_Pending{}}, {d(4, 0, 0), State_Ready{}}})
	defer tiles_destroy(&tiles)
	request := Cover_Request {
		ideal = {w(0, 2, 0, 0), w(1, 2, 0, 0)},
		coarse = {},
		terrain_reads = {},
		aux_reads = {},
		zoom_range = mln_style.Range(u8){min = 0, max = 16},
		max_parent_overscale_factor = nil,
		tile_range = nil,
	}
	plan_cover(&tiles.cover_storage, &request, &plan)

	testing.expect(tt, slice.equal([]Overscaled_Tile_ID{w(0, 4, 0, 0), w(1, 4, 0, 0)}, rendered_ids(tt, &plan)))
	testing.expect(tt, slice.equal([]Data_Tile_ID{d(4, 0, 0)}, retained_by_necessity(&plan, .Optional)))
}

// `Tiles` that keep what `plan_cover` asked them to ensure.
Ensured_Tiles :: struct {
	cover_storage: Cover_Storage,
	tiles:         Tiles, // Owned.
	ensured:       [dynamic]Cover_Plan_Retained, // Owned.
}

@(rodata)
ensured_tiles_vtable := Cover_Storage_VTable {
	status = proc(self: ^Cover_Storage, id: Data_Tile_ID) -> (status: Tile_Status, ok: bool) {
		self := container_of(self, Ensured_Tiles, "cover_storage")
		return tiles_status(&self.tiles.cover_storage, id)
	},
	ensure = proc(
		self: ^Cover_Storage,
		id: Data_Tile_ID,
		necessity: Tile_Necessity,
		order: Tile_Load_Order,
	) -> (
		status: Tile_Status,
		ok: bool,
	) {
		self := container_of(self, Ensured_Tiles, "cover_storage")
		append(&self.ensured, Cover_Plan_Retained{id, {necessity, order}})
		return tiles_ensure(&self.tiles.cover_storage, id, necessity, order)
	},
	for_each_renderable = proc(
		self: ^Cover_Storage,
		max_zoom: u8,
		f: support.Closure(proc(env: rawptr, id: Data_Tile_ID)),
	) {
		self := container_of(self, Ensured_Tiles, "cover_storage")
		tiles_for_each_renderable(&self.tiles.cover_storage, max_zoom, f)
	},
}

// Coarse tiles, terrain reads and auxiliary reads take the coarse ranks in that
// order and render nothing; the ideal cover takes ranks of its own, and a tile
// that several of them retain keeps its first, lower order.
@(test)
port__tile_store__update_renderables__reads_rank_before_the_ideal_cover_and_render_nothing :: proc(tt: ^testing.T) {
	testkit.begin(tt)
	REQUIRED :: Tile_Necessity.Required
	OPTIONAL :: Tile_Necessity.Optional
	coarse :: tile_load_order_coarse
	ideal :: tile_load_order_ideal

	storage := Ensured_Tiles {
		cover_storage = {vtable = &ensured_tiles_vtable},
		tiles = tiles_from_states(
			{
				{d(2, 0, 0), State_Tried{}},
				{d(1, 0, 0), State_Ready{}},
				{d(2, 3, 3), State_Missing{2}},
				{d(2, 3, 0), State_Tried{}},
				{d(3, 2, 4), State_Ready{}},
				{d(4, 0, 12), State_Ready{}},
				{d(4, 0, 8), State_Ready{}},
				{d(5, 3, 19), State_Ready{}},
			},
		),
	}
	defer tiles_destroy(&storage.tiles)
	defer delete(storage.ensured)
	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)
	request := Cover_Request {
		// The third repeats the first, and the fifth is a terrain read too.
		ideal = {t(3, 7, 7), t(3, 6, 6), t(3, 7, 7), t(3, 0, 4), t(2, 3, 0)},
		coarse = {d(1, 1, 0), d(1, 1, 1), d(1, 1, 0)},
		// Served by a parent, by nothing but itself, and by nothing.
		terrain_reads = {d(2, 0, 0), d(2, 3, 3), d(2, 3, 0)},
		// One with a ready child, one with only a ready grandchild.
		aux_reads = {d(2, 1, 2), d(2, 0, 3)},
		zoom_range = mln_style.Range(u8){min = 0, max = 16},
	}
	plan_cover(&storage.cover_storage, &request, &plan)

	expected := []Cover_Plan_Retained {
		{d(1, 1, 0), {REQUIRED, coarse(0)}},
		{d(1, 1, 1), {REQUIRED, coarse(1)}},
		{d(2, 0, 0), {REQUIRED, coarse(2)}},
		{d(1, 0, 0), {OPTIONAL, coarse(3)}},
		{d(2, 3, 3), {REQUIRED, coarse(4)}},
		{d(2, 3, 0), {REQUIRED, coarse(5)}},
		{d(2, 1, 2), {REQUIRED, coarse(6)}},
		{d(3, 2, 4), {OPTIONAL, coarse(7)}},
		{d(2, 0, 3), {REQUIRED, coarse(8)}},
		{d(3, 7, 7), {REQUIRED, ideal(0)}},
		{d(3, 6, 6), {REQUIRED, ideal(1)}},
		{d(3, 0, 4), {REQUIRED, ideal(2)}},
		{d(4, 0, 8), {OPTIONAL, ideal(3)}},
	}
	testing.expectf(tt, slice.equal(plan.retained[:], expected), "retained %v", plan.retained)
	testing.expect_value(tt, len(plan.terrain), 2)
	testing.expect_value(tt, plan.terrain[d(2, 0, 0)], d(1, 0, 0))
	testing.expect_value(tt, plan.terrain[d(2, 3, 3)], d(2, 3, 3))
	// The child of the ideal tile alone, not the grandchild under it.
	testing.expect(tt, slice.equal(rendered_ids(tt, &plan), []Overscaled_Tile_ID{t(4, 0, 8)}))
	occluders := [4]Unwrapped_Tile_ID{}
	for id, i in ([]Overscaled_Tile_ID{t(2, 3, 0), t(3, 0, 4), t(3, 6, 6), t(3, 7, 7)}) {
		occluders[i] = overscaled_tile_id_to_unwrapped(id)
	}
	testing.expectf(tt, slice.equal(plan.occluders[:], occluders[:]), "occluders %v", plan.occluders)

	// The storage hears of the order a tile will have, not of its band's next.
	last := storage.ensured[len(storage.ensured) - 2:]
	testing.expect_value(tt, last[0], Cover_Plan_Retained{d(2, 3, 0), {REQUIRED, coarse(5)}})
	testing.expect_value(tt, last[1], Cover_Plan_Retained{d(1, 1, 0), {OPTIONAL, coarse(0)}})

	// Held tiles follow the ideal cover's.
	cover_plan_retain_optional_tail(&plan, d(4, 0, 12))
	cover_plan_retain_optional_tail(&plan, d(3, 6, 6))
	cover_plan_retain_optional_tail(&plan, d(5, 3, 19))
	testing.expect_value(tt, plan.retained[13], Cover_Plan_Retained{d(4, 0, 12), {OPTIONAL, ideal(4)}})
	testing.expect_value(tt, plan.retained[14], Cover_Plan_Retained{d(5, 3, 19), {OPTIONAL, ideal(5)}})
	testing.expect_value(tt, cover_plan_get_retained(&plan, d(3, 6, 6))^, Retained_Tile{REQUIRED, ideal(1)})

	// The next plan starts from nothing.
	request = {
		zoom_range = mln_style.Range(u8){min = 0, max = 16},
	}
	plan_cover(&storage.cover_storage, &request, &plan)
	testing.expect_value(tt, len(plan.retained), 0)
	testing.expect_value(tt, len(plan.terrain), 0)
	testing.expect_value(tt, len(plan.occluders), 0)
	testing.expect(tt, mln_style.sorted_map_is_empty(&plan.rendered))
	testing.expect(tt, !cover_plan_is_retained(&plan, d(3, 6, 6)))
}

@(test)
port__tile_store__update_renderables__a_retained_tile_only_gains :: proc(tt: ^testing.T) {
	testkit.begin(tt)
	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)
	id := d(3, 1, 2)
	testing.expect_value(tt, cover_plan_merged_order(&plan, id, tile_load_order_ideal(3)), tile_load_order_ideal(3))
	testing.expect(tt, cover_plan_retain(&plan, id, .Optional, tile_load_order_ideal(3)))
	testing.expect(tt, !cover_plan_retain(&plan, id, .Required, tile_load_order_coarse(1)))
	testing.expect(tt, !cover_plan_retain(&plan, id, .Optional, tile_load_order_ideal(0)))
	testing.expect_value(
		tt,
		cover_plan_get_retained(&plan, id)^,
		Retained_Tile{necessity = .Required, order = tile_load_order_coarse(1)},
	)
	testing.expect_value(tt, cover_plan_merged_order(&plan, id, tile_load_order_coarse(0)), tile_load_order_coarse(0))
	testing.expect_value(tt, cover_plan_merged_order(&plan, id, tile_load_order_ideal(0)), tile_load_order_coarse(1))
}

// Outside the source's bounds nothing is created, nor occludes, but a tile that
// is there renders.
@(test)
port__tile_store__update_renderables__bounds_keep_tiles_from_being_created :: proc(tt: ^testing.T) {
	testkit.begin(tt)
	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)
	tiles := tiles_from_states({{d(1, 1, 0), State_Ready{}}})
	defer tiles_destroy(&tiles)
	// The west half of the world.
	box := mln_style.World_Box {
		min = {0.0, 0.0},
		max = {0.5, 1.0},
	}
	world: mln_style.World_Mapping
	range := tile_range_from_world_box_for(&world, &box, 0, 16)
	request := Cover_Request {
		ideal = {t(1, 0, 0), t(1, 1, 0), t(1, 1, 1)},
		zoom_range = mln_style.Range(u8){min = 0, max = 16},
		tile_range = &range,
	}
	plan_cover(&tiles.cover_storage, &request, &plan)
	testing.expect(tt, slice.equal(tiles.created[:], []Data_Tile_ID{d(1, 0, 0)}))
	testing.expect(tt, slice.equal(rendered_ids(tt, &plan), []Overscaled_Tile_ID{t(1, 1, 0)}))
	testing.expect(
		tt,
		slice.equal(plan.occluders[:], []Unwrapped_Tile_ID{overscaled_tile_id_to_unwrapped(t(1, 0, 0))}),
	)
}

// A parent is required only once every finer tile up to the ideal one loaded
// without data, and an auxiliary read renders no overscaled stand-in.
@(test)
port__tile_store__update_renderables__a_loaded_parent_of_an_unloaded_tile_requires_nothing :: proc(tt: ^testing.T) {
	testkit.begin(tt)
	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)
	tiles := tiles_from_states(
		{
			{d(3, 0, 0), State_Tried{}},
			{d(2, 0, 0), State_Loaded{}},
			{data_tile_id_with_zxy(4, 3, 5, 5), State_Ready{}},
		},
	)
	defer tiles_destroy(&tiles)
	request := Cover_Request {
		ideal = {t(3, 0, 0)},
		aux_reads = {d(3, 5, 5)},
		zoom_range = mln_style.Range(u8){min = 0, max = 3},
	}
	plan_cover(&tiles.cover_storage, &request, &plan)
	testing.expect(tt, slice.equal(retained_by_necessity(&plan, .Required), []Data_Tile_ID{d(3, 0, 0), d(3, 5, 5)}))
	testing.expect(
		tt,
		slice.equal(
			retained_by_necessity(&plan, .Optional),
			[]Data_Tile_ID{d(1, 0, 0), d(2, 0, 0), data_tile_id_with_zxy(4, 3, 5, 5)},
		),
	)
	testing.expect_value(tt, len(rendered_ids(tt, &plan)), 0)
}

// A TileJSON can give a source zooms past 32, or a `minzoom` over its
// `maxzoom`: the planner takes both.
@(test)
port__tile_store__update_renderables__plans_the_zoom_ranges_a_tilejson_can_give :: proc(tt: ^testing.T) {
	testkit.begin(tt)

	plan := cover_plan_default()
	defer cover_plan_destroy(&plan)

	{
		id := Data_Tile_ID {
			overscaled_z = 34,
			canonical = {z = 34, x = 5, y = 6},
		}
		parent := Data_Tile_ID {
			overscaled_z = 33,
			canonical = {z = 33, x = 2, y = 3},
		}
		tiles := tiles_from_states({{id, State_Tried{}}, {parent, State_Ready{}}})
		defer tiles_destroy(&tiles)
		request := Cover_Request {
			ideal = {data_tile_id_unwrap_to(id, 0)},
			zoom_range = mln_style.Range(u8){min = 0, max = 40},
		}
		plan_cover(&tiles.cover_storage, &request, &plan)
		testing.expect(
			tt,
			slice.equal([]Overscaled_Tile_ID{data_tile_id_unwrap_to(parent, 0)}, rendered_ids(tt, &plan)),
		)
		testing.expect(tt, slice.equal([]Data_Tile_ID{id}, retained_by_necessity(&plan, .Required)))
		testing.expect(tt, slice.equal([]Data_Tile_ID{parent}, retained_by_necessity(&plan, .Optional)))
	}

	{
		tiles := tiles_from_states({})
		defer tiles_destroy(&tiles)
		request := Cover_Request {
			coarse = {d(1, 0, 0)},
			aux_reads = {d(0, 0, 0)},
			zoom_range = mln_style.Range(u8){min = 1, max = 0},
		}
		plan_cover(&tiles.cover_storage, &request, &plan)
		testing.expect(
			tt,
			slice.equal([]Data_Tile_ID{d(0, 0, 0), d(1, 0, 0)}, retained_by_necessity(&plan, .Required)),
		)
		testing.expect_value(tt, len(plan.occluders), 0)
	}
}
