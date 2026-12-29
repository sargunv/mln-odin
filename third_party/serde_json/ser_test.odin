#+test
#+private file
package mln_third_party_serde_json

// Tests of the float text and the serializer against the goldens of
// testdata/README.md.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

read_golden :: proc(t: ^testing.T, name: string) -> []u8 {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	return data
}

fnv :: proc(bytes_: []u8) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

Rng :: struct {
	s: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.s ~= r.s << 13
	r.s ~= r.s >> 7
	r.s ~= r.s << 17
	return r.s
}

// The oracle's `random_f64`.
random_f64 :: proc(r: ^Rng, i: u64) -> f64 {
	@(static, rodata)
	POW10 := [12]f64{1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11}
	x := rng_next(r)
	switch i % 4 {
	case 0:
		bits := x
		if (bits >> 52) & 0x7ff == 0x7ff {
			bits ~= 1 << 62
		}
		return transmute(f64)bits
	case 1:
		return f64(x % (1 << 53)) / POW10[int(x >> 58) % 12]
	case 2:
		return f64(x >> (x % 64))
	}
	return transmute(f64)((x & 0x000f_ffff_ffff_ffff) | ((x >> 60) % 3) << 52 | (x & (1 << 63)))
}

// The oracle's `random_f32`.
random_f32 :: proc(r: ^Rng) -> f32 {
	bits := u32(rng_next(r))
	if (bits >> 23) & 0xff == 0xff {
		bits ~= 1 << 30
	}
	return transmute(f32)bits
}

CHUNK :: 10_000

// 200,000 pseudo-random f64s (bit patterns, short decimals, integers,
// subnormals) and 100,000 f32s write as serde_json writes them: each chunk
// hashes as the oracle's does.
@(test)
port__ser__random_floats_write_as_serde_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t, "random.tsv")
	defer delete(data)
	text := string(data)
	r64 := Rng{0x9e37_79b9_7f4a_7c15}
	r32 := Rng{0x2545_f491_4f6c_dd1d}
	chunks := 0
	for line in strings.split_lines_iterator(&text) {
		f := strings.split(line, "\t", context.temp_allocator)
		if len(f) != 3 || (f[0] != "f64_write" && f[0] != "f32_write") {
			continue
		}
		chunk, _ := strconv.parse_u64(f[1])
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		for i in 0 ..< u64(CHUNK) {
			if f[0] == "f64_write" {
				v := random_f64(&r64, chunk * CHUNK + i)
				fmt.sbprintf(&b, "%016x %s\n", transmute(u64)v, to_string(value_from_f64(v), context.temp_allocator))
			} else {
				v := random_f32(&r32)
				s := Serializer {
					b = &b,
				}
				fmt.sbprintf(&b, "%08x ", transmute(u32)v)
				serializer_f32(&s, v)
				strings.write_byte(&b, '\n')
			}
		}
		got := fmt.tprintf("%016x", fnv(b.buf[:]))
		testing.expectf(t, got == f[2], "%s chunk %s: %s, want %s", f[0], f[1], got, f[2])
		chunks += 1
	}
	testing.expect_value(t, chunks, 30)
}

// Floats written directly (`to_string(&f64)`, `to_string(&f32)`) and through
// `json!` (`value_from_f64`, `value_from_f32`), non-finite ones included.
@(test)
port__ser__floats_write_as_serde_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t, "writes.tsv")
	defer delete(data)
	text := string(data)
	count := 0
	for line in strings.split_lines_iterator(&text) {
		f := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(f) == 4, "malformed golden line: %s", line) {
			continue
		}
		bits, _ := strconv.parse_u64_of_base(f[1], 16)
		b := strings.builder_make(context.temp_allocator)
		s := Serializer {
			b = &b,
		}
		json: Value
		if f[0] == "f64" {
			v := transmute(f64)bits
			serializer_f64(&s, v)
			json = value_from_f64(v)
		} else {
			v := transmute(f32)u32(bits)
			serializer_f32(&s, v)
			json = value_from_f32(v)
		}
		testing.expectf(t, strings.to_string(b) == f[2], "%s %s: %s, want %s", f[0], f[1], strings.to_string(b), f[2])
		via_json := to_string(json, context.temp_allocator)
		testing.expectf(t, via_json == f[3], "json!(%s %s): %s, want %s", f[0], f[1], via_json, f[3])
		count += 1
	}
	testing.expect(t, count > 50)
}

