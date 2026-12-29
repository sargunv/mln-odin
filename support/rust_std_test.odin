#+test
package mln_support

import "core:io"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
@(require) import "core:sys/posix" // Unix
@(require) import win32 "core:sys/windows" // Windows
import "core:testing"
import "core:time"
import "mln:support/testkit"

// The golden file holds the oracle's exact text, or an FNV-1a-64 hash of its
// outputs over inputs that these tests rebuild bit for bit from their seeds
// (testdata/README.md).

// The random generator and the hash of the package's golden tests: splitmix64
// and FNV-1a-64.

@(private)
Rng :: struct {
	state: u64,
}

@(private)
rng_next :: proc(r: ^Rng) -> u64 {
	r.state += 0x9E37_79B9_7F4A_7C15
	z := r.state
	z = (z ~ (z >> 30)) * 0xBF58_476D_1CE4_E5B9
	z = (z ~ (z >> 27)) * 0x94D0_49BB_1331_11EB
	return z ~ (z >> 31)
}

@(private)
rng_below :: proc(r: ^Rng, n: u64) -> u64 {
	return rng_next(r) % n
}

@(private)
FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)

@(private)
fnv_bytes :: proc(h: ^u64, b: []u8) {
	for x in b {
		h^ ~= u64(x)
		h^ *= 0x0000_0100_0000_01b3
	}
}

@(private)
fnv_u32 :: proc(h: ^u64, v: u32) {
	v := v
	fnv_bytes(h, ([^]u8)(&v)[:4])
}

@(private)
fnv_u64 :: proc(h: ^u64, v: u64) {
	v := v
	fnv_bytes(h, ([^]u8)(&v)[:8])
}

@(private)
fnv_line :: proc(h: ^u64, s: string) {
	fnv_bytes(h, transmute([]u8)s)
	fnv_bytes(h, {'\n'})
}

// A golden sort hash's 32 bits.
@(private)
fold :: proc(h: u64) -> u32 {
	return u32((h ~ (h >> 32)) & 0xffff_ffff)
}

// The golden rows of one kind, split on tabs after the kind, in temp
// memory.
@(private = "file")
golden_rows :: proc(t: ^testing.T, kind: string) -> [][]string {
	path := testkit.package_file("testdata/rust_std.golden")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	rows := make([dynamic][]string, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		f := strings.split(line, "\t", context.temp_allocator)
		if f[0] == kind {
			append(&rows, f[1:])
		}
	}
	testing.expectf(t, len(rows) > 0, "no %s rows in %s", kind, path)
	return rows[:]
}

@(private = "file")
parse_hex :: proc(s: string) -> u64 {
	v, ok := strconv.parse_u64(s, 16)
	assert(ok)
	return v
}

@(private = "file")
parse_dec :: proc(s: string) -> int {
	v, ok := strconv.parse_int(s, 10)
	assert(ok)
	return v
}

@(private = "file")
Probe :: struct {
	key: u32,
	idx: u32,
}

// The hash of the idx of each element the search in progress probes.
@(thread_local, private = "file")
probed: u64

@(private = "file")
bsearch_hash :: proc(n: int, sorted: bool) -> u64 {
	r := Rng{0x5EED_4000 ~ (u64(sorted) << 32) ~ u64(n)}
	n_keys := max(u64(n) / 3, 1)
	keys := make([]u32, n, context.temp_allocator)
	for &k in keys {
		k = u32(rng_below(&r, n_keys)) * 2
	}
	if sorted {
		slice.sort(keys)
	}
	v := make([]Probe, n, context.temp_allocator)
	for k, i in keys {
		v[i] = {k, u32(i)}
	}
	probed = FNV_OFFSET
	for q in 0 ..= u32(n_keys) * 2 + 1 {
		index, found := binary_search_by(v, q, proc(p: Probe, q: u32) -> slice.Ordering {
			fnv_u32(&probed, p.idx)
			return slice.cmp(p.key, q)
		})
		fnv_u32(&probed, u32(found))
		fnv_u32(&probed, u32(index))
	}
	return probed
}

