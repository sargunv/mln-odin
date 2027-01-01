#+test
#+private file
package mln_engine

import "core:testing"

import "mln:support/testkit"

// Whether `tile_id` is one of the frame's tiles of the layer.
@(require_results)
tile_map_has_tile :: proc(self: ^Tile_Map($T), tile_id: Overscaled_Tile_ID) -> bool {
	_, ok := tile_set_index_of(&self.set, tile_id)
	return ok
}

// Sets what `tiles` keeps of `tile_id` to `value`, if the tile is one
// of the map's; returns whether it is. Takes ownership of `value`, which a map
// without the tile drops.
set :: proc(tiles: ^Tile_Map($T), tile_id: Overscaled_Tile_ID, value: T) -> bool {
	value := value
	entry, ok := tile_map_entry(tiles, tile_id)
	if !ok {
		if tiles.destroy_t != nil {
			tiles.destroy_t(&value)
		}
		return false
	}
	if before, has_value := &entry.value.(T); has_value && tiles.destroy_t != nil {
		tiles.destroy_t(before)
	}
	entry.value^ = value
	return true
}

// The bucket that the value of `tile_id` in `tiles` was made from.
bucket_of :: proc(tiles: ^Tile_Map($T), tile_id: Overscaled_Tile_ID) -> Maybe(Simple_Identity) {
	entry, ok := tile_map_entry(tiles, tile_id)
	if !ok {
		return nil
	}
	made_from, has_made_from := entry.state.made_from.?
	if !has_made_from {
		return nil
	}
	return made_from.id
}

// Records that `tile_id` shows `bucket` in `tiles`; returns whether the
// tile is one of the map's.
show :: proc(tiles: ^Tile_Map($T), tile_id: Overscaled_Tile_ID, bucket: Simple_Identity) -> bool {
	entry, ok := tile_map_entry(tiles, tile_id)
	if !ok {
		return false
	}
	tile_entry_show(&entry, Made_From{id = bucket, generations = {0, 0}})
	return true
}

// Takes the changes of `tile_id`; nil if the tile is not one of the map's.
take :: proc(tiles: ^Tile_Map($T), tile_id: Overscaled_Tile_ID) -> Maybe(Bucket_Changes) {
	entry, ok := tile_map_entry(tiles, tile_id)
	if !ok {
		return nil
	}
	return tile_entry_take_changes(&entry)
}

// The entry of `tile_id`, which must be one of the map's.
expect_entry :: proc(t: ^testing.T, tiles: ^Tile_Map($T), tile_id: Overscaled_Tile_ID) -> Tile_Entry(T) {
	entry, ok := tile_map_entry(tiles, tile_id)
	if !ok {
		testing.fail_now(t, "the tile is not one of the map's")
	}
	return entry
}

// What `value` points to; nil for nil.
copied :: proc(value: ^$T) -> Maybe(T) {
	if value == nil {
		return nil
	}
	return value^
}

// A tile's changes are those of the bucket its draws were built from,
// until the draws take them; a tile that leaves the frame
// takes its entry with it.
@(test)
layer__layer_drawing__tests__changes_follow_the_tiles_bucket :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile, other := overscaled_tile_id_with_zxy(1, 0, 1, 1, 0), overscaled_tile_id_with_zxy(1, 0, 1, 0, 0)
	bucket, other_bucket := simple_identity_make(), simple_identity_make()
	tiles := tile_map_default(struct {}, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {tile, other})
	testing.expect(t, show(&tiles, tile, bucket))
	testing.expect(t, show(&tiles, tile, bucket))
	testing.expect(t, show(&tiles, other, other_bucket))

	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	changed_buckets_mark(&changed, bucket, {paint = true})
	changed_buckets_mark(&changed, bucket, {sort = true})
	tile_map_mark_changed(&tiles, &changed)

	testing.expect_value(t, take(&tiles, tile), Maybe(Bucket_Changes)(Bucket_Changes{paint = true, sort = true}))
	testing.expect_value(t, take(&tiles, tile), Maybe(Bucket_Changes)(Bucket_Changes{}))
	testing.expect_value(t, take(&tiles, other), Maybe(Bucket_Changes)(Bucket_Changes{}))

	tile_map_set_tiles(&tiles, {other})
	testing.expect(t, !tile_map_has_tile(&tiles, tile))
	testing.expect_value(t, bucket_of(&tiles, other), Maybe(Simple_Identity)(other_bucket))
	tile_map_shift_wraps(&tiles, 1)
	testing.expect_value(
		t,
		bucket_of(&tiles, overscaled_tile_id_unwrap_to(other, 1)),
		Maybe(Simple_Identity)(other_bucket),
	)
}

