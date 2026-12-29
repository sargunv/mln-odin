#+test
#+private file
package mln_third_party_buffa

// Differential tests of the wire reader against the oracle's results in
// testdata/ (testdata/README.md): edge cases and pseudo-random inputs through
// every decoder (cases.tsv), mln-rs's glyph PBFs and vector tiles
// walked as protobuf messages (corpus.tsv), and the wire type, wire type check
// and error texts (scalars.tsv).

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// How many levels of length-delimited payloads `walk` descends into below
// the top-level message, as the oracle's `WALK_DEPTH`.
WALK_DEPTH :: u32(4)

all_wire_types := [6]Wire_Type{.Varint, .Fixed64, .Length_Delimited, .Start_Group, .End_Group, .Fixed32}

// The rows of the golden `name` other than comments, split at tabs, in temp
// memory; nil after failing the test.
read_rows :: proc(t: ^testing.T, name: string) -> [][]string {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	rows := make([dynamic][]string, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		append(&rows, strings.split(line, "\t", context.temp_allocator))
	}
	return rows[:]
}

// The error's label in the goldens: its name there, then its fields separated
// by spaces. In temp memory.
label :: proc(err: Decode_Error) -> string {
	switch e in err {
	case Decode_Error_Unexpected_Eof:
		return "UnexpectedEof"
	case Decode_Error_Varint_Too_Long:
		return "VarintTooLong"
	case Decode_Error_Invalid_Wire_Type:
		return fmt.tprintf("InvalidWireType %d", u32(e))
	case Decode_Error_Invalid_Field_Number:
		return "InvalidFieldNumber"
	case Decode_Error_Message_Too_Large:
		return "MessageTooLarge"
	case Decode_Error_Wire_Type_Mismatch:
		return fmt.tprintf("WireTypeMismatch %d %d %d", e.field_number, e.expected, e.actual)
	case Decode_Error_Invalid_Utf8:
		return "InvalidUtf8"
	case Decode_Error_Recursion_Limit_Exceeded:
		return "RecursionLimitExceeded"
	case Decode_Error_Invalid_End_Group:
		return fmt.tprintf("InvalidEndGroup %d", u32(e))
	case Decode_Error_Element_Memory_Limit_Exceeded:
		return "ElementMemoryLimitExceeded"
	}
	return "Ok"
}

// The error a label names; ok = false for an unknown label.
parse_label :: proc(s: string) -> (err: Decode_Error, ok: bool) {
	words := strings.split(s, " ", context.temp_allocator)
	numbers := make([]u64, len(words), context.temp_allocator)
	for word, i in words[1:] {
		numbers[i] = strconv.parse_u64_of_base(word, 10) or_return
	}
	switch words[0] {
	case "UnexpectedEof":
		return Decode_Error_Unexpected_Eof{}, len(words) == 1
	case "VarintTooLong":
		return Decode_Error_Varint_Too_Long{}, len(words) == 1
	case "InvalidWireType":
		return Decode_Error_Invalid_Wire_Type(numbers[0]), len(words) == 2
	case "InvalidFieldNumber":
		return Decode_Error_Invalid_Field_Number{}, len(words) == 1
	case "MessageTooLarge":
		return Decode_Error_Message_Too_Large{}, len(words) == 1
	case "WireTypeMismatch":
		if len(words) != 4 {
			return nil, false
		}
		return Decode_Error_Wire_Type_Mismatch {
				field_number = u32(numbers[0]),
				expected = u8(numbers[1]),
				actual = u8(numbers[2]),
			},
			true
	case "InvalidUtf8":
		return Decode_Error_Invalid_Utf8{}, len(words) == 1
	case "RecursionLimitExceeded":
		return Decode_Error_Recursion_Limit_Exceeded{}, len(words) == 1
	case "InvalidEndGroup":
		return Decode_Error_Invalid_End_Group(numbers[0]), len(words) == 2
	case "ElementMemoryLimitExceeded":
		return Decode_Error_Element_Memory_Limit_Exceeded{}, len(words) == 1
	}
	return nil, false
}

// The error's text (`decode_error_format`), in temp memory.
display :: proc(err: Decode_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	decode_error_format(&b, err)
	return strings.to_string(b)
}

// A walk's events: their count and the FNV-1a 64 hash of their lines, each
// followed by `\n`.
Trace :: struct {
	events: u64,
	fnv:    u64,
	line:   strings.Builder,
}

