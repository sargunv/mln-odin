package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// `Sorted_Map` and `Sorted_Set`: ordered maps and sets kept as sorted arrays, for
// small maps.
//
// They iterate in key order. A lookup is a binary search over a slice. The keys
// are an array of their own, so the search is one proc for each key type,
// whatever the values. Insert and remove move the entries after the position,
// so a map that grows large by inserts in no particular order is better off as
// another structure. An insert past the last key is an append.
//
// Keys are ordered by the container's `cmp`; a nil `cmp` is `slice.cmp`, the
// order of a `K` that Odin orders (numbers, strings), so the zero value of a
// container of such keys is an empty one. A container owns its items:
// `destroy_k`, `destroy_v` and `destroy_t` (nil when the type owns nothing)
// destroy each item it removes, with `context.allocator` set to the
// container's allocator, so an item that owns memory owns it from there.

// `cmp`, or for nil the order of `<`.
@(private = "file")
order_of :: proc(cmp: proc(a, b: $T) -> slice.Ordering) -> proc(a, b: T) -> slice.Ordering {
	when intrinsics.type_is_ordered(T) {
		if cmp == nil {
			when intrinsics.type_is_string(T) {
				return support.string_cmp
			} else {
				return proc(a, b: T) -> slice.Ordering {return slice.cmp(a, b)}
			}
		}
	} else {
		assert(cmp != nil, "items that Odin does not order need the container's `cmp`")
	}
	return cmp
}

// The allocator of what a container's items own: the container's, or
// `context.allocator` for a zero container, whose arrays grow from there.
@(private = "file")
item_allocator :: proc(allocator: runtime.Allocator) -> runtime.Allocator {
	return allocator if allocator.procedure != nil else context.allocator
}

// Makes room for `additional` more items. An array that grows at least doubles
// and has room for 4 at least: `reserve` alone allocates exactly, and `append`
// makes room for 8 at first.
@(private = "file")
reserve_amortized :: proc(items: ^[dynamic]$T, additional: int) {
	if needed := len(items) + additional; needed > cap(items) {
		reserve(items, max(needed, 2 * cap(items), 4))
	}
}

// The debug text of a string, a character or a float.
@(private = "file")
write_debug :: proc(
	b: ^strings.Builder,
	item: $T,
) where intrinsics.type_is_string(T) ||
	T == rune ||
	T == f32 ||
	T == f64 {
	when intrinsics.type_is_string(T) {
		support.write_rust_debug_str(b, string(item))
	} else when T == rune {
		support.write_rust_debug_rune(b, item)
	} else when T == f64 {
		support.write_rust_debug_f64(b, item)
	} else when T == f32 {
		support.write_rust_debug_f32(b, item)
	}
}

// The position of `key` in the sorted `keys`, or where it would go when it
// isn't `found`. `cmp` nil: `slice.cmp`.
@(private = "file")
search :: proc(keys: []$K, key: K, cmp: proc(a, b: K) -> slice.Ordering) -> (index: int, found: bool) {
	if len(keys) == 0 {
		return 0, false
	}
	// An insert past the last key is the common case of building a map in
	// order, so check that first.
	when intrinsics.type_is_integer(K) || intrinsics.type_is_string(K) {
		if cmp == nil {
			if keys[len(keys) - 1] < key {
				return len(keys), false
			}
			// `support.binary_search_by`, with the order in place of a call
			// for each step.
			base := 0
			for size := len(keys); size > 1; {
				half := size / 2
				base = base if keys[base + half] > key else base + half
				size -= half
			}
			return base + int(keys[base] < key), keys[base] == key
		}
	}
	order := order_of(cmp)
	if order(keys[len(keys) - 1], key) == .Less {
		return len(keys), false
	}
	return support.binary_search_by(keys, key, order)
}

// An ordered map kept as sorted arrays of keys and of values. Free it with
// `sorted_map_destroy`.
Sorted_Map :: struct($K, $V: typeid) {
	keys:      [dynamic]K, // Owned.
	values:    [dynamic]V, // Owned.
	// The order of the keys; nil: `slice.cmp`.
	cmp:       proc(a, b: K) -> slice.Ordering,
	// Destroys a key that the map removes; nil when `K` owns nothing.
	destroy_k: proc(key: ^K),
	// Destroys a value that the map removes; nil when `V` owns nothing.
	destroy_v: proc(value: ^V),
	allocator: runtime.Allocator,
}

