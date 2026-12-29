#+test
#+private file
package mln_third_party_regex

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"

import "mln:support/testkit"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// Helpers. The classes they build live in the temp allocator.

uclass :: proc(ranges: [][2]rune) -> Hir_Class_Unicode {
	rs := make([]Class_Unicode_Range, len(ranges), context.temp_allocator)
	for r, i in ranges {
		rs[i] = class_unicode_range_make(r[0], r[1])
	}
	return hir_class_unicode_make(rs, context.temp_allocator)
}

bclass :: proc(ranges: [][2]u8) -> Class_Bytes {
	rs := make([]Class_Bytes_Range, len(ranges), context.temp_allocator)
	for r, i in ranges {
		rs[i] = class_bytes_range_make(r[0], r[1])
	}
	return class_bytes_make(rs, context.temp_allocator)
}

uranges :: proc(cls: ^Hir_Class_Unicode) -> [][2]rune {
	rs := hir_class_unicode_iter(cls)
	out := make([][2]rune, len(rs), context.temp_allocator)
	for r, i in rs {
		out[i] = {r.start, r.end}
	}
	return out
}

ucasefold :: proc(cls: ^Hir_Class_Unicode) -> Hir_Class_Unicode {
	cls_ := hir_class_unicode_clone(cls, context.temp_allocator)
	hir_class_unicode_case_fold_simple(&cls_)
	return cls_
}

uunion :: proc(cls1: ^Hir_Class_Unicode, cls2: ^Hir_Class_Unicode) -> Hir_Class_Unicode {
	cls_ := hir_class_unicode_clone(cls1, context.temp_allocator)
	hir_class_unicode_union(&cls_, cls2)
	return cls_
}

uintersect :: proc(cls1: ^Hir_Class_Unicode, cls2: ^Hir_Class_Unicode) -> Hir_Class_Unicode {
	cls_ := hir_class_unicode_clone(cls1, context.temp_allocator)
	hir_class_unicode_intersect(&cls_, cls2)
	return cls_
}

udifference :: proc(cls1: ^Hir_Class_Unicode, cls2: ^Hir_Class_Unicode) -> Hir_Class_Unicode {
	cls_ := hir_class_unicode_clone(cls1, context.temp_allocator)
	hir_class_unicode_difference(&cls_, cls2)
	return cls_
}

usymdifference :: proc(cls1: ^Hir_Class_Unicode, cls2: ^Hir_Class_Unicode) -> Hir_Class_Unicode {
	cls_ := hir_class_unicode_clone(cls1, context.temp_allocator)
	hir_class_unicode_symmetric_difference(&cls_, cls2)
	return cls_
}

unegate :: proc(cls: ^Hir_Class_Unicode) -> Hir_Class_Unicode {
	cls_ := hir_class_unicode_clone(cls, context.temp_allocator)
	hir_class_unicode_negate(&cls_)
	return cls_
}

branges :: proc(cls: ^Class_Bytes) -> [][2]u8 {
	rs := class_bytes_iter(cls)
	out := make([][2]u8, len(rs), context.temp_allocator)
	for r, i in rs {
		out[i] = {r.start, r.end}
	}
	return out
}

bcasefold :: proc(cls: ^Class_Bytes) -> Class_Bytes {
	cls_ := class_bytes_clone(cls, context.temp_allocator)
	class_bytes_case_fold_simple(&cls_)
	return cls_
}

bunion :: proc(cls1: ^Class_Bytes, cls2: ^Class_Bytes) -> Class_Bytes {
	cls_ := class_bytes_clone(cls1, context.temp_allocator)
	class_bytes_union(&cls_, cls2)
	return cls_
}

bintersect :: proc(cls1: ^Class_Bytes, cls2: ^Class_Bytes) -> Class_Bytes {
	cls_ := class_bytes_clone(cls1, context.temp_allocator)
	class_bytes_intersect(&cls_, cls2)
	return cls_
}

bdifference :: proc(cls1: ^Class_Bytes, cls2: ^Class_Bytes) -> Class_Bytes {
	cls_ := class_bytes_clone(cls1, context.temp_allocator)
	class_bytes_difference(&cls_, cls2)
	return cls_
}

bsymdifference :: proc(cls1: ^Class_Bytes, cls2: ^Class_Bytes) -> Class_Bytes {
	cls_ := class_bytes_clone(cls1, context.temp_allocator)
	class_bytes_symmetric_difference(&cls_, cls2)
	return cls_
}

bnegate :: proc(cls: ^Class_Bytes) -> Class_Bytes {
	cls_ := class_bytes_clone(cls, context.temp_allocator)
	class_bytes_negate(&cls_)
	return cls_
}

// `assert_eq!(expected, uranges(&cls))`.
expect_uranges :: proc(t: ^testing.T, expected: [][2]rune, cls: ^Hir_Class_Unicode, loc := #caller_location) {
	got := uranges(cls)
	testing.expectf(t, slice.equal(expected, got), "expected %v, got %v", expected, got, loc = loc)
}

// `assert_eq!(expected, branges(&cls))`.
expect_branges :: proc(t: ^testing.T, expected: [][2]u8, cls: ^Class_Bytes, loc := #caller_location) {
	got := branges(cls)
	testing.expectf(t, slice.equal(expected, got), "expected %v, got %v", expected, got, loc = loc)
}

// `assert_eq!(expected, got)` of two Unicode classes.
expect_uclass :: proc(t: ^testing.T, expected: Hir_Class_Unicode, got: Hir_Class_Unicode, loc := #caller_location) {
	expected, got := expected, got
	testing.expectf(
		t,
		hir_class_unicode_equal(&expected, &got),
		"expected %v, got %v",
		uranges(&expected),
		uranges(&got),
		loc = loc,
	)
}

// `assert_eq!(expected, got)` of two byte classes.
expect_bclass :: proc(t: ^testing.T, expected: Class_Bytes, got: Class_Bytes, loc := #caller_location) {
	expected, got := expected, got
	testing.expectf(
		t,
		class_bytes_equal(&expected, &got),
		"expected %v, got %v",
		branges(&expected),
		branges(&got),
		loc = loc,
	)
}

@(test)
port__hir__tests__class_range_canonical_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	range := class_unicode_range_make('\u00FF', '\x00')
	testing.expect_value(t, range.start, '\x00')
	testing.expect_value(t, range.end, '\u00FF')
}

