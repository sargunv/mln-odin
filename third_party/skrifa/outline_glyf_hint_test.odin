#+test
#+private file
package mln_third_party_skrifa

import "base:intrinsics"
import "core:fmt"
import "core:math"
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

expect_err :: proc(t: ^testing.T, err, expected: read_fonts.Hint_Error_Kind, loc := #caller_location) {
	testing.expect_value(t, err, expected, loc = loc)
}

// The call stack

@(test)
port__outline__glyf__hint__call_stack__tests__stack_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack: Call_Stack
	for i in 0 ..< MAX_DEPTH {
		expect_ok(t, call_stack_push(&stack, record_with_key(i)))
	}
	expect_err(t, call_stack_push(&stack, Call_Record{}), read_fonts.Hint_Error_Kind_Call_Stack_Overflow{})
}

@(test)
port__outline__glyf__hint__call_stack__tests__stack_underflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack: Call_Stack
	_, err := call_stack_pop(&stack)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Call_Stack_Underflow{})
}

@(test)
port__outline__glyf__hint__call_stack__tests__stack_push_pop :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack: Call_Stack
	for i in 0 ..< MAX_DEPTH {
		expect_ok(t, call_stack_push(&stack, record_with_key(i)))
	}
	#reverse for _, i in stack.records {
		record, err := call_stack_pop(&stack)
		expect_ok(t, err)
		testing.expect_value(t, record.definition.key, i32(i))
	}
}

record_with_key :: proc(key: int) -> Call_Record {
	return Call_Record {
		caller_program = .Glyph,
		return_pc = 0,
		current_count = 1,
		definition = definition_make(.Font, {0, 0}, i32(key)),
	}
}

// Overlay slices

@(test)
port__outline__glyf__hint__cow_slice__tests__size_mismatch_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	data_mut := [?]i32{0, 0}
	_, err := overlay_slice_make({1, 2, 3}, data_mut[:])
	testing.expect_value(t, err, Maybe(Overlay_Slice_Size_Mismatch_Error)(Overlay_Slice_Size_Mismatch_Error{3, 2}))
}

@(test)
port__outline__glyf__hint__cow_slice__tests__copy_on_write :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [16]i32
	for &value, i in data {
		value = i32(i)
	}
	data_mut: [16]i32
	slice_, err := overlay_slice_make(data[:], data_mut[:])
	testing.expect(t, err == nil)
	// Not mutable yet
	testing.expect(t, !slice_.use_writable)
	for i in 0 ..< len(data) {
		value, ok := overlay_slice_get(&slice_, i)
		testing.expect(t, ok)
		testing.expect_value(t, value, i32(i))
	}
	// Modify all values
	for i in 0 ..< len(data) {
		value, ok := overlay_slice_get(&slice_, i)
		testing.expect(t, ok)
		testing.expect(t, overlay_slice_set(&slice_, i, value * 2))
	}
	// Now we're mutable
	testing.expect(t, slice_.use_writable)
	for i in 0 ..< len(data) {
		value, ok := overlay_slice_get(&slice_, i)
		testing.expect(t, ok)
		testing.expect_value(t, value, i32(i) * 2)
	}
}

@(test)
port__outline__glyf__hint__cow_slice__tests__out_of_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	data_mut := [?]i32{1, 2}
	slice_ := overlay_slice_make_writable(data_mut[:])
	value, ok := overlay_slice_get(&slice_, 0)
	testing.expect(t, ok && value == 1)
	value, ok = overlay_slice_get(&slice_, 1)
	testing.expect(t, ok && value == 2)
	_, ok = overlay_slice_get(&slice_, 2)
	testing.expect(t, !ok)
}

// The text of the interpreter's errors.
@(test)
port__outline__glyf__hint__cow_slice__size_mismatch_error_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	overlay_slice_size_mismatch_error_format(&b, {3, 2})
	testing.expect_value(
		t,
		strings.to_string(b),
		"size mismatch for immutable and mutable buffers: data.len() = 3, data_mut.len() = 2",
	)
}

// The CVT and the storage area name their own index in the error, and a
// negative index is out of bounds.
@(test)
port__outline__glyf__hint__cvt__out_of_bounds_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	cvt_data := [?]i32{1, 2}
	cvt := Cvt(overlay_slice_make_writable(cvt_data[:]))
	testing.expect_value(t, cvt_len(&cvt), 2)
	expect_ok(t, cvt_set(&cvt, 1, font_types.F26_Dot6(7)))
	value, err := cvt_get(&cvt, 1)
	expect_ok(t, err)
	testing.expect_value(t, value, font_types.F26_Dot6(7))
	_, err = cvt_get(&cvt, 2)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Invalid_Cvt_Index(2))
	expect_err(t, cvt_set(&cvt, -1, 0), read_fonts.Hint_Error_Kind_Invalid_Cvt_Index(-1))

	data := [?]i32{3, 4}
	copied: [2]i32
	cow, cow_err := overlay_slice_make(data[:], copied[:])
	testing.expect(t, cow_err == nil)
	storage := Storage(cow)
	expect_err(t, storage_set(&storage, 2, 0), read_fonts.Hint_Error_Kind_Invalid_Storage_Index(2))
	// A write out of bounds still makes the copy.
	testing.expect_value(t, copied, data)
	expect_ok(t, storage_set(&storage, 0, 9))
	stored: i32
	stored, err = storage_get(&storage, 0)
	expect_ok(t, err)
	testing.expect_value(t, stored, 9)
	testing.expect_value(t, data[0], 3)
	_, err = storage_get(&storage, -1)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Invalid_Storage_Index(-1))
}

// Definitions

@(test)
port__outline__glyf__hint__definition__tests__too_many_and_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [32]Definition
	map_ := Definition_Map(Definition_Map_Writable(buf[:]))
	for i in i32(0) ..< 32 {
		_, err := definition_map_allocate(&map_, i)
		expect_ok(t, err)
	}
	_, err := definition_map_allocate(&map_, 33)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Too_Many_Definitions{})
	_, err = definition_map_get(&map_, 33)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Invalid_Definition(33))
}

// Test dense allocation where all keys map directly to indices. This is
// the case for function definitions in well behaved fonts.
@(test)
port__outline__glyf__hint__definition__tests__allocate_dense :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [32]Definition
	map_ := Definition_Map(Definition_Map_Writable(buf[:]))
	for i in i32(0) ..< 32 {
		_, err := definition_map_allocate(&map_, i)
		expect_ok(t, err)
	}
	for def, i in definition_map_as_slice(&map_) {
		key := i32(i)
		_, err := definition_map_get(&map_, key)
		expect_ok(t, err)
		testing.expect_value(t, def.key, key)
	}
}

// Test sparse allocation where keys never map to indices. This is
// generally the case for instruction definitions and would apply
// to fonts with function definition numbers that all fall outside
// the range 0..max_function_defs.
@(test)
port__outline__glyf__hint__definition__tests__allocate_sparse :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [3]Definition
	map_ := Definition_Map(Definition_Map_Writable(buf[:]))
	keys := [?]i32{42, 88, 107}
	for key in keys {
		_, err := definition_map_allocate(&map_, key)
		expect_ok(t, err)
	}
	for key in keys {
		def, err := definition_map_get(&map_, key)
		expect_ok(t, err)
		if def != nil {
			testing.expect_value(t, def.key, key)
		}
	}
}

// Test mixed allocation where some keys map to indices and others are
// subject to fallback allocation. This would be the case for fonts
// with function definition numbers where some fall inside the range
// 0..max_function_defs but others don't.
@(test)
port__outline__glyf__hint__definition__tests__allocate_mixed :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [10]Definition
	map_ := Definition_Map(Definition_Map_Writable(buf[:]))
	keys := [?]i32 {
		0,
		1,
		2,
		3, // Directly mapped to indices
		123456,
		-42,
		-5555, // Fallback allocated
		5, // Also directly mapped
		7, // Would be direct but blocked by prior fallback
	}
	for key in keys {
		_, err := definition_map_allocate(&map_, key)
		expect_ok(t, err)
	}
	// Check backing store directly to ensure the expected allocation
	// pattern.
	expected := [?]i32{0, 1, 2, 3, 0, 5, 7, -5555, -42, 123456}
	mapped_keys: [10]i32
	defs := definition_map_as_slice(&map_)
	testing.expect_value(t, len(defs), len(mapped_keys))
	for def, i in defs {
		mapped_keys[i] = def.key
	}
	testing.expect_value(t, mapped_keys, expected)
	// Check that all keys are mapped
	for key in keys {
		def, err := definition_map_get(&map_, key)
		expect_ok(t, err)
		if def != nil {
			testing.expect_value(t, def.key, key)
		}
	}
}

// Returns the underlying definition slice.
definition_map_as_slice :: proc(self: ^Definition_Map) -> []Definition {
	defs: []Definition
	switch map_ in self {
	case Definition_Map_Shared:
		defs = ([]Definition)(map_)
	case Definition_Map_Writable:
		defs = ([]Definition)(map_)
	}
	return defs
}

// A glyph program's map reads its definitions and refuses new ones.
@(test)
port__outline__glyf__hint__definition__ref_map_is_read_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [2]Definition
	buf[1] = definition_make(.Control_Value, {3, 9}, 1)
	map_ := Definition_Map(Definition_Map_Shared(buf[:]))
	_, err := definition_map_allocate(&map_, 0)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Definition_In_Glyph_Program{})
	definition_map_reset(&map_)
	def, get_err := definition_map_get(&map_, 1)
	expect_ok(t, get_err)
	testing.expect(t, def == &buf[1])
	testing.expect_value(t, definition_program(buf[1]), read_fonts.Program.Control_Value)
	range := definition_code_range(buf[1])
	testing.expect(t, range.start == 3 && range.end == 9)
	testing.expect(t, definition_is_active(buf[1]) && !definition_is_active(buf[0]))
}

