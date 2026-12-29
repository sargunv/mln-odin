#+test
#+private file
package mln_third_party_skrifa

// Golden tests of the TrueType interpreter against skrifa's
// (testdata/glyf-engine-03/README.md).

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

F26_Point :: font_types.Point(font_types.F26_Dot6)

// Single instructions, each in a state of its own.
@(test)
port__outline__glyf__hint__engine__ops_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "ops.txt", eval_op)
}

// Every byte as an instruction: the dispatch, and the instructions of
// outline_glyf_hint_engine_graphics.odin and outline_glyf_hint_engine_outline.odin.
@(test)
port__outline__glyf__hint__engine__every_opcode_matches_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "opcodes.txt", eval_op)
}

// Whole font, control value and glyph programs, with the budgets and the errors
// of the control flow.
@(test)
port__outline__glyf__hint__engine__programs_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "programs.txt", eval_program)
}

FIXTURES :: "crates/core/engine"

Corpus_Font :: struct {
	name:  string,
	// The package that holds the font; "" is this one.
	crate: string,
	path:  string,
}

@(rodata)
corpus_fonts := [?]Corpus_Font {
	{"fraction.ttf", FIXTURES, "tests/fixtures/fraction.ttf"},
	{"mac-roman.ttf", FIXTURES, "tests/fixtures/mac-roman.ttf"},
	{"unpositioned-marks.ttf", FIXTURES, "tests/fixtures/unpositioned-marks.ttf"},
	{"khmer.ttf", FIXTURES, "tests/fixtures/khmer.ttf"},
	{"myanmar.ttf", "tools/render-test", "testdata/assets/glyphs/Noto Sans Regular/myanmar.ttf"},
	{"tinos_subset.ttf", "third_party/read_fonts", "testdata/model-font-01/fonts/tinos_subset.ttf"},
	{"cousine_hint_subset.ttf", "", "testdata/fonts/cousine_hint_subset.ttf"},
	{"tthint_subset.ttf", "", "testdata/fonts/tthint_subset.ttf"},
	{"cvar.ttf", "", "testdata/fonts/cvar.ttf"},
}

// The programs of real fonts, at several sizes and targets.
@(test)
port__outline__glyf__hint__engine__fonts_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := golden_lines(t, "fonts.txt")
	testing.expectf(t, len(lines) > 100, "fonts.txt has %d lines", len(lines))
	seen := 0
	for entry in corpus_fonts {
		path := testkit.package_file(entry.path) if entry.crate == "" else testkit.crate_file(entry.crate, entry.path)
		data, err := os.read_entire_file(path, context.temp_allocator)
		if !testing.expectf(t, err == nil, "%s: %v", path, err) {
			continue
		}
		run: Font_Run
		for line, i in lines {
			eq := strings.index(line, " = ")
			if !testing.expectf(t, eq > 0, "fonts.txt:%d: no result", i + 1) {
				return
			}
			words := strings.split(line[:eq], " ", context.temp_allocator)
			if words[0] != entry.name {
				continue
			}
			seen += 1
			got := eval_font(&run, data, words[1:])
			testing.expectf(
				t,
				got == line[eq + 3:],
				"fonts.txt:%d: %s = %s, expected %s",
				i + 1,
				line[:eq],
				got,
				line[eq + 3:],
			)
		}
	}
	testing.expect_value(t, seen, len(lines))
}

// ---- reading and writing the goldens ----

golden_lines :: proc(t: ^testing.T, name: string) -> []string {
	path := testkit.package_file(fmt.tprintf("testdata/glyf-engine-03/%s", name))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return nil
	}
	text := strings.trim_suffix(string(data), "\n")
	return strings.split(text, "\n", context.temp_allocator)
}