@(test)
port__hir__tests__class_range_canonical_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	range := class_bytes_range_make(0xFF, 0x00)
	testing.expect_value(t, range.start, 0x00)
	testing.expect_value(t, range.end, 0xFF)
}

@(test)
port__hir__tests__class_canonicalize_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		cls := uclass({{'a', 'c'}, {'x', 'z'}})
		expected := [][2]rune{{'a', 'c'}, {'x', 'z'}}
		expect_uranges(t, expected, &cls)
	}
	{
		cls := uclass({{'x', 'z'}, {'a', 'c'}})
		expected := [][2]rune{{'a', 'c'}, {'x', 'z'}}
		expect_uranges(t, expected, &cls)
	}
	{
		cls := uclass({{'x', 'z'}, {'w', 'y'}})
		expected := [][2]rune{{'w', 'z'}}
		expect_uranges(t, expected, &cls)
	}
	{
		cls := uclass({{'c', 'f'}, {'a', 'g'}, {'d', 'j'}, {'a', 'c'}, {'m', 'p'}, {'l', 's'}})
		expected := [][2]rune{{'a', 'j'}, {'l', 's'}}
		expect_uranges(t, expected, &cls)
	}
	{
		cls := uclass({{'x', 'z'}, {'u', 'w'}})
		expected := [][2]rune{{'u', 'z'}}
		expect_uranges(t, expected, &cls)
	}
	{
		cls := uclass({{'\x00', '\U0010FFFF'}, {'\x00', '\U0010FFFF'}})
		expected := [][2]rune{{'\x00', '\U0010FFFF'}}
		expect_uranges(t, expected, &cls)
	}
	{
		cls := uclass({{'a', 'a'}, {'b', 'b'}})
		expected := [][2]rune{{'a', 'b'}}
		expect_uranges(t, expected, &cls)
	}
}

@(test)
port__hir__tests__class_canonicalize_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		cls := bclass({{'a', 'c'}, {'x', 'z'}})
		expected := [][2]u8{{'a', 'c'}, {'x', 'z'}}
		expect_branges(t, expected, &cls)
	}
	{
		cls := bclass({{'x', 'z'}, {'a', 'c'}})
		expected := [][2]u8{{'a', 'c'}, {'x', 'z'}}
		expect_branges(t, expected, &cls)
	}
	{
		cls := bclass({{'x', 'z'}, {'w', 'y'}})
		expected := [][2]u8{{'w', 'z'}}
		expect_branges(t, expected, &cls)
	}
	{
		cls := bclass({{'c', 'f'}, {'a', 'g'}, {'d', 'j'}, {'a', 'c'}, {'m', 'p'}, {'l', 's'}})
		expected := [][2]u8{{'a', 'j'}, {'l', 's'}}
		expect_branges(t, expected, &cls)
	}
	{
		cls := bclass({{'x', 'z'}, {'u', 'w'}})
		expected := [][2]u8{{'u', 'z'}}
		expect_branges(t, expected, &cls)
	}
	{
		cls := bclass({{0x00, 0xFF}, {0x00, 0xFF}})
		expected := [][2]u8{{0x00, 0xFF}}
		expect_branges(t, expected, &cls)
	}
	{
		cls := bclass({{'a', 'a'}, {'b', 'b'}})
		expected := [][2]u8{{'a', 'b'}}
		expect_branges(t, expected, &cls)
	}
}

@(test)
port__hir__tests__class_case_fold_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		cls := uclass({{'C', 'F'}, {'A', 'G'}, {'D', 'J'}, {'A', 'C'}, {'M', 'P'}, {'L', 'S'}, {'c', 'f'}})
		expected := uclass({{'A', 'J'}, {'L', 'S'}, {'a', 'j'}, {'l', 's'}, {'\u017F', '\u017F'}})
		expect_uclass(t, expected, ucasefold(&cls))
	}
	{
		cls := uclass({{'A', 'Z'}})
		expected := uclass({{'A', 'Z'}, {'a', 'z'}, {'\u017F', '\u017F'}, {'\u212A', '\u212A'}})
		expect_uclass(t, expected, ucasefold(&cls))
	}
	{
		cls := uclass({{'a', 'z'}})
		expected := uclass({{'A', 'Z'}, {'a', 'z'}, {'\u017F', '\u017F'}, {'\u212A', '\u212A'}})
		expect_uclass(t, expected, ucasefold(&cls))
	}
	{
		cls := uclass({{'A', 'A'}, {'_', '_'}})
		expected := uclass({{'A', 'A'}, {'_', '_'}, {'a', 'a'}})
		expect_uclass(t, expected, ucasefold(&cls))
	}
	{
		cls := uclass({{'A', 'A'}, {'=', '='}})
		expected := uclass({{'=', '='}, {'A', 'A'}, {'a', 'a'}})
		expect_uclass(t, expected, ucasefold(&cls))
	}
	{
		cls := uclass({{'\x00', '\x10'}})
		expect_uclass(t, cls, ucasefold(&cls))
	}
	{
		cls := uclass({{'k', 'k'}})
		expected := uclass({{'K', 'K'}, {'k', 'k'}, {'\u212A', '\u212A'}})
		expect_uclass(t, expected, ucasefold(&cls))
	}
	{
		cls := uclass({{'@', '@'}})
		expect_uclass(t, cls, ucasefold(&cls))
	}
}

@(test)
port__hir__tests__class_case_fold_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		cls := bclass({{'C', 'F'}, {'A', 'G'}, {'D', 'J'}, {'A', 'C'}, {'M', 'P'}, {'L', 'S'}, {'c', 'f'}})
		expected := bclass({{'A', 'J'}, {'L', 'S'}, {'a', 'j'}, {'l', 's'}})
		expect_bclass(t, expected, bcasefold(&cls))
	}
	{
		cls := bclass({{'A', 'Z'}})
		expected := bclass({{'A', 'Z'}, {'a', 'z'}})
		expect_bclass(t, expected, bcasefold(&cls))
	}
	{
		cls := bclass({{'a', 'z'}})
		expected := bclass({{'A', 'Z'}, {'a', 'z'}})
		expect_bclass(t, expected, bcasefold(&cls))
	}
	{
		cls := bclass({{'A', 'A'}, {'_', '_'}})
		expected := bclass({{'A', 'A'}, {'_', '_'}, {'a', 'a'}})
		expect_bclass(t, expected, bcasefold(&cls))
	}
	{
		cls := bclass({{'A', 'A'}, {'=', '='}})
		expected := bclass({{'=', '='}, {'A', 'A'}, {'a', 'a'}})
		expect_bclass(t, expected, bcasefold(&cls))
	}
	{
		cls := bclass({{0x00, 0x10}})
		expect_bclass(t, cls, bcasefold(&cls))
	}
	{
		cls := bclass({{'k', 'k'}})
		expected := bclass({{'K', 'K'}, {'k', 'k'}})
		expect_bclass(t, expected, bcasefold(&cls))
	}
	{
		cls := bclass({{'@', '@'}})
		expect_bclass(t, cls, bcasefold(&cls))
	}
}

