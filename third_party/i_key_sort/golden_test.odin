#+test
#+private file
package mln_third_party_i_key_sort

// Makes the records of every case of testdata/sort.txt (testdata/README.md),
// sorts them with this package's public procs, and compares their order with the
// oracle's, ties included.

import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// At most this many mismatches are reported.
MAX_REPORTED :: 20

EXT_U32 :: [5]u32{0, 1, 2, max(u32) - 1, max(u32)}
EXT_I32 :: [7]i32{min(i32), min(i32) + 1, -1, 0, 1, max(i32) - 1, max(i32)}
EXT_USIZE :: [5]int{0, 1, 1 << 62, max(int) - 1, max(int)}

Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	x := r.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	r.state = x
	return x
}

Spec_Kind :: enum u8 {
	Id,
	Ext,
	Range,
}

// A field's generator: the record's position, an edge value, or
// `lo + next() % span` (span 0: the type's full range).
Spec :: struct {
	kind: Spec_Kind,
	lo:   i64,
	span: u64,
}

spec_parse :: proc(text: string) -> (s: Spec, ok: bool) {
	switch text {
	case "id":
		return {kind = .Id}, true
	case "ext":
		return {kind = .Ext}, true
	}
	colon := strings.index_byte(text, ':')
	if colon < 0 {
		return
	}
	lo := strconv.parse_i64_of_base(text[:colon], 10) or_return
	span := strconv.parse_u64_of_base(text[colon + 1:], 10) or_return
	return {kind = .Range, lo = lo, span = span}, true
}

// The `lo + next() % span` of a range spec. The sum wraps.
spec_range_value :: proc(s: Spec, rng: ^Rng) -> u64 {
	return u64(s.lo) + rng_next(rng) % s.span
}

spec_u32 :: proc(s: Spec, rng: ^Rng, i: int) -> u32 {
	ext := EXT_U32
	switch s.kind {
	case .Id:
		return u32(i)
	case .Ext:
		return ext[rng_next(rng) % len(ext)]
	case .Range:
		if s.span == 0 {
			return u32(rng_next(rng) & 0xffff_ffff)
		}
		return u32(spec_range_value(s, rng) & 0xffff_ffff)
	}
	return 0
}

spec_i32 :: proc(s: Spec, rng: ^Rng, i: int) -> i32 {
	ext := EXT_I32
	switch s.kind {
	case .Id:
		return i32(i)
	case .Ext:
		return ext[rng_next(rng) % len(ext)]
	case .Range:
		if s.span == 0 {
			return i32(u32(rng_next(rng) & 0xffff_ffff))
		}
		return i32(u32(spec_range_value(s, rng) & 0xffff_ffff))
	}
	return 0
}

// An `int` field, which the oracle keeps below 2^63.
spec_usize :: proc(s: Spec, rng: ^Rng, i: int) -> int {
	ext := EXT_USIZE
	switch s.kind {
	case .Id:
		return i
	case .Ext:
		return ext[rng_next(rng) % len(ext)]
	case .Range:
		if s.span == 0 {
			return int(rng_next(rng) >> 1)
		}
		return int(spec_range_value(s, rng) & (max(u64) >> 1))
	}
	return 0
}

// The oracle's `Rec`: 16 bytes, as i_overlay's segments and line marks.
Rec :: struct {
	a:  u32,
	b:  i32,
	c:  i32,
	id: u32,
}

// The oracle's `Mark`: the shape of i_overlay's `End` and `Line_Mark`.
Mark :: struct {
	index: int,
	x:     i32,
	y:     i32,
}

// The oracle's `Link`: 32 bytes.
Link :: struct {
	p:  int,
	q:  int,
	r:  int,
	id: int,
}

#assert(size_of(Rec) == 16)
#assert(size_of(Mark) == 16)
#assert(size_of(Link) == 32)

rec_a :: proc(r: ^Rec) -> u32 {return r.a}
rec_b :: proc(r: ^Rec) -> i32 {return r.b}
rec_c :: proc(r: ^Rec) -> i32 {return r.c}
rec_cmp_a :: proc(x, y: ^Rec) -> slice.Ordering {return slice.cmp(x.a, y.a)}
mark_index :: proc(m: ^Mark) -> int {return m.index}
mark_x :: proc(m: ^Mark) -> i32 {return m.x}
mark_y :: proc(m: ^Mark) -> i32 {return m.y}
mark_cmp_x :: proc(a, b: ^Mark) -> slice.Ordering {return slice.cmp(a.x, b.x)}
link_p :: proc(l: ^Link) -> int {return l.p}
link_q :: proc(l: ^Link) -> int {return l.q}
link_cmp_r :: proc(a, b: ^Link) -> slice.Ordering {return slice.cmp(a.r, b.r)}

fnv :: proc(ids: []u64) -> u64 {
	h := u64(0xcbf2_9ce4_8422_2325)
	for id in ids {
		for i in 0 ..< 8 {
			h ~= (id >> uint(8 * i)) & 0xff
			h *= 0x0000_0100_0000_01b3
		}
	}
	return h
}

// The scratch buffers the oracle reuses across its cases.
Buffers :: struct {
	rec:  [dynamic]Rec,
	mark: [dynamic]Mark,
}

