#+test
#+private file
package mln_third_party_skrifa

import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Some helpful constants for testing vectors
ONE :: i32(font_types.F2_DOT14_ONE)

X_AXIS :: font_types.Point(i32){ONE, 0}
Y_AXIS :: font_types.Point(i32){0, ONE}

expect_ok :: proc(t: ^testing.T, err: read_fonts.Hint_Error_Kind, loc := #caller_location) {
	testing.expectf(t, err == nil, "%v", err, loc = loc)
}

push :: proc(t: ^testing.T, engine: ^Engine, value: i32, loc := #caller_location) {
	expect_ok(t, value_stack_push(&engine.value_stack, value), loc)
}

pop :: proc(t: ^testing.T, engine: ^Engine, loc := #caller_location) -> i32 {
	value, err := value_stack_pop(&engine.value_stack)
	expect_ok(t, err, loc)
	return value
}

@(test)
port__outline__glyf__hint__engine__graphics__tests__set_vectors_to_coord_axis :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// freedom and projection vector to y axis
	expect_ok(t, engine_op_svtca(&engine, 0x00))
	testing.expect_value(t, engine.graphics.freedom_vector, Y_AXIS)
	testing.expect_value(t, engine.graphics.proj_vector, Y_AXIS)
	// freedom and projection vector to x axis
	expect_ok(t, engine_op_svtca(&engine, 0x01))
	testing.expect_value(t, engine.graphics.freedom_vector, X_AXIS)
	testing.expect_value(t, engine.graphics.proj_vector, X_AXIS)
	// projection vector to y axis
	expect_ok(t, engine_op_svtca(&engine, 0x02))
	testing.expect_value(t, engine.graphics.proj_vector, Y_AXIS)
	// projection vector to x axis
	expect_ok(t, engine_op_svtca(&engine, 0x03))
	testing.expect_value(t, engine.graphics.proj_vector, X_AXIS)
	// freedom vector to y axis
	expect_ok(t, engine_op_svtca(&engine, 0x04))
	testing.expect_value(t, engine.graphics.freedom_vector, Y_AXIS)
	// freedom vector to x axis
	expect_ok(t, engine_op_svtca(&engine, 0x05))
	testing.expect_value(t, engine.graphics.freedom_vector, X_AXIS)
}

@(test)
port__outline__glyf__hint__engine__graphics__tests__set_get_vectors_from_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// projection vector
	push(t, &engine, X_AXIS.x)
	push(t, &engine, X_AXIS.y)
	expect_ok(t, engine_op_spvfs(&engine))
	testing.expect_value(t, engine.graphics.proj_vector, X_AXIS)
	expect_ok(t, engine_op_gpv(&engine))
	y := pop(t, &engine)
	x := pop(t, &engine)
	testing.expect_value(t, font_types.Point(i32){x, y}, X_AXIS)
	// freedom vector
	push(t, &engine, Y_AXIS.x)
	push(t, &engine, Y_AXIS.y)
	expect_ok(t, engine_op_sfvfs(&engine))
	testing.expect_value(t, engine.graphics.freedom_vector, Y_AXIS)
	expect_ok(t, engine_op_gfv(&engine))
	y = pop(t, &engine)
	x = pop(t, &engine)
	testing.expect_value(t, font_types.Point(i32){x, y}, Y_AXIS)
}

@(test)
port__outline__glyf__hint__engine__graphics__tests__set_vectors_to_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// Set up a zone for testing and set all the zone pointers to it.
	points := [?]font_types.Point(font_types.F26_Dot6){{0, 0}, {64, 0}}
	original := [?]font_types.Point(font_types.F26_Dot6){{0, 64}, {0, -64}}
	engine.graphics.zones[.Glyph] = Zone {
		points   = points[:],
		original = original[:],
		unscaled = {},
		flags    = {},
		contours = {},
	}
	push(t, &engine, 1)
	expect_ok(t, engine_op_szps(&engine))
	// First, push point indices (a few times for reuse)
	for _ in 0 ..< 6 {
		push(t, &engine, 1)
		push(t, &engine, 0)
	}
	// SPVTL: set projection vector to line:
	{
		// (parallel)
		expect_ok(t, engine_op_svtl(&engine, 0x6))
		testing.expect_value(t, engine.graphics.proj_vector, X_AXIS)
		// (perpendicular)
		expect_ok(t, engine_op_svtl(&engine, 0x7))
		testing.expect_value(t, engine.graphics.proj_vector, font_types.Point(i32){0, ONE})
	}
	// SFVTL: set freedom vector to line:
	{
		// (parallel)
		expect_ok(t, engine_op_svtl(&engine, 0x8))
		testing.expect_value(t, engine.graphics.freedom_vector, X_AXIS)
		// (perpendicular)
		expect_ok(t, engine_op_svtl(&engine, 0x9))
		testing.expect_value(t, engine.graphics.freedom_vector, font_types.Point(i32){0, ONE})
	}
	// SDPVTL: set dual projection vector to line:
	{
		// (parallel)
		expect_ok(t, engine_op_sdpvtl(&engine, 0x86))
		testing.expect_value(t, engine.graphics.dual_proj_vector, font_types.Point(i32){0, -ONE})
		// (perpendicular)
		expect_ok(t, engine_op_sdpvtl(&engine, 0x87))
		testing.expect_value(t, engine.graphics.dual_proj_vector, font_types.Point(i32){ONE, 0})
	}
}

