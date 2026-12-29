#+test
#+private file
package mln_third_party_i_tree

// Replays the scripts of testdata/ on the collections and compares every query's
// result with the oracle's (testdata/README.md).

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// Ordered by `key` alone, expiring at `exp`.
Key :: struct {
	key: i32,
	exp: i32,
}

key_cmp :: proc(a, b: Key) -> slice.Ordering {
	return slice.cmp(a.key, b.key)
}

key_expiration :: proc(self: Key) -> i32 {
	return self.exp
}

key_cmp_to :: proc(key: Key, target: i32) -> slice.Ordering {
	return slice.cmp(key.key, target)
}

run_queries :: proc(t: ^testing.T, scan: ^$S) {
	key_exp_collection_insert(scan, Key{key = 0, exp = 10}, 0, 0)
	key_exp_collection_insert(scan, Key{key = 3, exp = 10}, 3, 0)
	key_exp_collection_insert(scan, Key{key = 5, exp = 10}, 5, 0)
	key_exp_collection_insert(scan, Key{key = 8, exp = 10}, 8, 0)

	testing.expect_value(t, key_exp_collection_first_less(scan, 0, -1, Key{key = 4, exp = 10}), 3)
	testing.expect_value(t, key_exp_collection_first_less(scan, 0, -1, Key{key = 0, exp = 10}), -1)

	five, seven := i32(5), i32(7)
	testing.expect_value(t, key_exp_collection_first_less_or_equal_by(scan, 0, -1, key_cmp_to, five), 5)
	testing.expect_value(t, key_exp_collection_first_less_or_equal_by(scan, 0, -1, key_cmp_to, seven), 5)

	key_exp_collection_insert(scan, Key{key = 4, exp = 1}, 4, 0)
	testing.expect_value(t, key_exp_collection_first_less_or_equal_by(scan, 2, -1, key_cmp_to, five), 5)

	key_exp_collection_clear(scan)
	testing.expect_value(t, key_exp_collection_first_less(scan, 0, -1, Key{key = 9, exp = 10}), -1)
}

@(test)
port__tree_tests__tests__list_collection_supports_used_key_queries :: proc(t: ^testing.T) {
	testkit.begin(t)
	list := key_exp_list_make(Key, i32, i32, 8, key_expiration, key_cmp)
	defer key_exp_list_destroy(&list)
	run_queries(t, &list)
}

@(test)
port__tree_tests__tests__tree_collection_supports_used_key_queries :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree := key_exp_tree_make(Key, i32, i32, 8, key_expiration, key_cmp)
	defer key_exp_tree_destroy(&tree)
	run_queries(t, &tree)
}

// The goldens' order: Less below `lo`, Greater above `hi`, Equal in between.
key_in_range :: proc(key: Key, r: [2]i32) -> slice.Ordering {
	if key.key < r[0] {
		return .Less
	}
	if key.key > r[1] {
		return .Greater
	}
	return .Equal
}

read_golden :: proc(t: ^testing.T, name: string) -> (lines: []string, ok: bool) {
	path := testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil, false
	}
	return strings.split_lines(string(data), context.temp_allocator), true
}

parse_i32 :: proc(s: string) -> i32 {
	v, _ := strconv.parse_i64(s)
	return i32(v)
}

parse_int :: proc(s: string) -> int {
	v, _ := strconv.parse_i64(s)
	return int(v)
}

// Replays every script of a key golden on `make_collection`'s collection
// and compares each query's result. Stops at the first difference.
replay_key_golden :: proc(t: ^testing.T, name: string, $C: typeid, make_collection: proc(capacity: int) -> C) {
	lines, ok := read_golden(t, name)
	if !ok {
		return
	}
	scripts := 0
	queries := 0
	script := ""
	c: C
	have := false
	defer if have {
		destroy_collection(&c)
	}
	for line, n in lines {
		if line == "" || line[0] == '#' {
			continue
		}
		f := strings.split(line, "\t", context.temp_allocator)
		switch f[0] {
		case "script":
			if have {
				destroy_collection(&c)
			}
			script = f[1]
			c = make_collection(parse_int(f[2]))
			have = true
			scripts += 1
		case "insert":
			key_exp_collection_insert(
				&c,
				Key{key = parse_i32(f[1]), exp = parse_i32(f[2])},
				parse_i32(f[3]),
				parse_i32(f[4]),
			)
		case "reserve":
			reserve_collection(&c, parse_int(f[1]))
		case "first_less":
			got := key_exp_collection_first_less(
				&c,
				parse_i32(f[1]),
				parse_i32(f[2]),
				Key{key = parse_i32(f[3]), exp = 0},
			)
			queries += 1
			if !testing.expectf(t, got == parse_i32(f[4]), "%s:%d (%s): %s gave %d", name, n + 1, script, line, got) {
				return
			}
		case "fle":
			r := [2]i32{parse_i32(f[3]), parse_i32(f[4])}
			got := key_exp_collection_first_less_or_equal_by(&c, parse_i32(f[1]), parse_i32(f[2]), key_in_range, r)
			queries += 1
			if !testing.expectf(t, got == parse_i32(f[5]), "%s:%d (%s): %s gave %d", name, n + 1, script, line, got) {
				return
			}
		case "clear":
			key_exp_collection_clear(&c)
		case:
			testing.expectf(t, false, "%s:%d: unknown line %q", name, n + 1, line)
			return
		}
	}
	testing.expect(t, scripts > 20, fmt.tprintf("%s: only %d scripts", name, scripts))
	testing.expect(t, queries > 10000, fmt.tprintf("%s: only %d queries", name, queries))
}

