#+test
package mln_third_party_read_fonts

// The sinks and helpers of the first section are shared with ps_type1_test.odin
// and ps_cff_font_test.odin, so they are private to the package and the rest to
// the file. The golden tests compare with testdata/charstring-01
// (testdata/charstring-01/README.md). `example` is the `cff2::example` of the
// font-test-data crate.

import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

@(private = "file")
Fixed :: font_types.Fixed

// ---- helpers shared with other test files ----

// A command a `Capture_Command_Sink` records.
@(private)
Command :: union #no_nil {
	Command_Move_To,
	Command_Line_To,
	Command_Curve_To,
}
@(private)
Command_Move_To :: struct {
	x: font_types.Fixed,
	y: font_types.Fixed,
}
@(private)
Command_Line_To :: struct {
	x: font_types.Fixed,
	y: font_types.Fixed,
}
@(private)
Command_Curve_To :: struct {
	cx0: font_types.Fixed,
	cy0: font_types.Fixed,
	cx1: font_types.Fixed,
	cy1: font_types.Fixed,
	x:   font_types.Fixed,
	y:   font_types.Fixed,
}

// Records the path commands it receives. Destroy with
// `capture_command_sink_destroy`.
@(private)
Capture_Command_Sink :: struct {
	command_sink: Command_Sink,
	commands:     [dynamic]Command,
}

// A sink that has recorded nothing.
@(private)
capture_command_sink_default :: proc(allocator := context.allocator) -> Capture_Command_Sink {
	return Capture_Command_Sink {
		command_sink = {vtable = &capture_command_sink_vtable},
		commands = make([dynamic]Command, allocator),
	}
}

@(private)
capture_command_sink_destroy :: proc(self: ^Capture_Command_Sink) {
	delete(self.commands)
	self^ = {}
}

@(private = "file", rodata)
capture_command_sink_vtable := Command_Sink_VTable {
	move_to = proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
		self := container_of(sink, Capture_Command_Sink, "command_sink")
		append(&self.commands, Command_Move_To{x, y})
	},
	line_to = proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
		self := container_of(sink, Capture_Command_Sink, "command_sink")
		append(&self.commands, Command_Line_To{x, y})
	},
	curve_to = proc(sink: ^Command_Sink, cx0, cy0, cx1, cy1, x, y: font_types.Fixed) {
		self := container_of(sink, Capture_Command_Sink, "command_sink")
		append(&self.commands, Command_Curve_To{cx0, cy0, cx1, cy1, x, y})
	},
	close = proc(sink: ^Command_Sink) {
		self := container_of(sink, Capture_Command_Sink, "command_sink")
		// For testing purposes, replace the close command
		// with a line to the most recent move or (0, 0)
		// if none exists
		last_move := [2]font_types.Fixed{font_types.FIXED_ZERO, font_types.FIXED_ZERO}
		#reverse for command in self.commands {
			if m, ok := command.(Command_Move_To); ok {
				last_move = {m.x, m.y}
				break
			}
		}
		append(&self.commands, Command_Line_To{last_move[0], last_move[1]})
	},
}

// The recorded commands as SVG path data. Returns memory from `allocator`.
@(private)
capture_command_sink_to_svg :: proc(self: ^Capture_Command_Sink, allocator := context.allocator) -> string {
	buf := strings.builder_make(allocator)
	for cmd in self.commands {
		if strings.builder_len(buf) != 0 {
			strings.write_byte(&buf, ' ')
		}
		switch c in cmd {
		case Command_Move_To:
			strings.write_byte(&buf, 'M')
			write_display_f32(&buf, font_types.fixed_to_f32(c.x))
			strings.write_byte(&buf, ',')
			write_display_f32(&buf, font_types.fixed_to_f32(c.y))
		case Command_Line_To:
			strings.write_byte(&buf, 'L')
			write_display_f32(&buf, font_types.fixed_to_f32(c.x))
			strings.write_byte(&buf, ',')
			write_display_f32(&buf, font_types.fixed_to_f32(c.y))
		case Command_Curve_To:
			strings.write_byte(&buf, 'C')
			write_display_f32(&buf, font_types.fixed_to_f32(c.cx0))
			strings.write_byte(&buf, ',')
			write_display_f32(&buf, font_types.fixed_to_f32(c.cy0))
			strings.write_byte(&buf, ' ')
			write_display_f32(&buf, font_types.fixed_to_f32(c.cx1))
			strings.write_byte(&buf, ',')
			write_display_f32(&buf, font_types.fixed_to_f32(c.cy1))
			strings.write_byte(&buf, ' ')
			write_display_f32(&buf, font_types.fixed_to_f32(c.x))
			strings.write_byte(&buf, ',')
			write_display_f32(&buf, font_types.fixed_to_f32(c.y))
		}
	}
	return strings.to_string(buf)
}

// The shortest decimal that reads back as `x`, never in exponent form.
@(private = "file")
write_display_f32 :: proc(b: ^strings.Builder, x: f32) {
	if x != x {
		strings.write_string(b, "NaN")
		return
	}
	if x == math.inf_f32(1) {
		strings.write_string(b, "inf")
		return
	}
	if x == math.inf_f32(-1) {
		strings.write_string(b, "-inf")
		return
	}
	buf: [64]u8
	s := strconv.write_float(buf[:], f64(x), 'e', -1, 32, {})
	if s[0] == '-' {
		strings.write_byte(b, '-')
		s = s[1:]
	}
	e_at := strings.index_byte(s, 'e')
	mantissa, exp_text := s[:e_at], s[e_at + 1:]
	exp, _ := strconv.parse_int(exp_text)
	digits := make([dynamic]u8, context.temp_allocator)
	for i in 0 ..< len(mantissa) {
		if mantissa[i] != '.' {
			append(&digits, mantissa[i])
		}
	}
	n := len(digits)
	if exp >= n - 1 {
		strings.write_string(b, string(digits[:]))
		for _ in 0 ..< exp - (n - 1) {
			strings.write_byte(b, '0')
		}
	} else if exp >= 0 {
		strings.write_string(b, string(digits[:exp + 1]))
		strings.write_byte(b, '.')
		strings.write_string(b, string(digits[exp + 1:]))
	} else {
		strings.write_string(b, "0.")
		for _ in 0 ..< -exp - 1 {
			strings.write_byte(b, '0')
		}
		strings.write_string(b, string(digits[:]))
	}
}

// Counts the path commands it receives.
@(private)
Charstring_Command_Counter :: struct {
	command_sink: Command_Sink,
	count:        int,
}

// A counter at zero.
@(private)
charstring_command_counter_default :: proc() -> Charstring_Command_Counter {
	return Charstring_Command_Counter{command_sink = {vtable = &charstring_command_counter_vtable}}
}

@(private = "file", rodata)
charstring_command_counter_vtable := Command_Sink_VTable {
	move_to = proc(sink: ^Command_Sink, _x, _y: font_types.Fixed) {
		container_of(sink, Charstring_Command_Counter, "command_sink").count += 1
	},
	line_to = proc(sink: ^Command_Sink, _x, _y: font_types.Fixed) {
		container_of(sink, Charstring_Command_Counter, "command_sink").count += 1
	},
	curve_to = proc(sink: ^Command_Sink, _cx0, _cy0, _cx1, _cy1, _x, _y: font_types.Fixed) {
		container_of(sink, Charstring_Command_Counter, "command_sink").count += 1
	},
	close = proc(sink: ^Command_Sink) {
		container_of(sink, Charstring_Command_Counter, "command_sink").count += 1
	},
}

// ---- tests ----

// font-test-data's `cff2::example`: the CFF2 example table of the CFF2
// specification.
// odinfmt: disable
@(private = "file", rodata)
example := [?]u8 {
	0x02, 0x00, 0x05, 0x00, 0x07, 0xCF, 0x0C, 0x24, 0xC3, 0x11, 0x9B, 0x18, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x26, 0x00, 0x01, 0x00, 0x00, 0x00, 0x0C, 0x00, 0x01, 0x00, 0x00, 0x00, 0x1C,
	0x00, 0x01, 0x00, 0x02, 0xC0, 0x00, 0xE0, 0x00, 0x00, 0x00, 0xC0, 0x00, 0xC0, 0x00, 0xE0,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x02,
	0x01, 0x01, 0x03, 0x05, 0x20, 0x0A, 0x20, 0x0A, 0x00, 0x00, 0x00, 0x01, 0x01, 0x01, 0x05,
	0xF7, 0x06, 0xDA, 0x12, 0x77, 0x9F, 0xF8, 0x6C, 0x9D, 0xAE, 0x9A, 0xF4, 0x9A, 0x95, 0x9F,
	0xB3, 0x9F, 0x8B, 0x8B, 0x8B, 0x8B, 0x85, 0x9A, 0x8B, 0x8B, 0x97, 0x73, 0x8B, 0x8B, 0x8C,
	0x80, 0x8B, 0x8B, 0x8B, 0x8D, 0x8B, 0x8B, 0x8C, 0x8A, 0x8B, 0x8B, 0x97, 0x17, 0x06, 0xFB,
	0x8E, 0x95, 0x86, 0x9D, 0x8B, 0x8B, 0x8D, 0x17, 0x07, 0x77, 0x9F, 0xF8, 0x6D, 0x9D, 0xAD,
	0x9A, 0xF3, 0x9A, 0x95, 0x9F, 0xB3, 0x9F, 0x08, 0xFB, 0x8D, 0x95, 0x09, 0x1E, 0xA0, 0x37,
	0x5F, 0x0C, 0x09, 0x8B, 0x0C, 0x0B, 0xC2, 0x6E, 0x9E, 0x8C, 0x17, 0x0A, 0xDB, 0x57, 0xF7,
	0x02, 0x8C, 0x17, 0x0B, 0xB3, 0x9A, 0x77, 0x9F, 0x82, 0x8A, 0x8D, 0x17, 0x0C, 0x0C, 0xDB,
	0x95, 0x57, 0xF7, 0x02, 0x85, 0x8B, 0x8D, 0x17, 0x0C, 0x0D, 0xF7, 0x06, 0x13, 0x00, 0x00,
	0x00, 0x01, 0x01, 0x01, 0x1B, 0xBD, 0xBD, 0xEF, 0x8C, 0x10, 0x8B, 0x15, 0xF8, 0x88, 0x27,
	0xFB, 0x5C, 0x8C, 0x10, 0x06, 0xF8, 0x88, 0x07, 0xFC, 0x88, 0xEF, 0xF7, 0x5C, 0x8C, 0x10,
	0x06,
}
// odinfmt: enable

