package mln_engine

import "core:slice"
import "mln:support"

// What the engine keeps of a layer's tiles between frames: its value of
// each tile it draws, a value of the layer's type, in a `Tile_Map`, which
// also says what the tile's value was made from and what of that bucket's
// vertex data changed since, and the tile's previous value, which the next
// value the layer makes of the tile may take from. The frame and every
// drape the layer draws in draw the same values.

// What of a bucket's vertex data changed since a tile's draws copied it. The
// zero value says that nothing did.
Bucket_Changes :: struct {
	// The values of the paint properties that read feature state.
	paint:    bool,
	// The opacities that placement sets.
	opacity:  bool,
	// The positions that placement moves, such as of labels along lines or
	// at variable anchors.
	dynamic_: bool `debug:"dynamic"`,
	// Which triangles the bucket draws and in what order.
	sort:     bool,
}

// Everything changed.
BUCKET_CHANGES_ALL :: Bucket_Changes {
	paint    = true,
	opacity  = true,
	dynamic_ = true,
	sort     = true,
}

// Whether anything changed.
@(require_results)
bucket_changes_any :: proc(self: Bucket_Changes) -> bool {
	return self != {}
}

// Adds the changes of `other`.
bucket_changes_bitor_assign :: proc(self: ^Bucket_Changes, other: Bucket_Changes) {
	self.paint |= other.paint
	self.opacity |= other.opacity
	self.dynamic_ |= other.dynamic_
	self.sort |= other.sort
}

// A bucket in one world copy, by which placement keys what it keeps too.
//
// A map key: `==` and Odin's map hashing compare the memory of a struct of
// plain fields, its padding too, so make one as a whole literal, never field
// by field.
Changed_Buckets_Wrapped :: struct {
	bucket: Simple_Identity,
	wrap:   i16,
}

// The buckets whose vertex data changed, by canonical bucket id (for feature
// state / paint changes shared across all world copies) and by `(bucket, wrap)`
// (for placement changes specific to one world copy).
//
// Make one with `changed_buckets_default`; free it with
// `changed_buckets_destroy`.
Changed_Buckets :: struct {
	canonical: map[Simple_Identity]Bucket_Changes, // Owned.
	wrapped:   map[Changed_Buckets_Wrapped]Bucket_Changes, // Owned.
}

// No bucket changed. Its maps are from `allocator`; free it with
// `changed_buckets_destroy`.
@(require_results)
changed_buckets_default :: proc(allocator := context.allocator) -> Changed_Buckets {
	return {
		canonical = make(map[Simple_Identity]Bucket_Changes, allocator),
		wrapped = make(map[Changed_Buckets_Wrapped]Bucket_Changes, allocator),
	}
}

changed_buckets_destroy :: proc(self: ^Changed_Buckets) {
	delete(self.canonical)
	delete(self.wrapped)
	self^ = {}
}

// Records that `changes` of `bucket` changed across every world copy.
changed_buckets_mark :: proc(self: ^Changed_Buckets, bucket: Simple_Identity, changes: Bucket_Changes) {
	if !bucket_changes_any(changes) {
		return
	}
	combined := self.canonical[bucket]
	bucket_changes_bitor_assign(&combined, changes)
	self.canonical[bucket] = combined
}

// Records that `changes` of `bucket` changed for world copy `wrap`.
changed_buckets_mark_wrap :: proc(
	self: ^Changed_Buckets,
	bucket: Simple_Identity,
	wrap: i16,
	changes: Bucket_Changes,
) {
	if !bucket_changes_any(changes) {
		return
	}
	key := Changed_Buckets_Wrapped {
		bucket = bucket,
		wrap   = wrap,
	}
	combined := self.wrapped[key]
	bucket_changes_bitor_assign(&combined, changes)
	self.wrapped[key] = combined
}

@(private, require_results)
changed_buckets_is_empty :: proc(self: ^Changed_Buckets) -> bool {
	return len(self.canonical) == 0 && len(self.wrapped) == 0
}