// Dropout control

// The mapping FreeType applies in ttgload.c when it converts the graphics
// state into outline flags.
@(test)
port__outline__glyf__hint__dropout__tests__scan_state_mapping :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		scan_type: i32,
		expected:  read_fonts.Dropout_Control,
	}
	cases := [?]Case {
		{0, .Simple_With_Stubs},
		{1, .Simple},
		{4, .Smart_With_Stubs},
		{5, .Smart},
		{2, .Ignore},
		{7, .Ignore},
	}
	for c in cases {
		got := from_scan_state(true, c.scan_type)
		testing.expectf(t, got == c.expected, "scan type %d: %v, expected %v", c.scan_type, got, c.expected)
		// Nothing is restored unless the glyph asked for it.
		testing.expect_value(t, from_scan_state(false, c.scan_type), read_fonts.Dropout_Control.Ignore)
	}
}

// Fixed point math

// Tolerance value for floating point sanity checks.
// Tests with large sets of values show this is the best we can
// expect from the fixed point implementations.
FLOAT_TOLERANCE :: f32(1e-4)

@(test)
port__outline__glyf__hint__math__tests__mul_div_no_round :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		a, b, c:         i32,
		expected_result: i32,
	}
	cases := [?]Case {
		// computed with FT_MulDiv_NoRound():
		// {a, b, c, result} where result = a * b / c
		{-326, -11474, 9942, 376},
		{-6781, 13948, 11973, -7899},
		{3517, 15622, 8075, 6804},
		{-6127, 15026, 2276, -40450},
		{11257, 14828, 2542, 65664},
		{-12797, -16280, -9086, -22929},
		{-7994, -3340, 9583, 2786},
		{-16101, -13780, -1427, -155481},
		{10304, -16331, 15480, -10870},
		{-15879, 11912, -4650, 40677},
		{-5015, 6382, -15977, 2003},
		{2080, -11930, -15457, 1605},
		{-11071, 13350, 16138, -9158},
		{16084, -13564, -770, 283329},
		{14304, -10377, -21, 7068219},
		{-14056, -8853, -5488, -22674},
		{-10319, 14797, 8554, -17850},
		{-7820, 6826, 10555, -5057},
		{7257, 15928, 8159, 14167},
		{14929, 11579, -13204, -13091},
		{2808, 12070, -14697, -2306},
		{-13818, 8544, -1649, 71595},
		{3265, 7325, -1373, -17418},
		{14832, 10586, -6440, -24380},
		{4123, 8274, -2022, -16871},
		{4645, -4149, -7242, 2661},
		{-3891, 8366, 5771, -5640},
		{-15447, -3428, -9335, -5672},
		{13670, -14311, -11122, 17589},
		{12590, -6592, 13159, -6306},
		{-8369, -10193, 5051, 16888},
		{-9539, 5167, 2595, -18993},
	}
	for c in cases {
		result := mul_div_no_round(c.a, c.b, c.c)
		testing.expect_value(t, result, c.expected_result)
		fa := font_types.fixed_to_f32(font_types.Fixed(c.a))
		fb := font_types.fixed_to_f32(font_types.Fixed(c.b))
		fc := font_types.fixed_to_f32(font_types.Fixed(c.c))
		fresult := fa * fb / fc
		fexpected_result := font_types.fixed_to_f32(font_types.Fixed(c.expected_result))
		testing.expect(t, abs(fresult - fexpected_result) < FLOAT_TOLERANCE)
	}
}

@(test)
port__outline__glyf__hint__math__tests__mul14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		a, b:            i32,
		expected_result: i32,
	}
	cases := [?]Case {
		// computed with TT_MulFix14():
		// {a, b, result} where result = a * b
		{6236, -10078, -3836},
		{-6803, -5405, 2244},
		{-10006, -12852, 7849},
		{-15434, -4102, 3864},
		{-8681, 9269, -4911},
		{9449, -9130, -5265},
		{12643, 2161, 1668},
		{-6115, 9284, -3465},
		{316, 3390, 65},
		{15077, -12901, -11872},
		{-12182, 11613, -8635},
		{-7213, 8246, -3630},
		{13482, 8096, 6662},
		{5690, 15016, 5215},
		{-5991, 12613, -4612},
		{13112, -8404, -6726},
		{13524, 6786, 5601},
		{7156, 3291, 1437},
		{-2978, 353, -64},
		{-1755, 14626, -1567},
		{14402, 7886, 6932},
		{7124, 15730, 6840},
		{-12679, 14830, -11476},
		{-9374, -12999, 7437},
		{12301, -4685, -3517},
		{5324, 2066, 671},
		{6783, -4946, -2048},
		{12078, -968, -714},
		{-10137, 14116, -8734},
		{-13946, 11585, -9861},
		{-678, -2205, 91},
		{-2629, -3319, 533},
	}
	for c in cases {
		result := mul14(c.a, c.b)
		testing.expect_value(t, result, c.expected_result)
		fa := font_types.f2_dot14_to_f32(font_types.F2_Dot14(i16(c.a)))
		fb := font_types.f2_dot14_to_f32(font_types.F2_Dot14(i16(c.b)))
		fresult := fa * fb
		fexpected_result := font_types.f2_dot14_to_f32(font_types.F2_Dot14(i16(c.expected_result)))
		testing.expect(t, abs(fresult - fexpected_result) < FLOAT_TOLERANCE)
	}
}

@(test)
port__outline__glyf__hint__math__tests__normalize14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		x, y:                   i32,
		expected_x, expected_y: i32,
	}
	cases := [?]Case {
		// computed with FT_Vector_NormLen():
		// {input vector, expected normalized vector}
		{-13660, 11807, -12395, 10713},
		{-10763, 9293, -12401, 10707},
		{-3673, 673, -16115, 2952},
		{15886, -2964, 16106, -3005},
		{15442, -2871, 16108, -2994},
		{-6308, 5744, -12114, 11031},
		{9410, -10415, 10983, -12156},
		{-10620, -14856, -9528, -13328},
		{-9372, 12029, -10069, 12924},
		{-1272, -1261, -11635, -11534},
		{-7076, -5517, -12920, -10074},
		{-10297, 179, -16381, 284},
		{9256, -13235, 9389, -13426},
		{5315, -12449, 6433, -15068},
		{8064, 15213, 7673, 14476},
		{-8665, 41, -16383, 77},
		{-3455, -4720, -9677, -13220},
		{13449, -5152, 15299, -5861},
		{-15605, 8230, -14492, 7643},
		{4716, -13690, 5336, -15490},
		{12904, -11422, 12268, -10859},
		{2825, -6396, 6619, -14987},
		{4654, 15245, 4783, 15670},
		{-14769, 15133, -11443, 11725},
		{-8090, -9057, -10914, -12219},
		{-472, 1953, -3848, 15925},
		{-12563, 1040, -16328, 1351},
		{-7938, 15587, -7435, 14599},
		{-9701, 5356, -14343, 7919},
		{-642, -14484, -725, -16367},
		{12963, -9690, 13123, -9809},
		{7067, 5361, 13053, 9902},
		{0x4000, 0, 0x4000, 0},
		{0, 0x4000, 0, 0x4000},
		{-0x4000, 0, -0x4000, 0},
		{0, -0x4000, 0, -0x4000},
	}
	for c in cases {
		n := normalize14(c.x, c.y)
		testing.expect_value(t, n, font_types.Point(i32){c.expected_x, c.expected_y})
		// Ensure the length of the vector is nearly 1.0
		fx := font_types.f2_dot14_to_f32(font_types.F2_Dot14(i16(n.x)))
		fy := font_types.f2_dot14_to_f32(font_types.F2_Dot14(i16(n.y)))
		flen := math.sqrt(fx * fx + fy * fy)
		testing.expect(t, abs(flen - 1.0) <= FLOAT_TOLERANCE)
	}
}

@(test)
port__outline__glyf__hint__math__tests__wrapping_rounding_extremes :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Note: wrapping behavior is ugly but matches FreeType and no
	// real font should produce values that trigger this.
	testing.expect_value(t, round(max(i32)), min(i32))
	testing.expect_value(t, ceil(max(i32)), min(i32))
	testing.expect_value(t, round_pad(max(i32), 32), min(i32))
}

@(test)
port__outline__glyf__hint__math__tests__mul_div_no_round_handles_min_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, mul_div_no_round(min(i32), 1, 1), min(i32))
	testing.expect_value(t, mul_div_no_round(min(i32), -1, 1), min(i32))
}

// Programs

// Test accounting of program, bytecode and program counter through
// enter/leave cycles.
@(test)
port__outline__glyf__hint__program__tests__accounting :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_code := []u8{0}
	cv_code := []u8{1}
	glyph_code := []u8{2}
	state := program_state_make(font_code, cv_code, glyph_code, .Glyph)
	// We start at glyph code
	expect_active_state(t, &state, .Glyph, glyph_code, 0)
	font_def := definition_make(.Font, {10, 20}, 0)
	cv_def := definition_make(.Control_Value, {33, 111}, 1)
	// Now move to CV code
	expect_ok(t, program_state_enter(&state, cv_def, 1))
	expect_active_state(t, &state, .Control_Value, cv_code, 33)
	// Bump the program counter to test capture of return_pc
	state.decoder.pc += 20
	// And to font code
	expect_ok(t, program_state_enter(&state, font_def, 1))
	expect_active_state(t, &state, .Font, font_code, 10)
	// Back to CV code
	expect_ok(t, program_state_leave(&state))
	expect_active_state(t, &state, .Control_Value, cv_code, 53)
	// And to the original glyph code
	expect_ok(t, program_state_leave(&state))
	expect_active_state(t, &state, .Glyph, glyph_code, 0)
}

