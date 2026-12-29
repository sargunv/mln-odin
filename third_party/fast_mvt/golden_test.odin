#+test
#+private file
package mln_third_party_fast_mvt

// Differential tests of the lazy reader against the oracle's results in
// testdata/ (testdata/README.md): hand-written edge cases, small tiles and
// pseudo-random tiles (cases.txt), every vector tile and glyph PBF that
// mln-rs tracks (corpus.tsv), and mutations of those (mutations.tsv), each
// read through the whole lazy API and compared as the dump the oracle writes.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// Where a dump's lines go: each is hashed (FNV-1a 64 over the line and a
// `\n`), counted and, when `lines` is set, kept in temp memory.
Sink :: struct {
	b:     strings.Builder,
	lines: ^[dynamic]string,
	count: int,
	fnv:   u64,
}

sink_make :: proc(lines: ^[dynamic]string) -> Sink {
	return Sink{b = strings.builder_make(), lines = lines, fnv = 0xcbf2_9ce4_8422_2325}
}

sink_destroy :: proc(s: ^Sink) {
	strings.builder_destroy(&s.b)
}

// Ends the line being written in `s.b`.
emit :: proc(s: ^Sink) {
	line := strings.to_string(s.b)
	for b in transmute([]u8)line {
		s.fnv ~= u64(b)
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

// `!`, the error's name in the goldens, and its message.
err_label :: proc(b: ^strings.Builder, err: Mvt_Error) {
	variant: string
	switch _ in err {
	case Mvt_Error_Decode:
		variant = "Decode"
	case Mvt_Error_Missing_Layer_Name:
		variant = "MissingLayerName"
	case Mvt_Error_Invalid_Extent:
		variant = "InvalidExtent"
	case Mvt_Error_Unsupported_Version:
		variant = "UnsupportedVersion"
	case Mvt_Error_Invalid_Tags_Length:
		variant = "InvalidTagsLength"
	case Mvt_Error_Invalid_Key_Index:
		variant = "InvalidKeyIndex"
	case Mvt_Error_Invalid_Value_Index:
		variant = "InvalidValueIndex"
	case Mvt_Error_Invalid_Geometry:
		variant = "InvalidGeometry"
	}
	text := strings.builder_make(context.temp_allocator)
	mvt_error_format(&text, err)
	fmt.sbprintf(b, "!%s ", variant)
	esc_string(b, strings.to_string(text))
}

value_label :: proc(b: ^strings.Builder, value: Mvt_Value_Ref) {
	switch v in value {
	case string:
		strings.write_string(b, "s:")
		esc_string(b, v)
	case f32:
		fmt.sbprintf(b, "f:%08x", transmute(u32)v)
	case f64:
		fmt.sbprintf(b, "d:%016x", transmute(u64)v)
	case Mvt_Value_Ref_Int:
		fmt.sbprintf(b, "i:%d", i64(v))
	case u64:
		fmt.sbprintf(b, "u:%d", v)
	case Mvt_Value_Ref_S_Int:
		fmt.sbprintf(b, "si:%d", i64(v))
	case bool:
		fmt.sbprintf(b, "b:%v", v)
	case Mvt_Value_Ref_Null:
		strings.write_string(b, "null")
	}
}

geom_type_name :: proc(geom_type: Maybe(Geom_Type)) -> string {
	t, ok := geom_type.?
	if !ok {
		return "-"
	}
	switch t {
	case .Unknown:
		return "UNKNOWN"
	case .Point:
		return "POINT"
	case .Linestring:
		return "LINESTRING"
	case .Polygon:
		return "POLYGON"
	}
	return "?"
}

write_opt :: proc(b: ^strings.Builder, value: Maybe($T)) {
	if v, ok := value.?; ok {
		fmt.sbprintf(b, "%d", v)
	} else {
		strings.write_string(b, "-")
	}
}

write_list :: proc(b: ^strings.Builder, it: Packed_U32) {
	it := it
	fmt.sbprintf(b, "%d:", it.remaining)
	for v in packed_u32_next(&it) {
		fmt.sbprintf(b, " %d", v)
	}
}

offset :: proc(data: []u8, part: []u8) -> int {
	if len(part) == 0 {
		return 0
	}
	return int(uintptr(raw_data(part)) - uintptr(raw_data(data)))
}

// Reads `data` through the whole lazy API, as the oracle's `dump` does.
dump :: proc(data: []u8, s: ^Sink) {
	b := &s.b
	reader, err := mvt_lazy_reader_make(data)
	defer mvt_lazy_reader_destroy(&reader)
	if err != nil {
		strings.write_string(b, "reader ")
		err_label(b, err)
		emit(s)
		return
	}
	fmt.sbprintf(b, "reader ok %d", len(reader.layers))
	emit(s)
	for entry, i in reader.layers {
		name := entry.name
		bytes := entry.data
		fmt.sbprintf(b, "entry %d ", i)
		esc_string(b, name)
		fmt.sbprintf(
			b,
			" name@%d+%d data@%d+%d",
			offset(data, transmute([]u8)name),
			len(name),
			offset(data, bytes),
			len(bytes),
		)
		emit(s)
		layer, layer_err := mvt_lazy_layer_entry_decode(entry)
		defer mvt_lazy_layer_destroy(&layer)
		if layer_err != nil {
			strings.write_string(b, "layer ")
			err_label(b, layer_err)
			emit(s)
			continue
		}
		strings.write_string(b, "layer ")
		esc_string(b, layer.name)
		fmt.sbprintf(
			b,
			" version %d extent %d keys %d values %d features %d",
			layer.version,
			mvt_lazy_layer_extent(&layer),
			len(layer.keys),
			len(layer.values),
			mvt_lazy_layer_feature_count(&layer),
		)
		emit(s)
		for key in layer.keys {
			strings.write_string(b, "key ")
			esc_string(b, key)
			emit(s)
		}
		for value in layer.values {
			strings.write_string(b, "value ")
			value_label(b, value)
			emit(s)
		}
		features := mvt_lazy_layer_features(&layer)
		k := 0
		for feature, feature_err in mvt_lazy_layer_features_next(&features) {
			feature := feature
			defer mvt_lazy_feature_destroy(&feature)
			defer k += 1
			if feature_err != nil {
				fmt.sbprintf(b, "feature %d ", k)
				err_label(b, feature_err)
				emit(s)
				continue
			}
			fmt.sbprintf(b, "feature %d id ", k)
			write_opt(b, feature.fields.id)
			fmt.sbprintf(b, " type %s value ", geom_type_name(feature.fields.geom_type))
			write_opt(b, testkit.maybe(mvt_lazy_feature_geom_type_value(&feature)))
			fmt.sbprintf(b, " props %v", mvt_lazy_feature_has_properties(&feature))
			emit(s)
			strings.write_string(b, "tags ")
			write_list(b, mvt_lazy_feature_tags(&feature))
			emit(s)
			strings.write_string(b, "geom ")
			write_list(b, mvt_lazy_feature_geometry_commands(&feature))
			emit(s)
			properties := mvt_lazy_feature_properties(&feature)
			fmt.sbprintf(b, "props %d", mvt_property_iter_len(properties))
			emit(s)
			for {
				key, value, property_err, ok := mvt_property_iter_next(&properties)
				if !ok {
					break
				}
				strings.write_string(b, "prop ")
				if property_err != nil {
					err_label(b, property_err)
				} else {
					esc_string(b, key)
					strings.write_string(b, " ")
					value_label(b, value)
				}
				emit(s)
			}
		}
		count := mvt_lazy_layer_feature_count(&layer)
		if count > 0 {
			last, last_err, ok := mvt_lazy_layer_feature(&layer, count - 1)
			defer mvt_lazy_feature_destroy(&last)
			if !ok {
				strings.write_string(b, "last none")
			} else if last_err != nil {
				strings.write_string(b, "last ")
				err_label(b, last_err)
			} else {
				strings.write_string(b, "last ok ")
				write_opt(b, last.fields.id)
			}
			emit(s)
		}
		past, _, past_ok := mvt_lazy_layer_feature(&layer, count)
		defer mvt_lazy_feature_destroy(&past)
		fmt.sbprintf(b, "past %v", !past_ok)
		emit(s)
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
dump_hash :: proc(data: []u8) -> string {
	s := sink_make(nil)
	defer sink_destroy(&s)
	dump(data, &s)
	return fmt.tprintf("%d\t%016x", s.count, s.fnv)
}

@(test)
port__golden__cases_read_as_fast_mvt :: proc(t: ^testing.T) {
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
		expect_dump(t, words[1], data, lines[start:i])
		cases += 1
	}
	testing.expect_value(t, cases, 745)
}

@(test)
port__golden__corpus_reads_as_fast_mvt :: proc(t: ^testing.T) {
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
		data, ok := testkit.read_crate_file(t, "", fields[0])
		if !ok {
			continue
		}
		defer delete(data)
		got := fmt.tprintf("%d\t%s", len(data), dump_hash(data))
		expected := strings.join(fields[1:], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s: got %s, expected %s", fields[0], got, expected)
	}
	testing.expect_value(t, len(rows), 50)
}

@(test)
port__golden__mutated_corpus_reads_as_fast_mvt :: proc(t: ^testing.T) {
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
		data, ok := testkit.read_crate_file(t, "", fields[0])
		if !ok {
			continue
		}
		mutated := make([dynamic]u8, 0, len(data) + 1)
		append(&mutated, ..data)
		delete(data)
		defer delete(mutated)
		switch fields[1] {
		case "cut":
			resize(&mutated, a)
		case "set":
			if a < len(mutated) {
				mutated[a] = u8(b)
			}
		case "del":
			if a < len(mutated) {
				ordered_remove(&mutated, a)
			}
		case "ins":
			inject_at(&mutated, min(a, len(mutated)), u8(b))
		case:
			testing.expectf(t, false, "%s: unknown op", row)
			return
		}
		got := dump_hash(mutated[:])
		expected := strings.join(fields[4:], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s: got %s, expected %s", row, got, expected)
	}
	testing.expect_value(t, len(rows), 400)
}