// Whether `bucket` changed globally or for world copy `wrap`.
@(private, require_results)
changed_buckets_contains_for :: proc(self: ^Changed_Buckets, bucket: Simple_Identity, wrap: i16) -> bool {
	return bucket in self.canonical || Changed_Buckets_Wrapped{bucket = bucket, wrap = wrap} in self.wrapped
}

// What of `bucket` changed, globally or for world copy `wrap`; not ok if
// nothing did.
@(private = "file")
changed_buckets_get :: proc(
	self: ^Changed_Buckets,
	bucket: Simple_Identity,
	wrap: i16,
) -> (
	changes: Bucket_Changes,
	ok: bool,
) {
	bucket_changes_bitor_assign(&changes, self.canonical[bucket])
	bucket_changes_bitor_assign(&changes, self.wrapped[{bucket = bucket, wrap = wrap}])
	return changes, bucket_changes_any(changes)
}

// What the tile showed a layer that its value was made from: the identity of
// its bucket, or of its raster or raster-dem contents, with the generations of
// their mask or mesh and of their DEM's border.
@(private)
Made_From :: struct {
	id:          Simple_Identity,
	generations: [2]u64,
}

// What the engine keeps of a tile a layer draws, whatever the layer's type.
@(private = "file")
Tile_State :: struct {
	// What the tile's value was made from, nil until the engine first
	// sees the tile show the layer something.
	made_from:  Maybe(Made_From),
	// What of the bucket's vertex data changed since the draws copied it.
	changes:    Bucket_Changes,
	// Whether `Layer_Type.tile` has already been called for the current
	// `made_from` and layer evaluation (including when it returned nil).
	tile_built: bool,
}

// The frame's tiles a layer draws, in id order, each with its
// `Tile_State`: the part of a `Tile_Map` that doesn't depend on what the
// layer keeps of a tile. `tile_map_default` makes its lists.
@(private = "file")
Tile_Set :: struct {
	// The tiles' ids, in order.
	ids:      [dynamic]Overscaled_Tile_ID, // Owned.
	// Each tile's state, at the tile's index.
	states:   [dynamic]Tile_State, // Owned.
	// How the tiles' indexes last changed.
	moves:    Tile_Moves, // Owned.
	// The ids that `tile_map_set_tiles` makes the set's; after it, the ids the
	// set had, whose memory the next change reuses.
	incoming: [dynamic]Overscaled_Tile_ID, // Owned.
	// The index after the tile that `tile_set_find` last found,
	// where it looks first.
	next:     int,
}

// Two indexes whose values swap.
@(private = "file")
Tile_Moves_Swap :: struct {
	a: int,
	b: int,
}

// How the indexes of a set's tiles change, as swaps of the values at them
// that move the values of the tiles that stay to their new indexes.
@(private = "file")
Tile_Moves :: struct {
	// The swaps: `swaps[:split]` before the values beyond `kept` leave, and
	// the others after the new tiles' values fill the indexes up to `len_`.
	swaps: [dynamic]Tile_Moves_Swap, // Owned.
	split: int,
	kept:  int,
	len:   int `debug:"len"`,
}

@(private = "file")
tile_moves_destroy :: proc(self: ^Tile_Moves) {
	delete(self.swaps)
	self^ = {}
}

// Moves `values`, one at each index of the set's tiles before the change, so
// that those of the tiles that stay come first, and returns those of the tiles
// that left, for the caller to move elsewhere or destroy before
// `tile_moves_finish`.
@(private = "file", require_results)
tile_moves_begin :: proc(self: ^Tile_Moves, values: ^[dynamic]$V) -> []V {
	for pair in self.swaps[:self.split] {
		slice.swap(values[:], pair.a, pair.b)
	}
	return values[min(self.kept, len(values)):]
}