// A map's keys and values in key order, which the caller of
// `sorted_map_into_entries` takes. Free both arrays with `delete` once their
// items are taken or destroyed.
Map_Entries :: struct($K, $V: typeid) {
	keys:   [dynamic]K, // Owned.
	values: [dynamic]V, // Owned.
}

// Writes the entries in key order, `{k: v, ..}`.
sorted_map_debug_format :: proc(b: ^strings.Builder, m: ^Sorted_Map($K, $V)) {
	strings.write_byte(b, '{')
	it := sorted_map_iter(m)
	for key, value in sorted_map_iter_next(&it) {
		if it.index > 1 {
			strings.write_string(b, ", ")
		}
		write_debug(b, key)
		strings.write_string(b, ": ")
		write_debug(b, value^)
	}
	strings.write_byte(b, '}')
}

// An empty map ordered by `cmp` (nil: `slice.cmp`) that destroys what it
// removes with `destroy_k` and `destroy_v` (nil when the type owns nothing).
// Returns memory from `allocator`; free with `sorted_map_destroy`.
@(require_results)
sorted_map_make :: proc(
	$K, $V: typeid,
	destroy_k: proc(key: ^K),
	destroy_v: proc(value: ^V),
	cmp: proc(a, b: K) -> slice.Ordering = nil,
	allocator := context.allocator,
) -> Sorted_Map(K, V) {
	return {
		keys = make([dynamic]K, allocator),
		values = make([dynamic]V, allocator),
		cmp = cmp,
		destroy_k = destroy_k,
		destroy_v = destroy_v,
		allocator = allocator,
	}
}

@(private = "file")
sorted_map_destroy_key :: proc(m: ^Sorted_Map($K, $V), key: ^K) {
	if m.destroy_k != nil {
		support.destroy_with(key, m.destroy_k, item_allocator(m.allocator))
	}
}

@(private = "file")
sorted_map_destroy_value :: proc(m: ^Sorted_Map($K, $V), value: ^V) {
	if m.destroy_v != nil {
		support.destroy_with(value, m.destroy_v, item_allocator(m.allocator))
	}
}

// Destroys the entries from `len_` on, keys first, and keeps the arrays'
// memory.
@(private = "file")
sorted_map_truncate :: proc(m: ^Sorted_Map($K, $V), len_: int) {
	for &key in m.keys[len_:] {
		sorted_map_destroy_key(m, &key)
	}
	resize(&m.keys, len_)
	for &value in m.values[len_:] {
		sorted_map_destroy_value(m, &value)
	}
	resize(&m.values, len_)
}

// Destroys every key and value, frees the arrays and leaves `m` zero. What the
// items own is from the map's allocator, or from `allocator` where the map has
// none.
sorted_map_destroy :: proc(m: ^Sorted_Map($K, $V), allocator := context.allocator) {
	if m.allocator.procedure == nil {
		m.allocator = allocator
	}
	sorted_map_clear(m)
	delete(m.keys)
	delete(m.values)
	m^ = {}
}

// A copy whose keys and values are `clone_k` and `clone_v` of `m`'s (nil: a
// plain copy), with `m`'s order and destroy procs.
// Returns memory from `allocator`; free with `sorted_map_destroy`.
@(require_results)
sorted_map_clone :: proc(
	m: ^Sorted_Map($K, $V),
	clone_k: proc(key: ^K, allocator: runtime.Allocator) -> K = nil,
	clone_v: proc(value: ^V, allocator: runtime.Allocator) -> V = nil,
	allocator := context.allocator,
) -> Sorted_Map(K, V) {
	out := sorted_map_make(K, V, m.destroy_k, m.destroy_v, m.cmp, allocator)
	reserve(&out.keys, len(m.keys))
	for &key in m.keys {
		append(&out.keys, clone_k(&key, allocator) if clone_k != nil else key)
	}
	reserve(&out.values, len(m.values))
	for &value in m.values {
		append(&out.values, clone_v(&value, allocator) if clone_v != nil else value)
	}
	return out
}

