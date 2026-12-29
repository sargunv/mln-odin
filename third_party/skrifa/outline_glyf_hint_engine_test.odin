#+test
package mln_third_party_skrifa

import "core:slice"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The engine that the tests of every instruction file use

// Mock engine for testing.
//
// It owns no heap memory, so nothing needs destroying.
@(private)
Mock_Engine :: struct {
	cvt_storage:    [32]i32,
	value_stack:    [32]i32,
	definitions:    [8]Definition,
	unscaled:       [32]font_types.Point(i32),
	points:         [64]font_types.Point(font_types.F26_Dot6),
	point_flags:    [32]read_fonts.Point_Flags,
	contours:       [1]u16,
	twilight:       [32]font_types.Point(font_types.F26_Dot6),
	twilight_flags: [32]read_fonts.Point_Flags,
}

@(private)
MOCK_ENGINE :: Mock_Engine {
	contours = {31},
}

// Borrowed: the engine is valid while `self` is.
@(private)
mock_engine_engine :: proc(self: ^Mock_Engine) -> Engine {
	cvt, storage := slice.split_at(self.cvt_storage[:], 16)
	function_defs, instruction_defs := slice.split_at(self.definitions[:], 5)
	definition := Definition_State {
		functions    = Definition_Map_Writable(function_defs),
		instructions = Definition_Map_Writable(instruction_defs),
	}
	for &point, i in self.unscaled {
		point.x = 57 + i32(i) * 2
		point.y = -point.x * 3
	}
	points, original := slice.split_at(self.points[:], 32)
	glyph_zone := Zone {
		unscaled = self.unscaled[:],
		original = original,
		points   = points,
		flags    = self.point_flags[:],
		contours = self.contours[:],
	}
	twilight_points, twilight_original := slice.split_at(self.twilight[:], 16)
	twilight_zone := Zone {
		unscaled = {},
		original = twilight_original,
		points   = twilight_points,
		flags    = self.twilight_flags[:],
		contours = {},
	}
	graphics_state := graphics_state_default()
	graphics_state.zones = {
		.Twilight = twilight_zone,
		.Glyph    = glyph_zone,
	}
	graphics_state_update_projection_state(&graphics_state)
	return Engine {
		graphics = graphics_state,
		cvt = Cvt(overlay_slice_make_writable(cvt)),
		storage = Storage(overlay_slice_make_writable(storage)),
		value_stack = Value_Stack{values = self.value_stack[:], is_pedantic = false},
		program = program_state_make({}, {}, {}, .Font),
		work_budget = Work_Budget{loop_limit = 10, backward_jumps = 0, loop_calls = 0, skipped = 0},
		definitions = definition,
		axis_count = 0,
		coords = {},
		cleartype = CLEAR_TYPE_STATE_DEFAULT,
	}
}

// Helper to push values to the stack, invoke an instruction, which must
// succeed, and check the expected result.
@(private)
engine_test_exec :: proc(
	t: ^testing.T,
	self: ^Engine,
	push: []i32,
	expected_result: i32,
	op: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind,
	loc := #caller_location,
) {
	push_all(t, self, push, loc)
	expect_ok(t, op(self), loc)
	expect_pop(t, self, expected_result, loc)
}

// Fails the test unless an instruction's result is a success.
@(private = "file")
expect_ok :: proc(t: ^testing.T, err: read_fonts.Hint_Error_Kind, loc := #caller_location) {
	testing.expectf(t, err == nil, "%v", err, loc = loc)
}

@(private = "file")
expect_err :: proc(t: ^testing.T, err, expected: read_fonts.Hint_Error_Kind, loc := #caller_location) {
	testing.expect_value(t, err, expected, loc = loc)
}

// Runs the program, which must succeed.
@(private = "file")
expect_run :: proc(t: ^testing.T, engine: ^Engine, loc := #caller_location) {
	err := engine_run(engine)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
}

// Runs the program, which must fail with an error of `kind` at `pc`.
@(private = "file")
expect_run_err :: proc(
	t: ^testing.T,
	engine: ^Engine,
	kind: read_fonts.Hint_Error_Kind,
	pc: int,
	loc := #caller_location,
) {
	err, failed := engine_run(engine).?
	testing.expect(t, failed, loc = loc)
	testing.expect_value(t, err.kind, kind, loc = loc)
	testing.expect_value(t, err.pc, pc, loc = loc)
}

@(private = "file")
push_all :: proc(t: ^testing.T, engine: ^Engine, values: []i32, loc := #caller_location) {
	for value in values {
		expect_ok(t, value_stack_push(&engine.value_stack, value), loc)
	}
}

@(private = "file")
expect_pop :: proc(t: ^testing.T, engine: ^Engine, expected: i32, loc := #caller_location) {
	value, err := value_stack_pop(&engine.value_stack)
	expect_ok(t, err, loc)
	testing.expect_value(t, value, expected, loc = loc)
}

@(private = "file")
expect_peek :: proc(t: ^testing.T, engine: ^Engine, expected: i32, loc := #caller_location) {
	value, ok := value_stack_peek(&engine.value_stack)
	testing.expect(t, ok, loc = loc)
	testing.expect_value(t, value, expected, loc = loc)
}

@(private = "file")
expect_values :: proc(t: ^testing.T, values, expected: []i32, loc := #caller_location) {
	testing.expectf(t, slice.equal(values, expected), "%v, expected %v", values, expected, loc = loc)
}

// Arithmetic instructions

// Test the binary operations that don't require fixed point
// arithmetic.
@(test)
port__outline__glyf__hint__engine__arith__tests__simple_binops :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	for a in i32(-10) ..= 10 {
		for b in i32(-10) ..= 10 {
			input := []i32{a, b}
			engine_test_exec(t, &engine, input, a + b, engine_op_add)
			engine_test_exec(t, &engine, input, a - b, engine_op_sub)
			engine_test_exec(t, &engine, input, max(a, b), engine_op_max)
			engine_test_exec(t, &engine, input, min(a, b), engine_op_min)
		}
	}
}