f64_fixed :: font_types.fixed_from_f64

i32_fixed :: font_types.fixed_from_i32

@(test)
port__ps__charstring__tests__cff2_example_subr :: proc(t: ^testing.T) {
	testkit.begin(t)
	charstring := example[0xc8:0xe1 + 1]
	store, store_err := font_read_read(Item_Variation_Store, Font_Data{example[18:]})
	testing.expect(t, store_err == nil)
	coords := [1]font_types.F2_Dot14{font_types.f2_dot14_from_f32(0.0)}
	blend_state, blend_err := blend_state_make(store, coords[:], 0)
	testing.expect_value(t, blend_err, Error.None)
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	null_context := null_context_make(.Type2)
	_, err := evaluate(&null_context.charstring_context, blend_state, charstring, &commands.command_sink)
	testing.expect_value(t, err, Error.None)
	// 50 50 100 1 blend 0 rmoveto
	// 500 -100 -200 1 blend hlineto
	// 500 vlineto
	// -500 100 200 1 blend hlineto
	//
	// applying blends at default location results in:
	// 50 0 rmoveto
	// 500 hlineto
	// 500 vlineto
	// -500 hlineto
	//
	// applying relative operators:
	// 50 0 moveto
	// 550 0 lineto
	// 550 500 lineto
	// 50 500 lineto
	expected := [?]Command {
		Command_Move_To{f64_fixed(50.0), font_types.FIXED_ZERO},
		Command_Line_To{f64_fixed(550.0), font_types.FIXED_ZERO},
		Command_Line_To{f64_fixed(550.0), f64_fixed(500.0)},
		Command_Line_To{f64_fixed(50.0), f64_fixed(500.0)},
		Command_Line_To{f64_fixed(50.0), font_types.FIXED_ZERO},
	}
	testing.expectf(t, slice.equal(commands.commands[:], expected[:]), "got %v", commands.commands[:])
}

@(private = "file")
move_i :: proc(x, y: i32) -> Command {
	return Command_Move_To{i32_fixed(x), i32_fixed(y)}
}

@(private = "file")
line_i :: proc(x, y: i32) -> Command {
	return Command_Line_To{i32_fixed(x), i32_fixed(y)}
}

@(private = "file")
curve_i :: proc(x0, y0, x1, y1, x, y: i32) -> Command {
	return Command_Curve_To{i32_fixed(x0), i32_fixed(y0), i32_fixed(x1), i32_fixed(y1), i32_fixed(x), i32_fixed(y)}
}

@(test)
port__ps__charstring__tests__all_path_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	// This charstring was manually constructed in
	// font-test-data/test_data/ttx/charstring_path_ops.ttx
	//
	// The encoded version was extracted from the font and inlined below
	// for simplicity.
	//
	// The geometry is arbitrary but includes the full set of path
	// construction operators:
	// --------------------------------------------------------------------
	// -137 -632 rmoveto
	// 34 -5 20 -6 rlineto
	// 1 2 3 hlineto
	// -179 -10 3 vlineto
	// -30 15 22 8 -50 26 -14 -42 -41 19 -15 25 rrcurveto
	// -30 15 22 8 hhcurveto
	// 8 -30 15 22 8 hhcurveto
	// 24 20 15 41 42 -20 14 -24 -25 -19 -14 -42 -41 19 -15 25 hvcurveto
	// 20 vmoveto
	// -20 14 -24 -25 -19 -14 4 5 rcurveline
	// -20 14 -24 -25 -19 -14 4 5 rlinecurve
	// -55 -23 -22 -59 vhcurveto
	// -30 15 22 8 vvcurveto
	// 8 -30 15 22 8 vvcurveto
	// 24 20 15 41 42 -20 14 -24 -25 -19 -14 -42 23 flex
	// 24 20 15 41 42 -20 14 hflex
	// 13 hmoveto
	// 41 42 -20 14 -24 -25 -19 -14 -42 hflex1
	// 15 41 42 -20 14 -24 -25 -19 -14 -42 8 flex1
	// endchar
	// odinfmt: disable
	charstring := [?]u8 {
		251, 29, 253, 12, 21, 173, 134, 159, 133, 5, 140, 141, 142, 6, 251, 71, 129, 142, 7,
		109, 154, 161, 147, 89, 165, 125, 97, 98, 158, 124, 164, 8, 109, 154, 161, 147, 27,
		147, 109, 154, 161, 147, 27, 163, 159, 154, 180, 181, 119, 153, 115, 114, 120, 125, 97,
		98, 158, 124, 164, 31, 159, 4, 119, 153, 115, 114, 120, 125, 143, 144, 24, 119, 153,
		115, 114, 120, 125, 143, 144, 25, 84, 116, 117, 80, 30, 109, 154, 161, 147, 26, 147,
		109, 154, 161, 147, 26, 163, 159, 154, 180, 181, 119, 153, 115, 114, 120, 125, 97, 162,
		12, 35, 163, 159, 154, 180, 181, 119, 153, 12, 34, 152, 22, 180, 181, 119, 153, 115,
		114, 120, 125, 97, 12, 36, 154, 180, 181, 119, 153, 115, 114, 120, 125, 97, 147, 12,
		37, 14,
	}
	// odinfmt: enable
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	null_context := null_context_make(.Type2)
	_, err := evaluate(&null_context.charstring_context, nil, charstring[:], &commands.command_sink)
	testing.expect_value(t, err, Error.None)
	// Expected results from extracted glyph data in
	// font-test-data/test_data/extracted/charstring_path_ops-glyphs.txt
	// --------------------------------------------------------------------
	// m  -137,-632
	// l  -103,-637
	// l  -83,-643
	// l  -82,-643
	// l  -82,-641
	// l  -79,-641
	// l  -79,-820
	// l  -89,-820
	// l  -89,-817
	// c  -119,-802 -97,-794 -147,-768
	// c  -161,-810 -202,-791 -217,-766
	// c  -247,-766 -232,-744 -224,-744
	// c  -254,-736 -239,-714 -231,-714
	// c  -207,-714 -187,-699 -187,-658
	// c  -187,-616 -207,-602 -231,-602
	// c  -256,-602 -275,-616 -275,-658
	// c  -275,-699 -256,-714 -231,-714
	// l  -137,-632
	// m  -231,-694
	// c  -251,-680 -275,-705 -294,-719
	// l  -290,-714
	// l  -310,-700
	// c  -334,-725 -353,-739 -349,-734
	// c  -349,-789 -372,-811 -431,-811
	// c  -431,-841 -416,-819 -416,-811
	// c  -408,-841 -393,-819 -393,-811
	// c  -369,-791 -354,-750 -312,-770
	// c  -298,-794 -323,-813 -337,-855
	// c  -313,-855 -293,-840 -252,-840
	// c  -210,-840 -230,-855 -216,-855
	// l  -231,-694
	// m  -203,-855
	// c  -162,-813 -182,-799 -206,-799
	// c  -231,-799 -250,-813 -292,-855
	// c  -277,-814 -235,-834 -221,-858
	// c  -246,-877 -260,-919 -292,-911
	// l  -203,-855
	expected := [?]Command {
		move_i(-137, -632),
		line_i(-103, -637),
		line_i(-83, -643),
		line_i(-82, -643),
		line_i(-82, -641),
		line_i(-79, -641),
		line_i(-79, -820),
		line_i(-89, -820),
		line_i(-89, -817),
		curve_i(-119, -802, -97, -794, -147, -768),
		curve_i(-161, -810, -202, -791, -217, -766),
		curve_i(-247, -766, -232, -744, -224, -744),
		curve_i(-254, -736, -239, -714, -231, -714),
		curve_i(-207, -714, -187, -699, -187, -658),
		curve_i(-187, -616, -207, -602, -231, -602),
		curve_i(-256, -602, -275, -616, -275, -658),
		curve_i(-275, -699, -256, -714, -231, -714),
		line_i(-137, -632),
		move_i(-231, -694),
		curve_i(-251, -680, -275, -705, -294, -719),
		line_i(-290, -714),
		line_i(-310, -700),
		curve_i(-334, -725, -353, -739, -349, -734),
		curve_i(-349, -789, -372, -811, -431, -811),
		curve_i(-431, -841, -416, -819, -416, -811),
		curve_i(-408, -841, -393, -819, -393, -811),
		curve_i(-369, -791, -354, -750, -312, -770),
		curve_i(-298, -794, -323, -813, -337, -855),
		curve_i(-313, -855, -293, -840, -252, -840),
		curve_i(-210, -840, -230, -855, -216, -855),
		line_i(-231, -694),
		move_i(-203, -855),
		curve_i(-162, -813, -182, -799, -206, -799),
		curve_i(-231, -799, -250, -813, -292, -855),
		curve_i(-277, -814, -235, -834, -221, -858),
		curve_i(-246, -877, -260, -919, -292, -911),
		line_i(-203, -855),
	}
	testing.expectf(t, slice.equal(commands.commands[:], expected[:]), "got %v", commands.commands[:])
}

// Fuzzer caught subtract with overflow
// <https://g-issues.oss-fuzz.com/issues/383609770>
@(test)
port__ps__charstring__tests__coords_remaining_avoid_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test case:
	// Evaluate HHCURVETO operator with 2 elements on the stack
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	null_context := null_context_make(.Type2)
	evaluator := charstring_evaluator_make(&null_context.charstring_context, nil, &commands.command_sink)
	testing.expect_value(t, stack_push(&evaluator.stack, i32(0)), Error.None)
	testing.expect_value(t, stack_push(&evaluator.stack, i32(0)), Error.None)
	cursor := font_data_cursor(Font_Data{nil})
	// Just don't panic
	_, _ = charstring_evaluator_evaluate_operator(&evaluator, .Hh_Curve_To, &cursor, 0)
}