// Whether both have the same keys, by `a`'s order, with equal values, by
// `equal_v` (nil: `==`).
@(require_results)
sorted_map_equal :: proc(a, b: ^Sorted_Map($K, $V), equal_v: proc(a, b: ^V) -> bool = nil) -> bool {
	if len(a.keys) != len(b.keys) {
		return false
	}
	order := order_of(a.cmp)
	for key, i in a.keys {
		if order(key, b.keys[i]) != .Equal {
			return false
		}
	}
	for &value, i in a.values {
		if equal_v != nil {
			equal_v(&value, &b.values[i]) or_return
			continue
		}
		when intrinsics.type_is_comparable(V) {
			(value == b.values[i]) or_return
		} else {
			assert(equal_v != nil, "values without `==` need `equal_v`")
		}
	}
	return true
}

// Hashes the number of keys and each key through `hash_k`, then the number of
// values and each value through `hash_v`, into `h`.
sorted_map_hash :: proc(
	m: ^Sorted_Map($K, $V),
	h: ^support.Hasher,
	hash_k: proc(key: ^K, h: ^support.Hasher),
	hash_v: proc(value: ^V, h: ^support.Hasher),
) {
	support.hasher_write_u64(h, u64(len(m.keys)))
	for &key in m.keys {
		hash_k(&key, h)
	}
	support.hasher_write_u64(h, u64(len(m.values)))
	for &value in m.values {
		hash_v(&value, h)
	}
}

@(require_results)
sorted_map_len :: proc(m: ^Sorted_Map($K, $V)) -> int {
	return len(m.keys)
}

@(require_results)
sorted_map_is_empty :: proc(m: ^Sorted_Map($K, $V)) -> bool {
	return len(m.keys) == 0
}

// Destroys every entry, and keeps the arrays' memory.
sorted_map_clear :: proc(m: ^Sorted_Map($K, $V)) {
	sorted_map_truncate(m, 0)
}

// The entries in key order, each key by value and its value by address.
// Borrows the map, whose entries must stay while it is used; their values may
// change.
Sorted_Map_Iter :: struct($K, $V: typeid) {
	map_:  ^Sorted_Map(K, V), // Borrowed: valid until the iteration ends.
	index: int,
}

@(require_results)
sorted_map_iter :: proc(m: ^Sorted_Map($K, $V)) -> Sorted_Map_Iter(K, V) {
	return {map_ = m}
}

sorted_map_iter_next :: proc(it: ^Sorted_Map_Iter($K, $V)) -> (key: K, value: ^V, ok: bool) {
	if it.index >= len(it.map_.keys) {
		return
	}
	i := it.index
	it.index += 1
	return it.map_.keys[i], &it.map_.values[i], true
}

// The keys in order. Borrows the map.
@(require_results)
sorted_map_keys :: proc(m: ^Sorted_Map($K, $V)) -> []K {
	return m.keys[:]
}

// The values in key order. Borrows the map.
@(require_results)
sorted_map_values :: proc(m: ^Sorted_Map($K, $V)) -> []V {
	return m.values[:]
}

// The entry at `index` in key order.
@(require_results)
sorted_map_get_index :: proc(m: ^Sorted_Map($K, $V), index: int) -> (key: K, value: ^V, ok: bool) {
	if index < 0 || index >= len(m.keys) {
		return
	}
	return m.keys[index], &m.values[index], true
}

// Keeps the entries for which `f` returns true, visiting them in key order,
// and destroys the others. The second form gives `data` to each `f`.
sorted_map_retain :: proc {
	sorted_map_retain_plain,
	sorted_map_retain_data,
}

sorted_map_retain_plain :: proc(m: ^Sorted_Map($K, $V), f: proc(key: K, value: ^V) -> bool) {
	sorted_map_retain_data(m, proc(key: K, value: ^V, f: proc(key: K, value: ^V) -> bool) -> bool {
			return f(key, value)
		}, f)
}

