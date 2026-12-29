#+test
#+private file
package mln_support

import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// Each golden hash covers, for one element profile, key distribution and
// length, the sequence of (a, b) pairs that the oracle's sort passed its
// comparator (by original index), the final order of the original indices and
// whether the sort gave up. The inputs are rebuilt bit for bit from their seeds
// (testdata/README.md).

// The running hash of the comparator calls of the sort in progress.
@(thread_local)
recorded: u64

record :: proc(idx: u32) {
	fnv_u32(&recorded, idx)
}

// The oracle's element types: same sizes; the profile's `Sort_Element` gives
// the rest.
C8 :: struct {
	key: u32,
	idx: u32,
}
C16 :: struct {
	key: u64,
	idx: u64,
}
C24 :: struct {
	key:  u64,
	idx:  u64,
	_pad: u64,
}
// read-fonts' `Subrs` entry `(u32, Range<usize>)`, the idx in its padding.
N24 :: struct {
	key:    u32,
	idx:    u32,
	_range: Range(int),
}
C128 :: struct {
	key:  u64,
	idx:  u64,
	_pad: [14]u64,
}
#assert(size_of(C8) == 8 && size_of(C16) == 16 && size_of(C24) == 24 && size_of(N24) == 24 && size_of(C128) == 128)

dists := [?]string {
	"wide",
	"few",
	"sqrt",
	"equal",
	"ascending",
	"descending",
	"strict_desc",
	"organ",
	"saw",
	"noisy",
	"adversary",
	"random",
}

SIZES :: [?]int {
	0,
	1,
	2,
	3,
	4,
	5,
	6,
	7,
	8,
	9,
	10,
	11,
	12,
	13,
	14,
	15,
	16,
	17,
	18,
	19,
	20,
	21,
	22,
	23,
	24,
	25,
	26,
	27,
	28,
	29,
	30,
	31,
	32,
	33,
	34,
	35,
	36,
	37,
	38,
	39,
	40,
	48,
	55,
	63,
	64,
	65,
	70,
	96,
	100,
	127,
	128,
	129,
	200,
	255,
	256,
	257,
	500,
	1000,
	1024,
	2000,
	4096,
	4097,
	10000,
	20000,
}

STABLE_SEED :: 0x5EED_3000
RANDOM_CMP_SEED :: 0x5EED_3100
UNSTABLE_SEED :: 0x5EED_1000

isqrt :: proc(n: u64) -> u64 {
	r := u64(0)
	for (r + 1) * (r + 1) <= n {
		r += 1
	}
	return r
}

// The oracle's keys. Returns temp memory.
make_keys :: proc(seed_base: u64, dist_index, n: int) -> []u64 {
	r := Rng{seed_base ~ (u64(dist_index) << 32) ~ u64(n)}
	n64 := u64(n)
	k := make([]u64, n, context.temp_allocator)
	for &key, i in k {
		i := u64(i)
		switch dists[dist_index] {
		case "wide":
			key = rng_below(&r, max(n64, 1))
		case "few":
			key = rng_below(&r, 4)
		case "sqrt":
			key = rng_below(&r, isqrt(n64) + 1)
		case "equal", "adversary", "random":
			key = 0
		case "ascending":
			key = i / 2
		case "descending":
			key = (n64 - i) / 2
		case "strict_desc":
			key = n64 - i
		case "organ":
			key = min(i, n64 - i)
		case "saw":
			key = i % 16
		case "noisy":
			key = i / 3
		}
	}
	if dists[dist_index] == "noisy" && n > 0 {
		for _ in 0 ..< n / 50 + 1 {
			a := rng_below(&r, n64)
			b := rng_below(&r, n64)
			k[a], k[b] = k[b], k[a]
		}
	}
	return k
}

make_elements :: proc($E: typeid, keys: []u64) -> []E {
	v := make([]E, len(keys), context.temp_allocator)
	for key, i in keys {
		v[i].key = type_of(v[i].key)(key)
		v[i].idx = type_of(v[i].idx)(i)
	}
	return v
}

// McIlroy's adversary ("A Killer Adversary for Quicksort"): values are
// decided lazily so that the comparisons drive the sort into its worst case.
Adversary :: struct {
	val:       []int,
	gas:       int,
	nsolid:    int,
	candidate: int,
}

adversary_make :: proc(n: int) -> Adversary {
	val := make([]int, n, context.temp_allocator)
	for &v in val {
		v = n
	}
	return {val = val, gas = n}
}

adversary_cmp :: proc(a: ^Adversary, x, y: int) -> slice.Ordering {
	if a.val[x] == a.gas && a.val[y] == a.gas {
		if x == a.candidate {
			a.val[x] = a.nsolid
		} else {
			a.val[y] = a.nsolid
		}
		a.nsolid += 1
	}
	if a.val[x] == a.gas {
		a.candidate = x
	} else if a.val[y] == a.gas {
		a.candidate = y
	}
	return slice.cmp(a.val[x], a.val[y])
}

Api :: enum {
	By_Less,
	By_Cmp,
}