@(test)
port__ps__charstring__tests__ignore_reserved_operators :: proc(t: ^testing.T) {
	testkit.begin(t)
	charstring := [?]u8 {
		0, // reserved
		32, // push -107
		22, // hmoveto
		2, // reserved
	}
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	null_context := null_context_make(.Type2)
	_, err := evaluate(&null_context.charstring_context, nil, charstring[:], &commands.command_sink)
	testing.expect_value(t, err, Error.None)
	x := i32_fixed(-107)
	expected := [?]Command{Command_Move_To{x, font_types.FIXED_ZERO}, Command_Line_To{x, font_types.FIXED_ZERO}}
	testing.expectf(t, slice.equal(commands.commands[:], expected[:]), "got %v", commands.commands[:])
}

@(test)
port__ps__charstring__tests__operation_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Reserved operators are ignored but still count toward total operations.
	// This verifies the guard using a realistic charstring stream
	charstring := make([]u8, int(MAX_OPERATIONS) + 1)
	defer delete(charstring)
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	null_context := null_context_make(.Type2)
	// This one should succeed
	_, ok_err := evaluate(
		&null_context.charstring_context,
		nil,
		charstring[:int(MAX_OPERATIONS)],
		&commands.command_sink,
	)
	testing.expect_value(t, ok_err, Error.None)
	// And this one should fail
	_, err := evaluate(&null_context.charstring_context, nil, charstring, &commands.command_sink)
	testing.expect_value(t, err, Error.Limit_Exceeded)
}

@(test)
port__ps__charstring__tests__op_div :: proc(t: ^testing.T) {
	testkit.begin(t)
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	null_context := null_context_make(.Type2)
	eval := charstring_evaluator_make(&null_context.charstring_context, nil, &commands.command_sink)
	cursor := font_data_cursor(Font_Data{nil})
	testing.expect_value(t, stack_push(&eval.stack, f64_fixed(512.5)), Error.None)
	testing.expect_value(t, stack_push(&eval.stack, i32(2)), Error.None)
	_, err := charstring_evaluator_evaluate_operator(&eval, .Div, &cursor, 0)
	testing.expect_value(t, err, Error.None)
	value, pop_err := stack_pop_fixed(&eval.stack)
	testing.expect_value(t, pop_err, Error.None)
	testing.expect_value(t, value, f64_fixed(512.5 / 2.0))
}

@(test)
port__ps__charstring__tests__op_div_type1_large_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	null_context := null_context_make(.Type1)
	eval := charstring_evaluator_make(&null_context.charstring_context, nil, &commands.command_sink)
	cursor := font_data_cursor(Font_Data{nil})
	// Greater than 32,000 which triggers "large int div" behavior for type1.
	testing.expect_value(t, stack_push(&eval.stack, i32(32001)), Error.None)
	testing.expect_value(t, stack_push(&eval.stack, i32(2)), Error.None)
	_, err := charstring_evaluator_evaluate_operator(&eval, .Div, &cursor, 0)
	testing.expect_value(t, err, Error.None)
	value, pop_err := stack_pop_fixed(&eval.stack)
	testing.expect_value(t, pop_err, Error.None)
	testing.expect_value(t, value, f64_fixed(32001.0 / 2.0))
}

// Shared code for the (h)sbw tests.
//
// Returns [sbx, wx]
@(private = "file")
eval_h_sbw :: proc(t: ^testing.T, operator: Charstring_Operator, kind: Charstring_Kind) -> [2]Fixed {
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	ctx := null_context_make(kind)
	eval := charstring_evaluator_make(&ctx.charstring_context, nil, &commands.command_sink)
	cursor := font_data_cursor(Font_Data{nil})
	testing.expect_value(t, stack_push(&eval.stack, f64_fixed(42.5)), Error.None)
	if operator == .Sbw {
		// sbw includes y coords
		testing.expect_value(t, stack_push(&eval.stack, i32(0)), Error.None)
	}
	testing.expect_value(t, stack_push(&eval.stack, i32(501)), Error.None)
	testing.expect_value(t, stack_push(&eval.stack, i32(1000)), Error.None)
	_, err := charstring_evaluator_evaluate_operator(&eval, operator, &cursor, 0)
	testing.expect_value(t, err, Error.None)
	return {eval.sbx, eval.wx}
}

@(test)
port__ps__charstring__tests__op_sbw_type1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := eval_h_sbw(t, .Sbw, .Type1)
	testing.expect_value(t, r[0], f64_fixed(42.5))
	testing.expect_value(t, r[1], f64_fixed(501.0))
}

@(test)
port__ps__charstring__tests__op_hsbw_type1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := eval_h_sbw(t, .Hsbw, .Type1)
	testing.expect_value(t, r[0], f64_fixed(42.5))
	testing.expect_value(t, r[1], f64_fixed(501.0))
}

// sbw is ignored in type 2
@(test)
port__ps__charstring__tests__op_sbw_type2_no_effect :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := eval_h_sbw(t, .Sbw, .Type2)
	testing.expect_value(t, r[0], font_types.FIXED_ZERO)
	testing.expect_value(t, r[1], font_types.FIXED_ZERO)
}

// hsbw is ignored in type 2
@(test)
port__ps__charstring__tests__op_hsbw_type2_no_effect :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := eval_h_sbw(t, .Hsbw, .Type2)
	testing.expect_value(t, r[0], font_types.FIXED_ZERO)
	testing.expect_value(t, r[1], font_types.FIXED_ZERO)
}

// Push some numbers and optionally evaluate an operator.
@(private = "file")
op :: proc(
	t: ^testing.T,
	eval: ^Charstring_Evaluator,
	cursor: ^Cursor,
	nums: []i32,
	operator: Maybe(Charstring_Operator) = nil,
) {
	for n in nums {
		testing.expect_value(t, stack_push(&eval.stack, n), Error.None)
	}
	if o, ok := operator.?; ok {
		_, err := charstring_evaluator_evaluate_operator(eval, o, cursor, 0)
		testing.expect_value(t, err, Error.None)
	}
}

@(test)
port__ps__charstring__tests__op_callothersubr_flex :: proc(t: ^testing.T) {
	testkit.begin(t)
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	null_context := null_context_make(.Type1)
	eval := charstring_evaluator_make(&null_context.charstring_context, nil, &commands.command_sink)
	cursor := font_data_cursor(Font_Data{nil})
	// Emulate a flex vector call
	// begin flex
	op(t, &eval, &cursor, {0, 1}, Charstring_Operator.Call_Other_Subr)
	// emit flex vectors with a series of moves
	for vec in ([7][2]i32{0 ..< 7 = {1, 2}}) {
		vec := vec
		op(t, &eval, &cursor, vec[:], Charstring_Operator.R_Move_To)
	}
	// flex_height, final_x, final_y
	op(t, &eval, &cursor, {0, 100, 200})
	// end flex
	op(t, &eval, &cursor, {3, 0}, Charstring_Operator.Call_Other_Subr)
	// flex usually ends with a subr call to setcurrentpoint
	// which makes use of the final coords pushed to the stack
	op(t, &eval, &cursor, {}, Charstring_Operator.Set_Current_Point)
	expected := [?]Command {
		Command_Move_To{font_types.FIXED_ZERO, font_types.FIXED_ZERO},
		curve_i(2, 4, 3, 6, 4, 8),
		curve_i(5, 10, 6, 12, 7, 14),
	}
	testing.expect_value(t, eval.x, i32_fixed(100))
	testing.expect_value(t, eval.y, i32_fixed(200))
	testing.expectf(t, slice.equal(commands.commands[:], expected[:]), "got %v", commands.commands[:])
}

// A context of the given kind without subroutines.
@(private = "file")
Null_Context :: struct {
	charstring_context: Charstring_Context,
	kind:               Charstring_Kind,
}

@(private = "file")
null_context_make :: proc(kind: Charstring_Kind) -> Null_Context {
	return Null_Context{charstring_context = {vtable = &null_context_vtable}, kind = kind}
}

@(private = "file", rodata)
null_context_vtable := Charstring_Context_VTable {
	kind = proc(ctx: ^Charstring_Context) -> Charstring_Kind {
		return container_of(ctx, Null_Context, "charstring_context").kind
	},
	seac_components = proc(
		ctx: ^Charstring_Context,
		_base_code: i32,
		_accent_code: i32,
	) -> (
		components: [2][]u8,
		err: Error,
	) {
		return {}, .Invalid_Operation
	},
	global_subr = proc(ctx: ^Charstring_Context, _index: i32) -> (charstring: []u8, err: Error) {
		return nil, .Missing_Resource
	},
	subr = proc(ctx: ^Charstring_Context, _index: i32) -> (charstring: []u8, err: Error) {
		return nil, .Missing_Resource
	},
}

@(test)
port__ps__charstring__tests__nop_filter_sink :: proc(t: ^testing.T) {
	testkit.begin(t)
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	nop_filter := nop_filter_sink_make(&commands.command_sink)
	sink := &nop_filter.command_sink
	sx, sy := f64_fixed(10.2), f64_fixed(20.4)
	// filtered
	command_sink_move_to(sink, f64_fixed(0.0), f64_fixed(0.0))
	command_sink_move_to(sink, sx, sy)
	// filtered
	command_sink_line_to(sink, sx, sy)
	command_sink_curve_to(
		sink,
		f64_fixed(5.0),
		f64_fixed(-5.0),
		f64_fixed(1.5),
		f64_fixed(2.0),
		f64_fixed(4.5),
		f64_fixed(-10.0),
	)
	// filtered
	command_sink_line_to(sink, f64_fixed(4.5), f64_fixed(-10.0))
	// filtered due to next close
	command_sink_line_to(sink, sx, sy)
	command_sink_close(sink)
	expected := [?]Command {
		Command_Move_To{sx, sy},
		Command_Curve_To {
			f64_fixed(5.0),
			f64_fixed(-5.0),
			f64_fixed(1.5),
			f64_fixed(2.0),
			f64_fixed(4.5),
			f64_fixed(-10.0),
		},
		Command_Line_To{sx, sy},
	}
	testing.expectf(t, slice.equal(commands.commands[:], expected[:]), "got %v", commands.commands[:])
}