// A tile that shows another bucket, or bucket of another generation,
// retires its value and drops the changes of the bucket before; one
// that shows nothing drops its value and its previous one.
@(test)
layer__layer_drawing__tests__another_bucket_retires_the_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := overscaled_tile_id_with_zxy(1, 0, 1, 1, 0)
	bucket, other_bucket := simple_identity_make(), simple_identity_make()
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {tile})
	testing.expect(t, set(&tiles, tile, 1))
	testing.expect(t, show(&tiles, tile, bucket))
	testing.expect_value(t, copied(tile_map_get(&tiles, tile)), Maybe(u32)(1))
	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	changed_buckets_mark(&changed, bucket, {paint = true})
	tile_map_mark_changed(&tiles, &changed)
	testing.expect(t, show(&tiles, tile, other_bucket))
	testing.expect(t, tile_map_get(&tiles, tile) == nil)
	testing.expect_value(t, take(&tiles, tile), Maybe(Bucket_Changes)(Bucket_Changes{}))
	entry := expect_entry(t, &tiles, tile)
	testing.expect_value(t, tile_entry_take_previous(&entry), Maybe(u32)(1))
	entry = expect_entry(t, &tiles, tile)
	testing.expect_value(t, tile_entry_take_previous(&entry), Maybe(u32)(nil))

	testing.expect(t, set(&tiles, tile, 2))
	entry = expect_entry(t, &tiles, tile)
	tile_entry_show(&entry, Made_From{id = other_bucket, generations = {1, 0}})
	testing.expect(t, tile_map_get(&tiles, tile) == nil)
	testing.expect(t, set(&tiles, tile, 3))
	entry = expect_entry(t, &tiles, tile)
	tile_entry_show(&entry, nil)
	testing.expect(t, tile_map_get(&tiles, tile) == nil)
	entry = expect_entry(t, &tiles, tile)
	testing.expect_value(t, tile_entry_take_previous(&entry), Maybe(u32)(nil))

	testing.expect(t, set(&tiles, tile, 4))
	tile_map_retire(&tiles)
	testing.expect(t, tile_map_get(&tiles, tile) == nil)
	entry = expect_entry(t, &tiles, tile)
	testing.expect_value(t, tile_entry_take_previous(&entry), Maybe(u32)(4))
}

// Each tile keeps its value and bucket as tiles before and after it
// come and go, and in whatever order the frame gives the tiles.
@(test)
layer__layer_drawing__tests__values_stay_with_their_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids: [6]Overscaled_Tile_ID
	for &id, x in ids {
		id = overscaled_tile_id_with_zxy(3, 0, 3, u32(x), 2)
	}
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {ids[4], ids[1], ids[2]})
	for i in ([]int{1, 2, 4}) {
		testing.expect(t, set(&tiles, ids[i], u32(i)))
	}
	bucket := simple_identity_make()
	testing.expect(t, show(&tiles, ids[2], bucket))
	tile_map_set_tiles(&tiles, {ids[5], ids[2], ids[0], ids[4], ids[3]})
	values: [6]Maybe(u32)
	for id, i in ids {
		values[i] = copied(tile_map_get(&tiles, id))
	}
	testing.expect_value(t, values, [6]Maybe(u32){nil, nil, 2, nil, 4, nil})
	testing.expect_value(t, bucket_of(&tiles, ids[2]), Maybe(Simple_Identity)(bucket))
	testing.expect(t, set(&tiles, ids[0], 0))
	tile_map_set_tiles(&tiles, {ids[4], ids[0], ids[4]})
	for id, i in ids {
		values[i] = copied(tile_map_get(&tiles, id))
	}
	testing.expect_value(t, values, [6]Maybe(u32){0, nil, nil, nil, 4, nil})
	testing.expect(t, !tile_map_has_tile(&tiles, ids[2]))
}