// Evaluates the words before each line's ` = ` and compares with the text
// after it.
replay :: proc(t: ^testing.T, name: string, eval: proc(words: []string) -> string) {
	MAX_REPORTED :: 10
	lines := golden_lines(t, name)
	testing.expectf(t, len(lines) > 100, "%s has %d lines", name, len(lines))
	differ := 0
	for line, i in lines {
		eq := strings.index(line, " = ")
		if !testing.expectf(t, eq > 0, "%s:%d: no result", name, i + 1) {
			return
		}
		got := eval(strings.split(line[:eq], " ", context.temp_allocator))
		if got != line[eq + 3:] {
			differ += 1
			if differ <= MAX_REPORTED {
				testing.expectf(t, false, "%s:%d: %s = %s, expected %s", name, i + 1, line[:eq], got, line[eq + 3:])
			}
		}
	}
	testing.expectf(t, differ == 0, "%s: %d of %d lines differ", name, differ, len(lines))
}

arg_i32 :: proc(s: string) -> i32 {
	value, ok := strconv.parse_int(s, 10)
	fmt.assertf(ok, "%q is not an integer", s)
	return i32(value)
}

arg_i32s :: proc(s: string) -> []i32 {
	if s == "-" {
		return nil
	}
	items := strings.split(s, ";", context.temp_allocator)
	values := make([]i32, len(items), context.temp_allocator)
	for item, i in items {
		values[i] = arg_i32(item)
	}
	return values
}

// Bytecode as the oracle's `code_text` writes it: runs of hex bytes, or
// `<hex>*<count>`, joined with `,`.
arg_code :: proc(s: string) -> []u8 {
	if s == "-" {
		return nil
	}
	code := make([dynamic]u8, context.temp_allocator)
	for run in strings.split(s, ",", context.temp_allocator) {
		hex, count := run, 1
		if star := strings.index_byte(run, '*'); star >= 0 {
			hex, count = run[:star], int(arg_i32(run[star + 1:]))
		}
		for _ in 0 ..< count {
			for i := 0; i < len(hex); i += 2 {
				byte_, ok := strconv.parse_int(hex[i:][:2], 16)
				fmt.assertf(ok, "%q is not hex", hex)
				append(&code, u8(byte_))
			}
		}
	}
	return code[:]
}

ints_text :: proc(b: ^strings.Builder, values: []i32) {
	for value, i in values {
		fmt.sbprintf(b, ";%d" if i > 0 else "%d", value)
	}
	if len(values) == 0 {
		strings.write_byte(b, '-')
	}
}

points_text :: proc(b: ^strings.Builder, points: []F26_Point) {
	for p, i in points {
		x, y := i32(p.x), i32(p.y)
		fmt.sbprintf(b, ";%d,%d" if i > 0 else "%d,%d", x, y)
	}
	if len(points) == 0 {
		strings.write_byte(b, '-')
	}
}

flags_text :: proc(b: ^strings.Builder, flags: []read_fonts.Point_Flags) {
	for flag, i in flags {
		fmt.sbprintf(b, ";%d" if i > 0 else "%d", transmute(u8)flag)
	}
	if len(flags) == 0 {
		strings.write_byte(b, '-')
	}
}

definitions_text :: proc(b: ^strings.Builder, map_: ^Definition_Map) {
	defs: []Definition
	switch m in map_ {
	case Definition_Map_Shared:
		defs = ([]Definition)(m)
	case Definition_Map_Writable:
		defs = ([]Definition)(m)
	}
	for d, i in defs {
		if i > 0 {
			strings.write_byte(b, ';')
		}
		fmt.sbprintf(b, "%d,%d,%d,%d,%d", d.start, d.end, d.key, d.program, d.is_active)
	}
	if len(defs) == 0 {
		strings.write_byte(b, '-')
	}
}

result_text :: proc(err: Maybe(read_fonts.Hint_Error)) -> string {
	error, ok := err.?
	if !ok {
		return "ok"
	}
	b := strings.builder_make(context.temp_allocator)
	read_fonts.hint_error_format(&b, error)
	text, _ := strings.replace_all(strings.to_string(b), " ", "_", context.temp_allocator)
	return text
}

// ---- the machine the cases run on ----

