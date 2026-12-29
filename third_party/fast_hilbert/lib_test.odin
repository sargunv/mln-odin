#+test
#+private file
package mln_third_party_fast_hilbert

import "core:fmt"
import "core:hash"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// From 2D to 1D
// 4 bits => 4 bits
@(rodata)
lut_sxy2sh := [16]u8{4, 1, 11, 2, 0, 15, 5, 6, 10, 9, 3, 12, 14, 7, 13, 8}

// From 1D to 2D
// 4 bits => 4 bits
@(rodata)
lut_sh2sxy := [16]u8 {
	0b0100,
	0b0001,
	0b0011,
	0b1010,
	0b0000,
	0b0110,
	0b0111,
	0b1101,
	0b1111,
	0b1001,
	0b1000,
	0b0010,
	0b1011,
	0b1110,
	0b1100,
	0b0101,
}

@(test)
port__lib__tests__gen_lut3_sxxxyyy :: proc(t: ^testing.T) {
	testkit.begin(t)
	// State 0, 1, 2, 3
	lut_3: [256]u8
	for input_index in 0 ..= 255 {
		input := u8(input_index)
		state: u8 = (input & 0b1100_0000) >> 4
		result: u8 = 0
		x_mask: u8 = 0b0010_0000
		y_mask: u8 = 0b0000_0100
		for i in uint(0) ..< 3 {
			idx := state | (input & x_mask) >> (4 - i) | (input & y_mask) >> (2 - i)
			r := lut_sxy2sh[idx]
			// Override State
			state = r & 0b1100
			result = (result & 0b0011_1111) | (state << 4)
			// Dx Dy
			result = (result & ~(u8(0b0011_0000) >> (i * 2))) | ((r & 0b0011) << ((2 - i) * 2))
			x_mask >>= 1
			y_mask >>= 1
		}
		lut_3[input] = result
	}
	fmt.println(lut_3)
}

@(test)
port__lib__tests__gen_lut3_shhh :: proc(t: ^testing.T) {
	testkit.begin(t)
	// State 0, 1, 2, 3
	lut_3: [256]u8
	for input_index in 0 ..= 255 {
		input := u8(input_index)
		state: u8 = (input & 0b1100_0000) >> 6
		result: u8 = 0
		h_mask: u8 = 0b0011_0000
		for i in uint(0) ..< 3 {
			idx := (state << 2) | (input & h_mask) >> (4 - (i * 2))
			r := lut_sh2sxy[idx]
			// Override State
			state = (r & 0b1100) >> 2
			x := (r & 0b10) >> 1
			y := r & 0b1
			// Set state
			result = (result & 0b0011_1111) | (state << 6)
			result = (result & ~(u8(0b0010_0000) >> i)) | (x << (5 - i))
			result = (result & ~(u8(0b0000_0100) >> i)) | (y << (2 - i))
			h_mask >>= 2
		}
		lut_3[input] = result
	}
	fmt.println(lut_3)
}

@(test)
port__lib__tests__hilbert_and_rev :: proc(t: ^testing.T) {
	testkit.begin(t)
	order := 4
	max_ := 1 << uint(order * 2)
	for h in 0 ..< max_ {
		x, y := h2xy(u64(h), u8(order))
		res_h := xy2h(x, y, u8(order))
		testing.expect_value(t, u64(h), res_h)
	}
}

@(test)
port__lib__tests__h2xy_two_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	for h in 0 ..< 8 {
		rx, ry := h2xy(u64(h), 2)
		h_cmp := xy2h(rx, ry, 2)
		testing.expect_value(t, h, int(h_cmp))
	}
}

// The kind of testdata/cases.tsv row a test checks.
Row_Kind :: enum {
	Xy2h,
	H2xy,
}

// FNV-1a 64's initial hash.
FNV_OFFSET_BASIS :: u64(0xcbf29ce484222325)

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// The unsigned integers of `fields`, parsed as decimal; false on a malformed
// field or one past `max_value`.
parse_fields :: proc(fields: []string, out: []u64, max_value: []u64) -> bool {
	if len(fields) != len(out) {
		return false
	}
	for field, i in fields {
		v, ok := strconv.parse_u64_of_base(field, 10)
		if !ok || v > max_value[i] {
			return false
		}
		out[i] = v
	}
	return true
}