@(test)
port__hir__tests__class_negate_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		cls := uclass({{'a', 'a'}})
		expected := uclass({{'\x00', '\x60'}, {'\x62', '\U0010FFFF'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'a', 'a'}, {'b', 'b'}})
		expected := uclass({{'\x00', '\x60'}, {'\x63', '\U0010FFFF'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'a', 'c'}, {'x', 'z'}})
		expected := uclass({{'\x00', '\x60'}, {'\x64', '\x77'}, {'\x7B', '\U0010FFFF'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'\x00', 'a'}})
		expected := uclass({{'\x62', '\U0010FFFF'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'a', '\U0010FFFF'}})
		expected := uclass({{'\x00', '\x60'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'\x00', '\U0010FFFF'}})
		expected := uclass({})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({})
		expected := uclass({{'\x00', '\U0010FFFF'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'\x00', '\U0010FFFD'}, {'\U0010FFFF', '\U0010FFFF'}})
		expected := uclass({{'\U0010FFFE', '\U0010FFFE'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'\x00', '\uD7FF'}})
		expected := uclass({{'\uE000', '\U0010FFFF'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'\x00', '\uD7FE'}})
		expected := uclass({{'\uD7FF', '\U0010FFFF'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'\uE000', '\U0010FFFF'}})
		expected := uclass({{'\x00', '\uD7FF'}})
		expect_uclass(t, expected, unegate(&cls))
	}
	{
		cls := uclass({{'\uE001', '\U0010FFFF'}})
		expected := uclass({{'\x00', '\uE000'}})
		expect_uclass(t, expected, unegate(&cls))
	}
}

@(test)
port__hir__tests__class_negate_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		cls := bclass({{'a', 'a'}})
		expected := bclass({{0x00, 0x60}, {0x62, 0xFF}})
		expect_bclass(t, expected, bnegate(&cls))
	}
	{
		cls := bclass({{'a', 'a'}, {'b', 'b'}})
		expected := bclass({{0x00, 0x60}, {0x63, 0xFF}})
		expect_bclass(t, expected, bnegate(&cls))
	}
	{
		cls := bclass({{'a', 'c'}, {'x', 'z'}})
		expected := bclass({{0x00, 0x60}, {0x64, 0x77}, {0x7B, 0xFF}})
		expect_bclass(t, expected, bnegate(&cls))
	}
	{
		cls := bclass({{0x00, 'a'}})
		expected := bclass({{0x62, 0xFF}})
		expect_bclass(t, expected, bnegate(&cls))
	}
	{
		cls := bclass({{'a', 0xFF}})
		expected := bclass({{0x00, 0x60}})
		expect_bclass(t, expected, bnegate(&cls))
	}
	{
		cls := bclass({{0x00, 0xFF}})
		expected := bclass({})
		expect_bclass(t, expected, bnegate(&cls))
	}
	{
		cls := bclass({})
		expected := bclass({{0x00, 0xFF}})
		expect_bclass(t, expected, bnegate(&cls))
	}
	{
		cls := bclass({{0x00, 0xFD}, {0xFF, 0xFF}})
		expected := bclass({{0xFE, 0xFE}})
		expect_bclass(t, expected, bnegate(&cls))
	}
}

@(test)
port__hir__tests__class_union_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	cls1 := uclass({{'a', 'g'}, {'m', 't'}, {'A', 'C'}})
	cls2 := uclass({{'a', 'z'}})
	expected := uclass({{'a', 'z'}, {'A', 'C'}})
	expect_uclass(t, expected, uunion(&cls1, &cls2))
}

@(test)
port__hir__tests__class_union_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	cls1 := bclass({{'a', 'g'}, {'m', 't'}, {'A', 'C'}})
	cls2 := bclass({{'a', 'z'}})
	expected := bclass({{'a', 'z'}, {'A', 'C'}})
	expect_bclass(t, expected, bunion(&cls1, &cls2))
}

// One case of the intersect, difference and symmetric difference tests:
// `cls1 op cls2 == expected`.
U_Case :: struct {
	cls1, cls2, expected: [][2]rune,
}

B_Case :: struct {
	cls1, cls2, expected: [][2]u8,
}

@(test)
port__hir__tests__class_intersect_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := []U_Case {
		{{}, {{'a', 'a'}}, {}},
		{{{'a', 'a'}}, {{'a', 'a'}}, {{'a', 'a'}}},
		{{{'a', 'a'}}, {{'b', 'b'}}, {}},
		{{{'a', 'a'}}, {{'a', 'c'}}, {{'a', 'a'}}},
		{{{'a', 'b'}}, {{'a', 'c'}}, {{'a', 'b'}}},
		{{{'a', 'b'}}, {{'b', 'c'}}, {{'b', 'b'}}},
		{{{'a', 'b'}}, {{'c', 'd'}}, {}},
		{{{'b', 'c'}}, {{'a', 'd'}}, {{'b', 'c'}}},
		{{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}}, {{'a', 'h'}}, {{'a', 'b'}, {'d', 'e'}, {'g', 'h'}}},
		{
			{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}},
			{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}},
			{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}},
		},
		{{{'a', 'b'}, {'g', 'h'}}, {{'d', 'e'}, {'k', 'l'}}, {}},
		{{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}}, {{'h', 'h'}}, {{'h', 'h'}}},
		{{{'a', 'b'}, {'e', 'f'}, {'i', 'j'}}, {{'c', 'd'}, {'g', 'h'}, {'k', 'l'}}, {}},
		{{{'a', 'b'}, {'c', 'd'}, {'e', 'f'}}, {{'b', 'c'}, {'d', 'e'}, {'f', 'g'}}, {{'b', 'f'}}},
	}
	for c in cases {
		cls1 := uclass(c.cls1)
		cls2 := uclass(c.cls2)
		expected := uclass(c.expected)
		expect_uclass(t, expected, uintersect(&cls1, &cls2))
	}
}

