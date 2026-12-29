#+test
#+private file
package mln_style

import "core:testing"
import "mln:support/testkit"

@(test)
port__hash__bytes_hash_alike_only_when_equal :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, hash_bytes([]u8{1, 2}), hash_bytes([]u8{1, 2}))
	testing.expect(t, hash_bytes([]u8{1, 2}) != hash_bytes([]u8{2, 1}))
	testing.expect(t, hash_bytes([]u8{0}) != hash_bytes([]u8{0, 0}) && hash_bytes({}) != hash_bytes([]u8{0}))
}