// What a case sets, as `<key>=<value>` words.
Config :: struct {
	ppem:      i32,
	scale:     i32,
	target:    Target,
	pedantic:  bool,
	composite: bool,
	axes:      u16,
	coords:    []font_types.F2_Dot14,
	cleartype: Clear_Type_State,
	// In `programs.txt`, the INSTCTRL flags the glyph program finds, with a
	// delta base of 5 beside them.
	instruct:  u8,
}

config_default :: proc() -> Config {
	return {ppem = 12, scale = 0x9000, target = target_default(), cleartype = CLEAR_TYPE_STATE_DEFAULT}
}

arg_target :: proc(name: string) -> Target {
	target := target_from_smooth_mode(.Normal)
	switch name {
	case "mono":
		target = Target_Mono{}
	case "light":
		target = target_from_smooth_mode(.Light)
	case "lcd":
		target = target_from_smooth_mode(.Lcd)
	case "vlcd":
		target = target_from_smooth_mode(.Vertical_Lcd)
	case "linear":
		target = Target_Smooth {
			mode                    = .Normal,
			symmetric_rendering     = false,
			preserve_linear_metrics = true,
		}
	case "normal":
	case:
		fmt.panicf("target %q", name)
	}
	return target
}

// Sets one of the oracle's `Config` words; `ok` is false for a word that sets
// the engine's state instead.
config_set :: proc(self: ^Config, word: string) -> (ok: bool) {
	eq := strings.index_byte(word, '=')
	value := word[eq + 1:]
	switch word[:eq] {
	case "ppem":
		self.ppem = arg_i32(value)
	case "scale":
		self.scale = arg_i32(value)
	case "target":
		self.target = arg_target(value)
	case "pedantic":
		self.pedantic = true
	case "composite":
		self.composite = true
	case "axes":
		self.axes = u16(arg_i32(value))
	case "coords":
		bits := arg_i32s(value)
		self.coords = make([]font_types.F2_Dot14, len(bits), context.temp_allocator)
		for coord, i in bits {
			self.coords[i] = font_types.F2_Dot14(i16(coord))
		}
	case "cleartype":
		v := arg_i32s(value)
		self.cleartype = Clear_Type_State {
			mode = Clear_Type(v[0]),
			is_hint_reliant = v[1] != 0,
			policy = {symmetric_smoothing = v[2] != 0, grid_fit = true},
		}
	case "instruct":
		self.instruct = u8(arg_i32(value))
	case:
		return false
	}
	return true
}

// The memory an engine borrows, all of it temp memory.
Memory :: struct {
	cvt:               []i32,
	storage:           []i32,
	functions:         []Definition,
	instructions:      []Definition,
	stack:             []i32,
	twilight:          []F26_Point,
	twilight_original: []F26_Point,
	twilight_flags:    []read_fonts.Point_Flags,
	unscaled:          []font_types.Point(i32),
	points:            []F26_Point,
	original:          []F26_Point,
	flags:             []read_fonts.Point_Flags,
	contours:          []u16,
}

// The small machine of `ops.txt`, `opcodes.txt` and `programs.txt`.
memory_make :: proc(stack: int) -> Memory {
	context.allocator = context.temp_allocator
	self := Memory {
		cvt               = make([]i32, 6),
		storage           = make([]i32, 4),
		functions         = make([]Definition, 3),
		instructions      = make([]Definition, 2),
		stack             = make([]i32, stack),
		twilight          = make([]F26_Point, 3),
		twilight_original = make([]F26_Point, 3),
		twilight_flags    = make([]read_fonts.Point_Flags, 3),
		unscaled          = make([]font_types.Point(i32), 4),
		points            = make([]F26_Point, 4),
		original          = make([]F26_Point, 4),
		flags             = make([]read_fonts.Point_Flags, 4),
		contours          = make([]u16, 2),
	}
	for &value, i in self.cvt {
		value = i32(i) * 40 - 70
	}
	for &value, i in self.storage {
		value = i32(i) * 3 - 4
	}
	for ix in 0 ..< 3 {
		i := i32(ix)
		self.twilight[ix] = f26_point(i * 50 - 30, 20 - i * 70)
		self.twilight_original[ix] = f26_point(i * 48 - 32, 10 - i * 64)
	}
	for ix in 0 ..< 4 {
		i := i32(ix)
		p := font_types.Point(i32){i * 300 - 200, 500 - i * i * 250}
		self.unscaled[ix] = p
		x, y := mul(p.x, 0x9000), mul(p.y, 0x9000)
		self.original[ix] = f26_point(x, y)
		self.points[ix] = f26_point(x + i * 7 - 9, y + 11 - i * 5)
		self.flags[ix] = read_fonts.point_flags_from_bits(u8(ix & 1))
	}
	self.contours[0], self.contours[1] = 1, 3
	return self
}