@(test)
port__ps__charstring__tests__scaled_matrix_transform_sink :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A few points taken from the test font in <https://github.com/googlefonts/fontations/issues/1581>
	// Inputs and expected values extracted from FreeType
	input_raw := [4][2]i32{{150, 46}, {176, 8}, {217, -13}, {267, -13}}
	expected_raw := [4][2]i32{{404, 118}, {453, 20}, {550, -33}, {678, -33}}
	sink := charstring_transform_sink_from_matrix_scale(nil, transform_matrix(), font_types.Fixed(167772))
	for i in 0 ..< 4 {
		x := font_types.Fixed(input_raw[i][0] << 16)
		y := font_types.Fixed(input_raw[i][1] << 16)
		tx, ty := charstring_transform_sink_transform(&sink, x, y)
		testing.expect_value(t, tx, font_types.Fixed(expected_raw[i][0] << 10))
		testing.expect_value(t, ty, font_types.Fixed(expected_raw[i][1] << 10))
	}
}

@(test)
port__ps__charstring__tests__unscaled_matrix_transform_sink :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A few points taken from the test font in <https://github.com/googlefonts/fontations/issues/1581>
	// Inputs and expected values extracted from FreeType
	input_raw := [4][2]i32{{150, 46}, {176, 8}, {217, -13}, {267, -13}}
	expected_raw := [4][2]i32{{158, 46}, {177, 8}, {215, -13}, {265, -13}}
	sink := charstring_transform_sink_from_matrix_scale(nil, transform_matrix(), nil)
	for i in 0 ..< 4 {
		x := font_types.Fixed(input_raw[i][0] << 16)
		y := font_types.Fixed(input_raw[i][1] << 16)
		tx, ty := charstring_transform_sink_transform(&sink, x, y)
		testing.expect_value(t, tx, font_types.Fixed(expected_raw[i][0] << 16))
		testing.expect_value(t, ty, font_types.Fixed(expected_raw[i][1] << 16))
	}
}

@(private = "file")
transform_matrix :: proc() -> Font_Matrix {
	return font_types.matrix_from_elements(
		[6]Fixed {
			font_types.FIXED_ONE,
			font_types.FIXED_ZERO,
			// 0.167007446289062
			font_types.Fixed(10945),
			font_types.FIXED_ONE,
			font_types.FIXED_ZERO,
			font_types.FIXED_ZERO,
		},
	)
}

@(test)
port__ps__charstring__tests__unscaled_transform_sink_produces_integers :: proc(t: ^testing.T) {
	testkit.begin(t)
	sink := charstring_transform_sink_make(nil, PS_TRANSFORM_DEFAULT)
	for coord in ([?]f64{50.0, 50.1, 50.125, 50.5, 50.9}) {
		x, _ := charstring_transform_sink_transform(&sink, f64_fixed(coord), font_types.FIXED_ZERO)
		testing.expect_value(t, font_types.fixed_to_f32(x), 50.0)
	}
}

@(test)
port__ps__charstring__tests__scaled_transform_sink :: proc(t: ^testing.T) {
	testkit.begin(t)
	ppem := 20.0
	upem := 1000.0
	// match FreeType scaling with intermediate conversion to 26.6
	scale := font_types.fixed_div(
		font_types.Fixed(support.saturating_cast(i32, ppem * 64.)),
		font_types.Fixed(support.saturating_cast(i32, upem)),
	)
	sink := charstring_transform_sink_from_matrix_scale(nil, font_types.matrix_identity(Fixed), scale)
	inputs := [?][2]f64 {
		// input coord, expected scaled output
		{0.0, 0.0},
		{8.0, 0.15625},
		{16.0, 0.3125},
		{32.0, 0.640625},
		{72.0, 1.4375},
		{128.0, 2.5625},
	}
	for input in inputs {
		coord, expected := input[0], input[1]
		x, _ := charstring_transform_sink_transform(&sink, f64_fixed(coord), font_types.FIXED_ZERO)
		testing.expectf(
			t,
			font_types.fixed_to_f32(x) == f32(expected),
			"scaling coord %v: got %v, want %v",
			coord,
			font_types.fixed_to_f32(x),
			expected,
		)
	}
}

@(test)
port__ps__charstring__tests__mm_blend :: proc(t: ^testing.T) {
	testkit.begin(t)
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	ctx := mm_context_make({f64_fixed(0.0), f64_fixed(-0.25), f64_fixed(1.0)})
	eval := charstring_evaluator_make(&ctx.charstring_context, nil, &commands.command_sink)
	cursor := font_data_cursor(Font_Data{nil})
	// First two values are base coords. Next four are deltas
	// for those coords (two each). Last two values are arg
	// count and othersubr number.
	for i in ([?]i32{1, 0, 2, 3, 4, -8, 6, 15}) {
		testing.expect_value(t, stack_push(&eval.stack, i), Error.None)
	}
	_, err := charstring_evaluator_evaluate_operator(&eval, .Call_Other_Subr, &cursor, 0)
	testing.expect_value(t, err, Error.None)
	ab, ab_err := stack_fixed_array(&eval.stack, 2, 0)
	testing.expect_value(t, ab_err, Error.None)
	// a = 1 + -0.25*2 + 1*3 = 3.5
	testing.expect_value(t, font_types.fixed_to_f32(ab[0]), 3.5)
	// b = 0 + -0.25*4 + 1*-8 = -9.0
	testing.expect_value(t, font_types.fixed_to_f32(ab[1]), -9.0)
}

// A Type 1 context with a weight vector of three masters.
@(private = "file")
Mm_Context :: struct {
	charstring_context: Charstring_Context,
	weights:            [3]Fixed,
}

@(private = "file")
mm_context_make :: proc(weights: [3]Fixed) -> Mm_Context {
	return Mm_Context{charstring_context = {vtable = &mm_context_vtable}, weights = weights}
}

@(private = "file", rodata)
mm_context_vtable := Charstring_Context_VTable {
	kind = proc(ctx: ^Charstring_Context) -> Charstring_Kind {
		return .Type1
	},
	seac_components = proc(
		ctx: ^Charstring_Context,
		_base_code: i32,
		_accent_code: i32,
	) -> (
		components: [2][]u8,
		err: Error,
	) {
		return {}, .Invalid_Operation
	},
	global_subr = proc(ctx: ^Charstring_Context, _index: i32) -> (charstring: []u8, err: Error) {
		return nil, .Missing_Resource
	},
	subr = proc(ctx: ^Charstring_Context, _index: i32) -> (charstring: []u8, err: Error) {
		return nil, .Missing_Resource
	},
	weight_vector = proc(ctx: ^Charstring_Context) -> []font_types.Fixed {
		return container_of(ctx, Mm_Context, "charstring_context").weights[:]
	},
	build_char_len = proc(ctx: ^Charstring_Context) -> int {
		return 8
	},
}

// Runs one `callothersubr` after pushing `args`, which end with the
// argument count and the othersubr number, and returns the stack (in temp
// memory).
@(private = "file")
othersubr :: proc(eval: ^Charstring_Evaluator, args: []f64) -> (stack: []f64, err: Error) {
	cursor := font_data_cursor(Font_Data{nil})
	for arg in args {
		if arg - math.trunc(arg) == 0.0 {
			stack_push(&eval.stack, support.saturating_cast(i32, arg)) or_return
		} else {
			stack_push(&eval.stack, font_types.fixed_from_f64(arg)) or_return
		}
	}
	charstring_evaluator_evaluate_operator(eval, .Call_Other_Subr, &cursor, 0) or_return
	out := make([dynamic]f64, context.temp_allocator)
	it := stack_fixed_values(&eval.stack)
	for v in stack_fixed_values_iter_next(&it) {
		append(&out, font_types.fixed_to_f64(v))
	}
	return out[:], .None
}

// Othersubrs 20 to 23 and 27 compute without a blend.
@(test)
port__ps__charstring__tests__othersubr_arithmetic :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := mm_context_make({})
	Case :: struct {
		args:   []f64,
		result: f64,
	}
	cases := [?]Case {
		{{7.0, 2.0, 2.0, 20.0}, 9.0},
		{{7.0, 2.0, 2.0, 21.0}, 5.0},
		{{7.0, 2.0, 2.0, 22.0}, 14.0},
		{{7.0, 2.0, 2.0, 23.0}, 3.5},
		{{1.0, 2.0, 3.0, 4.0, 4.0, 27.0}, 1.0},
		{{1.0, 2.0, 5.0, 4.0, 4.0, 27.0}, 2.0},
	}
	for c in cases {
		commands := capture_command_sink_default()
		defer capture_command_sink_destroy(&commands)
		eval := charstring_evaluator_make(&ctx.charstring_context, nil, &commands.command_sink)
		stack, err := othersubr(&eval, c.args)
		testing.expectf(t, err == .None && slice.equal(stack, []f64{c.result}), "%v: %v %v", c.args, stack, err)
	}
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	eval := charstring_evaluator_make(&ctx.charstring_context, nil, &commands.command_sink)
	// Division by zero and a wrong argument count fail the glyph.
	_, err0 := othersubr(&eval, {7.0, 0.0, 2.0, 23.0})
	testing.expect(t, err0 != .None)
	_, err1 := othersubr(&eval, {7.0, 2.0, 1.0, 20.0})
	testing.expect(t, err1 != .None)
}

