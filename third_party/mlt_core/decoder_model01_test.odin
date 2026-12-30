#+test
#+private file
package mln_third_party_mlt_core

// The parser and the decoder against the oracle's results in testdata/
// (testdata/README.md): hand-written edge cases and layers the oracle encodes
// (cases.txt), every `.mlt` mln-rs tracks and MVT fixtures encoded
// under four configurations (corpus.tsv), and mutations of those
// (mutations.tsv), each parsed, decoded and compared as the dump the oracle
// writes.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

column_type_rejects_unassigned :: proc(t: ^testing.T, value: u8) {
	_, _, err := column_type_from_bytes({value})
	b, ok := err.(Mlt_Error_Parsing_Column_Type)
	testing.expectf(t, ok && u8(b) == value, "%v", err)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_01_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 5)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_02_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 6)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_03_7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 7)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_04_8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 8)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_05_9 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 9)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_06_12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 12)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_07_13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 13)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_08_14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 14)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_09_15 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 15)
}

@(test)
port__decoder__model01__tests__column_type_rejects_unassigned__byte_10_31 :: proc(t: ^testing.T) {
	testkit.begin(t)
	column_type_rejects_unassigned(t, 31)
}

// ---------------------------------------------------------------------------
// The dump: what the parser and the decoder read, one line per event, as the
// oracle writes it.

// Where a dump's lines go: each is hashed (FNV-1a 64 over the line and a
// `\n`), counted and, when `lines` is set, kept in temp memory.
Sink :: struct {
	b:     strings.Builder,
	lines: ^[dynamic]string,
	count: int,
	fnv:   u64,
	// Whether the dump says what the parser reserved and the decoder consumed.
	costs: bool,
}

sink_make :: proc(lines: ^[dynamic]string, costs := true) -> Sink {
	return Sink{b = strings.builder_make(), lines = lines, fnv = 0xcbf2_9ce4_8422_2325, costs = costs}
}

sink_destroy :: proc(s: ^Sink) {
	strings.builder_destroy(&s.b)
}

// Ends the line being written in `s.b`.
emit :: proc(s: ^Sink) {
	line := strings.to_string(s.b)
	for c in transmute([]u8)line {
		s.fnv ~= u64(c)
		s.fnv *= 0x0000_0100_0000_01b3
	}
	s.fnv ~= u64('\n')
	s.fnv *= 0x0000_0100_0000_01b3
	s.count += 1
	if s.lines != nil {
		append(s.lines, strings.clone(line, context.temp_allocator))
	}
	strings.builder_reset(&s.b)
}

// Printable ASCII but `\` as is, every other byte as `\xNN`.
esc :: proc(b: ^strings.Builder, bytes_: []u8) {
	for c in bytes_ {
		if c >= 0x20 && c <= 0x7e && c != '\\' {
			strings.write_byte(b, c)
		} else {
			fmt.sbprintf(b, "\\x%02x", c)
		}
	}
}

esc_string :: proc(b: ^strings.Builder, s: string) {
	esc(b, transmute([]u8)s)
}

esc_error :: proc(b: ^strings.Builder, err: Mlt_Error) {
	text := strings.builder_make(context.temp_allocator)
	mlt_error_format(&text, err)
	esc_string(b, strings.to_string(text))
}

opt_list :: proc(b: ^strings.Builder, values: Maybe([dynamic]$T)) {
	list, ok := values.?
	if !ok {
		strings.write_string(b, "-")
		return
	}
	fmt.sbprintf(b, "%d:", len(list))
	for v in list {
		fmt.sbprintf(b, " %d", v)
	}
}

scalar :: proc(s: ^Sink, k: int, variant: string, column: ^Parsed_Scalar($T)) {
	b := &s.b
	fmt.sbprintf(
		b,
		"prop %d %s %d %d",
		k,
		variant,
		present_values_feature_count(&column.presence),
		len(column.presence.values),
	)
	emit(s)
	strings.write_string(b, "values ")
	fmt.sbprintf(b, "%d:", present_values_feature_count(&column.presence))
	iter := present_values_iter_optional(&column.presence)
	for value in presence_opt_iter_next(&iter) {
		v, ok := value.?
		if !ok {
			strings.write_string(b, " -")
			continue
		}
		when T == f32 {
			fmt.sbprintf(b, " %08x", transmute(u32)v)
		} else when T == f64 {
			fmt.sbprintf(b, " %016x", transmute(u64)v)
		} else {
			fmt.sbprintf(b, " %v", v)
		}
	}
	emit(s)
}

// The text of a byte range, nil unless it lies in `s` on character boundaries.
str_get :: proc(s: string, start, end: int) -> Maybe(string) {
	is_char_boundary :: proc(s: string, i: int) -> bool {
		return i == 0 || i == len(s) || (i < len(s) && s[i] & 0xc0 != 0x80)
	}
	if start > end || end > len(s) || !is_char_boundary(s, start) || !is_char_boundary(s, end) {
		return nil
	}
	return s[start:end]
}