// The adversary's and the random comparator's calls: recorded, then
// decided by `data`.
adversary_call :: proc(a, b: $E, data: rawptr) -> slice.Ordering {
	record(u32(a.idx))
	record(u32(b.idx))
	return adversary_cmp((^Adversary)(data), int(a.idx), int(b.idx))
}

random_call :: proc(a, b: $E, data: rawptr) -> slice.Ordering {
	record(u32(a.idx))
	record(u32(b.idx))
	return .Less if rng_next((^Rng)(data)) & 1 == 0 else .Greater
}

// Sorts one input as the oracle did and returns the folded hash.
stable_hash :: proc($E: typeid, elem: Sort_Element, dist_index, n: int, api: Api) -> u32 {
	v := make_elements(E, make_keys(STABLE_SEED, dist_index, n))
	recorded = FNV_OFFSET
	ok := true
	switch dists[dist_index] {
	case "adversary":
		adversary := adversary_make(n)
		ok = sort_by_cmp_with_data(v, adversary_call, &adversary, elem)
	case "random":
		r := Rng{RANDOM_CMP_SEED ~ u64(n)}
		ok = sort_by_cmp_with_data(v, random_call, &r, elem)
	case:
		switch api {
		case .By_Less:
			calls := 0
			ok = sort_by_with_data(v, proc(a, b: E, data: rawptr) -> bool {
					(^int)(data)^ += 1
					record(u32(a.idx))
					record(u32(b.idx))
					return a.key < b.key
				}, &calls, elem)
		case .By_Cmp:
			calls := 0
			ok = sort_by_cmp_with_data(v, proc(a, b: E, data: rawptr) -> slice.Ordering {
					(^int)(data)^ += 1
					record(u32(a.idx))
					record(u32(b.idx))
					return slice.cmp(a.key, b.key)
				}, &calls, elem)
		}
	}
	h := recorded
	for e in v {
		fnv_u32(&h, u32(e.idx))
	}
	fnv_u32(&h, u32(!ok))
	return fold(h)
}

// `sort_unstable_by_key` (or `sort_unstable_by_cmp_with_data` for the
// adversary) on 24-byte entries, as the oracle did.
unstable_n24_hash :: proc(dist_index, n: int) -> u32 {
	v := make_elements(N24, make_keys(UNSTABLE_SEED, dist_index, n))
	recorded = FNV_OFFSET
	elem := Sort_Element {
		not_copy = true,
	}
	if dists[dist_index] == "adversary" {
		adversary := adversary_make(n)
		sort_unstable_by_cmp_with_data(v, adversary_call, &adversary, elem)
	} else {
		sort_unstable_by_key(v, proc(e: N24) -> u32 {
				record(e.idx)
				return e.key
			}, elem)
	}
	h := recorded
	for e in v {
		fnv_u32(&h, e.idx)
	}
	fnv_u32(&h, 0)
	return fold(h)
}

// The golden hash rows of one kind, by "<profile> <dist>". They live in
// `arena`, so that the sorts can free their temp memory as they go.
load_golden :: proc(t: ^testing.T, kind: string, arena: ^virtual.Arena) -> (rows: map[string][]u32, ok: bool) {
	path := testkit.package_file("testdata/sort_stable.golden")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	defer free_all(context.temp_allocator)
	if virtual.arena_init_growing(arena) != nil {
		testing.expect(t, false, "could not make an arena")
		return
	}
	allocator := virtual.arena_allocator(arena)
	rows = make(map[string][]u32, allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		f := strings.split(line, "\t", context.temp_allocator)
		if len(f) != 4 || f[0] != kind {
			continue
		}
		fields := strings.fields(f[3], context.temp_allocator)
		hashes := make([]u32, len(fields), allocator)
		for x, i in fields {
			v, _ := strconv.parse_u64(x, 16)
			hashes[i] = u32(v)
		}
		rows[strings.concatenate({f[1], " ", f[2]}, allocator)] = hashes
	}
	return rows, true
}

check_stable_profile :: proc(t: ^testing.T, profile: string, $E: typeid, elem: Sort_Element, apis: []Api) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	rows, ok := load_golden(t, "stable", &arena)
	if !ok {
		return
	}
	sizes := SIZES
	for dist, di in dists {
		want := rows[strings.concatenate({profile, " ", dist}, context.temp_allocator)]
		if !testing.expectf(t, len(want) == len(sizes), "%s %s: no golden row", profile, dist) {
			continue
		}
		for n, si in sizes {
			for api in apis {
				got := stable_hash(E, elem, di, n, api)
				testing.expectf(
					t,
					got == want[si],
					"%s %s n=%d (%v): comparisons, order or panic differ from Rust",
					profile,
					dist,
					n,
					api,
				)
			}
		}
		free_all(context.temp_allocator)
	}
}

// Copy, 8 bytes: `sort8_stable` presorts and the stack scratch holds 512.
@(test)
port__sort_stable__copy_8_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_stable_profile(t, "c8", C8, {}, {.By_Less, .By_Cmp})
}