// Othersubrs 19, 24 and 25 read and write the `BuildCharArray`.
@(test)
port__ps__charstring__tests__othersubr_build_char_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := mm_context_make({f64_fixed(0.25), f64_fixed(0.5), f64_fixed(0.25)})
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	eval := charstring_evaluator_make(&ctx.charstring_context, nil, &commands.command_sink)
	// Store 5 at 3, then read it back.
	s0, e0 := othersubr(&eval, {5.0, 3.0, 2.0, 24.0})
	testing.expect(t, e0 == .None && len(s0) == 0)
	s1, e1 := othersubr(&eval, {3.0, 1.0, 25.0})
	testing.expectf(t, e1 == .None && slice.equal(s1, []f64{5.0}), "%v %v", s1, e1)
	stack_clear(&eval.stack)
	// Copy the weights to 2, 3 and 4.
	s2, e2 := othersubr(&eval, {2.0, 1.0, 19.0})
	testing.expect(t, e2 == .None && len(s2) == 0)
	s3, e3 := othersubr(&eval, {3.0, 1.0, 25.0})
	testing.expectf(t, e3 == .None && slice.equal(s3, []f64{0.5}), "%v %v", s3, e3)
	stack_clear(&eval.stack)
	// The array has eight elements.
	_, e4 := othersubr(&eval, {1.0, 8.0, 2.0, 24.0})
	testing.expect(t, e4 != .None)
	_, e5 := othersubr(&eval, {8.0, 1.0, 25.0})
	testing.expect(t, e5 != .None)
	_, e6 := othersubr(&eval, {6.0, 1.0, 19.0})
	testing.expect(t, e6 != .None)
}

// A Type 1 context without a weight vector.
@(private = "file")
Plain :: struct {
	charstring_context: Charstring_Context,
}

@(private = "file", rodata)
plain_vtable := Charstring_Context_VTable {
	kind = proc(ctx: ^Charstring_Context) -> Charstring_Kind {
		return .Type1
	},
	seac_components = proc(ctx: ^Charstring_Context, _: i32, _: i32) -> (components: [2][]u8, err: Error) {
		return {}, .Invalid_Operation
	},
	global_subr = proc(ctx: ^Charstring_Context, _: i32) -> (charstring: []u8, err: Error) {
		return nil, .Missing_Resource
	},
	subr = proc(ctx: ^Charstring_Context, _: i32) -> (charstring: []u8, err: Error) {
		return nil, .Missing_Resource
	},
}

// A font with no masters has no blend and no array to use.
@(test)
port__ps__charstring__tests__othersubrs_without_a_blend_fail :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain := Plain {
		charstring_context = {vtable = &plain_vtable},
	}
	cases := [?][]f64{{1.0, 2.0, 2.0, 14.0}, {0.0, 1.0, 19.0}, {5.0, 0.0, 2.0, 24.0}, {0.0, 1.0, 25.0}}
	for args in cases {
		commands := capture_command_sink_default()
		defer capture_command_sink_destroy(&commands)
		eval := charstring_evaluator_make(&plain.charstring_context, nil, &commands.command_sink)
		_, err := othersubr(&eval, args)
		testing.expectf(t, err != .None, "%v", args)
	}
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	eval := charstring_evaluator_make(&plain.charstring_context, nil, &commands.command_sink)
	stack, err := othersubr(&eval, {7.0, 2.0, 2.0, 20.0})
	testing.expectf(t, err == .None && slice.equal(stack, []f64{9.0}), "%v %v", stack, err)
}

// Builds a Type 2 charstring from `ops`, then moves by whatever the
// stack holds so the result is observable as a coordinate. The commands
// are in temp memory.
@(private = "file")
eval :: proc(t: ^testing.T, ops: []u8) -> []Command {
	charstring := make([dynamic]u8, context.temp_allocator)
	append(&charstring, ..ops)
	append(&charstring, 21) // rmoveto
	append(&charstring, 14) // endchar
	commands := capture_command_sink_default(context.temp_allocator)
	null_context := null_context_make(.Type2)
	_, err := evaluate(&null_context.charstring_context, nil, charstring[:], &commands.command_sink)
	testing.expect_value(t, err, Error.None)
	return commands.commands[:]
}

// A single number, in the one-byte encoding where it fits.
@(private = "file")
n :: proc(v: i32) -> []u8 {
	assert(-107 <= v && v <= 107)
	out := make([]u8, 1, context.temp_allocator)
	out[0] = u8(v + 139)
	return out
}

@(private = "file")
esc :: proc(op: u8) -> []u8 {
	out := make([]u8, 2, context.temp_allocator)
	out[0], out[1] = 12, op
	return out
}

// A charstring of the given parts, in temp memory.
@(private = "file")
cs_of :: proc(parts: ..[]u8) -> []u8 {
	cs := make([dynamic]u8, context.temp_allocator)
	for part in parts {
		append(&cs, ..part)
	}
	return cs[:]
}

// The first command's coordinates when it is a move; fails the test otherwise.
@(private = "file")
first_move :: proc(t: ^testing.T, commands: []Command, loc := #caller_location) -> (x, y: Fixed) {
	if len(commands) > 0 {
		if m, ok := commands[0].(Command_Move_To); ok {
			return m.x, m.y
		}
	}
	testing.expectf(t, false, "expected a move, got %v", commands[:min(len(commands), 1)], loc = loc)
	return
}

// Runs `a op b` and reports where the move ended up.
@(private = "file")
binary :: proc(t: ^testing.T, a, b: i32, op: u8, loc := #caller_location) -> (Fixed, Fixed) {
	cs := cs_of(n(0), n(a), n(b), esc(op))
	return first_move(t, eval(t, cs), loc)
}

@(test)
port__ps__charstring__tests__arithmetic :: proc(t: ^testing.T) {
	testkit.begin(t)
	// dx is 0, so the second coordinate carries the answer.
	_, add := binary(t, 7, 5, 10)
	testing.expect_value(t, add, i32_fixed(12)) // add
	_, sub := binary(t, 7, 5, 11)
	testing.expect_value(t, sub, i32_fixed(2)) // sub
	_, mul := binary(t, 7, 5, 24)
	testing.expect_value(t, mul, i32_fixed(35)) // mul
	_, div := binary(t, 10, 4, 12)
	testing.expect_value(t, div, f64_fixed(2.5)) // div
}

@(test)
port__ps__charstring__tests__logic_answers_with_one_or_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?][4]i32 {
		{1, 1, 3, 1},
		{1, 0, 3, 0},
		{0, 0, 3, 0}, // and
		{1, 0, 4, 1},
		{0, 0, 4, 0}, // or
		{5, 5, 15, 1},
		{5, 6, 15, 0}, // eq
	}
	for c in cases {
		a, b, op, expected := c[0], c[1], u8(c[2]), c[3]
		_, y := binary(t, a, b, op)
		testing.expectf(t, y == i32_fixed(expected), "12 %v on %v, %v", op, a, b)
	}
}

@(test)
port__ps__charstring__tests__unary :: proc(t: ^testing.T) {
	testkit.begin(t)
	// not
	{
		_, y := first_move(t, eval(t, cs_of(n(0), n(0), esc(5))))
		testing.expect_value(t, y, i32_fixed(1))
	}
	// abs and neg
	for c in ([?][3]i32{{-5, 9, 5}, {5, 9, 5}, {5, 14, -5}, {-5, 14, 5}}) {
		v, op, expected := c[0], u8(c[1]), c[2]
		_, y := first_move(t, eval(t, cs_of(n(0), n(v), esc(op))))
		testing.expectf(t, y == i32_fixed(expected), "12 %v on %v", op, v)
	}
}

@(test)
port__ps__charstring__tests__sqrt_of_a_square_is_the_root :: proc(t: ^testing.T) {
	testkit.begin(t)
	for v in ([?]i32{1, 4, 9, 16, 100}) {
		_, got := first_move(t, eval(t, cs_of(n(0), n(v), esc(26))))
		// The Babylonian method lands within a hair of the true root.
		want := f64_fixed(math.sqrt(f64(v)))
		testing.expectf(t, abs(i32(got) - i32(want)) <= 2, "sqrt(%v) = %v, wanted about %v", v, got, want)
	}
	// Nothing that is not positive has a root here.
	for v in ([?]i32{0, -4}) {
		_, got := first_move(t, eval(t, cs_of(n(0), n(v), esc(26))))
		testing.expect_value(t, got, font_types.FIXED_ZERO)
	}
}

@(test)
port__ps__charstring__tests__the_stack_operators_rearrange_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// dup: 0 7 dup -> 0 7 7, so the move takes the last two
	{
		x, y := first_move(t, eval(t, cs_of(n(0), n(7), esc(27))))
		testing.expect(t, x == i32_fixed(7) && y == i32_fixed(7))
	}
	// exch: 3 9 exch -> 9 3
	{
		x, y := first_move(t, eval(t, cs_of(n(3), n(9), esc(28))))
		testing.expect(t, x == i32_fixed(9) && y == i32_fixed(3))
	}
	// drop: 4 5 6 drop -> 4 5
	{
		x, y := first_move(t, eval(t, cs_of(n(4), n(5), n(6), esc(18))))
		testing.expect(t, x == i32_fixed(4) && y == i32_fixed(5))
	}
	// index 0 copies the top: 0 8 0 index -> 0 8 8
	{
		x, y := first_move(t, eval(t, cs_of(n(0), n(8), n(0), esc(29))))
		testing.expect(t, x == i32_fixed(8) && y == i32_fixed(8))
	}
}

@(test)
port__ps__charstring__tests__roll_rotates_the_values_it_is_given :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 1 2 3, roll 3 by 1 -> 3 1 2, so the move takes 1 2
	x, y := first_move(t, eval(t, cs_of(n(1), n(2), n(3), n(3), n(1), esc(30))))
	testing.expect(t, x == i32_fixed(1) && y == i32_fixed(2))
}

@(test)
port__ps__charstring__tests__roll_leaves_the_values_below_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 99 1 2, roll 2 by 1 -> 99 2 1, so 99 is the width and the move
	// takes 2 1
	x, y := first_move(t, eval(t, cs_of(n(99), n(1), n(2), n(2), n(1), esc(30))))
	testing.expect(t, x == i32_fixed(2) && y == i32_fixed(1))
}

@(test)
port__ps__charstring__tests__roll_by_the_most_negative_shift :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A Type 1 charstring can push any 32-bit integer, so the shift can
	// be min(i32): 1 2, roll 2 by min(i32), a whole number of turns
	cs := cs_of(
	n(1),
	n(2),
	n(2),
	{255, 0x80, 0, 0, 0},
	esc(30),
	{21}, // rmoveto
	{14}, // endchar
	)
	commands := capture_command_sink_default(context.temp_allocator)
	null_context := null_context_make(.Type1)
	_, err := evaluate(&null_context.charstring_context, nil, cs, &commands.command_sink)
	testing.expect_value(t, err, Error.None)
	x, y := first_move(t, commands.commands[:])
	testing.expect(t, x == i32_fixed(1) && y == i32_fixed(2))
}