f26_point :: proc(x, y: i32) -> F26_Point {
	return {font_types.F26_Dot6(x), font_types.F26_Dot6(y)}
}

memory_clone :: proc(self: Memory) -> Memory {
	context.allocator = context.temp_allocator
	return {
		cvt = slice.clone(self.cvt),
		storage = slice.clone(self.storage),
		functions = slice.clone(self.functions),
		instructions = slice.clone(self.instructions),
		stack = slice.clone(self.stack),
		twilight = slice.clone(self.twilight),
		twilight_original = slice.clone(self.twilight_original),
		twilight_flags = slice.clone(self.twilight_flags),
		unscaled = slice.clone(self.unscaled),
		points = slice.clone(self.points),
		original = slice.clone(self.original),
		flags = slice.clone(self.flags),
		contours = slice.clone(self.contours),
	}
}

memory_twilight_zone :: proc(self: ^Memory) -> Zone {
	return {
		unscaled = {},
		original = self.twilight_original,
		points = self.twilight,
		flags = self.twilight_flags,
		contours = {},
	}
}

memory_glyph_zone :: proc(self: ^Memory) -> Zone {
	return {
		unscaled = self.unscaled,
		original = self.original,
		points = self.points,
		flags = self.flags,
		contours = self.contours,
	}
}

// An engine that may define functions, as `hint_instance_reconfigure` makes
// it; `ops.txt` also gives it the glyph's zone.
memory_font_engine :: proc(self: ^Memory, code: [3][]u8, config: ^Config, glyph_zone: bool) -> Engine {
	return engine_make(
		len(self.cvt),
		program_state_make(code[0], code[1], code[2], .Font),
		retained_graphics_state_make(config.scale, config.ppem, config.target),
		Definition_State {
			functions = Definition_Map_Writable(self.functions),
			instructions = Definition_Map_Writable(self.instructions),
		},
		Cvt(overlay_slice_make_writable(self.cvt)),
		Storage(overlay_slice_make_writable(self.storage)),
		Value_Stack{values = self.stack, is_pedantic = config.pedantic},
		memory_twilight_zone(self),
		memory_glyph_zone(self) if glyph_zone else Zone{},
		config.axes,
		config.coords,
		config.composite,
		config.cleartype,
	)
}

// An engine that runs a glyph's program over `self` with the definitions, the
// CVT and the storage area of `font`, as `hint_instance_hint` makes it.
memory_glyph_engine :: proc(
	self: ^Memory,
	font: ^Memory,
	code: [3][]u8,
	config: ^Config,
	retained: Retained_Graphics_State,
) -> Engine {
	cvt, cvt_err := overlay_slice_make(font.cvt, self.cvt)
	storage, storage_err := overlay_slice_make(font.storage, self.storage)
	fmt.assertf(cvt_err == nil && storage_err == nil, "the copies have the size of the font's arrays")
	return engine_make(
		len(font.cvt),
		program_state_make(code[0], code[1], code[2], .Glyph),
		retained,
		Definition_State {
			functions = Definition_Map_Shared(font.functions),
			instructions = Definition_Map_Shared(font.instructions),
		},
		Cvt(cvt),
		Storage(storage),
		Value_Stack{values = self.stack, is_pedantic = config.pedantic},
		memory_twilight_zone(self),
		memory_glyph_zone(self),
		config.axes,
		config.coords,
		config.composite,
		config.cleartype,
	)
}

