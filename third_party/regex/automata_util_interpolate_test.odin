#+test
#+private file
package mln_third_party_regex

import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// Expects that `find_cap_ref(text)` finds nothing.
expect_no_cap_ref :: proc(t: ^testing.T, text: string) {
	_, ok := find_cap_ref(text)
	testing.expect_value(t, ok, false)
}

// Expects that `find_cap_ref(text)` finds `expected`, up to `end`.
expect_cap_ref :: proc(t: ^testing.T, text: string, expected: Ref, end: int) {
	cap_ref, ok := find_cap_ref(text)
	testing.expect_value(t, ok, true)
	testing.expect_value(t, cap_ref.cap, expected)
	testing.expect_value(t, cap_ref.end, end)
}

@(test)
port__util__interpolate__tests__find_cap_ref1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "$foo", Ref_Named("foo"), 4)
}

@(test)
port__util__interpolate__tests__find_cap_ref2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${foo}", Ref_Named("foo"), 6)
}

@(test)
port__util__interpolate__tests__find_cap_ref3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "$0", Ref_Number(0), 2)
}

@(test)
port__util__interpolate__tests__find_cap_ref4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "$5", Ref_Number(5), 2)
}

@(test)
port__util__interpolate__tests__find_cap_ref5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "$10", Ref_Number(10), 3)
}

@(test)
port__util__interpolate__tests__find_cap_ref6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "$42a", Ref_Named("42a"), 4)
}

@(test)
port__util__interpolate__tests__find_cap_ref7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${42}a", Ref_Number(42), 5)
}

@(test)
port__util__interpolate__tests__find_cap_ref8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_no_cap_ref(t, "${42")
}

@(test)
port__util__interpolate__tests__find_cap_ref9 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_no_cap_ref(t, "${42 ")
}

@(test)
port__util__interpolate__tests__find_cap_ref10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_no_cap_ref(t, " $0 ")
}

@(test)
port__util__interpolate__tests__find_cap_ref11 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_no_cap_ref(t, "$")
}

@(test)
port__util__interpolate__tests__find_cap_ref12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_no_cap_ref(t, " ")
}

@(test)
port__util__interpolate__tests__find_cap_ref13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_no_cap_ref(t, "")
}

@(test)
port__util__interpolate__tests__find_cap_ref14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "$1-$2", Ref_Number(1), 2)
}

@(test)
port__util__interpolate__tests__find_cap_ref15 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "$1_$2", Ref_Named("1_"), 3)
}

@(test)
port__util__interpolate__tests__find_cap_ref16 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "$x-$y", Ref_Named("x"), 2)
}

@(test)
port__util__interpolate__tests__find_cap_ref17 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "$x_$y", Ref_Named("x_"), 3)
}

@(test)
port__util__interpolate__tests__find_cap_ref18 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${#}", Ref_Named("#"), 4)
}

@(test)
port__util__interpolate__tests__find_cap_ref19 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${Z[}", Ref_Named("Z["), 5)
}

@(test)
port__util__interpolate__tests__find_cap_ref20 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${¾}", Ref_Named("¾"), 5)
}

@(test)
port__util__interpolate__tests__find_cap_ref21 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${¾a}", Ref_Named("¾a"), 6)
}

@(test)
port__util__interpolate__tests__find_cap_ref22 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${a¾}", Ref_Named("a¾"), 6)
}

@(test)
port__util__interpolate__tests__find_cap_ref23 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${☃}", Ref_Named("☃"), 6)
}

@(test)
port__util__interpolate__tests__find_cap_ref24 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${a☃}", Ref_Named("a☃"), 7)
}

@(test)
port__util__interpolate__tests__find_cap_ref25 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${☃a}", Ref_Named("☃a"), 7)
}

@(test)
port__util__interpolate__tests__find_cap_ref26 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cap_ref(t, "${名字}", Ref_Named("名字"), 9)
}

// A group's name and index.
Name_Index :: struct {
	name:  string,
	index: int,
}

// What the callbacks of `interpolate_string` read.
Interpolate_Env :: struct {
	name_to_index: []Name_Index,
	caps:          []string,
}

