#+test
#+private file
package mln_third_party_mlt_core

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