DUMP_WORDS :: 20

// Every part of the engine's state, as `<key>=<value>` words in temp memory.
dump :: proc(e: ^Engine) -> (words: [DUMP_WORDS]string) {
	g := &e.graphics
	count := 0
	b: strings.Builder
	begin :: proc(b: ^strings.Builder, key: string) {
		b^ = strings.builder_make(context.temp_allocator)
		strings.write_string(b, key)
	}
	end :: proc(b: ^strings.Builder, words: ^[DUMP_WORDS]string, count: ^int) {
		words[count^] = strings.to_string(b^)
		count^ += 1
	}
	begin(&b, "stack=")
	ints_text(&b, value_stack_values(&e.value_stack))
	end(&b, &words, &count)
	begin(&b, "at=")
	fmt.sbprintf(&b, "%d;%d;%d", int(e.program.current), e.program.decoder.pc, e.program.call_stack.len)
	end(&b, &words, &count)
	begin(&b, "cvt=")
	cvt := make([]i32, cvt_len(&e.cvt), context.temp_allocator)
	for &value, i in cvt {
		entry, err := cvt_get(&e.cvt, i)
		fmt.assertf(err == nil, "%v", err)
		value = i32(entry)
	}
	ints_text(&b, cvt)
	end(&b, &words, &count)
	begin(&b, "storage=")
	storage := make([dynamic]i32, context.temp_allocator)
	for {
		value, err := storage_get(&e.storage, len(storage))
		if err != nil {
			break
		}
		append(&storage, value)
	}
	ints_text(&b, storage[:])
	end(&b, &words, &count)
	begin(&b, "functions=")
	definitions_text(&b, &e.definitions.functions)
	end(&b, &words, &count)
	begin(&b, "instructions=")
	definitions_text(&b, &e.definitions.instructions)
	end(&b, &words, &count)
	begin(&b, "budget=")
	budget := &e.work_budget
	fmt.sbprintf(&b, "%d;%d;%d;%d", budget.loop_limit, budget.backward_jumps, budget.loop_calls, budget.skipped)
	end(&b, &words, &count)
	begin(&b, "vectors=")
	for v in ([?]font_types.Point(i32){g.proj_vector, g.dual_proj_vector, g.freedom_vector}) {
		fmt.sbprintf(&b, "%d,%d;", v.x, v.y)
	}
	fmt.sbprintf(&b, "%d;%d;%d;%d", int(g.proj_axis), int(g.dual_proj_axis), int(g.freedom_axis), g.fdotp)
	end(&b, &words, &count)
	begin(&b, "round=")
	round_state := &g.round_state
	fmt.sbprintf(
		&b,
		"%d;%d;%d;%d",
		int(round_state.mode),
		round_state.threshold,
		round_state.phase,
		round_state.period,
	)
	end(&b, &words, &count)
	begin(&b, "rp=")
	fmt.sbprintf(&b, "%d;%d;%d", g.rp0, g.rp1, g.rp2)
	end(&b, &words, &count)
	begin(&b, "zp=")
	fmt.sbprintf(&b, "%d;%d;%d", int(g.zp0), int(g.zp1), int(g.zp2))
	end(&b, &words, &count)
	begin(&b, "loop=")
	fmt.sbprintf(&b, "%d", g.loop_counter)
	end(&b, &words, &count)
	begin(&b, "modes=")
	fmt.sbprintf(
		&b,
		"%d;%d;%d;%d;%d",
		int(g.is_composite),
		int(g.backward_compatibility),
		int(g.is_pedantic),
		int(g.did_iup_x),
		int(g.did_iup_y),
	)
	end(&b, &words, &count)
	begin(&b, "retained=")
	fmt.sbprintf(
		&b,
		"%d;%d;%d;%d;%d;%d;%d;%d;%d;%d;%d;%d;%d;%d",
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
	)
	end(&b, &words, &count)
	names := [Zone_Pointer]string {
		.Twilight = "twilight",
		.Glyph    = "glyph",
	}
	for name, pointer in names {
		zone := &g.zones[pointer]
		begin(&b, name)
		strings.write_byte(&b, '=')
		points_text(&b, zone.points)
		end(&b, &words, &count)
		begin(&b, name)
		strings.write_string(&b, "_original=")
		points_text(&b, zone.original)
		end(&b, &words, &count)
		begin(&b, name)
		strings.write_string(&b, "_flags=")
		flags_text(&b, zone.flags)
		end(&b, &words, &count)
	}
	fmt.assertf(count == DUMP_WORDS, "%d words", count)
	return
}