// Which of several equal elements the searches find, where one of an unsorted
// slice ends, and every element it probes on the way.
@(test)
port__binary_search__binary_search_by_probes_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in golden_rows(t, "bsearch") {
		n := parse_dec(row[1])
		got := bsearch_hash(n, row[0] == "sorted")
		testing.expectf(t, got == parse_hex(row[2]), "%s n=%d: probes or results differ from Rust", row[0], n)
	}
}

@(test)
port__binary_search__finds_and_inserts_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	s := []int{1, 2, 2, 2, 3, 5, 8}
	// The last probed of the equal elements, not the first.
	index, found := binary_search(s, 2)
	testing.expect_value(t, index, 3)
	testing.expect(t, found)
	index, found = binary_search(s, 4)
	testing.expect_value(t, index, 5)
	testing.expect(t, !found)
	index, found = binary_search(s, 9)
	testing.expect_value(t, index, 7)
	testing.expect(t, !found)
	index, found = binary_search([]int{}, 1)
	testing.expect_value(t, index, 0)
	testing.expect(t, !found)

	pairs := []Probe{{1, 10}, {3, 11}, {3, 12}, {7, 13}}
	index, found = binary_search_by_key(pairs, u32(7), proc(p: Probe) -> u32 {return p.key})
	testing.expect_value(t, index, 3)
	testing.expect(t, found)
	index, found = binary_search_by_key(pairs, u32(0), proc(p: Probe) -> u32 {return p.key})
	testing.expect_value(t, index, 0)
	testing.expect(t, !found)

}

// Every character's class against the oracle's ranges.
@(test)
port__str__char_predicates_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Pred :: struct {
		name: string,
		f:    proc "contextless" (c: rune) -> bool,
	}
	preds := [?]Pred{{"alphabetic", is_alphabetic}, {"alphanumeric", is_alphanumeric}, {"whitespace", is_whitespace}}
	rows := golden_rows(t, "class")
	want := make([]bool, 0x110000, context.temp_allocator)
	for p in preds {
		slice.fill(want, false)
		for row in rows {
			if row[0] == p.name {
				for c in parse_hex(row[1]) ..= parse_hex(row[2]) {
					want[c] = true
				}
			}
		}
		mismatches := 0
		for c in rune(0) ..= 0x10ffff {
			if c >= 0xd800 && c <= 0xdfff {
				continue
			}
			if p.f(c) != want[c] {
				if mismatches < 5 {
					testing.expectf(t, false, "%s(U+%04X) is %v; Rust says %v", p.name, c, p.f(c), want[c])
				}
				mismatches += 1
			}
		}
		testing.expectf(t, mismatches == 0, "%s: %d chars differ from Rust", p.name, mismatches)
	}
	// Past char's range, and surrogates, nothing holds.
	for c in ([?]rune{0xd800, 0xdfff, 0x110000, -1, max(rune)}) {
		testing.expect(t, !is_alphabetic(c) && !is_alphanumeric(c))
		testing.expect(t, !is_whitespace(c))
	}
}

// `char::escape_debug` of every char.
@(test)
port__rust_fmt__char_escape_debug_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	for row in golden_rows(t, "char_escape_debug") {
		block := rune(parse_hex(row[0]))
		h := FNV_OFFSET
		for c in block * 4096 ..< (block + 1) * 4096 {
			if c >= 0xd800 && c <= 0xdfff {
				continue
			}
			strings.builder_reset(&b)
			write_rust_escape_debug_rune(&b, c)
			fnv_line(&h, strings.to_string(b))
		}
		testing.expectf(t, h == parse_hex(row[1]), "chars U+%04X..: escape_debug differs from Rust", block * 4096)
	}
}