// The string of the table's entry `i`, or nil past the last one.
table_entry :: proc(table: ^String_Table, i: int) -> Maybe(string) {
	if i >= len(table.ends) {
		return nil
	}
	start := 0 if i == 0 else int(table.ends[i - 1])
	return str_get(table.corpus, start, int(table.ends[i]))
}

strings_feature_count :: proc(column: ^Parsed_Strings) -> int {
	if codes, ok := column.rows.(String_Rows_Coded); ok {
		return len(codes)
	}
	return len(column.table.ends)
}

// The value of feature `idx`, nil for a null.
strings_value :: proc(column: ^Parsed_Strings, idx: int) -> Maybe(string) {
	switch rows in column.rows {
	case String_Rows_Coded:
		if rows[idx] == PARSED_STRINGS_NULL_CODE {
			return nil
		}
		return table_entry(&column.table, int(rows[idx]))
	case String_Rows_Each:
		if presence, sparse := rows.presence.?; sparse && presence.bytes[idx / 8] & (1 << uint(idx % 8)) == 0 {
			return nil
		}
		return table_entry(&column.table, idx)
	}
	return nil
}

dump_parsed :: proc(s: ^Sink, p: ^Parsed_Layer01) {
	b := &s.b
	fmt.sbprintf(b, "features %d", len(p.geometry.vector_types))
	emit(s)
	// A column's name, or a shared dictionary's prefix and each item's suffix.
	names := make([dynamic]string, context.temp_allocator)
	for &column in p.properties {
		switch &c in column {
		case Parsed_Scalar(bool):
			append(&names, c.name)
		case Parsed_Scalar(i8):
			append(&names, c.name)
		case Parsed_Scalar(u8):
			append(&names, c.name)
		case Parsed_Scalar(i32):
			append(&names, c.name)
		case Parsed_Scalar(u32):
			append(&names, c.name)
		case Parsed_Scalar(i64):
			append(&names, c.name)
		case Parsed_Scalar(u64):
			append(&names, c.name)
		case Parsed_Scalar(f32):
			append(&names, c.name)
		case Parsed_Scalar(f64):
			append(&names, c.name)
		case Parsed_Strings:
			append(&names, c.name)
		case Parsed_Shared_Dict:
			for item in c.items {
				append(&names, strings.concatenate({c.prefix, item.suffix}, context.temp_allocator))
			}
		}
	}
	fmt.sbprintf(b, "names %d:", len(names))
	for name in names {
		strings.write_byte(b, ' ')
		esc_string(b, name)
	}
	emit(s)
	if id := parsed_layer01_id(p); id == nil {
		strings.write_string(b, "id -")
		emit(s)
	} else {
		fmt.sbprintf(b, "id %d %d", present_values_feature_count(&id^), len(id.values))
		emit(s)
		fmt.sbprintf(b, "ids %d:", present_values_feature_count(&id^))
		iter := present_values_iter_optional(&id^)
		for value in presence_opt_iter_next(&iter) {
			if v, ok := value.?; ok {
				fmt.sbprintf(b, " %d", v)
			} else {
				strings.write_string(b, " -")
			}
		}
		emit(s)
	}
	g := &p.geometry
	fmt.sbprintf(b, "types %d:", len(g.vector_types))
	for typ in g.vector_types {
		fmt.sbprintf(b, " %d", u8(typ))
	}
	emit(s)
	strings.write_string(b, "geometry_offsets ")
	opt_list(b, g.geometry_offsets)
	emit(s)
	strings.write_string(b, "part_offsets ")
	opt_list(b, g.part_offsets)
	emit(s)
	strings.write_string(b, "ring_offsets ")
	opt_list(b, g.ring_offsets)
	emit(s)
	strings.write_string(b, "index_buffer ")
	opt_list(b, g.index_buffer)
	emit(s)
	strings.write_string(b, "triangle_offsets ")
	opt_list(b, g.triangle_offsets)
	emit(s)
	strings.write_string(b, "vertices ")
	opt_list(b, g.vertices)
	emit(s)
	fmt.sbprintf(b, "layout %s", geometry_layout_debug_names[g.layout])
	emit(s)
	if axis, ok := g.z_axis.?; ok {
		fmt.sbprintf(b, "z_axis %d %s", i8(axis.step), height_mode_debug_names[axis.mode])
		emit(s)
	}
	for &column, k in p.properties {
		switch &c in column {
		case Parsed_Scalar(bool):
			scalar(s, k, "bool", &c)
		case Parsed_Scalar(i8):
			scalar(s, k, "i8", &c)
		case Parsed_Scalar(u8):
			scalar(s, k, "u8", &c)
		case Parsed_Scalar(i32):
			scalar(s, k, "i32", &c)
		case Parsed_Scalar(u32):
			scalar(s, k, "u32", &c)
		case Parsed_Scalar(i64):
			scalar(s, k, "i64", &c)
		case Parsed_Scalar(u64):
			scalar(s, k, "u64", &c)
		case Parsed_Scalar(f32):
			scalar(s, k, "f32", &c)
		case Parsed_Scalar(f64):
			scalar(s, k, "f64", &c)
		case Parsed_Strings:
			count := strings_feature_count(&c)
			fmt.sbprintf(b, "prop %d str %d", k, count)
			emit(s)
			if codes, ok := c.rows.(String_Rows_Coded); ok {
				fmt.sbprintf(b, "dict %d:", len(c.table.ends))
				for i in 0 ..< len(c.table.ends) {
					strings.write_byte(b, ' ')
					entry, _ := table_entry(&c.table, i).?
					esc_string(b, entry)
				}
				emit(s)
				fmt.sbprintf(b, "codes %d:", len(codes))
				for code in codes {
					fmt.sbprintf(b, " %d", code)
				}
				emit(s)
			}
			fmt.sbprintf(b, "values %d:", count)
			for i in 0 ..< count {
				if v, ok := strings_value(&c, i).?; ok {
					strings.write_string(b, " =")
					esc_string(b, v)
				} else {
					strings.write_string(b, " -")
				}
			}
			emit(s)
		case Parsed_Shared_Dict:
			corpus := c.table.corpus
			fmt.sbprintf(b, "prop %d shared_dict %d ", k, len(corpus))
			esc_string(b, corpus)
			emit(s)
			for item in c.items {
				fmt.sbprintf(b, "item %d:", len(item.codes))
				for code in item.codes {
					if int(code) < len(c.table.ends) {
						start := 0 if code == 0 else c.table.ends[code - 1]
						fmt.sbprintf(b, " %d..%d", start, c.table.ends[code])
					} else {
						strings.write_string(b, " -")
					}
				}
				emit(s)
			}
		}
	}
}

