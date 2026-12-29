#+test
#+private file
package mln_engine

// These pin what the cache's users read of it, its order, and that it drops
// each key and value it lets go of once. The last test is of map_mode.odin.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// What a test's cache dropped, in order, as "key a" and "value 1".
Drops :: [dynamic]string

// A key that owns its name and logs its drop.
Key :: struct {
	name:  string, // Owned.
	drops: ^Drops, // Borrowed: valid until the test ends.
}

// A value that owns its number and logs its drop.
Value :: struct {
	number: ^int, // Owned.
	drops:  ^Drops, // Borrowed: valid until the test ends.
}

key_destroy :: proc(key: ^Key) {
	append(key.drops, fmt.tprintf("key %s", key.name))
	delete(key.name)
	key^ = {}
}

destroy_value :: proc(value: ^Value) {
	append(value.drops, fmt.tprintf("value %d", value.number^))
	free(value.number)
	value^ = {}
}

insert :: proc(lru: ^Lru(Key, Value), drops: ^Drops, name: string, number: int, weight: u64) -> bool {
	return lru_try_insert(lru, Key{strings.clone(name), drops}, Value{new_clone(number), drops}, weight)
}

// The number under `name`, which this marks most recently used; -1 for none.
get :: proc(lru: ^Lru(Key, Value), drops: ^Drops, name: string) -> int {
	value := lru_get(lru, Key{name, drops})
	return -1 if value == nil else value.number^
}

expect_drops :: proc(t: ^testing.T, drops: ^Drops, want: []string, loc := #caller_location) {
	testing.expectf(t, slice.equal(drops[:], want), "dropped %v, not %v", drops[:], want, loc = loc)
	clear(drops)
}

@(test)
port__lru__get_marks_the_entry_most_recently_used :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_capacity(Key, Value, 2, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, insert(&lru, &drops, "a", 1, 0))
	testing.expect(t, insert(&lru, &drops, "b", 2, 0))
	testing.expect_value(t, get(&lru, &drops, "a"), 1)
	testing.expect(t, insert(&lru, &drops, "c", 3, 0))
	expect_drops(t, &drops, {"key b", "value 2"})
	testing.expect_value(t, get(&lru, &drops, "b"), -1)
	testing.expect_value(t, get(&lru, &drops, "a"), 1)
	testing.expect_value(t, get(&lru, &drops, "c"), 3)
	expect_drops(t, &drops, {})
}

@(test)
port__lru__evicts_least_recently_used_entries_until_the_weight_fits :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_limits(Key, Value, 10, 8, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, insert(&lru, &drops, "a", 1, 4))
	testing.expect(t, insert(&lru, &drops, "b", 2, 4))
	testing.expect(t, insert(&lru, &drops, "c", 3, 2))
	expect_drops(t, &drops, {})
	testing.expect(t, insert(&lru, &drops, "d", 4, 7))
	expect_drops(t, &drops, {"key a", "value 1", "key b", "value 2"})
	testing.expect_value(t, get(&lru, &drops, "c"), 3)
	testing.expect_value(t, get(&lru, &drops, "d"), 4)
}

@(test)
port__lru__evicts_by_count_within_the_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_limits(Key, Value, 100, 1, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, insert(&lru, &drops, "a", 1, 1))
	testing.expect(t, insert(&lru, &drops, "b", 2, 1))
	expect_drops(t, &drops, {"key a", "value 1"})
	testing.expect_value(t, get(&lru, &drops, "a"), -1)
	testing.expect_value(t, get(&lru, &drops, "b"), 2)
}

@(test)
port__lru__an_entry_heavier_than_the_budget_removes_the_prior_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_limits(Key, Value, 4, 8, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, insert(&lru, &drops, "a", 1, 1))
	testing.expect(t, insert(&lru, &drops, "b", 2, 1))
	testing.expect(t, !insert(&lru, &drops, "a", 3, 5))
	// The prior entry, then the refused value and key.
	expect_drops(t, &drops, {"key a", "value 1", "value 3", "key a"})
	testing.expect_value(t, get(&lru, &drops, "a"), -1)
	testing.expect_value(t, get(&lru, &drops, "b"), 2)
	// An entry of the whole budget fits, once the others are gone.
	testing.expect(t, insert(&lru, &drops, "c", 4, 4))
	expect_drops(t, &drops, {"key b", "value 2"})
	testing.expect_value(t, get(&lru, &drops, "c"), 4)
}