sorted_map_retain_data :: proc(m: ^Sorted_Map($K, $V), f: proc(key: K, value: ^V, data: $D) -> bool, data: D) {
	kept := 0
	for i in 0 ..< len(m.keys) {
		if f(m.keys[i], &m.values[i], data) {
			slice.swap(m.keys[:], kept, i)
			slice.swap(m.values[:], kept, i)
			kept += 1
		}
	}
	sorted_map_truncate(m, kept)
}

@(private = "file")
sorted_map_search :: proc(m: ^Sorted_Map($K, $V), key: K) -> (index: int, found: bool) {
	return search(m.keys[:], key, m.cmp)
}

// The value of `key`, by address (nil, false when the map has none).
sorted_map_get :: proc(m: ^Sorted_Map($K, $V), key: K) -> (value: ^V, ok: bool) {
	i := sorted_map_search(m, key) or_return
	return &m.values[i], true
}

// The position of `key`'s entry in key order, which stays its position
// until an entry is inserted or removed.
@(require_results)
sorted_map_index_of :: proc(m: ^Sorted_Map($K, $V), key: K) -> (index: int, ok: bool) {
	i := sorted_map_search(m, key) or_return
	return i, true
}

sorted_map_contains_key :: proc(m: ^Sorted_Map($K, $V), key: K) -> bool {
	_, found := sorted_map_search(m, key)
	return found
}

// Sets the value of `key`. Where the map has an equal key, it keeps that one
// and destroys `key`. Takes ownership of `key` and `value`; the caller owns the
// old value it returns (`replaced` true).
sorted_map_insert :: proc(m: ^Sorted_Map($K, $V), key: K, value: V) -> (old: V, replaced: bool) {
	i, found := sorted_map_search(m, key)
	if found {
		key := key
		sorted_map_destroy_key(m, &key)
		old = m.values[i]
		m.values[i] = value
		return old, true
	}
	sorted_map_insert_at(m, i, key, value)
	return
}

@(private = "file")
sorted_map_insert_at :: proc(m: ^Sorted_Map($K, $V), i: int, key: K, value: V) {
	reserve_amortized(&m.keys, 1)
	reserve_amortized(&m.values, 1)
	if i == len(m.keys) {
		append(&m.keys, key)
		append(&m.values, value)
	} else {
		inject_at(&m.keys, i, key)
		inject_at(&m.values, i, value)
	}
}

// Removes `key`'s entry and destroys its key; the caller owns the value it
// returns.
sorted_map_remove :: proc(m: ^Sorted_Map($K, $V), key: K) -> (value: V, ok: bool) {
	k, v := sorted_map_remove_entry(m, key) or_return
	sorted_map_destroy_key(m, &k)
	return v, true
}

// Removes `key`'s entry; the caller owns the key and value it returns.
@(private)
sorted_map_remove_entry :: proc(m: ^Sorted_Map($K, $V), key: K) -> (k: K, v: V, ok: bool) {
	i := sorted_map_search(m, key) or_return
	k = m.keys[i]
	ordered_remove(&m.keys, i)
	v = m.values[i]
	ordered_remove(&m.values, i)
	return k, v, true
}

// The value of `key`, which is `value()`, under an owned copy of `key`,
// where the map has none. Unlike `sorted_map_entry`, it makes an owned key
// only for an entry it inserts: a clone from the map's allocator for a `string`
// key, and a plain copy otherwise. `key` is borrowed; `value` is called at most
// once, with `data` in the second form.
sorted_map_get_or_insert_with :: proc {
	sorted_map_get_or_insert_with_plain,
	sorted_map_get_or_insert_with_data,
}

sorted_map_get_or_insert_with_plain :: proc(m: ^Sorted_Map($K, $V), key: K, value: proc() -> V) -> ^V {
	return sorted_map_get_or_insert_with_data(m, key, proc(value: proc() -> V) -> V {return value()}, value)
}