// Not Freeze (a `Cell` inside): insertion sort up to 16, no ancestor pivot,
// and no panics.
@(test)
port__sort_stable__non_freeze_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_stable_profile(t, "f8", C8, {not_freeze = true}, {.By_Less})
}

// 16 bytes: the largest elements `sort8_stable` presorts.
@(test)
port__sort_stable__copy_16_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_stable_profile(t, "c16", C16, {}, {.By_Less, .By_Cmp})
}

// 24 bytes: `sort4_stable` presorts.
@(test)
port__sort_stable__copy_24_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_stable_profile(t, "c24", C24, {}, {.By_Less})
}

// read-fonts' Subrs entries: 24 bytes, not Copy.
@(test)
port__sort_stable__non_copy_24_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_stable_profile(t, "n24", N24, {not_copy = true}, {.By_Less})
}

// 128 bytes: the stack scratch holds 32, so the scratch comes from the heap.
@(test)
port__sort_stable__copy_128_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_stable_profile(t, "c128", C128, {}, {.By_Less})
}

// 130,000 elements of 128 bytes: past 8 MB the scratch holds only part of the
// input, and lazy runs merge early.
@(test)
port__sort_stable__a_scratch_shorter_than_the_input_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/sort_stable.golden")
	data, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "could not read %s: %v", path, os.error_string(err)) {
		return
	}
	defer delete(data)
	text := string(data)
	checked := 0
	for line in strings.split_lines_iterator(&text) {
		defer free_all(context.temp_allocator)
		f := strings.split(line, "\t", context.temp_allocator)
		if len(f) != 5 || f[0] != "stable_big" || f[1] != "c128" {
			continue
		}
		di := -1
		for dist, i in dists {
			if dist == f[2] {
				di = i
			}
		}
		n, _ := strconv.parse_int(f[3])
		want, _ := strconv.parse_u64(f[4], 16)
		if !testing.expectf(t, di >= 0 && n > 0, "bad row %q", line) {
			continue
		}
		got := stable_hash(C128, {}, di, n, .By_Less)
		testing.expectf(t, got == u32(want), "c128 %s n=%d: differs from Rust", f[2], n)
		checked += 1
	}
	testing.expect_value(t, checked, 5)
}

// read-fonts' `Subrs` sort, `sort_unstable_by_key` on `(u32, Range<usize>)`.
@(test)
port__sort_unstable__non_copy_24_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	rows, ok := load_golden(t, "unstable", &arena)
	if !ok {
		return
	}
	sizes := SIZES
	checked := 0
	for dist, di in dists {
		if dist == "random" {
			continue // where the stable sort gives up, this one sorts on
		}
		want := rows[strings.concatenate({"n24 ", dist}, context.temp_allocator)]
		if !testing.expectf(t, len(want) == len(sizes), "n24 %s: no golden row", dist) {
			continue
		}
		for n, si in sizes {
			testing.expectf(t, unstable_n24_hash(di, n) == want[si], "n24 %s n=%d: differs from Rust", dist, n)
		}
		free_all(context.temp_allocator)
		checked += 1
	}
	testing.expect_value(t, checked, len(dists) - 1)
}

Keyed :: struct {
	key, order: int,
}

// The entry points on plain values, spelled out.
@(test)
port__sort_stable__sorts_stably :: proc(t: ^testing.T) {
	testkit.begin(t)
	v := make([]Keyed, 100, context.temp_allocator)
	for &x, i in v {
		x = {(i * 37) % 5, i}
	}
	testing.expect(t, sort_by_with_data(v, proc(a, b: Keyed, _: rawptr) -> bool {return a.key < b.key}, nil))
	for i in 1 ..< len(v) {
		a, b := v[i - 1], v[i]
		testing.expect(t, a.key < b.key || (a.key == b.key && a.order < b.order))
	}

	w := make([]int, 1000, context.temp_allocator)
	for &x, i in w {
		x = (i * 7919) % 1000
	}
	testing.expect(t, sort_by_with_data(w, proc(a, b: int, _: rawptr) -> bool {return a < b}, nil))
	testing.expect(t, slice.is_sorted(w))

	f := []f64{3, -1, 2.5, 0}
	testing.expect(
		t,
		sort_by_cmp_with_data(f, proc(a, b: f64, _: rawptr) -> slice.Ordering {return total_cmp(a, b)}, nil),
	)
	testing.expect_value(t, f[0], -1)
	testing.expect_value(t, f[3], 3)

	// A comparator that is no order: the slice keeps every element.
	u := make([]int, 64, context.temp_allocator)
	for &x, i in u {
		x = i
	}
	testing.expect(t, !sort_by_with_data(u, proc(a, b: int, _: rawptr) -> bool {return (a + b) % 3 == 0}, nil))
	seen: [64]bool
	for x in u {
		seen[x] = true
	}
	for s in seen {
		testing.expect(t, s)
	}

	empty: struct{}
	zs := []struct{}{empty, empty}
	testing.expect(t, sort_by_with_data(zs, proc(a, b: struct{}, _: rawptr) -> bool {return false}, nil))
}