// Drops the values that `tile_moves_begin` returned, gives the new tiles the
// zero value, and moves each value to its tile's index after the change.
@(private = "file")
tile_moves_finish :: proc(self: ^Tile_Moves, values: ^[dynamic]$V) {
	resize(values, min(self.kept, len(values)))
	if self.len > cap(values) {
		// A frame's tiles come a few at a time: grow by doubling.
		reserve(values, max(self.len, 2 * cap(values)))
	}
	for len(values) < self.len {
		append(values, V{})
	}
	for pair in self.swaps[self.split:] {
		slice.swap(values[:], pair.a, pair.b)
	}
}

@(private = "file")
tile_set_destroy :: proc(self: ^Tile_Set) {
	delete(self.ids)
	delete(self.states)
	tile_moves_destroy(&self.moves)
	delete(self.incoming)
	self^ = {}
}

// Says how the set's tiles become `incoming`, in `moves`, for the caller to move
// the ids, the states and the values by. Returns whether they change.
@(private = "file", require_results)
tile_set_plan :: proc(self: ^Tile_Set) -> bool {
	// The set's ids are sorted, so most frames' tiles need no sort to show that
	// nothing changed.
	if slice.equal(self.ids[:], self.incoming[:]) {
		return false
	}
	// The stable sort, which the renderer's other sorts of tile ids
	// share, allocates nothing for a frame's tens of tiles.
	slice.sort_by_cmp(self.incoming[:], overscaled_tile_id_cmp)
	resize(&self.incoming, len(slice.unique(self.incoming[:])))
	if slice.equal(self.ids[:], self.incoming[:]) {
		return false
	}
	ids, incoming, moves := self.ids[:], self.incoming[:], &self.moves
	clear(&moves.swaps)
	// The tiles that stay move to the front, in order, ahead of those
	// that leave...
	kept := 0
	it := kept_tiles(ids, incoming)
	for old in kept_tiles_next(&it) {
		if kept != old {
			append(&moves.swaps, Tile_Moves_Swap{kept, old})
		}
		kept += 1
	}
	moves.split = len(moves.swaps)
	moves.kept = kept
	moves.len = len(incoming)
	// ...and then, from the last to the first, to their new indexes,
	// whose values are the new tiles' until then.
	rank := 0
	it = kept_tiles(ids, incoming)
	for _, new_ in kept_tiles_next(&it) {
		if rank != new_ {
			append(&moves.swaps, Tile_Moves_Swap{new_, rank})
		}
		rank += 1
	}
	slice.reverse(moves.swaps[moves.split:])
	return true
}

// Moves the tiles' states to the tiles `wrap_delta` world copies east of
// theirs. The cover clamps root wraps tightly around the camera, so a wrap
// jump never overflows `i16` and shifting uniformly preserves sorted order.
@(private = "file")
tile_set_shift_wraps :: proc(self: ^Tile_Set, wrap_delta: i16) {
	for &id in self.ids {
		id = overscaled_tile_id_shifted(id, wrap_delta)
	}
}

// The index of `tile_id`, if it is one of the set's.
@(private)
tile_set_index_of :: proc(self: ^Tile_Set, tile_id: Overscaled_Tile_ID) -> (index: int, ok: bool) {
	return slice.binary_search_by(self.ids[:], tile_id, overscaled_tile_id_cmp)
}

// `tile_set_index_of`, looking first at the index after the
// tile it last found, or at the first after the last one: the engine readies a layer's tile values and the
// layer then makes its draws of them in the same order, the tiles' id
// order for most layer types.
@(private = "file")
tile_set_find :: proc(self: ^Tile_Set, tile_id: Overscaled_Tile_ID) -> (index: int, ok: bool) {
	next := self.next if self.next < len(self.ids) else 0
	if next < len(self.ids) && self.ids[next] == tile_id {
		index = next
	} else {
		index = tile_set_index_of(self, tile_id) or_return
	}
	self.next = index + 1
	return index, true
}

@(private = "file")
tile_set_clear :: proc(self: ^Tile_Set) {
	clear(&self.ids)
	clear(&self.states)
}

@(private = "file")
tile_set_mark_changed :: proc(self: ^Tile_Set, changed: ^Changed_Buckets) -> bool {
	any_ := false
	for id, i in self.ids {
		any_ |= tile_state_mark_changed(&self.states[i], id, changed)
	}
	return any_
}