// Interpolates `replacement` with `string_`, the groups' values taken from
// `caps` and their names from `name_to_index`. Returns memory from the temp
// allocator.
interpolate_string :: proc(name_to_index: []Name_Index, caps: []string, replacement: string) -> string {
	slice.sort_by_key(name_to_index, proc(x: Name_Index) -> string {return x.name})
	env := Interpolate_Env{name_to_index, caps}
	dst := strings.builder_make(context.temp_allocator)
	string_(replacement, &dst, proc(i: int, dst: ^strings.Builder, e: ^Interpolate_Env) {
			if i >= 0 && i < len(e.caps) {
				strings.write_string(dst, e.caps[i])
			}
		}, proc(name: string, e: ^Interpolate_Env) -> (index: int, ok: bool) {
			i, found := slice.binary_search_by(
				e.name_to_index,
				name,
				proc(x: Name_Index, name: string) -> slice.Ordering {
					return slice.cmp(x.name, name)
				},
			)
			if !found {
				return 0, false
			}
			return e.name_to_index[i].index, true
		}, &env)
	return strings.to_string(dst)
}

expect_interp :: proc(t: ^testing.T, name_to_index: []Name_Index, caps: []string, hay: string, expected: string) {
	testing.expectf(
		t,
		expected == interpolate_string(name_to_index, caps, hay),
		"interpolate::string failed: %q",
		interpolate_string(name_to_index, caps, hay),
	)
}

@(test)
port__util__interpolate__tests__interp1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"foo", 2}}, []string{"", "", "xxx"}, "test $foo test", "test xxx test")
}

@(test)
port__util__interpolate__tests__interp2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"foo", 2}}, []string{"", "", "xxx"}, "test$footest", "test")
}

@(test)
port__util__interpolate__tests__interp3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"foo", 2}}, []string{"", "", "xxx"}, "test${foo}test", "testxxxtest")
}

@(test)
port__util__interpolate__tests__interp4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"foo", 2}}, []string{"", "", "xxx"}, "test$2test", "test")
}

@(test)
port__util__interpolate__tests__interp5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"foo", 2}}, []string{"", "", "xxx"}, "test${2}test", "testxxxtest")
}

@(test)
port__util__interpolate__tests__interp6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"foo", 2}}, []string{"", "", "xxx"}, "test $$foo test", "test $foo test")
}

@(test)
port__util__interpolate__tests__interp7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"foo", 2}}, []string{"", "", "xxx"}, "test $foo", "test xxx")
}

@(test)
port__util__interpolate__tests__interp8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"foo", 2}}, []string{"", "", "xxx"}, "$foo test", "xxx test")
}

@(test)
port__util__interpolate__tests__interp9 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"bar", 1}, {"foo", 2}}, []string{"", "yyy", "xxx"}, "test $bar$foo", "test yyyxxx")
}

@(test)
port__util__interpolate__tests__interp10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"bar", 1}, {"foo", 2}}, []string{"", "yyy", "xxx"}, "test $ test", "test $ test")
}

@(test)
port__util__interpolate__tests__interp11 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"bar", 1}, {"foo", 2}}, []string{"", "yyy", "xxx"}, "test ${} test", "test  test")
}

@(test)
port__util__interpolate__tests__interp12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"bar", 1}, {"foo", 2}}, []string{"", "yyy", "xxx"}, "test ${ } test", "test  test")
}

@(test)
port__util__interpolate__tests__interp13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(
		t,
		[]Name_Index{{"bar", 1}, {"foo", 2}},
		[]string{"", "yyy", "xxx"},
		"test ${a b} test",
		"test  test",
	)
}

@(test)
port__util__interpolate__tests__interp14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(t, []Name_Index{{"bar", 1}, {"foo", 2}}, []string{"", "yyy", "xxx"}, "test ${a} test", "test  test")
}

@(test)
port__util__interpolate__tests__interp15 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_interp(
		t,
		[]Name_Index{{"bar", 1}, {"foo", 2}},
		[]string{"", "yyy", "xxx"},
		"test ${wat $bar ok",
		"test ${wat yyy ok",
	)
}