dump :: proc(data: []u8, s: ^Sink) {
	b := &s.b
	p := parser_default()
	layers, parse_err := parser_parse_layers(&p, data)
	if parse_err != nil {
		strings.write_string(b, "parse !")
		esc_error(b, parse_err)
		emit(s)
		return
	}
	defer delete(layers)
	fmt.sbprintf(b, "parse ok %d", len(layers))
	if s.costs {
		fmt.sbprintf(b, " reserved %d", p.budget.bytes_used)
	}
	emit(s)
	dec := decoder_default()
	defer decoder_destroy(&dec)
	for &layer, i in layers {
		switch &l in layer {
		case Layer01, Layer02:
			version := 1
			shared: ^Layer01
			#partial switch &versioned in layer {
			case Layer01:
				shared = &versioned
			case Layer02:
				version, shared = 2, &versioned.layer
			}
			lb := shared.bytes
			fmt.sbprintf(b, "layer %d tag%02d ", i, version)
			esc_string(b, shared.name)
			fmt.sbprintf(
				b,
				" extent %d bytes %d %d %d %d %d",
				u32(shared.extent),
				lb.size,
				lb.geometry,
				lb.properties,
				lb.ids,
				layer_bytes_metadata(&lb),
			)
		case Unknown:
			fmt.sbprintf(b, "layer %d unknown tag %d len %d", i, u32(l.tag), len(l.value))
		}
		emit(s)
		parsed, decode_err := layer_decode_all(layer, &dec)
		if decode_err != nil {
			strings.write_string(b, "decode !")
			esc_error(b, decode_err)
			emit(s)
		} else {
			switch &v in parsed {
			case Parsed_Layer01:
				dump_parsed(s, &v)
			case Parsed_Layer02:
				dump_parsed(s, &v.layer)
			case Unknown:
				fmt.sbprintf(b, "unknown %d %d", u32(v.tag), len(v.value))
				emit(s)
			}
			parsed_layer_destroy(&parsed)
		}
		if s.costs {
			fmt.sbprintf(b, "consumed %d", dec.budget.bytes_used)
			emit(s)
		}
	}
}

// The golden `name`'s lines other than comments, in temp memory; nil after
// failing the test.
read_lines :: proc(t: ^testing.T, name: string) -> []string {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	lines := make([dynamic]string, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		append(&lines, line)
	}
	return lines[:]
}

// A corpus file: a path under testdata/ is one of this package's encoded
// tiles, any other a repository file read in place. Free with `delete`.
read_corpus_file :: proc(t: ^testing.T, path: string) -> (data: []u8, ok: bool) {
	if strings.has_prefix(path, "testdata/") {
		full := testkit.package_file(path)
		bytes, err := os.read_entire_file(full, context.allocator)
		if err != nil {
			testing.expectf(t, false, "could not read %s: %v", full, os.error_string(err))
			return nil, false
		}
		return bytes, true
	}
	return testkit.read_crate_file(t, "", path)
}

// `text` as bytes, in temp memory; ok = false for malformed hex.
unhex :: proc(text: string) -> (bytes_: []u8, ok: bool) {
	if len(text) % 2 != 0 {
		return nil, false
	}
	out := make([]u8, len(text) / 2, context.temp_allocator)
	for i in 0 ..< len(out) {
		v := strconv.parse_u64_of_base(text[2 * i:2 * i + 2], 16) or_return
		out[i] = u8(v)
	}
	return out, true
}