@(test)
port__ps__charstring__tests__the_transient_array_remembers_between_operators :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 0, then 42 into slot 3, then read it back
	x, y := first_move(
		t,
		eval(
			t,
			cs_of(
				n(0),
				n(42),
				n(3),
				esc(20), // put
				n(3),
				esc(21), // get
			),
		),
	)
	testing.expect(t, x == font_types.FIXED_ZERO && y == i32_fixed(42))
}

@(test)
port__ps__charstring__tests__a_slot_the_array_does_not_have_is_ignored :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Storing out of range must not disturb the stack or panic.
	x, y := first_move(
		t,
		eval(
			t,
			cs_of(
				n(3),
				n(9),
				n(99),
				esc(20), // put, out of range: drops the value
				n(4),
			),
		),
	)
	testing.expect(t, x == i32_fixed(3) && y == i32_fixed(4))
}

@(test)
port__ps__charstring__tests__ifelse_picks_the_first_when_the_conditions_are_ordered :: proc(t: ^testing.T) {
	testkit.begin(t)
	// args 11 22, conditions 1 2: 1 <= 2, so 11
	for c in ([?][3]i32{{1, 2, 11}, {2, 1, 22}, {2, 2, 11}}) {
		c1, c2, expected := c[0], c[1], c[2]
		_, y := first_move(t, eval(t, cs_of(n(0), n(11), n(22), n(c1), n(c2), esc(22))))
		testing.expectf(t, y == i32_fixed(expected), "conditions %v, %v", c1, c2)
	}
}

// ---- golden tests (testdata/charstring-01) ----

// The coordinate sets (F2Dot14 bits) CFF2 glyphs are evaluated at, each
// repeated for every axis of the table's variation store.
@(private = "file", rodata)
coord_bits := [?]i16{0, -16384, 16384, 8192, -8192, -12288, 4096, -5000, 12345}

// The `path` section's matrix: a skew (`xy` = 0.167007446289062).
@(private = "file", rodata)
skew_matrix := [6]i32{0x10000, 0, 10945, 0x10000, 0, 0}

// The case context's local subroutines (hex), addressed without a bias.
@(private = "file", rodata)
local_subrs := [?]string {
	// 10 20 rlineto return
	"959f050b",
	// 0 callsubr return: nests one deeper
	"8b0a0b",
	// 2 callsubr return: calls itself until the nesting limit
	"8d0a0b",
	// 0 0 rmoveto 10 22 rlineto endchar
	"8b8b1595a1050e",
	// nothing
	"",
	// 3 4 vstem 1 2 hstem hintmask
	"8e8f038c8d0113c0",
}

// The case context's global subroutines (hex), addressed without a bias.
@(private = "file", rodata)
global_subrs := [?]string {
	// 10 20 20 32 22 42 rrcurveto return
	"959f9faba1b5080b",
	// 1 callsubr return
	"8c0a0b",
	// 0 callgsubr return
	"8b1d0b",
}

// The case context's seac glyphs (hex), chosen by the code modulo their
// count.
@(private = "file", rodata)
seac_glyphs := [?]string {
	// 0 0 rmoveto 22 22 rlineto endchar
	"8b8b15a1a1050e",
	// 5 5 rmoveto 22 hlineto 7 vstem endchar
	"909015a10692030e",
	// nothing
	"",
	// 0 0 0 0 endchar: a seac inside a seac
	"8b8b8b8b0e",
	// 10 hmoveto 1 2 hstem 3 4 hintmask 40 hlineto
	"95168c8d018e8f13c0b306",
}

// A multiple master weight vector of three masters (Fixed bits).
@(private = "file", rodata)
mm_weights := [3]i32{0x4000, 0x8000, 0x4000}

// The `BuildCharArray` length of the multiple master case context.
@(private = "file")
MM_BUILD_CHAR_LEN :: 8

// Bytes of lowercase hex, in temp memory.
@(private = "file")
parse_hex :: proc(s: string) -> []u8 {
	out := make([]u8, len(s) / 2, context.temp_allocator)
	for i in 0 ..< len(out) {
		v, _ := strconv.parse_u64_of_base(s[2 * i:2 * i + 2], 16)
		out[i] = u8(v)
	}
	return out
}

@(private = "file")
write_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	for byte in bytes_ {
		fmt.sbprintf(b, "%02x", byte)
	}
}

// A Fixed written from golden text: eight hex digits of its bits.
@(private = "file")
parse_fixed :: proc(s: string) -> Fixed {
	v, _ := strconv.parse_u64_of_base(s, 16)
	return font_types.Fixed(i32(u32(v)))
}

@(private = "file")
write_fixed :: proc(b: ^strings.Builder, x: Fixed) {
	fmt.sbprintf(b, "%08x", u32(i32(x)))
}

@(private = "file")
write_opt_fixed :: proc(b: ^strings.Builder, w: Maybe(Fixed)) {
	if v, ok := w.?; ok {
		write_fixed(b, v)
	} else {
		strings.write_byte(b, '-')
	}
}

// `model::Error`'s `Debug` name.
@(private = "file")
error_debug_name :: proc(err: Error) -> string {
	switch err {
	case .None:
		return "None"
	case .Malformed:
		return "Malformed"
	case .Missing_Resource:
		return "MissingResource"
	case .Invalid_Operation:
		return "InvalidOperation"
	case .Limit_Exceeded:
		return "LimitExceeded"
	case .Insufficient_Memory:
		return "InsufficientMemory"
	}
	return "?"
}

// Writes every call it receives as an indented line (the oracle's `Rec`).
@(private = "file")
Rec :: struct {
	command_sink: Command_Sink,
	d:            ^strings.Builder, // Borrowed: valid while the sink is used.
}

@(private = "file")
rec_make :: proc(d: ^strings.Builder) -> Rec {
	return Rec{command_sink = {vtable = &rec_vtable}, d = d}
}

@(private = "file", rodata)
rec_vtable := Command_Sink_VTable {
	move_to = proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
		d := container_of(sink, Rec, "command_sink").d
		strings.write_string(d, "  m ")
		write_fixed(d, x)
		strings.write_byte(d, ' ')
		write_fixed(d, y)
		strings.write_byte(d, '\n')
	},
	line_to = proc(sink: ^Command_Sink, x, y: font_types.Fixed) {
		d := container_of(sink, Rec, "command_sink").d
		strings.write_string(d, "  l ")
		write_fixed(d, x)
		strings.write_byte(d, ' ')
		write_fixed(d, y)
		strings.write_byte(d, '\n')
	},
	curve_to = proc(sink: ^Command_Sink, cx0, cy0, cx1, cy1, x, y: font_types.Fixed) {
		d := container_of(sink, Rec, "command_sink").d
		strings.write_string(d, "  c")
		for v in ([6]font_types.Fixed{cx0, cy0, cx1, cy1, x, y}) {
			strings.write_byte(d, ' ')
			write_fixed(d, v)
		}
		strings.write_byte(d, '\n')
	},
	close = proc(sink: ^Command_Sink) {
		strings.write_string(container_of(sink, Rec, "command_sink").d, "  z\n")
	},
	hstem = proc(sink: ^Command_Sink, y, dy: font_types.Fixed) {
		d := container_of(sink, Rec, "command_sink").d
		strings.write_string(d, "  hstem ")
		write_fixed(d, y)
		strings.write_byte(d, ' ')
		write_fixed(d, dy)
		strings.write_byte(d, '\n')
	},
	vstem = proc(sink: ^Command_Sink, x, dx: font_types.Fixed) {
		d := container_of(sink, Rec, "command_sink").d
		strings.write_string(d, "  vstem ")
		write_fixed(d, x)
		strings.write_byte(d, ' ')
		write_fixed(d, dx)
		strings.write_byte(d, '\n')
	},
	hint_mask = proc(sink: ^Command_Sink, mask: []u8) {
		d := container_of(sink, Rec, "command_sink").d
		strings.write_string(d, "  hintmask ")
		write_hex(d, mask)
		strings.write_byte(d, '\n')
	},
	counter_mask = proc(sink: ^Command_Sink, mask: []u8) {
		d := container_of(sink, Rec, "command_sink").d
		strings.write_string(d, "  cntrmask ")
		write_hex(d, mask)
		strings.write_byte(d, '\n')
	},
	clear_hints = proc(sink: ^Command_Sink) {
		strings.write_string(container_of(sink, Rec, "command_sink").d, "  clear\n")
	},
	finish = proc(sink: ^Command_Sink) {
		strings.write_string(container_of(sink, Rec, "command_sink").d, "  finish\n")
	},
}

@(private = "file")
result_line :: proc(d: ^strings.Builder, width: Maybe(Fixed), err: Error) {
	if err == .None {
		strings.write_string(d, "  = ")
		write_opt_fixed(d, width)
	} else {
		strings.write_string(d, "  = err ")
		strings.write_string(d, error_debug_name(err))
	}
	strings.write_byte(d, '\n')
}

