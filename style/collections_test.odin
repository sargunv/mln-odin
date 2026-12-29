#+test
#+private file
package mln_style

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// A small deterministic generator, so the tests need no dependency.
// Returns memory from `context.allocator`.
keys :: proc(n: int, seed: u64) -> []u32 {
	x := seed
	out := make([dynamic]u32, 0, n)
	for _ in 0 ..< n {
		x ~= x << 13
		x ~= x >> 7
		x ~= x << 17
		append(&out, u32(x % 64))
	}
	return out[:]
}

// The entries of `m` in key order, which the tests compare a sorted map's with,
// in temp memory.
btree_map_entries :: proc(m: map[u32]int) -> (ks: [dynamic]u32, vs: [dynamic]int) {
	ks = make([dynamic]u32, 0, len(m), context.temp_allocator)
	for k in m {
		append(&ks, k)
	}
	slice.sort(ks[:])
	vs = make([dynamic]int, 0, len(m), context.temp_allocator)
	for k in ks {
		append(&vs, m[k])
	}
	return
}

btree_set_items :: proc(s: map[u32]struct{}) -> []u32 {
	items := make([dynamic]u32, 0, len(s), context.temp_allocator)
	for k in s {
		append(&items, k)
	}
	slice.sort(items[:])
	return items[:]
}

destroy_string :: proc(s: ^string) {
	delete(s^)
}

@(test)
collections__tests__map_matches_btree_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	for seed in u64(1) ..< 20 {
		sorted_map := sorted_map_make(u32, int, nil, nil)
		defer sorted_map_destroy(&sorted_map)
		btree_map := make(map[u32]int)
		defer delete(btree_map)
		ks := keys(200, seed)
		defer delete(ks, context.allocator)
		for k, i in ks {
			switch i % 5 {
			case 0 ..= 2:
				old, replaced := sorted_map_insert(&sorted_map, k, i)
				btree_old, btree_replaced := btree_map[k]
				btree_map[k] = i
				testing.expect_value(t, replaced, btree_replaced)
				testing.expect_value(t, old, btree_old)
			case 3:
				removed, ok := sorted_map_remove(&sorted_map, k)
				btree_removed, btree_ok := btree_map[k]
				delete_key(&btree_map, k)
				testing.expect_value(t, ok, btree_ok)
				testing.expect_value(t, removed, btree_removed)
			case:
				entry_or_insert(sorted_map_entry(&sorted_map, k), 0)^ += i
				btree_map[k] = (btree_map[k] or_else 0) + i
			}
			got, got_ok := sorted_map_get(&sorted_map, k)
			want, want_ok := btree_map[k]
			testing.expect_value(t, got_ok, want_ok)
			if got_ok && want_ok {
				testing.expect_value(t, got^, want)
			}
		}
		{
			want_keys, want_values := btree_map_entries(btree_map)
			testing.expect(t, slice.equal(sorted_map_keys(&sorted_map), want_keys[:]))
			testing.expect(t, slice.equal(sorted_map_values(&sorted_map), want_values[:]))
		}
		sorted_map_retain(&sorted_map, proc(k: u32, v: ^int) -> bool {return (k + u32(v^)) % 3 != 0})
		{
			dropped := make([dynamic]u32, context.temp_allocator)
			for k, v in btree_map {
				if (k + u32(v)) % 3 == 0 {
					append(&dropped, k)
				}
			}
			for k in dropped {
				delete_key(&btree_map, k)
			}
		}
		more := keys(30, seed + 100)
		defer delete(more, context.allocator)
		sevens := make([dynamic]int, len(more))
		defer delete(sevens)
		slice.fill(sevens[:], 7)
		sorted_map_extend(&sorted_map, more, sevens[:])
		for k in more {
			btree_map[k] = 7
		}
		into := sorted_map_into_entries(sorted_map)
		sorted_map = {}
		defer delete(into.keys)
		defer delete(into.values)
		want_keys, want_values := btree_map_entries(btree_map)
		testing.expect(t, slice.equal(into.keys[:], want_keys[:]))
		testing.expect(t, slice.equal(into.values[:], want_values[:]))
	}
}