// Lots of little tests for instructions that just set fields on
// the graphics state.
@(test)
port__outline__glyf__hint__engine__graphics__tests__simple_state_setting :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// srp0
	push(t, &engine, 111)
	expect_ok(t, engine_op_srp0(&engine))
	testing.expect_value(t, engine.graphics.rp0, 111)
	// srp1
	push(t, &engine, 222)
	expect_ok(t, engine_op_srp1(&engine))
	testing.expect_value(t, engine.graphics.rp1, 222)
	// srp2
	push(t, &engine, 333)
	expect_ok(t, engine_op_srp2(&engine))
	testing.expect_value(t, engine.graphics.rp2, 333)
	// zp0
	push(t, &engine, 1)
	expect_ok(t, engine_op_szp0(&engine))
	testing.expect_value(t, engine.graphics.zp0, Zone_Pointer.Glyph)
	// zp1
	push(t, &engine, 0)
	expect_ok(t, engine_op_szp1(&engine))
	testing.expect_value(t, engine.graphics.zp1, Zone_Pointer.Twilight)
	// zp2
	push(t, &engine, 1)
	expect_ok(t, engine_op_szp2(&engine))
	testing.expect_value(t, engine.graphics.zp2, Zone_Pointer.Glyph)
	// zps
	push(t, &engine, 0)
	expect_ok(t, engine_op_szps(&engine))
	testing.expect_value(
		t,
		[3]Zone_Pointer{engine.graphics.zp0, engine.graphics.zp1, engine.graphics.zp2},
		[3]Zone_Pointer{.Twilight, .Twilight, .Twilight},
	)
	// zp failure
	push(t, &engine, 2)
	testing.expect_value(
		t,
		engine_op_szps(&engine),
		read_fonts.Hint_Error_Kind(read_fonts.Hint_Error_Kind_Invalid_Zone_Index(2)),
	)
	// rtg
	expect_ok(t, engine_op_rtg(&engine))
	testing.expect_value(t, engine.graphics.round_state.mode, Round_Mode.Grid)
	// rtdg
	expect_ok(t, engine_op_rtdg(&engine))
	testing.expect_value(t, engine.graphics.round_state.mode, Round_Mode.Double_Grid)
	// rdtg
	expect_ok(t, engine_op_rdtg(&engine))
	testing.expect_value(t, engine.graphics.round_state.mode, Round_Mode.Down_To_Grid)
	// rutg
	expect_ok(t, engine_op_rutg(&engine))
	testing.expect_value(t, engine.graphics.round_state.mode, Round_Mode.Up_To_Grid)
	// roff
	expect_ok(t, engine_op_roff(&engine))
	testing.expect_value(t, engine.graphics.round_state.mode, Round_Mode.Off)
	// sround
	push(t, &engine, 0)
	expect_ok(t, engine_op_sround(&engine))
	testing.expect_value(t, engine.graphics.round_state.mode, Round_Mode.Super)
	// s45round
	push(t, &engine, 0)
	expect_ok(t, engine_op_s45round(&engine))
	testing.expect_value(t, engine.graphics.round_state.mode, Round_Mode.Super45)
	// sloop
	push(t, &engine, 10)
	expect_ok(t, engine_op_sloop(&engine))
	testing.expect_value(t, engine.graphics.loop_counter, 10)
	// loop variable cannot be negative
	push(t, &engine, -10)
	testing.expect_value(
		t,
		engine_op_sloop(&engine),
		read_fonts.Hint_Error_Kind(read_fonts.Hint_Error_Kind_Negative_Loop_Counter{}),
	)
	// smd
	push(t, &engine, 64)
	expect_ok(t, engine_op_smd(&engine))
	testing.expect_value(t, engine.graphics.min_distance, font_types.F26_Dot6(64))
	// scantype
	push(t, &engine, 50)
	expect_ok(t, engine_op_scantype(&engine))
	testing.expect_value(t, engine.graphics.scan_type, 50)
	// scvtci
	push(t, &engine, 128)
	expect_ok(t, engine_op_scvtci(&engine))
	testing.expect_value(t, engine.graphics.control_value_cutin, font_types.F26_Dot6(128))
	// sswci
	push(t, &engine, 100)
	expect_ok(t, engine_op_sswci(&engine))
	testing.expect_value(t, engine.graphics.single_width_cutin, font_types.F26_Dot6(100))
	// ssw
	engine.graphics.scale = 64
	push(t, &engine, 100)
	expect_ok(t, engine_op_ssw(&engine))
	testing.expect_value(t, engine.graphics.single_width, font_types.F26_Dot6(mul(100, engine.graphics.scale)))
	// flipoff
	expect_ok(t, engine_op_flipoff(&engine))
	testing.expect(t, !engine.graphics.auto_flip)
	// flipon
	expect_ok(t, engine_op_flipon(&engine))
	testing.expect(t, engine.graphics.auto_flip)
	// sdb
	push(t, &engine, 172)
	expect_ok(t, engine_op_sdb(&engine))
	testing.expect_value(t, engine.graphics.delta_base, 172)
	// sds
	push(t, &engine, 4)
	expect_ok(t, engine_op_sds(&engine))
	testing.expect_value(t, engine.graphics.delta_shift, 4)
	// delta_shift has a max value of 6
	push(t, &engine, 7)
	testing.expect_value(
		t,
		engine_op_sds(&engine),
		read_fonts.Hint_Error_Kind(read_fonts.Hint_Error_Kind_Invalid_Stack_Value(7)),
	)
}