// Ensure calls with a count of `n` require `n` leaves before returning
// to previous frame. Also ensure program counter is reset to start of
// definition at each leave.
@(test)
port__outline__glyf__hint__program__tests__loop_call :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_code := []u8{0}
	cv_code := []u8{1}
	glyph_code := []u8{2}
	state := program_state_make(font_code, cv_code, glyph_code, .Glyph)
	font_def := definition_make(.Font, {10, 20}, 0)
	// "Execute" font definition 3 times
	expect_ok(t, program_state_enter(&state, font_def, 3))
	for _ in 0 ..< 3 {
		expect_active_state(t, &state, .Font, font_code, 10)
		// Modify program counter to ensure we reset on leave
		state.decoder.pc += 22
		expect_ok(t, program_state_leave(&state))
	}
	// Should be back to glyph code
	expect_active_state(t, &state, .Glyph, glyph_code, 0)
}

// Resetting for another program starts it over with no calls.
@(test)
port__outline__glyf__hint__program__reset_clears_calls :: proc(t: ^testing.T) {
	testkit.begin(t)
	cv_code := []u8{1}
	state := program_state_make({0}, cv_code, {2}, .Glyph)
	expect_ok(t, program_state_enter(&state, definition_make(.Font, {10, 20}, 0), 1))
	program_state_reset(&state, .Control_Value)
	expect_active_state(t, &state, .Control_Value, cv_code, 0)
	expect_err(t, program_state_leave(&state), read_fonts.Hint_Error_Kind_Call_Stack_Underflow{})
}

// Expects the program that runs, its bytecode and the program counter.
expect_active_state :: proc(
	t: ^testing.T,
	state: ^Program_State,
	program: read_fonts.Program,
	bytecode: []u8,
	pc: int,
	loc := #caller_location,
) {
	testing.expect_value(t, state.current, program, loc = loc)
	testing.expect(t, slice.equal(state.decoder.bytecode, bytecode), loc = loc)
	testing.expect_value(t, state.decoder.pc, pc, loc = loc)
}

// Projection

Project_Case :: struct {
	v1, v2:   font_types.Point(i32),
	expected: i32,
}

@(test)
port__outline__glyf__hint__projection__tests__project_one_axis :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := graphics_state_default()
	state.proj_vector = normalize14(1, 0)
	graphics_state_update_projection_state(&state)
	testing.expect_value(t, state.proj_axis, Coord_Axis.X)
	testing.expect_value(t, state.proj_vector, font_types.Point(i32){0x4000, 0})
	project_cases(
		t,
		&state,
		{{{0, 0}, {0, 0}, 0}, {{100, 100}, {0, 0}, 100}, {{42, 100}, {100, 0}, -58}, {{0, 0}, {100, 100}, -100}},
	)
}

@(test)
port__outline__glyf__hint__projection__tests__project_both_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := graphics_state_default()
	state.proj_vector = normalize14(0x4000, 0x4000)
	graphics_state_update_projection_state(&state)
	testing.expect_value(t, state.proj_axis, Coord_Axis.Both)
	project_cases(
		t,
		&state,
		{{{0, 0}, {0, 0}, 0}, {{100, 100}, {0, 0}, 141}, {{42, 100}, {100, 0}, 30}, {{0, 0}, {100, 100}, -141}},
	)
}

// Expects each case's projection.
project_cases :: proc(t: ^testing.T, state: ^Graphics_State, cases: []Project_Case) {
	for c in cases {
		v1 := f26dot6_point(c.v1)
		v2 := f26dot6_point(c.v2)
		result := i32(graphics_state_project(state, v1, v2))
		testing.expectf(t, result == c.expected, "project(%v, %v) = %d (expected %d)", v1, v2, result, c.expected)
	}
}

f26dot6_point :: proc(p: font_types.Point(i32)) -> font_types.Point(font_types.F26_Dot6) {
	return {font_types.F26_Dot6(p.x), font_types.F26_Dot6(p.y)}
}

// Rounding

@(test)
port__outline__glyf__hint__round__tests__round_to_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	round_cases(t, .Grid, {{0, 0}, {32, 64}, {-32, -64}, {64, 64}, {50, 64}})
}

@(test)
port__outline__glyf__hint__round__tests__round_to_half_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	round_cases(t, .Half_Grid, {{0, 32}, {32, 32}, {-32, -32}, {64, 96}, {50, 32}})
}

@(test)
port__outline__glyf__hint__round__tests__round_to_double_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	round_cases(t, .Double_Grid, {{0, 0}, {32, 32}, {-32, -32}, {64, 64}, {50, 64}})
}

@(test)
port__outline__glyf__hint__round__tests__round_down_to_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	round_cases(t, .Down_To_Grid, {{0, 0}, {32, 0}, {-32, 0}, {64, 64}, {50, 0}})
}

@(test)
port__outline__glyf__hint__round__tests__round_up_to_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	round_cases(t, .Up_To_Grid, {{0, 0}, {32, 64}, {-32, -64}, {64, 64}, {50, 64}})
}

@(test)
port__outline__glyf__hint__round__tests__round_off :: proc(t: ^testing.T) {
	testkit.begin(t)
	round_cases(t, .Off, {{0, 0}, {32, 32}, {-32, -32}, {64, 64}, {50, 50}})
}

@(test)
port__outline__glyf__hint__round__tests__negative_min_value_does_not_panic_with_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := font_types.F26_Dot6(min(i32))
	for mode in ([?]Round_Mode{.Grid, .Half_Grid, .Double_Grid, .Down_To_Grid, .Up_To_Grid, .Off}) {
		state := ROUND_STATE_DEFAULT
		state.mode = mode
		_ = round_state_round(state, value)
	}
}

@(test)
port__outline__glyf__hint__round__tests__super_round_does_not_panic_with_extreme_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := Round_State {
		mode      = .Super,
		threshold = max(i32),
		phase     = min(i32),
		period    = min(i32),
	}
	_ = round_state_round(state, font_types.F26_Dot6(max(i32)))
	_ = round_state_round(state, font_types.F26_Dot6(min(i32)))
}

@(test)
port__outline__glyf__hint__round__tests__super45_round_does_not_panic_with_extreme_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := Round_State {
		mode      = .Super45,
		threshold = max(i32),
		phase     = min(i32),
		period    = -1,
	}
	_ = round_state_round(state, font_types.F26_Dot6(max(i32)))
	_ = round_state_round(state, font_types.F26_Dot6(min(i32)))
}

Round_Case :: struct {
	value, expected: i32,
}

round_cases :: proc(t: ^testing.T, mode: Round_Mode, cases: []Round_Case) {
	for c in cases {
		value := font_types.F26_Dot6(c.value)
		expected := font_types.F26_Dot6(c.expected)
		state := ROUND_STATE_DEFAULT
		state.mode = mode
		result := round_state_round(state, value)
		testing.expectf(
			t,
			result == expected,
			"mismatch in rounding: %v(%d) = %d (expected %d)",
			mode,
			value,
			result,
			expected,
		)
	}
}

// The value stack

// A full, pedantic stack over `values`.
make_stack :: proc(values: []i32) -> Value_Stack {
	return Value_Stack{values = values, len = len(values), is_pedantic = true}
}

// An empty stack over `values`.
make_empty_stack :: proc(values: []i32) -> Value_Stack {
	return Value_Stack{values = values, len = 0, is_pedantic = true}
}

value_stack_is_empty :: proc(self: ^Value_Stack) -> bool {
	return self.len == 0
}

expect_peek :: proc(t: ^testing.T, stack: ^Value_Stack, expected: i32, loc := #caller_location) {
	value, ok := value_stack_peek(stack)
	testing.expect(t, ok, loc = loc)
	testing.expect_value(t, value, expected, loc = loc)
}

expect_values :: proc(t: ^testing.T, stack: ^Value_Stack, expected: []i32, loc := #caller_location) {
	values := value_stack_values(stack)
	testing.expectf(t, slice.equal(values, expected), "%v, expected %v", values, expected, loc = loc)
}

@(test)
port__outline__glyf__hint__value_stack__tests__push :: proc(t: ^testing.T) {
	testkit.begin(t)
	values: [4]i32
	stack := make_empty_stack(values[:])
	for i in i32(0) ..< 4 {
		expect_ok(t, value_stack_push(&stack, i))
		expect_peek(t, &stack, i)
	}
	expect_err(t, value_stack_push(&stack, 0), read_fonts.Hint_Error_Kind_Value_Stack_Overflow{})
}

@(test)
port__outline__glyf__hint__value_stack__tests__push_args :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [32]i32
	stack := make_empty_stack(buf[:])
	values := [?]i16{-5, 2, 2845, 92, -26, 42, min(i16), max(i16)}
	mock_args := read_fonts.mock_inline_operands_from_words(values[:])
	defer read_fonts.mock_inline_operands_destroy(&mock_args)
	expect_ok(t, value_stack_push_inline_operands(&stack, read_fonts.mock_inline_operands_operands(&mock_args)))
	popped := make([dynamic]i32)
	defer delete(popped)
	for !value_stack_is_empty(&stack) {
		value, err := value_stack_pop(&stack)
		expect_ok(t, err)
		append(&popped, value)
	}
	testing.expect_value(t, len(popped), len(values))
	#reverse for value, i in values {
		testing.expect_value(t, popped[len(values) - 1 - i], i32(value))
	}
}

@(test)
port__outline__glyf__hint__value_stack__tests__pop :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{0, 1, 2, 3}
	stack := make_stack(values[:])
	#reverse for _, i in values {
		value, err := value_stack_pop(&stack)
		expect_ok(t, err)
		testing.expect_value(t, value, i32(i))
	}
	_, err := value_stack_pop(&stack)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Value_Stack_Underflow{})
}

