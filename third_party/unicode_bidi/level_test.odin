#+test
#+private file
package mln_third_party_unicode_bidi

import "core:testing"

import "mln:support/testkit"

// What a level constructor returned, to compare whole.
Level_Result :: struct {
	value: Level,
	err:   Error,
}

ok_ :: proc(value: Level) -> Level_Result {
	return {value = value}
}

err_ :: proc(err: Error) -> Level_Result {
	return {err = err}
}

// The result of a level constructor; an error's value is left out.
result :: proc(value: Level, err: Error) -> Level_Result {
	if err != .None {
		return {err = err}
	}
	return {value = value}
}

@(test)
port__level__tests__test_new :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, result(level_make(0)), ok_(Level(0)))
	testing.expect_value(t, result(level_make(1)), ok_(Level(1)))
	testing.expect_value(t, result(level_make(10)), ok_(Level(10)))
	testing.expect_value(t, result(level_make(125)), ok_(Level(125)))
	testing.expect_value(t, result(level_make(126)), ok_(Level(126)))
	testing.expect_value(t, result(level_make(127)), err_(.Out_Of_Range_Number))
	testing.expect_value(t, result(level_make(255)), err_(.Out_Of_Range_Number))
}

@(test)
port__level__tests__test_new_explicit :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, result(level_make_explicit(0)), ok_(Level(0)))
	testing.expect_value(t, result(level_make_explicit(1)), ok_(Level(1)))
	testing.expect_value(t, result(level_make_explicit(10)), ok_(Level(10)))
	testing.expect_value(t, result(level_make_explicit(125)), ok_(Level(125)))
	testing.expect_value(t, result(level_make_explicit(126)), err_(.Out_Of_Range_Number))
	testing.expect_value(t, result(level_make_explicit(255)), err_(.Out_Of_Range_Number))
}

@(test)
port__level__tests__test_is_ltr :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, level_is_ltr(Level(0)), true)
	testing.expect_value(t, level_is_ltr(Level(1)), false)
	testing.expect_value(t, level_is_ltr(Level(10)), true)
	testing.expect_value(t, level_is_ltr(Level(11)), false)
	testing.expect_value(t, level_is_ltr(Level(124)), true)
	testing.expect_value(t, level_is_ltr(Level(125)), false)
}

@(test)
port__level__tests__test_is_rtl :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, level_is_rtl(Level(0)), false)
	testing.expect_value(t, level_is_rtl(Level(1)), true)
	testing.expect_value(t, level_is_rtl(Level(10)), false)
	testing.expect_value(t, level_is_rtl(Level(11)), true)
	testing.expect_value(t, level_is_rtl(Level(124)), false)
	testing.expect_value(t, level_is_rtl(Level(125)), true)
}

@(test)
port__level__tests__test_raise :: proc(t: ^testing.T) {
	testkit.begin(t)
	level := LTR_LEVEL
	testing.expect_value(t, u8(level), 0)
	testing.expect(t, level_raise(&level, 100) == .None)
	testing.expect_value(t, u8(level), 100)
	testing.expect(t, level_raise(&level, 26) == .None)
	testing.expect_value(t, u8(level), 126)
	testing.expect(t, level_raise(&level, 1) != .None) // invalid!
	testing.expect(t, level_raise(&level, 250) != .None) // overflow!
	testing.expect_value(t, u8(level), 126)
}

@(test)
port__level__tests__test_raise_explicit :: proc(t: ^testing.T) {
	testkit.begin(t)
	level := LTR_LEVEL
	testing.expect_value(t, u8(level), 0)
	testing.expect(t, level_raise_explicit(&level, 100) == .None)
	testing.expect_value(t, u8(level), 100)
	testing.expect(t, level_raise_explicit(&level, 25) == .None)
	testing.expect_value(t, u8(level), 125)
	testing.expect(t, level_raise_explicit(&level, 1) != .None) // invalid!
	testing.expect(t, level_raise_explicit(&level, 250) != .None) // overflow!
	testing.expect_value(t, u8(level), 125)
}

@(test)
port__level__tests__test_lower :: proc(t: ^testing.T) {
	testkit.begin(t)
	level := RTL_LEVEL
	testing.expect_value(t, u8(level), 1)
	testing.expect(t, level_lower(&level, 1) == .None)
	testing.expect_value(t, u8(level), 0)
	testing.expect(t, level_lower(&level, 1) != .None) // underflow!
	testing.expect(t, level_lower(&level, 250) != .None) // underflow!
	testing.expect_value(t, u8(level), 0)
}