// The streaming serializer writes nested structs, compact and pretty.
@(test)
port__ser__serializer_streams_structs :: proc(t: ^testing.T) {
	testkit.begin(t)
	write_report :: proc(s: ^Serializer) {
		serializer_begin_object(s)
		serializer_key(s, "name")
		serializer_str(s, "a\"b")
		serializer_key(s, "scale")
		serializer_f32(s, 0.1)
		serializer_key(s, "runs")
		serializer_begin_array(s)
		for i in 0 ..< 2 {
			serializer_element(s)
			serializer_begin_object(s)
			serializer_key(s, "n")
			serializer_u64(s, u64(i))
			serializer_key(s, "tags")
			serializer_begin_array(s)
			serializer_end_array(s)
			serializer_end_object(s)
		}
		serializer_end_array(s)
		serializer_key(s, "empty")
		serializer_begin_object(s)
		serializer_end_object(s)
		serializer_key(s, "offset")
		serializer_i64(s, -3)
		serializer_end_object(s)
	}
	b := strings.builder_make(context.temp_allocator)
	s := Serializer {
		b = &b,
	}
	write_report(&s)
	testing.expect_value(
		t,
		strings.to_string(b),
		`{"name":"a\"b","scale":0.1,"runs":[{"n":0,"tags":[]},{"n":1,"tags":[]}],"empty":{},"offset":-3}`,
	)
	strings.builder_reset(&b)
	s = Serializer {
		b      = &b,
		pretty = true,
	}
	write_report(&s)
	testing.expect_value(
		t,
		strings.to_string(b),
		"{\n  \"name\": \"a\\\"b\",\n  \"scale\": 0.1,\n  \"runs\": [\n    {\n      \"n\": 0,\n      \"tags\": []\n    },\n" +
		"    {\n      \"n\": 1,\n      \"tags\": []\n    }\n  ],\n  \"empty\": {},\n  \"offset\": -3\n}",
	)
}

// A custom float writer replaces the float text; non-finite floats stay `null`
// and integers keep their text.
@(test)
port__ser__custom_float_writer :: proc(t: ^testing.T) {
	testkit.begin(t)
	// JavaScript drops the ".0" of an integral number.
	js :: proc(b: ^strings.Builder, value: f64) {
		start := strings.builder_len(b^)
		write_f64(b, value)
		if strings.has_suffix(string(b.buf[start:]), ".0") {
			resize(&b.buf, len(b.buf) - 2)
		}
	}
	value := json_array(
		f64(1),
		f64(2.5),
		u64(3),
		value_from_f64(0h7FF0000000000000),
		allocator = context.temp_allocator,
	)
	b := strings.builder_make(context.temp_allocator)
	s := Serializer {
		b         = &b,
		write_f64 = js,
	}
	serializer_value(&s, value)
	testing.expect_value(t, strings.to_string(b), "[1,2.5,3,null]")
	testing.expect_value(t, to_string(value, context.temp_allocator), "[1.0,2.5,3,null]")
}

// `to_bytes` and `to_bytes_pretty` are the strings' bytes; `value_format` is
// `Display` and `{:#}`.
@(test)
port__ser__writers_agree :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := json_object(
		{"a", u64(1)},
		{"b", json_array("x", allocator = context.temp_allocator)},
		allocator = context.temp_allocator,
	)
	testing.expect_value(t, string(to_bytes(value, context.temp_allocator)), `{"a":1,"b":["x"]}`)
	testing.expect_value(
		t,
		string(to_bytes_pretty(value, context.temp_allocator)),
		"{\n  \"a\": 1,\n  \"b\": [\n    \"x\"\n  ]\n}",
	)
	b := strings.builder_make(context.temp_allocator)
	value_format(&b, value)
	testing.expect_value(t, strings.to_string(b), `{"a":1,"b":["x"]}`)
	strings.builder_reset(&b)
	value_format(&b, value, pretty = true)
	testing.expect_value(t, strings.to_string(b), to_string_pretty(value, context.temp_allocator))
	strings.builder_reset(&b)
	write_str(&b, "\x00\x1f\x7f\"\\/é\b\f\n\r\t")
	testing.expect_value(t, strings.to_string(b), `"\u0000\u001f` + "\x7f" + `\"\\/é\b\f\n\r\t"`)
}

@(test)
port__ser__a_document_is_written_by_a_proc_of_its_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	pair_to_json :: proc(self: ^[2]f64, s: ^Serializer) {
		serializer_begin_object(s)
		serializer_key(s, "x")
		serializer_f64(s, self.x)
		serializer_key(s, "y")
		serializer_f64(s, self.y)
		serializer_end_object(s)
	}
	pairs := [][2]f64{{1, 2.5}, {3, 4}}
	testing.expect_value(
		t,
		write_document(&pairs[0], pair_to_json, allocator = context.temp_allocator),
		`{"x":1.0,"y":2.5}`,
	)
	testing.expect_value(
		t,
		write_document(&pairs[1], pair_to_json, true, context.temp_allocator),
		"{\n  \"x\": 3.0,\n  \"y\": 4.0\n}",
	)
	testing.expect_value(
		t,
		write_document_list(pairs, pair_to_json, allocator = context.temp_allocator),
		`[{"x":1.0,"y":2.5},{"x":3.0,"y":4.0}]`,
	)
	testing.expect_value(t, write_document_list(pairs[:0], pair_to_json, true, context.temp_allocator), "[]")
}