// Replays the rows of kind `kind` of testdata/cases.tsv through this package
// and compares the results with the oracle's exactly.
check_cases :: proc(t: ^testing.T, kind: Row_Kind) {
	path := testkit.package_file("testdata/cases.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	text := string(data)
	checked := 0
	mismatches := 0
	line_no := 0
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		if len(fields) != 6 {
			testing.expectf(t, false, "%s:%d: malformed row %q", path, line_no, row)
			continue
		}
		v: [4]u64
		switch fields[0] {
		case "xy2h":
			if !parse_fields(fields[2:], v[:], {u64(max(u32)), u64(max(u32)), u64(max(u8)), max(u64)}) {
				testing.expectf(t, false, "%s:%d: malformed row %q", path, line_no, row)
				continue
			}
			if kind != .Xy2h {
				continue
			}
			checked += 1
			h := xy2h(u32(v[0]), u32(v[1]), u8(v[2]))
			if h != v[3] {
				mismatches += 1
				if mismatches <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"%s:%d (%s): xy2h(%d, %d, %d) = %d, want %d",
						path,
						line_no,
						fields[1],
						v[0],
						v[1],
						v[2],
						h,
						v[3],
					)
				}
			}
		case "h2xy":
			if !parse_fields(fields[2:], v[:], {max(u64), u64(max(u8)), u64(max(u32)), u64(max(u32))}) {
				testing.expectf(t, false, "%s:%d: malformed row %q", path, line_no, row)
				continue
			}
			if kind != .H2xy {
				continue
			}
			checked += 1
			x, y := h2xy(v[0], u8(v[1]))
			if u64(x) != v[2] || u64(y) != v[3] {
				mismatches += 1
				if mismatches <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"%s:%d (%s): h2xy(%d, %d) = (%d, %d), want (%d, %d)",
						path,
						line_no,
						fields[1],
						v[0],
						v[1],
						x,
						y,
						v[2],
						v[3],
					)
				}
			}
		case:
			testing.expectf(t, false, "%s:%d: unknown row kind %q", path, line_no, fields[0])
		}
	}
	testing.expectf(t, mismatches == 0, "%d of %d rows differ from fast_hilbert", mismatches, checked)
	testing.expectf(t, checked > 0, "%s has no %v rows", path, kind)
}

@(test)
port__lib__xy2h_matches_fast_hilbert :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_cases(t, .Xy2h)
}

@(test)
port__lib__h2xy_matches_fast_hilbert :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_cases(t, .H2xy)
}

// Hashes every result over each order's whole grid, as the oracle does, and
// compares the hashes with testdata/exhaustive.tsv.
@(test)
port__lib__whole_grids_match_fast_hilbert :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/exhaustive.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	text := string(data)
	checked := 0
	line_no := 0
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		if len(fields) != 3 {
			testing.expectf(t, false, "%s:%d: malformed row %q", path, line_no, row)
			continue
		}
		order, order_ok := strconv.parse_u64_of_base(fields[0], 10)
		want_xy2h, xy2h_ok := strconv.parse_u64_of_base(fields[1], 16)
		want_h2xy, h2xy_ok := strconv.parse_u64_of_base(fields[2], 16)
		if !order_ok || !xy2h_ok || !h2xy_ok || order > 16 {
			testing.expectf(t, false, "%s:%d: malformed row %q", path, line_no, row)
			continue
		}
		checked += 1
		side := u32(1) << uint(order)
		got_xy2h := FNV_OFFSET_BASIS
		for x in 0 ..< side {
			for y in 0 ..< side {
				h := transmute([8]u8)u64le(xy2h(x, y, u8(order)))
				got_xy2h = hash.fnv64a(h[:], got_xy2h)
			}
		}
		got_h2xy := FNV_OFFSET_BASIS
		for h in 0 ..< u64(side) * u64(side) {
			x, y := h2xy(h, u8(order))
			x_bytes := transmute([4]u8)u32le(x)
			y_bytes := transmute([4]u8)u32le(y)
			got_h2xy = hash.fnv64a(x_bytes[:], got_h2xy)
			got_h2xy = hash.fnv64a(y_bytes[:], got_h2xy)
		}
		testing.expectf(
			t,
			got_xy2h == want_xy2h,
			"%s:%d: xy2h over order %d hashes to %016x, want %016x",
			path,
			line_no,
			order,
			got_xy2h,
			want_xy2h,
		)
		testing.expectf(
			t,
			got_h2xy == want_h2xy,
			"%s:%d: h2xy over order %d hashes to %016x, want %016x",
			path,
			line_no,
			order,
			got_h2xy,
			want_h2xy,
		)
	}
	testing.expectf(t, checked > 0, "%s has no rows", path)
}
