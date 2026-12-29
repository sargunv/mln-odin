#+test
#+private file
package mln_third_party_fastpfor

import "core:slice"
import "core:testing"

import "mln:support/testkit"

@(test)
port__rust__fastpfor_codec__tests__narrow_codec_roundtrips_u32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	codec := fast_pfor_codec_default()
	defer fast_pfor_codec_destroy(&codec)
	data := make([dynamic]u32)
	defer delete(data)
	for i in 0 ..< u32(600) {
		append(&data, i)
	}
	enc := make([dynamic]u32)
	defer delete(enc)
	testing.expect_value(t, fast_pfor_codec_encode(&codec, data[:], &enc), nil)
	dec := make([dynamic]u32)
	defer delete(dec)
	testing.expect_value(t, fast_pfor_codec_decode(&codec, enc[:], &dec, nil), nil)
	testing.expect(t, slice.equal(dec[:], data[:]))
}
