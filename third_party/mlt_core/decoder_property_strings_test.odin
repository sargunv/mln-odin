#+test
#+private file
package mln_third_party_mlt_core

// The id and property decoders and the string accessors against the oracle's
// results in testdata/ (testdata/property_README.md).

import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// The presence of `rows`, a byte each, as bits. Free it with `bit_slice_destroy`.
presence_bits :: proc(rows: []bool) -> Bit_Slice {
	bytes := make([]u8, (len(rows) + 7) / 8)
	for present, i in rows {
		bytes[i >> 3] |= u8(present) << uint(i & 7)
	}
	return Bit_Slice{bytes = bytes, len = len(rows), owned = true, allocator = context.allocator}
}

plain_rows_read_back :: proc(
	t: ^testing.T,
	presence: Maybe([]bool),
	lengths: []u32,
	corpus: string,
	expected: []Maybe(string),
) {
	d := decoder_default()
	defer decoder_destroy(&d)
	column_bits: Maybe(Bit_Slice)
	if rows, ok := presence.?; ok {
		column_bits = presence_bits(rows)
	}
	strings_, err := parsed_strings_plain("col", corpus, false, lengths, column_bits, &d)
	defer parsed_strings_destroy(&strings_)
	testing.expectf(t, err == nil, "valid column: %v", err)

	testing.expect_value(t, parsed_strings_feature_count(&strings_), len(expected))
	materialized := parsed_strings_materialize(&strings_, context.temp_allocator)
	testing.expectf(t, maybe_strings_equal(materialized, expected), "%v != %v", materialized, expected)
	dense := parsed_strings_dense_values(&strings_, context.temp_allocator)
	want_dense := make([dynamic]string, context.temp_allocator)
	for v in expected {
		if s, ok := v.?; ok {
			append(&want_dense, s)
		}
	}
	testing.expectf(t, slice.equal(dense, want_dense[:]), "%v != %v", dense, want_dense[:])
	presence := parsed_strings_presence_bools(&strings_, context.temp_allocator)
	want_presence := make([dynamic]bool, context.temp_allocator)
	for v in expected {
		_, ok := v.?
		append(&want_presence, ok)
	}
	testing.expectf(t, slice.equal(presence, want_presence[:]), "%v != %v", presence, want_presence[:])
	for want, idx in expected {
		got, ok := parsed_strings_get(&strings_, u32(idx))
		got_maybe: Maybe(string)
		if ok {
			got_maybe = got
		}
		testing.expectf(t, got_maybe == want, "get(%d): %v != %v", idx, got_maybe, want)
	}
	_, past_end := parsed_strings_get(&strings_, u32(len(expected)))
	testing.expect(t, !past_end, "get past the end is None")
	_, _, coded := parsed_strings_dictionary(&strings_)
	testing.expect(t, !coded, "a dictionary")
}

@(test)
port__decoder__property__strings__tests__plain_rows_read_back__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain_rows_read_back(t, nil, {}, "", {})
}

@(test)
port__decoder__property__strings__tests__plain_rows_read_back__case_2_all_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain_rows_read_back(t, nil, {1, 2, 3}, "abbccc", {"a", "bb", "ccc"})
}

@(test)
port__decoder__property__strings__tests__plain_rows_read_back__case_3_leading_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain_rows_read_back(t, []bool{false, true}, {1}, "a", {nil, "a"})
}

@(test)
port__decoder__property__strings__tests__plain_rows_read_back__case_4_trailing_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain_rows_read_back(t, []bool{true, false}, {1}, "a", {"a", nil})
}

@(test)
port__decoder__property__strings__tests__plain_rows_read_back__case_5_consecutive_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain_rows_read_back(t, []bool{true, false, false, true}, {1, 1}, "ab", {"a", nil, nil, "b"})
}

@(test)
port__decoder__property__strings__tests__plain_rows_read_back__case_6_only_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain_rows_read_back(t, []bool{false, false}, {}, "", {nil, nil})
}

@(test)
port__decoder__property__strings__tests__plain_rows_read_back__case_7_empty_string_after_a_value :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	plain_rows_read_back(t, []bool{true, true, false}, {1, 0}, "a", {"a", "", nil})
}

@(test)
port__decoder__property__strings__tests__plain_rows_read_back__case_8_empty_string_after_a_null :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	plain_rows_read_back(t, []bool{true, false, true}, {1, 0}, "a", {"a", nil, ""})
}

