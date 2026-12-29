#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

@(test)
port__utils__serialize__write_u8_appends_the_byte :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make([dynamic]u8)
	defer delete(buf)
	append(&buf, 7)
	append(&buf, 0xff)
	testing.expect(t, slice.equal(buf[:], []u8{7, 0xff}))
}

@(test)
port__utils__serialize__write_string_prefixes_its_byte_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make([dynamic]u8)
	defer delete(buf)
	testing.expect_value(t, dynamic_write_string(&buf, "h\u00e9llo"), nil)
	testing.expect(t, slice.equal(buf[:], []u8{6, 'h', 0xc3, 0xa9, 'l', 'l', 'o'}))

	// A length past 127 takes two varint bytes.
	clear(&buf)
	long := make([]u8, 200)
	defer delete(long)
	slice.fill(long, 'x')
	testing.expect_value(t, dynamic_write_string(&buf, string(long)), nil)
	testing.expect_value(t, len(buf), 202)
	testing.expect(t, slice.equal(buf[:2], []u8{0xc8, 0x01}))

	clear(&buf)
	testing.expect_value(t, dynamic_write_string(&buf, ""), nil)
	testing.expect(t, slice.equal(buf[:], []u8{0}))
}

@(test)
port__utils__serialize__strings_to_lengths_gives_byte_lengths :: proc(t: ^testing.T) {
	testkit.begin(t)
	lengths, err := strings_to_lengths({"", "a", "h\u00e9llo", "four"})
	defer delete(lengths)
	testing.expect_value(t, err, nil)
	testing.expect(t, slice.equal(lengths[:], []u32{0, 1, 6, 4}))
}

@(test)
port__utils__serialize__write_stream_round_trips_through_parse_stream :: proc(t: ^testing.T) {
	testkit.begin(t)
	stream := Encoded_Stream {
		meta = Stream_Meta {
			stream_type = Dictionary_Type.None,
			encoding = Int_Encoding{logical = Int_Logical(Int_Logical_None{}), physical = Physical_Encoding_Var_Int{}},
			num_values = 3,
		},
	}
	append(&stream.data, 1, 2, 3)
	defer encoded_stream_destroy(&stream)
	buf := make([dynamic]u8)
	defer delete(buf)
	testing.expect_value(t, dynamic_write_stream(&buf, &stream), nil)

	p := parser_default()
	rest, parsed, err := parse_stream(buf[:], .Int, &p)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(rest), 0)
	testing.expect(t, parsed.meta == stream.meta)
	testing.expect(t, slice.equal(parsed.data, stream.data[:]))
}

@(test)
port__utils__serialize__write_boolean_stream_round_trips_through_parse_bool_stream :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Ten booleans in three bytes of byte-RLE: a reader derives the RLE
	// counts from the value count and the byte length, so none are written.
	stream := Encoded_Stream {
		meta = Stream_Meta {
			stream_type = Stream_Type_Present{},
			encoding = Int_Encoding {
				logical = Bool_Logical(Rle_Meta{runs = 2, num_rle_values = 3}),
				physical = Physical_Encoding_None{},
			},
			num_values = 10,
		},
	}
	append(&stream.data, 0xfe, 0xff, 0x03)
	defer encoded_stream_destroy(&stream)
	buf := make([dynamic]u8)
	defer delete(buf)
	testing.expect_value(t, dynamic_write_boolean_stream(&buf, &stream), nil)

	header := make([dynamic]u8)
	defer delete(header)
	testing.expect_value(t, write_stream_meta(&stream.meta, &header, true, 3), nil)
	testing.expect(t, slice.equal(buf[:len(header)], header[:]))

	p := parser_default()
	rest, parsed, err := parse_bool_stream(buf[:], &p)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(rest), 0)
	testing.expect(t, parsed.meta == stream.meta)
	testing.expect(t, slice.equal(parsed.data, stream.data[:]))
}