@(test)
collections__tests__set_matches_btree_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	for seed in u64(1) ..< 20 {
		sorted_set := sorted_set_make(u32, nil)
		defer sorted_set_destroy(&sorted_set)
		btree_set := make(map[u32]struct{})
		defer delete(btree_set)
		ks := keys(200, seed)
		defer delete(ks, context.allocator)
		for k, i in ks {
			if i % 3 == 2 {
				removed := sorted_set_remove(&sorted_set, k)
				btree_removed := k in btree_set
				delete_key(&btree_set, k)
				testing.expect_value(t, removed, btree_removed)
			} else {
				inserted := sorted_set_insert(&sorted_set, k)
				btree_inserted := k not_in btree_set
				btree_set[k] = {}
				testing.expect_value(t, inserted, btree_inserted)
			}
			testing.expect_value(t, sorted_set_contains(&sorted_set, k), k in btree_set)
		}
		items := sorted_set.items
		sorted_set = {}
		defer delete(items)
		testing.expect(t, slice.equal(items[:], btree_set_items(btree_set)))
	}
}

@(test)
collections__tests__get_or_insert_with_inserts_only_a_missing_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := sorted_map_from_slices([]string{strings.clone("b")}, []u32{2}, destroy_string, nil)
	defer sorted_map_destroy(&m)
	sorted_map_get_or_insert_with(&m, "b", proc() -> u32 {panic("internal error: entered unreachable code")})^ += 1
	sorted_map_get_or_insert_with(&m, "a", proc() -> u32 {return 10})^ += 1
	testing.expect(t, slice.equal(sorted_map_keys(&m), []string{"a", "b"}))
	testing.expect(t, slice.equal(sorted_map_values(&m), []u32{11, 3}))
}

@(test)
collections__tests__index_finds_the_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := sorted_map_from_slices([]string{strings.clone("a"), strings.clone("b")}, []u32{1, 2}, destroy_string, nil)
	defer sorted_map_destroy(&m)
	a, a_found := sorted_map_index(&m, "a")
	testing.expect(t, a_found && a^ == 1)
	b, b_found := sorted_map_index(&m, "b")
	testing.expect(t, b_found && b^ == 2)
}

// An index of a missing key says so.
@(test)
port__collections__tests__index_panics_on_a_missing_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := sorted_map_from_slices([]string{strings.clone("a")}, []u32{1}, destroy_string, nil)
	defer sorted_map_destroy(&m)
	value, found := sorted_map_index(&m, "c")
	testing.expect(t, !found && value == nil)
}

@(test)
collections__tests__insert_keeps_the_first_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Of keys that compare equal but differ, the map keeps the first.
	K :: struct {
		rank:  u32,
		label: string,
	}
	// By `rank` only.
	k_cmp :: proc(a, b: K) -> slice.Ordering {
		return slice.cmp(a.rank, b.rank)
	}
	m := sorted_map_make(K, int, nil, nil, k_cmp)
	defer sorted_map_destroy(&m)
	sorted_map_insert(&m, K{1, "first"}, 1)
	old, replaced := sorted_map_insert(&m, K{1, "second"}, 2)
	testing.expect(t, replaced && old == 1)
	it := sorted_map_iter(&m)
	k, v, ok := sorted_map_iter_next(&it)
	testing.expect(t, ok && k.label == "first" && v^ == 2)
	set := sorted_set_make(K, nil, k_cmp)
	defer sorted_set_destroy(&set)
	testing.expect(t, sorted_set_insert(&set, K{1, "first"}))
	testing.expect(t, !sorted_set_insert(&set, K{1, "second"}))
	items := sorted_set_iter(&set)
	testing.expect(t, len(items) > 0 && items[0].label == "first")
}

strings_of :: proc(texts: ..string) -> []string {
	out := make([dynamic]string, 0, len(texts))
	for text in texts {
		append(&out, strings.clone(text))
	}
	return out[:]
}