// A surrogate prints as U+FFFD, and the str and char Debug forms escape only
// their own quote.
@(test)
port__rust_fmt__debug_forms_keep_their_quoting :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	write_rust_escape_debug_rune(&b, 0xd800)
	testing.expect_value(t, strings.to_string(b), "\ufffd")
	strings.builder_reset(&b)
	write_rust_debug_str(&b, "a\xffb") // not UTF-8
	testing.expect_value(t, strings.to_string(b), "\"a\ufffdb\"")
	strings.builder_reset(&b)
	write_rust_debug_str(&b, "'\"\u0301")
	testing.expect_value(t, strings.to_string(b), `"'\"\u{301}"`)
	strings.builder_reset(&b)
	write_rust_debug_rune(&b, '\'')
	testing.expect_value(t, strings.to_string(b), `'\''`)
}

@(test)
port__path__path_join_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in golden_rows(t, "path") {
		got := path_join(row[0], row[1], context.temp_allocator)
		testing.expectf(t, got == row[2], "%q join %q: got %q, Rust %q", row[0], row[1], got, row[2])
	}
}

// Whether the golden files hold what this system makes of `path`: they are of
// Unix, and Windows reads `//a/a` as a share.
golden_path_is_native :: proc(path: string) -> bool {
	return ODIN_OS != .Windows || len(path_root(path)) <= 1
}

// Every text of up to five of `/`, `.` and `a`, and some names.
@(test)
port__path__path_parts_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `-` in the golden file is a result that is not ok.
	expect_part :: proc(t: ^testing.T, path, what: string, part: string, ok: bool, want: string) {
		testing.expectf(
			t,
			ok == (want != "-") && part == (want if ok else ""),
			"%q %s: got %q, %v, Rust %q",
			path,
			what,
			part,
			ok,
			want,
		)
	}
	rows := golden_rows(t, "path_parts")
	testing.expect_value(t, len(rows), 376)
	for row in rows {
		if !golden_path_is_native(row[0]) {
			continue
		}
		name, has_name := path_file_name(row[0])
		expect_part(t, row[0], "file name", name, has_name, row[1])
		stem, has_stem := path_file_stem(row[0])
		expect_part(t, row[0], "file stem", stem, has_stem, row[2])
		extension, has_extension := path_extension(row[0])
		expect_part(t, row[0], "extension", extension, has_extension, row[3])
		json := path_with_extension(row[0], "json", context.temp_allocator)
		testing.expectf(t, json == row[4], "%q with json: got %q, Rust %q", row[0], json, row[4])
		none := path_with_extension(row[0], "", context.temp_allocator)
		testing.expectf(t, none == row[5], "%q without: got %q, Rust %q", row[0], none, row[5])
	}
}

// The parents of the paths above, and whether each two of them are equal.
@(test)
port__path__parents_and_equality_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := golden_rows(t, "path_parent")
	testing.expect_value(t, len(rows), 376)
	h := FNV_OFFSET
	for row in rows {
		parent, ok := path_parent(row[0])
		// `-` in the golden file is a result that is not ok.
		testing.expectf(
			t,
			!golden_path_is_native(row[0]) || ok == (row[1] != "-") && parent == (row[1] if ok else ""),
			"%q: got %q, %v, Rust %q",
			row[0],
			parent,
			ok,
			row[1],
		)
		for other in rows {
			fnv_u32(&h, u32(path_equal(row[0], other[0])))
		}
	}
	for row in golden_rows(t, "path_equal") {
		testing.expect_value(t, len(rows) * len(rows), int(parse_dec(row[0])))
		// The hash is over every pair, so also over those that Windows reads otherwise.
		testing.expect(t, ODIN_OS == .Windows || h == parse_hex(row[1]))
	}
}

@(test)
port__duration__as_secs_f32_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in golden_rows(t, "as_secs_f32") {
		got := duration_as_secs_f32(time.Duration(parse_dec(row[0])))
		testing.expectf(t, u64(transmute(u32)got) == parse_hex(row[1]), "%s ns: got %v, Rust %s", row[0], got, row[1])
	}
	rows := golden_rows(t, "as_secs_f32_random")
	testing.expect_value(t, len(rows), 1)
	r := Rng{0x5EED_6000}
	h := FNV_OFFSET
	for _ in 0 ..< parse_dec(rows[0][0]) {
		bits := rng_next(&r)
		fnv_u32(&h, transmute(u32)duration_as_secs_f32(time.Duration(bits >> (1 + rng_below(&r, 63)))))
	}
	testing.expect_value(t, h, parse_hex(rows[0][1]))
}