// Test the unary operations that don't require fixed point
// arithmetic.
@(test)
port__outline__glyf__hint__engine__arith__tests__simple_unops :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	for a in i32(-10) ..= 10 {
		input := []i32{a}
		engine_test_exec(t, &engine, input, -a, engine_op_neg)
		engine_test_exec(t, &engine, input, abs(a), engine_op_abs)
	}
}

@(test)
port__outline__glyf__hint__engine__arith__tests__f26dot6_binops :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	for i in i32(-10) ..= 10 {
		for j in i32(-10) ..= 10 {
			a := i * 64 + 30
			b := j * 64 - 30
			input := []i32{a, b}
			engine_test_exec(t, &engine, input, mul_div(a, b, 64), engine_op_mul)
			if b != 0 {
				engine_test_exec(t, &engine, input, mul_div_no_round(a, 64, b), engine_op_div)
			} else {
				push_all(t, &engine, {a, b})
				expect_err(t, engine_op_div(&engine), read_fonts.Hint_Error_Kind_Divide_By_Zero{})
			}
		}
	}
}

// The branch of `f26dot6_binops` its values never reach.
@(test)
port__outline__glyf__hint__engine__arith__divide_by_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	push_all(t, &engine, {64, 0})
	expect_err(t, engine_op_div(&engine), read_fonts.Hint_Error_Kind_Divide_By_Zero{})
}

@(test)
port__outline__glyf__hint__engine__arith__tests__f26dot6_unops :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	for i in i32(-10) ..= 10 {
		for b in i32(-10) ..= 10 {
			a := i * 64 + b
			input := []i32{a}
			engine_test_exec(t, &engine, input, floor(a), engine_op_floor)
			engine_test_exec(t, &engine, input, ceil(a), engine_op_ceiling)
		}
	}
}

// Control flow

@(test)
port__outline__glyf__hint__engine__control_flow__tests__if_else :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// Some code with nested ifs
	//odinfmt: disable
	ops := [?]read_fonts.Opcode{
		.IF,
			.ADD, // 1
			.SUB,
			.IF,
				.MUL, // 4
				.DIV,
			.ELSE, // 8
				.IUP0, // 7
				.IUP1,
			.EIF,
		.ELSE, // 10
			.RUTG, // 11
			.IF,
			.EIF,
		.EIF, // 14
	}
	//odinfmt: enable
	bytecode: [len(ops)]u8
	for opcode, i in ops {
		bytecode[i] = u8(opcode)
	}
	engine.program.decoder.bytecode = bytecode[:]
	// Outer if
	{
		// push a true value to enter the first branch
		engine.program.decoder.pc = 1
		push_all(t, &engine, {1})
		expect_ok(t, engine_op_if(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 1)
		// false enters the else branch
		engine.program.decoder.pc = 1
		push_all(t, &engine, {0})
		expect_ok(t, engine_op_if(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 11)
	}
	// Inner if
	{
		// push a true value to enter the first branch
		engine.program.decoder.pc = 4
		push_all(t, &engine, {1})
		expect_ok(t, engine_op_if(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 4)
		// false enters the else branch
		engine.program.decoder.pc = 4
		push_all(t, &engine, {0})
		expect_ok(t, engine_op_if(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 7)
	}
	// Else with nested if
	{
		// This jumps to the instruction after the next EIF, skipping any
		// nested conditional blocks
		engine.program.decoder.pc = 10
		expect_ok(t, engine_op_else(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 15)
		engine.program.decoder.pc = 8
		expect_ok(t, engine_op_else(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 10)
	}
}

@(test)
port__outline__glyf__hint__engine__control_flow__tests__jumps :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// Unconditional jump
	{
		engine.program.decoder.pc = 1000
		push_all(t, &engine, {100})
		expect_ok(t, engine_op_jmpr(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 1099)
	}
	// Jump if true
	{
		engine.program.decoder.pc = 1000
		// first test false condition, pc shouldn't change
		push_all(t, &engine, {100, 0})
		expect_ok(t, engine_op_jrot(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 1000)
		// then true condition
		push_all(t, &engine, {100, 1})
		expect_ok(t, engine_op_jrot(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 1099)
	}
	// Jump if false
	{
		engine.program.decoder.pc = 1000
		// first test true condition, pc shouldn't change
		push_all(t, &engine, {-100, 1})
		expect_ok(t, engine_op_jrof(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 1000)
		// then false condition
		push_all(t, &engine, {-100, 0})
		expect_ok(t, engine_op_jrof(&engine))
		testing.expect_value(t, engine.program.decoder.pc, 899)
	}
	// Exhaust backward jump loop budget
	{
		engine.work_budget.loop_limit = 40
		for i in 0 ..< 45 {
			push_all(t, &engine, {-5})
			result := engine_op_jmpr(&engine)
			if i < 39 {
				expect_ok(t, result)
			} else {
				expect_err(t, result, read_fonts.Hint_Error_Kind_Exceeded_Execution_Budget{})
			}
		}
	}
}

@(test)
port__outline__glyf__hint__engine__control_flow__tests__skipping_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	bytecode := [?]u8{u8(read_fonts.Opcode.IF), u8(read_fonts.Opcode.EIF)}
	engine.program.decoder.bytecode = bytecode[:]
	// Simulate the budget being exhausted and trigger one more skipped
	// instruction while scanning for matching control-flow opcodes.
	engine.work_budget.skipped = MAX_RUN_INSTRUCTIONS
	engine.program.decoder.pc = 1
	push_all(t, &engine, {0})
	result := engine_op_if(&engine)
	expect_err(t, result, read_fonts.Hint_Error_Kind_Exceeded_Execution_Budget{})
}

// The control value table

@(test)
port__outline__glyf__hint__engine__cvt__tests__write_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	for i in i32(0) ..< 8 {
		push_all(t, &engine, {i, i * 2})
		expect_ok(t, engine_op_wcvtp(&engine))
	}
	for i in i32(0) ..< 8 {
		push_all(t, &engine, {i})
		expect_ok(t, engine_op_rcvt(&engine))
		expect_pop(t, &engine, i * 2)
	}
}

@(test)
port__outline__glyf__hint__engine__cvt__tests__write_scaled_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	scale := i32(64)
	engine.graphics.scale = scale
	for i in i32(0) ..< 8 {
		push_all(t, &engine, {i, i * 2})
		// WCVTF takes a value in font units and converts to pixels
		// with the current scale
		expect_ok(t, engine_op_wcvtf(&engine))
	}
	for i in i32(0) ..< 8 {
		push_all(t, &engine, {i})
		expect_ok(t, engine_op_rcvt(&engine))
		expect_pop(t, &engine, mul(i * 2, scale))
	}
}

@(test)
port__outline__glyf__hint__engine__cvt__tests__pedantry :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	oob_index := i32(1000)
	oob_error := read_fonts.Hint_Error_Kind_Invalid_Cvt_Index(oob_index)
	// Disable pedantic mode: OOB writes are ignored, OOB reads
	// push 0
	engine.graphics.is_pedantic = false
	push_all(t, &engine, {oob_index, 0})
	expect_ok(t, engine_op_wcvtp(&engine))
	push_all(t, &engine, {oob_index, 0})
	expect_ok(t, engine_op_wcvtf(&engine))
	push_all(t, &engine, {oob_index})
	expect_ok(t, engine_op_rcvt(&engine))
	// Enable pedantic mode: OOB reads/writes error
	engine.graphics.is_pedantic = true
	push_all(t, &engine, {oob_index, 0})
	expect_err(t, engine_op_wcvtp(&engine), oob_error)
	push_all(t, &engine, {oob_index, 0})
	expect_err(t, engine_op_wcvtf(&engine), oob_error)
	push_all(t, &engine, {oob_index})
	expect_err(t, engine_op_rcvt(&engine), oob_error)
}

// Reading and writing data

@(test)
port__outline__glyf__hint__engine__data__tests__measure_ppem_and_point_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	ppem := i32(20)
	engine.graphics.ppem = ppem
	expect_ok(t, engine_op_mppem(&engine))
	expect_pop(t, &engine, ppem)
	expect_ok(t, engine_op_mps(&engine))
	expect_pop(t, &engine, ppem * 64)
}

@(test)
port__outline__glyf__hint__engine__data__tests__mps_saturates_on_large_ppem :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.graphics.ppem = max(i32)
	expect_ok(t, engine_op_mps(&engine))
	expect_pop(t, &engine, max(i32))
}

@(test)
port__outline__glyf__hint__engine__data__tests__gc :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	// current point projected coord
	set_point(t, &engine.graphics.zones[.Glyph], 1, 132, -256)
	push_all(t, &engine, {1})
	expect_ok(t, engine_op_gc(&engine, 0))
	expect_pop(t, &engine, 4)
	// original point projected coord
	set_original(t, &engine.graphics.zones[.Glyph], 1, -64, 521)
	push_all(t, &engine, {1})
	expect_ok(t, engine_op_gc(&engine, 1))
	expect_pop(t, &engine, 176)
}

@(test)
port__outline__glyf__hint__engine__data__tests__scfs :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	// This instruction is a nop in backward compatibility mode
	// and before IUP.
	engine.graphics.backward_compatibility = false
	engine.graphics.did_iup_x = true
	engine.graphics.did_iup_y = true
	// use the twilight zone to test the optional code path
	engine.graphics.zp2 = .Twilight
	zone := &engine.graphics.zones[.Twilight]
	set_point(t, zone, 1, 132, -256)
	// assert we're not currently the same
	testing.expect(t, get_point(t, zone, 1) != get_original(t, zone, 1))
	// push point number
	push_all(t, &engine, {1})
	// push value to match
	push_all(t, &engine, {42})
	// set coordinate from stack!
	expect_ok(t, engine_op_scfs(&engine))
	point := get_point(t, zone, 1)
	testing.expect_value(t, i32(point.x), 166)
	testing.expect_value(t, i32(point.y), -239)
	// ensure that we set original = point
	testing.expect_value(t, get_original(t, zone, 1), point)
}

