#+test
#+private file
package mln_third_party_mlt_core

import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
port__decoder__root01__tests__parse_layers_rejects_empty_layer_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8 {
		5, // layer size: tag byte + 4-byte body
		1, // tag 0x01
		0, // empty layer name
		0x80,
		0x20, // extent 4096
		0, // column count
	}

	p := parser_default()
	layers, err := parser_parse_layers(&p, bytes)
	defer {
		support.destroy_list(&layers, layer_destroy)
	}
	_, missing := err.(Mlt_Error_Missing_Layer_Name)
	testing.expectf(t, missing, "%v", err)
}

// Four shared dictionary children, each with a 1000-byte prefix and a one-byte suffix.
@(test)
port__decoder__root01__tests__parse_layers_charges_each_shared_dict_child_its_full_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := make([dynamic]u8, context.temp_allocator)
	append(
		&layer,
		..[]u8 {
			0xfe,
			0x07, // layer size: tag byte + 1021-byte body
			1, // tag 0x01
			1,
			'l', // layer name
			0x80,
			0x20, // extent 4096
			1, // column count
			0x1e, // shared dictionary column
			0xe8,
			0x07, // prefix length 1000
		},
	)
	for _ in 0 ..< 1000 {
		append(&layer, 'n')
	}
	append(&layer, 4) // child count
	for suffix in ([]u8{'a', 'b', 'c', 'd'}) {
		append(&layer, 0x1d, 1, suffix) // optional string, one-byte suffix
	}

	error_with_limit :: proc(t: ^testing.T, data: []u8, limit: u32) -> string {
		p := Parser {
			budget = {max_bytes = limit},
		}
		layers, err := parser_parse_layers(&p, data)
		support.destroy_list(&layers, layer_destroy)
		testing.expect(t, err != nil, "a layer cut after its columns")
		text := strings.builder_make(context.temp_allocator)
		mlt_error_format(&text, err)
		return strings.to_string(text)
	}
	testing.expect_value(
		t,
		error_with_limit(t, layer[:], 4003),
		"memory limit exceeded: limit=4003, used=3003, requested=1001",
	)
	testing.expect_value(t, error_with_limit(t, layer[:], 4004), "buffer underflow: needed 1 bytes, but only 0 remain")
}