// Each tile keeps its value and bucket from any set of tiles to any
// other.
@(test)
layer__layer_drawing__tests__values_stay_through_every_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids: [5]Overscaled_Tile_ID
	for &id, x in ids {
		id = overscaled_tile_id_with_zxy(3, 0, 3, u32(x), 2)
	}
	buckets: [5]Simple_Identity
	for &bucket in buckets {
		bucket = simple_identity_make()
	}
	tiles := tile_map_default(int, nil)
	defer tile_map_destroy(&tiles)
	subset := make([dynamic]Overscaled_Tile_ID)
	defer delete(subset)
	for from in u32(0) ..< 32 {
		for to in u32(0) ..< 32 {
			tile_map_clear_tiles(&tiles)
			clear(&subset)
			for id, i in ids {
				if from & (1 << uint(i)) != 0 {
					append(&subset, id)
				}
			}
			tile_map_set_tiles(&tiles, subset[:])
			for id, i in ids {
				show(&tiles, id, buckets[i])
				set(&tiles, id, i)
			}
			clear(&subset)
			#reverse for id, i in ids {
				if to & (1 << uint(i)) != 0 {
					append(&subset, id)
				}
			}
			tile_map_set_tiles(&tiles, subset[:])
			values, expected: [5]Maybe(int)
			for id, i in ids {
				values[i] = copied(tile_map_get(&tiles, id))
				if from & to & (1 << uint(i)) != 0 {
					expected[i] = i
				}
			}
			testing.expectf(t, expected == values, "from %05b to %05b: %v, not %v", from, to, values, expected)
			kept_buckets, expected_buckets: [5]Maybe(Simple_Identity)
			for id, i in ids {
				kept_buckets[i] = bucket_of(&tiles, id)
				if from & to & (1 << uint(i)) != 0 {
					expected_buckets[i] = buckets[i]
				}
			}
			testing.expectf(
				t,
				expected_buckets == kept_buckets,
				"from %05b to %05b: %v, not %v",
				from,
				to,
				kept_buckets,
				expected_buckets,
			)
		}
	}
}

// What the layer keeps of a tile moves with the tile across a wrap jump,
// and as other tiles come and go, and goes when the tile leaves the frame
// or the map is cleared.
@(test)
layer__layer_drawing__tests__caches_follow_their_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile, other := overscaled_tile_id_with_zxy(1, 0, 1, 1, 0), overscaled_tile_id_with_zxy(1, 0, 1, 0, 0)
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {tile, other})
	testing.expect(t, set(&tiles, tile, 1))
	testing.expect(t, set(&tiles, other, 2))
	testing.expect(t, !set(&tiles, overscaled_tile_id_with_zxy(1, 0, 1, 1, 1), 3))

	tile_map_shift_wraps(&tiles, 1)
	moved := overscaled_tile_id_unwrap_to(tile, 1)
	testing.expect_value(t, copied(tile_map_find(&tiles, moved)), Maybe(u32)(1))
	tile_map_set_tiles(&tiles, {moved})
	testing.expect(t, tile_map_find(&tiles, overscaled_tile_id_unwrap_to(other, 1)) == nil)
	tile_map_set_tiles(&tiles, {other, moved})
	testing.expect(t, tile_map_find(&tiles, other) == nil)
	testing.expect_value(t, copied(tile_map_get(&tiles, moved)), Maybe(u32)(1))
	tile_map_set_tiles(&tiles, {moved})
	testing.expect_value(t, copied(tile_map_get(&tiles, moved)), Maybe(u32)(1))

	tile_map_clear(&tiles)
	testing.expect(t, tile_map_has_tile(&tiles, moved))
	testing.expect(t, tile_map_get(&tiles, moved) == nil)
}