// Compares the dump of `data` with `expected`, reporting the first line that
// differs.
expect_dump :: proc(t: ^testing.T, name: string, data: []u8, expected: []string) {
	lines := make([dynamic]string, context.temp_allocator)
	s := sink_make(&lines)
	defer sink_destroy(&s)
	dump(data, &s)
	for i in 0 ..< max(len(lines), len(expected)) {
		got := lines[i] if i < len(lines) else "<end>"
		want := expected[i] if i < len(expected) else "<end>"
		if got != want {
			testing.expectf(t, false, "%s: line %d: got %q, expected %q", name, i, got, want)
			return
		}
	}
}

// The dump of `data`: its line count and hash, as the corpus goldens give them.
dump_hash :: proc(data: []u8, costs := true) -> string {
	s := sink_make(nil, costs)
	defer sink_destroy(&s)
	dump(data, &s)
	return fmt.tprintf("%d\t%016x", s.count, s.fnv)
}

// Applies a mutation row's op to `data`; false for an op no row has.
mutate :: proc(data: ^[dynamic]u8, op: string, i: int, value: u8) -> bool {
	switch op {
	case "cut":
		if i < len(data) {
			resize(data, i)
		}
	case "set":
		if i < len(data) {
			data[i] = value
		}
	case "del":
		if i < len(data) {
			ordered_remove(data, i)
		}
	case "ins":
		inject_at(data, min(i, len(data)), value)
	case:
		return false
	}
	return true
}

@(test)
port__decoder__model01__cases_decode_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := read_lines(t, "cases.txt")
	if lines == nil {
		return
	}
	cases := 0
	i := 0
	for i < len(lines) {
		words := strings.split(lines[i], " ", context.temp_allocator)
		if !testing.expectf(t, len(words) == 3 && words[0] == "case", "line %d: not a case: %q", i, lines[i]) {
			return
		}
		i += 1
		start := i
		for i < len(lines) && !strings.has_prefix(lines[i], "case ") {
			i += 1
		}
		data, ok := unhex(words[2])
		if !testing.expectf(t, ok, "%s: bad hex", words[1]) {
			continue
		}
		if outcome, changed := v2_outcome(fmt.tprintf("case:%s\t-\t0\t0", words[1])); changed {
			got := dump_hash(data)
			testing.expectf(t, got == outcome, "%s: got %s, expected %s", words[1], got, outcome)
		} else {
			expect_dump(t, words[1], data, lines[start:i])
		}
		cases += 1
	}
	testing.expect_value(t, cases, 38)
}

@(test)
port__decoder__model01__corpus_decodes_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := read_lines(t, "corpus.tsv")
	if rows == nil {
		return
	}
	for row in rows {
		fields := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 4, "%s: %d columns", row, len(fields)) {
			return
		}
		data, ok := read_corpus_file(t, fields[0])
		if !ok {
			continue
		}
		defer delete(data)
		got := fmt.tprintf("%d\t%s", len(data), dump_hash(data))
		expected := strings.join(fields[1:], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s: got %s, expected %s", fields[0], got, expected)
	}
	testing.expect_value(t, len(rows), 58)
}

@(test)
port__decoder__model01__mutated_corpus_decodes_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := read_lines(t, "mutations.tsv")
	if rows == nil {
		return
	}
	for row in rows {
		fields := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 6, "%s: %d columns", row, len(fields)) {
			return
		}
		a, a_ok := strconv.parse_int(fields[2], 10)
		b, b_ok := strconv.parse_u64_of_base(fields[3], 10)
		if !testing.expectf(t, a_ok && b_ok, "%s: bad operands", row) {
			return
		}
		data, ok := read_corpus_file(t, fields[0])
		if !ok {
			continue
		}
		mutated := make([dynamic]u8, 0, len(data) + 1)
		append(&mutated, ..data)
		delete(data)
		defer delete(mutated)
		if !testing.expectf(t, mutate(&mutated, fields[1], a, u8(b)), "%s: unknown op", row) {
			return
		}
		got := dump_hash(mutated[:])
		key := strings.join(fields[:4], "\t", context.temp_allocator)
		expected := v2_outcome(key) or_else strings.join(fields[4:], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s: got %s, expected %s", row, got, expected)
	}
	testing.expect_value(t, len(rows), 464)
}

// ---------------------------------------------------------------------------
// v2 layers against the oracle's results in testdata/