// Every key and value is freed exactly once, from the map's allocator, on each
// path that destroys one (the runner fails on a leak or a bad free).
@(test)
port__collections__a_map_drops_what_it_owns_on_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	keys := strings_of("a", "b", "c", "d", "a")
	defer delete(keys, context.allocator)
	values := strings_of("1", "2", "3", "4", "5")
	defer delete(values, context.allocator)
	// The second "a" destroys its key and the value it replaces.
	m := sorted_map_from_slices(keys, values, destroy_string, destroy_string)
	testing.expect(t, slice.equal(sorted_map_keys(&m), []string{"a", "b", "c", "d"}))
	testing.expect(t, slice.equal(sorted_map_values(&m), []string{"5", "2", "3", "4"}))

	// An insert over an entry destroys the new key and hands back the old value.
	old, replaced := sorted_map_insert(&m, strings.clone("b"), strings.clone("6"))
	testing.expect(t, replaced && old == "2")
	delete(old)

	// An occupied entry destroys its key, and `entry_or_insert` the unused value.
	entry := entry_or_insert(sorted_map_entry(&m, strings.clone("b")), strings.clone("7"))
	testing.expect_value(t, entry^, "6")
	entry = entry_or_insert(sorted_map_entry(&m, strings.clone("e")), strings.clone("8"))
	testing.expect_value(t, entry^, "8")

	removed, ok := sorted_map_remove(&m, "b")
	testing.expect(t, ok && removed == "6")
	delete(removed)
	_, ok = sorted_map_remove(&m, "b")
	testing.expect(t, !ok)

	sorted_map_retain(&m, proc(key: string, value: ^string) -> bool {return key != "c"})
	testing.expect(t, slice.equal(sorted_map_keys(&m), []string{"a", "d", "e"}))
	testing.expect(t, slice.equal(sorted_map_values(&m), []string{"5", "4", "8"}))

	clone_string :: proc(s: ^string, allocator: runtime.Allocator) -> string {
		return strings.clone(s^, allocator)
	}
	copy_ := sorted_map_clone(&m, clone_string, clone_string)
	testing.expect(t, sorted_map_equal(&m, &copy_))
	sorted_map_clear(&copy_)
	testing.expect(t, sorted_map_is_empty(&copy_) && !sorted_map_equal(&m, &copy_))
	sorted_map_get_or_insert_with(&copy_, "z", proc() -> string {return strings.clone("9")})
	testing.expect_value(t, sorted_map_len(&copy_), 1)
	sorted_map_destroy(&copy_)
	sorted_map_destroy(&copy_)

	// The items are freed from the map's allocator, not from the caller's.
	context.allocator = runtime.panic_allocator()
	sorted_map_destroy(&m)
}

@(test)
port__collections__a_set_drops_what_it_owns_on_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	items := strings_of("b", "a", "b")
	defer delete(items, context.allocator)
	s := sorted_set_from_slice(items, destroy_string)
	testing.expect(t, slice.equal(sorted_set_iter(&s), []string{"a", "b"}))
	testing.expect(t, !sorted_set_insert(&s, strings.clone("a")))
	testing.expect(t, sorted_set_insert(&s, strings.clone("c")))
	testing.expect(t, sorted_set_remove(&s, "b"))
	testing.expect(t, !sorted_set_remove(&s, "b"))
	taken, ok := sorted_set_take(&s, "c")
	testing.expect(t, ok && taken == "c")
	delete(taken)

	other := sorted_set_clone(&s, proc(item: ^string, allocator: runtime.Allocator) -> string {
		return strings.clone(item^, allocator)
	})
	testing.expect(t, sorted_set_equal(&s, &other))
	testing.expect_value(t, sorted_set_cmp(&s, &other), slice.Ordering.Equal)
	sorted_set_insert(&other, strings.clone("b"))
	testing.expect(t, !sorted_set_equal(&s, &other))
	testing.expect_value(t, sorted_set_cmp(&s, &other), slice.Ordering.Less)
	testing.expect_value(t, sorted_set_cmp(&other, &s), slice.Ordering.Greater)
	sorted_set_clear(&other)
	testing.expect(t, sorted_set_is_empty(&other))
	sorted_set_destroy(&other)

	context.allocator = runtime.panic_allocator()
	sorted_set_destroy(&s)
}