destroy_collection :: proc {
	key_exp_list_destroy,
	key_exp_tree_destroy,
}

reserve_collection :: proc {
	key_exp_list_reserve_capacity,
	key_exp_tree_reserve_capacity,
}

@(test)
port__key__list__matches_i_tree :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_key_golden(
		t,
		"testdata/key_list.txt",
		Key_Exp_List(Key, i32, i32),
		proc(capacity: int) -> Key_Exp_List(Key, i32, i32) {
			return key_exp_list_make(Key, i32, i32, capacity, key_expiration, key_cmp)
		},
	)
}

@(test)
port__key__tree__matches_i_tree :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_key_golden(
		t,
		"testdata/key_tree.txt",
		Key_Exp_Tree(Key, i32, i32),
		proc(capacity: int) -> Key_Exp_Tree(Key, i32, i32) {
			return key_exp_tree_make(Key, i32, i32, capacity, key_expiration, key_cmp)
		},
	)
}

// The goldens' segment tree value.
Seg :: struct {
	id:  i32,
	exp: i32,
}

seg_expiration :: proc(self: Seg) -> i32 {
	return self.exp
}

@(test)
port__seg__tree__matches_i_tree :: proc(t: ^testing.T) {
	testkit.begin(t)
	name :: "testdata/seg_tree.txt"
	lines, ok := read_golden(t, name)
	if !ok {
		return
	}
	scripts := 0
	iterations := 0
	script := ""
	tree: Seg_Exp_Tree(i32, i32, Seg)
	defer seg_exp_tree_destroy(&tree)
	for line, n in lines {
		if line == "" || line[0] == '#' {
			continue
		}
		f := strings.split(line, "\t", context.temp_allocator)
		switch f[0] {
		case "script":
			seg_exp_tree_destroy(&tree)
			script = f[1]
			range := Seg_Range(i32) {
				min = parse_i32(f[2]),
				max = parse_i32(f[3]),
			}
			made: bool
			tree, made = seg_exp_tree_make(i32, i32, Seg, range, seg_expiration)
			scripts += 1
			if !testing.expectf(t, made == (f[4] == "ok"), "%s:%d (%s): new gave %v", name, n + 1, script, made) {
				return
			}
		case "insert":
			range := Seg_Range(i32) {
				min = parse_i32(f[1]),
				max = parse_i32(f[2]),
			}
			seg_exp_tree_insert_by_range(&tree, range, Seg{id = parse_i32(f[3]), exp = parse_i32(f[4])})
		case "iter":
			range := Seg_Range(i32) {
				min = parse_i32(f[1]),
				max = parse_i32(f[2]),
			}
			b := strings.builder_make(context.temp_allocator)
			it := seg_exp_tree_iter_by_range(&tree, range, parse_i32(f[3]))
			for val in seg_exp_tree_iterator_next(&it) {
				if strings.builder_len(b) > 0 {
					strings.write_byte(&b, ',')
				}
				strings.write_int(&b, int(val.id))
			}
			got := strings.builder_len(b) > 0 ? strings.to_string(b) : "-"
			iterations += 1
			if !testing.expectf(t, got == f[4], "%s:%d (%s): %s gave %s", name, n + 1, script, line, got) {
				return
			}
		case "clear":
			seg_exp_tree_clear(&tree)
		case:
			testing.expectf(t, false, "%s:%d: unknown line %q", name, n + 1, line)
			return
		}
	}
	testing.expect(t, scripts > 20, fmt.tprintf("%s: only %d scripts", name, scripts))
	testing.expect(t, iterations > 5000, fmt.tprintf("%s: only %d iterations", name, iterations))
}