when FEATURE_UNSTABLE_V2 {
	@(test)
	port__decoder__root02__cases_decode_as_mlt_core :: proc(t: ^testing.T) {
		testkit.begin(t)
		rows := read_lines(t, "v2_cases.tsv")
		if rows == nil {
			return
		}
		for row in rows {
			fields := strings.split(row, "\t", context.temp_allocator)
			if !testing.expectf(t, len(fields) == 4, "%s: %d columns", row, len(fields)) {
				return
			}
			data, ok := unhex(fields[1])
			if !testing.expectf(t, ok, "%s: bad hex", fields[0]) {
				continue
			}
			got := dump_hash(data, costs = false)
			expected := strings.join(fields[2:], "\t", context.temp_allocator)
			testing.expectf(t, got == expected, "%s: got %s, expected %s", fields[0], got, expected)
		}
		testing.expect_value(t, len(rows), 991)
	}

	@(test)
	port__decoder__root02__mutated_cases_decode_as_mlt_core :: proc(t: ^testing.T) {
		testkit.begin(t)
		cases := read_lines(t, "v2_cases.tsv")
		rows := read_lines(t, "v2_mutations.tsv")
		if cases == nil || rows == nil {
			return
		}
		files := make(map[string][]u8, context.temp_allocator)
		for row in cases {
			fields := strings.split(row, "\t", context.temp_allocator)
			if data, ok := unhex(fields[1]); testing.expectf(t, ok, "%s: bad hex", fields[0]) {
				files[fields[0]] = data
			}
		}
		for row in rows {
			fields := strings.split(row, "\t", context.temp_allocator)
			if !testing.expectf(t, len(fields) == 6, "%s: %d columns", row, len(fields)) {
				return
			}
			a, a_ok := strconv.parse_int(fields[2], 10)
			b, b_ok := strconv.parse_u64_of_base(fields[3], 10)
			data, known := files[fields[0]]
			if !testing.expectf(t, a_ok && b_ok && known, "%s: bad row", row) {
				return
			}
			mutated := make([dynamic]u8, 0, len(data) + 1, context.temp_allocator)
			append(&mutated, ..data)
			if !testing.expectf(t, mutate(&mutated, fields[1], a, u8(b)), "%s: unknown op", row) {
				return
			}
			got := dump_hash(mutated[:], costs = false)
			expected := strings.join(fields[4:], "\t", context.temp_allocator)
			testing.expectf(t, got == expected, "%s: got %s, expected %s", row, got, expected)
		}
		testing.expect_value(t, len(rows), 5946)
	}
}

// ---------------------------------------------------------------------------
// Geometry decoding against the oracle's results in testdata/
// (testdata/geometry_README.md): hand-written columns (geometry_cases.txt),
// every geometry column of the corpus (geometry_corpus.tsv) and mutations of
// those (geometry_mutations.tsv), each parsed with `raw_geometry_from_bytes`,
// decoded with `raw_geometry_decode` and compared as the dump the oracle
// writes.

geometry_opt_list :: proc(b: ^strings.Builder, name: string, values: Maybe([dynamic]$T)) {
	strings.write_string(b, name)
	list, ok := values.?
	if !ok {
		strings.write_string(b, " -")
		return
	}
	fmt.sbprintf(b, " %d:", len(list))
	for v in list {
		fmt.sbprintf(b, " %d", v)
	}
}

// Ends the line being written in `b`, appending it to `lines` in temp memory.
geometry_emit :: proc(lines: ^[dynamic]string, b: ^strings.Builder) {
	append(lines, strings.clone(strings.to_string(b^), context.temp_allocator))
	strings.builder_reset(b)
}

// The dump of geometry column `column`, decoded with a budget of `budget`
// bytes (nil: the default), as the oracle writes it. The oracle reads the
// column inside a one-column layer, which fails with `Trailing_Layer_Data`
// when the column's streams end before its bytes do.
geometry_dump :: proc(column: []u8, budget: Maybe(u32)) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	parser := parser_default()
	rest, raw, err := raw_geometry_from_bytes(column, &parser)
	if err == nil && len(rest) != 0 {
		raw_geometry_destroy(&raw)
		err = Mlt_Error_Trailing_Layer_Data(len(rest))
	}
	if err != nil {
		strings.write_string(&b, "parse !")
		esc_error(&b, err)
		geometry_emit(&lines, &b)
		return lines[:]
	}
	strings.write_string(&b, "parse ok")
	geometry_emit(&lines, &b)
	dec: Decoder
	if max_bytes, ok := budget.?; ok {
		dec = decoder_with_max_size(max_bytes)
	} else {
		dec = decoder_default()
	}
	defer decoder_destroy(&dec)
	values, decode_err := raw_geometry_decode(raw, &dec)
	if decode_err != nil {
		strings.write_string(&b, "decode !")
		esc_error(&b, decode_err)
		geometry_emit(&lines, &b)
	} else {
		geometry_dump_values(&values, &lines, &b)
		geometry_values_destroy(&values)
	}
	fmt.sbprintf(&b, "consumed %d", dec.budget.bytes_used)
	geometry_emit(&lines, &b)
	return lines[:]
}