@(test)
port__outline__glyf__hint__engine__data__tests__md_scaled :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	// first path, measure in grid fitted outline
	zone := graphics_state_zone(&engine.graphics, .Glyph)
	set_point(t, zone, 1, 132, -256)
	set_point(t, zone, 3, -64, 100)
	// now measure
	push_all(t, &engine, {1, 3})
	expect_ok(t, engine_op_md(&engine, 1))
	expect_pop(t, &engine, 16)
}

@(test)
port__outline__glyf__hint__engine__data__tests__md_unscaled :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	// second path, measure in original unscaled outline.
	// unscaled points are set in mock engine but we need a scale
	engine.graphics.scale = 375912
	push_all(t, &engine, {1, 3})
	expect_ok(t, engine_op_md(&engine, 0))
	expect_pop(t, &engine, 11)
}

@(test)
port__outline__glyf__hint__engine__data__tests__md_twilight :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	set_test_vectors(&engine)
	// final path, measure in original outline, in twilight zone
	engine.graphics.zp0 = .Twilight
	engine.graphics.zp1 = .Twilight
	// set some points
	zone := graphics_state_zone(&engine.graphics, .Twilight)
	set_original(t, zone, 1, 132, -256)
	set_original(t, zone, 3, -64, 100)
	// now measure
	push_all(t, &engine, {1, 3})
	expect_ok(t, engine_op_md(&engine, 0))
	expect_pop(t, &engine, 16)
}

@(private = "file")
set_test_vectors :: proc(engine: ^Engine) {
	v := normalize14(100, 50)
	engine.graphics.proj_vector = v
	engine.graphics.dual_proj_vector = v
	engine.graphics.freedom_vector = v
	graphics_state_update_projection_state(&engine.graphics)
}

// Sets a scaled point of `zone`, in bits.
@(private = "file")
set_point :: proc(t: ^testing.T, zone: ^Zone, index: int, x, y: i32, loc := #caller_location) {
	point, err := zone_point(zone, index)
	expect_ok(t, err, loc)
	if point != nil {
		point^ = {font_types.F26_Dot6(x), font_types.F26_Dot6(y)}
	}
}

// Sets an original point of `zone`, in bits.
@(private = "file")
set_original :: proc(t: ^testing.T, zone: ^Zone, index: int, x, y: i32, loc := #caller_location) {
	point, err := zone_original(zone, index)
	expect_ok(t, err, loc)
	if point != nil {
		point^ = {font_types.F26_Dot6(x), font_types.F26_Dot6(y)}
	}
}