trace_line :: proc(trace: ^Trace) {
	trace.events += 1
	for b in transmute([]u8)strings.to_string(trace.line) {
		trace.fnv ~= u64(b)
		trace.fnv *= 0x0000_0100_0000_01b3
	}
	trace.fnv ~= u64('\n')
	trace.fnv *= 0x0000_0100_0000_01b3
	strings.builder_reset(&trace.line)
}

trace_text :: proc(trace: ^Trace, text: string) {
	strings.write_string(&trace.line, text)
	trace_line(trace)
}

write_error :: proc(b: ^strings.Builder, err: Decode_Error) {
	strings.write_byte(b, '!')
	decode_error_format(b, err)
}

// The oracle's `walk`: each field's tag (and whether it is length-delimited),
// then its value through every decoder of its wire type, each on a copy of
// the cursor, before the cursor moves past it; a length-delimited payload is
// walked as a message too while `depth` lasts. Stops at the first error that
// leaves the cursor where it cannot go on.
walk :: proc(cur: ^[]u8, depth: u32, trace: ^Trace) {
	b := &trace.line
	for len(cur^) != 0 {
		tag, err := tag_decode(cur)
		if err != nil {
			strings.write_string(b, "tag ")
			write_error(b, err)
			trace_line(trace)
			return
		}
		fmt.sbprintf(b, "tag %d/%d ", tag.field_number, u8(tag.wire_type))
		if check := check_wire_type(tag, .Length_Delimited); check != nil {
			write_error(b, check)
		} else {
			strings.write_string(b, "ok")
		}
		trace_line(trace)
		switch tag.wire_type {
		case .Varint:
			strings.write_string(b, "varint")
			{
				c := cur^
				v, e := decode_int32(&c)
				write_value(b, v, e)
			}
			{
				c := cur^
				v, e := decode_int64(&c)
				write_value(b, v, e)
			}
			{
				c := cur^
				v, e := decode_uint32(&c)
				write_value(b, v, e)
			}
			{
				c := cur^
				v, e := decode_uint64(&c)
				write_value(b, v, e)
			}
			{
				c := cur^
				v, e := decode_sint32(&c)
				write_value(b, v, e)
			}
			{
				c := cur^
				v, e := decode_sint64(&c)
				write_value(b, v, e)
			}
			{
				c := cur^
				v, e := decode_bool(&c)
				write_value(b, v, e)
			}
			trace_line(trace)
			if _, e := decode_varint(cur); e != nil {
				strings.write_string(b, "varint ")
				write_error(b, e)
				trace_line(trace)
				return
			}
		case .Fixed64:
			c := cur^
			v, e := decode_double(&c)
			strings.write_string(b, "double ")
			if e != nil {
				write_error(b, e)
			} else {
				fmt.sbprintf(b, "%016x", transmute(u64)v)
			}
			trace_line(trace)
			if e = skip_field_depth(tag, cur, RECURSION_LIMIT); e != nil {
				strings.write_string(b, "skip ")
				write_error(b, e)
				trace_line(trace)
				return
			}
		case .Fixed32:
			c := cur^
			v, e := decode_float(&c)
			strings.write_string(b, "float ")
			if e != nil {
				write_error(b, e)
			} else {
				fmt.sbprintf(b, "%08x", transmute(u32)v)
			}
			trace_line(trace)
			if e = skip_field_depth(tag, cur, RECURSION_LIMIT); e != nil {
				strings.write_string(b, "skip ")
				write_error(b, e)
				trace_line(trace)
				return
			}
		case .Length_Delimited:
			c := cur^
			s, e := borrow_str(&c)
			strings.write_string(b, "str ")
			if e != nil {
				write_error(b, e)
			} else {
				fmt.sbprintf(b, "%d", len(s))
			}
			fmt.sbprintf(b, " %d", len(c))
			trace_line(trace)
			payload: []u8
			payload, e = borrow_bytes(cur)
			if e != nil {
				strings.write_string(b, "bytes ")
				write_error(b, e)
				trace_line(trace)
				return
			}
			fmt.sbprintf(b, "bytes %d %d", len(payload), count_varints(payload))
			trace_line(trace)
			if depth > 0 {
				sub := payload
				trace_text(trace, "{")
				walk(&sub, depth - 1, trace)
				trace_text(trace, "}")
			}
		case .Start_Group, .End_Group:
			if e := skip_field_depth(tag, cur, depth); e != nil {
				strings.write_string(b, "group ")
				write_error(b, e)
				trace_line(trace)
				return
			}
			trace_text(trace, "group ok")
		}
	}
}