@(test)
port__hir__tests__class_intersect_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := []B_Case {
		{{}, {{'a', 'a'}}, {}},
		{{{'a', 'a'}}, {{'a', 'a'}}, {{'a', 'a'}}},
		{{{'a', 'a'}}, {{'b', 'b'}}, {}},
		{{{'a', 'a'}}, {{'a', 'c'}}, {{'a', 'a'}}},
		{{{'a', 'b'}}, {{'a', 'c'}}, {{'a', 'b'}}},
		{{{'a', 'b'}}, {{'b', 'c'}}, {{'b', 'b'}}},
		{{{'a', 'b'}}, {{'c', 'd'}}, {}},
		{{{'b', 'c'}}, {{'a', 'd'}}, {{'b', 'c'}}},
		{{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}}, {{'a', 'h'}}, {{'a', 'b'}, {'d', 'e'}, {'g', 'h'}}},
		{
			{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}},
			{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}},
			{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}},
		},
		{{{'a', 'b'}, {'g', 'h'}}, {{'d', 'e'}, {'k', 'l'}}, {}},
		{{{'a', 'b'}, {'d', 'e'}, {'g', 'h'}}, {{'h', 'h'}}, {{'h', 'h'}}},
		{{{'a', 'b'}, {'e', 'f'}, {'i', 'j'}}, {{'c', 'd'}, {'g', 'h'}, {'k', 'l'}}, {}},
		{{{'a', 'b'}, {'c', 'd'}, {'e', 'f'}}, {{'b', 'c'}, {'d', 'e'}, {'f', 'g'}}, {{'b', 'f'}}},
	}
	for c in cases {
		cls1 := bclass(c.cls1)
		cls2 := bclass(c.cls2)
		expected := bclass(c.expected)
		expect_bclass(t, expected, bintersect(&cls1, &cls2))
	}
}

@(test)
port__hir__tests__class_difference_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := []U_Case {
		{{{'a', 'a'}}, {{'a', 'a'}}, {}},
		{{{'a', 'a'}}, {}, {{'a', 'a'}}},
		{{}, {{'a', 'a'}}, {}},
		{{{'a', 'z'}}, {{'a', 'a'}}, {{'b', 'z'}}},
		{{{'a', 'z'}}, {{'z', 'z'}}, {{'a', 'y'}}},
		{{{'a', 'z'}}, {{'m', 'm'}}, {{'a', 'l'}, {'n', 'z'}}},
		{{{'a', 'c'}, {'g', 'i'}, {'r', 't'}}, {{'a', 'z'}}, {}},
		{{{'a', 'c'}, {'g', 'i'}, {'r', 't'}}, {{'d', 'v'}}, {{'a', 'c'}}},
		{{{'a', 'c'}, {'g', 'i'}, {'r', 't'}}, {{'b', 'g'}, {'s', 'u'}}, {{'a', 'a'}, {'h', 'i'}, {'r', 'r'}}},
		{
			{{'a', 'c'}, {'g', 'i'}, {'r', 't'}},
			{{'b', 'd'}, {'e', 'g'}, {'s', 'u'}},
			{{'a', 'a'}, {'h', 'i'}, {'r', 'r'}},
		},
		{{{'x', 'z'}}, {{'a', 'c'}, {'e', 'g'}, {'s', 'u'}}, {{'x', 'z'}}},
		{{{'a', 'z'}}, {{'a', 'c'}, {'e', 'g'}, {'s', 'u'}}, {{'d', 'd'}, {'h', 'r'}, {'v', 'z'}}},
	}
	for c in cases {
		cls1 := uclass(c.cls1)
		cls2 := uclass(c.cls2)
		expected := uclass(c.expected)
		expect_uclass(t, expected, udifference(&cls1, &cls2))
	}
}

@(test)
port__hir__tests__class_difference_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := []B_Case {
		{{{'a', 'a'}}, {{'a', 'a'}}, {}},
		{{{'a', 'a'}}, {}, {{'a', 'a'}}},
		{{}, {{'a', 'a'}}, {}},
		{{{'a', 'z'}}, {{'a', 'a'}}, {{'b', 'z'}}},
		{{{'a', 'z'}}, {{'z', 'z'}}, {{'a', 'y'}}},
		{{{'a', 'z'}}, {{'m', 'm'}}, {{'a', 'l'}, {'n', 'z'}}},
		{{{'a', 'c'}, {'g', 'i'}, {'r', 't'}}, {{'a', 'z'}}, {}},
		{{{'a', 'c'}, {'g', 'i'}, {'r', 't'}}, {{'d', 'v'}}, {{'a', 'c'}}},
		{{{'a', 'c'}, {'g', 'i'}, {'r', 't'}}, {{'b', 'g'}, {'s', 'u'}}, {{'a', 'a'}, {'h', 'i'}, {'r', 'r'}}},
		{
			{{'a', 'c'}, {'g', 'i'}, {'r', 't'}},
			{{'b', 'd'}, {'e', 'g'}, {'s', 'u'}},
			{{'a', 'a'}, {'h', 'i'}, {'r', 'r'}},
		},
		{{{'x', 'z'}}, {{'a', 'c'}, {'e', 'g'}, {'s', 'u'}}, {{'x', 'z'}}},
		{{{'a', 'z'}}, {{'a', 'c'}, {'e', 'g'}, {'s', 'u'}}, {{'d', 'd'}, {'h', 'r'}, {'v', 'z'}}},
	}
	for c in cases {
		cls1 := bclass(c.cls1)
		cls2 := bclass(c.cls2)
		expected := bclass(c.expected)
		expect_bclass(t, expected, bdifference(&cls1, &cls2))
	}
}

@(test)
port__hir__tests__class_symmetric_difference_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	cls1 := uclass({{'a', 'm'}})
	cls2 := uclass({{'g', 't'}})
	expected := uclass({{'a', 'f'}, {'n', 't'}})
	expect_uclass(t, expected, usymdifference(&cls1, &cls2))
}

@(test)
port__hir__tests__class_symmetric_difference_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	cls1 := bclass({{'a', 'm'}})
	cls2 := bclass({{'g', 't'}})
	expected := bclass({{'a', 'f'}, {'n', 't'}})
	expect_bclass(t, expected, bsymdifference(&cls1, &cls2))
}