// The four sections of one charstring (the oracle's `evaluate_all`), each
// evaluated with its own copy of `blend`.
@(private = "file")
evaluate_all :: proc(d: ^strings.Builder, ctx: ^Charstring_Context, blend: Maybe(Blend_State), cs: []u8) {
	strings.write_string(d, "  raw\n")
	{
		rec := rec_make(d)
		width, err := evaluate(ctx, blend, cs, &rec.command_sink)
		result_line(d, width, err)
	}
	{
		width, err := evaluate_width(ctx, blend, cs)
		if err == .None {
			strings.write_string(d, "  width ")
			write_opt_fixed(d, width)
		} else {
			strings.write_string(d, "  width err ")
			strings.write_string(d, error_debug_name(err))
		}
		strings.write_byte(d, '\n')
	}
	strings.write_string(d, "  path\n")
	{
		elements := make([dynamic]Path_Element, context.temp_allocator)
		path := dynamic_path_sink_make(&elements)
		adapter := path_command_sink_make(&path.path_sink)
		nop := nop_filter_sink_make(&adapter.command_sink)
		skew: [6]Fixed
		for e, i in skew_matrix {
			skew[i] = font_types.Fixed(e)
		}
		sink := charstring_transform_sink_from_matrix_scale(
			&nop.command_sink,
			font_types.matrix_from_elements(skew),
			ps_transform_compute_scale(16.0, 1000),
		)
		width, err := evaluate(ctx, blend, cs, &sink.command_sink)
		for el in elements {
			switch e in el {
			case Path_Element_Move_To:
				strings.write_string(d, "  pm ")
				golden_f32(d, e.x)
				strings.write_byte(d, ' ')
				golden_f32(d, e.y)
			case Path_Element_Line_To:
				strings.write_string(d, "  pl ")
				golden_f32(d, e.x)
				strings.write_byte(d, ' ')
				golden_f32(d, e.y)
			case Path_Element_Quad_To:
				strings.write_string(d, "  pq")
				for v in ([4]f32{e.cx0, e.cy0, e.x, e.y}) {
					strings.write_byte(d, ' ')
					golden_f32(d, v)
				}
			case Path_Element_Curve_To:
				strings.write_string(d, "  pc")
				for v in ([6]f32{e.cx0, e.cy0, e.cx1, e.cy1, e.x, e.y}) {
					strings.write_byte(d, ' ')
					golden_f32(d, v)
				}
			case Path_Element_Close:
				strings.write_string(d, "  pz")
			}
			strings.write_byte(d, '\n')
		}
		result_line(d, width, err)
	}
	{
		bounds := charstring_control_bounds_sink_make()
		nop := nop_filter_sink_make(&bounds.command_sink)
		sink := charstring_transform_sink_make(&nop.command_sink, PS_TRANSFORM_DEFAULT)
		_, err := evaluate(ctx, blend, cs, &sink.command_sink)
		if err == .None {
			if b, ok := bounds.bounds.?; ok {
				strings.write_string(d, "  bounds ")
				write_fixed(d, b.x_min)
				strings.write_byte(d, ' ')
				write_fixed(d, b.y_min)
				strings.write_byte(d, ' ')
				write_fixed(d, b.x_max)
				strings.write_byte(d, ' ')
				write_fixed(d, b.y_max)
			} else {
				strings.write_string(d, "  bounds -")
			}
		} else {
			strings.write_string(d, "  bounds err ")
			strings.write_string(d, error_debug_name(err))
		}
		strings.write_byte(d, '\n')
	}
}

// The charstring encoding of the integer `v` (Type 2 "3.2 Charstring
// Number Encoding"), appended to `out`.
@(private = "file")
append_num :: proc(out: ^[dynamic]u8, v: i32) {
	switch {
	case -107 <= v && v <= 107:
		append(out, u8(v + 139))
	case 108 <= v && v <= 1131:
		w := v - 108
		append(out, u8(w >> 8) + 247, u8(w))
	case -1131 <= v && v <= -108:
		w := -v - 108
		append(out, u8(w >> 8) + 251, u8(w))
	case:
		append(out, 28, u8(v >> 8), u8(v))
	}
}

// The context of the synthesized cases (the oracle's `CaseContext`).
@(private = "file")
Case_Context :: struct {
	charstring_context: Charstring_Context,
	kind:               Charstring_Kind,
	mm:                 bool,
	local:              [][]u8,
	global:             [][]u8,
	glyphs:             [][]u8,
	weights:            []Fixed,
}

// A case context whose subroutine and glyph data live in temp memory.
@(private = "file")
case_context_make :: proc(kind: Charstring_Kind, mm: bool) -> Case_Context {
	ctx := Case_Context {
		charstring_context = {vtable = &case_context_vtable},
		kind = kind,
		mm = mm,
		local = make([][]u8, len(local_subrs), context.temp_allocator),
		global = make([][]u8, len(global_subrs), context.temp_allocator),
		glyphs = make([][]u8, len(seac_glyphs), context.temp_allocator),
	}
	for s, i in local_subrs {
		ctx.local[i] = parse_hex(s)
	}
	for s, i in global_subrs {
		ctx.global[i] = parse_hex(s)
	}
	for s, i in seac_glyphs {
		ctx.glyphs[i] = parse_hex(s)
	}
	if mm {
		ctx.weights = make([]Fixed, len(mm_weights), context.temp_allocator)
		for b, i in mm_weights {
			ctx.weights[i] = font_types.Fixed(b)
		}
	}
	return ctx
}

@(private = "file", rodata)
case_context_vtable := Charstring_Context_VTable {
	kind = proc(ctx: ^Charstring_Context) -> Charstring_Kind {
		return container_of(ctx, Case_Context, "charstring_context").kind
	},
	seac_components = proc(
		ctx: ^Charstring_Context,
		base_code: i32,
		accent_code: i32,
	) -> (
		components: [2][]u8,
		err: Error,
	) {
		self := container_of(ctx, Case_Context, "charstring_context")
		if base_code < 0 || accent_code < 0 {
			return {}, .Invalid_Operation
		}
		n := len(self.glyphs)
		return {self.glyphs[int(base_code) % n], self.glyphs[int(accent_code) % n]}, .None
	},
	global_subr = proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error) {
		self := container_of(ctx, Case_Context, "charstring_context")
		if index < 0 || int(index) >= len(self.global) {
			return nil, .Malformed
		}
		return self.global[index], .None
	},
	subr = proc(ctx: ^Charstring_Context, index: i32) -> (charstring: []u8, err: Error) {
		self := container_of(ctx, Case_Context, "charstring_context")
		if index < 0 || int(index) >= len(self.local) {
			return nil, .Malformed
		}
		return self.local[index], .None
	},
	weight_vector = proc(ctx: ^Charstring_Context) -> []font_types.Fixed {
		return container_of(ctx, Case_Context, "charstring_context").weights
	},
	build_char_len = proc(ctx: ^Charstring_Context) -> int {
		return MM_BUILD_CHAR_LEN if container_of(ctx, Case_Context, "charstring_context").mm else 0
	},
}

// The text of a golden file under testdata/, or `ok = false` (failing the
// test) when it can't be read. Free with `delete`.
@(private = "file")
read_golden_text :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (text: string, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return "", false
	}
	return string(data), true
}

// One `case` input line of cases.txt and its results.
@(private = "file")
run_case :: proc(t: ^testing.T, d: ^strings.Builder, fields: []string) {
	kind: Charstring_Kind = .Type1 if fields[1] == "1" else .Type2
	mm := fields[2] == "mm"
	ctx := case_context_make(kind, mm)
	blend: Maybe(Blend_State)
	coords: [1]font_types.F2_Dot14
	if fields[3] != "-" {
		colon := strings.index_byte(fields[3], ':')
		vs, _ := strconv.parse_int(fields[3][:colon])
		c, _ := strconv.parse_int(fields[3][colon + 1:])
		coords[0] = font_types.F2_Dot14(i16(c))
		store, store_err := font_read_read(Item_Variation_Store, Font_Data{example[18:]})
		testing.expect(t, store_err == nil)
		if state, err := blend_state_make(store, coords[:], u16(vs)); err == .None {
			blend = state
		}
	}
	evaluate_all(d, &ctx.charstring_context, blend, parse_hex(fields[4]))
}

// One `transform` input line of cases.txt and its result.
@(private = "file")
run_transform :: proc(d: ^strings.Builder, fields: []string) {
	m: [6]Fixed
	for i in 0 ..< 6 {
		m[i] = parse_fixed(fields[1 + i])
	}
	scale: Maybe(Fixed)
	if fields[7] != "-" {
		scale = parse_fixed(fields[7])
	}
	rec := rec_make(d)
	sink := charstring_transform_sink_from_matrix_scale(&rec.command_sink, font_types.matrix_from_elements(m), scale)
	command_sink_move_to(&sink.command_sink, parse_fixed(fields[8]), parse_fixed(fields[9]))
}

// Synthesized charstrings and transformed points, as testdata/charstring-01/cases.txt lists them.
@(test)
port__ps__charstring__cases_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, ok := read_golden_text(t, "charstring-01/cases.txt")
	if !ok {
		return
	}
	defer delete(golden)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	inputs := 0
	rest := golden
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "  ") {
			continue
		}
		strings.write_string(&d.text, line)
		strings.write_byte(&d.text, '\n')
		fields := strings.split(line, " ", context.temp_allocator)
		switch fields[0] {
		case "case":
			run_case(t, &d.text, fields)
		case "transform":
			run_transform(&d.text, fields)
		case:
			testing.expectf(t, false, "unknown input line: %s", line)
		}
		inputs += 1
		free_all(context.temp_allocator)
	}
	testing.expect(t, inputs > 0)
	golden_expect(t, "charstring-01/cases.txt", strings.to_string(d.text))
}

// The member table a `font` line names, read back from its offsets.
@(private = "file")
Font_Member :: struct {
	table:       []u8,
	is_cff2:     bool,
	charstrings: Cff_Index,
	gsubrs:      Cff_Index,
	store:       Maybe(Item_Variation_Store),
	axes:        int,
}

// The value of the `key=value` field `field`.
@(private = "file")
field_value :: proc(field: string, key: string) -> string {
	return strings.trim_prefix(field, strings.concatenate({key, "="}, context.temp_allocator))
}

@(private = "file")
index_at :: proc(t: ^testing.T, table: []u8, offset: string, is_cff2: bool) -> Cff_Index {
	if offset == "-" {
		return Cff_Index_Empty{}
	}
	off, _ := strconv.parse_int(offset)
	index, err := cff_index_make(table[off:], is_cff2)
	testing.expect_value(t, err, Error.None)
	return index
}