geometry_dump_values :: proc(g: ^Geometry_Values, lines: ^[dynamic]string, b: ^strings.Builder) {
	fmt.sbprintf(b, "types %d:", len(g.vector_types))
	for typ in g.vector_types {
		fmt.sbprintf(b, " %d", u8(typ))
	}
	geometry_emit(lines, b)
	geometry_opt_list(b, "geometry_offsets", g.geometry_offsets)
	geometry_emit(lines, b)
	geometry_opt_list(b, "part_offsets", g.part_offsets)
	geometry_emit(lines, b)
	geometry_opt_list(b, "ring_offsets", g.ring_offsets)
	geometry_emit(lines, b)
	geometry_opt_list(b, "index_buffer", g.index_buffer)
	geometry_emit(lines, b)
	geometry_opt_list(b, "triangle_offsets", g.triangle_offsets)
	geometry_emit(lines, b)
	geometry_opt_list(b, "vertices", g.vertices)
	geometry_emit(lines, b)
	fmt.sbprintf(b, "layout %s", geometry_layout_debug_names[g.layout])
	geometry_emit(lines, b)
	fmt.sbprintf(b, "stride %d features %d", geometry_values_stride(g), geometry_values_feature_count(g))
	geometry_emit(lines, b)
	for i in 0 ..= geometry_values_feature_count(g) {
		start, end, range_err := geometry_values_vertex_range(g, i)
		count, count_err := geometry_values_vertex_count(g, i)
		switch {
		case range_err == nil && count_err == nil:
			fmt.sbprintf(b, "vertex %d %d %d %d", i, start, end, count)
		case range_err != nil && count_err != nil:
			range_text := strings.builder_make(context.temp_allocator)
			esc_error(&range_text, range_err)
			count_text := strings.builder_make(context.temp_allocator)
			esc_error(&count_text, count_err)
			if strings.to_string(range_text) == strings.to_string(count_text) {
				fmt.sbprintf(b, "vertex %d !%s", i, strings.to_string(range_text))
			} else {
				fmt.sbprintf(b, "vertex %d: vertex_range and vertex_count fail differently", i)
			}
		case:
			fmt.sbprintf(b, "vertex %d: vertex_range and vertex_count disagree", i)
		}
		geometry_emit(lines, b)
	}
}

geometry_fnv :: proc(lines: []string) -> u64 {
	h := u64(0xcbf2_9ce4_8422_2325)
	for line in lines {
		for c in transmute([]u8)line {
			h ~= u64(c)
			h *= 0x0000_0100_0000_01b3
		}
		h ~= u64('\n')
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

geometry_summary :: proc(lines: []string) -> string {
	return fmt.tprintf("%d\t%016x", len(lines), geometry_fnv(lines))
}

// The golden `name`'s lines other than comments, views of `text`, both from
// `allocator`; nil after failing the test.
read_rows :: proc(t: ^testing.T, name: string, allocator := context.allocator) -> (rows: []string, text: []u8) {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil, nil
	}
	lines := make([dynamic]string, allocator)
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' {
			continue
		}
		append(&lines, line)
	}
	return lines[:], data
}

// A corpus row's column: bytes `offset ..< offset + len` of the file at `path`,
// in temp memory.
read_column :: proc(t: ^testing.T, path, offset_text, len_text: string) -> (column: []u8, ok: bool) {
	offset, offset_ok := strconv.parse_int(offset_text, 10)
	length, len_ok := strconv.parse_int(len_text, 10)
	if !testing.expectf(t, offset_ok && len_ok, "%s: bad column span %s %s", path, offset_text, len_text) {
		return nil, false
	}
	data := read_corpus_file(t, path) or_return
	defer delete(data)
	if !testing.expectf(t, offset + length <= len(data), "%s: column %d+%d past the end", path, offset, length) {
		return nil, false
	}
	column = make([]u8, length, context.temp_allocator)
	copy(column, data[offset:offset + length])
	return column, true
}

@(test)
port__decoder__geometry__geometry_types_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := read_lines(t, "geometry_cases.txt")
	if lines == nil {
		return
	}
	bit :: proc(v: bool) -> int {
		return 1 if v else 0
	}
	types := 0
	for line in lines {
		if !strings.has_prefix(line, "type ") {
			continue
		}
		words := strings.split(line, " ", context.temp_allocator)
		if !testing.expectf(t, len(words) == 11, "not a type line: %q", line) {
			return
		}
		value, ok := strconv.parse_int(words[1], 10)
		if !testing.expectf(t, ok, "bad type %q", line) {
			return
		}
		typ, err := geometry_type_try_from_u8(u8(value))
		if !testing.expectf(t, err == nil, "%q: %v", line, err) {
			continue
		}
		got := fmt.tprintf(
			"type %d %s mesh %d polygon %d linestring %d multi %d",
			value,
			geometry_type_debug_names[typ],
			bit(geometry_type_is_mesh(typ)),
			bit(geometry_type_is_polygon(typ)),
			bit(geometry_type_is_linestring(typ)),
			bit(geometry_type_is_multi(typ)),
		)
		testing.expect_value(t, got, line)
		types += 1
	}
	testing.expect_value(t, types, 6)
}