@(test)
port__lru__a_cache_of_no_entries_rejects_every_entry :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_capacity(Key, Value, 0, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, !insert(&lru, &drops, "a", 1, 0))
	expect_drops(t, &drops, {"value 1", "key a"})
	testing.expect_value(t, get(&lru, &drops, "a"), -1)
}

@(test)
port__lru__replacing_an_entry_weighs_it_again_and_marks_it_most_recently_used :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_limits(Key, Value, 10, 8, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, insert(&lru, &drops, "a", 1, 6))
	testing.expect(t, insert(&lru, &drops, "b", 2, 2))
	testing.expect(t, insert(&lru, &drops, "a", 3, 3))
	expect_drops(t, &drops, {"key a", "value 1"})
	// 5 of 10 are used, so 5 more fit.
	testing.expect(t, insert(&lru, &drops, "c", 4, 5))
	expect_drops(t, &drops, {})
	testing.expect(t, insert(&lru, &drops, "d", 5, 1))
	expect_drops(t, &drops, {"key b", "value 2"})
	testing.expect_value(t, get(&lru, &drops, "a"), 3)
}

@(test)
port__lru__remove_hands_the_value_to_the_caller :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_limits(Key, Value, 10, 8, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, insert(&lru, &drops, "a", 1, 3))
	testing.expect(t, insert(&lru, &drops, "b", 2, 4))
	testing.expect(t, insert(&lru, &drops, "c", 3, 3))
	value, ok := lru_remove(&lru, Key{"b", &drops})
	expect_drops(t, &drops, {"key b"})
	if testing.expect(t, ok) {
		testing.expect_value(t, value.number^, 2)
		free(value.number)
	}
	testing.expect_value(t, get(&lru, &drops, "b"), -1)
	_, again := lru_remove(&lru, Key{"b", &drops})
	testing.expect(t, !again)
	// The removed entry's weight is free again.
	testing.expect(t, insert(&lru, &drops, "d", 4, 4))
	expect_drops(t, &drops, {})
	testing.expect_value(t, get(&lru, &drops, "a"), 1)
	testing.expect_value(t, get(&lru, &drops, "c"), 3)
	testing.expect_value(t, get(&lru, &drops, "d"), 4)
	expect_drops(t, &drops, {})
}

@(test)
port__lru__destroy_drops_every_entry_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_capacity(Key, Value, 8, key_destroy, destroy_value)
	testing.expect(t, insert(&lru, &drops, "a", 1, 0))
	testing.expect(t, insert(&lru, &drops, "b", 2, 0))
	testing.expect(t, insert(&lru, &drops, "c", 3, 0))
	testing.expect_value(t, get(&lru, &drops, "a"), 1)
	lru_destroy(&lru)
	// The most recently used entry goes first.
	expect_drops(t, &drops, {"key a", "value 1", "key c", "value 3", "key b", "value 2"})
	lru_destroy(&lru)
	expect_drops(t, &drops, {})
}

// The hooks take no allocator: they free from the cache's, whatever
// `context.allocator` the thread that changes or destroys the cache has.
@(test)
port__lru__the_drops_run_with_the_caches_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	allocator := context.allocator
	destroy :: proc(text: ^string) {
		delete(text^)
	}
	put :: proc(lru: ^Lru(string, string), name: string, weight: u64) -> bool {
		return lru_try_insert(lru, strings.clone(name, lru.allocator), strings.clone(name, lru.allocator), weight)
	}
	lru := lru_with_limits(string, string, 10, 2, destroy, destroy, allocator)
	budgeted := lru_with_budget(string, string, 10, destroy, destroy, allocator)

	context.allocator = runtime.panic_allocator()
	testing.expect(t, put(&lru, "a", 1))
	testing.expect(t, put(&lru, "a", 1)) // Drops the second key and the first value.
	testing.expect(t, put(&lru, "b", 1))
	testing.expect(t, put(&lru, "c", 1)) // Evicts "a".
	testing.expect(t, !put(&lru, "b", 11)) // Drops the prior entry and the rejected one.
	testing.expect(t, put(&lru, "d", 1))
	value, ok := lru_remove(&lru, "d")
	testing.expect(t, ok && value == "d")
	delete(value, allocator)
	lru_destroy(&lru)

	testing.expect(t, put(&budgeted, "a", 6))
	testing.expect(t, put(&budgeted, "b", 4))
	lru_set_budget(&budgeted, 5)
	lru_clear(&budgeted)
	testing.expect(t, put(&budgeted, "c", 1))
	lru_destroy(&budgeted)
}