// A tile that leaves the frame keeps its value, its bucket and the changes of
// it until it comes back, or is dropped.
@(test)
layer__layer_drawing__tests__offscreen_tiles_retain_values_and_changes_until_reentry :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile, other := overscaled_tile_id_with_zxy(4, 0, 4, 2, 3), overscaled_tile_id_with_zxy(4, 0, 4, 5, 3)
	east := overscaled_tile_id_unwrap_to(other, 1)
	bucket := simple_identity_make()
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {tile, other})
	testing.expect(t, show(&tiles, tile, bucket))
	testing.expect(t, set(&tiles, tile, 42))
	entry := expect_entry(t, &tiles, tile)
	tile_entry_mark_tile_built(&entry)

	testing.expect(t, tile_map_set_tiles(&tiles, {other}))
	testing.expect(t, !tile_map_has_tile(&tiles, tile))

	// What changes off screen is no change of the frame's tiles.
	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	changed_buckets_mark(&changed, bucket, {dynamic_ = true})
	testing.expect(t, !tile_map_mark_changed(&tiles, &changed))

	testing.expect(t, tile_map_set_tiles(&tiles, {tile, other}))
	testing.expect_value(t, copied(tile_map_get(&tiles, tile)), Maybe(u32)(42))
	testing.expect_value(t, bucket_of(&tiles, tile), Maybe(Simple_Identity)(bucket))
	testing.expect(t, expect_entry(t, &tiles, tile).state.tile_built)
	testing.expect_value(t, take(&tiles, tile), Maybe(Bucket_Changes)(Bucket_Changes{dynamic_ = true}))

	// Wrap jumps move the tiles off screen too.
	testing.expect(t, tile_map_set_tiles(&tiles, {other}))
	tile_map_shift_wraps(&tiles, 1)
	shifted := overscaled_tile_id_unwrap_to(tile, 1)
	testing.expect(t, tile_map_set_tiles(&tiles, {shifted, east}))
	testing.expect_value(t, copied(tile_map_get(&tiles, shifted)), Maybe(u32)(42))

	// What retires the values drops those off screen, which would be of another
	// projection or style.
	testing.expect(t, tile_map_set_tiles(&tiles, {east}))
	tile_map_retire(&tiles)
	testing.expect(t, tile_map_set_tiles(&tiles, {shifted, east}))
	testing.expect(t, tile_map_get(&tiles, shifted) == nil)
}

// The map keeps a number of tiles off screen, those that left last.
@(test)
layer__layer_drawing__tests__offscreen_cache_evicts_least_recently_departed :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids: [MAX_OFFSCREEN_TILES + 10]Overscaled_Tile_ID
	tiles := tile_map_default(int, nil)
	defer tile_map_destroy(&tiles)
	for &id, i in ids {
		id = overscaled_tile_id_with_zxy(8, 0, 8, u32(i), 0)
		tile_map_set_tiles(&tiles, {id})
		testing.expect(t, set(&tiles, id, i))
	}
	tile_map_set_tiles(&tiles, {})
	tile_map_set_tiles(&tiles, ids[:])
	for id, i in ids {
		testing.expect_value(t, copied(tile_map_get(&tiles, id)), Maybe(int)(i) if i >= 10 else nil)
	}
}

// Tiles without a value take no place off screen.
@(test)
layer__layer_drawing__tests__offscreen_cache_skips_unpopulated_built_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	populated := overscaled_tile_id_with_zxy(6, 0, 6, 0, 0)
	empty := overscaled_tile_id_with_zxy(6, 0, 6, 1, 0)
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {populated})
	testing.expect(t, set(&tiles, populated, 99))
	tile_map_set_tiles(&tiles, {})
	for i in 1 ..= MAX_OFFSCREEN_TILES + 8 {
		id := overscaled_tile_id_with_zxy(6, 0, 6, u32(i), 0)
		tile_map_set_tiles(&tiles, {id})
		entry := expect_entry(t, &tiles, id)
		tile_entry_mark_tile_built(&entry)
		tile_map_set_tiles(&tiles, {})
	}
	tile_map_set_tiles(&tiles, {populated, empty})
	testing.expect_value(t, copied(tile_map_get(&tiles, populated)), Maybe(u32)(99))
	testing.expect(t, !expect_entry(t, &tiles, empty).state.tile_built)

	// Clearing a map without tiles drops those off screen all the same.
	tile_map_set_tiles(&tiles, {})
	tile_map_clear(&tiles)
	tile_map_set_tiles(&tiles, {populated})
	testing.expect(t, tile_map_get(&tiles, populated) == nil)
}

// Dropping the tiles off screen leaves the frame's.
@(test)
layer__layer_drawing__tests__clear_offscreen_drops_cached_entries_and_keeps_active_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	active, departed := overscaled_tile_id_with_zxy(6, 0, 6, 0, 0), overscaled_tile_id_with_zxy(6, 0, 6, 1, 0)
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {active, departed})
	testing.expect(t, set(&tiles, active, 1))
	testing.expect(t, set(&tiles, departed, 2))

	tile_map_set_tiles(&tiles, {active})
	tile_map_clear_offscreen(&tiles)
	testing.expect_value(t, copied(tile_map_get(&tiles, active)), Maybe(u32)(1))
	tile_map_set_tiles(&tiles, {active, departed})
	testing.expect_value(t, copied(tile_map_get(&tiles, active)), Maybe(u32)(1))
	testing.expect(t, tile_map_get(&tiles, departed) == nil)
}