@(test)
port__decoder__property__strings__tests__plain_rows_read_back__case_9_multibyte :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain_rows_read_back(t, nil, {2, 5}, "µ€µ", {"µ", "€µ"})
}

// The materialized rows (in temp memory) of a dictionary-coded column with no
// presence stream.
dictionary_rows :: proc(dict_lengths: []u32, dict: string, offsets: []u32) -> (rows: []Maybe(string), err: Mlt_Error) {
	d := decoder_default()
	defer decoder_destroy(&d)
	codes := slice.clone_to_dynamic(offsets)
	strings_ := parsed_strings_coded("col", dict, false, dict_lengths, codes, nil, &d) or_return
	defer parsed_strings_destroy(&strings_)
	return parsed_strings_materialize(&strings_, context.temp_allocator), nil
}

@(test)
port__decoder__property__strings__tests__dictionary_rows_keep_their_codes_and_nulls :: proc(t: ^testing.T) {
	testkit.begin(t)
	presence := presence_bits({true, false, true})
	defer bit_slice_destroy(&presence)
	d := decoder_default()
	defer decoder_destroy(&d)
	offsets := slice.clone_to_dynamic([]u32{1, 0})
	strings_, err := parsed_strings_coded("col", "abc", false, {1, 2}, offsets, &presence, &d)
	defer parsed_strings_destroy(&strings_)
	testing.expectf(t, err == nil, "valid dictionary: %v", err)
	entries_it, codes, coded := parsed_strings_dictionary(&strings_)
	testing.expect(t, coded, "coded")
	entries := make([dynamic]string, context.temp_allocator)
	for entry in parsed_strings_dictionary_next(&entries_it) {
		append(&entries, entry)
	}
	testing.expectf(t, slice.equal(entries[:], []string{"a", "bc"}), "%v", entries[:])
	testing.expectf(t, slice.equal(codes, []u32{1, PARSED_STRINGS_NULL_CODE, 0}), "%v", codes)
	other, other_err := parsed_strings_plain("col", "bca", false, {2, 1}, presence_bits({true, false, true}), &d)
	defer parsed_strings_destroy(&other)
	testing.expectf(t, other_err == nil, "valid column: %v", other_err)
	testing.expect(t, parsed_strings_equal(&strings_, &other), "equal to the uncoded column")
}

@(test)
port__decoder__property__strings__tests__dictionary_code_past_the_dictionary :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := dictionary_rows({1}, "a", {0, 1})
	testing.expect(t, err != nil, "code past the dictionary")
	e, ok := err.(Mlt_Error_Dict_Index_Out_Of_Bounds)
	testing.expectf(t, ok && e.index == 1 && e.length == 1, "%v", err)
}

@(test)
port__decoder__property__strings__tests__dictionary_rows_repeat_multibyte_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, err := dictionary_rows({2, 3}, "µ€", {1, 0, 1})
	testing.expectf(t, err == nil, "valid dictionary: %v", err)
	testing.expectf(t, maybe_strings_equal(rows, {"€", "µ", "€"}), "%v", rows)
}

@(test)
port__decoder__property__strings__tests__dictionary_rows_are_not_copied_out_of_the_dictionary :: proc(t: ^testing.T) {
	testkit.begin(t)
	consumed :: proc(t: ^testing.T, dict: string) -> u32 {
		d := decoder_default()
		defer decoder_destroy(&d)
		offsets := make([dynamic]u32, 100)
		strings_, err := parsed_strings_coded("col", dict, false, {u32(len(dict))}, offsets, nil, &d)
		defer parsed_strings_destroy(&strings_)
		testing.expectf(t, err == nil, "valid dictionary: %v", err)
		return d.budget.bytes_used
	}
	testing.expect_value(t, consumed(t, "abc"), consumed(t, "a"))
}

maybe_strings_equal :: proc(a, b: []Maybe(string)) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// The property dump, as the oracle writes it.

// Where a dump's lines go: each is hashed (FNV-1a 64 over the line and a
// `\n`), counted and, when `lines` is set, kept in temp memory.
Golden_Sink :: struct {
	b:     strings.Builder,
	lines: ^[dynamic]string,
	count: int,
	fnv:   u64,
}

golden_sink_make :: proc(lines: ^[dynamic]string) -> Golden_Sink {
	return Golden_Sink{b = strings.builder_make(), lines = lines, fnv = 0xcbf2_9ce4_8422_2325}
}