@(test)
port__collections__lookups_by_index_and_in_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := sorted_map_from_slices([]u32{4, 2, 6}, []int{40, 20, 60}, nil, nil)
	defer sorted_map_destroy(&m)
	index, ok := sorted_map_index_of(&m, 4)
	testing.expect(t, ok && index == 1)
	_, ok = sorted_map_index_of(&m, 5)
	testing.expect(t, !ok)
	key, value, found := sorted_map_get_index(&m, 2)
	testing.expect(t, found && key == 6 && value^ == 60)
	_, _, found = sorted_map_get_index(&m, 3)
	testing.expect(t, !found)
	it := sorted_map_iter(&m)
	for k, v in sorted_map_iter_next(&it) {
		v^ += int(k)
	}
	testing.expect(t, slice.equal(sorted_map_values(&m), []int{22, 44, 66}))
	for &k in sorted_map_keys(&m) {
		k *= 10
	}
	testing.expect(t, slice.equal(sorted_map_keys(&m), []u32{20, 40, 60}))
	entry := sorted_map_entry(&m, 40)
	occupied, is_occupied := entry.(Occupied_Entry(u32, int))
	testing.expect(t, is_occupied)
	testing.expect_value(t, occupied_entry_insert(&occupied, 7), 44)
	testing.expect_value(t, entry_or_default(sorted_map_entry(&m, 41))^, 0)
	testing.expect(t, slice.equal(sorted_map_values(&m), []int{22, 7, 0, 66}))
}

// The hashes of the oracle, for the same items.
@(test)
port__collections__hash_and_debug_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	hash_string :: proc(s: ^string, h: ^support.Hasher) {
		support.hasher_write_string(h, s^)
	}
	m := sorted_map_from_slices([]string{"b", "a"}, []u32{2, 1}, nil, nil)
	defer sorted_map_destroy(&m)
	h := support.hasher_make()
	sorted_map_hash(&m, &h, hash_string, proc(v: ^u32, h: ^support.Hasher) {support.hasher_write_u32(h, v^)})
	testing.expect_value(t, support.hasher_finish(&h), 0x4d643d014d3d60f1)
	s := sorted_set_from_slice([]string{"b", "a"}, nil)
	defer sorted_set_destroy(&s)
	h = support.hasher_make()
	sorted_set_hash(&s, &h, hash_string)
	testing.expect_value(t, support.hasher_finish(&h), 0x12fd23afeb13a092)

	b := strings.builder_make(context.temp_allocator)
	floats := sorted_map_from_slices([]string{"a\"b", "c"}, []f64{1.0, 2.5}, nil, nil)
	defer sorted_map_destroy(&floats)
	sorted_map_debug_format(&b, &floats)
	testing.expect_value(t, strings.to_string(b), `{"a\"b": 1.0, "c": 2.5}`)
	strings.builder_reset(&b)
	sorted_set_debug_format(&b, &s)
	testing.expect_value(t, strings.to_string(b), `{"a", "b"}`)
}

