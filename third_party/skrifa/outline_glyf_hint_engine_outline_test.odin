#+test
#+private file
package mln_third_party_skrifa

// The golden test replays testdata/glyf-engine-04/engine.txt
// (testdata/glyf-engine-04/README.md).

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Fails the test unless the interpreter's result is a success.
expect_ok :: proc(t: ^testing.T, err: read_fonts.Hint_Error_Kind, loc := #caller_location) {
	testing.expectf(t, err == nil, "%v", err, loc = loc)
}

// Pushes `value`, which must succeed.
push :: proc(t: ^testing.T, engine: ^Engine, value: i32, loc := #caller_location) {
	expect_ok(t, value_stack_push(&engine.value_stack, value), loc)
}

// Sets a point of the glyph zone to `xy`, in 26.6 bits.
set_glyph_point :: proc(t: ^testing.T, engine: ^Engine, index: int, xy: [2]i32, loc := #caller_location) {
	point, err := zone_point(&engine.graphics.zones[.Glyph], index)
	expect_ok(t, err, loc)
	if point != nil {
		point.x = font_types.F26_Dot6(xy[0])
		point.y = font_types.F26_Dot6(xy[1])
	}
}

// Expects a point of the glyph zone to have the bits `expected`.
expect_glyph_point :: proc(t: ^testing.T, engine: ^Engine, index: int, expected: [2]i32, loc := #caller_location) {
	point, err := zone_point(&engine.graphics.zones[.Glyph], index)
	expect_ok(t, err, loc)
	testing.expect_value(t, point_bits(point^), expected, loc = loc)
}

point_bits :: proc(point: font_types.Point(font_types.F26_Dot6)) -> [2]i32 {
	return {i32(point.x), i32(point.y)}
}

@(test)
port__outline__glyf__hint__engine__outline__tests__flip_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// Points all start as off-curve in the mock engine.
	// Flip every odd point in the first 10
	count := i32(5)
	// First, set the loop counter:
	push(t, &engine, count)
	expect_ok(t, engine_op_sloop(&engine))
	// Now push the point indices
	for i := i32(1); i <= 9; i += 2 {
		push(t, &engine, i)
	}
	testing.expect_value(t, engine.value_stack.len, int(count))
	// And flip!
	expect_ok(t, engine_op_flippt(&engine))
	flags := engine.graphics.zones[.Glyph].flags
	for i in 0 ..< 10 {
		// Odd points are now on-curve
		testing.expect_value(t, .On_Curve in flags[i], i & 1 != 0)
	}
}

// Backward compat + IUP state prevents flipping.
@(test)
port__outline__glyf__hint__engine__outline__tests__state_prevents_flip_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// Points all start as off-curve in the mock engine.
	// Flip every odd point in the first 10
	count := i32(5)
	// First, set the loop counter:
	push(t, &engine, count)
	expect_ok(t, engine_op_sloop(&engine))
	// Now push the point indices
	for i := i32(1); i <= 9; i += 2 {
		push(t, &engine, i)
	}
	testing.expect_value(t, engine.value_stack.len, int(count))
	// Prevent flipping
	engine.graphics.backward_compatibility = true
	engine.graphics.did_iup_x = true
	engine.graphics.did_iup_y = true
	// But try anyway
	expect_ok(t, engine_op_flippt(&engine))
	flags := engine.graphics.zones[.Glyph].flags
	for i in 0 ..< 10 {
		// All points are still off-curve
		testing.expect(t, .On_Curve not_in flags[i])
	}
}

@(test)
port__outline__glyf__hint__engine__outline__tests__flip_range_on_off :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// Points all start as off-curve in the mock engine.
	// Flip 10..=20 on
	push(t, &engine, 10)
	push(t, &engine, 20)
	expect_ok(t, engine_op_fliprgon(&engine))
	for flag, i in engine.graphics.zones[.Glyph].flags {
		testing.expect_value(t, .On_Curve in flag, 10 <= i && i <= 20)
	}
	// Now flip 12..=15 off
	push(t, &engine, 12)
	push(t, &engine, 15)
	expect_ok(t, engine_op_fliprgoff(&engine))
	for flag, i in engine.graphics.zones[.Glyph].flags {
		testing.expect_value(t, .On_Curve in flag, (10 <= i && i <= 11) || (16 <= i && i <= 20))
	}
}