@(test)
port__lru__weights_past_the_maximum_saturate :: proc(t: ^testing.T) {
	testkit.begin(t)
	lru := lru_with_capacity(int, int, 8, nil, nil)
	defer lru_destroy(&lru)
	testing.expect(t, lru_try_insert(&lru, 1, 10, max(u64)))
	testing.expect(t, lru_try_insert(&lru, 2, 20, 5))
	testing.expect(t, lru_get(&lru, 1) != nil)
	testing.expect(t, lru_get(&lru, 2) != nil)
	value, ok := lru_remove(&lru, 1)
	testing.expect(t, ok)
	testing.expect_value(t, value, 10)
	// Nothing is left of the weight to take entry 2's from.
	value, ok = lru_remove(&lru, 2)
	testing.expect(t, ok)
	testing.expect_value(t, value, 20)
	testing.expect(t, lru_try_insert(&lru, 3, 30, 1))
	testing.expect(t, lru_get(&lru, 3) != nil)
}

// Hits, replacements, removals and evictions in every order, against a list
// kept in order of use.
@(test)
port__lru__matches_a_list_kept_in_order_of_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	Entry :: struct {
		key, value: int,
		weight:     u64,
	}
	index_of :: proc(list: []Entry, key: int) -> int {
		for entry, i in list {
			if entry.key == key {
				return i
			}
		}
		return -1
	}
	MAX_ENTRIES :: 6
	BUDGET :: 40
	lru := lru_with_limits(int, int, BUDGET, MAX_ENTRIES, nil, nil)
	defer lru_destroy(&lru)
	list := make([dynamic]Entry, context.temp_allocator)
	x := u64(0x9e3779b97f4a7c15)
	for step in 0 ..< 4000 {
		x ~= x << 13
		x ~= x >> 7
		x ~= x << 17
		key := int(x % 12)
		weight := (x >> 8) % 45
		at := index_of(list[:], key)
		switch (x >> 16) % 4 {
		case 0:
			got := lru_get(&lru, key)
			if !testing.expect_value(t, got != nil, at >= 0) {
				return
			}
			if at >= 0 {
				entry := list[at]
				ordered_remove(&list, at)
				append(&list, entry)
				testing.expect_value(t, got^, entry.value)
			}
		case 1:
			got, ok := lru_remove(&lru, key)
			if !testing.expect_value(t, ok, at >= 0) {
				return
			}
			if at >= 0 {
				testing.expect_value(t, got, list[at].value)
				ordered_remove(&list, at)
			}
		case:
			if at >= 0 {
				ordered_remove(&list, at)
			}
			testing.expect_value(t, lru_try_insert(&lru, key, step, weight), weight <= BUDGET)
			if weight <= BUDGET {
				append(&list, Entry{key, step, weight})
				total: u64
				for entry in list {
					total += entry.weight
				}
				for total > BUDGET || len(list) > MAX_ENTRIES {
					total -= list[0].weight
					ordered_remove(&list, 0)
				}
			}
		}
	}
	for entry in list {
		got := lru_get(&lru, entry.key)
		if testing.expect(t, got != nil) {
			testing.expect_value(t, got^, entry.value)
		}
	}
	for key in 0 ..< 12 {
		testing.expect_value(t, lru_get(&lru, key) != nil, index_of(list[:], key) >= 0)
	}
}