@(test)
port__outline__glyf__hint__value_stack__tests__dup :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{1, 2, 3, 0}
	stack := make_stack(values[:])
	// pop extra element so we have room for dup
	_, err := value_stack_pop(&stack)
	expect_ok(t, err)
	expect_ok(t, value_stack_dup(&stack))
	expect_values(t, &stack, {1, 2, 3, 3})
}

@(test)
port__outline__glyf__hint__value_stack__tests__swap :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{1, 2, 3}
	stack := make_stack(values[:])
	expect_ok(t, value_stack_swap(&stack))
	expect_values(t, &stack, {1, 3, 2})
}

@(test)
port__outline__glyf__hint__value_stack__tests__copy_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{4, 10, 2, 1, 3}
	stack := make_stack(values[:])
	expect_ok(t, value_stack_copy_index(&stack))
	expect_values(t, &stack, {4, 10, 2, 1, 10})
}

@(test)
port__outline__glyf__hint__value_stack__tests__move_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{4, 10, 2, 1, 3}
	stack := make_stack(values[:])
	expect_ok(t, value_stack_move_index(&stack))
	expect_values(t, &stack, {4, 2, 1, 10})
}

@(test)
port__outline__glyf__hint__value_stack__tests__roll :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{1, 2, 3}
	stack := make_stack(values[:])
	expect_ok(t, value_stack_roll(&stack))
	expect_values(t, &stack, {2, 3, 1})
}

@(test)
port__outline__glyf__hint__value_stack__tests__unnop :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{42}
	stack := make_stack(values[:])
	neg :: proc(a: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
		return -a, nil
	}
	expect_ok(t, value_stack_apply_unary(&stack, neg))
	expect_peek(t, &stack, -42)
	not_ :: proc(a: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
		return ~a, nil
	}
	expect_ok(t, value_stack_apply_unary(&stack, not_))
	expect_peek(t, &stack, ~i32(-42))
}

@(test)
port__outline__glyf__hint__value_stack__tests__binop :: proc(t: ^testing.T) {
	testkit.begin(t)
	values: [32]i32
	stack := make_empty_stack(values[:])
	for value in i32(1) ..= 5 {
		expect_ok(t, value_stack_push(&stack, value))
	}
	expect_ok(t, value_stack_apply_binary(&stack, proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return a + b, nil
		}))
	expect_peek(t, &stack, 9)
	expect_ok(t, value_stack_apply_binary(&stack, proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return a * b, nil
		}))
	expect_peek(t, &stack, 27)
	expect_ok(t, value_stack_apply_binary(&stack, sub_op))
	expect_peek(t, &stack, -25)
	expect_ok(t, value_stack_apply_binary(&stack, proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return a / b, nil
		}))
	expect_peek(t, &stack, 0)
}

// An operation that subtracts.
sub_op :: proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
	return a - b, nil
}

// An operation gets its data, and its error replaces the
// push.
@(test)
port__outline__glyf__hint__value_stack__operations_capture_and_fail :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{3, 5}
	stack := make_stack(values[:])
	limit := i32(4)
	limited :: proc(a: i32, limit: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
		if a > limit {
			return 0, read_fonts.Hint_Error_Kind_Invalid_Stack_Value(a)
		}
		return limit, nil
	}
	expect_err(t, value_stack_apply_unary(&stack, limited, limit), read_fonts.Hint_Error_Kind_Invalid_Stack_Value(5))
	testing.expect_value(t, stack.len, 1)
	expect_ok(t, value_stack_apply_unary(&stack, limited, limit))
	expect_values(t, &stack, {4})
}

// Subtract with overflow when stack size is 1 and element index is 0
// https://oss-fuzz.com/testcase-detail/5765856825507840
@(test)
port__outline__glyf__hint__value_stack__tests__move_index_avoid_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{0}
	stack := make_stack(values[:])
	// Don't panic
	_ = value_stack_move_index(&stack)
}

@(test)
port__outline__glyf__hint__value_stack__tests__pop_count_checked :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i32{-1, 128, -1, 128}
	stack := make_stack(values[:])
	stack.is_pedantic = true
	count, err := value_stack_pop_count_checked(&stack)
	expect_ok(t, err)
	testing.expect_value(t, count, 128)
	// In pedantic mode, return an error for negative values
	_, err = value_stack_pop_count_checked(&stack)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Invalid_Stack_Value(-1))
	stack.is_pedantic = false
	count, err = value_stack_pop_count_checked(&stack)
	expect_ok(t, err)
	testing.expect_value(t, count, 128)
	// In non-pedantic mode, return 0 instead of error
	count, err = value_stack_pop_count_checked(&stack)
	expect_ok(t, err)
	testing.expect_value(t, count, 0)
}

// Zones

@(test)
port__outline__glyf__hint__zone__tests__flip_on_curve_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	on_curve := read_fonts.Point_Flags{.On_Curve}
	off_curve := read_fonts.Point_Flags{}
	flags := [?]read_fonts.Point_Flags{on_curve, off_curve, off_curve, on_curve}
	zone := Zone {
		flags = flags[:],
	}
	for i in 0 ..< 4 {
		expect_ok(t, zone_flip_on_curve(&zone, i))
	}
	testing.expect_value(t, flags, [4]read_fonts.Point_Flags{off_curve, on_curve, on_curve, off_curve})
}

@(test)
port__outline__glyf__hint__zone__tests__set_on_curve_regions :: proc(t: ^testing.T) {
	testkit.begin(t)
	on_curve := read_fonts.Point_Flags{.On_Curve}
	off_curve := read_fonts.Point_Flags{}
	flags := [?]read_fonts.Point_Flags{on_curve, off_curve, off_curve, on_curve}
	zone := Zone {
		flags = flags[:],
	}
	expect_ok(t, zone_set_on_curve(&zone, 0, 2, true))
	expect_ok(t, zone_set_on_curve(&zone, 2, 4, false))
	testing.expect_value(t, flags, [4]read_fonts.Point_Flags{on_curve, on_curve, off_curve, off_curve})
}

// A range that is backwards, past the end or negative is out of bounds.
@(test)
port__outline__glyf__hint__zone__set_on_curve_rejects_bad_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	flags: [4]read_fonts.Point_Flags
	zone := Zone {
		flags = flags[:],
	}
	for range in ([?][2]int{{0, 5}, {3, 2}, {-1, 2}, {0, -1}}) {
		expect_err(
			t,
			zone_set_on_curve(&zone, range[0], range[1], true),
			read_fonts.Hint_Error_Kind_Invalid_Point_Range{range[0], range[1]},
		)
	}
	expect_ok(t, zone_set_on_curve(&zone, 4, 4, true))
	testing.expect_value(t, flags, [4]read_fonts.Point_Flags{})
}

@(test)
port__outline__glyf__hint__zone__tests__iup_shift :: proc(t: ^testing.T) {
	testkit.begin(t)
	untouched, touched := point_markers()
	// A single touched point shifts the whole contour
	original := f26dot6_points([3][2]i32{{0, 0}, {10, 10}, {20, 20}})
	points := f26dot6_points([3][2]i32{{-5, -20}, {10, 10}, {20, 20}})
	contours := [?]u16{3}
	flags := [?]read_fonts.Point_Flags{touched, untouched, untouched}
	zone := Zone {
		original = original[:],
		points   = points[:],
		contours = contours[:],
		flags    = flags[:],
	}
	expect_ok(t, zone_iup(&zone, .X))
	testing.expect_value(t, points, f26dot6_points([3][2]i32{{-5, -20}, {5, 10}, {15, 20}}))
	expect_ok(t, zone_iup(&zone, .Y))
	testing.expect_value(t, points, f26dot6_points([3][2]i32{{-5, -20}, {5, -10}, {15, 0}}))
}

@(test)
port__outline__glyf__hint__zone__tests__iup_interpolate :: proc(t: ^testing.T) {
	testkit.begin(t)
	untouched, touched := point_markers()
	// Two touched points interpolates the intermediate point(s)
	unscaled := [?]font_types.Point(i32){{0, 0}, {500, 500}, {1000, 1000}}
	original := f26dot6_points([3][2]i32{{0, 0}, {10, 10}, {20, 20}})
	points := f26dot6_points([3][2]i32{{-5, -20}, {10, 10}, {27, 56}})
	contours := [?]u16{3}
	flags := [?]read_fonts.Point_Flags{touched, untouched, touched}
	zone := Zone {
		unscaled = unscaled[:],
		original = original[:],
		points   = points[:],
		contours = contours[:],
		flags    = flags[:],
	}
	expect_ok(t, zone_iup(&zone, .X))
	testing.expect_value(t, points, f26dot6_points([3][2]i32{{-5, -20}, {11, 10}, {27, 56}}))
	expect_ok(t, zone_iup(&zone, .Y))
	testing.expect_value(t, points, f26dot6_points([3][2]i32{{-5, -20}, {11, 18}, {27, 56}}))
}

@(test)
port__outline__glyf__hint__zone__tests__iup_does_not_panic_with_empty_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	contours := [?]u16{0}
	zone := Zone {
		contours = contours[:],
	}
	_ = zone_iup(&zone, .X)
	_ = zone_iup(&zone, .Y)
}

@(test)
port__outline__glyf__hint__zone__tests__move_point_x :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 100, 0)
	point_ix := 0
	orig_x := glyph_point(t, &gs, point_ix).x
	dx := font_types.F26_Dot6(10)
	// backward compatibility is on by default and we don't move x coord
	expect_ok(t, graphics_state_move_point(&gs, .Glyph, 0, dx))
	testing.expect_value(t, glyph_point(t, &gs, point_ix).x, orig_x)
	// disable so we actually move
	gs.backward_compatibility = false
	expect_ok(t, graphics_state_move_point(&gs, .Glyph, 0, dx))
	new_x := glyph_point(t, &gs, point_ix).x
	testing.expect(t, orig_x != new_x)
	testing.expect_value(t, new_x, orig_x + dx)
}