sorted_map_get_or_insert_with_data :: proc(m: ^Sorted_Map($K, $V), key: K, value: proc(data: $D) -> V, data: D) -> ^V {
	i, found := sorted_map_search(m, key)
	if !found {
		when intrinsics.type_is_string(K) {
			owned := K(strings.clone(string(key), item_allocator(m.allocator)))
		} else {
			owned := key
		}
		sorted_map_insert_at(m, i, owned, value(data))
	}
	return &m.values[i]
}

// The entry of `key`, occupied or vacant. Takes ownership of `key`, and
// destroys it where the entry is occupied.
sorted_map_entry :: proc(m: ^Sorted_Map($K, $V), key: K) -> Entry(K, V) {
	index, found := sorted_map_search(m, key)
	if found {
		key := key
		sorted_map_destroy_key(m, &key)
		return Occupied_Entry(K, V){map_ = m, index = index}
	}
	return Vacant_Entry(K, V){map_ = m, index = index, key = key}
}

// Inserts `keys[i]` with `values[i]` for each `i`, in order. Takes ownership of
// the items; `len(keys) == len(values)`.
sorted_map_extend :: proc(m: ^Sorted_Map($K, $V), keys: []K, values: []V) {
	assert(len(keys) == len(values))
	reserve_amortized(&m.keys, len(keys))
	reserve_amortized(&m.values, len(values))
	for key, i in keys {
		if old, replaced := sorted_map_insert(m, key, values[i]); replaced {
			sorted_map_destroy_value(m, &old)
		}
	}
}

// `sorted_map_entry`'s result.
Entry :: union($K, $V: typeid) #no_nil {
	Occupied_Entry(K, V),
	Vacant_Entry(K, V),
}

// An `Entry` whose key is in the map.
Occupied_Entry :: struct($K, $V: typeid) {
	map_:  ^Sorted_Map(K, V) `debug:"map"`, // Borrowed: valid until the entry is used.
	index: int,
}

// An `Entry` whose key is not in the map.
Vacant_Entry :: struct($K, $V: typeid) {
	map_:  ^Sorted_Map(K, V) `debug:"map"`, // Borrowed: valid until the entry is used.
	index: int,
	key:   K, // Owned.
}

// The entry's value, which is `f()` where the entry is vacant, or `f(data)`
// in the second form. Takes ownership of `e`.
entry_or_insert_with :: proc {
	entry_or_insert_with_plain,
	entry_or_insert_with_data,
}

entry_or_insert_with_plain :: proc(e: Entry($K, $V), f: proc() -> V) -> ^V {
	return entry_or_default(e, f)
}

entry_or_insert_with_data :: proc(e: Entry($K, $V), f: proc(data: $D) -> V, data: D) -> ^V {
	switch entry in e {
	case Occupied_Entry(K, V):
		return &entry.map_.values[entry.index]
	case Vacant_Entry(K, V):
		return vacant_entry_insert(entry, f(data))
	}
	return nil
}

// The entry's value, which is `value` where the entry is vacant (else
// `value` is destroyed). Takes ownership of `e` and `value`.
entry_or_insert :: proc(e: Entry($K, $V), value: V) -> ^V {
	switch entry in e {
	case Occupied_Entry(K, V):
		value := value
		sorted_map_destroy_value(entry.map_, &value)
		return &entry.map_.values[entry.index]
	case Vacant_Entry(K, V):
		return vacant_entry_insert(entry, value)
	}
	return nil
}

// The entry's value, which is `default_v()` where the entry is vacant, or the
// zero value for a nil `default_v`. Takes ownership of `e`.
entry_or_default :: proc(e: Entry($K, $V), default_v: proc() -> V = nil) -> ^V {
	switch entry in e {
	case Occupied_Entry(K, V):
		return &entry.map_.values[entry.index]
	case Vacant_Entry(K, V):
		return vacant_entry_insert(entry, default_v() if default_v != nil else V{})
	}
	return nil
}

// Replaces the entry's value with `value`, of which it takes ownership; the
// caller owns the old value it returns.
occupied_entry_insert :: proc(e: ^Occupied_Entry($K, $V), value: V) -> V {
	slot := &e.map_.values[e.index]
	old := slot^
	slot^ = value
	return old
}