// Adds what changed of the bucket that the value of the tile `id` was made from.
// Returns whether anything did.
@(private = "file")
tile_state_mark_changed :: proc(self: ^Tile_State, id: Overscaled_Tile_ID, changed: ^Changed_Buckets) -> bool {
	made_from := self.made_from.? or_return
	changes := changed_buckets_get(changed, made_from.id, id.wrap) or_return
	bucket_changes_bitor_assign(&self.changes, changes)
	return true
}

@(private = "file")
tile_set_reset_built :: proc(self: ^Tile_Set) {
	for &state in self.states {
		state.tile_built = false
	}
}

// The iterator of `kept_tiles`.
@(private = "file")
Kept_Tiles_Iter :: struct {
	old:       []Overscaled_Tile_ID, // Borrowed: valid until the lists change.
	new:       []Overscaled_Tile_ID `debug:"new"`, // Borrowed: valid until the lists change.
	// Where the next ids of the two lists are.
	old_index: int,
	new_index: int,
}

// The tiles of both `old` and `new_`, sorted ids, each with its index in
// `old` and in `new_`, in order. Borrows both lists.
@(private = "file")
kept_tiles :: proc(old, new_: []Overscaled_Tile_ID) -> Kept_Tiles_Iter {
	return {old = old, new = new_}
}

@(private = "file")
kept_tiles_next :: proc(it: ^Kept_Tiles_Iter) -> (old, new_: int, ok: bool) {
	for it.new_index < len(it.new) {
		index := it.new_index
		id := it.new[index]
		it.new_index += 1
		for it.old_index < len(it.old) && overscaled_tile_id_cmp(it.old[it.old_index], id) == .Less {
			it.old_index += 1
		}
		if it.old_index < len(it.old) && it.old[it.old_index] == id {
			return it.old_index, index, true
		}
	}
	return 0, 0, false
}

// A layer's values of the frame's tiles, which the engine keeps, by tile id:
// what each tile's value was made from and what of its bucket changed
// since, and the value, a `T` of the layer's type, from when the layer
// makes one (`Layer_Type.tile`). A value that the map retires, rather
// than drops, stays as the tile's previous value until the layer makes the
// tile's next one, which takes it.
//
// The values of the last tiles that left the frame stay too, off screen, for
// when their tiles come back, as those at the horizon of a tilted view do while
// it turns.
//
// It owns the values, which `destroy_t` drops. Make one with `tile_map_default`;
// free it with `tile_map_destroy`.
Tile_Map :: struct($T: typeid) {
	set:       Tile_Set, // Owned.
	// Each tile's values, at the tile's index in the set.
	values:    [dynamic]Layer_Drawing_Slot(T), // Owned.
	// The tiles that left with a value, in no order.
	offscreen: [dynamic]Offscreen_Tile(T), // Owned.
	// How often tiles left.
	departure: u64,
	// Drops a value the map drops; nil when `T` owns nothing.
	destroy_t: proc(value: ^T),
}

// A tile's value in a `Tile_Map`, and its previous one.
@(private = "file")
Layer_Drawing_Slot :: struct($T: typeid) {
	value:    Maybe(T), // Owned.
	previous: Maybe(T), // Owned.
}

// How many tiles that left the frame a map keeps the values of.
@(private)
MAX_OFFSCREEN_TILES :: 32

// A tile that left the frame, with its value, or its previous one if it has no
// other.
@(private = "file")
Offscreen_Tile :: struct($T: typeid) {
	id:       Overscaled_Tile_ID,
	state:    Tile_State,
	// The map's `departure` at which it left.
	left:     u64,
	// Whether `value` is the tile's previous one.
	previous: bool,
	value:    T, // Owned.
}

// The value that `held` holds, nil for none. Borrowed: valid until `held`
// changes.
@(private = "file")
held_value :: proc(held: ^Maybe($T)) -> ^T {
	// The compiler's `&held.(T)` is `ok` for a nil `Maybe` of a pointer too.
	if held^ == nil {
		return nil
	}
	value, _ := &held.(T)
	return value
}

