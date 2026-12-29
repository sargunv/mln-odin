#+test
#+private file
package mln_third_party_pmtiles

// Differential tests against the oracle's results in testdata
// (testdata/README.md): replays each golden's input through this package and
// compares the result, exactly. Also writes what parsed back out with
// `header_write_to` and `directory_write_to` and parses it again.

import "core:bytes"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

Mismatches :: struct {
	count: int,
}

// Fails the test when `got` differs from `want`, reporting the first
// `MAX_REPORTED` mismatches.
expect_line :: proc(t: ^testing.T, m: ^Mismatches, what: string, got, want: string, loc := #caller_location) {
	want := want
	when ODIN_OS == .Windows {
		want, _ = strings.replace_all(
			want,
			"No such file or directory (os error 2)",
			testkit.MISSING_FILE_TEXT,
			context.temp_allocator,
		)
		want, _ = strings.replace_all(
			want,
			"Is a directory (os error 21)",
			"Access is denied. (os error 5)",
			context.temp_allocator,
		)
		// What seeking past the largest i64 gives.
		want, _ = strings.replace_all(
			want,
			"Invalid argument (os error 22)",
			"An attempt was made to move the file pointer before the beginning of the file. (os error 131)",
			context.temp_allocator,
		)
	}
	if got == want {
		return
	}
	m.count += 1
	if m.count <= MAX_REPORTED {
		testing.expectf(t, false, "%s:\n  got  %s\n  want %s", what, got, want, loc = loc)
	} else {
		testing.fail(t, loc)
	}
}

read_golden :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (text: string, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return "", false
	}
	return string(data), true
}

// The fields of a line, tab-separated.
fields_of :: proc(line: string) -> []string {
	return strings.split(line, "\t", context.temp_allocator)
}

// The hex bytes of a golden field; "-" is no bytes.
hex_bytes :: proc(t: ^testing.T, field: string) -> []u8 {
	if field == "-" {
		return nil
	}
	data, err := hex.decode(transmute([]u8)field, context.temp_allocator)
	testing.expectf(t, err == nil, "bad hex %q", field)
	return data
}

parse_u64 :: proc(t: ^testing.T, field: string) -> u64 {
	v, ok := strconv.parse_u64_of_base(field, 10)
	testing.expectf(t, ok, "bad number %q", field)
	return v
}

error_text :: proc(err: Pmt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	pmt_error_format(&b, err)
	return strings.to_string(b)
}

// A header's fields as the goldens write them: the compressions and tile type
// by name, the coordinates as the bits of their `f64` in hex.
header_fields :: proc(h: ^Header) -> string {
	f :: proc(v: f64) -> u64 {
		return transmute(u64)v
	}
	return fmt.tprintf(
		"%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%s\t%s\t%s\t%s\t%d\t%d\t%016x\t%016x\t%016x\t%016x\t%d\t%016x\t%016x",
		h.version,
		h.root_offset,
		h.root_length,
		h.metadata_offset,
		h.metadata_length,
		h.leaf_offset,
		h.leaf_length,
		h.data_offset,
		h.data_length,
		h.n_addressed_tiles,
		h.n_tile_entries,
		h.n_tile_contents,
		h.clustered ? "true" : "false",
		compression_debug_names[h.internal_compression],
		compression_debug_names[h.tile_compression],
		tile_type_debug_names[h.tile_type],
		h.min_zoom,
		h.max_zoom,
		f(h.min_longitude),
		f(h.min_latitude),
		f(h.max_longitude),
		f(h.max_latitude),
		h.center_zoom,
		f(h.center_longitude),
		f(h.center_latitude),
	)
}

// `ok\t<fields>` or `err\t<text>`.
header_result :: proc(bytes_: []u8) -> (result: string, header: Header, ok: bool) {
	h, err := header_try_from_bytes(bytes_)
	if err != nil {
		return strings.concatenate({"err\t", error_text(err)}, context.temp_allocator), {}, false
	}
	return strings.concatenate({"ok\t", header_fields(&h)}, context.temp_allocator), h, true
}