// Tiles set without retaining drop the ones that leave, and those off screen.
@(test)
layer__layer_drawing__tests__set_tiles_uncached_drops_departing_and_existing_offscreen_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	a, b := overscaled_tile_id_with_zxy(6, 0, 6, 0, 0), overscaled_tile_id_with_zxy(6, 0, 6, 1, 0)
	c_ := overscaled_tile_id_with_zxy(6, 0, 6, 2, 0)
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {a, b})
	testing.expect(t, set(&tiles, a, 1))
	testing.expect(t, set(&tiles, b, 2))
	tile_map_set_tiles(&tiles, {b})
	testing.expect_value(t, len(tiles.offscreen), 1)

	tile_map_set_tiles(&tiles, {c_}, false)
	testing.expect_value(t, len(tiles.offscreen), 0)
	testing.expect(t, set(&tiles, c_, 3))
	tile_map_set_tiles(&tiles, {a, b, c_}, false)
	testing.expect(t, tile_map_get(&tiles, a) == nil)
	testing.expect(t, tile_map_get(&tiles, b) == nil)
	testing.expect_value(t, copied(tile_map_get(&tiles, c_)), Maybe(u32)(3))
}

// Tiles off screen go by what the caller keeps.
@(test)
layer__layer_drawing__tests__retain_offscreen_prunes_evicted_tiles_and_keeps_live_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	active, kept := overscaled_tile_id_with_zxy(6, 0, 6, 0, 0), overscaled_tile_id_with_zxy(6, 0, 6, 1, 0)
	evicted := overscaled_tile_id_with_zxy(6, 0, 6, 2, 0)
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {active, kept, evicted})
	testing.expect(t, set(&tiles, active, 1))
	testing.expect(t, set(&tiles, kept, 2))
	testing.expect(t, set(&tiles, evicted, 3))

	tile_map_set_tiles(&tiles, {active})
	tile_map_retain_offscreen(
		&tiles,
		proc(tile_id: Overscaled_Tile_ID, evicted: ^Overscaled_Tile_ID) -> bool {return tile_id != evicted^},
		&evicted,
	)
	tile_map_set_tiles(&tiles, {active, kept, evicted})
	testing.expect_value(t, copied(tile_map_get(&tiles, active)), Maybe(u32)(1))
	testing.expect_value(t, copied(tile_map_get(&tiles, kept)), Maybe(u32)(2))
	testing.expect(t, tile_map_get(&tiles, evicted) == nil)
}

// An update drops the values of tiles off screen that the store lost, and looks
// for them only after it lost some.
@(test)
port__layer__layer_drawing__values_go_with_the_stores_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	kept, lost := overscaled_tile_id_with_zxy(6, 0, 6, 1, 0), overscaled_tile_id_with_zxy(6, 0, 6, 2, 0)
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {kept, lost})
	testing.expect(t, set(&tiles, kept, 1))
	testing.expect(t, set(&tiles, lost, 2))
	tile_map_set_tiles(&tiles, {})

	stored := overscaled_tile_id_data_id(kept)
	parameters := Layer_Update_Parameters {
		stored = {removals = 3, has = {call = proc(env: rawptr, id: Data_Tile_ID) -> bool {
					return id == (^Data_Tile_ID)(env)^
				}, env = &stored}},
	}
	removals := u64(3)
	layer_update_parameters_prune_offscreen(&parameters, &tiles, &removals)
	testing.expect_value(t, len(tiles.offscreen), 2)
	parameters.stored.removals = 4
	layer_update_parameters_prune_offscreen(&parameters, &tiles, &removals)
	testing.expect_value(t, removals, 4)
	testing.expect_value(t, len(tiles.offscreen), 1)
	testing.expect_value(t, tiles.offscreen[0].id, kept)
	// Without a source with tiles, they stay.
	parameters.stored = {}
	layer_update_parameters_prune_offscreen(&parameters, &tiles, &removals)
	testing.expect_value(t, len(tiles.offscreen), 1)
}

// A value that writes its number to `dropped` when it drops.
Logged :: struct {
	dropped: ^[dynamic]int, // Borrowed: valid until the test ends.
	number:  int,
}