@(private = "file")
get_point :: proc(
	t: ^testing.T,
	zone: ^Zone,
	index: int,
	loc := #caller_location,
) -> font_types.Point(font_types.F26_Dot6) {
	point, err := zone_point(zone, index)
	expect_ok(t, err, loc)
	return point^
}

@(private = "file")
get_original :: proc(
	t: ^testing.T,
	zone: ^Zone,
	index: int,
	loc := #caller_location,
) -> font_types.Point(font_types.F26_Dot6) {
	point, err := zone_original(zone, index)
	expect_ok(t, err, loc)
	return point^
}

// Function and instruction definitions

// Define two functions, one of which calls the other with
// both CALL and LOOPCALL.
@(test)
port__outline__glyf__hint__engine__definition__tests__define_function_call_loopcall :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	//odinfmt: disable
	font_code := []u8{
		op(.PUSHB001), 1, 0,
		// FDEF 0: adds 2 to top stack value
		op(.FDEF),
			op(.PUSHB000), 2,
			op(.ADD),
		op(.ENDF),
		// FDEF 1: calls FDEF 0 once, loop calls 5 times, then
		// negates the result
		op(.FDEF),
			op(.PUSHB000), 0,
			op(.CALL),
			op(.PUSHB001), 5, 0,
			op(.LOOPCALL),
			op(.NEG),
		op(.ENDF),
	}
	//odinfmt: enable
	// Execute this code to define our functions
	engine_set_font_code(&engine, font_code)
	expect_run(t, &engine)
	// Call FDEF 1 with value of 10 on the stack:
	// * calls FDEF 0 which adds 2
	// * loop calls FDEF 0 an additional 5 times which adds a total of 10
	// * then negates the result
	// leaving -22 on the stack
	push_all(t, &engine, {10, 1})
	expect_ok(t, engine_op_call(&engine))
	expect_run(t, &engine)
	expect_pop(t, &engine, -22)
}

// Control value programs can override functions defined in the font
// program based on instance state.
@(test)
port__outline__glyf__hint__engine__definition__tests__override_function :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	//odinfmt: disable
	font_code := []u8{
		op(.PUSHB001), 0, 0,
		// FDEF 0: adds 2 to top stack value
		op(.FDEF),
			op(.PUSHB000), 2,
			op(.ADD),
		op(.ENDF),
		// Redefine FDEF 0: subtract 2 instead
		op(.FDEF),
			op(.PUSHB000), 2,
			op(.SUB),
		op(.ENDF),
	}
	//odinfmt: enable
	// Execute this code to define our functions
	engine_set_font_code(&engine, font_code)
	expect_run(t, &engine)
	// Call FDEF 0 with value of 10 on the stack:
	// * should subtract 2 rather than add
	// leaving 8 on the stack
	push_all(t, &engine, {10, 0})
	expect_ok(t, engine_op_call(&engine))
	expect_run(t, &engine)
	expect_pop(t, &engine, 8)
}

// Executes a call from a CV program into a font program.
//
// Tests Program_State bytecode/decoder management.
@(test)
port__outline__glyf__hint__engine__definition__tests__call_different_program :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	//odinfmt: disable
	font_code := []u8{
		op(.PUSHB000), 0,
		// FDEF 0: adds 2 to top stack value
		op(.FDEF),
			op(.PUSHB000), 2,
			op(.ADD),
		op(.ENDF),
	}
	cv_code := []u8{
		// Call function defined in font program and negate result
		op(.PUSHB001), 40, 0,
		op(.CALL),
		op(.NEG),
	}
	//odinfmt: enable
	glyph_code := []u8{}
	// Run font program first to define the function
	engine.program = program_state_make(font_code, cv_code, glyph_code, .Font)
	expect_run(t, &engine)
	// Now run CV program which calls into the font program
	engine.program = program_state_make(font_code, cv_code, glyph_code, .Control_Value)
	expect_run(t, &engine)
	// Executing CV program:
	// * pushes 40 to the stack
	// * calls FDEF 0 in font program which adds 2
	// * returns to CV program
	// * negates the value
	// leaving -42 on the stack
	expect_pop(t, &engine, -42)
}

// Fail when we exceed loop call budget.
@(test)
port__outline__glyf__hint__engine__definition__tests__loopcall_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	limit := engine.work_budget.loop_limit
	//odinfmt: disable
	font_code := []u8{
		op(.PUSHB001), 1, 0,
		// FDEF 0: does nothing
		op(.FDEF),
		op(.ENDF),
		// FDEF 1: loop calls FDEF 0 twice, exceeding the budget on the
		// second attempt
		op(.FDEF),
			op(.PUSHB001), u8(limit), 0,
			op(.LOOPCALL),
			op(.PUSHB001), 1, 0,
			op(.LOOPCALL), // pc = 13
		op(.ENDF),
	}
	//odinfmt: enable
	// Execute this code to define our functions
	engine_set_font_code(&engine, font_code)
	expect_run(t, &engine)
	// Call FDEF 1 which attempts to loop call FDEF 0 (limit + 1) times
	push_all(t, &engine, {10, 1})
	expect_ok(t, engine_op_call(&engine))
	expect_run_err(t, &engine, read_fonts.Hint_Error_Kind_Exceeded_Execution_Budget{}, 13)
}

// Defines an instruction using an available opcode and executes it.
@(test)
port__outline__glyf__hint__engine__definition__tests__define_instruction_and_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	//odinfmt: disable
	font_code := []u8{
		// IDEF 0x93: adds 2 to top stack value
		op(.PUSHB000), op(.INS93),
		op(.IDEF),
			op(.PUSHB000), 2,
			op(.ADD),
		op(.ENDF),
		// FDEF 0: uses defined instruction 0x93 and negates the result
		op(.PUSHB000), 0,
		op(.FDEF),
			op(.INS93),
			op(.NEG),
		op(.ENDF),
	}
	//odinfmt: enable
	// Execute this code to define our functions
	engine_set_font_code(&engine, font_code)
	expect_run(t, &engine)
	// Call FDEF 0 with value of 10 on the stack:
	// * executes defined instruction 0x93
	// * then negates the result
	// leaving -12 on the stack
	push_all(t, &engine, {10, 0})
	expect_ok(t, engine_op_call(&engine))
	expect_run(t, &engine)
	expect_pop(t, &engine, -12)
}