// Drops what `held` holds with `destroy_t`, nil when `T` owns nothing. Writes
// nothing when it holds nothing: a nil `Maybe` clears all of its value's bytes.
@(private = "file")
held_drop :: proc(held: ^Maybe($T), destroy_t: proc(value: ^T)) {
	value := held_value(held)
	if value == nil {
		return
	}
	if destroy_t != nil {
		destroy_t(value)
	}
	held^ = nil
}

// Destroys the value and the previous one with `destroy_t`, nil when `T` owns
// nothing, and leaves the slot empty.
@(private = "file")
layer_drawing_slot_destroy :: proc(
	self: ^Layer_Drawing_Slot($T),
	destroy_t: proc(value: ^T),
	allocator := context.allocator,
) {
	if value := held_value(&self.value); value != nil && destroy_t != nil {
		support.destroy_with(value, destroy_t, allocator)
	}
	if previous := held_value(&self.previous); previous != nil && destroy_t != nil {
		support.destroy_with(previous, destroy_t, allocator)
	}
	self^ = {}
}

// Makes the value, if there is one, the previous one, dropping the one before
// with `destroy_t` (nil when `T` owns nothing).
@(private = "file")
layer_drawing_slot_retire :: proc(self: ^Layer_Drawing_Slot($T), destroy_t: proc(value: ^T)) {
	if self.value == nil {
		return
	}
	if previous := held_value(&self.previous); previous != nil && destroy_t != nil {
		destroy_t(previous)
	}
	self.previous = self.value
	self.value = nil
}

// A map without tiles. `destroy_t` drops a value the map drops, nil when `T`
// owns nothing. The map's memory is from `allocator`; free it with
// `tile_map_destroy`.
@(require_results)
tile_map_default :: proc($T: typeid, destroy_t: proc(value: ^T), allocator := context.allocator) -> Tile_Map(T) {
	return {
		set = {
			ids = make([dynamic]Overscaled_Tile_ID, allocator),
			states = make([dynamic]Tile_State, allocator),
			moves = {swaps = make([dynamic]Tile_Moves_Swap, allocator)},
			incoming = make([dynamic]Overscaled_Tile_ID, allocator),
		},
		values = make([dynamic]Layer_Drawing_Slot(T), allocator),
		offscreen = make([dynamic]Offscreen_Tile(T), allocator),
		destroy_t = destroy_t,
	}
}

tile_map_destroy :: proc(self: ^Tile_Map($T), allocator := context.allocator) {
	tile_set_destroy(&self.set)
	for &slot in self.values {
		layer_drawing_slot_destroy(&slot, self.destroy_t, allocator)
	}
	delete(self.values)
	tile_map_clear_offscreen(self, allocator)
	delete(self.offscreen)
	self^ = {}
}

// Makes `tiles`, the frame's tiles of the layer in any order, those the
// map has entries for. It keeps the entries of those it had, and brings back
// those of the tiles that are off screen. The others leave, and stay off
// screen if `retain`; otherwise every tile off screen drops. Returns whether the set
// of tiles changed. Copies the ids.
@(private)
tile_map_set_tiles :: proc(self: ^Tile_Map($T), tiles: []Overscaled_Tile_ID, retain := true) -> bool {
	if !retain {
		tile_map_clear_offscreen(self)
	}
	set := &self.set
	clear(&set.incoming)
	append(&set.incoming, ..tiles)
	if !tile_set_plan(set) {
		return false
	}
	moves := &set.moves
	left_ids := tile_moves_begin(moves, &set.ids)
	left_states := tile_moves_begin(moves, &set.states)
	left := tile_moves_begin(moves, &self.values)
	self.departure += 1
	for &slot, i in left {
		if retain {
			tile_map_move_offscreen(self, left_ids[i], left_states[i], &slot)
		}
		layer_drawing_slot_destroy(&slot, self.destroy_t)
	}
	tile_moves_finish(moves, &set.states)
	tile_moves_finish(moves, &self.values)
	set.ids, set.incoming = set.incoming, set.ids
	if len(self.offscreen) == 0 {
		return true
	}
	// The ids that the set had and keeps, in order.
	kept := set.incoming[:moves.kept]
	for id, i in set.ids {
		if len(kept) != 0 && kept[0] == id {
			kept = kept[1:]
			continue
		}
		for &tile, at in self.offscreen {
			if tile.id != id {
				continue
			}
			set.states[i] = tile.state
			slot := &self.values[i]
			(&slot.previous if tile.previous else &slot.value)^ = tile.value
			unordered_remove(&self.offscreen, at)
			break
		}
	}
	for len(self.offscreen) > MAX_OFFSCREEN_TILES {
		oldest := 0
		for tile, at in self.offscreen {
			if tile.left < self.offscreen[oldest].left {
				oldest = at
			}
		}
		tile_map_drop_offscreen(self, oldest)
	}
	return true
}