@(test)
port__golden__headers_match_pmtiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, read := read_golden(t, "headers.tsv")
	if !read {
		return
	}
	m: Mismatches
	lines := 0
	for line in strings.split_lines_iterator(&text) {
		fields := fields_of(line)
		if !testing.expectf(t, len(fields) >= 4, "bad line %q", line) {
			return
		}
		lines += 1
		name := fields[0]
		want := strings.join(fields[2:], "\t", context.temp_allocator)
		got, h, ok := header_result(hex_bytes(t, fields[1]))
		expect_line(t, &m, name, got, want)
		if !ok {
			continue
		}

		// What parsed writes back out to a header that parses the same
		buf: bytes.Buffer
		bytes.buffer_init_allocator(&buf, 0, HEADER_SIZE, context.temp_allocator)
		testing.expect_value(t, header_write_to(&h, bytes.buffer_to_stream(&buf)), nil)
		testing.expect_value(t, bytes.buffer_length(&buf), HEADER_SIZE)
		again, _, _ := header_result(bytes.buffer_to_bytes(&buf))
		expect_line(t, &m, fmt.tprintf("%s written and parsed again", name), again, want)
	}
	testing.expect(t, lines > 0, "headers.tsv is empty")
}

// `ok\t<Debug>\t<approximate size>` or `err\t<text>`.
directory_result :: proc(dir: ^Directory, err: Pmt_Error) -> string {
	if err != nil {
		return strings.concatenate({"err\t", error_text(err)}, context.temp_allocator)
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "ok\t")
	directory_debug_format(&b, dir)
	fmt.sbprintf(&b, "\t%d", directory_get_approx_byte_size(dir))
	return strings.to_string(b)
}

@(test)
port__golden__directories_match_pmtiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, read := read_golden(t, "directories.tsv")
	if !read {
		return
	}
	m: Mismatches
	dirs, finds := 0, 0
	current: Directory
	current_name := ""
	defer directory_destroy(&current)
	for line in strings.split_lines_iterator(&text) {
		fields := fields_of(line)
		switch {
		case len(fields) >= 5 && fields[0] == "dir":
			dirs += 1
			directory_destroy(&current)
			current = {}
			current_name = fields[1]
			want := strings.join(fields[3:], "\t", context.temp_allocator)
			dir, err := directory_try_from_bytes(hex_bytes(t, fields[2]))
			expect_line(t, &m, current_name, directory_result(&dir, err), want)
			if err != nil {
				continue
			}
			current = dir

			// What parsed writes back out to the same entries
			buf: bytes.Buffer
			bytes.buffer_init_allocator(&buf, 0, 0, context.temp_allocator)
			testing.expect_value(t, directory_write_to(&current, bytes.buffer_to_stream(&buf)), nil)
			again, again_err := directory_try_from_bytes(bytes.buffer_to_bytes(&buf))
			defer directory_destroy(&again)
			what := fmt.tprintf("%s written and parsed again", current_name)
			expect_line(t, &m, what, directory_result(&again, again_err), want)
			if again_err == nil {
				expect_line(t, &m, what, entries_text(again.entries[:]), entries_text(current.entries[:]))
			}
		case len(fields) == 4 && fields[0] == "find":
			finds += 1
			if !testing.expectf(t, fields[1] == current_name, "find for %s after %s", fields[1], current_name) {
				return
			}
			tile_id, err := tile_id_make(parse_u64(t, fields[2]))
			testing.expect_value(t, err, nil)
			got := "none"
			if entry := directory_find_tile_id(&current, tile_id); entry != nil {
				got = fmt.tprintf("%d,%d,%d,%d", entry.tile_id, entry.offset, entry.length, entry.run_length)
			}
			expect_line(t, &m, fmt.tprintf("%s: find %s", current_name, fields[2]), got, fields[3])
		case:
			testing.expectf(t, false, "bad line %q", line)
			return
		}
	}
	testing.expect(t, dirs > 0 && finds > 0, "directories.tsv has no directories or lookups")
}

entries_text :: proc(entries: []Dir_Entry) -> string {
	b := strings.builder_make(context.temp_allocator)
	for &e in entries {
		fmt.sbprintf(&b, "%d,%d,%d,%d;", e.tile_id, e.offset, e.length, e.run_length)
	}
	return strings.to_string(b)
}