@(test)
port__lru__a_smaller_budget_evicts_the_oldest_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_budget(Key, Value, 10, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect_value(t, lru.budget, 10)
	testing.expect(t, insert(&lru, &drops, "a", 1, 4))
	testing.expect(t, insert(&lru, &drops, "b", 2, 3))
	testing.expect(t, insert(&lru, &drops, "c", 3, 3))
	// `lru_get` marks its entry most recently used too.
	value := lru_get(&lru, Key{"a", &drops})
	if testing.expect(t, value != nil) {
		value.number^ += 10
	}
	testing.expect(t, lru_get(&lru, Key{"d", &drops}) == nil)
	lru_set_budget(&lru, 7)
	testing.expect_value(t, lru.budget, 7)
	expect_drops(t, &drops, {"key b", "value 2"})
	testing.expect_value(t, get(&lru, &drops, "c"), 3)
	testing.expect_value(t, get(&lru, &drops, "a"), 11)
}

@(test)
port__lru__a_budget_of_zero_drops_weightless_entries_too :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_budget(Key, Value, 10, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, insert(&lru, &drops, "a", 1, 0))
	testing.expect(t, insert(&lru, &drops, "b", 2, 1))
	lru_set_budget(&lru, 0)
	expect_drops(t, &drops, {"key b", "value 2", "key a", "value 1"})
	testing.expect_value(t, get(&lru, &drops, "a"), -1)
	testing.expect(t, !insert(&lru, &drops, "c", 3, 1))
	expect_drops(t, &drops, {"value 3", "key c"})
}

@(test)
port__lru__values_mut_visits_every_value_without_changing_recency :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_limits(Key, Value, 100, 3, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, insert(&lru, &drops, "a", 1, 0))
	testing.expect(t, insert(&lru, &drops, "b", 2, 0))
	testing.expect(t, insert(&lru, &drops, "c", 3, 0))
	testing.expect_value(t, get(&lru, &drops, "a"), 1)
	visited := make([dynamic]int, context.temp_allocator)
	it := lru_values(&lru)
	for value in lru_values_next(&it) {
		append(&visited, value.number^)
		value.number^ += 10
	}
	testing.expect(t, slice.equal(visited[:], []int{2, 3, 1}))
	testing.expect(t, insert(&lru, &drops, "d", 4, 0))
	expect_drops(t, &drops, {"key b", "value 12"})
	testing.expect_value(t, get(&lru, &drops, "c"), 13)
	testing.expect_value(t, get(&lru, &drops, "a"), 11)
	empty := lru_with_budget(int, int, 1, nil, nil)
	defer lru_destroy(&empty)
	none := lru_values(&empty)
	_, any_value := lru_values_next(&none)
	testing.expect(t, !any_value)
}

@(test)
port__lru__a_cleared_cache_takes_a_full_budget_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := make(Drops, context.temp_allocator)
	lru := lru_with_budget(Key, Value, 10, key_destroy, destroy_value)
	defer lru_destroy(&lru)
	testing.expect(t, insert(&lru, &drops, "a", 1, 5))
	testing.expect(t, insert(&lru, &drops, "b", 2, 5))
	lru_clear(&lru)
	expect_drops(t, &drops, {"key b", "value 2", "key a", "value 1"})
	testing.expect_value(t, get(&lru, &drops, "a"), -1)
	testing.expect(t, insert(&lru, &drops, "c", 3, 5))
	testing.expect(t, insert(&lru, &drops, "d", 4, 5))
	expect_drops(t, &drops, {})
	testing.expect_value(t, get(&lru, &drops, "c"), 3)
	testing.expect_value(t, get(&lru, &drops, "d"), 4)
}

@(test)
port__map_mode__a_request_fits_its_mode :: proc(t: ^testing.T) {
	testkit.begin(t)
	refused :: proc(t: ^testing.T, err: mln_style.Error, message: string, loc := #caller_location) {
		if testing.expect(t, err != nil, loc = loc) {
			testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_State, loc)
			testing.expect_value(t, err.message, message, loc)
		}
	}
	testing.expect_value(t, Map_Mode{}, Map_Mode.Continuous)
	testing.expect(t, map_mode_check_repaint(.Continuous) == nil)
	refused(t, map_mode_check_still_image(.Continuous), "the map is not in static or tile mode")
	for mode in ([]Map_Mode{.Static, .Tile}) {
		testing.expect(t, map_mode_check_still_image(mode) == nil)
		refused(t, map_mode_check_repaint(mode), "map is not in continuous mode")
	}
}