// Backward compat + IUP state prevents flipping.
@(test)
port__outline__glyf__hint__engine__outline__tests__state_prevents_flip_range_on_off :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// Prevent flipping
	engine.graphics.backward_compatibility = true
	engine.graphics.did_iup_x = true
	engine.graphics.did_iup_y = true
	// Points all start as off-curve in the mock engine.
	// Try to flip 10..=20 on
	push(t, &engine, 10)
	push(t, &engine, 20)
	expect_ok(t, engine_op_fliprgon(&engine))
	for flag in engine.graphics.zones[.Glyph].flags {
		testing.expect(t, .On_Curve not_in flag)
	}
	// Reset all points to on
	for &flag in engine.graphics.zones[.Glyph].flags {
		flag |= {.On_Curve}
	}
	// Now try to flip 12..=15 off
	push(t, &engine, 12)
	push(t, &engine, 15)
	expect_ok(t, engine_op_fliprgoff(&engine))
	for flag in engine.graphics.zones[.Glyph].flags {
		testing.expect(t, .On_Curve in flag)
	}
}

@(test)
port__outline__glyf__hint__engine__outline__tests__untouch_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// Touch all points in both axes to start.
	count := len(engine.graphics.zones[.Glyph].points)
	for i in 0 ..< count {
		expect_ok(t, zone_touch(&engine.graphics.zones[.Glyph], i, .Both))
	}
	untouch :: proc(
		t: ^testing.T,
		engine: ^Engine,
		point_ix: int,
		fx, fy: i32,
		marker: read_fonts.Point_Flags,
		loc := #caller_location,
	) {
		flags := graphics_state_zp0(&engine.graphics).flags
		testing.expect(t, flags[point_ix] & marker != {}, loc = loc)
		// Untouch axis is based on freedom vector:
		engine.graphics.freedom_vector.x = fx
		engine.graphics.freedom_vector.y = fy
		push(t, engine, i32(point_ix), loc)
		expect_ok(t, engine_op_utp(engine), loc)
		flags = graphics_state_zp0(&engine.graphics).flags
		testing.expect(t, flags[point_ix] & marker == {}, loc = loc)
	}
	// Untouch point 0 in x axis
	untouch(t, &engine, 0, 1, 0, {.Touched_X})
	// Untouch point 1 in y axis
	untouch(t, &engine, 1, 0, 1, {.Touched_Y})
	// untouch point 2 in both axes
	untouch(t, &engine, 2, 1, 1, read_fonts.POINT_FLAGS_TOUCHED)
}

@(test)
port__outline__glyf__hint__engine__outline__tests__shp :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	engine.graphics.zp2 = .Glyph
	engine.graphics.rp2 = 1
	set_glyph_point(t, &engine, 1, {132, -256})
	push(t, &engine, 1)
	expect_ok(t, engine_op_shp(&engine, 0))
	expect_glyph_point(t, &engine, 1, {136, -254})
}

// The first three points of the glyph zone.
first_points :: proc(engine: ^Engine) -> (bits_: [3][2]i32) {
	for &value, i in bits_ {
		value = point_bits(engine.graphics.zones[.Glyph].points[i])
	}
	return
}

@(test)
port__outline__glyf__hint__engine__outline__tests__shc :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	engine.graphics.zp2 = .Glyph
	engine.graphics.rp2 = 1
	set_glyph_point(t, &engine, 1, {132, -256})
	push(t, &engine, 0)
	expect_ok(t, engine_op_shc(&engine, 0))
	testing.expect_value(t, first_points(&engine), [3][2]i32{{4, 2}, {132, -256}, {4, 2}})
}

@(test)
port__outline__glyf__hint__engine__outline__tests__shz :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	engine.graphics.zp2 = .Glyph
	engine.graphics.rp2 = 1
	set_glyph_point(t, &engine, 1, {132, -256})
	push(t, &engine, 0)
	expect_ok(t, engine_op_shz(&engine, 0))
	testing.expect_value(t, first_points(&engine), [3][2]i32{{4, 2}, {132, -256}, {4, 2}})
}

@(test)
port__outline__glyf__hint__engine__outline__tests__shpix :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp2 = .Glyph
	set_glyph_point(t, &engine, 1, {132, -256})
	// point index
	push(t, &engine, 1)
	// amount to move in pixels along freedom vector
	push(t, &engine, 42)
	expect_ok(t, engine_op_shpix(&engine))
	expect_glyph_point(t, &engine, 1, {170, -237})
}

@(test)
port__outline__glyf__hint__engine__outline__tests__msirp :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	engine.graphics.zp1 = .Glyph
	set_glyph_point(t, &engine, 1, {132, -256})
	// point index
	push(t, &engine, 1)
	// amount to move in pixels along freedom vector
	push(t, &engine, -42)
	expect_ok(t, engine_op_msirp(&engine, 0))
	expect_glyph_point(t, &engine, 1, {91, -277})
	testing.expect_value(t, engine.graphics.rp0, 0)
	// opcode with bit 0 set changes rp0 to point_ix
	push(t, &engine, 4)
	push(t, &engine, 0)
	expect_ok(t, engine_op_msirp(&engine, 1))
	testing.expect_value(t, engine.graphics.rp0, 4)
}