logged_destroy :: proc(self: ^Logged) {
	append(self.dropped, self.number)
	self^ = {}
}

// The map drops each value it lets go of once, a tile's value before its
// previous one and tiles by their index, and none that it hands out.
@(test)
port__layer__layer_drawing__drops_each_value_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped := make([dynamic]int)
	defer delete(dropped)
	expect_drops :: proc(t: ^testing.T, dropped: ^[dynamic]int, expected: []int, loc := #caller_location) {
		equal := len(dropped) == len(expected)
		if equal {
			for number, i in expected {
				equal &&= dropped[i] == number
			}
		}
		testing.expectf(t, equal, "dropped %v, not %v", dropped[:], expected, loc = loc)
		clear(dropped)
	}
	ids: [3]Overscaled_Tile_ID
	for &id, x in ids {
		id = overscaled_tile_id_with_zxy(3, 0, 3, u32(x), 2)
	}
	tiles := tile_map_default(Logged, logged_destroy)
	defer tile_map_destroy(&tiles)

	// Tiles that leave, in order, each with its previous value.
	tile_map_set_tiles(&tiles, ids[:])
	for id, i in ids {
		testing.expect(t, set(&tiles, id, Logged{&dropped, i}))
	}
	tile_map_retire(&tiles)
	for id, i in ids {
		testing.expect(t, set(&tiles, id, Logged{&dropped, 10 + i}))
	}
	expect_drops(t, &dropped, {})
	tile_map_set_tiles(&tiles, {ids[1]}, false)
	expect_drops(t, &dropped, {10, 0, 12, 2})

	// Retiring drops the previous value before, unless it is taken.
	tile_map_retire(&tiles)
	expect_drops(t, &dropped, {1})
	entry := expect_entry(t, &tiles, ids[1])
	previous, ok := tile_entry_take_previous(&entry).?
	testing.expect(t, ok && previous.number == 11)
	expect_drops(t, &dropped, {})
	testing.expect(t, set(&tiles, ids[1], previous))
	tile_entry_retire(&entry)
	expect_drops(t, &dropped, {})

	// A tile that shows another bucket retires; one that shows nothing drops
	// its value and its previous one.
	tile_entry_show(&entry, Made_From{id = simple_identity_make()})
	testing.expect(t, set(&tiles, ids[1], Logged{&dropped, 20}))
	tile_entry_show(&entry, Made_From{id = simple_identity_make()})
	expect_drops(t, &dropped, {11})
	testing.expect(t, set(&tiles, ids[1], Logged{&dropped, 21}))
	tile_entry_show(&entry, nil)
	expect_drops(t, &dropped, {21, 20})

	// Dropping one tile's value, all values, all entries and the map.
	for number in ([]int{30, 32, 34, 36}) {
		testing.expect(t, set(&tiles, ids[1], Logged{&dropped, number}))
		tile_map_retire(&tiles)
		testing.expect(t, set(&tiles, ids[1], Logged{&dropped, number + 1}))
		expect_drops(t, &dropped, {})
		switch number {
		case 30:
			tile_map_destroy_value(&tiles, ids[1])
			testing.expect(t, tile_map_has_tile(&tiles, ids[1]))
		case 32:
			tile_map_clear(&tiles)
			testing.expect(t, tile_map_has_tile(&tiles, ids[1]))
		case 34:
			tile_map_clear_tiles(&tiles)
			testing.expect(t, !tile_map_has_tile(&tiles, ids[1]))
			tile_map_set_tiles(&tiles, {ids[1]})
		case:
			tile_map_destroy(&tiles)
		}
		expect_drops(t, &dropped, {number + 1, number})
	}
	tile_map_destroy(&tiles)
	expect_drops(t, &dropped, {})

	// A tile that goes off screen keeps its value without its previous one, or the
	// previous one that it has alone, and comes back with it.
	tiles = tile_map_default(Logged, logged_destroy)
	tile_map_set_tiles(&tiles, ids[:])
	for id, i in ids {
		testing.expect(t, set(&tiles, id, Logged{&dropped, 40 + i}))
	}
	tile_map_retire(&tiles)
	testing.expect(t, set(&tiles, ids[0], Logged{&dropped, 50}))
	tile_map_set_tiles(&tiles, {})
	expect_drops(t, &dropped, {40})
	tile_map_set_tiles(&tiles, ids[:2])
	expect_drops(t, &dropped, {})
	back := tile_map_get(&tiles, ids[0])
	testing.expect(t, back != nil && back.number == 50)
	testing.expect(t, tile_map_get(&tiles, ids[1]) == nil)
	entry = expect_entry(t, &tiles, ids[1])
	previous, ok = tile_entry_take_previous(&entry).?
	testing.expect(t, ok && previous.number == 41)
	logged_destroy(&previous)
	expect_drops(t, &dropped, {41})
	tile_map_destroy(&tiles)
	expect_drops(t, &dropped, {50, 42})
}