// The OS's text and code, as `io::Error`'s `Display` prints them.
@(test)
port__io_error__os_errors_print_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	for row in golden_rows(t, "os_error") {
		code := i32(parse_dec(row[0]))
		strings.builder_reset(&b)
		write_rust_os_error(&b, code)
		when ODIN_OS == .Darwin {
			// The golden text is macOS's C library's.
			testing.expectf(
				t,
				strings.to_string(b) == row[1],
				"code %d: got %q, Rust %q",
				code,
				strings.to_string(b),
				row[1],
			)
		} else {
			testing.expect(
				t,
				strings.has_suffix(strings.to_string(b), row[1][strings.last_index(row[1], " (os error"):]),
			)
		}
		if code != 0 {
			strings.builder_reset(&b)
			write_rust_io_error(&b, os.Platform_Error(code))
			testing.expect(
				t,
				strings.has_suffix(strings.to_string(b), row[1][strings.last_index(row[1], " (os error"):]),
			)
		}
	}

	// The errors core:os folds a code into print as that code.
	Folded :: struct {
		err:  os.Error,
		code: i32,
	}
	when ODIN_OS == .Windows {
		MISSING :: "The system cannot find the file specified. (os error 2)"
		folded := [?]Folded {
			{.Exist, i32(win32.ERROR_ALREADY_EXISTS)},
			{.Not_Exist, i32(win32.ERROR_FILE_NOT_FOUND)},
			{.Timeout, i32(win32.ERROR_TIMEOUT)},
			{.Broken_Pipe, i32(win32.ERROR_BROKEN_PIPE)},
			{.Invalid_File, i32(win32.ERROR_INVALID_HANDLE)},
			{.Is_Dir, i32(win32.ERROR_ACCESS_DENIED)},
			{.Out_Of_Memory, i32(win32.ERROR_NOT_ENOUGH_MEMORY)},
			{io.Error.Permission_Denied, i32(win32.ERROR_ACCESS_DENIED)},
			{io.Error.Unsupported, i32(win32.ERROR_NOT_SUPPORTED)},
		}
	} else {
		MISSING :: "No such file or directory (os error 2)"
		folded := [?]Folded {
			{.Exist, i32(posix.Errno.EEXIST)},
			{.Not_Exist, i32(posix.Errno.ENOENT)},
			{.Timeout, i32(posix.Errno.ETIMEDOUT)},
			{.Broken_Pipe, i32(posix.Errno.EPIPE)},
			{.Invalid_File, i32(posix.Errno.EBADF)},
			{.Is_Dir, i32(posix.Errno.EISDIR)},
			{.Out_Of_Memory, i32(posix.Errno.ENOMEM)},
			{io.Error.Permission_Denied, i32(posix.Errno.EACCES)},
			{io.Error.Unsupported, i32(posix.Errno.ENOSYS)},
		}
	}
	for f in folded {
		strings.builder_reset(&b)
		write_rust_io_error(&b, f.err)
		want := strings.builder_make(context.temp_allocator)
		write_rust_os_error(&want, f.code)
		testing.expectf(t, strings.to_string(b) == strings.to_string(want), "%v: got %q", f.err, strings.to_string(b))
	}

	// What opening a missing file returns.
	dir := testkit.temp_dir(t)
	_, err := os.open(path_join(dir, "missing", context.temp_allocator))
	strings.builder_reset(&b)
	write_rust_io_error(&b, err)
	testing.expect_value(t, strings.to_string(b), MISSING)

	strings.builder_reset(&b)
	write_rust_io_error(&b, nil)
	testing.expect_value(t, strings.to_string(b), "")
}