// Inserts the entry's key with `value`, taking ownership of both, and returns
// the value's address in the map.
vacant_entry_insert :: proc(e: Vacant_Entry($K, $V), value: V) -> ^V {
	sorted_map_insert_at(e.map_, e.index, e.key, value)
	return &e.map_.values[e.index]
}

// A map of `keys[i]` with `values[i]` for each `i`, inserted in order, as
// `sorted_map_make` makes it. Takes ownership of the items. Returns memory from
// `allocator`; free with `sorted_map_destroy`.
@(require_results)
sorted_map_from_slices :: proc(
	keys: []$K,
	values: []$V,
	destroy_k: proc(key: ^K),
	destroy_v: proc(value: ^V),
	cmp: proc(a, b: K) -> slice.Ordering = nil,
	allocator := context.allocator,
) -> Sorted_Map(K, V) {
	m := sorted_map_make(K, V, destroy_k, destroy_v, cmp, allocator)
	sorted_map_extend(&m, keys, values)
	return m
}

// The entries in key order. Takes ownership of `m`.
@(require_results)
sorted_map_into_entries :: proc(m: Sorted_Map($K, $V)) -> Map_Entries(K, V) {
	return {keys = m.keys, values = m.values}
}

// The value of `key`, by address (nil, false when the map has none), as
// `sorted_map_get` gives it.
sorted_map_index :: proc(m: ^Sorted_Map($K, $V), key: K) -> (value: ^V, ok: bool) {
	return sorted_map_get(m, key)
}

// Writes a value through the `wire_write` group, or through
// `bound_expr_write` for the shared expression that a `let` binds: the group
// has no member for a pointer type.
@(private = "file")
wire_write_value :: proc(value: ^$V, w: ^mln_wire.Writer) {
	when V == ^Shared_Expr {
		bound_expr_write(value, w)
	} else {
		wire_write(value, w)
	}
}

// Reads what `wire_write_value` wrote.
@(private = "file")
wire_read_value :: proc($V: typeid, r: ^mln_wire.Reader) -> (value: V, ok: bool) {
	when V == ^Shared_Expr {
		return bound_expr_read(V, r)
	} else {
		return wire_read(V, r)
	}
}

// What destroys an item of a container whose read fails or that repeats a key:
// the destroy proc of a type of this package, or `mln_wire.read_destroy`, which
// knows mln_wire's own types.
@(private = "file")
item_destroy_proc :: proc($T: typeid) -> proc(item: ^T) {
	when T == ^Shared_Expr {
		return nil // It is in the memory of the tree that is being read.
	} else when T == Feature_Value {
		return proc(item: ^T) {feature_value_destroy(item)}
	} else when T == Expression_Value {
		return proc(item: ^T) {expression_value_destroy(item)}
	} else when intrinsics.type_is_specialization_of(T, Property_Value) {
		return proc(item: ^T) {property_value_destroy(item)}
	} else when intrinsics.type_is_specialization_of(T, Evaluated) {
		return proc(item: ^T) {evaluated_destroy(item)}
	} else {
		return proc(item: ^T) {mln_wire.read_destroy(item)}
	}
}

// Writes its length, then each key and its value, in key order.
// impl(Wire)
sorted_map_write :: proc(self: ^Sorted_Map($K, $V), w: ^mln_wire.Writer) {
	len_ := sorted_map_len(self)
	mln_wire.int_write(&len_, w)
	for &key, i in self.keys {
		wire_write(&key, w)
		wire_write_value(&self.values[i], w)
	}
}

// Reads what `sorted_map_write` wrote into a map from `context.allocator`
// ordered by `slice.cmp`. The map has no destroy procs: the caller sets them.
// impl(Wire)
sorted_map_read :: proc($T: typeid/Sorted_Map($K, $V), r: ^mln_wire.Reader) -> (value: T, ok: bool) {
	#assert(intrinsics.type_is_ordered(K), "a map read from the wire is ordered by slice.cmp")
	Entry_Type :: struct {
		key:   K,
		value: V,
	}
	len_ := mln_wire.reader_length_of(r, Entry_Type) or_return
	m := sorted_map_make(K, V, item_destroy_proc(K), item_destroy_proc(V))
	for _ in 0 ..< len_ {
		k, k_ok := wire_read(K, r)
		if !k_ok {
			sorted_map_destroy(&m)
			return
		}
		v, v_ok := wire_read_value(V, r)
		if !v_ok {
			sorted_map_destroy_key(&m, &k)
			sorted_map_destroy(&m)
			return
		}
		if old, replaced := sorted_map_insert(&m, k, v); replaced {
			sorted_map_destroy_value(&m, &old)
		}
	}
	m.destroy_k = nil
	m.destroy_v = nil
	return m, true
}