// Invalid to nest definitions.
@(test)
port__outline__glyf__hint__engine__definition__tests__nested_definition :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	//odinfmt: disable
	font_code := []u8{
		op(.PUSHB001), 1, 0,
		op(.FDEF), // pc = 3
			op(.FDEF),
			op(.ENDF),
		op(.ENDF),
	}
	//odinfmt: enable
	// Execute this code to define our functions
	engine_set_font_code(&engine, font_code)
	expect_run_err(t, &engine, read_fonts.Hint_Error_Kind_Nested_Definition{}, 3)
}

// Invalid to modify definitions from the glyph program.
@(test)
port__outline__glyf__hint__engine__definition__tests__definition_in_glyph_program :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	//odinfmt: disable
	font_code := []u8{
		op(.PUSHB000), 0,
		op(.FDEF), // pc = 2
		op(.ENDF),
	}
	//odinfmt: enable
	engine_set_font_code(&engine, font_code)
	engine.program.initial = .Glyph
	expect_run_err(t, &engine, read_fonts.Hint_Error_Kind_Definition_In_Glyph_Program{}, 2)
}

@(test)
port__outline__glyf__hint__engine__definition__tests__undefined_function :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	push_all(t, &engine, {111})
	expect_err(t, engine_op_call(&engine), read_fonts.Hint_Error_Kind_Invalid_Definition(111))
}

// Fun function that just calls itself :)
@(test)
port__outline__glyf__hint__engine__definition__tests__infinite_recursion :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	//odinfmt: disable
	font_code := []u8{
		// FDEF 0: call FDEF 0
		op(.PUSHB000), 0,
		op(.FDEF),
			op(.PUSHB000), 0,
			op(.CALL), // pc = 5
		op(.ENDF),
	}
	//odinfmt: enable
	engine_set_font_code(&engine, font_code)
	expect_run(t, &engine)
	// Call stack overflow
	push_all(t, &engine, {0})
	expect_ok(t, engine_op_call(&engine))
	expect_run_err(t, &engine, read_fonts.Hint_Error_Kind_Call_Stack_Overflow{}, 5)
}

@(test)
port__outline__glyf__hint__engine__definition__tests__call_stack_underflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	font_code := []u8{op(.ENDF)}
	engine_set_font_code(&engine, font_code)
	expect_run_err(t, &engine, read_fonts.Hint_Error_Kind_Call_Stack_Underflow{}, 0)
}

@(test)
port__outline__glyf__hint__engine__definition__tests__unhandled_opcode :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	font_code := []u8{op(.INS28)}
	engine_set_font_code(&engine, font_code)
	expect_run_err(t, &engine, read_fonts.Hint_Error_Kind_Unhandled_Opcode(.INS28), 0)
}

@(test)
port__outline__glyf__hint__engine__definition__tests__too_many_definitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	//odinfmt: disable
	font_code := []u8{
		op(.PUSHB101), 0, 1, 2, 3, 4, 5,
		op(.FDEF), op(.ENDF),
		op(.FDEF), op(.ENDF),
		op(.FDEF), op(.ENDF),
		op(.FDEF), op(.ENDF),
		op(.FDEF), op(.ENDF),
		op(.FDEF), op(.ENDF),
	}
	//odinfmt: enable
	engine_set_font_code(&engine, font_code)
	expect_run_err(t, &engine, read_fonts.Hint_Error_Kind_Too_Many_Definitions{}, 17)
}

@(test)
port__outline__glyf__hint__engine__definition__tests__big_definition :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	font_code := make([dynamic]u8)
	defer delete(font_code)
	append(&font_code, op(.PUSHB000), 0, op(.FDEF))
	for _ in 0 ..< MAX_DEFINITION_SIZE + 1 {
		append(&font_code, op(.NEG))
	}
	append(&font_code, op(.ENDF))
	engine_set_font_code(&engine, font_code[:])
	engine.graphics.is_pedantic = true
	push_all(t, &engine, {1})
	expect_run_err(t, &engine, read_fonts.Hint_Error_Kind_Definition_Too_Large{}, 2)
}

@(private = "file")
op :: proc(opcode: read_fonts.Opcode) -> u8 {
	return u8(opcode)
}

// The engine borrows `code`.
@(private = "file")
engine_set_font_code :: proc(self: ^Engine, code: []u8) {
	self.program.bytecode[.Font] = code
	self.program.decoder.bytecode = code
	self.program.current = .Font
}

// Delta exceptions

@(private = "file")
Delta_Case :: struct {
	ppem_bias: i32,
	opcode:    read_fonts.Opcode,
}

@(test)
port__outline__glyf__hint__engine__delta__tests__deltap :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.graphics.backward_compatibility = false
	engine.graphics.zp0 = .Glyph
	raw_ppem := i32(16)
	raw_adjustment := i32(7)
	for c, point_ix in ([?]Delta_Case{{0, .DELTAP1}, {16, .DELTAP2}, {32, .DELTAP3}}) {
		ppem := raw_ppem + c.ppem_bias
		engine.graphics.ppem = ppem
		// packed ppem + adjustment entry
		packed_ppem := raw_ppem - i32(engine.graphics.delta_base)
		push_all(t, &engine, {(packed_ppem << 4) | raw_adjustment})
		// point index
		push_all(t, &engine, {i32(point_ix)})
		// exception count
		push_all(t, &engine, {1})
		expect_ok(t, engine_op_deltap(&engine, c.opcode))
		point := get_point(t, &engine.graphics.zones[.Glyph], point_ix)
		testing.expect_value(
			t,
			font_types.point_map(point, proc(v: font_types.F26_Dot6) -> i32 {return i32(v)}),
			font_types.Point(i32){-8, 0},
		)
	}
}