@(test)
port__collections__the_wire_carries_entries_in_key_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := sorted_map_from_slices([]string{"b", "a"}, []string{"2", "1"}, nil, nil)
	defer sorted_map_destroy(&m)
	w := mln_wire.writer_make()
	defer mln_wire.writer_destroy(&w)
	sorted_map_write(&m, &w)
	expected := []u8{2, 1, 'a', 1, '1', 1, 'b', 1, '2'}
	testing.expect(t, slice.equal(w.bytes[:], expected))
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	read, ok := sorted_map_read(Sorted_Map(string, string), &r)
	testing.expect(t, ok && sorted_map_equal(&m, &read))
	// The caller says what the entries own.
	testing.expect(t, read.destroy_k == nil && read.destroy_v == nil)
	read.destroy_k = destroy_string
	read.destroy_v = destroy_string
	sorted_map_destroy(&read)

	// A message cut short, and one that repeats a key.
	for n in 0 ..< len(expected) {
		r = {
			bytes = expected[:n],
		}
		_, ok = sorted_map_read(Sorted_Map(string, string), &r)
		testing.expectf(t, !ok, "%v bytes", n)
	}
	r = {
		bytes = []u8{2, 1, 'a', 1, '1', 1, 'a', 1, '2'},
	}
	read, ok = sorted_map_read(Sorted_Map(string, string), &r)
	testing.expect(t, ok && slice.equal(sorted_map_values(&read), []string{"2"}))
	read.destroy_k = destroy_string
	read.destroy_v = destroy_string
	sorted_map_destroy(&read)

	s := sorted_set_from_slice([]string{"b", "a"}, nil)
	defer sorted_set_destroy(&s)
	clear(&w.bytes)
	sorted_set_write(&s, &w)
	testing.expect(t, slice.equal(w.bytes[:], []u8{2, 1, 'a', 1, 'b'}))
	r = {
		bytes = w.bytes[:],
	}
	set, set_ok := sorted_set_read(Sorted_Set(string), &r)
	testing.expect(t, set_ok && sorted_set_equal(&s, &set) && set.destroy_t == nil)
	set.destroy_t = destroy_string
	sorted_set_destroy(&set)
	r = {
		bytes = w.bytes[:4],
	}
	_, set_ok = sorted_set_read(Sorted_Set(string), &r)
	testing.expect(t, !set_ok)
}

// Which entries make two maps, or two sets, differ, and the bounds of an
// index.
@(test)
port__collections__equality_and_order_read_every_item :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	m := sorted_map_from_slices([]u32{1, 2}, []int{10, 20}, nil, nil)
	other_key := sorted_map_from_slices([]u32{1, 3}, []int{10, 20}, nil, nil)
	other_value := sorted_map_from_slices([]u32{1, 2}, []int{10, 21}, nil, nil)
	shorter := sorted_map_from_slices([]u32{1}, []int{10}, nil, nil)
	same := sorted_map_from_slices([]u32{2, 1}, []int{20, 10}, nil, nil)
	testing.expect(t, sorted_map_equal(&m, &same))
	testing.expect(t, !sorted_map_equal(&m, &other_key) && !sorted_map_equal(&m, &other_value))
	testing.expect(t, !sorted_map_equal(&m, &shorter) && !sorted_map_equal(&shorter, &m))
	tens :: proc(a, b: ^int) -> bool {return a^ / 10 == b^ / 10}
	testing.expect(t, sorted_map_equal(&m, &other_value, tens) && !sorted_map_equal(&m, &other_key, tens))
	never :: proc(_, _: ^int) -> bool {return false}
	testing.expect(t, !sorted_map_equal(&m, &same, never))
	for index in ([]int{-1, 2}) {
		_, _, found := sorted_map_get_index(&m, index)
		testing.expect(t, !found)
		_, _, found = sorted_map_get_index(&m, index)
		testing.expect(t, !found)
	}

	a := sorted_set_from_slice([]u32{1, 5}, nil)
	b := sorted_set_from_slice([]u32{2}, nil)
	c := sorted_set_from_slice([]u32{1, 6}, nil)
	testing.expect(t, !sorted_set_equal(&a, &b) && !sorted_set_equal(&a, &c) && sorted_set_equal(&a, &a))
	testing.expect_value(t, sorted_set_cmp(&a, &b), slice.Ordering.Less)
	testing.expect_value(t, sorted_set_cmp(&b, &a), slice.Ordering.Greater)
	testing.expect_value(t, sorted_set_cmp(&c, &a), slice.Ordering.Greater)
}