// What the thread of no_stack_overflow_on_drop reports back.
No_Stack_Overflow_Probe :: struct {
	ctx:       runtime.Context,
	not_empty: bool,
}

// We use a thread with an explicit stack size to test that our destructor for
// Hir can handle arbitrarily sized expressions in constant stack space.
@(test)
port__hir__tests__no_stack_overflow_on_drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	run :: proc "c" (arg: rawptr) -> rawptr {
		probe := (^No_Stack_Overflow_Probe)(arg)
		context = probe.ctx
		expr := hir_empty()
		for _ in 0 ..< 100 {
			expr = hir_capture(Capture{index = 1, name = nil, sub = new_clone(expr)})
			expr = hir_repetition(Hir_Repetition{min = 0, max = 1, greedy = true, sub = new_clone(expr)})

			concat := make(Hir_Kind_Concat, 0, 1)
			append(&concat, expr)
			expr = Hir {
				kind  = concat,
				props = properties_empty(context.allocator),
			}
			alternation := make(Hir_Kind_Alternation, 0, 1)
			append(&alternation, expr)
			expr = Hir {
				kind  = alternation,
				props = properties_empty(context.allocator),
			}
		}
		_, is_empty := expr.kind.(Hir_Kind_Empty)
		probe.not_empty = !is_empty
		hir_destroy(&expr, context.allocator)
		return nil
	}

	// We run our test on a thread with a small stack size so we can force the
	// issue more easily.
	//
	// See the corresponding test in syntax_ast_test.odin for context on the
	// specific stack size chosen here.
	probe := No_Stack_Overflow_Probe {
		ctx = context,
	}
	attr: posix.pthread_attr_t
	testing.expect_value(t, posix.pthread_attr_init(&attr), posix.Errno.NONE)
	testing.expect_value(t, posix.pthread_attr_setstacksize(&attr, 16 << 10), posix.Errno.NONE)
	thread: posix.pthread_t
	testing.expect_value(t, posix.pthread_create(&thread, &attr, run, &probe), posix.Errno.NONE)
	testing.expect_value(t, posix.pthread_join(thread), posix.Errno.NONE)
	posix.pthread_attr_destroy(&attr)
	testing.expect(t, probe.not_empty)
}

// The assertion a testdata file writes as `1 << look`.
look_from_repr :: proc(repr: u32) -> (look: Look, ok: bool) {
	if intrinsics.count_ones(repr) != 1 || repr >= 1 << len(Look) {
		return
	}
	return Look(intrinsics.count_trailing_zeros(repr)), true
}

iter_count :: proc(set: Look_Set) -> int {
	n := 0
	for _ in set {
		n += 1
	}
	return n
}

@(test)
port__hir__tests__look_set_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		set := Look_Set{}
		testing.expect_value(t, iter_count(set), 0)
	}
	{
		set := LOOK_SET_FULL
		testing.expect_value(t, iter_count(set), 18)
	}
	{
		set := Look_Set{.Start_LF, .Word_Unicode}
		testing.expect_value(t, iter_count(set), 2)
	}
	{
		set := Look_Set{.Start_LF}
		testing.expect_value(t, iter_count(set), 1)
	}
	{
		set := Look_Set{.Word_Ascii_Negate}
		testing.expect_value(t, iter_count(set), 1)
	}
}

// Returns memory from the temp allocator.
look_set_debug :: proc(set: Look_Set) -> string {
	b := strings.builder_make(context.temp_allocator)
	look_set_debug_format(&b, set)
	return strings.to_string(b)
}

@(test)
port__hir__tests__look_set_debug :: proc(t: ^testing.T) {
	testkit.begin(t)
	res := look_set_debug(Look_Set{})
	testing.expect_value(t, res, "∅")
	res = look_set_debug(LOOK_SET_FULL)
	testing.expect_value(t, res, "Az^$rRbB𝛃𝚩<>〈〉◁▷◀▶")
}

// ---- Golden file helpers ----

// The lines of a testdata file, without the final newline's empty line.
// Returns memory from the temp allocator.
read_lines :: proc(t: ^testing.T, name: string) -> (lines: []string, ok: bool) {
	path := testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil, false
	}
	text := strings.trim_suffix(string(data), "\n")
	return strings.split(text, "\n", context.temp_allocator), true
}

// `[a-b,...]` with the bounds in lowercase hex, as the oracle writes ranges.
write_ranges :: proc(b: ^strings.Builder, rs: []$R) {
	strings.write_byte(b, '[')
	for r, i in rs {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprintf(b, "%x-%x", u32(r.start), u32(r.end))
	}
	strings.write_byte(b, ']')
}

// Returns memory from the temp allocator.
ranges_text :: proc(rs: []$R) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_ranges(&b, rs)
	return strings.to_string(b)
}

// `_` for nil, else the decimal value.
write_opt :: proc(b: ^strings.Builder, v: Maybe(int)) {
	if n, ok := v.?; ok {
		fmt.sbprintf(b, "%d", n)
	} else {
		strings.write_byte(b, '_')
	}
}

write_bool :: proc(b: ^strings.Builder, v: bool) {
	strings.write_byte(b, '1' if v else '0')
}

// The hex digits of `bytes`, lowercase.
write_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	for x in bytes_ {
		fmt.sbprintf(b, "%02x", x)
	}
}

// ---- hirs.tsv: the smart constructors over a construction language ----

// A parser of the construction language of testdata/syntax_hir/README.md.
// Builds from `context.allocator`.
Program :: struct {
	s:  string,
	i:  int,
	ok: bool,
}

program_peek :: proc(p: ^Program) -> u8 {
	return p.s[p.i] if p.i < len(p.s) else 0
}

program_bump :: proc(p: ^Program) -> u8 {
	if p.i >= len(p.s) {
		p.ok = false
		return 0
	}
	c := p.s[p.i]
	p.i += 1
	return c
}

program_expect :: proc(p: ^Program, c_: u8) {
	if program_bump(p) != c_ {
		p.ok = false
	}
}

is_hex_digit :: proc(c_: u8) -> bool {
	return (c_ >= '0' && c_ <= '9') || (c_ >= 'a' && c_ <= 'f') || (c_ >= 'A' && c_ <= 'F')
}