@(test)
port__decoder__geometry__cases_decode_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := read_lines(t, "geometry_cases.txt")
	if lines == nil {
		return
	}
	cases := 0
	i := 0
	for i < len(lines) && !strings.has_prefix(lines[i], "case ") {
		i += 1
	}
	for i < len(lines) {
		words := strings.split(lines[i], " ", context.temp_allocator)
		if !testing.expectf(t, len(words) == 4 && words[0] == "case", "line %d: not a case: %q", i, lines[i]) {
			return
		}
		i += 1
		start := i
		for i < len(lines) && !strings.has_prefix(lines[i], "case ") {
			i += 1
		}
		column, ok := unhex(words[3])
		if !testing.expectf(t, ok, "%s: bad hex", words[1]) {
			continue
		}
		budget: Maybe(u32)
		if words[2] != "-" {
			v, v_ok := strconv.parse_u64_of_base(words[2], 10)
			if !testing.expectf(t, v_ok, "%s: bad budget", words[1]) {
				continue
			}
			budget = u32(v)
		}
		got := geometry_dump(column, budget)
		if outcome, changed := v2_outcome(fmt.tprintf("case:%s", words[1])); changed {
			summary := geometry_summary(got)
			testing.expectf(t, summary == outcome, "%s: got %s, expected %s", words[1], summary, outcome)
			cases += 1
			continue
		}
		expected := lines[start:i]
		for k in 0 ..< max(len(got), len(expected)) {
			g := got[k] if k < len(got) else "<end>"
			e := expected[k] if k < len(expected) else "<end>"
			if g != e {
				testing.expectf(t, false, "%s: line %d: got %q, expected %q", words[1], k, g, e)
				break
			}
		}
		cases += 1
	}
	testing.expect_value(t, cases, 99)
}

@(test)
port__decoder__geometry__corpus_decodes_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, text := read_rows(t, "geometry_corpus.tsv")
	defer delete(text)
	defer delete(rows)
	if rows == nil {
		return
	}
	for row in rows {
		defer free_all(context.temp_allocator)
		fields := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 5, "%s: %d columns", row, len(fields)) {
			return
		}
		column := read_column(t, fields[0], fields[1], fields[2]) or_continue
		got := geometry_summary(geometry_dump(column, nil))
		expected := strings.join(fields[3:], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s@%s: got %s, expected %s", fields[0], fields[1], got, expected)
	}
	testing.expect_value(t, len(rows), 286)
}

@(test)
port__decoder__geometry__mutated_corpus_decodes_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, text := read_rows(t, "geometry_mutations.tsv")
	defer delete(text)
	defer delete(rows)
	if rows == nil {
		return
	}
	for row in rows {
		defer free_all(context.temp_allocator)
		fields := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 8, "%s: %d columns", row, len(fields)) {
			return
		}
		a, a_ok := strconv.parse_int(fields[4], 10)
		b, b_ok := strconv.parse_u64_of_base(fields[5], 10)
		if !testing.expectf(t, a_ok && b_ok, "%s: bad operands", row) {
			return
		}
		column := read_column(t, fields[0], fields[1], fields[2]) or_continue
		switch fields[3] {
		case "cut":
			column = column[:a]
		case "set":
			column[a] = u8(b)
		case:
			testing.expectf(t, false, "%s: unknown op", row)
			return
		}
		got := geometry_summary(geometry_dump(column, nil))
		key := strings.join(fields[:6], "\t", context.temp_allocator)
		expected := v2_outcome(key) or_else strings.join(fields[6:], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s: got %s, expected %s", row, got, expected)
	}
	testing.expect_value(t, len(rows), 2278)
}

// A column of zero streams is an empty geometry: an empty types stream and no
// items, which decode to no features. The oracle has no case of it: a layer
// rejects such a column before it gets here.
@(test)
port__decoder__geometry__a_column_of_no_streams_has_no_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := parser_default()
	input := []u8{0x00, 0xaa}
	rest, raw, err := raw_geometry_from_bytes(input, &parser)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(rest), 1)
	testing.expect_value(t, len(raw.items), 0)
	testing.expect_value(t, raw.index_base, Index_Base.Feature)
	types, is_stream := raw.types.(Raw_Stream)
	testing.expect(t, is_stream)
	testing.expect_value(t, types.meta.num_values, 0)
	testing.expect_value(t, len(types.data), 0)
	_, is_none := types.meta.stream_type.(Dictionary_Type)
	testing.expect(t, is_none && types.meta.stream_type.(Dictionary_Type) == .None)
	dec := decoder_default()
	defer decoder_destroy(&dec)
	values, decode_err := raw_geometry_decode(raw, &dec)
	defer geometry_values_destroy(&values)
	testing.expect_value(t, decode_err, nil)
	testing.expect_value(t, geometry_values_feature_count(&values), 0)
	testing.expect_value(t, values.layout, Geometry_Layout.Plain)
	testing.expect(t, values.geometry_offsets == nil && values.part_offsets == nil && values.ring_offsets == nil)
	testing.expect(t, values.index_buffer == nil && values.triangle_offsets == nil && values.vertices == nil)
	testing.expect_value(t, dec.budget.bytes_used, 0)
}