// Takes a value from `slot`, of the tile `id` that leaves the frame, if it has
// one.
@(private = "file")
tile_map_move_offscreen :: proc(
	self: ^Tile_Map($T),
	id: Overscaled_Tile_ID,
	state: Tile_State,
	slot: ^Layer_Drawing_Slot(T),
) {
	previous := slot.value == nil
	held := &slot.previous if previous else &slot.value
	value := held_value(held)
	if value == nil {
		return
	}
	append(
		&self.offscreen,
		Offscreen_Tile(T){id = id, state = state, left = self.departure, previous = previous, value = value^},
	)
	held^ = nil
}

@(private = "file")
tile_map_drop_offscreen :: proc(self: ^Tile_Map($T), at: int) {
	if self.destroy_t != nil {
		self.destroy_t(&self.offscreen[at].value)
	}
	unordered_remove(&self.offscreen, at)
}

// Drops the values of the tiles off screen. Those of the frame's tiles stay.
@(private)
tile_map_clear_offscreen :: proc(self: ^Tile_Map($T), allocator := context.allocator) {
	if self.destroy_t != nil {
		for &tile in self.offscreen {
			support.destroy_with(&tile.value, self.destroy_t, allocator)
		}
	}
	clear(&self.offscreen)
}

// Drops the values of the tiles off screen that `keep` returns false for.
@(private)
tile_map_retain_offscreen :: proc(
	self: ^Tile_Map($T),
	keep: proc(tile_id: Overscaled_Tile_ID, data: ^$D) -> bool,
	data: ^D,
) {
	#reverse for tile, at in self.offscreen {
		if !keep(tile.id, data) {
			tile_map_drop_offscreen(self, at)
		}
	}
}

// Whether the map has no tiles.
@(private, require_results)
tile_map_is_empty :: proc(self: ^Tile_Map($T)) -> bool {
	return len(self.set.ids) == 0
}

// Drops the entries of the tiles, and those off screen.
@(private)
tile_map_clear_tiles :: proc(self: ^Tile_Map($T)) {
	tile_map_clear_offscreen(self)
	tile_set_clear(&self.set)
	for &slot in self.values {
		layer_drawing_slot_destroy(&slot, self.destroy_t)
	}
	clear(&self.values)
}

// Moves the tiles' entries to the tiles `wrap_delta` world copies east
// of theirs.
@(private)
tile_map_shift_wraps :: proc(self: ^Tile_Map($T), wrap_delta: i16) {
	tile_set_shift_wraps(&self.set, wrap_delta)
	for &tile in self.offscreen {
		tile.id = overscaled_tile_id_shifted(tile.id, wrap_delta)
	}
}

// Adds `changed` to the changes of the tiles whose values were made from
// a bucket in it. Returns whether any of the frame's tiles in this map was
// affected.
@(private)
tile_map_mark_changed :: proc(self: ^Tile_Map($T), changed: ^Changed_Buckets) -> bool {
	for &tile in self.offscreen {
		tile_state_mark_changed(&tile.state, tile.id, changed)
	}
	return tile_set_mark_changed(&self.set, changed)
}