program_hex :: proc(p: ^Program) -> u32 {
	start := p.i
	for p.i < len(p.s) && is_hex_digit(p.s[p.i]) {
		p.i += 1
	}
	n, ok := strconv.parse_u64_of_base(p.s[start:p.i], 16)
	if !ok {
		p.ok = false
	}
	return u32(n)
}

program_dec :: proc(p: ^Program) -> u32 {
	start := p.i
	for p.i < len(p.s) && p.s[p.i] >= '0' && p.s[p.i] <= '9' {
		p.i += 1
	}
	n, ok := strconv.parse_u64_of_base(p.s[start:p.i], 10)
	if !ok {
		p.ok = false
	}
	return u32(n)
}

// Returns memory from `context.allocator`.
program_hex_bytes :: proc(p: ^Program) -> []u8 {
	end := p.i
	for end < len(p.s) && is_hex_digit(p.s[end]) {
		end += 1
	}
	if (end - p.i) % 2 != 0 {
		p.ok = false
		end -= 1
	}
	out := make([]u8, (end - p.i) / 2)
	for &x in out {
		v, ok := strconv.parse_u64_of_base(p.s[p.i:p.i + 2], 16)
		if !ok {
			p.ok = false
		}
		x = u8(v)
		p.i += 2
	}
	return out
}

// Returns memory from the temp allocator.
program_ranges :: proc(p: ^Program) -> [][2]u32 {
	program_expect(p, '[')
	out := make([dynamic][2]u32, context.temp_allocator)
	for p.ok && program_peek(p) != ']' {
		s := program_hex(p)
		program_expect(p, '-')
		e := program_hex(p)
		append(&out, [2]u32{s, e})
		if program_peek(p) == ',' {
			program_bump(p)
		}
	}
	program_expect(p, ']')
	return out[:]
}

program_list :: proc(p: ^Program) -> [dynamic]Hir {
	program_expect(p, '(')
	out := make([dynamic]Hir)
	for p.ok && program_peek(p) != ')' {
		append(&out, program_expr(p))
		if program_peek(p) == ' ' {
			program_bump(p)
		}
	}
	program_expect(p, ')')
	return out
}

program_sub :: proc(p: ^Program) -> Hir {
	program_expect(p, '(')
	h := program_expr(p)
	program_expect(p, ')')
	return h
}

program_expr :: proc(p: ^Program) -> Hir {
	switch c := program_bump(p); c {
	case 'E':
		return hir_empty()
	case 'F':
		return hir_fail()
	case 'L':
		return hir_literal(program_hex_bytes(p))
	case 'U':
		rs := program_ranges(p)
		ranges := make([]Class_Unicode_Range, len(rs), context.temp_allocator)
		for r, i in rs {
			ranges[i] = class_unicode_range_make(rune(r[0]), rune(r[1]))
		}
		return hir_class(Class(hir_class_unicode_make(ranges)))
	case 'B':
		rs := program_ranges(p)
		ranges := make([]Class_Bytes_Range, len(rs), context.temp_allocator)
		for r, i in rs {
			ranges[i] = class_bytes_range_make(u8(r[0]), u8(r[1]))
		}
		return hir_class(Class(class_bytes_make(ranges)))
	case 'K':
		look, ok := look_from_repr(1 << program_dec(p))
		if !ok {
			p.ok = false
			return hir_empty()
		}
		return hir_look(look)
	case 'D':
		n := program_dec(p)
		dot: Dot
		switch n {
		case 0:
			dot = Dot_Any_Char{}
		case 1:
			dot = Dot_Any_Byte{}
		case 2:
			program_expect(p, ':')
			dot = rune(program_hex(p))
		case 3:
			dot = Dot_Any_Char_Except_LF{}
		case 4:
			dot = Dot_Any_Char_Except_CRLF{}
		case 5:
			program_expect(p, ':')
			dot = u8(program_hex(p))
		case 6:
			dot = Dot_Any_Byte_Except_LF{}
		case 7:
			dot = Dot_Any_Byte_Except_CRLF{}
		case:
			p.ok = false
			return hir_empty()
		}
		return hir_dot(dot)
	case 'R':
		min_ := program_dec(p)
		program_expect(p, ',')
		max_: Maybe(u32)
		if program_peek(p) == '_' {
			program_bump(p)
		} else {
			max_ = program_dec(p)
		}
		program_expect(p, ',')
		greedy: bool
		switch program_bump(p) {
		case 'g':
			greedy = true
		case 'l':
			greedy = false
		case:
			p.ok = false
		}
		sub := program_sub(p)
		return hir_repetition(Hir_Repetition{min = min_, max = max_, greedy = greedy, sub = new_clone(sub)})
	case 'P':
		index := program_dec(p)
		program_expect(p, ',')
		name: Maybe(string)
		if program_peek(p) == '_' {
			program_bump(p)
		} else {
			program_expect(p, 'x')
			name = string(program_hex_bytes(p))
		}
		sub := program_sub(p)
		return hir_capture(Capture{index = index, name = name, sub = new_clone(sub)})
	case 'C':
		return hir_concat(program_list(p))
	case 'A':
		return hir_alternation(program_list(p))
	case:
		p.ok = false
		return hir_empty()
	}
}

// Builds a program's Hir from `context.allocator`; ok is false when the
// program is malformed (the Hir is then still valid to destroy).
build :: proc(program: string) -> (hir: Hir, ok: bool) {
	p := Program {
		s  = program,
		ok = true,
	}
	hir = program_expr(&p)
	return hir, p.ok && p.i == len(program)
}

dump_props :: proc(b: ^strings.Builder, p: ^Properties) {
	strings.write_byte(b, '{')
	write_opt(b, p^.minimum_len)
	strings.write_byte(b, ',')
	write_opt(b, p^.maximum_len)
	fmt.sbprintf(
		b,
		",%x,%x,%x,%x,%x,",
		transmute(u32)p^.look_set,
		transmute(u32)p^.look_set_prefix,
		transmute(u32)p^.look_set_suffix,
		transmute(u32)p^.look_set_prefix_any,
		transmute(u32)p^.look_set_suffix_any,
	)
	write_bool(b, p^.utf8)
	fmt.sbprintf(b, ",%d,", p^.explicit_captures_len)
	write_opt(b, p^.static_explicit_captures_len)
	strings.write_byte(b, ',')
	write_bool(b, p^.literal)
	strings.write_byte(b, ',')
	write_bool(b, p^.alternation_literal)
	strings.write_byte(b, '}')
}