// An ordered set kept as a sorted array. Free it with `sorted_set_destroy`.
Sorted_Set :: struct($T: typeid) {
	items:     [dynamic]T, // Owned.
	// The order of the items; nil: `slice.cmp`.
	cmp:       proc(a, b: T) -> slice.Ordering,
	// Destroys an item that the set removes; nil when `T` owns nothing.
	destroy_t: proc(item: ^T),
	allocator: runtime.Allocator,
}

// A copy whose items are `clone_t` of `s`'s (nil: a plain copy), with `s`'s
// order and destroy proc. Returns memory from `allocator`; free with
// `sorted_set_destroy`.
@(require_results)
sorted_set_clone :: proc(
	s: ^Sorted_Set($T),
	clone_t: proc(item: ^T, allocator: runtime.Allocator) -> T = nil,
	allocator := context.allocator,
) -> Sorted_Set(T) {
	out := sorted_set_make(T, s.destroy_t, s.cmp, allocator)
	reserve(&out.items, len(s.items))
	for &item in s.items {
		append(&out.items, clone_t(&item, allocator) if clone_t != nil else item)
	}
	return out
}

// Compares the items in turn by `a`'s order, then the lengths.
@(require_results)
sorted_set_cmp :: proc(a, b: ^Sorted_Set($T)) -> slice.Ordering {
	order := order_of(a.cmp)
	for i in 0 ..< min(len(a.items), len(b.items)) {
		if ordering := order(a.items[i], b.items[i]); ordering != .Equal {
			return ordering
		}
	}
	return slice.cmp(len(a.items), len(b.items))
}

@(private = "file")
sorted_set_destroy_item :: proc(s: ^Sorted_Set($T), item: ^T) {
	if s.destroy_t != nil {
		support.destroy_with(item, s.destroy_t, item_allocator(s.allocator))
	}
}

// Destroys every item, frees the array and leaves `s` zero.
sorted_set_destroy :: proc(s: ^Sorted_Set($T)) {
	sorted_set_clear(s)
	delete(s.items)
	s^ = {}
}

// Whether both have the same items, by `a`'s order.
@(require_results)
sorted_set_equal :: proc(a, b: ^Sorted_Set($T)) -> bool {
	if len(a.items) != len(b.items) {
		return false
	}
	order := order_of(a.cmp)
	for item, i in a.items {
		if order(item, b.items[i]) != .Equal {
			return false
		}
	}
	return true
}

// Hashes the number of items, then each item through `hash_t`, into `h`.
sorted_set_hash :: proc(s: ^Sorted_Set($T), h: ^support.Hasher, hash_t: proc(item: ^T, h: ^support.Hasher)) {
	support.hasher_write_u64(h, u64(len(s.items)))
	for &item in s.items {
		hash_t(&item, h)
	}
}

// Writes the items in order, `{a, ..}`.
sorted_set_debug_format :: proc(b: ^strings.Builder, s: ^Sorted_Set($T)) {
	strings.write_byte(b, '{')
	for item, i in s.items {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		write_debug(b, item)
	}
	strings.write_byte(b, '}')
}

// An empty set ordered by `cmp` (nil: `slice.cmp`) that destroys what it
// removes with `destroy_t` (nil when `T` owns nothing). Returns memory from
// `allocator`; free with `sorted_set_destroy`.
@(require_results)
sorted_set_make :: proc(
	$T: typeid,
	destroy_t: proc(item: ^T),
	cmp: proc(a, b: T) -> slice.Ordering = nil,
	allocator := context.allocator,
) -> Sorted_Set(T) {
	return {items = make([dynamic]T, allocator), cmp = cmp, destroy_t = destroy_t, allocator = allocator}
}