// The result of a run and the words of the state it changed.
step_text :: proc(b: ^strings.Builder, e: ^Engine, before: [DUMP_WORDS]string, err: Maybe(read_fonts.Hint_Error)) {
	strings.write_string(b, result_text(err))
	for after, i in dump(e) {
		if after != before[i] {
			strings.write_byte(b, ' ')
			strings.write_string(b, after)
		}
	}
}

// ---- ops.txt and opcodes.txt ----

// `<code> <stack> <words>..`: runs the code as the current program, whichever
// it is, from the state the words set.
eval_op :: proc(words: []string) -> string {
	code := arg_code(words[0])
	config := config_default()
	state := make([dynamic]string, context.temp_allocator)
	for word in words[2:] {
		if !config_set(&config, word) {
			append(&state, word)
		}
	}
	memory := memory_make(16)
	e := memory_font_engine(&memory, {code, code, code}, &config, true)
	e.graphics.is_pedantic = config.pedantic
	for word in state {
		engine_set(&e, word)
	}
	graphics_state_update_projection_state(&e.graphics)
	for value in arg_i32s(words[1]) {
		err := value_stack_push(&e.value_stack, value)
		fmt.assertf(err == nil, "%v", err)
	}
	before := dump(&e)
	err := engine_run(&e)
	b := strings.builder_make(context.temp_allocator)
	step_text(&b, &e, before, err)
	return strings.to_string(b)
}

// Applies one of the oracle's `random_state` words.
engine_set :: proc(e: ^Engine, word: string) {
	g := &e.graphics
	eq := strings.index_byte(word, '=')
	key, value := word[:eq], word[eq + 1:]
	if key == "vectors" {
		vectors: [3]font_types.Point(i32)
		for p, i in strings.split(value, ";", context.temp_allocator) {
			comma := strings.index_byte(p, ',')
			vectors[i] = {arg_i32(p[:comma]), arg_i32(p[comma + 1:])}
		}
		g.proj_vector, g.dual_proj_vector, g.freedom_vector = vectors[0], vectors[1], vectors[2]
		return
	}
	v := arg_i32s(value)
	switch key {
	case "program":
		e.program.initial = read_fonts.Program(v[0])
		e.program.current = read_fonts.Program(v[0])
	case "zp":
		g.zp0, g.zp1, g.zp2 = Zone_Pointer(v[0]), Zone_Pointer(v[1]), Zone_Pointer(v[2])
	case "round":
		g.round_state = Round_State {
			mode      = Round_Mode(v[0]),
			threshold = v[1],
			phase     = v[2],
			period    = v[3],
		}
	case "backward":
		g.backward_compatibility = v[0] != 0
	case "iup":
		g.did_iup_x, g.did_iup_y = v[0] != 0, v[1] != 0
	case "delta":
		g.delta_base, g.delta_shift = u16(v[0]), u16(v[1])
	case "transform":
		g.is_rotated, g.is_stretched = v[0] != 0, v[1] != 0
	case:
		fmt.panicf("%s", word)
	}
}