write_value :: proc(b: ^strings.Builder, v: $T, err: Decode_Error) {
	strings.write_byte(b, ' ')
	if err != nil {
		write_error(b, err)
	} else {
		fmt.sbprint(b, v)
	}
}

// `walk` from the top of `data`: events, hash and the bytes left.
walk_all :: proc(data: []u8) -> (events: u64, fnv: u64, remaining: int) {
	trace := Trace {
		fnv  = 0xcbf2_9ce4_8422_2325,
		line = strings.builder_make(context.temp_allocator),
	}
	cur := data
	walk(&cur, WALK_DEPTH, &trace)
	return trace.events, trace.fnv, len(cur)
}

// `value`, or the error's label, as the goldens write a result.
show :: proc(value: string, err: Decode_Error) -> string {
	if err != nil {
		return strings.concatenate({"!", label(err)}, context.temp_allocator)
	}
	return value
}

// The result of op `op` on a fresh cursor over `input`, then `|` and the
// bytes the cursor has left, in temp memory; ok = false for an unknown op.
run_op :: proc(op: string, input: []u8) -> (result: string, ok: bool) {
	c := input
	offset :: proc(p, base: rawptr) -> int {
		return int(uintptr(p) - uintptr(base))
	}
	r: string
	switch op {
	case "tag":
		tag, err := tag_decode(&c)
		r = show(fmt.tprintf("%d/%d", tag.field_number, u8(tag.wire_type)), err)
	case "check":
		tag, err := tag_decode(&c)
		parts := make([dynamic]string, context.temp_allocator)
		for wt in all_wire_types {
			append(&parts, show("ok", check_wire_type(tag, wt)))
		}
		r = show(strings.join(parts[:], ",", context.temp_allocator), err)
	case "varint":
		v, err := decode_varint(&c)
		r = show(fmt.tprint(v), err)
	case "int32":
		v, err := decode_int32(&c)
		r = show(fmt.tprint(v), err)
	case "int64":
		v, err := decode_int64(&c)
		r = show(fmt.tprint(v), err)
	case "uint32":
		v, err := decode_uint32(&c)
		r = show(fmt.tprint(v), err)
	case "uint64":
		v, err := decode_uint64(&c)
		r = show(fmt.tprint(v), err)
	case "sint32":
		v, err := decode_sint32(&c)
		r = show(fmt.tprint(v), err)
	case "sint64":
		v, err := decode_sint64(&c)
		r = show(fmt.tprint(v), err)
	case "bool":
		v, err := decode_bool(&c)
		r = show(fmt.tprint(v), err)
	case "float":
		v, err := decode_float(&c)
		r = show(fmt.tprintf("%08x", transmute(u32)v), err)
	case "double":
		v, err := decode_double(&c)
		r = show(fmt.tprintf("%016x", transmute(u64)v), err)
	case "str":
		s, err := borrow_str(&c)
		r = show(fmt.tprintf("%d+%d", offset(raw_data(s), raw_data(input)), len(s)), err)
	case "bytes":
		bytes, err := borrow_bytes(&c)
		r = show(fmt.tprintf("%d+%d", offset(raw_data(bytes), raw_data(input)), len(bytes)), err)
	case "count":
		r = fmt.tprint(count_varints(input))
	case "skip_field3":
		r = show("ok", skip_field(Tag{field_number = 1, wire_type = .Start_Group}, &c))
	case "walk":
		events, fnv, remaining := walk_all(input)
		r = fmt.tprintf("%d/%016x", events, fnv)
		c = c[len(c) - remaining:]
	case:
		if !strings.has_prefix(op, "skip") {
			return "", false
		}
		rest := op[len("skip"):]
		depth := RECURSION_LIMIT
		wt_text := rest
		if at := strings.index_byte(rest, '@'); at >= 0 {
			wt_text = rest[:at]
			d := strconv.parse_u64_of_base(rest[at + 1:], 10) or_return
			depth = u32(d)
		}
		wt := strconv.parse_u64_of_base(wt_text, 10) or_return
		if wt >= len(all_wire_types) {
			return "", false
		}
		r = show("ok", skip_field_depth(Tag{field_number = 1, wire_type = all_wire_types[wt]}, &c, depth))
	}
	return fmt.tprintf("%s|%d", r, len(c)), true
}

// The bytes `hex` spells, in temp memory; ok = false for a malformed one.
parse_hex :: proc(hex_: string) -> (bytes_: []u8, ok: bool) {
	if len(hex_) % 2 != 0 {
		return nil, false
	}
	out := make([]u8, len(hex_) / 2, context.temp_allocator)
	for i in 0 ..< len(out) {
		v := strconv.parse_u64_of_base(hex_[2 * i:2 * i + 2], 16) or_return
		out[i] = u8(v)
	}
	return out, true
}