@(test)
port__outline__glyf__hint__zone__tests__move_point_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 0, 100)
	point_ix := 0
	orig_y := glyph_point(t, &gs, point_ix).y
	dy := font_types.F26_Dot6(10)
	// movement in y is prevented post-iup when backward
	// compatibility is enabled
	gs.did_iup_x = true
	gs.did_iup_y = true
	expect_ok(t, graphics_state_move_point(&gs, .Glyph, 0, dy))
	testing.expect_value(t, glyph_point(t, &gs, point_ix).y, orig_y)
	// allow movement
	gs.did_iup_x = false
	gs.did_iup_y = false
	expect_ok(t, graphics_state_move_point(&gs, .Glyph, 0, dy))
	new_y := glyph_point(t, &gs, point_ix).y
	testing.expect(t, orig_y != new_y)
	testing.expect_value(t, new_y, orig_y + dy)
}

@(test)
port__outline__glyf__hint__zone__tests__move_point_x_and_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 100, 50)
	point_ix := 0
	orig_point := glyph_point(t, &gs, point_ix)
	dist := font_types.F26_Dot6(10)
	// prevent movement in x and y
	gs.did_iup_x = true
	gs.did_iup_y = true
	expect_ok(t, graphics_state_move_point(&gs, .Glyph, 0, dist))
	testing.expect_value(t, glyph_point(t, &gs, point_ix), orig_point)
	// allow movement
	gs.backward_compatibility = false
	gs.did_iup_x = false
	gs.did_iup_y = false
	expect_ok(t, graphics_state_move_point(&gs, .Glyph, 0, dist))
	testing.expect_value(t, glyph_point(t, &gs, point_ix), f26dot6_point({4, -16}))
}

// With a horizontal projection vector, a diagonal move is made in both
// directions despite backward compatibility.
@(test)
port__outline__glyf__hint__zone__tests__move_point_along_a_horizontal_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 100, 50)
	gs.proj_vector = normalize14(-100, 0)
	graphics_state_update_projection_state(&gs)
	testing.expect_value(t, gs.freedom_axis, Coord_Axis.Both)
	gs.did_iup_x = true
	gs.did_iup_y = true
	orig_point := glyph_point(t, &gs, 0)
	expect_ok(t, graphics_state_move_point(&gs, .Glyph, 0, font_types.F26_Dot6(10)))
	point := glyph_point(t, &gs, 0)
	testing.expect(t, point.x != orig_point.x)
	testing.expect(t, point.y != orig_point.y)
}

@(test)
port__outline__glyf__hint__zone__tests__move_original_x :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 100, 0)
	point_ix := 0
	orig_x := glyph_original(t, &gs, point_ix).x
	dx := font_types.F26_Dot6(10)
	expect_ok(t, graphics_state_move_original(&gs, .Glyph, 0, dx))
	new_x := glyph_original(t, &gs, point_ix).x
	testing.expect_value(t, new_x, orig_x + dx)
}

@(test)
port__outline__glyf__hint__zone__tests__move_original_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 0, 100)
	point_ix := 0
	orig_y := glyph_original(t, &gs, point_ix).y
	dy := font_types.F26_Dot6(10)
	expect_ok(t, graphics_state_move_original(&gs, .Glyph, 0, dy))
	new_y := glyph_original(t, &gs, point_ix).y
	testing.expect_value(t, new_y, orig_y + dy)
}

@(test)
port__outline__glyf__hint__zone__tests__move_original_x_and_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 100, 50)
	point_ix := 0
	dist := font_types.F26_Dot6(10)
	expect_ok(t, graphics_state_move_original(&gs, .Glyph, 0, dist))
	testing.expect_value(t, glyph_original(t, &gs, point_ix), f26dot6_point({9, 4}))
}

@(test)
port__outline__glyf__hint__zone__tests__move_zp2_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 100, 50)
	gs.zp2 = .Glyph
	point_ix := 0
	orig_point := glyph_point(t, &gs, point_ix)
	dx := font_types.F26_Dot6(10)
	dy := font_types.F26_Dot6(-10)
	// prevent movement in x and y
	gs.did_iup_x = true
	gs.did_iup_y = true
	expect_ok(t, graphics_state_move_zp2_point(&gs, point_ix, dx, dy, false))
	testing.expect_value(t, glyph_point(t, &gs, point_ix), orig_point)
	// allow movement
	gs.backward_compatibility = false
	gs.did_iup_x = false
	gs.did_iup_y = false
	expect_ok(t, graphics_state_move_zp2_point(&gs, point_ix, dx, dy, false))
	testing.expect_value(
		t,
		glyph_point(t, &gs, point_ix),
		font_types.point_add(orig_point, font_types.Point(font_types.F26_Dot6){dx, dy}),
	)
}

@(test)
port__outline__glyf__hint__zone__tests__point_displacement :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 100, 50)
	gs.zp0 = .Glyph
	gs.rp1 = 0
	displacement, err := graphics_state_point_displacement(&gs, 1)
	expect_ok(t, err)
	testing.expect_value(
		t,
		displacement,
		Point_Displacement {
			zone = .Glyph,
			point_ix = 0,
			dx = font_types.f26_dot6_from_f64(-0.1875),
			dy = font_types.f26_dot6_from_f64(-0.09375),
		},
	)
	gs.rp2 = 2
	displacement, err = graphics_state_point_displacement(&gs, 0)
	expect_ok(t, err)
	testing.expect_value(
		t,
		displacement,
		Point_Displacement {
			zone = .Glyph,
			point_ix = 2,
			dx = font_types.f26_dot6_from_f64(0.390625),
			dy = font_types.f26_dot6_from_f64(0.203125),
		},
	)
}

@(test)
port__outline__glyf__hint__zone__tests__in_bounds_rejects_index_equal_to_len :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 100, 50)
	len_ := len(gs.zones[.Glyph].points)
	testing.expect(t, !graphics_state_in_bounds(&gs, {{.Glyph, len_}}))
	testing.expect(t, graphics_state_in_bounds(&gs, {{.Glyph, max(len_ - 1, 0)}}))
	// A negative index is out of bounds, and one bad pair is enough.
	testing.expect(t, !graphics_state_in_bounds(&gs, {{.Glyph, 0}, {.Glyph, -1}}))
}

@(test)
port__outline__glyf__hint__zone__pointers_name_the_zones :: proc(t: ^testing.T) {
	testkit.begin(t)
	twilight, err := zone_pointer_try_from_i32(0)
	expect_ok(t, err)
	glyph: Zone_Pointer
	glyph, err = zone_pointer_try_from_i32(1)
	expect_ok(t, err)
	testing.expect(t, zone_pointer_is_twilight(twilight) && !zone_pointer_is_twilight(glyph))
	_, err = zone_pointer_try_from_i32(2)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Invalid_Zone_Index(2))
	_, err = zone_pointer_try_from_i32(-1)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Invalid_Zone_Index(-1))

	gs := graphics_state_default()
	gs.zp0, gs.zp1, gs.zp2 = .Twilight, .Glyph, .Twilight
	twilight_zone, glyph_zone := &gs.zones[.Twilight], &gs.zones[.Glyph]
	testing.expect(t, graphics_state_zp0(&gs) == twilight_zone && graphics_state_zp0(&gs) == twilight_zone)
	testing.expect(t, graphics_state_zp1(&gs) == glyph_zone && graphics_state_zp1(&gs) == glyph_zone)
	testing.expect(t, graphics_state_zp2(&gs) == twilight_zone && graphics_state_zp2(&gs) == twilight_zone)
}

// The errors of the zone's accessors, and the zero an unscaled point past
// the end reads as.
@(test)
port__outline__glyf__hint__zone__accessors_check_their_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock := mock_graphics_state_make()
	gs := mock_graphics_state_graphics_state(&mock, 100, 50)
	zone := graphics_state_zone(&gs, .Glyph)
	for index in ([?]int{3, -1}) {
		expected := read_fonts.Hint_Error_Kind_Invalid_Point_Index(index)
		_, err := zone_point(zone, index)
		expect_err(t, err, expected)
		_, err = zone_point(zone, index)
		expect_err(t, err, expected)
		_, err = zone_original(zone, index)
		expect_err(t, err, expected)
		_, err = zone_original(zone, index)
		expect_err(t, err, expected)
		_, err = zone_is_touched(zone, index, .X)
		expect_err(t, err, expected)
		expect_err(t, zone_touch(zone, index, .X), expected)
		expect_err(t, zone_untouch(zone, index, .X), expected)
		expect_err(t, zone_flip_on_curve(zone, index), expected)
		testing.expect_value(t, zone_unscaled(zone, index), font_types.Point(i32){})
	}
	_, err := zone_contour(zone, 1)
	expect_err(t, err, read_fonts.Hint_Error_Kind_Invalid_Contour_Index(1))

	expect_ok(t, zone_touch(zone, 1, .Both))
	expect_ok(t, zone_untouch(zone, 1, .Y))
	touched_x, touched_y: bool
	touched_x, err = zone_is_touched(zone, 1, .X)
	expect_ok(t, err)
	touched_y, err = zone_is_touched(zone, 1, .Y)
	expect_ok(t, err)
	testing.expect(t, touched_x && !touched_y)
}

Mock_Graphics_State :: struct {
	points:   [3]font_types.Point(font_types.F26_Dot6),
	original: [3]font_types.Point(font_types.F26_Dot6),
	contours: [1]u16,
	flags:    [3]read_fonts.Point_Flags,
}

mock_graphics_state_make :: proc() -> Mock_Graphics_State {
	return Mock_Graphics_State {
		points = f26dot6_points([3][2]i32{{-5, -20}, {10, 10}, {20, 20}}),
		original = f26dot6_points([3][2]i32{{0, 0}, {10, 10}, {20, -42}}),
		flags = {},
		contours = {3},
	}
}