// Ends the line being written in `s.b`.
golden_emit :: proc(s: ^Golden_Sink) {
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
golden_esc :: proc(b: ^strings.Builder, s: string) {
	for c in transmute([]u8)s {
		if c >= 0x20 && c <= 0x7e && c != '\\' {
			strings.write_byte(b, c)
		} else {
			fmt.sbprintf(b, "\\x%02x", c)
		}
	}
}

// The escaped text of `err`, in temp memory.
golden_error :: proc(err: Mlt_Error) -> string {
	text := strings.builder_make(context.temp_allocator)
	mlt_error_format(&text, err)
	out := strings.builder_make(context.temp_allocator)
	golden_esc(&out, strings.to_string(text))
	return strings.to_string(out)
}

golden_scalar :: proc(s: ^Golden_Sink, k: int, variant: string, column: ^Parsed_Scalar($T)) {
	b := &s.b
	count := present_values_feature_count(&column.presence)
	fmt.sbprintf(b, "prop %d %s %d %d", k, variant, count, len(column.presence.values))
	golden_emit(s)
	fmt.sbprintf(b, "values %d:", count)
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
	golden_emit(s)
}

golden_opt_string :: proc(b: ^strings.Builder, value: string, present: bool) {
	if present {
		strings.write_string(b, " =")
		golden_esc(b, value)
	} else {
		strings.write_string(b, " -")
	}
}

// The accessors of one string column; `get` runs one past the last feature.
golden_strings :: proc(s: ^Golden_Sink, column: ^Parsed_Strings) {
	b := &s.b
	presence := parsed_strings_presence_bools(column, context.temp_allocator)
	fmt.sbprintf(b, "presence %d:", len(presence))
	for present in presence {
		fmt.sbprintf(b, " %d", u8(present))
	}
	golden_emit(s)
	if entries, codes, ok := parsed_strings_dictionary(column); ok {
		n := parsed_strings_dictionary_len(&entries)
		fmt.sbprintf(b, "dict %d %d:", n, n)
		for entry in parsed_strings_dictionary_next(&entries) {
			strings.write_byte(b, ' ')
			golden_esc(b, entry)
		}
		golden_emit(s)
		fmt.sbprintf(b, "codes %d:", len(codes))
		for code in codes {
			fmt.sbprintf(b, " %d", code)
		}
	} else {
		strings.write_string(b, "dict -")
	}
	golden_emit(s)
	count := parsed_strings_feature_count(column)
	fmt.sbprintf(b, "get %d:", count + 1)
	for i in 0 ..= count {
		value, present := parsed_strings_get(column, u32(i))
		golden_opt_string(b, value, present)
	}
	golden_emit(s)
	dense := parsed_strings_dense_values(column, context.temp_allocator)
	fmt.sbprintf(b, "dense %d:", len(dense))
	for value in dense {
		strings.write_byte(b, ' ')
		golden_esc(b, value)
	}
	golden_emit(s)
	all := parsed_strings_materialize(column, context.temp_allocator)
	fmt.sbprintf(b, "materialize %d:", len(all))
	for value in all {
		v, present := value.?
		golden_opt_string(b, v, present)
	}
	golden_emit(s)
}

golden_shared_dict :: proc(s: ^Golden_Sink, k: int, column: ^Parsed_Shared_Dict) {
	b := &s.b
	corpus := parsed_shared_dict_corpus(column)
	fmt.sbprintf(b, "prop %d shared_dict %d ", k, len(corpus))
	golden_esc(b, corpus)
	golden_emit(s)
	base := uintptr(raw_data(corpus))
	for &item in column.items {
		count := parsed_shared_dict_item_feature_count(&item)
		fmt.sbprintf(b, "item %d %d:", count, count + 1)
		// One past the last feature too.
		for i in 0 ..= count {
			if value, ok := parsed_shared_dict_item_get(&item, column, i); ok {
				start := int(uintptr(raw_data(value)) - base)
				fmt.sbprintf(b, " %d..%d", start, start + len(value))
			} else {
				strings.write_string(b, " -")
			}
		}
		golden_emit(s)
	}
}

// A decoded layer's id and properties, then what charging for its string
// copies does.
golden_parsed :: proc(s: ^Golden_Sink, id: ^Parsed_Id, properties: []Parsed_Property) {
	b := &s.b
	// A column's name, or a shared dictionary's prefix and each item's suffix.
	names := make([dynamic]string, context.temp_allocator)
	for &column in properties {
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
		golden_esc(b, name)
	}
	golden_emit(s)
	if id == nil {
		strings.write_string(b, "id -")
		golden_emit(s)
	} else {
		count := present_values_feature_count(&id^)
		fmt.sbprintf(b, "id %d %d", count, len(id.values))
		golden_emit(s)
		fmt.sbprintf(b, "ids %d:", count)
		iter := present_values_iter_optional(&id^)
		for value in presence_opt_iter_next(&iter) {
			if v, ok := value.?; ok {
				fmt.sbprintf(b, " %d", v)
			} else {
				strings.write_string(b, " -")
			}
		}
		golden_emit(s)
	}
	for &column, k in properties {
		switch &c in column {
		case Parsed_Scalar(bool):
			golden_scalar(s, k, "bool", &c)
		case Parsed_Scalar(i8):
			golden_scalar(s, k, "i8", &c)
		case Parsed_Scalar(u8):
			golden_scalar(s, k, "u8", &c)
		case Parsed_Scalar(i32):
			golden_scalar(s, k, "i32", &c)
		case Parsed_Scalar(u32):
			golden_scalar(s, k, "u32", &c)
		case Parsed_Scalar(i64):
			golden_scalar(s, k, "i64", &c)
		case Parsed_Scalar(u64):
			golden_scalar(s, k, "u64", &c)
		case Parsed_Scalar(f32):
			golden_scalar(s, k, "f32", &c)
		case Parsed_Scalar(f64):
			golden_scalar(s, k, "f64", &c)
		case Parsed_Strings:
			fmt.sbprintf(b, "prop %d str %d", k, parsed_strings_feature_count(&c))
			golden_emit(s)
			golden_strings(s, &c)
		case Parsed_Shared_Dict:
			golden_shared_dict(s, k, &c)
		}
	}
	// The charge reads only the properties, which the layer view borrows.
	layer := Parsed_Layer01 {
		properties = slice.clone_to_dynamic(properties, context.temp_allocator),
	}
	dec := decoder_default()
	defer decoder_destroy(&dec)
	if err := parsed_layer01_charge_string_copies(&layer, &dec); err != nil {
		fmt.sbprintf(b, "charge !%s", golden_error(err))
	} else {
		fmt.sbprintf(b, "charge %d", dec.budget.bytes_used)
	}
	golden_emit(s)
	consumed := dec.budget.bytes_used
	starved := decoder_with_max_size(consumed - 1 if consumed > 0 else 0)
	defer decoder_destroy(&starved)
	if err := parsed_layer01_charge_string_copies(&layer, &starved); err != nil {
		fmt.sbprintf(b, "charge-1 !%s", golden_error(err))
	} else {
		fmt.sbprintf(b, "charge-1 %d", starved.budget.bytes_used)
	}
	golden_emit(s)
}

// The dump of `data`. The oracle decodes a layer's id, geometry and properties
// in turn and reports the first error; this package's test decodes no geometry,
// so for a layer `rust_errors` (layer index to escaped error text) says the
// oracle fails on, it writes that error when its own id decodes and its
// properties decode or fail with another error, and counts the layer in
// `unverified`.
golden_dump :: proc(data: []u8, s: ^Golden_Sink, rust_errors: map[int]string, unverified: ^int) {
	b := &s.b
	p := parser_default()
	layers, parse_err := parser_parse_layers(&p, data)
	if parse_err != nil {
		fmt.sbprintf(b, "parse !%s", golden_error(parse_err))
		golden_emit(s)
		return
	}
	defer {
		support.destroy_list(&layers, layer_destroy)
	}
	fmt.sbprintf(b, "parse ok %d", len(layers))
	golden_emit(s)
	dec := decoder_default()
	defer decoder_destroy(&dec)
	for &layer, i in layers {
		l, is01 := &layer.(Layer01)
		if !is01 {
			fmt.sbprintf(b, "layer %d unknown", i)
			golden_emit(s)
			continue
		}
		fmt.sbprintf(b, "layer %d tag01 ", i)
		golden_esc(b, l.name)
		golden_emit(s)
		id: ^Parsed_Id
		err: Mlt_Error
		if raw, ok := &l.id.?; ok {
			id, err = lazy_parsed_decode(raw, &dec)
		}
		if err != nil {
			fmt.sbprintf(b, "decode !%s", golden_error(err))
			golden_emit(s)
			continue
		}
		properties := make([dynamic]Parsed_Property, context.temp_allocator)
		for &property in l.properties {
			parsed: ^Parsed_Property
			parsed, err = lazy_parsed_decode(&property, &dec)
			if err != nil {
				break
			}
			append(&properties, parsed^)
		}
		want, rust_failed := rust_errors[i]
		if err != nil {
			got := golden_error(err)
			if rust_failed && got != want {
				unverified^ += 1
				got = want
			}
			fmt.sbprintf(b, "decode !%s", got)
			golden_emit(s)
			continue
		}
		if rust_failed {
			unverified^ += 1
			fmt.sbprintf(b, "decode !%s", want)
			golden_emit(s)
			continue
		}
		golden_parsed(s, id, properties[:])
	}
}

// The golden `name`'s lines other than comments, in temp memory; nil after
// failing the test.
golden_read_lines :: proc(t: ^testing.T, name: string) -> []string {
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
golden_unhex :: proc(text: string) -> (bytes_: []u8, ok: bool) {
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

// Each `case <name> <hex>` line of a golden and the lines after it up to the
// next, by name, in temp memory.
Golden_Case :: struct {
	name:     string,
	data:     []u8,
	expected: []string,
}

golden_cases :: proc(t: ^testing.T, lines: []string) -> []Golden_Case {
	cases := make([dynamic]Golden_Case, context.temp_allocator)
	i := 0
	for i < len(lines) {
		words := strings.split(lines[i], " ", context.temp_allocator)
		if !testing.expectf(t, len(words) == 3 && words[0] == "case", "line %d: not a case: %q", i, lines[i]) {
			return nil
		}
		i += 1
		start := i
		for i < len(lines) && !strings.has_prefix(lines[i], "case ") {
			i += 1
		}
		data, ok := golden_unhex(words[2])
		if !testing.expectf(t, ok, "%s: bad hex", words[1]) {
			return nil
		}
		append(&cases, Golden_Case{name = words[1], data = data, expected = lines[start:i]})
	}
	return cases[:]
}

@(test)
port__decoder__property__string_layers_decode_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := golden_read_lines(t, "property_cases.txt")
	if lines == nil {
		return
	}
	cases := golden_cases(t, lines)
	unverified := 0
	for c in cases {
		// The errors the oracle reports, from the golden's own lines.
		rust_errors := make(map[int]string, context.temp_allocator)
		layer := -1
		for line in c.expected {
			if strings.has_prefix(line, "layer ") {
				layer += 1
			} else if rest, ok := strings.substring_from(line, len("decode !"));
			   ok && strings.has_prefix(line, "decode !") {
				rust_errors[layer] = rest
			}
		}
		got := make([dynamic]string, context.temp_allocator)
		s := golden_sink_make(&got)
		defer strings.builder_destroy(&s.b)
		golden_dump(c.data, &s, rust_errors, &unverified)
		for i in 0 ..< max(len(got), len(c.expected)) {
			g := got[i] if i < len(got) else "<end>"
			w := c.expected[i] if i < len(c.expected) else "<end>"
			if g != w {
				testing.expectf(t, false, "%s: line %d: got %q, expected %q", c.name, i, g, w)
				break
			}
		}
	}
	testing.expect_value(t, len(cases), 40)
	log.infof("%d layers fail in geometry, which this test does not decode", unverified)
}

@(test)
port__decoder__property__decode_goldens_decode_as_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := golden_read_lines(t, "property.tsv")
	decode_cases := golden_cases(t, golden_read_lines(t, "cases.txt"))
	if rows == nil || decode_cases == nil {
		return
	}
	unverified := 0
	for row in rows {
		fields := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) >= 6, "%s: %d columns", row, len(fields)) {
			return
		}
		a, a_ok := strconv.parse_int(fields[2], 10)
		v, v_ok := strconv.parse_u64_of_base(fields[3], 10)
		if !testing.expectf(t, a_ok && v_ok, "%s: bad operands", row) {
			return
		}
		data := make([dynamic]u8, context.temp_allocator)
		if name, is_case := strings.substring_from(fields[0], len("case:"));
		   is_case && strings.has_prefix(fields[0], "case:") {
			found := false
			for c in decode_cases {
				if c.name == name {
					append(&data, ..c.data)
					found = true
				}
			}
			if !testing.expectf(t, found, "%s: no such case in cases.txt", name) {
				continue
			}
		} else if strings.has_prefix(fields[0], "testdata/") {
			bytes, err := os.read_entire_file(testkit.package_file(fields[0]), context.temp_allocator)
			if !testing.expectf(t, err == nil, "could not read %s: %v", fields[0], os.error_string(err)) {
				continue
			}
			append(&data, ..bytes)
		} else {
			bytes, ok := testkit.read_crate_file(t, "", fields[0], context.temp_allocator)
			if !ok {
				continue
			}
			append(&data, ..bytes)
		}
		switch fields[1] {
		case "-":
		case "cut":
			if a < len(data) {
				resize(&data, a)
			}
		case "set":
			if a < len(data) {
				data[a] = u8(v)
			}
		case "del":
			if a < len(data) {
				ordered_remove(&data, a)
			}
		case "ins":
			inject_at(&data, min(a, len(data)), u8(v))
		case:
			testing.expectf(t, false, "%s: unknown op", row)
			return
		}
		rust_errors := make(map[int]string, context.temp_allocator)
		for field in fields[6:] {
			eq := strings.index_byte(field, '=')
			layer, ok := strconv.parse_int(field[:max(eq, 0)], 10)
			if !testing.expectf(t, eq > 0 && ok, "%s: bad error field %q", row, field) {
				return
			}
			rust_errors[layer] = field[eq + 1:]
		}
		s := golden_sink_make(nil)
		defer strings.builder_destroy(&s.b)
		golden_dump(data[:], &s, rust_errors, &unverified)
		got := fmt.tprintf("%d\t%016x", s.count, s.fnv)
		key := strings.join(fields[:4], "\t", context.temp_allocator)
		expected := v2_outcome(key) or_else strings.join(fields[4:6], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s: got %s, expected %s", row, got, expected)
	}
	testing.expect_value(t, len(rows), 560)
	log.infof("%d layers fail in geometry, which this test does not decode", unverified)
}