@(test)
port__outline__glyf__hint__engine__delta__tests__deltac :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	raw_ppem := i32(16)
	raw_adjustment := i32(7)
	for c, cvt_ix in ([?]Delta_Case{{0, .DELTAC1}, {16, .DELTAC2}, {32, .DELTAC3}}) {
		ppem := raw_ppem + c.ppem_bias
		engine.graphics.ppem = ppem
		// packed ppem + adjustment entry
		packed_ppem := raw_ppem - i32(engine.graphics.delta_base)
		push_all(t, &engine, {(packed_ppem << 4) | raw_adjustment})
		// cvt index
		push_all(t, &engine, {i32(cvt_ix)})
		// exception count
		push_all(t, &engine, {1})
		expect_ok(t, engine_op_deltac(&engine, c.opcode))
		value, err := cvt_get(&engine.cvt, cvt_ix)
		expect_ok(t, err)
		testing.expect_value(t, i32(value), -8)
	}
}

// Fuzzer detected timeout when the count supplied for deltap was
// negative. Converting to unsigned resulted in an absurdly high
// number leading to timeout.
// See <https://issues.oss-fuzz.com/issues/42538387>
// and <https://github.com/googlefonts/fontations/issues/1290>
@(test)
port__outline__glyf__hint__engine__delta__tests__deltap_negative_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// We don't care about the parameters to the instruction except
	// for the count which is set to -1
	stack := []i32{0, 0, -1}
	// Non-pedantic mode: we end up with a count of 0 so do nothing
	push_all(t, &engine, stack)
	// This just shouldn't hang the tests
	expect_ok(t, engine_op_deltap(&engine, .DELTAP3))
	// Pedantic mode: raise an error
	engine.value_stack.is_pedantic = true
	push_all(t, &engine, stack)
	expect_err(t, engine_op_deltap(&engine, .DELTAP3), read_fonts.Hint_Error_Kind_Invalid_Stack_Value(-1))
}

// Copy of the above test for DELTAC
@(test)
port__outline__glyf__hint__engine__delta__tests__deltac_negative_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// We don't care about the parameters to the instruction except
	// for the count which is set to -1
	stack := []i32{0, 0, -1}
	// Non-pedantic mode: we end up with a count of 0 so do nothing
	push_all(t, &engine, stack)
	// This just shouldn't hang the tests
	expect_ok(t, engine_op_deltac(&engine, .DELTAC3))
	// Pedantic mode: raise an error
	engine.value_stack.is_pedantic = true
	push_all(t, &engine, stack)
	expect_err(t, engine_op_deltac(&engine, .DELTAC3), read_fonts.Hint_Error_Kind_Invalid_Stack_Value(-1))
}

// Logical functions

@(test)
port__outline__glyf__hint__engine__logical__tests__compare_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	for a in i32(-10) ..= 10 {
		for b in i32(-10) ..= 10 {
			input := []i32{a, b}
			engine_test_exec(t, &engine, input, i32(a < b), engine_op_lt)
			engine_test_exec(t, &engine, input, i32(a <= b), engine_op_lteq)
			engine_test_exec(t, &engine, input, i32(a > b), engine_op_gt)
			engine_test_exec(t, &engine, input, i32(a >= b), engine_op_gteq)
			engine_test_exec(t, &engine, input, i32(a == b), engine_op_eq)
			engine_test_exec(t, &engine, input, i32(a != b), engine_op_neq)
		}
	}
}

@(test)
port__outline__glyf__hint__engine__logical__tests__parity_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	Case :: struct {
		input:   i32,
		is_even: bool,
	}
	// These operate on 26.6 so values are multiple of 64
	cases := [?]Case{{0, true}, {64, false}, {128, true}, {192, false}, {256, true}, {57, false}, {-128, true}}
	for c in cases {
		engine_test_exec(t, &engine, {c.input}, i32(c.is_even), engine_op_even)
	}
	for c in cases {
		engine_test_exec(t, &engine, {c.input}, i32(!c.is_even), engine_op_odd)
	}
}

@(test)
port__outline__glyf__hint__engine__logical__tests__parity_fractional_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine.graphics.round_state.mode = .Half_Grid
	// In half grid rounding, 0 rounds to 0.5
	engine_test_exec(t, &engine, {0}, 32, engine_op_round)
	// Ensure we drop the fractional part before checking parity.
	engine_test_exec(t, &engine, {0}, 1, engine_op_even)
	engine_test_exec(t, &engine, {0}, 0, engine_op_odd)
}

@(test)
port__outline__glyf__hint__engine__logical__tests__not_op :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	engine_test_exec(t, &engine, {0}, 1, engine_op_not)
	engine_test_exec(t, &engine, {234234}, 0, engine_op_not)
}

@(test)
port__outline__glyf__hint__engine__logical__tests__and_or_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	for x in i32(-10) ..= 10 {
		for y in i32(-10) ..= 10 {
			input := []i32{x, y}
			a := x != 0
			b := y != 0
			engine_test_exec(t, &engine, input, i32(a && b), engine_op_and)
			engine_test_exec(t, &engine, input, i32(a || b), engine_op_or)
		}
	}
}

// Miscellaneous instructions

@(private = "file")
Getinfo_Case :: struct {
	selector, result: i32,
}