// Marks every tile's cached value as needing a fresh `Layer_Type.tile` check
// if it currently holds nil.
@(private)
tile_map_reset_built :: proc(self: ^Tile_Map($T)) {
	tile_set_reset_built(&self.set)
	for &tile in self.offscreen {
		tile.state.tile_built = false
	}
}

// Drops the tiles' values and their previous ones, and those off screen. The
// tiles' entries stay.
tile_map_clear :: proc(self: ^Tile_Map($T)) {
	tile_map_clear_offscreen(self)
	for &slot in self.values {
		layer_drawing_slot_destroy(&slot, self.destroy_t)
	}
	tile_set_reset_built(&self.set)
}

// Makes the tiles' values their previous ones, and drops those off screen. The
// tiles' entries stay.
@(private)
tile_map_retire :: proc(self: ^Tile_Map($T)) {
	tile_map_clear_offscreen(self)
	for &slot in self.values {
		layer_drawing_slot_retire(&slot, self.destroy_t)
	}
	tile_set_reset_built(&self.set)
}

// What the layer keeps of `tile_id`, if the tile is one of the frame's
// and the layer keeps anything of it; nil otherwise. Borrowed: valid until the
// map changes.
@(require_results)
tile_map_get :: proc(self: ^Tile_Map($T), tile_id: Overscaled_Tile_ID) -> ^T {
	index, ok := tile_set_index_of(&self.set, tile_id)
	if !ok || index >= len(self.values) {
		return nil
	}
	return held_value(&self.values[index].value)
}

// What the layer keeps of `tile_id`, if the tile is one of the frame's
// and the layer keeps anything of it; nil otherwise. Borrowed: valid until the
// map changes.
tile_map_find :: proc(self: ^Tile_Map($T), tile_id: Overscaled_Tile_ID) -> ^T {
	index, ok := tile_set_find(&self.set, tile_id)
	if !ok || index >= len(self.values) {
		return nil
	}
	return held_value(&self.values[index].value)
}

// Drops what the layer keeps of `tile_id`, its previous value too.
tile_map_destroy_value :: proc(self: ^Tile_Map($T), tile_id: Overscaled_Tile_ID) {
	index, ok := tile_set_find(&self.set, tile_id)
	if ok && index < len(self.values) {
		layer_drawing_slot_destroy(&self.values[index], self.destroy_t)
	}
}

// The iterator of `tile_map_entries`.
@(private)
Tile_Map_Entries_Iter :: struct($T: typeid) {
	tiles: ^Tile_Map(T), // Borrowed: valid until the map's tiles change.
	// The next tile's index in the map.
	index: int,
}

// The tiles, in order, each with its entry. Borrows the map, whose tiles must
// not change while the iterator is used.
@(private)
tile_map_entries :: proc(self: ^Tile_Map($T)) -> Tile_Map_Entries_Iter(T) {
	return {tiles = self}
}

@(private)
tile_map_entries_next :: proc(
	it: ^Tile_Map_Entries_Iter($T),
) -> (
	tile_id: Overscaled_Tile_ID,
	entry: Tile_Entry(T),
	ok: bool,
) {
	tiles, index := it.tiles, it.index
	if index >= min(len(tiles.set.ids), len(tiles.set.states), len(tiles.values)) {
		return
	}
	it.index += 1
	return tiles.set.ids[index], tile_entry_make(&tiles.set.states[index], &tiles.values[index], tiles.destroy_t), true
}

// The value of `tile_id`, with what of its bucket changed since the
// value last copied it, which the layer is about to copy again; not ok
// if the tile isn't one of the frame's or the layer keeps no value of
// it. Takes the changes either way. The value is borrowed: valid until the map
// changes.
tile_map_take_changes :: proc(
	self: ^Tile_Map($T),
	tile_id: Overscaled_Tile_ID,
) -> (
	changes: Bucket_Changes,
	value: ^T,
	ok: bool,
) {
	entry := tile_map_entry(self, tile_id) or_return
	taken := tile_entry_take_changes(&entry)
	held := held_value(entry.value)
	if held == nil {
		return {}, nil, false
	}
	return taken, held, true
}