// ---- programs.txt ----

// `<fpgm> <prep> <glyph program> <words>..`: runs the three programs as
// `hint_instance_reconfigure` and `hint_instance_hint` do.
eval_program :: proc(words: []string) -> string {
	code := [3][]u8{arg_code(words[0]), arg_code(words[1]), arg_code(words[2])}
	config := config_default()
	for word in words[3:] {
		known := config_set(&config, word)
		fmt.assertf(known, "%s", word)
	}
	memory := memory_make(32)
	b := strings.builder_make(context.temp_allocator)
	e := memory_font_engine(&memory, code, &config, false)
	for program in ([?]read_fonts.Program{.Font, .Control_Value}) {
		before := dump(&e)
		err := engine_run_program(&e, program, config.pedantic)
		step_text(&b, &e, before, err)
		strings.write_string(&b, " | ")
	}
	font := memory_clone(memory)
	kept := memory_clone(memory)
	retained := e.graphics.retained
	if config.instruct != 0 {
		retained.instruct_control = config.instruct
		retained.delta_base = 5
	}
	glyph := memory_glyph_engine(&memory, &font, code, &config, retained)
	before := dump(&glyph)
	err := engine_run_program(&glyph, .Glyph, config.pedantic)
	step_text(&b, &glyph, before, err)
	// A glyph program writes to its copies only.
	unchanged := slice.equal(font.cvt, kept.cvt) && slice.equal(font.storage, kept.storage)
	fmt.assertf(unchanged, "%s changed the font's CVT or storage area", words[2])
	return strings.to_string(b)
}

// ---- fonts.txt ----

// The engine of a font at one configuration, between its lines.
Font_Run :: struct {
	code:     [3][]u8,
	config:   Config,
	memory:   Memory,
	engine:   Engine,
	retained: Retained_Graphics_State,
}

// `<ppem> <scale> <target> <mode> <pedantic> fpgm|prep|<glyph>`: the result and
// the hash of the state. The lines of one configuration follow each other,
// `fpgm` first.
eval_font :: proc(run: ^Font_Run, data: []u8, words: []string) -> string {
	font, font_err := read_fonts.font_ref_make(data)
	fmt.assertf(font_err == nil, "%v", font_err)
	pedantic := words[4] == "1"
	what := words[5]
	switch what {
	case "fpgm":
		run^ = {}
		font_run_start(run, &font, words)
		run.engine = memory_font_engine(&run.memory, run.code, &run.config, false)
		err := engine_run_program(&run.engine, .Font, pedantic)
		return fmt.tprintf("%s %016x", result_text(err), dump_hash(&run.engine, true))
	case "prep":
		err := engine_run_program(&run.engine, .Control_Value, pedantic)
		run.retained = run.engine.graphics.retained
		return fmt.tprintf("%s %016x", result_text(err), dump_hash(&run.engine, true))
	}
	loca, loca_err := read_fonts.table_provider_loca(&font, nil)
	glyf, glyf_err := read_fonts.table_provider_glyf(&font)
	fmt.assertf(loca_err == nil && glyf_err == nil, "loca %v, glyf %v", loca_err, glyf_err)
	found, glyph_err := read_fonts.loca_get_glyf(&loca, font_types.Glyph_Id(u32(arg_i32(what))), &glyf)
	fmt.assertf(glyph_err == nil, "glyph %s: %v", what, glyph_err)
	outline, has_outline := found.?
	glyph, simple := outline.(read_fonts.Simple_Glyph)
	fmt.assertf(has_outline && simple, "glyph %s is not simple", what)

	memory := memory_clone(run.memory)
	n := read_fonts.simple_glyph_num_points(&glyph)
	memory.unscaled = make([]font_types.Point(i32), n + 4, context.temp_allocator)
	memory.flags = make([]read_fonts.Point_Flags, n + 4, context.temp_allocator)
	read_err := read_fonts.simple_glyph_read_points_fast(&glyph, memory.unscaled[:n], memory.flags[:n])
	fmt.assertf(read_err == nil, "glyph %s: %v", what, read_err)
	// Phantom points.
	memory.unscaled[n + 1] = {600, 0}
	memory.unscaled[n + 2] = {0, 800}
	memory.unscaled[n + 3] = {0, -200}
	memory.points = make([]F26_Point, n + 4, context.temp_allocator)
	for p, i in memory.unscaled {
		memory.points[i] = f26_point(mul(p.x, run.config.scale), mul(p.y, run.config.scale))
	}
	memory.original = slice.clone(memory.points, context.temp_allocator)
	ends := read_fonts.simple_glyph_end_pts_of_contours(&glyph)
	memory.contours = make([]u16, len(ends), context.temp_allocator)
	for end, i in ends {
		memory.contours[i] = font_types.big_endian_get(end)
	}
	code := [3][]u8{run.code[0], run.code[1], read_fonts.simple_glyph_instructions(&glyph)}
	e := memory_glyph_engine(&memory, &run.memory, code, &run.config, run.retained)
	err := engine_run_program(&e, .Glyph, pedantic)
	return fmt.tprintf("%s %016x", result_text(err), dump_hash(&e, false))
}