@(require_results)
sorted_set_len :: proc(s: ^Sorted_Set($T)) -> int {
	return len(s.items)
}

@(require_results)
sorted_set_is_empty :: proc(s: ^Sorted_Set($T)) -> bool {
	return len(s.items) == 0
}

// Destroys every item, and keeps the array's memory.
sorted_set_clear :: proc(s: ^Sorted_Set($T)) {
	for &item in s.items {
		sorted_set_destroy_item(s, &item)
	}
	clear(&s.items)
}

// The items in order. Borrows the set.
@(require_results)
sorted_set_iter :: proc(s: ^Sorted_Set($T)) -> []T {
	return s.items[:]
}

sorted_set_contains :: proc(s: ^Sorted_Set($T), value: T) -> bool {
	_, found := search(s.items[:], value, s.cmp)
	return found
}

// Whether `value` was new. Where the set has an equal item, it keeps that one
// and destroys `value`. Takes ownership of `value`.
sorted_set_insert :: proc(s: ^Sorted_Set($T), value: T) -> bool {
	i, found := search(s.items[:], value, s.cmp)
	if found {
		value := value
		sorted_set_destroy_item(s, &value)
		return false
	}
	if i == len(s.items) {
		append(&s.items, value)
	} else {
		inject_at(&s.items, i, value)
	}
	return true
}

// Removes and destroys the item equal to `value`; whether there was one.
sorted_set_remove :: proc(s: ^Sorted_Set($T), value: T) -> bool {
	item := sorted_set_take(s, value) or_return
	sorted_set_destroy_item(s, &item)
	return true
}

// Removes the item equal to `value`; the caller owns the item it returns.
@(private)
sorted_set_take :: proc(s: ^Sorted_Set($T), value: T) -> (item: T, ok: bool) {
	i := search(s.items[:], value, s.cmp) or_return
	item = s.items[i]
	ordered_remove(&s.items, i)
	return item, true
}

// Inserts each of `items` in order. Takes ownership of the items.
sorted_set_extend :: proc(s: ^Sorted_Set($T), items: []T) {
	for item in items {
		sorted_set_insert(s, item)
	}
}

// A set of `items`, inserted in order, as `sorted_set_make` makes it. Takes
// ownership of the items. Returns memory from `allocator`; free with
// `sorted_set_destroy`.
@(require_results)
sorted_set_from_slice :: proc(
	items: []$T,
	destroy_t: proc(item: ^T),
	cmp: proc(a, b: T) -> slice.Ordering = nil,
	allocator := context.allocator,
) -> Sorted_Set(T) {
	s := sorted_set_make(T, destroy_t, cmp, allocator)
	sorted_set_extend(&s, items)
	return s
}

// Writes its length, then each item, in order.
// impl(Wire)
sorted_set_write :: proc(self: ^Sorted_Set($T), w: ^mln_wire.Writer) {
	// `mln_wire.write_seq` can't do this: it knows only the types that
	// mln_wire's own `wire_write` does.
	len_ := sorted_set_len(self)
	mln_wire.int_write(&len_, w)
	for &item in self.items {
		wire_write(&item, w)
	}
}

// Reads what `sorted_set_write` wrote into a set from `context.allocator`
// ordered by `slice.cmp`. The set has no destroy proc: the caller sets it.
// impl(Wire)
sorted_set_read :: proc($S: typeid/Sorted_Set($T), r: ^mln_wire.Reader) -> (value: S, ok: bool) {
	#assert(intrinsics.type_is_ordered(T), "a set read from the wire is ordered by slice.cmp")
	len_ := mln_wire.reader_length_of(r, T) or_return
	s := sorted_set_make(T, item_destroy_proc(T))
	for _ in 0 ..< len_ {
		item, item_ok := wire_read(T, r)
		if !item_ok {
			sorted_set_destroy(&s)
			return
		}
		sorted_set_insert(&s, item)
	}
	s.destroy_t = nil
	return s, true
}