// The values that a vacant entry and a missing key take, and the allocators
// their memory comes from.
@(test)
port__collections__an_entry_makes_its_value_only_when_vacant :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := sorted_map_make(string, string, destroy_string, destroy_string)
	eight :: proc(allocator: runtime.Allocator) -> string {return strings.clone("8", allocator)}
	unreachable_ :: proc() -> string {panic("an occupied entry")}
	testing.expect_value(t, entry_or_insert_with(sorted_map_entry(&m, strings.clone("a")), eight, m.allocator)^, "8")
	testing.expect_value(t, entry_or_insert_with(sorted_map_entry(&m, strings.clone("a")), unreachable_)^, "8")
	testing.expect_value(
		t,
		entry_or_default(sorted_map_entry(&m, strings.clone("b")), proc() -> string {return strings.clone("9")})^,
		"9",
	)
	{
		// The copy of the key comes from the map's allocator.
		context.allocator = runtime.panic_allocator()
		testing.expect_value(t, sorted_map_get_or_insert_with(&m, "c", eight, m.allocator)^, "8")
	}
	testing.expect(t, slice.equal(sorted_map_keys(&m), []string{"a", "b", "c"}))
	sorted_map_destroy(&m)

	// A zero map frees its items with the allocator that its arrays grew from.
	zero := Sorted_Map(string, int) {
		destroy_k = destroy_string,
	}
	sorted_map_insert(&zero, strings.clone("a"), 1)
	sorted_map_insert(&zero, strings.clone("a"), 2)
	testing.expect(t, sorted_map_len(&zero) == 1 && sorted_map_values(&zero)[0] == 2)
	sorted_map_destroy(&zero)
}

// A map whose read fails, or repeats a key, frees what it had read, for each
// value type whose destroy proc `sorted_map_read` knows (the runner fails on a
// leak).
@(test)
port__collections__a_failed_read_frees_what_it_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	cut_off :: proc(t: ^testing.T, a, b: $V, loc := #caller_location) {
		m := sorted_map_from_slices([]string{"a", "b"}, []V{a, b}, nil, nil)
		defer sorted_map_destroy(&m)
		w := mln_wire.writer_make()
		defer mln_wire.writer_destroy(&w)
		sorted_map_write(&m, &w)
		for n in 0 ..< len(w.bytes) {
			r := mln_wire.Reader {
				bytes = w.bytes[:n],
			}
			_, ok := sorted_map_read(Sorted_Map(string, V), &r)
			testing.expectf(t, !ok, "%v bytes", n, loc = loc)
		}
		// The second key made the first: the value read first is destroyed.
		at := strings.last_index_byte(string(w.bytes[:]), 'b')
		w.bytes[at] = 'a'
		r := mln_wire.Reader {
			bytes = w.bytes[:],
		}
		read, ok := sorted_map_read(Sorted_Map(string, V), &r)
		testing.expect(t, ok && sorted_map_len(&read) == 1, loc = loc)
		read.destroy_k = destroy_string
		read.destroy_v = destroy_v(V)
		sorted_map_destroy(&read)
	}
	destroy_v :: proc($V: typeid) -> proc(value: ^V) {
		when V == Feature_Value {
			return proc(value: ^V) {feature_value_destroy(value)}
		} else when V == Expression_Value {
			return proc(value: ^V) {expression_value_destroy(value)}
		} else when V == Property_Value(string) {
			return proc(value: ^V) {property_value_destroy(value)}
		} else when V == Evaluated(string) {
			return proc(value: ^V) {evaluated_destroy(value)}
		} else when V == [dynamic]string {
			return proc(value: ^V) {mln_wire.read_destroy(value)}
		} else {
			return nil // In temp memory.
		}
	}
	cut_off(t, Feature_Value("one"), Feature_Value("two"))
	cut_off(t, Expression_Value("one"), Expression_Value("two"))
	cut_off(t, Property_Value(string)("one"), Property_Value(string)("two"))
	cut_off(t, Evaluated(string)("one"), Evaluated(string)("two"))
	// What engine's query feature index reads.
	texts := make([dynamic]string)
	defer delete(texts)
	append(&texts, "one", "two")
	cut_off(t, texts, texts)
	one := shared_expr_create(expr_literal("one"))
	defer support.arc_release(one)
	two := shared_expr_create(expr_literal("two"))
	defer support.arc_release(two)
	// Read as a part of a tree, which is in temp memory.
	context.allocator = context.temp_allocator
	cut_off(t, one, two)
}