// Reads the programs, the limits and the scaled CVT, as `hint_instance_setup`
// does without `cvar`.
font_run_start :: proc(run: ^Font_Run, font: ^read_fonts.Font_Ref, words: []string) {
	context.allocator = context.temp_allocator
	run.config = config_default()
	run.config.ppem = arg_i32(words[0])
	run.config.scale = arg_i32(words[1])
	run.config.target = arg_target(words[2])
	run.config.cleartype.mode = Clear_Type(arg_i32(words[3]))
	run.config.pedantic = words[4] == "1"
	if fpgm, err := read_fonts.table_provider_fpgm(font); err == nil {
		run.code[0] = fpgm
	}
	if prep, err := read_fonts.table_provider_prep(font); err == nil {
		run.code[1] = prep
	}
	maxp, maxp_err := read_fonts.table_provider_selected_maxp(font)
	fmt.assertf(maxp_err == nil, "%v", maxp_err)
	run.memory.storage = make([]i32, read_fonts.selected_maxp_max_storage(&maxp) or_else 0)
	run.memory.functions = make([]Definition, read_fonts.selected_maxp_max_function_defs(&maxp) or_else 0)
	run.memory.instructions = make([]Definition, read_fonts.selected_maxp_max_instruction_defs(&maxp) or_else 0)
	run.memory.stack = make([]i32, int(read_fonts.selected_maxp_max_stack_elements(&maxp) or_else 0) + 32)
	twilight := int(read_fonts.selected_maxp_max_twilight_points(&maxp) or_else 0) + 4
	run.memory.twilight = make([]F26_Point, twilight)
	run.memory.twilight_original = make([]F26_Point, twilight)
	run.memory.twilight_flags = make([]read_fonts.Point_Flags, twilight)
	cvt, _ := read_fonts.table_provider_cvt(font)
	run.memory.cvt = make([]i32, len(cvt))
	scale := font_types.Fixed(run.config.scale >> 6)
	for value, i in cvt {
		entry := font_types.Fixed(i32(font_types.big_endian_get(value)) * 64)
		run.memory.cvt[i] = i32(font_types.fixed_mul(entry, scale))
	}
}

// FNV-1a 64 of the state's words, joined with spaces.
dump_hash :: proc(e: ^Engine, definitions: bool) -> u64 {
	h := u64(0xcbf29ce484222325)
	first := true
	for word in dump(e) {
		if !definitions && (strings.has_prefix(word, "functions=") || strings.has_prefix(word, "instructions=")) {
			continue
		}
		if !first {
			h = (h ~ u64(' ')) * 0x100000001b3
		}
		first = false
		for i in 0 ..< len(word) {
			h = (h ~ u64(word[i])) * 0x100000001b3
		}
	}
	return h
}