@(test)
port__outline__glyf__hint__engine__misc__tests__getinfo :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// version
	engine_getinfo_test(t, &engine, GETINFO_VERSION_SELECTOR_BIT, 40)
	// not rotated
	engine_getinfo_test(t, &engine, GETINFO_GLYPH_ROTATED_SELECTOR_BIT, 0)
	// rotated
	engine.graphics.is_rotated = true
	engine_getinfo_test(t, &engine, GETINFO_GLYPH_ROTATED_SELECTOR_BIT, GETINFO_GLYPH_ROTATED_RESULT_BIT)
	// not stretched
	engine_getinfo_test(t, &engine, GETINFO_GLYPH_STRETCHED_SELECTOR_BIT, 0)
	// stretched
	engine.graphics.is_stretched = true
	engine_getinfo_test(t, &engine, GETINFO_GLYPH_STRETCHED_SELECTOR_BIT, GETINFO_GLYPH_STRETCHED_RESULT_BIT)
	// stretched and rotated
	engine_getinfo_test(
		t,
		&engine,
		GETINFO_GLYPH_ROTATED_SELECTOR_BIT | GETINFO_GLYPH_STRETCHED_SELECTOR_BIT,
		GETINFO_GLYPH_ROTATED_RESULT_BIT | GETINFO_GLYPH_STRETCHED_RESULT_BIT,
	)
	// not variable
	engine_getinfo_test(t, &engine, GETINFO_FONT_VARIATIONS_SELECTOR_BIT, 0)
	// variable
	engine.axis_count = 1
	engine_getinfo_test(t, &engine, GETINFO_FONT_VARIATIONS_SELECTOR_BIT, GETINFO_FONT_VARIATIONS_RESULT_BIT)
	// in strong hinting mode, the following selectors are always disabled
	engine.graphics.target = Target_Mono{}
	for selector in ([?]i32{GETINFO_SUBPIXEL_HINTING_SELECTOR_BIT, GETINFO_VERTICAL_LCD_SELECTOR_BIT, GETINFO_SUBPIXEL_POSITIONED_SELECTOR_BIT, GETINFO_SYMMETRICAL_SMOOTHING_SELECTOR_BIT, GETINFO_GRAYSCALE_CLEARTYPE_SELECTOR_BIT}) {
		engine_getinfo_test(t, &engine, selector, 0)
	}
	// set back to smooth mode
	engine.graphics.target = target_default()
	for c in ([?]Getinfo_Case {
			// default smooth mode is grayscale cleartype
			{GETINFO_GRAYSCALE_CLEARTYPE_SELECTOR_BIT, GETINFO_GRAYSCALE_CLEARTYPE_RESULT_BIT},
			// always enabled in smooth mode
			{GETINFO_SUBPIXEL_HINTING_SELECTOR_BIT, GETINFO_SUBPIXEL_HINTING_RESULT_BIT},
			{GETINFO_SUBPIXEL_POSITIONED_SELECTOR_BIT, GETINFO_SUBPIXEL_POSITIONED_RESULT_BIT},
		}) {
		engine_getinfo_test(t, &engine, c.selector, c.result)
	}
	// vertical lcd
	engine.graphics.target = Target_Smooth {
		mode                    = .Vertical_Lcd,
		preserve_linear_metrics = true,
		symmetric_rendering     = false,
	}
	engine_getinfo_test(t, &engine, GETINFO_VERTICAL_LCD_SELECTOR_BIT, GETINFO_VERTICAL_LCD_RESULT_BIT)
	// symmetical smoothing is disabled
	engine_getinfo_test(t, &engine, GETINFO_SYMMETRICAL_SMOOTHING_SELECTOR_BIT, 0)
	// grayscale cleartype is disabled for subpixel rendering
	engine_getinfo_test(t, &engine, GETINFO_GRAYSCALE_CLEARTYPE_SELECTOR_BIT, 0)
	// reset to default to disable preserve linear metrics
	engine.graphics.target = target_default()
	// now symmetrical smoothing is enabled
	engine_getinfo_test(
		t,
		&engine,
		GETINFO_SYMMETRICAL_SMOOTHING_SELECTOR_BIT,
		GETINFO_SYMMETRICAL_SMOOTHING_RESULT_BIT,
	)
}

@(test)
port__outline__glyf__hint__engine__misc__tests__getvariation :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// no variations should trigger unknown opcode
	expect_err(t, engine_op_getvariation(&engine), read_fonts.Hint_Error_Kind_Unhandled_Opcode(.GETVARIATION))
	// set the axis count to a non-zero value to enable variations
	engine.axis_count = 2
	// and creates some coords
	coords := [?]font_types.F2_Dot14 {
		font_types.f2_dot14_from_f32(-1.0),
		font_types.f2_dot14_from_f32(0.5),
		font_types.f2_dot14_from_f32(1.0),
	}
	coords_bits: [3]i32
	for coord, i in coords {
		coords_bits[i] = i32(i16(coord))
	}
	// too few, pad with zeros
	engine.coords = coords[0:1]
	expect_ok(t, engine_op_getvariation(&engine))
	testing.expect_value(t, engine.value_stack.len, 2)
	expect_values(t, value_stack_values(&engine.value_stack), {coords_bits[0], 0})
	value_stack_clear(&engine.value_stack)
	// too many, truncate
	engine.coords = coords[0:3]
	expect_ok(t, engine_op_getvariation(&engine))
	testing.expect_value(t, engine.value_stack.len, 2)
	expect_values(t, value_stack_values(&engine.value_stack), coords_bits[0:2])
	value_stack_clear(&engine.value_stack)
	// just right
	engine.coords = coords[0:2]
	expect_ok(t, engine_op_getvariation(&engine))
	testing.expect_value(t, engine.value_stack.len, 2)
	expect_values(t, value_stack_values(&engine.value_stack), coords_bits[0:2])
}

@(test)
port__outline__glyf__hint__engine__misc__tests__getdata :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	// no variations should trigger unknown opcode
	expect_err(t, engine_op_getdata(&engine), read_fonts.Hint_Error_Kind_Unhandled_Opcode(.GETDATA))
	// set the axis count to a non-zero value to enable variations
	engine.axis_count = 1
	expect_ok(t, engine_op_getdata(&engine))
	// :shrug:
	expect_pop(t, &engine, 17)
}

@(private = "file")
engine_getinfo_test :: proc(t: ^testing.T, self: ^Engine, selector: i32, expected: i32, loc := #caller_location) {
	push_all(t, self, {selector}, loc)
	expect_ok(t, engine_op_getinfo(self), loc)
	expect_pop(t, self, expected, loc)
}

// Rounding

// A glyph program that has opted out of backward compatibility measures
// and moves along the x axis lands between pixels, so ROUND leaves the
// value alone.
@(test)
port__outline__glyf__hint__engine__round__tests__round_is_suppressed_for_native_cleartype :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	expect_ok(t, engine_op_rtg(&engine))
	program_state_reset(&engine.program, .Glyph)
	engine.graphics.backward_compatibility = false
	engine.cleartype = CLEAR_TYPE_STATE_DEFAULT
	engine.cleartype.mode = .Enhanced
	for value in ([?]i32{32, 50, -32}) {
		push_all(t, &engine, {value})
		expect_ok(t, engine_op_round(&engine))
		expect_pop(t, &engine, value)
	}
	// The same program still rounds while backward compatibility is on.
	engine.graphics.backward_compatibility = true
	push_all(t, &engine, {32})
	expect_ok(t, engine_op_round(&engine))
	expect_pop(t, &engine, 64)
	// And a font that needs hinting to produce correct contours keeps the
	// classic behavior.
	engine.graphics.backward_compatibility = false
	engine.cleartype.is_hint_reliant = true
	push_all(t, &engine, {32})
	expect_ok(t, engine_op_round(&engine))
	expect_pop(t, &engine, 64)
}