@(test)
port__outline__glyf__hint__engine__outline__tests__mdap :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	// with rounding
	engine_set_point_f26dot6(t, &engine, 1, 1, {132, -256})
	push(t, &engine, 1)
	expect_ok(t, engine_op_mdap(&engine, 1))
	expect_glyph_point(t, &engine, 1, {128, -258})
	// without rounding
	engine_set_point_f26dot6(t, &engine, 1, 2, {132, -256})
	push(t, &engine, 2)
	expect_ok(t, engine_op_mdap(&engine, 0))
	expect_glyph_point(t, &engine, 2, {132, -256})
}

@(test)
port__outline__glyf__hint__engine__outline__tests__miap :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	// set a CVT distance
	expect_ok(t, cvt_set(&engine.cvt, 1, font_types.f26_dot6_from_f64(0.75)))
	// with rounding
	engine_set_point_f26dot6(t, &engine, 1, 1, {132, -256})
	push(t, &engine, 1)
	push(t, &engine, 1)
	expect_ok(t, engine_op_miap(&engine, 1))
	expect_glyph_point(t, &engine, 1, {186, -229})
	// without rounding
	engine_set_point_f26dot6(t, &engine, 1, 2, {132, -256})
	push(t, &engine, 2)
	push(t, &engine, 1)
	expect_ok(t, engine_op_miap(&engine, 0))
	expect_glyph_point(t, &engine, 2, {171, -236})
}

// Tests bit 'a' of MDRP which just sets rp0 to the adjusted point
// after move.
@(test)
port__outline__glyf__hint__engine__outline__tests__mdrp_rp0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.graphics.rp0 = 0
	// Don't change rp0
	push(t, &engine, 1)
	expect_ok(t, engine_op_mdrp(&engine, u8(read_fonts.Opcode.MDRP00000)))
	testing.expect_value(t, engine.graphics.rp0, 0)
	// Change rp0
	push(t, &engine, 1)
	expect_ok(t, engine_op_mdrp(&engine, u8(read_fonts.Opcode.MDRP10000)))
	testing.expect_value(t, engine.graphics.rp0, 1)
}

// Test bit "b" which controls whether distances are adjusted
// to the minimum_distance field of GraphicsState.
@(test)
port__outline__glyf__hint__engine__outline__tests__mdrp_mindist :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	// without min distance check
	engine_set_point_f26dot6(t, &engine, 1, 1, {132, -256})
	push(t, &engine, 1)
	expect_ok(t, engine_op_mdrp(&engine, u8(read_fonts.Opcode.MDRP00000)))
	expect_glyph_point(t, &engine, 1, {128, -258})
	// with min distance check
	engine_set_point_f26dot6(t, &engine, 1, 2, {132, -256})
	push(t, &engine, 2)
	expect_ok(t, engine_op_mdrp(&engine, u8(read_fonts.Opcode.MDRP01000)))
	expect_glyph_point(t, &engine, 2, {186, -229})
}

// Test bit "c" which controls whether distances are rounded.
@(test)
port__outline__glyf__hint__engine__outline__tests__mdrp_round :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	expect_ok(t, engine_op_rthg(&engine))
	// without rounding
	engine_set_point_f26dot6(t, &engine, 1, 1, {132, -231})
	push(t, &engine, 1)
	expect_ok(t, engine_op_mdrp(&engine, u8(read_fonts.Opcode.MDRP00000)))
	expect_glyph_point(t, &engine, 1, {119, -238})
	// with rounding
	engine_set_point_f26dot6(t, &engine, 1, 2, {132, -231})
	push(t, &engine, 2)
	expect_ok(t, engine_op_mdrp(&engine, u8(read_fonts.Opcode.MDRP00100)))
	expect_glyph_point(t, &engine, 2, {147, -223})
}

// Tests bit 'a' of MIRP which just sets rp0 to the adjusted point
// after move.
@(test)
port__outline__glyf__hint__engine__outline__tests__mirp_rp0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.graphics.rp0 = 0
	// Don't change rp0
	push(t, &engine, 1)
	push(t, &engine, 1)
	expect_ok(t, engine_op_mirp(&engine, u8(read_fonts.Opcode.MIRP00000)))
	testing.expect_value(t, engine.graphics.rp0, 0)
	// Change rp0
	push(t, &engine, 1)
	push(t, &engine, 1)
	expect_ok(t, engine_op_mirp(&engine, u8(read_fonts.Opcode.MIRP10000)))
	testing.expect_value(t, engine.graphics.rp0, 1)
}