// The oracle's pre-order dump: each node's token and properties, then its
// children, separated by spaces.
dump :: proc(b: ^strings.Builder, h: ^Hir) {
	if strings.builder_len(b^) > 0 {
		strings.write_byte(b, ' ')
	}
	switch &k in (&h.kind) {
	case Hir_Kind_Empty:
		strings.write_byte(b, 'E')
	case Hir_Literal:
		strings.write_byte(b, 'L')
		write_hex(b, ([]u8)(k))
	case Class:
		switch &c in k {
		case Hir_Class_Unicode:
			strings.write_byte(b, 'U')
			write_ranges(b, hir_class_unicode_ranges(&c))
		case Class_Bytes:
			strings.write_byte(b, 'B')
			write_ranges(b, class_bytes_ranges(&c))
		}
	case Look:
		fmt.sbprintf(b, "K%d", 1 << u32(k))
	case Hir_Repetition:
		fmt.sbprintf(b, "R%d,", k.min)
		if n, ok := k.max.?; ok {
			fmt.sbprintf(b, "%d", n)
		} else {
			strings.write_byte(b, '_')
		}
		strings.write_string(b, ",g" if k.greedy else ",l")
	case Capture:
		fmt.sbprintf(b, "P%d,", k.index)
		if n, ok := k.name.?; ok {
			strings.write_byte(b, 'x')
			write_hex(b, transmute([]u8)n)
		} else {
			strings.write_byte(b, '_')
		}
	case Hir_Kind_Concat:
		fmt.sbprintf(b, "C%d", len(k))
	case Hir_Kind_Alternation:
		fmt.sbprintf(b, "A%d", len(k))
	}
	strings.write_byte(b, ' ')
	dump_props(b, &h.props)
	for &sub in hir_kind_subs(&h.kind) {
		dump(b, &sub)
	}
}

@(test)
port__hir__smart_constructors_match_regex_syntax :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_hir/hirs.tsv")
	if !ok {
		return
	}
	testing.expect(t, len(lines) > 3000, "hirs.tsv has too few programs")
	failures := 0
	for line, i in lines {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		cols := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(cols) == 2, "hirs.tsv:%d: %d columns", i + 1, len(cols)) {
			failures += 1
			continue
		}
		program, want := cols[0], cols[1]
		hir, built := build(program)
		again, built_again := build(program)
		clone := hir_clone(&hir)
		b := strings.builder_make(context.temp_allocator)
		dump(&b, &hir)
		got := strings.to_string(b)
		good := built && built_again && got == want && hir_equal(&again, &hir) && hir_equal(&clone, &hir)
		if !good {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"hirs.tsv:%d: %s: built=%v equal=%v clone_equal=%v\n  want %s\n  got  %s",
					i + 1,
					program,
					built && built_again,
					hir_equal(&again, &hir),
					hir_equal(&clone, &hir),
					want,
					got,
				)
			}
		}
		hir_destroy(&clone, context.allocator)
		hir_destroy(&again, context.allocator)
		hir_destroy(&hir, context.allocator)
	}
	testing.expectf(t, failures == 0, "%d of %d programs differ", failures, len(lines))
}

// ---- class_ops.tsv: interval set operations ----

// Parses `[a-b,...]` into the ranges. Returns memory from the temp
// allocator.
parse_ranges :: proc(s: string) -> (rs: [][2]u32, ok: bool) {
	p := Program {
		s  = s,
		ok = true,
	}
	rs = program_ranges(&p)
	return rs, p.ok && p.i == len(s)
}

// Returns memory from the temp allocator.
lit_text :: proc(lit: Maybe([]u8)) -> string {
	bytes, ok := lit.?
	if !ok {
		return "_"
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, 'x')
	write_hex(&b, bytes)
	return strings.to_string(b)
}

// The columns after the two inputs of a class_ops.tsv row. Returns memory from
// the temp allocator.
unicode_ops_row :: proc(ra, rb: [][2]u32) -> []string {
	to_ranges :: proc(rs: [][2]u32) -> []Class_Unicode_Range {
		out := make([]Class_Unicode_Range, len(rs), context.temp_allocator)
		for r, i in rs {
			out[i] = class_unicode_range_make(rune(r[0]), rune(r[1]))
		}
		return out
	}
	a := hir_class_unicode_make(to_ranges(ra))
	defer hir_class_unicode_destroy(&a)
	bb := hir_class_unicode_make(to_ranges(rb))
	defer hir_class_unicode_destroy(&bb)
	out := make([dynamic]string, context.temp_allocator)

	pushed := hir_class_unicode_clone(&a)
	for r in to_ranges(rb) {
		hir_class_unicode_push(&pushed, r)
	}
	append(&out, ranges_text(hir_class_unicode_ranges(&pushed)))
	hir_class_unicode_destroy(&pushed)

	Op :: enum {
		Union,
		Intersect,
		Difference,
		Symmetric_Difference,
		Negate,
		Case_Fold_Simple,
	}
	for op in Op {
		c := hir_class_unicode_clone(&a)
		switch op {
		case .Union:
			hir_class_unicode_union(&c, &bb)
		case .Intersect:
			hir_class_unicode_intersect(&c, &bb)
		case .Difference:
			hir_class_unicode_difference(&c, &bb)
		case .Symmetric_Difference:
			hir_class_unicode_symmetric_difference(&c, &bb)
		case .Negate:
			hir_class_unicode_negate(&c)
		case .Case_Fold_Simple:
			hir_class_unicode_case_fold_simple(&c)
		}
		append(&out, ranges_text(hir_class_unicode_ranges(&c)))
		hir_class_unicode_destroy(&c)
	}

	info := strings.builder_make(context.temp_allocator)
	write_bool(&info, hir_class_unicode_is_ascii(&a))
	strings.write_byte(&info, ',')
	write_opt(&info, hir_class_unicode_minimum_len(&a))
	strings.write_byte(&info, ',')
	write_opt(&info, hir_class_unicode_maximum_len(&a))
	strings.write_byte(&info, ',')
	strings.write_string(&info, lit_text(testkit.maybe(hir_class_unicode_literal(&a, context.temp_allocator))))
	strings.write_byte(&info, ',')
	if c, ok := hir_class_unicode_to_byte_class(&a); ok {
		write_ranges(&info, class_bytes_ranges(&c))
		class_bytes_destroy(&c)
	} else {
		strings.write_byte(&info, '_')
	}
	append(&out, strings.to_string(info))
	return out[:]
}