@(test)
port__outline__glyf__hint__engine__graphics__tests__instctrl :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.program.initial = .Control_Value
	// selectors 1..=3 are valid and values for each selector
	// can be 0, which disables the field, or 1 << (selector - 1) to
	// enable it
	for selector in i32(1) ..= 3 {
		// enable first
		enable_mask := u8(1) << uint(selector - 1)
		push(t, &engine, i32(enable_mask))
		push(t, &engine, selector)
		expect_ok(t, engine_op_instctrl(&engine))
		testing.expect(t, engine.graphics.instruct_control & enable_mask != 0)
		// now disable
		push(t, &engine, 0)
		push(t, &engine, selector)
		expect_ok(t, engine_op_instctrl(&engine))
		testing.expect(t, engine.graphics.instruct_control & enable_mask == 0)
	}
	// in glyph programs, selector 3 can be used to toggle
	// backward_compatibility
	engine.program.initial = .Glyph
	// enabling this flag opts into "native ClearType mode"
	// which disables backward compatibility
	push(t, &engine, (3 - 1) << 1)
	push(t, &engine, 3)
	expect_ok(t, engine_op_instctrl(&engine))
	testing.expect(t, !engine.graphics.backward_compatibility)
	// and disabling it enables backward compatibility
	push(t, &engine, 0)
	push(t, &engine, 3)
	expect_ok(t, engine_op_instctrl(&engine))
	testing.expect(t, engine.graphics.backward_compatibility)
}

@(test)
port__outline__glyf__hint__engine__graphics__tests__line_vector_avoid_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	p1 := font_types.Point(font_types.F26_Dot6){0, 0}
	p2 := font_types.Point(font_types.F26_Dot6){1, font_types.F26_Dot6(min(i32))}
	// The overflow occurred when the difference between the y coordinates is
	// `min(i32)` and the requested vector is perpendicular
	testing.expect_value(t, i32(p1.y - p2.y), min(i32))
	// Just don't panic with negation overflow
	_ = line_vector(p1, p2, false)
}

// Subtract with overflow caught by fuzzing when selector == 0
// See <https://bugs.chromium.org/p/oss-fuzz/issues/detail?id=70426>
// and <https://oss-fuzz.com/testcase?key=6243979511791616>
@(test)
port__outline__glyf__hint__engine__graphics__tests__instctrl_avoid_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.program.initial = .Control_Value
	push(t, &engine, 0)
	push(t, &engine, 0)
	expect_ok(t, engine_op_instctrl(&engine))
}

@(test)
port__outline__glyf__hint__engine__graphics__tests__scanctrl :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// Example modes from specification:
	// 0x0000   No dropout control is invoked
	push(t, &engine, 0x0000)
	expect_ok(t, engine_op_scanctrl(&engine))
	testing.expect(t, !engine.graphics.scan_control)
	// 0x01FF   Always do dropout control
	push(t, &engine, 0x01FF)
	expect_ok(t, engine_op_scanctrl(&engine))
	testing.expect(t, engine.graphics.scan_control)
	// 0x0A10   Do dropout control if the glyph is rotated and has less than 16 pixels per-em
	push(t, &engine, 0x0A10)
	engine.graphics.is_rotated = true
	engine.graphics.ppem = 12
	expect_ok(t, engine_op_scanctrl(&engine))
	testing.expect(t, engine.graphics.scan_control)
}