// The messages of the errors std makes itself.
@(test)
port__io_error__std_messages_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		name: string,
		err:  os.Error,
	}
	cases := [?]Case {
		{"read_exact", io.Error.Unexpected_EOF},
		{"read_exact", io.Error.EOF},
		{"write_all", io.Error.Short_Write},
		{"seek_negative", io.Error.Invalid_Offset},
		{"seek_negative", io.Error.Invalid_Whence},
		{"nul_path", .Invalid_Path},
	}
	rows := golden_rows(t, "io_message")
	b := strings.builder_make(context.temp_allocator)
	for c in cases {
		want: string
		for row in rows {
			if row[0] == c.name {
				want = row[1]
			}
		}
		strings.builder_reset(&b)
		write_rust_io_error(&b, c.err)
		testing.expectf(
			t,
			want != "" && strings.to_string(b) == want,
			"%s (%v): got %q, Rust %q",
			c.name,
			c.err,
			strings.to_string(b),
			want,
		)
	}
}

@(private = "file")
SIN_COS_SPECIALS :: [?]f64 {
	0.0,
	-0.0,
	1.0,
	-1.0,
	0.5,
	-0.5,
	2.0,
	-2.0,
	3.0,
	0h7ff0_0000_0000_0000, // +inf
	0hfff0_0000_0000_0000, // -inf
	0h7ff8_0000_0000_0000,
	0h0010_0000_0000_0000, // MIN_POSITIVE
	0h0000_0000_0000_0001,
	0h7fef_ffff_ffff_ffff, // MAX
	3.141592653589793,
	1.5707963267948966,
	1e-300,
	2.5,
	-2.5,
	0.49999999999999994,
	4503599627370497.0,
	1e22,
	-1e300,
}

@(private = "file")
sin_cos_hash :: proc($F: typeid, count: int) -> u64 {
	h := FNV_OFFSET
	one :: proc(h: ^u64, x: F) {
		s, c := sin_cos(x)
		when F == f64 {
			fnv_u64(h, 0x7ff8_0000_0000_0000 if s != s else transmute(u64)s)
			fnv_u64(h, 0x7ff8_0000_0000_0000 if c != c else transmute(u64)c)
		} else {
			fnv_u32(h, 0x7fc0_0000 if s != s else transmute(u32)s)
			fnv_u32(h, 0x7fc0_0000 if c != c else transmute(u32)c)
		}
	}
	for x in SIN_COS_SPECIALS {
		one(&h, F(x))
	}
	r := Rng{0x5EED_5000 when F == f64 else 0x5EED_5001}
	for _ in 0 ..< count - len(SIN_COS_SPECIALS) {
		x: F
		if rng_below(&r, 8) == 0 {
			when F == f64 {
				x = transmute(f64)rng_next(&r)
			} else {
				x = transmute(f32)u32(rng_next(&r) >> 32)
			}
		} else {
			e := -30 + int(rng_below(&r, 91))
			when F == f64 {
				mant := rng_next(&r) >> 12
				sign: u64 = 1 << 63 if rng_below(&r, 2) == 1 else 0
				x = transmute(f64)(sign | u64(e + 1023) << 52 | mant)
			} else {
				mant := u32(rng_next(&r) >> 41)
				sign: u32 = 1 << 31 if rng_below(&r, 2) == 1 else 0
				x = transmute(f32)(sign | u32(e + 127) << 23 | mant)
			}
		}
		one(&h, x)
	}
	return h
}

// `sin_cos`, whose bits differ from separate `sin` and `cos` on Apple
// targets; the golden bits are Apple's libm's.
when ODIN_OS == .Darwin {
	@(test)
	port__numeric__sin_cos_matches_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		rows := golden_rows(t, "sin_cos")
		testing.expect_value(t, len(rows), 2)
		for row in rows {
			count := parse_dec(row[1])
			got := sin_cos_hash(f64, count) if row[0] == "f64" else sin_cos_hash(f32, count)
			testing.expectf(t, got == parse_hex(row[2]), "%s: sin_cos differs from Rust", row[0])
		}
	}
}