// Generates and sorts one case's records; returns their ids in sorted order
// (from `context.allocator`), or ok = false for an unknown API or malformed
// specs.
run_case :: proc(api: string, seed: u64, n: int, specs: []Spec, buffers: ^Buffers) -> (ids: []u64, ok: bool) {
	rng := Rng{seed}
	ids = make([]u64, n)
	switch api {
	case "tk_rec", "tkb_rec", "tkc_rec", "tkcb_rec":
		if len(specs) != 4 {
			delete(ids)
			return nil, false
		}
		v := make([]Rec, n)
		defer delete(v)
		for &r, i in v {
			r.a = spec_u32(specs[0], &rng, i)
			r.b = spec_i32(specs[1], &rng, i)
			r.c = spec_i32(specs[2], &rng, i)
			r.id = spec_u32(specs[3], &rng, i)
		}
		switch api {
		case "tk_rec":
			sort_by_two_keys(v, rec_a, rec_b)
		case "tkb_rec":
			sort_by_two_keys_and_buffer(v, &buffers.rec, rec_a, rec_b)
		case "tkc_rec":
			sort_by_two_keys_then_by(v, rec_b, rec_c, rec_cmp_a)
		case "tkcb_rec":
			sort_by_two_keys_then_by_and_buffer(v, &buffers.rec, rec_b, rec_c, rec_cmp_a)
		}
		for r, i in v {
			ids[i] = u64(r.id)
		}
	case "tk_mark", "okc_mark", "okcb_mark":
		if len(specs) != 3 {
			delete(ids)
			return nil, false
		}
		v := make([]Mark, n)
		defer delete(v)
		for &m, i in v {
			m.index = spec_usize(specs[0], &rng, i)
			m.x = spec_i32(specs[1], &rng, i)
			m.y = spec_i32(specs[2], &rng, i)
		}
		switch api {
		case "tk_mark":
			sort_by_two_keys(v, mark_x, mark_y)
			for m, i in v {
				ids[i] = u64(m.index)
			}
		case "okc_mark":
			sort_by_one_key_then_by(v, mark_index, mark_cmp_x)
			for m, i in v {
				ids[i] = u64(m.y)
			}
		case "okcb_mark":
			sort_by_one_key_then_by_and_buffer(v, &buffers.mark, mark_index, mark_cmp_x)
			for m, i in v {
				ids[i] = u64(m.y)
			}
		}
	case "tkc_link":
		if len(specs) != 4 {
			delete(ids)
			return nil, false
		}
		v := make([]Link, n)
		defer delete(v)
		for &l, i in v {
			l.p = spec_usize(specs[0], &rng, i)
			l.q = spec_usize(specs[1], &rng, i)
			l.r = spec_usize(specs[2], &rng, i)
			l.id = spec_usize(specs[3], &rng, i)
		}
		sort_by_two_keys_then_by(v, link_p, link_q, link_cmp_r)
		for l, i in v {
			ids[i] = u64(l.id)
		}
	case:
		delete(ids)
		return nil, false
	}
	return ids, true
}

@(test)
port__sort__golden_cases :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/sort.txt")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}

	buffers: Buffers
	buffers.rec = make([dynamic]Rec)
	buffers.mark = make([dynamic]Mark)
	defer delete(buffers.rec)
	defer delete(buffers.mark)

	text := string(data)
	cases, failures := 0, 0
	last_ids: []u64
	defer delete(last_ids)
	last_case := ""
	for line in strings.split_lines_iterator(&text) {
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		fields := strings.fields(line, context.temp_allocator)
		switch fields[0] {
		case "case":
			// case <api> <seed> <n> <spec>... <hash>
			if len(fields) < 6 {
				testing.expectf(t, false, "malformed line: %s", line)
				failures += 1
				continue
			}
			cases += 1
			seed, seed_ok := strconv.parse_u64_of_base(fields[2], 10)
			n, n_ok := strconv.parse_int(fields[3], 10)
			want, want_ok := strconv.parse_u64_of_base(fields[len(fields) - 1], 16)
			specs := make([dynamic]Spec, 0, 4, context.temp_allocator)
			specs_ok := true
			for f in fields[4:len(fields) - 1] {
				s, ok := spec_parse(f)
				specs_ok &&= ok
				append(&specs, s)
			}
			if !seed_ok || !n_ok || !want_ok || !specs_ok {
				testing.expectf(t, false, "malformed line: %s", line)
				failures += 1
				continue
			}
			ids, ok := run_case(fields[1], seed, n, specs[:], &buffers)
			if !ok {
				testing.expectf(t, false, "unknown case: %s", line)
				failures += 1
				continue
			}
			delete(last_ids)
			last_ids = ids
			last_case = line
			got := fnv(ids)
			if got != want {
				failures += 1
				if failures <= MAX_REPORTED {
					testing.expectf(t, false, "%s: order hash %016x, want %016x", line, got, want)
				}
			}
		case "perm":
			want := fields[1:]
			same := len(want) == len(last_ids)
			for w, i in want {
				if !same {
					break
				}
				v, ok := strconv.parse_u64_of_base(w, 10)
				same = ok && v == last_ids[i]
			}
			if !same {
				failures += 1
				if failures <= MAX_REPORTED {
					testing.expectf(t, false, "%s: order %v, want %v", last_case, last_ids, want)
				}
			}
		case:
			testing.expectf(t, false, "malformed line: %s", line)
			failures += 1
		}
	}
	testing.expectf(t, cases == 1152, "%d cases, want 1152", cases)
	testing.expectf(t, failures == 0, "%d mismatches", failures)
}
