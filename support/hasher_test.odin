#+test
#+private file
package mln_support

import "core:testing"
import "mln:support/testkit"

@(test)
port__hasher__hashes_equal_rusts_default_hasher :: proc(t: ^testing.T) {
	testkit.begin(t)
	empty := hasher_make()
	testing.expect_value(t, hasher_finish(&empty), 0xd1fba762150c532c)
	zero: Hasher // the zero value is a fresh hasher
	testing.expect_value(t, hasher_finish(&zero), 0xd1fba762150c532c)

	a := hasher_make()
	hasher_write_u64(&a, 1) // a variant's index
	hasher_write_string(&a, "ab")
	testing.expect_value(t, hasher_finish(&a), 0xfd3c7a1b82ad6af5)

	b := hasher_make()
	hasher_write_string(&b, "a")
	hasher_write_string(&b, "b")
	testing.expect_value(t, hasher_finish(&b), 0xf0aee6ac412cb313)

	c := hasher_make()
	hasher_write_u8(&c, 7)
	hasher_write_u32(&c, 0xdead_beef)
	hasher_write_u64(&c, max(u64))
	testing.expect_value(t, hasher_finish(&c), 0xe0fe983533a07a34)

	d := hasher_make()
	hasher_write_u64(&d, 2) // discriminant(&E::C)
	hasher_write_u8(&d, 1) // true
	hasher_write_u32(&d, u32('é'))
	testing.expect_value(t, hasher_finish(&d), 0xc78962acccfead54)
}

@(test)
port__hasher__finish_does_not_consume_the_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes: [100]u8
	for &b, i in bytes {
		b = u8(i)
	}
	whole := hasher_make()
	hasher_write_bytes(&whole, bytes[:])
	testing.expect_value(t, hasher_finish(&whole), 0x1c6a66e1506e7908)
	split: Hasher
	hasher_write_bytes(&split, bytes[:37])
	_ = hasher_finish(&split)
	hasher_write_bytes(&split, bytes[37:])
	testing.expect_value(t, hasher_finish(&split), 0x1c6a66e1506e7908)
	testing.expect_value(t, hasher_finish(&split), 0x1c6a66e1506e7908)
}