// The state borrows `self`.
mock_graphics_state_graphics_state :: proc(self: ^Mock_Graphics_State, fv_x: i32, fv_y: i32) -> Graphics_State {
	glyph := Zone {
		original = self.original[:],
		points   = self.points[:],
		contours = self.contours[:],
		flags    = self.flags[:],
	}
	v := normalize14(fv_x, fv_y)
	gs := graphics_state_default()
	gs.zones = {
		.Twilight = {},
		.Glyph    = glyph,
	}
	gs.freedom_vector = v
	gs.proj_vector = v
	gs.zp0 = .Glyph
	graphics_state_update_projection_state(&gs)
	return gs
}

// A scaled point of the glyph zone, which must exist.
glyph_point :: proc(
	t: ^testing.T,
	gs: ^Graphics_State,
	index: int,
	loc := #caller_location,
) -> font_types.Point(font_types.F26_Dot6) {
	point, err := zone_point(&gs.zones[.Glyph], index)
	expect_ok(t, err, loc)
	return point^
}

// An original point of the glyph zone, which must exist.
glyph_original :: proc(
	t: ^testing.T,
	gs: ^Graphics_State,
	index: int,
	loc := #caller_location,
) -> font_types.Point(font_types.F26_Dot6) {
	point, err := zone_original(&gs.zones[.Glyph], index)
	expect_ok(t, err, loc)
	return point^
}

point_markers :: proc() -> (untouched, touched: read_fonts.Point_Flags) {
	touched |= read_fonts.POINT_FLAGS_TOUCHED
	return
}

f26dot6_points :: proc(points: [$N][2]i32) -> (result: [N]font_types.Point(font_types.F26_Dot6)) {
	for point, i in points {
		result[i] = f26dot6_point({point[0], point[1]})
	}
	return
}

// The graphics state

@(test)
port__outline__glyf__hint__graphics__resets_keep_what_they_say :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := [?]font_types.Point(font_types.F26_Dot6){{1, 2}}
	gs := graphics_state_default()
	gs.scale, gs.ppem, gs.target = 70000, 12, Target_Mono{}
	gs.delta_base = 5
	gs.zones[.Glyph].points = points[:]
	testing.expect_value(t, graphics_state_unscaled_to_pixels(&gs), 70000)
	gs.is_composite = true
	testing.expect_value(t, graphics_state_unscaled_to_pixels(&gs), 1 << 16)
	gs.rp0, gs.loop_counter, gs.zp0 = 4, 9, .Twilight
	gs.freedom_vector = {0, 0x4000}
	gs.backward_compatibility = false

	// The default vectors are on the x axis, and the derived axes follow.
	graphics_state_reset(&gs)
	testing.expect(t, gs.is_composite && gs.backward_compatibility)
	testing.expect(t, gs.rp0 == 0 && gs.loop_counter == 1 && gs.zp0 == .Glyph)
	testing.expect(t, gs.proj_axis == .X && gs.dual_proj_axis == .X && gs.freedom_axis == .X)
	testing.expect_value(t, len(gs.zones[.Glyph].points), 1)
	testing.expect_value(t, gs.delta_base, 5)

	graphics_state_reset_retained(&gs)
	testing.expect_value(t, gs.delta_base, 9)
	testing.expect(t, gs.scale == 70000 && gs.ppem == 12 && gs.target == Target_Mono{})
}

// Instances

@(test)
port__outline__glyf__hint__instance__tests__scaled_cvar_cvt :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_err := os.read_entire_file(testkit.package_file("testdata/fonts/cvar.ttf"), context.allocator)
	if !testing.expectf(t, read_err == nil, "cvar.ttf: %v", read_err) {
		return
	}
	defer delete(data)
	font, font_err := read_fonts.font_ref_make(data)
	testing.expect(t, font_err == nil)
	// The axis count is `gvar`'s.
	tables := hint_tables_of(&font)
	if gvar, err := read_fonts.table_provider_selected_gvar(&font); testing.expect(t, err == nil) {
		gvar := gvar
		tables.axis_count = read_fonts.selected_gvar_axis_count(&gvar)
	}
	instance := hint_instance_default()
	defer hint_instance_destroy(&instance)
	coords := [?]font_types.F2_Dot14{font_types.f2_dot14_from_f32(0.5), font_types.f2_dot14_from_f32(-0.5)}
	ppem := i32(16)
	// ppem * 64 / upem
	scale := i32(67109)
	err := hint_instance_reconfigure(
		&instance,
		&tables,
		scale,
		ppem,
		target_default(),
		coords[:],
		CLEAR_TYPE_STATE_DEFAULT,
	)
	testing.expectf(t, err == nil, "%v", err)
	expected := [?]i32 {
		778,
		10,
		731,
		0,
		731,
		10,
		549,
		10,
		0,
		0,
		0,
		-10,
		0,
		-10,
		-256,
		-10,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		95,
		137,
		99,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		60,
		0,
		81,
		0,
		0,
		0,
		0,
		0,
		51,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
		0,
	}
	testing.expectf(t, slice.equal(instance.cvt[:], expected[:]), "%v, expected %v", instance.cvt[:], expected)
}

@(test)
port__outline__glyf__hint__instance__prep_flag_disables_hinting :: proc(t: ^testing.T) {
	testkit.begin(t)
	instance := hint_instance_default()
	defer hint_instance_destroy(&instance)
	testing.expect(t, hint_instance_is_enabled(&instance) && !hint_instance_is_disabled_by_program(&instance))
	hint_instance_simulate_prep_flag_suppress_hinting(&instance)
	testing.expect(t, !hint_instance_is_enabled(&instance) && hint_instance_is_disabled_by_program(&instance))
}

// What the instance derives from the ClearType state, the target and the
// control value program's flags.
@(test)
port__outline__glyf__hint__instance__derives_modes_from_cleartype :: proc(t: ^testing.T) {
	testkit.begin(t)
	instance := hint_instance_default()
	defer hint_instance_destroy(&instance)
	no_fit := Raster_Policy {
		symmetric_smoothing = true,
		grid_fit            = false,
	}
	// The `gasp` policy disables hinting only for native ClearType with a
	// smooth target.
	instance.cleartype = clear_type_state_make(.Enhanced, false, no_fit)
	testing.expect(t, !hint_instance_is_enabled(&instance))
	testing.expect(t, !hint_instance_round_composite_x_offset(&instance))
	testing.expect(t, hint_instance_backward_compatibility(&instance))
	instance.graphics.instruct_control = 0x4
	testing.expect(t, !hint_instance_backward_compatibility(&instance))
	instance.graphics.target = Target_Mono{}
	testing.expect(t, hint_instance_is_enabled(&instance))
	testing.expect(t, hint_instance_round_composite_x_offset(&instance))
	testing.expect(t, !hint_instance_backward_compatibility(&instance))
	instance.graphics.target = Target_Smooth {
		preserve_linear_metrics = true,
	}
	testing.expect(t, hint_instance_backward_compatibility(&instance))
	instance.cleartype = clear_type_state_make(.Enhanced, true, no_fit)
	testing.expect(t, hint_instance_is_enabled(&instance))
	testing.expect(t, hint_instance_round_composite_x_offset(&instance))
	testing.expect(t, !hint_instance_backward_compatibility(&instance))
}

// The tables as `hint_tables` reads them.
// Borrowed: valid while the font's data is.
hint_tables_of :: proc(font: ^read_fonts.Font_Ref) -> (tables: Hint_Tables) {
	if fpgm, err := read_fonts.table_provider_fpgm(font); err == nil {
		tables.fpgm = fpgm
	}
	if prep, err := read_fonts.table_provider_prep(font); err == nil {
		tables.prep = prep
	}
	if cvt, err := read_fonts.table_provider_cvt(font); err == nil {
		tables.cvt = cvt
	}
	if cvar, err := read_fonts.table_provider_cvar(font); err == nil {
		tables.cvar = cvar
	}
	if maxp, err := read_fonts.table_provider_selected_maxp(font); err == nil {
		maxp := maxp
		tables.max_function_defs = read_fonts.selected_maxp_max_function_defs(&maxp) or_else 0
		tables.max_instruction_defs = read_fonts.selected_maxp_max_instruction_defs(&maxp) or_else 0
		tables.max_twilight_points = read_fonts.selected_maxp_max_twilight_points(&maxp) or_else 0
		tables.max_stack_elements = read_fonts.selected_maxp_max_stack_elements(&maxp) or_else 0
		tables.max_storage = read_fonts.selected_maxp_max_storage(&maxp) or_else 0
	}
	// Four more for the phantom points, thirty two more for buggy fonts.
	tables.max_twilight_points = intrinsics.saturating_add(tables.max_twilight_points, 4)
	tables.max_stack_elements = intrinsics.saturating_add(tables.max_stack_elements, 32)
	if fvar, err := read_fonts.table_provider_fvar(font); err == nil {
		fvar := fvar
		tables.axis_count = read_fonts.fvar_axis_count(&fvar)
	}
	return
}

// The golden tests

// The lines of a golden file, in temp memory.
golden_lines :: proc(t: ^testing.T, name: string) -> []string {
	path := testkit.package_file(fmt.tprintf("testdata/glyf-hint-02/%s", name))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return nil
	}
	text := strings.trim_suffix(string(data), "\n")
	return strings.split(text, "\n", context.temp_allocator)
}

// Replays every line `<op> <args> = <result>` of a golden file and reports
// the first lines that differ.
replay :: proc(t: ^testing.T, name: string, eval: proc(op: string, a: []string) -> string) {
	MAX_REPORTED :: 10
	lines := golden_lines(t, name)
	testing.expectf(t, len(lines) > 100, "%s has %d lines", name, len(lines))
	differ := 0
	for line, i in lines {
		eq := strings.index(line, " = ")
		if !testing.expectf(t, eq > 0, "%s:%d: no result", name, i + 1) {
			return
		}
		words := strings.split(line[:eq], " ", context.temp_allocator)
		got := eval(words[0], words[1:])
		if got != line[eq + 3:] {
			differ += 1
			if differ <= MAX_REPORTED {
				testing.expectf(t, false, "%s:%d: %s = %s, expected %s", name, i + 1, line[:eq], got, line[eq + 3:])
			}
		}
	}
	testing.expectf(t, differ == 0, "%s: %d of %d lines differ", name, differ, len(lines))
}

