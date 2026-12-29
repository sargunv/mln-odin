#+test
#+private file
package mln_support

import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// Each golden hash covers, for one element profile, key distribution and
// length, the sequence of (a, b) pairs that the oracle's sort passed its
// comparator (by original index) and the final order of the original indices.
// The inputs are rebuilt bit for bit from their seeds (testdata/README.md).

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
C88 :: struct {
	key:  u64,
	idx:  u64,
	_pad: [9]u64,
}
C128 :: struct {
	key:  u64,
	idx:  u64,
	_pad: [14]u64,
}
#assert(size_of(C8) == 8 && size_of(C16) == 16 && size_of(C24) == 24 && size_of(C88) == 88 && size_of(C128) == 128)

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
	10000,
	20000,
}

isqrt :: proc(n: u64) -> u64 {
	r := u64(0)
	for (r + 1) * (r + 1) <= n {
		r += 1
	}
	return r
}

// The oracle's keys. Returns temp memory.
make_keys :: proc(dist_index, n: int) -> []u64 {
	r := Rng{0x5EED_1000 ~ (u64(dist_index) << 32) ~ u64(n)}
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
		case "equal", "adversary":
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

@(thread_local)
current_adversary: ^Adversary

Api :: enum {
	By_Key,
	By_Cmp,
	By,
	By_With_Data,
}

// Sorts one input as the oracle did and returns the folded hash.
sort_hash :: proc($E: typeid, elem: Sort_Element, dist_index, n: int, api: Api) -> u32 {
	v := make_elements(E, make_keys(dist_index, n))
	recorded = FNV_OFFSET
	if dists[dist_index] == "adversary" {
		adversary := adversary_make(n)
		sort_unstable_by_cmp_with_data(v, proc(a, b: E, data: rawptr) -> slice.Ordering {
				record(u32(a.idx))
				record(u32(b.idx))
				return adversary_cmp((^Adversary)(data), int(a.idx), int(b.idx))
			}, &adversary, elem)
	} else {
		switch api {
		case .By_Key:
			sort_unstable_by_key(v, proc(e: E) -> u64 {
					record(u32(e.idx))
					return u64(e.key)
				}, elem)
		case .By_Cmp:
			sort_unstable_by_cmp(v, proc(a, b: E) -> slice.Ordering {
					record(u32(a.idx))
					record(u32(b.idx))
					return slice.cmp(a.key, b.key)
				}, elem)
		case .By:
			sort_unstable_by(v, proc(a, b: E) -> bool {
					record(u32(a.idx))
					record(u32(b.idx))
					return a.key < b.key
				}, elem)
		case .By_With_Data:
			calls := 0
			sort_unstable_by_with_data(v, proc(a, b: E, data: rawptr) -> bool {
					(^int)(data)^ += 1
					record(u32(a.idx))
					record(u32(b.idx))
					return a.key < b.key
				}, &calls, elem)
		}
	}
	h := recorded
	for e in v {
		fnv_u32(&h, u32(e.idx))
	}
	return fold(h)
}

select_hash :: proc($E: typeid, elem: Sort_Element, dist_index, n: int) -> u32 {
	h := FNV_OFFSET
	if n == 0 {
		return fold(h)
	}
	for index in ([4]int{0, n / 3, n / 2, n - 1}) {
		v := make_elements(E, make_keys(dist_index, n))
		recorded = h
		ok: bool
		if dists[dist_index] == "adversary" {
			adversary := adversary_make(n)
			current_adversary = &adversary
			ok = select_nth_unstable_by_cmp(v, index, proc(a, b: E) -> slice.Ordering {
					record(u32(a.idx))
					record(u32(b.idx))
					return adversary_cmp(current_adversary, int(a.idx), int(b.idx))
				}, elem)
			current_adversary = nil
		} else {
			ok = select_nth_unstable_by_key(v, index, proc(e: E) -> u64 {
					record(u32(e.idx))
					return u64(e.key)
				}, elem)
		}
		assert(ok)
		h = recorded
		for e in v {
			fnv_u32(&h, u32(e.idx))
		}
	}
	return fold(h)
}

// The golden hashes of one row kind ("sort" or "select"), by "<profile>
// <dist>", in temp memory.
load_golden :: proc(t: ^testing.T, kind: string) -> (rows: map[string][]u32, ok: bool) {
	path := testkit.package_file("testdata/sort_unstable.golden")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	rows = make(map[string][]u32, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		f := strings.split(line, "\t", context.temp_allocator)
		if len(f) != 4 || f[0] != kind {
			continue
		}
		fields := strings.fields(f[3], context.temp_allocator)
		hashes := make([]u32, len(fields), context.temp_allocator)
		for x, i in fields {
			v, _ := strconv.parse_u64(x, 16)
			hashes[i] = u32(v)
		}
		rows[strings.concatenate({f[1], " ", f[2]}, context.temp_allocator)] = hashes
	}
	return rows, true
}

check_sort_profile :: proc(t: ^testing.T, profile: string, $E: typeid, elem: Sort_Element, apis: []Api) {
	rows, ok := load_golden(t, "sort")
	if !ok {
		return
	}
	sizes := SIZES
	for dist, di in dists {
		want, found := rows[strings.concatenate({profile, " ", dist}, context.temp_allocator)]
		if !testing.expectf(t, found && len(want) == len(sizes), "%s %s: no golden row", profile, dist) {
			continue
		}
		for n, si in sizes {
			for api in apis {
				got := sort_hash(E, elem, di, n, api)
				testing.expectf(
					t,
					got == want[si],
					"%s %s n=%d (%v): tie order or comparisons differ from Rust",
					profile,
					dist,
					n,
					api,
				)
			}
		}
	}
}

// Plain values of 8 bytes: the sorting networks and the Lomuto partition.
@(test)
port__sort_unstable__copy_8_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_sort_profile(t, "c8", C8, {}, {.By_Key, .By_Cmp, .By, .By_With_Data})
}