@(test)
port__golden__cases_decode_as_buffa :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := read_rows(t, "cases.tsv")
	if rows == nil {
		return
	}
	ops: []string
	cases := 0
	for row in rows {
		if row[0] == "ops" {
			ops = row[1:]
			continue
		}
		if !testing.expectf(t, len(row) == 2 + len(ops), "%s: %d columns", row[0], len(row)) {
			return
		}
		input, ok := parse_hex(row[1])
		if !testing.expectf(t, ok, "%s: malformed input", row[0]) {
			return
		}
		for op, i in ops {
			got, known := run_op(op, input)
			if !testing.expectf(t, known, "unknown op %s", op) {
				return
			}
			testing.expectf(
				t,
				got == row[2 + i],
				"%s (%s): %s: got %s, expected %s",
				row[0],
				row[1],
				op,
				got,
				row[2 + i],
			)
		}
		cases += 1
	}
	testing.expectf(t, cases > 700, "only %d cases", cases)
}

@(test)
port__golden__corpus_walks_as_buffa :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := read_rows(t, "corpus.tsv")
	if rows == nil {
		return
	}
	for row in rows {
		if !testing.expectf(t, len(row) == 5, "%s: %d columns", row[0], len(row)) {
			return
		}
		data, ok := testkit.read_crate_file(t, "", row[0])
		if !ok {
			continue
		}
		defer delete(data)
		events, fnv, remaining := walk_all(data)
		got := fmt.tprintf("%d\t%d\t%016x\t%d", len(data), events, fnv, remaining)
		expected := strings.join(row[1:], "\t", context.temp_allocator)
		testing.expectf(t, got == expected, "%s: got %s, expected %s", row[0], got, expected)
	}
	testing.expect_value(t, len(rows), 48)
}

@(test)
port__golden__scalars_and_errors_as_buffa :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := read_rows(t, "scalars.tsv")
	if rows == nil {
		return
	}
	wire_types, checks, errors := 0, 0, 0
	for row in rows {
		switch row[0] {
		case "wire_type":
			value, ok := strconv.parse_u64_of_base(row[1], 10)
			if !testing.expectf(t, ok && len(row) == 3, "malformed row %v", row) {
				return
			}
			wt, err := wire_type_from_u32(u32(value))
			got := show(fmt.tprint(u8(wt)), err)
			testing.expectf(t, got == row[2], "wire_type_from_u32(%d): got %s, expected %s", value, got, row[2])
			wire_types += 1
		case "check":
			if !testing.expectf(t, len(row) == 6, "malformed row %v", row) {
				return
			}
			field_number, ok1 := strconv.parse_u64_of_base(row[1], 10)
			wt, ok2 := strconv.parse_u64_of_base(row[2], 10)
			expected, ok3 := strconv.parse_u64_of_base(row[3], 10)
			if !testing.expectf(t, ok1 && ok2 && ok3 && wt < 6 && expected < 6, "malformed row %v", row) {
				return
			}
			tag := Tag {
				field_number = u32(field_number),
				wire_type    = all_wire_types[wt],
			}
			got := show("ok", check_wire_type(tag, all_wire_types[expected]))
			testing.expectf(
				t,
				got == row[4],
				"check_wire_type(%v, %d): got %s, expected %s",
				tag,
				expected,
				got,
				row[4],
			)
			text := display(wire_type_mismatch(tag, all_wire_types[expected]))
			testing.expectf(
				t,
				text == row[5],
				"wire_type_mismatch(%v, %d): got %q, expected %q",
				tag,
				expected,
				text,
				row[5],
			)
			checks += 1
		case "error":
			if !testing.expectf(t, len(row) == 3, "malformed row %v", row) {
				return
			}
			err, ok := parse_label(row[1])
			if !testing.expectf(t, ok, "unknown error %s", row[1]) {
				return
			}
			testing.expectf(t, label(err) == row[1], "label: got %s, expected %s", label(err), row[1])
			text := display(err)
			testing.expectf(t, text == row[2], "%s: got %q, expected %q", row[1], text, row[2])
			errors += 1
		case:
			testing.expectf(t, false, "unknown row %v", row)
			return
		}
	}
	testing.expect_value(t, wire_types, 12)
	testing.expect_value(t, checks, 144)
	testing.expect_value(t, errors, 14)
	// nil (success) has no text.
	testing.expect_value(t, display(nil), "")
}