// Marks reach the tiles that show the bucket, those of one world copy only that
// copy's, and add up until they are taken.
@(test)
port__layer__layer_drawing__changes_add_up_by_bucket_and_world_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile, east := overscaled_tile_id_with_zxy(1, 0, 1, 1, 0), overscaled_tile_id_with_zxy(1, 1, 1, 1, 0)
	bucket, other_bucket := simple_identity_make(), simple_identity_make()
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {tile, east})
	testing.expect(t, show(&tiles, tile, bucket))
	testing.expect(t, show(&tiles, east, bucket))

	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	changed_buckets_mark(&changed, bucket, {})
	changed_buckets_mark_wrap(&changed, bucket, 0, {})
	testing.expect(t, changed_buckets_is_empty(&changed))
	testing.expect(t, !changed_buckets_contains_for(&changed, bucket, 0))
	changed_buckets_mark_wrap(&changed, other_bucket, 0, BUCKET_CHANGES_ALL)
	testing.expect(t, !tile_map_mark_changed(&tiles, &changed))

	changed_buckets_mark_wrap(&changed, bucket, 1, {opacity = true})
	changed_buckets_mark_wrap(&changed, bucket, 1, {sort = true})
	testing.expect(t, !changed_buckets_is_empty(&changed))
	testing.expect(t, changed_buckets_contains_for(&changed, bucket, 1))
	testing.expect(t, !changed_buckets_contains_for(&changed, bucket, 0))
	testing.expect(t, tile_map_mark_changed(&tiles, &changed))
	entry := expect_entry(t, &tiles, tile)
	testing.expect(t, !tile_entry_has_changes(&entry))
	entry = expect_entry(t, &tiles, east)
	testing.expect(t, tile_entry_has_changes(&entry))
	entry = expect_entry(t, &tiles, tile)

	changed_buckets_mark(&changed, bucket, {dynamic_ = true})
	testing.expect(t, changed_buckets_contains_for(&changed, bucket, 0))
	testing.expect(t, tile_map_mark_changed(&tiles, &changed))
	testing.expect_value(t, take(&tiles, tile), Maybe(Bucket_Changes)(Bucket_Changes{dynamic_ = true}))
	testing.expect_value(
		t,
		take(&tiles, east),
		Maybe(Bucket_Changes)(Bucket_Changes{opacity = true, dynamic_ = true, sort = true}),
	)
	testing.expect_value(t, BUCKET_CHANGES_ALL, Bucket_Changes{true, true, true, true})

	// `tile_map_take_changes` takes the changes with or without a value.
	testing.expect(t, tile_map_mark_changed(&tiles, &changed))
	_, _, held := tile_map_take_changes(&tiles, tile)
	testing.expect(t, !held)
	testing.expect_value(t, take(&tiles, tile), Maybe(Bucket_Changes)(Bucket_Changes{}))
	testing.expect(t, set(&tiles, east, 7))
	changes, value, ok := tile_map_take_changes(&tiles, east)
	testing.expect(t, ok && value^ == 7)
	testing.expect_value(t, changes, Bucket_Changes{opacity = true, dynamic_ = true, sort = true})
	testing.expect_value(t, take(&tiles, east), Maybe(Bucket_Changes)(Bucket_Changes{}))

	// A tile that shows nothing has no changes, then or when it shows the
	// bucket again.
	testing.expect(t, tile_map_mark_changed(&tiles, &changed))
	tile_entry_show(&entry, nil)
	testing.expect(t, !tile_entry_has_changes(&entry))
}