// Test bit "b" which controls whether distances are adjusted
// to the minimum_distance field of GraphicsState.
@(test)
port__outline__glyf__hint__engine__outline__tests__mirp_mindist :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	// set a CVT distance
	expect_ok(t, cvt_set(&engine.cvt, 1, font_types.f26_dot6_from_f64(0.75)))
	// without min distance check
	engine_set_point_f26dot6(t, &engine, 1, 1, {132, -256})
	push(t, &engine, 1)
	push(t, &engine, 1)
	expect_ok(t, engine_op_mirp(&engine, u8(read_fonts.Opcode.MIRP00000)))
	expect_glyph_point(t, &engine, 1, {171, -236})
	// with min distance check
	engine_set_point_f26dot6(t, &engine, 1, 2, {132, -256})
	push(t, &engine, 2)
	push(t, &engine, 1)
	expect_ok(t, engine_op_mirp(&engine, u8(read_fonts.Opcode.MIRP01000)))
	expect_glyph_point(t, &engine, 2, {186, -229})
}

// Test bit "c" which controls whether distances are rounded.
@(test)
port__outline__glyf__hint__engine__outline__tests__mirp_round :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	// set a CVT distance
	expect_ok(t, cvt_set(&engine.cvt, 1, font_types.f26_dot6_from_f64(0.75)))
	expect_ok(t, engine_op_rthg(&engine))
	// without rounding
	engine_set_point_f26dot6(t, &engine, 1, 1, {132, -231})
	push(t, &engine, 1)
	push(t, &engine, 1)
	expect_ok(t, engine_op_mirp(&engine, u8(read_fonts.Opcode.MIRP00000)))
	expect_glyph_point(t, &engine, 1, {162, -216})
	// with rounding
	engine_set_point_f26dot6(t, &engine, 1, 2, {132, -231})
	push(t, &engine, 2)
	push(t, &engine, 1)
	expect_ok(t, engine_op_mirp(&engine, u8(read_fonts.Opcode.MIRP00100)))
	expect_glyph_point(t, &engine, 2, {147, -223})
}

// MIRP into the twilight zone places the point's original position
// at the CVT distance along the (2.14) freedom vector.
@(test)
port__outline__glyf__hint__engine__outline__tests__mirp_twilight :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Twilight
	engine.graphics.zp1 = .Twilight
	expect_ok(t, engine_op_svtca(&engine, 0))
	expect_ok(t, cvt_set(&engine.cvt, 1, font_types.F26_Dot6(128)))
	expect_ok(t, engine_op_rtg(&engine))
	push(t, &engine, 1)
	push(t, &engine, 1)
	expect_ok(t, engine_op_mirp(&engine, u8(read_fonts.Opcode.MIRP00100)))
	twilight := &engine.graphics.zones[.Twilight]
	original, original_err := zone_original(twilight, 1)
	expect_ok(t, original_err)
	testing.expect_value(t, original^, font_types.Point(font_types.F26_Dot6){0, 128})
	point, point_err := zone_point(twilight, 1)
	expect_ok(t, point_err)
	testing.expect_value(t, point^, font_types.Point(font_types.F26_Dot6){0, 128})
}

@(test)
port__outline__glyf__hint__engine__outline__tests__mirp_does_not_panic_with_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	push(t, &engine, max(i32))
	// Just don't panic on overflow
	expect_ok(t, engine_op_mirp(&engine, u8(read_fonts.Opcode.MIRP10000)))
}

@(test)
port__outline__glyf__hint__engine__outline__tests__alignrp :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	engine.graphics.zp1 = .Glyph
	engine.graphics.rp0 = 0
	engine_set_point_f26dot6(t, &engine, 1, 0, {132, -231})
	engine_set_point_f26dot6(t, &engine, 1, 1, {-72, 109})
	push(t, &engine, 1)
	expect_ok(t, engine_op_alignrp(&engine))
	expect_glyph_point(t, &engine, 1, {-45, 122})
}

@(test)
port__outline__glyf__hint__engine__outline__tests__isect :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.graphics.zp0 = .Glyph
	engine.graphics.zp1 = .Glyph
	engine.graphics.rp0 = 0
	// Two points for line 1
	engine_set_point_f26dot6(t, &engine, 1, 0, {0, 0})
	engine_set_point_f26dot6(t, &engine, 1, 1, {100, 100})
	// And two more for line 2
	engine_set_point_f26dot6(t, &engine, 1, 2, {0, 100})
	engine_set_point_f26dot6(t, &engine, 1, 3, {100, 0})
	// Push point numbers: first is the point where the
	// intersection should be stored.
	for ix in ([?]i32{4, 0, 1, 2, 3}) {
		push(t, &engine, ix)
	}
	expect_ok(t, engine_op_isect(&engine))
	expect_glyph_point(t, &engine, 4, {50, 50})
}