@(test)
port__outline__glyf__hint__math__math_matches_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "math.txt", eval_math)
}

@(test)
port__outline__glyf__hint__state_matches_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "state.txt", eval_state)
}

arg_int :: proc(s: string) -> int {
	value, ok := strconv.parse_int(s, 10)
	fmt.assertf(ok, "%q is not an integer", s)
	return value
}

arg_i32 :: proc(s: string) -> i32 {
	return i32(arg_int(s))
}

// The items of a list (`-` is empty), in temp memory.
arg_list :: proc(s: string) -> []string {
	if s == "-" {
		return nil
	}
	return strings.split(s, ";", context.temp_allocator)
}

arg_points :: proc(s: string) -> []font_types.Point(i32) {
	items := arg_list(s)
	points := make([]font_types.Point(i32), len(items), context.temp_allocator)
	for item, i in items {
		comma := strings.index_byte(item, ',')
		points[i] = {arg_i32(item[:comma]), arg_i32(item[comma + 1:])}
	}
	return points
}

arg_f26_points :: proc(s: string) -> []font_types.Point(font_types.F26_Dot6) {
	from := arg_points(s)
	points := make([]font_types.Point(font_types.F26_Dot6), len(from), context.temp_allocator)
	for p, i in from {
		points[i] = f26dot6_point(p)
	}
	return points
}

arg_flags :: proc(s: string) -> []read_fonts.Point_Flags {
	items := arg_list(s)
	flags := make([]read_fonts.Point_Flags, len(items), context.temp_allocator)
	for item, i in items {
		flags[i] = read_fonts.point_flags_from_bits(u8(arg_int(item)))
	}
	return flags
}

join_or_dash :: proc(items: []string) -> string {
	if len(items) == 0 {
		return "-"
	}
	return strings.join(items, ";", context.temp_allocator)
}

ints_text :: proc(values: []i32) -> string {
	items := make([]string, len(values), context.temp_allocator)
	for value, i in values {
		items[i] = fmt.tprintf("%d", value)
	}
	return join_or_dash(items)
}

points_text :: proc(points: []font_types.Point(font_types.F26_Dot6)) -> string {
	items := make([]string, len(points), context.temp_allocator)
	for p, i in points {
		items[i] = fmt.tprintf("%d,%d", i32(p.x), i32(p.y))
	}
	return join_or_dash(items)
}

flags_text :: proc(flags: []read_fonts.Point_Flags) -> string {
	items := make([]string, len(flags), context.temp_allocator)
	for flag, i in flags {
		items[i] = fmt.tprintf("%d", transmute(u8)flag)
	}
	return join_or_dash(items)
}

// The error's text with `_` for spaces, or `ok`.
error_text :: proc(err: read_fonts.Hint_Error_Kind, ok := "ok") -> string {
	if err == nil {
		return ok
	}
	b := strings.builder_make(context.temp_allocator)
	read_fonts.hint_error_kind_format(&b, err)
	text, _ := strings.replace_all(strings.to_string(b), " ", "_", context.temp_allocator)
	return text
}

eval_math :: proc(op: string, a: []string) -> string {
	n: [5]i32
	for arg, i in a {
		n[i] = arg_i32(arg)
	}
	switch op {
	case "floor":
		return fmt.tprintf("%d", floor(n[0]))
	case "round":
		return fmt.tprintf("%d", round(n[0]))
	case "ceil":
		return fmt.tprintf("%d", ceil(n[0]))
	case "round_pad":
		return fmt.tprintf("%d", round_pad(n[0], n[1]))
	case "mul":
		return fmt.tprintf("%d", mul(n[0], n[1]))
	case "div":
		return fmt.tprintf("%d", div(n[0], n[1]))
	case "mul14":
		return fmt.tprintf("%d", mul14(n[0], n[1]))
	case "mul_div":
		return fmt.tprintf("%d", mul_div(n[0], n[1], n[2]))
	case "mul_div_no_round":
		return fmt.tprintf("%d", mul_div_no_round(n[0], n[1], n[2]))
	case "normalize14":
		v := normalize14(n[0], n[1])
		return fmt.tprintf("%d,%d", v.x, v.y)
	case "round_state":
		state := Round_State {
			mode      = Round_Mode(n[0]),
			threshold = n[1],
			phase     = n[2],
			period    = n[3],
		}
		rounded := round_state_round(state, font_types.F26_Dot6(n[4]))
		return fmt.tprintf("%d", i32(rounded))
	}
	return "unknown op"
}

eval_state :: proc(op: string, a: []string) -> string {
	switch op {
	case "project":
		return eval_project(a)
	case "iup":
		return eval_iup(a)
	case "move_point", "move_original", "move_zp2_point", "point_displacement":
		return eval_move(op, a)
	case "stack":
		return eval_stack(a)
	case "definitions":
		return eval_definitions(a)
	}
	return "unknown op"
}

eval_project :: proc(a: []string) -> string {
	vectors := arg_points(a[0])
	v := arg_points(a[1])
	gs := graphics_state_default()
	gs.proj_vector, gs.dual_proj_vector, gs.freedom_vector = vectors[0], vectors[1], vectors[2]
	graphics_state_update_projection_state(&gs)
	v1, v2 := f26dot6_point(v[0]), f26dot6_point(v[1])
	return fmt.tprintf(
		"%d %d %d %d %d %d %d",
		gs.fdotp,
		int(gs.proj_axis),
		int(gs.dual_proj_axis),
		int(gs.freedom_axis),
		i32(graphics_state_project(&gs, v1, v2)),
		i32(graphics_state_dual_project(&gs, v1, v2)),
		graphics_state_dual_project_unscaled(&gs, v[0], v[1]),
	)
}

eval_iup :: proc(a: []string) -> string {
	ends := arg_list(a[5])
	contours := make([]u16, len(ends), context.temp_allocator)
	for end, i in ends {
		contours[i] = u16(arg_int(end))
	}
	zone := Zone {
		unscaled = arg_points(a[1]),
		original = arg_f26_points(a[2]),
		points   = arg_f26_points(a[3]),
		flags    = arg_flags(a[4]),
		contours = contours,
	}
	err := zone_iup(&zone, Coord_Axis(arg_int(a[0])))
	return fmt.tprintf("%s %s", error_text(err), points_text(zone.points))
}

eval_move :: proc(op: string, a: []string) -> string {
	vectors := arg_points(a[0])
	bits_ := arg_int(a[1])
	ix := arg_int(a[2])
	d := arg_f26_points(a[3])[0]
	gs := graphics_state_default()
	gs.zones[.Glyph] = Zone {
		unscaled = nil,
		original = arg_f26_points(a[7]),
		points   = arg_f26_points(a[6]),
		flags    = arg_flags(a[8]),
		contours = nil,
	}
	gs.proj_vector, gs.freedom_vector = vectors[0], vectors[1]
	gs.backward_compatibility = bits_ & 1 != 0
	gs.did_iup_x = bits_ & 2 != 0
	gs.did_iup_y = bits_ & 4 != 0
	gs.rp1, gs.rp2 = ix, ix
	graphics_state_update_projection_state(&gs)
	err: read_fonts.Hint_Error_Kind
	prefix := ""
	switch op {
	case "move_point":
		err = graphics_state_move_point(&gs, .Glyph, ix, d.x)
	case "move_original":
		err = graphics_state_move_original(&gs, .Glyph, ix, d.x)
	case "move_zp2_point":
		err = graphics_state_move_zp2_point(&gs, ix, d.x, d.y, a[4] == "1")
	case:
		displacement: Point_Displacement
		displacement, err = graphics_state_point_displacement(&gs, u8(arg_int(a[5])))
		if err == nil {
			prefix = fmt.tprintf("%d,%d ", i32(displacement.dx), i32(displacement.dy))
		}
	}
	zone := gs.zones[.Glyph]
	return fmt.tprintf(
		"%s%s %s %s %s",
		prefix,
		error_text(err),
		points_text(zone.points),
		points_text(zone.original),
		flags_text(zone.flags),
	)
}

eval_stack :: proc(a: []string) -> string {
	values := make([]i32, arg_int(a[1]), context.temp_allocator)
	stack := Value_Stack {
		values      = values,
		is_pedantic = a[0] == "1",
	}
	ops := arg_list(a[2])
	results := make([]string, len(ops), context.temp_allocator)
	for op, i in ops {
		result := &results[i]
		switch op {
		case "pop":
			value, err := value_stack_pop(&stack)
			result^ = error_text(err, fmt.tprintf("%d", value))
		case "pop_usize":
			value, err := value_stack_pop_usize(&stack)
			result^ = error_text(err, fmt.tprintf("%d", value))
		case "pop_count":
			value, err := value_stack_pop_count_checked(&stack)
			result^ = error_text(err, fmt.tprintf("%d", value))
		case "dup":
			result^ = error_text(value_stack_dup(&stack))
		case "swap":
			result^ = error_text(value_stack_swap(&stack))
		case "copy_index":
			result^ = error_text(value_stack_copy_index(&stack))
		case "move_index":
			result^ = error_text(value_stack_move_index(&stack))
		case "roll":
			result^ = error_text(value_stack_roll(&stack))
		case "clear":
			value_stack_clear(&stack)
			result^ = "ok"
		case "sub":
			result^ = error_text(value_stack_apply_binary(&stack, sub_op))
		case:
			result^ = error_text(value_stack_push(&stack, arg_i32(strings.trim_prefix(op, "push:"))))
		}
	}
	return fmt.tprintf("%s %s", join_or_dash(results), ints_text(value_stack_values(&stack)))
}