// Not Copy, 8 bytes: the general small sort with `sort8_stable`.
@(test)
port__sort_unstable__non_copy_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_sort_profile(t, "n8", C8, {not_copy = true}, {.By_Key})
}

// Not Freeze (a `Cell` inside): the insertion-sort fallback up to 16.
@(test)
port__sort_unstable__non_freeze_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_sort_profile(t, "f8", C8, {not_freeze = true}, {.By_Key})
}

// Copy, 16 bytes: the general small sort with `sort8_stable`.
@(test)
port__sort_unstable__copy_16_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_sort_profile(t, "c16", C16, {}, {.By_Key, .By_Cmp})
}

// Copy, 24 bytes: the general small sort with `sort4_stable`.
@(test)
port__sort_unstable__copy_24_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_sort_profile(t, "c24", C24, {}, {.By_Key})
}

// Copy, 88 bytes: too big for the general small sort's stack scratch.
@(test)
port__sort_unstable__copy_88_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_sort_profile(t, "c88", C88, {}, {.By_Key})
}

// Plain values of 128 bytes: the Hoare partition.
@(test)
port__sort_unstable__copy_128_byte_elements_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_sort_profile(t, "c128", C128, {}, {.By_Key})
}

// `select_nth_unstable_by_key` at 0, n/3, n/2 and n-1, with Lomuto (8-byte)
// and Hoare (128-byte) partitions.
@(test)
port__sort_unstable__select_nth_unstable_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, ok := load_golden(t, "select")
	if !ok {
		return
	}
	sizes := SIZES
	for dist, di in dists {
		want8 := rows[strings.concatenate({"c8 ", dist}, context.temp_allocator)]
		want128 := rows[strings.concatenate({"c128 ", dist}, context.temp_allocator)]
		if !testing.expectf(t, len(want8) == len(sizes) && len(want128) == len(sizes), "%s: no golden row", dist) {
			continue
		}
		for n, si in sizes {
			testing.expectf(t, select_hash(C8, {}, di, n) == want8[si], "c8 %s n=%d: differs from Rust", dist, n)
			testing.expectf(t, select_hash(C128, {}, di, n) == want128[si], "c128 %s n=%d: differs from Rust", dist, n)
		}
	}
}

Keyed :: struct {
	key, order: int,
}

// The entry points on plain values, spelled out.
@(test)
port__sort_unstable__sorts_and_selects :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Up to 20 elements are sorted by insertion, which keeps ties.
	v := []Keyed{{2, 0}, {1, 1}, {2, 2}, {1, 3}}
	sort_unstable_by(v, proc(a, b: Keyed) -> bool {return a.key < b.key})
	testing.expect_value(t, v[0], Keyed{1, 1})
	testing.expect_value(t, v[1], Keyed{1, 3})
	testing.expect_value(t, v[2], Keyed{2, 0})

	w := make([]int, 1000, context.temp_allocator)
	for &x, i in w {
		x = (i * 7919) % 1000
	}
	sort_unstable(w)
	testing.expect(t, slice.is_sorted(w))
	testing.expect_value(t, w[0], 0)
	testing.expect_value(t, w[999], 999)

	f := []f64{3, -1, 2.5, 0}
	sort_unstable_by_cmp(f, proc(a, b: f64) -> slice.Ordering {return total_cmp(a, b)})
	testing.expect_value(t, f[0], -1)
	testing.expect_value(t, f[3], 3)

	u := make([]int, 100, context.temp_allocator)
	for &x, i in u {
		x = 99 - i
	}
	less :: proc(a, b: int) -> bool {return a < b}
	testing.expect(t, select_nth_unstable_by(u, 10, less))
	testing.expect_value(t, u[10], 10)
	for x in u[:10] {
		testing.expect(t, x < 10)
	}
	for x in u[11:] {
		testing.expect(t, x > 10)
	}
	testing.expect(t, select_nth_unstable_by(u, 99, less))
	testing.expect_value(t, u[99], 99)
	testing.expect(t, !select_nth_unstable_by(u, 100, less))
	testing.expect(t, !select_nth_unstable_by(u, -1, less))
	testing.expect(t, !select_nth_unstable_by(u[:0], 0, less))

	// The order comes from the captures.
	rank := make([]int, 100, context.temp_allocator)
	for &r, i in rank {
		r = (i * 37) % 100
	}
	by_rank :: proc(a, b: int, data: rawptr) -> bool {
		rank := (^[]int)(data)^
		return rank[a] < rank[b]
	}
	testing.expect(t, select_nth_unstable_by_with_data(u, 50, by_rank, &rank))
	testing.expect_value(t, rank[u[50]], 50)
	for x in u[:50] {
		testing.expect(t, rank[x] < 50)
	}

	// `Sort_Element` overrides Odin's layout.
	s := make([]Keyed, 64, context.temp_allocator)
	for &x, i in s {
		x = {i % 3, i}
	}
	sort_unstable_by_key(s, proc(k: Keyed) -> int {return k.key}, {size = 48, not_copy = true})
	testing.expect(t, slice.is_sorted_by(s, proc(a, b: Keyed) -> bool {return a.key < b.key}))

	empty: struct{}
	zs := []struct{}{empty, empty}
	sort_unstable_by(zs, proc(a, b: struct{}) -> bool {return false})
}