@(test)
port__outline__glyf__hint__engine__outline__tests__isect_does_not_panic_with_extreme_coords :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.graphics.zp0 = .Glyph
	engine.graphics.zp1 = .Glyph
	engine.graphics.zp2 = .Glyph
	// Set two lines with extreme coordinates to stress the wrapping math.
	engine_set_point_f26dot6(t, &engine, 1, 0, {min(i32), max(i32)})
	engine_set_point_f26dot6(t, &engine, 1, 1, {max(i32), min(i32)})
	engine_set_point_f26dot6(t, &engine, 1, 2, {max(i32), max(i32)})
	engine_set_point_f26dot6(t, &engine, 1, 3, {min(i32), min(i32)})
	for ix in ([?]i32{4, 0, 1, 2, 3}) {
		push(t, &engine, ix)
	}
	// Don't panic on overflow!
	expect_ok(t, engine_op_isect(&engine))
}

@(test)
port__outline__glyf__hint__engine__outline__tests__alignpts :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	engine.graphics.zp1 = .Glyph
	engine_set_point_f26dot6(t, &engine, 1, 0, {132, -231})
	engine_set_point_f26dot6(t, &engine, 1, 1, {-72, 109})
	push(t, &engine, 0)
	push(t, &engine, 1)
	expect_ok(t, engine_op_alignpts(&engine))
	expect_glyph_point(t, &engine, 0, {119, -238})
	expect_glyph_point(t, &engine, 1, {-59, 116})
}

@(test)
port__outline__glyf__hint__engine__outline__tests__ip :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	engine.graphics.zp1 = .Glyph
	engine.graphics.zp2 = .Glyph
	engine.graphics.rp1 = 2
	engine.graphics.rp2 = 3
	engine_set_point_f26dot6(t, &engine, 1, 2, {72, -109})
	engine_set_point_f26dot6(t, &engine, 1, 1, {132, -231})
	push(t, &engine, 1)
	expect_ok(t, engine_op_ip(&engine))
	expect_glyph_point(t, &engine, 1, {147, -223})
}

@(test)
port__outline__glyf__hint__engine__outline__tests__iup_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	// IUP shift and interpolate logic is tested in ../zone.rs so just
	// check the flags here.
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	testing.expect(t, !engine.graphics.did_iup_x)
	testing.expect(t, !engine.graphics.did_iup_y)
	// IUP[y]
	expect_ok(t, engine_op_iup(&engine, 0))
	testing.expect(t, !engine.graphics.did_iup_x)
	testing.expect(t, engine.graphics.did_iup_y)
	// IUP[x]
	expect_ok(t, engine_op_iup(&engine, 1))
	testing.expect(t, engine.graphics.did_iup_x)
	testing.expect(t, engine.graphics.did_iup_y)
}

// Add with overflow caught by fuzzer:
// https://issues.oss-fuzz.com/issues/377736138
@(test)
port__outline__glyf__hint__engine__outline__tests__flip_region_avoid_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	push(t, &engine, 1)
	push(t, &engine, -1)
	// Just don't panic
	_ = engine_set_on_curve_for_range(&engine, true)
}

set_test_vectors :: proc(engine: ^Engine) {
	v := normalize14(100, 50)
	engine.graphics.proj_vector = v
	engine.graphics.dual_proj_vector = v
	engine.graphics.freedom_vector = v
	graphics_state_update_projection_state(&engine.graphics)
}

engine_set_point_f26dot6 :: proc(
	t: ^testing.T,
	self: ^Engine,
	zone_ix: int,
	point_ix: int,
	xy: [2]i32,
	loc := #caller_location,
) {
	p, err := zone_point(&self.graphics.zones[Zone_Pointer(zone_ix)], point_ix)
	expect_ok(t, err, loc)
	if p != nil {
		p.x = font_types.F26_Dot6(xy[0])
		p.y = font_types.F26_Dot6(xy[1])
	}
}

// The golden test

// Replays engine.txt: each `state` line sets the machine up, and each line
// after it, `<op> <opcode> <loop> <stack> = <result> st=<stack left>
// <what changed>`, runs one instruction on a copy of it.
@(test)
port__outline__glyf__hint__engine__outline__instructions_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	MAX_REPORTED :: 10
	path := testkit.package_file("testdata/glyf-engine-04/engine.txt")
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	lines := strings.split(strings.trim_suffix(string(data), "\n"), "\n", context.temp_allocator)
	testing.expectf(t, len(lines) > 1000, "engine.txt has %d lines", len(lines))
	state: State
	differ := 0
	for line, i in lines {
		if strings.has_prefix(line, "state ") {
			state = state_parse(strings.split(line[len("state "):], " ", context.temp_allocator))
			continue
		}
		eq := strings.index(line, " = ")
		if !testing.expectf(t, eq > 0, "engine.txt:%d: no result", i + 1) {
			return
		}
		got := instruction_text(state, strings.split(line[:eq], " ", context.temp_allocator))
		if got != line[eq + 3:] {
			differ += 1
			if differ <= MAX_REPORTED {
				testing.expectf(t, false, "engine.txt:%d: %s = %s, expected %s", i + 1, line[:eq], got, line[eq + 3:])
			}
		}
	}
	testing.expectf(t, differ == 0, "engine.txt: %d lines differ", differ)
}