@(test)
port__golden__tiles_match_pmtiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, read := read_golden(t, "tiles.tsv")
	if !read {
		return
	}
	m: Mismatches
	lines := 0
	for line in strings.split_lines_iterator(&text) {
		fields := fields_of(line)
		lines += 1
		switch {
		case len(fields) >= 6 && fields[0] == "coord":
			z := parse_u64(t, fields[1])
			x := parse_u64(t, fields[2])
			y := parse_u64(t, fields[3])
			want := strings.join(fields[4:], "\t", context.temp_allocator)
			got: string
			c, err := tile_coord_make(u8(z), u32(x), u32(y))
			if err != nil {
				got = strings.concatenate({"err\t", error_text(err)}, context.temp_allocator)
			} else {
				got = fmt.tprintf("ok\t%d", u64(tile_id_from_tile_coord(c)))
			}
			expect_line(t, &m, line, got, want)
		case len(fields) >= 4 && fields[0] == "id":
			id := parse_u64(t, fields[1])
			want := strings.join(fields[2:], "\t", context.temp_allocator)
			got: string
			tile_id, err := tile_id_make(id)
			if err != nil {
				got = strings.concatenate({"err\t", error_text(err)}, context.temp_allocator)
			} else {
				c := tile_coord_from_tile_id(tile_id)
				got = fmt.tprintf("ok\t%d\t%d\t%d\t%d", c.z, c.x, c.y, u64(tile_id))
			}
			expect_line(t, &m, line, got, want)
		case:
			testing.expectf(t, false, "bad line %q", line)
			return
		}
	}
	testing.expect(t, lines > 0, "tiles.tsv is empty")
}

// The path of an archive reference of reader.tsv.
archive_path :: proc(t: ^testing.T, reference: string) -> string {
	kind, _, rest := strings.partition(reference, ":")
	switch kind {
	case "crate":
		return testkit.crate_file("", rest)
	case "testdata", "missing":
		return testkit.package_file(strings.concatenate({"testdata/", rest}, context.temp_allocator))
	case "nul":
		named, _ := strings.replace_all(rest, "<NUL>", "\x00", context.temp_allocator)
		return testkit.package_file(strings.concatenate({"testdata/", named}, context.temp_allocator))
	}
	testing.expectf(t, false, "bad archive reference %q", reference)
	return ""
}

fnv1a :: proc(data: []u8) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for b in data {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

// `none`, `err:<text>`, or `<length>:<FNV-1a 64 of the bytes in hex>`.
tile_result :: proc(tile: Maybe([]u8), err: Pmt_Error) -> string {
	if err != nil {
		return strings.concatenate({"err:", error_text(err)}, context.temp_allocator)
	}
	data, ok := tile.?
	if !ok {
		return "none"
	}
	defer delete(data)
	return fmt.tprintf("%d:%016x", len(data), fnv1a(data))
}

@(test)
port__golden__reader_matches_pmtiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, read := read_golden(t, "reader.tsv")
	if !read {
		return
	}
	m: Mismatches
	opens, tiles := 0, 0
	reader: Maybe(Pm_Tiles_Reader)
	current := ""
	defer if r, ok := &reader.?; ok {
		pm_tiles_reader_destroy(r)
	}
	for line in strings.split_lines_iterator(&text) {
		fields := fields_of(line)
		switch {
		case len(fields) >= 3 && fields[0] == "open":
			opens += 1
			if r, ok := &reader.?; ok {
				pm_tiles_reader_destroy(r)
			}
			reader = nil
			current = fields[1]
			want := strings.join(fields[2:], "\t", context.temp_allocator)
			r, err := pm_tiles_reader_make_with_path(archive_path(t, current))
			got: string
			if err != nil {
				got = strings.concatenate({"err\t", error_text(err)}, context.temp_allocator)
			} else {
				reader = r
				got = strings.concatenate({"ok\t", header_fields(&r.header)}, context.temp_allocator)
			}
			expect_line(t, &m, fmt.tprintf("open %s", current), got, want)
		case len(fields) == 5 && fields[0] == "tile":
			tiles += 1
			if !testing.expectf(t, fields[1] == current, "tile of %s after %s", fields[1], current) {
				return
			}
			r, ok := &reader.?
			if !testing.expectf(t, ok, "%s did not open", current) {
				continue
			}
			tile_id, err := tile_id_make(parse_u64(t, fields[2]))
			testing.expect_value(t, err, nil)
			what := fmt.tprintf("%s: tile %s", current, fields[2])
			expect_line(t, &m, what, tile_result(pm_tiles_reader_get_tile(r, tile_id)), fields[3])
			expect_line(
				t,
				&m,
				fmt.tprintf("%s decompressed", what),
				tile_result(pm_tiles_reader_get_tile_decompressed(r, tile_id)),
				fields[4],
			)
		case:
			testing.expectf(t, false, "bad line %q", line)
			return
		}
	}
	testing.expect(t, opens > 0 && tiles > 0, "reader.tsv has no archives or tiles")
}