// The entry of `tile_id`, if the tile is one of the frame's.
tile_map_entry :: proc(self: ^Tile_Map($T), tile_id: Overscaled_Tile_ID) -> (entry: Tile_Entry(T), ok: bool) {
	index := tile_set_find(&self.set, tile_id) or_return
	if index >= len(self.set.states) || index >= len(self.values) {
		return
	}
	return tile_entry_make(&self.set.states[index], &self.values[index], self.destroy_t), true
}

// The entry of a tile in a `Tile_Map`: a view of the tile's state and slot,
// which owns nothing and is valid until the map's tiles change.
Tile_Entry :: struct($T: typeid) {
	// Private to this file.
	state:     ^Tile_State, // Borrowed: valid until the map's tiles change.
	// What the layer keeps of the tile, if anything. The map owns it: whoever
	// writes over a value destroys that value first.
	value:     ^Maybe(T), // Borrowed: valid until the map's tiles change.
	// The tile's previous value, which the map retired. Private to this file.
	previous:  ^Maybe(T), // Borrowed: valid until the map's tiles change.
	// The map's `destroy_t`; nil when `T` owns nothing. Private to this file.
	destroy_t: proc(value: ^T),
}

@(private = "file")
tile_entry_make :: proc(
	state: ^Tile_State,
	slot: ^Layer_Drawing_Slot($T),
	destroy_t: proc(value: ^T),
) -> Tile_Entry(T) {
	return {state = state, value = &slot.value, previous = &slot.previous, destroy_t = destroy_t}
}

// Makes the tile's value, if it has one, its previous one.
@(private)
tile_entry_retire :: proc(self: ^Tile_Entry($T)) {
	if self.value^ != nil {
		if previous := held_value(self.previous); previous != nil && self.destroy_t != nil {
			self.destroy_t(previous)
		}
		self.previous^ = self.value^
		self.value^ = nil
	}
	self.state.tile_built = false
}

// Records that `Layer_Type.tile` has been called for this tile.
@(private)
tile_entry_mark_tile_built :: proc(self: ^Tile_Entry($T)) {
	self.state.tile_built = true
}

// Whether the tile's bucket has pending vertex-data changes.
@(private, require_results)
tile_entry_has_changes :: proc(self: ^Tile_Entry($T)) -> bool {
	return bucket_changes_any(self.state.changes)
}

// Takes the tile's previous value, for the layer's next value of the
// tile. The caller owns it.
@(private)
tile_entry_take_previous :: proc(self: ^Tile_Entry($T)) -> Maybe(T) {
	previous := self.previous^
	self.previous^ = nil
	return previous
}

// Records what the tile shows the layer: `made_from`, or nil for
// nothing. The tile's value drops for nothing, with its previous one,
// and retires where it was made from something else, which drops the
// changes of what it was made from too. Returns whether what the tile
// shows changed.
@(private)
tile_entry_show :: proc(self: ^Tile_Entry($T), made_from: Maybe(Made_From)) -> bool {
	if made_from == nil {
		changed := self.state.made_from != nil || self.value^ != nil
		self.state.made_from = nil
		held_drop(self.value, self.destroy_t)
		held_drop(self.previous, self.destroy_t)
		self.state.changes = {}
		self.state.tile_built = false
		return changed
	}
	if self.state.made_from == made_from {
		return false
	}
	if self.state.made_from != nil {
		tile_entry_retire(self)
	}
	self.state.made_from = made_from
	self.state.changes = {}
	self.state.tile_built = false
	return true
}

// What of the tile's bucket changed since its value last copied it,
// which the layer is about to copy again.
tile_entry_take_changes :: proc(self: ^Tile_Entry($T)) -> Bucket_Changes {
	changes := self.state.changes
	self.state.changes = {}
	return changes
}