// A `state` line of engine.txt, everything an instruction reads. Its slices
// are in temp memory.
State :: struct {
	vectors:                [3]font_types.Point(i32),
	backward_compatibility: bool,
	did_iup_x, did_iup_y:   bool,
	is_pedantic:            bool,
	is_composite:           bool,
	auto_flip:              bool,
	native_cleartype:       bool,
	is_rotated:             bool,
	is_stretched:           bool,
	scan_control:           bool,
	program:                read_fonts.Program,
	zp:                     [3]Zone_Pointer,
	rp:                     [3]int,
	round:                  Round_State,
	// Control value cut-in, minimum distance, single width cut-in, single
	// width.
	distances:              [4]font_types.F26_Dot6,
	scale, ppem:            i32,
	instruct_control:       u8,
	target:                 Target,
	cvt:                    []i32,
	glyph, twilight:        Zone,
}

arg_i32 :: proc(s: string) -> i32 {
	value, ok := strconv.parse_int(s, 10)
	fmt.assertf(ok, "%q is not an integer", s)
	return i32(value)
}

// The items of a list (`-` is empty), in temp memory.
arg_list :: proc(s: string) -> []string {
	if s == "-" {
		return nil
	}
	return strings.split(s, ";", context.temp_allocator)
}

arg_ints :: proc(s: string) -> []i32 {
	items := arg_list(s)
	values := make([]i32, len(items), context.temp_allocator)
	for item, i in items {
		values[i] = arg_i32(item)
	}
	return values
}

arg_points :: proc($T: typeid, s: string) -> []font_types.Point(T) {
	items := arg_list(s)
	points := make([]font_types.Point(T), len(items), context.temp_allocator)
	for item, i in items {
		comma := strings.index_byte(item, ',')
		points[i] = {T(arg_i32(item[:comma])), T(arg_i32(item[comma + 1:]))}
	}
	return points
}

arg_flags :: proc(s: string) -> []read_fonts.Point_Flags {
	items := arg_ints(s)
	flags := make([]read_fonts.Point_Flags, len(items), context.temp_allocator)
	for item, i in items {
		flags[i] = read_fonts.point_flags_from_bits(u8(item))
	}
	return flags
}

state_parse :: proc(a: []string) -> (state: State) {
	copy(state.vectors[:], arg_points(i32, a[0]))
	bits_ := a[1]
	state.backward_compatibility = bits_[0] == '1'
	state.did_iup_x = bits_[1] == '1'
	state.did_iup_y = bits_[2] == '1'
	state.is_pedantic = bits_[3] == '1'
	state.is_composite = bits_[4] == '1'
	state.auto_flip = bits_[5] == '1'
	state.native_cleartype = bits_[6] == '1'
	state.is_rotated = bits_[7] == '1'
	state.is_stretched = bits_[8] == '1'
	state.scan_control = bits_[9] == '1'
	state.program = read_fonts.Program(arg_i32(a[2]))
	for value, i in arg_ints(a[3]) {
		state.zp[i] = Zone_Pointer(value)
	}
	for value, i in arg_ints(a[4]) {
		state.rp[i] = int(value)
	}
	round_state := arg_ints(a[5])
	state.round = Round_State {
		mode      = Round_Mode(round_state[0]),
		threshold = round_state[1],
		phase     = round_state[2],
		period    = round_state[3],
	}
	for value, i in arg_ints(a[6]) {
		state.distances[i] = font_types.F26_Dot6(value)
	}
	instance := arg_ints(a[7])
	state.scale, state.ppem = instance[0], instance[1]
	state.instruct_control = u8(instance[2])
	switch instance[3] {
	case 0:
		state.target = Target_Mono{}
	case 1:
		state.target = target_from_smooth_mode(.Normal)
	case:
		state.target = Target_Smooth {
			mode                    = .Normal,
			symmetric_rendering     = false,
			preserve_linear_metrics = true,
		}
	}
	state.cvt = arg_ints(a[8])
	ends := arg_ints(a[13])
	contours := make([]u16, len(ends), context.temp_allocator)
	for end, i in ends {
		contours[i] = u16(end)
	}
	state.glyph = Zone {
		unscaled = arg_points(i32, a[9]),
		original = arg_points(font_types.F26_Dot6, a[10]),
		points   = arg_points(font_types.F26_Dot6, a[11]),
		flags    = arg_flags(a[12]),
		contours = contours,
	}
	state.twilight = Zone {
		unscaled = nil,
		original = arg_points(font_types.F26_Dot6, a[14]),
		points   = arg_points(font_types.F26_Dot6, a[15]),
		flags    = arg_flags(a[16]),
		contours = nil,
	}
	return
}