@(test)
port__decoder__property__parsed_strings_accessors_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := golden_read_lines(t, "strings.txt")
	if lines == nil {
		return
	}
	d := decoder_default()
	defer decoder_destroy(&d)
	cases, rejected := 0, 0
	// The column before, when it decoded.
	previous: Maybe(Parsed_Strings)
	defer if prev, ok := &previous.?; ok {
		parsed_strings_destroy(prev)
	}
	i := 0
	for i < len(lines) {
		words := strings.split(lines[i], " ", context.temp_allocator)
		if !testing.expectf(t, len(words) == 4 && words[0] == "strings", "line %d: not a column: %q", i, lines[i]) {
			return
		}
		i += 1
		start := i
		for i < len(lines) && !strings.has_prefix(lines[i], "strings ") {
			i += 1
		}
		lengths := make([dynamic]u32, context.temp_allocator)
		rows := make([dynamic]bool, context.temp_allocator)
		if words[2] != "." {
			for length in strings.split(words[2], ",", context.temp_allocator) {
				append(&rows, length != "-")
				if length == "-" {
					continue
				}
				v, ok := strconv.parse_u64(length, 10)
				if !testing.expectf(t, ok && v <= u64(max(u32)), "%q: bad length %q", lines[start - 1], length) {
					return
				}
				append(&lengths, u32(v))
			}
		}
		corpus: string
		if words[3] != "-" {
			data, ok := golden_unhex(words[3])
			if !testing.expectf(t, ok, "%q: bad hex", lines[start - 1]) {
				return
			}
			corpus = string(data)
		}
		presence: Maybe(Bit_Slice)
		if len(lengths) != len(rows) {
			presence = presence_bits(rows[:])
		}

		got := make([dynamic]string, context.temp_allocator)
		s := golden_sink_make(&got)
		defer strings.builder_destroy(&s.b)
		decoder_reset_budget(&d)
		column, err := parsed_strings_plain(words[1], corpus, false, lengths[:], presence, &d)
		if err != nil {
			rejected += 1
			fmt.sbprintf(&s.b, "!%s", golden_error(err))
			golden_emit(&s)
		} else {
			fmt.sbprintf(&s.b, "count %d", parsed_strings_feature_count(&column))
			golden_emit(&s)
			golden_strings(&s, &column)
			if prev, ok := &previous.?; ok {
				fmt.sbprintf(&s.b, "eq %d", u8(parsed_strings_equal(&column, prev)))
				golden_emit(&s)
				parsed_strings_destroy(prev)
			}
			previous = column
		}

		expected := lines[start:i]
		for j in 0 ..< max(len(got), len(expected)) {
			g := got[j] if j < len(got) else "<end>"
			w := expected[j] if j < len(expected) else "<end>"
			if g != w {
				testing.expectf(t, false, "%q: line %d: got %q, expected %q", lines[start - 1], j, g, w)
				break
			}
		}
		cases += 1
	}
	testing.expect_value(t, cases, 400)
	testing.expect_value(t, rejected, 116)
}