// Like `unicode_ops_row`, for byte classes.
bytes_ops_row :: proc(ra, rb: [][2]u32) -> []string {
	to_ranges :: proc(rs: [][2]u32) -> []Class_Bytes_Range {
		out := make([]Class_Bytes_Range, len(rs), context.temp_allocator)
		for r, i in rs {
			out[i] = class_bytes_range_make(u8(r[0]), u8(r[1]))
		}
		return out
	}
	a := class_bytes_make(to_ranges(ra))
	defer class_bytes_destroy(&a)
	bb := class_bytes_make(to_ranges(rb))
	defer class_bytes_destroy(&bb)
	out := make([dynamic]string, context.temp_allocator)

	pushed := class_bytes_clone(&a)
	for r in to_ranges(rb) {
		class_bytes_push(&pushed, r)
	}
	append(&out, ranges_text(class_bytes_ranges(&pushed)))
	class_bytes_destroy(&pushed)

	Op :: enum {
		Union,
		Intersect,
		Difference,
		Symmetric_Difference,
		Negate,
		Case_Fold_Simple,
	}
	for op in Op {
		c := class_bytes_clone(&a)
		switch op {
		case .Union:
			class_bytes_union(&c, &bb)
		case .Intersect:
			class_bytes_intersect(&c, &bb)
		case .Difference:
			class_bytes_difference(&c, &bb)
		case .Symmetric_Difference:
			class_bytes_symmetric_difference(&c, &bb)
		case .Negate:
			class_bytes_negate(&c)
		case .Case_Fold_Simple:
			class_bytes_case_fold_simple(&c)
		}
		append(&out, ranges_text(class_bytes_ranges(&c)))
		class_bytes_destroy(&c)
	}

	info := strings.builder_make(context.temp_allocator)
	write_bool(&info, class_bytes_is_ascii(&a))
	strings.write_byte(&info, ',')
	write_opt(&info, class_bytes_minimum_len(&a))
	strings.write_byte(&info, ',')
	write_opt(&info, class_bytes_maximum_len(&a))
	strings.write_byte(&info, ',')
	strings.write_string(&info, lit_text(testkit.maybe(class_bytes_literal(&a, context.temp_allocator))))
	strings.write_byte(&info, ',')
	if c, ok := class_bytes_to_unicode_class(&a); ok {
		write_ranges(&info, hir_class_unicode_ranges(&c))
		hir_class_unicode_destroy(&c)
	} else {
		strings.write_byte(&info, '_')
	}
	append(&out, strings.to_string(info))
	return out[:]
}

@(test)
port__hir__class_operations_match_regex_syntax :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_hir/class_ops.tsv")
	if !ok {
		return
	}
	testing.expect(t, len(lines) == 1200, "class_ops.tsv should have 1200 rows")
	failures := 0
	for line, i in lines {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		cols := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(cols) == 11, "class_ops.tsv:%d: %d columns", i + 1, len(cols)) {
			failures += 1
			continue
		}
		ra, ok_a := parse_ranges(cols[1])
		rb, ok_b := parse_ranges(cols[2])
		if !testing.expectf(t, ok_a && ok_b, "class_ops.tsv:%d: bad ranges", i + 1) {
			failures += 1
			continue
		}
		got: []string
		switch cols[0] {
		case "u":
			got = unicode_ops_row(ra, rb)
		case "b":
			got = bytes_ops_row(ra, rb)
		case:
			testing.expectf(t, false, "class_ops.tsv:%d: unknown kind %q", i + 1, cols[0])
			failures += 1
			continue
		}
		want := cols[3:]
		if !slice.equal(got, want) {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"class_ops.tsv:%d: %s %s\n  want %v\n  got  %v",
					i + 1,
					cols[1],
					cols[2],
					want,
					got,
				)
			}
		}
	}
	testing.expectf(t, failures == 0, "%d of %d rows differ", failures, len(lines))
}

@(test)
port__hir__look_round_trips_through_its_repr :: proc(t: ^testing.T) {
	testkit.begin(t)
	for look in Look {
		back, ok := look_from_repr(1 << u32(look))
		testing.expectf(t, ok && back == look, "%v does not round-trip", look)
		testing.expect_value(t, look_reversed(look_reversed(look)), look)
	}
	_, ok := look_from_repr(0)
	testing.expect(t, !ok)
	_, ok = look_from_repr(1 << 18)
	testing.expect(t, !ok)
	_, ok = look_from_repr(3)
	testing.expect(t, !ok)
}

@(test)
port__hir__look_set_operations :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Look_Set{.Word_End_Half_Unicode, .Start}
	testing.expect(t, set & {.Start, .End} != {})
	testing.expect(t, set & {.Start_LF, .End_LF, .Start_CRLF, .End_CRLF} == {})
	testing.expect(t, set & LOOK_SET_WORD_UNICODE != {})
	testing.expect(
		t,
		set &
			{
					.Word_Ascii,
					.Word_Ascii_Negate,
					.Word_Start_Ascii,
					.Word_End_Ascii,
					.Word_Start_Half_Ascii,
					.Word_End_Half_Ascii,
				} ==
		{},
	)
	testing.expect_value(t, card(set), 2)
	removed := set - {.Start}
	testing.expect_value(t, removed, Look_Set{.Word_End_Half_Unicode})
}

@(test)
port__hir__error_kind_messages :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [Hir_Error_Kind]string {
		.Unicode_Not_Allowed              = "Unicode not allowed here",
		.Invalid_Utf8                     = "pattern can match invalid UTF-8",
		.Invalid_Line_Terminator          = "invalid line terminator, must be ASCII",
		.Unicode_Property_Not_Found       = "Unicode property not found",
		.Unicode_Property_Value_Not_Found = "Unicode property value not found",
		.Unicode_Perl_Class_Not_Found     = "Unicode-aware Perl class not found (make sure the unicode-perl feature is enabled)",
		.Unicode_Case_Unavailable         = "Unicode-aware case insensitivity matching is not available (make sure the unicode-case feature is enabled)",
	}
	for want, kind in cases {
		b := strings.builder_make(context.temp_allocator)
		hir_error_kind_format(&b, kind)
		testing.expect_value(t, strings.to_string(b), want)
	}
}