// A copy of the parts of `zone` an instruction may change, in temp memory.
zone_copy :: proc(zone: Zone) -> Zone {
	return Zone {
		unscaled = zone.unscaled,
		original = slice.clone(zone.original, context.temp_allocator),
		points = slice.clone(zone.points, context.temp_allocator),
		flags = slice.clone(zone.flags, context.temp_allocator),
		contours = zone.contours,
	}
}

// Runs the instruction `a` (its name, opcode, loop counter and stack) on a
// copy of `state` and returns its line's result, in temp memory.
instruction_text :: proc(state: State, a: []string) -> string {
	STACK :: 8
	graphics := graphics_state_default()
	graphics.auto_flip = state.auto_flip
	graphics.control_value_cutin = state.distances[0]
	graphics.min_distance = state.distances[1]
	graphics.single_width_cutin = state.distances[2]
	graphics.single_width = state.distances[3]
	graphics.instruct_control = state.instruct_control
	graphics.scan_control = state.scan_control
	graphics.target = state.target
	graphics.scale = state.scale
	graphics.ppem = state.ppem
	graphics.is_rotated = state.is_rotated
	graphics.is_stretched = state.is_stretched
	graphics.proj_vector = state.vectors[0]
	graphics.dual_proj_vector = state.vectors[1]
	graphics.freedom_vector = state.vectors[2]
	graphics.round_state = state.round
	graphics.rp0, graphics.rp1, graphics.rp2 = state.rp[0], state.rp[1], state.rp[2]
	graphics.zp0, graphics.zp1, graphics.zp2 = state.zp[0], state.zp[1], state.zp[2]
	graphics.zones[.Twilight] = zone_copy(state.twilight)
	graphics.zones[.Glyph] = zone_copy(state.glyph)
	graphics.is_composite = state.is_composite
	graphics.backward_compatibility = state.backward_compatibility
	graphics.is_pedantic = state.is_pedantic
	graphics.did_iup_x = state.did_iup_x
	graphics.did_iup_y = state.did_iup_y
	graphics_state_update_projection_state(&graphics)
	graphics.loop_counter = u32(arg_i32(a[2]))
	values: [STACK]i32
	stack := Value_Stack {
		values      = values[:],
		is_pedantic = state.is_pedantic,
	}
	for value in arg_ints(a[3]) {
		err := value_stack_push(&stack, value)
		fmt.assertf(err == nil, "%v", err)
	}
	cleartype := CLEAR_TYPE_STATE_DEFAULT
	if state.native_cleartype {
		cleartype = clear_type_state_make(.Enhanced, false, RASTER_POLICY_DEFAULT)
	}
	engine := Engine {
		graphics = graphics,
		cvt = Cvt(overlay_slice_make_writable(slice.clone(state.cvt, context.temp_allocator))),
		value_stack = stack,
		program = {initial = state.program, current = state.program},
		cleartype = cleartype,
	}
	before := fields_text(&engine)
	err := run_instruction(&engine, a[0], u8(arg_i32(a[1])))
	b := strings.builder_make(context.temp_allocator)
	if err == nil {
		strings.write_string(&b, "ok")
	} else {
		kind := strings.builder_make(context.temp_allocator)
		read_fonts.hint_error_kind_format(&kind, err)
		text, _ := strings.replace_all(strings.to_string(kind), " ", "_", context.temp_allocator)
		strings.write_string(&b, text)
	}
	fmt.sbprintf(&b, " st=%s", ints_text(value_stack_values(&engine.value_stack)))
	for after, field in fields_text(&engine) {
		if after != before[field] {
			fmt.sbprintf(&b, " %s=%s", field_names[field], after)
		}
	}
	return strings.to_string(b)
}