// The accessors read the fields: each optional array as its slice, nil when
// absent.
@(test)
port__decoder__geometry__accessors_read_the_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := read_lines(t, "geometry_cases.txt")
	column: []u8
	for line in lines {
		if strings.has_prefix(line, "case tessellated - ") {
			column, _ = unhex(line[len("case tessellated - "):])
		}
	}
	if !testing.expect(t, column != nil, "no `tessellated` case") {
		return
	}
	parser := parser_default()
	_, raw, err := raw_geometry_from_bytes(column, &parser)
	if !testing.expect_value(t, err, nil) {
		return
	}
	dec := decoder_default()
	defer decoder_destroy(&dec)
	values, decode_err := raw_geometry_decode(raw, &dec)
	defer geometry_values_destroy(&values)
	if !testing.expect_value(t, decode_err, nil) {
		return
	}
	same :: proc(t: ^testing.T, got: []$T, field: Maybe([dynamic]T)) {
		if v, ok := field.?; ok {
			testing.expect(t, raw_data(got) == raw_data(v) && len(got) == len(v))
		} else {
			testing.expect(t, got == nil)
		}
	}
	types := values.vector_types[:]
	testing.expect(t, raw_data(types) == raw_data(values.vector_types) && len(types) == 2)
	same(t, geometry_values_geometry_offsets(&values), values.geometry_offsets)
	same(t, geometry_values_part_offsets(&values), values.part_offsets)
	same(t, geometry_values_ring_offsets(&values), values.ring_offsets)
	same(t, geometry_values_index_buffer(&values), values.index_buffer)
	same(t, geometry_values_triangle_offsets(&values), values.triangle_offsets)
	same(t, geometry_values_vertices(&values), values.vertices)
	testing.expect(t, geometry_values_geometry_offsets(&values) == nil)
	testing.expect_value(t, len(geometry_values_index_buffer(&values)), 9)
	testing.expect_value(t, values.layout, Geometry_Layout.Tessellated)
	testing.expect(t, !geometry_values_triangles_only(&values))
	// A tessellated layer without outlines is triangles only.
	outlines := values.part_offsets
	values.part_offsets = nil
	testing.expect(t, geometry_values_triangles_only(&values))
	values.part_offsets = outlines
	values.layout = .Plain
	testing.expect(t, !geometry_values_triangles_only(&values))
}

// Rebasing a decoded layer's triangle indices to their features gives the
// indices on the wire, and rebasing them back gives the decoded ones, for every
// corpus column that holds triangles.
@(test)
port__decoder__geometry__rebasing_to_features_gives_the_stored_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, text := read_rows(t, "geometry_corpus.tsv")
	defer delete(text)
	defer delete(rows)
	if rows == nil {
		return
	}
	tessellated := 0
	for row in rows {
		defer free_all(context.temp_allocator)
		fields := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 5, "%s: %d columns", row, len(fields)) {
			return
		}
		column := read_column(t, fields[0], fields[1], fields[2]) or_continue
		parser := parser_default()
		_, raw, err := raw_geometry_from_bytes(column, &parser)
		if !testing.expectf(t, err == nil, "%s@%s: %v", fields[0], fields[1], err) {
			continue
		}
		dec := decoder_default()
		defer decoder_destroy(&dec)
		stored: Maybe([dynamic]u32)
		stored_dec := decoder_default()
		defer decoder_destroy(&stored_dec)
		for stream in raw.items {
			if offset, ok := stream.meta.stream_type.(Offset_Type); ok && offset == .Index {
				indices, indices_err := raw_stream_decode_ints(u32, stream, &stored_dec)
				if testing.expect_value(t, indices_err, nil) {
					stored = indices
				}
			}
		}
		values, decode_err := raw_geometry_decode(raw, &dec)
		if decode_err != nil {
			testing.expectf(t, false, "%s@%s: %v", fields[0], fields[1], decode_err)
			if v, ok := stored.?; ok {
				delete(v)
			}
			continue
		}
		defer geometry_values_destroy(&values)
		wire, has_wire := stored.?
		if !has_wire {
			testing.expect(t, values.index_buffer == nil)
			continue
		}
		defer delete(wire)
		tessellated += 1
		layer_indices := geometry_values_clone(&values, context.temp_allocator)
		testing.expect_value(t, geometry_values_rebase_indices_to_feature(&values), nil)
		feature, _ := values.index_buffer.?
		testing.expectf(t, u32s_equal(feature[:], wire[:]), "%s@%s: per-feature indices differ", fields[0], fields[1])
		testing.expect_value(t, geometry_values_rebase_indices_to_layer(&values), nil)
		layer, _ := values.index_buffer.?
		expected, _ := layer_indices.index_buffer.?
		testing.expectf(t, u32s_equal(layer[:], expected[:]), "%s@%s: rebased back differs", fields[0], fields[1])
	}
	testing.expect(t, tessellated > 0, "no corpus column holds triangles")
}

u32s_equal :: proc(a, b: []u32) -> bool {
	if len(a) != len(b) {
		return false
	}
	for v, i in a {
		if v != b[i] {
			return false
		}
	}
	return true
}