// `tile_entry_show` says whether what the tile shows changed. The layer is
// asked for the tile's value again after a change, a retirement and a reset.
@(test)
port__layer__layer_drawing__showing_and_retiring_ask_for_the_value_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := overscaled_tile_id_with_zxy(1, 0, 1, 1, 0)
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {tile})
	entry := expect_entry(t, &tiles, tile)
	made_from := Made_From {
		id = simple_identity_make(),
	}
	testing.expect(t, !tile_entry_show(&entry, nil))
	testing.expect(t, !entry.state.tile_built)

	tile_entry_mark_tile_built(&entry)
	testing.expect(t, tile_entry_show(&entry, made_from))
	testing.expect(t, !entry.state.tile_built)
	tile_entry_mark_tile_built(&entry)
	testing.expect(t, !tile_entry_show(&entry, made_from))
	testing.expect(t, entry.state.tile_built)
	testing.expect(t, tile_entry_show(&entry, nil))
	testing.expect(t, !entry.state.tile_built)
	testing.expect(t, entry.state.made_from == nil)
	// A value that was made from nothing is a change too.
	testing.expect(t, set(&tiles, tile, 1))
	testing.expect(t, tile_entry_show(&entry, nil))

	tile_entry_mark_tile_built(&entry)
	tile_entry_retire(&entry)
	testing.expect(t, !entry.state.tile_built)
	tile_entry_mark_tile_built(&entry)
	tile_map_reset_built(&tiles)
	testing.expect(t, !entry.state.tile_built)
	tile_entry_mark_tile_built(&entry)
	tile_map_clear(&tiles)
	testing.expect(t, !entry.state.tile_built)
	tile_entry_mark_tile_built(&entry)
	tile_map_retire(&tiles)
	testing.expect(t, !entry.state.tile_built)
}

// `tile_map_set_tiles` says whether the tiles changed, whatever their order and
// however often one is named, and the entries are in id order.
@(test)
port__layer__layer_drawing__entries_are_the_frames_tiles_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids: [3]Overscaled_Tile_ID
	for &id, x in ids {
		id = overscaled_tile_id_with_zxy(3, 0, 3, u32(x), 2)
	}
	tiles := tile_map_default(u32, nil)
	defer tile_map_destroy(&tiles)
	testing.expect(t, tile_map_is_empty(&tiles))
	testing.expect(t, !tile_map_set_tiles(&tiles, {}))
	testing.expect(t, tile_map_set_tiles(&tiles, {ids[2], ids[0], ids[1], ids[0]}))
	testing.expect(t, !tile_map_is_empty(&tiles))
	testing.expect(t, !tile_map_set_tiles(&tiles, {ids[1], ids[1], ids[2], ids[0]}))
	count := 0
	it := tile_map_entries(&tiles)
	for id, entry in tile_map_entries_next(&it) {
		testing.expect_value(t, id, ids[count])
		entry.value^ = u32(count)
		count += 1
	}
	testing.expect_value(t, count, 3)
	for id, i in ids {
		testing.expect_value(t, copied(tile_map_get(&tiles, id)), Maybe(u32)(u32(i)))
	}
	testing.expect(t, tile_map_set_tiles(&tiles, {}))
	testing.expect(t, tile_map_is_empty(&tiles))
}

// A map of pointers tells a tile without a value from one with one: the
// compiler takes `&x.(T)` of a nil `Maybe` of a pointer for a value.
@(test)
port__layer__layer_drawing__a_map_of_pointers_has_tiles_without_a_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := overscaled_tile_id_with_zxy(1, 0, 1, 1, 0)
	drops := 0
	tiles := tile_map_default(^int, proc(value: ^^int) {value^^ += 1})
	defer tile_map_destroy(&tiles)
	tile_map_set_tiles(&tiles, {tile})
	testing.expect(t, tile_map_get(&tiles, tile) == nil)
	testing.expect(t, tile_map_find(&tiles, tile) == nil)
	_, _, ok := tile_map_take_changes(&tiles, tile)
	testing.expect(t, !ok)
	entry := expect_entry(t, &tiles, tile)
	tile_entry_retire(&entry)
	tile_map_retire(&tiles)
	tile_entry_show(&entry, nil)
	tile_map_clear(&tiles)

	entry.value^ = &drops
	testing.expect(t, copied(tile_map_get(&tiles, tile)) == &drops)
	tile_map_retire(&tiles)
	testing.expect_value(t, drops, 0)
	entry.value^ = &drops
	tile_entry_retire(&entry)
	testing.expect_value(t, drops, 1)
	tile_map_clear_tiles(&tiles)
	testing.expect_value(t, drops, 2)
}