run_instruction :: proc(engine: ^Engine, op: string, opcode: u8) -> read_fonts.Hint_Error_Kind {
	Plain :: struct {
		name: string,
		op:   proc(self: ^Engine) -> read_fonts.Hint_Error_Kind,
	}
	With_Opcode :: struct {
		name: string,
		op:   proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind,
	}
	plain := [?]Plain {
		{"sfvtpv", engine_op_sfvtpv},
		{"spvfs", engine_op_spvfs},
		{"sfvfs", engine_op_sfvfs},
		{"gpv", engine_op_gpv},
		{"gfv", engine_op_gfv},
		{"srp0", engine_op_srp0},
		{"srp1", engine_op_srp1},
		{"srp2", engine_op_srp2},
		{"szp0", engine_op_szp0},
		{"szp1", engine_op_szp1},
		{"szp2", engine_op_szp2},
		{"szps", engine_op_szps},
		{"rthg", engine_op_rthg},
		{"rtg", engine_op_rtg},
		{"rtdg", engine_op_rtdg},
		{"rdtg", engine_op_rdtg},
		{"rutg", engine_op_rutg},
		{"roff", engine_op_roff},
		{"sround", engine_op_sround},
		{"s45round", engine_op_s45round},
		{"sloop", engine_op_sloop},
		{"smd", engine_op_smd},
		{"instctrl", engine_op_instctrl},
		{"scanctrl", engine_op_scanctrl},
		{"scantype", engine_op_scantype},
		{"scvtci", engine_op_scvtci},
		{"sswci", engine_op_sswci},
		{"ssw", engine_op_ssw},
		{"flipon", engine_op_flipon},
		{"flipoff", engine_op_flipoff},
		{"sangw", engine_op_sangw},
		{"sdb", engine_op_sdb},
		{"sds", engine_op_sds},
		{"flippt", engine_op_flippt},
		{"fliprgon", engine_op_fliprgon},
		{"fliprgoff", engine_op_fliprgoff},
		{"shpix", engine_op_shpix},
		{"alignrp", engine_op_alignrp},
		{"isect", engine_op_isect},
		{"alignpts", engine_op_alignpts},
		{"ip", engine_op_ip},
		{"utp", engine_op_utp},
	}
	with_opcode := [?]With_Opcode {
		{"svtca", engine_op_svtca},
		{"svtl", engine_op_svtl},
		{"sdpvtl", engine_op_sdpvtl},
		{"shp", engine_op_shp},
		{"shc", engine_op_shc},
		{"shz", engine_op_shz},
		{"msirp", engine_op_msirp},
		{"mdap", engine_op_mdap},
		{"miap", engine_op_miap},
		{"mdrp", engine_op_mdrp},
		{"mirp", engine_op_mirp},
		{"iup", engine_op_iup},
	}
	for entry in plain {
		if entry.name == op {
			return entry.op(engine)
		}
	}
	for entry in with_opcode {
		if entry.name == op {
			return entry.op(engine, opcode)
		}
	}
	fmt.panicf("no instruction %s", op)
}

// What an instruction may change, in engine.txt's order.
field_names := [?]string{"v", "a", "z", "rp", "l", "b", "r", "d", "p", "o", "f", "tp", "to", "tf"}

fields_text :: proc(engine: ^Engine) -> (texts: [len(field_names)]string) {
	gs := &engine.graphics
	vectors := [?]font_types.Point(i32){gs.proj_vector, gs.dual_proj_vector, gs.freedom_vector}
	glyph, twilight := &gs.zones[.Glyph], &gs.zones[.Twilight]
	return {
		points_text(vectors[:]),
		ints_text({i32(gs.proj_axis), i32(gs.dual_proj_axis), i32(gs.freedom_axis), gs.fdotp}),
		ints_text({i32(gs.zp0), i32(gs.zp1), i32(gs.zp2)}),
		fmt.tprintf("%d;%d;%d", gs.rp0, gs.rp1, gs.rp2),
		fmt.tprintf("%d", gs.loop_counter),
		ints_text({i32(gs.backward_compatibility), i32(gs.did_iup_x), i32(gs.did_iup_y)}),
		ints_text({i32(gs.round_state.mode), gs.round_state.threshold, gs.round_state.phase, gs.round_state.period}),
		ints_text(
			{
				i32(gs.auto_flip),
				i32(gs.control_value_cutin),
				i32(gs.min_distance),
				i32(gs.single_width_cutin),
				i32(gs.single_width),
				i32(gs.delta_base),
				i32(gs.delta_shift),
				i32(gs.instruct_control),
				i32(gs.scan_control),
				gs.scan_type,
			},
		),
		points_text(glyph.points),
		points_text(glyph.original),
		flags_text(glyph.flags),
		points_text(twilight.points),
		points_text(twilight.original),
		flags_text(twilight.flags),
	}
}

ints_text :: proc(values: []i32) -> string {
	if len(values) == 0 {
		return "-"
	}
	b := strings.builder_make(context.temp_allocator)
	for value, i in values {
		if i != 0 {
			strings.write_byte(&b, ';')
		}
		strings.write_int(&b, int(value))
	}
	return strings.to_string(b)
}

points_text :: proc(points: []font_types.Point($T)) -> string {
	if len(points) == 0 {
		return "-"
	}
	b := strings.builder_make(context.temp_allocator)
	for point, i in points {
		if i != 0 {
			strings.write_byte(&b, ';')
		}
		strings.write_int(&b, int(point.x))
		strings.write_byte(&b, ',')
		strings.write_int(&b, int(point.y))
	}
	return strings.to_string(b)
}

flags_text :: proc(flags: []read_fonts.Point_Flags) -> string {
	values := make([]i32, len(flags), context.temp_allocator)
	for flag, i in flags {
		values[i] = i32(transmute(u8)flag)
	}
	return ints_text(values)
}