@(test)
port__outline__glyf__hint__engine__round__tests__round :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	Case :: struct {
		mode:   Round_Mode,
		// The value and what it rounds to.
		values: [5][2]i32,
	}
	cases := [?]Case {
		{.Grid, {{0, 0}, {32, 64}, {-32, -64}, {64, 64}, {50, 64}}},
		{.Half_Grid, {{0, 32}, {32, 32}, {-32, -32}, {64, 96}, {50, 32}}},
		{.Double_Grid, {{0, 0}, {32, 32}, {-32, -32}, {64, 64}, {50, 64}}},
		{.Down_To_Grid, {{0, 0}, {32, 0}, {-32, 0}, {64, 64}, {50, 0}}},
		{.Up_To_Grid, {{0, 0}, {32, 64}, {-32, -64}, {64, 64}, {50, 64}}},
		{.Off, {{0, 0}, {32, 32}, {-32, -32}, {64, 64}, {50, 50}}},
	}
	for c in cases {
		#partial switch c.mode {
		case .Grid:
			expect_ok(t, engine_op_rtg(&engine))
		case .Half_Grid:
			expect_ok(t, engine_op_rthg(&engine))
		case .Double_Grid:
			expect_ok(t, engine_op_rtdg(&engine))
		case .Down_To_Grid:
			expect_ok(t, engine_op_rdtg(&engine))
		case .Up_To_Grid:
			expect_ok(t, engine_op_rutg(&engine))
		case .Off:
			expect_ok(t, engine_op_roff(&engine))
		case:
			testing.fail(t)
		}
		for value in c.values {
			push_all(t, &engine, {value[0]})
			expect_ok(t, engine_op_round(&engine))
			expect_pop(t, &engine, value[1])
		}
	}
}

// The stack

@(test)
port__outline__glyf__hint__engine__stack__tests__stack_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	byte_args := read_fonts.mock_inline_operands_from_bytes({2, 4, 6, 8})
	defer read_fonts.mock_inline_operands_destroy(&byte_args)
	word_args := read_fonts.mock_inline_operands_from_words({-2000, 4000, -6000, 8000})
	defer read_fonts.mock_inline_operands_destroy(&word_args)
	initial_stack := []i32{2, 4, 6, 8, -2000, 4000, -6000, 8000}
	// Push instructions
	expect_ok(t, engine_op_push(&engine, read_fonts.mock_inline_operands_operands(&byte_args)))
	expect_ok(t, engine_op_push(&engine, read_fonts.mock_inline_operands_operands(&word_args)))
	expect_values(t, value_stack_values(&engine.value_stack), initial_stack)
	// DEPTH[]
	expect_ok(t, engine_op_depth(&engine))
	expect_pop(t, &engine, i32(len(initial_stack)))
	// POP[]
	expect_ok(t, engine_op_pop(&engine))
	expect_ok(t, engine_op_pop(&engine))
	expect_values(t, value_stack_values(&engine.value_stack), initial_stack[:len(initial_stack) - 2])
	// SWAP[]
	expect_ok(t, engine_op_swap(&engine))
	expect_values(t, value_stack_values(&engine.value_stack)[4:], {4000, -2000})
	// ROLL[]
	expect_ok(t, engine_op_roll(&engine))
	expect_values(t, value_stack_values(&engine.value_stack)[3:], {4000, -2000, 8})
	// CINDEX[]
	push_all(t, &engine, {4})
	expect_ok(t, engine_op_cindex(&engine))
	expect_peek(t, &engine, 6)
	// MINDEX[]
	push_all(t, &engine, {3})
	expect_ok(t, engine_op_mindex(&engine))
	expect_peek(t, &engine, -2000)
}

// The storage area

@(test)
port__outline__glyf__hint__engine__storage__tests__write_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	for i in i32(0) ..< 8 {
		push_all(t, &engine, {i, i * 2})
		expect_ok(t, engine_op_ws(&engine))
	}
	for i in i32(0) ..< 8 {
		push_all(t, &engine, {i})
		expect_ok(t, engine_op_rs(&engine))
		expect_pop(t, &engine, i * 2)
	}
}

@(test)
port__outline__glyf__hint__engine__storage__tests__pedantry :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := MOCK_ENGINE
	engine := mock_engine_engine(&mock)
	oob_index := i32(1000)
	oob_error := read_fonts.Hint_Error_Kind_Invalid_Storage_Index(oob_index)
	// Disable pedantic mode: OOB writes are ignored, OOB reads
	// push 0
	engine.graphics.is_pedantic = false
	push_all(t, &engine, {oob_index, 0})
	expect_ok(t, engine_op_ws(&engine))
	push_all(t, &engine, {oob_index})
	expect_ok(t, engine_op_rs(&engine))
	// Enable pedantic mode: OOB reads/writes error
	engine.graphics.is_pedantic = true
	push_all(t, &engine, {oob_index, 0})
	expect_err(t, engine_op_ws(&engine), oob_error)
	push_all(t, &engine, {oob_index})
	expect_err(t, engine_op_rs(&engine), oob_error)
}

// The work budget

// What the work budget allows a font's programs and a glyph's, as FreeType
// does: 300 + 22 per CVT entry, and at least 50 of ten per point and at least
// 50 of one per ten CVT entries.
@(test)
port__outline__glyf__hint__engine__the_budget_follows_the_font_and_the_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, work_budget_make(0, nil).loop_limit, 300)
	testing.expect_value(t, work_budget_make(7, nil).loop_limit, 454)
	testing.expect_value(t, work_budget_make(0, 0).loop_limit, 100)
	testing.expect_value(t, work_budget_make(509, 4).loop_limit, 100)
	testing.expect_value(t, work_budget_make(510, 6).loop_limit, 111)
	testing.expect_value(t, work_budget_make(1230, 40).loop_limit, 523)
}