eval_definitions :: proc(a: []string) -> string {
	defs := make([]Definition, arg_int(a[0]), context.temp_allocator)
	map_ := Definition_Map(Definition_Map_Writable(defs))
	// The index of the entry, or the error.
	entry_text :: proc(defs: []Definition, def: ^Definition, err: read_fonts.Hint_Error_Kind) -> string {
		index := -1
		for &d, i in defs {
			if &d == def {
				index = i
			}
		}
		return error_text(err, fmt.tprintf("%d", index))
	}
	ops := arg_list(a[1])
	results := make([]string, len(ops), context.temp_allocator)
	for op, i in ops {
		colon := strings.index_byte(op, ':')
		if colon < 0 {
			definition_map_reset(&map_)
			results[i] = "ok"
			continue
		}
		key := arg_i32(op[colon + 1:])
		if op[:colon] == "allocate" {
			def, err := definition_map_allocate(&map_, key)
			results[i] = entry_text(defs, def, err)
		} else {
			def, err := definition_map_get(&map_, key)
			results[i] = entry_text(defs, def, err)
		}
	}
	return join_or_dash(results)
}

// A font of instance.txt: its name there, the directory and path it is read
// from (no directory: testdata), and the bytes to damage.
Instance_Font :: struct {
	name:         string,
	crate, path:  string,
	start, count: int,
	byte:         u8,
}

ENGINE :: "crates/core/engine"

instance_fonts := [?]Instance_Font {
	{name = "fraction.ttf", crate = ENGINE, path = "tests/fixtures/fraction.ttf"},
	{name = "unpositioned-marks.ttf", crate = ENGINE, path = "tests/fixtures/unpositioned-marks.ttf"},
	{name = "khmer.ttf", crate = ENGINE, path = "tests/fixtures/khmer.ttf"},
	{name = "myanmar.ttf", crate = "tools/render-test", path = "testdata/assets/glyphs/Noto Sans Regular/myanmar.ttf"},
	{
		name = "tinos_subset.ttf",
		crate = "third_party/read_fonts",
		path = "testdata/model-font-01/fonts/tinos_subset.ttf",
	},
	{name = "cvar.ttf", path = "testdata/fonts/cvar.ttf"},
	// fpgm starts at 1796: MIRP with an empty stack.
	{
		name = "fill-fpgm-fraction.ttf",
		crate = ENGINE,
		path = "tests/fixtures/fraction.ttf",
		start = 1796,
		count = 16,
		byte = 0xff,
	},
	// prep starts at 4204: CALL with an empty stack.
	{
		name = "fill-prep-mac-roman.ttf",
		crate = ENGINE,
		path = "tests/fixtures/mac-roman.ttf",
		start = 4204,
		count = 8,
		byte = 0x2b,
	},
}

// One instance per font, reconfigured for each of its `font` lines, dumps as
// the oracle's does.
@(test)
port__outline__glyf__hint__instance__instances_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	RECORD_LINES :: 9
	lines := golden_lines(t, "instance.txt")
	testing.expect(t, len(lines) > 0 && len(lines) % RECORD_LINES == 0)
	seen := 0
	for entry in instance_fonts {
		path := testkit.crate_file(entry.crate, entry.path) if entry.crate != "" else testkit.package_file(entry.path)
		data, err := os.read_entire_file(path, context.temp_allocator)
		if !testing.expectf(t, err == nil, "%s: %v", path, err) {
			continue
		}
		slice.fill(data[entry.start:][:entry.count], entry.byte)
		font, font_err := read_fonts.font_ref_make(data)
		testing.expectf(t, font_err == nil, "%s: %v", entry.name, font_err)
		tables := hint_tables_of(&font)
		instance := hint_instance_default()
		defer hint_instance_destroy(&instance)
		for at := 0; at + RECORD_LINES <= len(lines); at += RECORD_LINES {
			words := strings.split(lines[at], " ", context.temp_allocator)
			if words[0] != "font" || words[1] != entry.name {
				continue
			}
			seen += 1
			got := instance_text(&instance, &font, &tables, words[2:])
			for expected, i in lines[at + 1:][:RECORD_LINES - 1] {
				testing.expectf(
					t,
					got[i] == expected,
					"instance.txt:%d: %s: %s, expected %s",
					at + i + 2,
					lines[at],
					got[i],
					expected,
				)
			}
		}
	}
	testing.expect_value(t, seen, len(lines) / RECORD_LINES)
}

// Reconfigures `instance` as `args` (location, scale, ppem, target, mode, hint
// reliance) says and returns the record's lines, in temp memory.
instance_text :: proc(
	instance: ^Hint_Instance,
	font: ^read_fonts.Font_Ref,
	tables: ^Hint_Tables,
	args: []string,
) -> [8]string {
	location := arg_list(args[0])
	coords := make([]font_types.F2_Dot14, len(location), context.temp_allocator)
	for coord, i in location {
		coords[i] = font_types.F2_Dot14(i16(arg_int(coord)))
	}
	ppem := arg_i32(args[2])
	target: Target
	switch args[3] {
	case "mono":
		target = Target_Mono{}
	case "normal":
		target = target_from_smooth_mode(.Normal)
	case "lcd":
		target = target_from_smooth_mode(.Lcd)
	case "linear":
		target = Target_Smooth {
			mode                    = .Normal,
			symmetric_rendering     = false,
			preserve_linear_metrics = true,
		}
	}
	policy := raster_policy_resolve(font, u16(ppem))
	cleartype := clear_type_state_make(Clear_Type(arg_int(args[4])), args[5] == "1", policy)
	err := hint_instance_reconfigure(instance, tables, arg_i32(args[1]), ppem, target, coords, cleartype)
	result := "ok"
	if error, ok := err.?; ok {
		b := strings.builder_make(context.temp_allocator)
		read_fonts.hint_error_format(&b, error)
		result = strings.to_string(b)
	}
	g := &instance.graphics
	return {
		fmt.tprintf("result %s", result),
		definitions_text("functions", instance.functions[:]),
		definitions_text("instructions", instance.instructions[:]),
		fmt.tprintf("cvt %s", ints_text(instance.cvt[:])),
		fmt.tprintf("storage %s", ints_text(instance.storage[:])),
		fmt.tprintf(
			"twilight %s %s %s",
			points_text(instance.twilight_scaled[:]),
			points_text(instance.twilight_original_scaled[:]),
			flags_text(instance.twilight_flags[:]),
		),
		fmt.tprintf(
			"graphics %d %d %d %d %d %d %d %d %d %d %d %d %d %d",
			int(g.auto_flip),
			i32(g.control_value_cutin),
			g.delta_base,
			g.delta_shift,
			g.instruct_control,
			i32(g.min_distance),
			int(g.scan_control),
			g.scan_type,
			i32(g.single_width_cutin),
			i32(g.single_width),
			g.scale,
			g.ppem,
			int(g.is_rotated),
			int(g.is_stretched),
		),
		fmt.tprintf(
			"derived %d %d %s %d %d %d %d",
			int(hint_instance_is_enabled(instance)),
			int(hint_instance_is_disabled_by_program(instance)),
			read_fonts.dropout_control_debug_names[hint_instance_dropout_control(instance)],
			int(hint_instance_round_composite_x_offset(instance)),
			int(hint_instance_backward_compatibility(instance)),
			instance.axis_count,
			instance.max_stack,
		),
	}
}

// How many definitions there are, how many are active, and the FNV-1a 64 of
// each one's code range, program and activity.
definitions_text :: proc(name: string, defs: []Definition) -> string {
	active := 0
	h := u64(0xcbf29ce484222325)
	for def in defs {
		if definition_is_active(def) {
			active += 1
		}
		range := definition_code_range(def)
		for value in ([?]int{range.start, range.end, int(definition_program(def)), int(definition_is_active(def))}) {
			for shift in 0 ..< uint(8) {
				h = (h ~ u64(u8(value >> (8 * shift)))) * 0x100000001b3
			}
		}
	}
	return fmt.tprintf("%s %d %d %016x", name, len(defs), active, h)
}

// An instance set up again forgets the instructions the last font defined, and
// has room for as many as the new one states.
@(test)
port__outline__glyf__hint__instance__a_new_configuration_forgets_the_definitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	instance := hint_instance_default()
	defer hint_instance_destroy(&instance)
	reconfigure :: proc(instance: ^Hint_Instance, fpgm, prep: []u8, instructions: u16) -> string {
		tables := Hint_Tables {
			fpgm                 = fpgm,
			prep                 = prep,
			max_instruction_defs = instructions,
			max_stack_elements   = 8,
		}
		error := hint_instance_reconfigure(
			instance,
			&tables,
			0x9000,
			12,
			target_default(),
			nil,
			CLEAR_TYPE_STATE_DEFAULT,
		)
		b := strings.builder_make(context.temp_allocator)
		if e, ok := error.?; ok {
			read_fonts.hint_error_kind_format(&b, e.kind)
		}
		return strings.to_string(b)
	}
	// PUSHB[0] 0x28 IDEF ENDF, then INS28 in the control value program.
	defines := [?]u8{0xB0, 0x28, 0x89, 0x2D}
	uses := [?]u8{0x28}
	testing.expect_value(t, reconfigure(&instance, defines[:], uses[:], 1), "")
	testing.expect_value(t, reconfigure(&instance, nil, uses[:], 1), "unhandled instruction opcode INS_$28")
	testing.expect_value(t, reconfigure(&instance, defines[:], uses[:], 1), "")
	testing.expect_value(
		t,
		reconfigure(&instance, defines[:], uses[:], 0),
		"too many function or instruction definitions",
	)
}
