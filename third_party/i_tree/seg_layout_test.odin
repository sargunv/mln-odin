#+test
#+private file
package mln_third_party_i_tree

import "core:testing"
import "mln:support/testkit"

@(test)
port__seg__layout__tests__test_00 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout, ok := layout_make(i32(0), 31)
	if !testing.expect(t, ok) {
		return
	}
	for i in i32(0) ..< 31 {
		testing.expect_value(t, layout_index(&layout, i), u32(i))
	}
}

@(test)
port__seg__layout__tests__test_01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout, ok := layout_make(i32(0), 63)
	if !testing.expect(t, ok) {
		return
	}
	for i in i32(0) ..< 63 {
		testing.expect_value(t, layout_index(&layout, i), u32(i / 2))
	}
}

@(test)
port__seg__layout__tests__test_02 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout, ok := layout_make(i32(-63), 0)
	if !testing.expect(t, ok) {
		return
	}
	for i in i32(-63) ..< 0 {
		testing.expect_value(t, layout_index(&layout, i), u32((i + 63) / 2))
	}
}

@(test)
port__seg__layout__tests__test_03 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout, ok := layout_make(i32(-10240), 15360)
	if !testing.expect(t, ok) {
		return
	}
	m0 := layout_insert_mask(&layout, -10240, 10240)
	m1 := layout_intersect_mask(&layout, -10240, -10240)
	inter := m0 & m1

	testing.expect(t, inter != 0)
}

@(test)
port__seg__layout__tests__test_full_i32_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout, ok := layout_make(min(i32), max(i32))
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, layout_index(&layout, min(i32)), 0)
	testing.expect_value(t, layout_index(&layout, max(i32)), 31)
}

@(test)
port__seg__layout__tests__test_full_i64_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout, ok := layout_make(min(i64), max(i64))
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, layout_index(&layout, min(i64)), 0)
	testing.expect_value(t, layout_index(&layout, max(i64)), 31)
}