// The charstrings of the font file `data`, driven by the input lines of its
// golden `text`; `has_any` is false when it has no `CFF ` or `CFF2` table.
@(private = "file")
dump_font_charstrings :: proc(t: ^testing.T, d: ^strings.Builder, data: []u8, golden: string) -> (has_any: bool) {
	file, file_err := file_make(data)
	if file_err != nil {
		return false
	}
	fonts := make([dynamic]Font_Ref, context.allocator)
	defer delete(fonts)
	it := file_fonts(&file)
	for font, err in file_fonts_next(&it) {
		if err == nil {
			append(&fonts, font)
		}
	}
	for &font in fonts {
		if _, ok := font_ref_table_data(&font, font_types.Tag{'C', 'F', 'F', ' '}); ok {
			has_any = true
		}
		if _, ok := font_ref_table_data(&font, font_types.Tag{'C', 'F', 'F', '2'}); ok {
			has_any = true
		}
	}
	member: Font_Member
	rest := golden
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "  ") {
			continue
		}
		strings.write_string(d, line)
		strings.write_byte(d, '\n')
		fields := strings.split(line, " ", context.temp_allocator)
		switch fields[0] {
		case "font":
			// font <name> member <m> <CFF|CFF2> len=<n> (err=<e> | charstrings=<c> gsubrs=<g> vstore=<v> axes=<a>)
			m, _ := strconv.parse_int(fields[3])
			is_cff2 := fields[4] == "CFF2"
			tag := font_types.Tag{'C', 'F', 'F', '2'} if is_cff2 else {'C', 'F', 'F', ' '}
			table_data, table_ok := font_ref_table_data(&fonts[m], tag)
			testing.expectf(t, table_ok, "%s: no table", line)
			table := table_data.bytes
			length, _ := strconv.parse_int(field_value(fields[5], "len"))
			testing.expectf(t, length == len(table), "%s: the table has %d bytes", line, len(table))
			if len(fields) < 10 {
				continue
			}
			member = Font_Member {
				table       = table,
				is_cff2     = is_cff2,
				charstrings = index_at(t, table, field_value(fields[6], "charstrings"), is_cff2),
				gsubrs      = index_at(t, table, field_value(fields[7], "gsubrs"), is_cff2),
			}
			if vstore := field_value(fields[8], "vstore"); vstore != "-" {
				off, _ := strconv.parse_int(vstore)
				store, store_err := font_read_read(Item_Variation_Store, Font_Data{table[off:]})
				testing.expect(t, store_err == nil)
				member.store = store
			}
			member.axes, _ = strconv.parse_int(field_value(fields[9], "axes"))
		case "glyph":
			// glyph <m> <gid> (subfont-err <e> | subrs=<s> vs=<vs>)
			if fields[3] == "subfont-err" {
				continue
			}
			gid, _ := strconv.parse_int(fields[2])
			subrs_offset, _ := strconv.parse_int(field_value(fields[3], "subrs"))
			vs, _ := strconv.parse_int(field_value(fields[4], "vs"))
			subrs: Cff_Index = Cff_Index_Empty{}
			if subrs_offset != 0 {
				if subrs_offset > len(member.table) {
					strings.write_string(d, "  subrs err Malformed\n")
					continue
				}
				index, err := cff_index_make(member.table[subrs_offset:], member.is_cff2)
				if err != .None {
					fmt.sbprintf(d, "  subrs err %s\n", error_debug_name(err))
					continue
				}
				subrs = index
			}
			cs, cs_ok := cff_index_get(&member.charstrings, gid)
			if !cs_ok {
				strings.write_string(d, "  no charstring\n")
				continue
			}
			ctx := cff_charstring_context_make(member.table, &member.charstrings, &member.gsubrs, &subrs)
			if member.is_cff2 {
				for bits in coord_bits {
					coords := make([]font_types.F2_Dot14, member.axes, context.temp_allocator)
					for &c in coords {
						c = font_types.F2_Dot14(bits)
					}
					fmt.sbprintf(d, "  coords %d\n", bits if member.axes > 0 else 0)
					blend: Maybe(Blend_State)
					if store, has_store := member.store.?; has_store {
						if state, err := blend_state_make(store, coords, u16(vs)); err == .None {
							blend = state
						}
					}
					evaluate_all(d, &ctx.charstring_context, blend, cs)
				}
			} else {
				evaluate_all(d, &ctx.charstring_context, nil, cs)
			}
		case "seac":
			// seac <m> <base> <accent>
			base, _ := strconv.parse_int(fields[2])
			accent, _ := strconv.parse_int(fields[3])
			empty: Cff_Index = Cff_Index_Empty{}
			ctx := cff_charstring_context_make(member.table, &member.charstrings, &member.gsubrs, &empty)
			components, err := charstring_context_seac_components(&ctx.charstring_context, i32(base), i32(accent))
			if err == .None {
				strings.write_string(d, "  components ")
				write_hex(d, components[0])
				strings.write_byte(d, ' ')
				write_hex(d, components[1])
			} else {
				strings.write_string(d, "  components err ")
				strings.write_string(d, error_debug_name(err))
			}
			strings.write_byte(d, '\n')
			cs := make([dynamic]u8, context.temp_allocator)
			for v in ([4]i32{0, 0, i32(base), i32(accent)}) {
				append_num(&cs, v)
			}
			append(&cs, 14)
			evaluate_all(d, &ctx.charstring_context, nil, cs[:])
		case:
			testing.expectf(t, false, "unknown input line: %s", line)
		}
	}
	return
}

// The input lines of the golden of a macOS font, which are read from the font, as
// its golden is a digest: the font of its file has a `CFF ` table and is not
// CID-keyed. Free it with `delete`.
@(private = "file")
system_font_inputs :: proc(t: ^testing.T, name: string, data: []u8) -> string {
	font, font_err := font_ref_make(data)
	testing.expectf(t, font_err == nil, "%s: %v", name, font_err)
	table, has_table := font_ref_table_data(&font, CFF_TAG)
	testing.expectf(t, has_table, "%s: no CFF table", name)
	cff, cff_err := font_read_read(Cff, table)
	testing.expectf(t, cff_err == nil, "%s: %v", name, cff_err)
	top, has_top := v1_index_get(&cff.top_dicts, 0)
	testing.expectf(t, has_top, "%s: no Top DICT", name)

	charstrings_offset, subrs_offset := 0, 0
	it := entries(top, nil)
	for entry in entries_iter_next(&it) {
		#partial switch value in entry {
		case Entry_Charstrings_Offset:
			charstrings_offset = int(value)
		case Range(int):
			private := entries(table.bytes[value.start:value.end], nil)
			for private_entry in entries_iter_next(&private) {
				if offset, is_subrs := private_entry.(Entry_Subrs_Offset); is_subrs {
					subrs_offset = value.start + int(offset)
				}
			}
		}
	}
	charstrings, charstrings_err := cff_index_make(table.bytes[charstrings_offset:], false)
	testing.expect_value(t, charstrings_err, Error.None)
	// What the table has from its global subroutines on.
	gsubrs := v1_index_offset_data(&cff.global_subrs)

	b := strings.builder_make()
	fmt.sbprintf(
		&b,
		"font %s member 0 CFF len=%d charstrings=%d gsubrs=%d vstore=- axes=0\n",
		name,
		len(table.bytes),
		charstrings_offset,
		len(table.bytes) - len(gsubrs.bytes),
	)
	for gid in 0 ..< cff_index_count(&charstrings) {
		fmt.sbprintf(&b, "glyph 0 %d subrs=%d vs=0\n", gid, subrs_offset)
	}
	// The pairs that every golden has.
	SEAC_PAIRS :: [?][2]int {
		{65, 194},
		{97, 193},
		{101, 200},
		{79, 197},
		{32, 33},
		{0, 0},
		{300, 65},
		{65, -1},
		{255, 255},
		{66, 196},
	}
	for pair in SEAC_PAIRS {
		fmt.sbprintf(&b, "seac 0 %d %d\n", pair[0], pair[1])
	}
	return strings.to_string(b)
}

// The charstrings of the corpus fonts with a `CFF ` or `CFF2` table, listed
// in testdata/charstring-01/fonts.txt; the other corpus fonts have neither.
@(test)
port__ps__charstring__font_charstrings_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	index, ok := read_golden_text(t, "charstring-01/fonts.txt")
	if !ok {
		return
	}
	defer delete(index)
	listed := make(map[string]bool, context.temp_allocator)
	rest := index
	for name in strings.split_lines_iterator(&rest) {
		listed[name] = true
	}
	checked := 0
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		defer delete(data)
		rel := fmt.aprintf("charstring-01/%s.charstrings.txt", entry.name)
		defer delete(rel)
		if entry.name in listed {
			golden: string
			if entry.source == .System {
				golden = system_font_inputs(t, entry.name, data)
			} else {
				golden = read_golden_text(t, rel) or_continue
			}
			defer delete(golden)
			d := golden_dump_make()
			defer golden_dump_destroy(&d)
			has_cff := dump_font_charstrings(t, &d.text, data, golden)
			testing.expectf(t, has_cff, "%s: no CFF or CFF2 table", entry.name)
			golden_expect(t, rel, strings.to_string(d.text))
			checked += 1
		} else {
			d := golden_dump_make()
			defer golden_dump_destroy(&d)
			has_cff := dump_font_charstrings(t, &d.text, data, "")
			testing.expectf(t, !has_cff, "%s has a CFF or CFF2 table but no golden", entry.name)
		}
	}
	if checked < len(listed) {
		log.infof("checked %d of the %d fonts of fonts.txt; the others are not on this machine", checked, len(listed))
	}
	testing.expect(t, checked > 0)
}

// The charstrings of font-test-data's `NOTO_SERIF_DISPLAY_TRIMMED`
// (testdata/cff-01/noto-serif-display-trimmed.ttf).
@(test)
port__ps__charstring__noto_serif_display_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/cff-01/noto-serif-display-trimmed.ttf")
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
		return
	}
	defer delete(data)
	rel := "charstring-01/noto-serif-display-trimmed.ttf.charstrings.txt"
	golden, ok := read_golden_text(t, rel)
	if !ok {
		return
	}
	defer delete(golden)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	testing.expect(t, dump_font_charstrings(t, &d.text, data, golden))
	golden_expect(t, rel, strings.to_string(d.text))
}
