#+test
#+private file
package mln_third_party_skrifa

// These compare what the hinter holds and draws with the oracle, over the fonts
// and options below, which mirror `FONTS` and `CONFIGS` of the oracle
// (testdata/glyf-engine-04/README.md).

import "core:fmt"
import "core:hash"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// A font of draws.txt.
Draw_Font :: struct {
	name:   string,
	// Relative to mln-rs's root, or absolute for a macOS font.
	path:   string,
	// Lowercase hex of a macOS font's SHA-256, else empty.
	sha256: string,
	// Bytes to write over the file's, and where.
	start:  int,
	bytes:  string,
	// Draw every `step`th glyph.
	step:   u32,
	// The `wght` to draw at, else the default location.
	weight: Maybe(f32),
}

TINOS :: "third_party/read_fonts/testdata/model-font-01/fonts/tinos_subset.ttf"
CVAR :: "third_party/skrifa/testdata/fonts/cvar.ttf"
FIXTURES :: "crates/core/engine/tests/fixtures/"

draw_fonts := [?]Draw_Font {
	{name = "tinos", path = TINOS, step = 1},
	{name = "cousine", path = "third_party/skrifa/testdata/fonts/cousine_hint_subset.ttf", step = 1},
	{name = "tthint", path = "third_party/skrifa/testdata/fonts/tthint_subset.ttf", step = 1},
	{name = "cvar", path = CVAR, step = 1},
	{name = "cvar-700", path = CVAR, step = 1, weight = 700.0},
	{name = "ahem", path = "third_party/read_fonts/testdata/model-font-01/fonts/ahem.ttf", step = 17},
	{name = "fraction", path = FIXTURES + "fraction.ttf", step = 1},
	{name = "mac-roman", path = FIXTURES + "mac-roman.ttf", step = 1},
	{name = "serbian-forms", path = FIXTURES + "serbian-forms.ttf", step = 1},
	{name = "unpositioned-marks", path = FIXTURES + "unpositioned-marks.ttf", step = 1},
	{name = "khmer", path = FIXTURES + "khmer.ttf", step = 1},
	// No TrueType tables at all: no host for the hinter's tables.
	{name = "no-sfnt", path = "third_party/read_fonts/testdata/type1-01/notoserif-regular.subset.pfa", step = 1},
	// `maxp` version 0.5 in a CFF font: every limit is its default.
	{name = "cjk", path = FIXTURES + "cjk-400.otf", step = 1},
	// MIRP with an empty stack in `fpgm`, CALL with an empty stack in `prep`.
	{
		name = "damaged-fpgm",
		path = FIXTURES + "fraction.ttf",
		start = 1796,
		bytes = "\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff",
		step = 1,
	},
	{
		name = "damaged-prep",
		path = FIXTURES + "mac-roman.ttf",
		start = 4204,
		bytes = "\x2b\x2b\x2b\x2b\x2b\x2b\x2b\x2b",
		step = 1,
	},
	// A control value program that turns hinting off: PUSHB[1] 1 1 INSTCTRL,
	// then FLIPON.
	{
		name = "unhinting-prep",
		path = FIXTURES + "khmer.ttf",
		start = 1692,
		bytes = "\xb1\x01\x01\x8e\x4d\x4d\x4d",
		step = 1,
	},
	// Glyph programs that fail: CLEAR then POP in the program of glyph 5, and
	// an unassigned opcode in that of glyph 2.
	{name = "damaged-glyph-pop", path = TINOS, start = 1471, bytes = "\x22\x21", step = 1},
	{name = "damaged-glyph-opcode", path = TINOS, start = 570, bytes = "\x7b\x7b\x7b\x7b", step = 1},
	{
		name = "system-geneva",
		path = "/System/Library/Fonts/Geneva.ttf",
		sha256 = "dee335fb5951cd4793e2cc6640061460d5531df578e6e987d444ffa7be4b4496",
		step = 61,
	},
	{
		name = "system-arial",
		path = "/System/Library/Fonts/Supplemental/Arial.ttf",
		sha256 = "525979822591a3447cfc49d943d6f7683508e25543407871c0ed8fed05fd2bd9",
		step = 61,
	},
	{
		name = "system-tahoma",
		path = "/System/Library/Fonts/Supplemental/Tahoma.ttf",
		sha256 = "359413e76969fc8a03e0acf91b355a98bb13c42472614e54bff5c8e4f4817fbb",
		step = 61,
	},
	// What `prep` leaves for a glyph program: twilight points that moved and
	// were touched, storage, CVT entries, a function and an instruction the
	// font defines.
	{name = "synth-programs", path = "third_party/skrifa/testdata/glyf-engine-04/fonts/synth-programs.ttf", step = 1},
}

// A size and options each font is drawn with.
Draw_Config :: struct {
	ppem:                                                             f32,
	target:                                                           Raster_Target,
	classic_cleartype, symmetric_rendering, linear_metrics, pedantic: bool,
}

draw_configs := [?]Draw_Config {
	{24.0, .Normal, false, true, false, false},
	{9.0, .Normal, false, true, false, true},
	{12.5, .Mono, true, true, false, false},
	{13.0, .Mono, false, true, false, true},
	{16.0, .Lcd, false, false, false, false},
	{17.0, .Normal, true, true, false, true},
	{11.0, .Vertical_Lcd, false, true, true, false},
	{10.0, .Light, true, false, true, false},
}

// Records a path as the oracle's `Recorder` does: a line per command, with
// coordinates as the hex digits of their IEEE bits.
Recorder :: struct {
	path_sink: read_fonts.Path_Sink,
	text:      strings.Builder,
}

@(rodata)
recorder_vtable := read_fonts.Path_Sink_VTable {
	move_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		recorder_command(sink, 'M', {x, y})
	},
	line_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		recorder_command(sink, 'L', {x, y})
	},
	quad_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, x, y: f32) {
		recorder_command(sink, 'Q', {cx0, cy0, x, y})
	},
	curve_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		recorder_command(sink, 'C', {cx0, cy0, cx1, cy1, x, y})
	},
	close = proc(sink: ^read_fonts.Path_Sink) {
		recorder_command(sink, 'Z', {})
	},
}

recorder_command :: proc(sink: ^read_fonts.Path_Sink, op: byte, values: []f32) {
	self := container_of(sink, Recorder, "path_sink")
	strings.write_byte(&self.text, op)
	for value in values {
		fmt.sbprintf(&self.text, " %08x", transmute(u32)value)
	}
	strings.write_byte(&self.text, '\n')
}

maybe_f32_text :: proc(value: Maybe(f32)) -> string {
	if v, ok := value.?; ok {
		return fmt.tprintf("%08x", transmute(u32)v)
	}
	return "none"
}

// `[<the error's Display>]`, or `ok`.
error_text :: proc(err: Scale_Error) -> string {
	if err == nil {
		return "ok"
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	scale_error_format(&b, err)
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

// The bytes of a font (free them with `delete`), or `ok = false` for a macOS
// font that is missing or whose hash differs from the recorded one. Another
// file that can't be read fails the test.
draw_font_read :: proc(t: ^testing.T, entry: Draw_Font) -> (data: []u8, ok: bool) {
	if entry.sha256 == "" {
		THIRD_PARTY :: "third_party/"
		if strings.has_prefix(entry.path, THIRD_PARTY) {
			path := testkit.package_file(
				strings.concatenate({"../", entry.path[len(THIRD_PARTY):]}, context.temp_allocator),
			)
			err: os.Error
			data, err = os.read_entire_file(path, context.allocator)
			testing.expectf(t, err == nil, "could not read %s: %v", path, err) or_return
		} else {
			data = testkit.read_crate_file(t, "", entry.path) or_return
		}
		copy(data[entry.start:], entry.bytes)
		return data, true
	}
	err: os.Error
	data, err = os.read_entire_file(entry.path, context.allocator)
	if err != nil {
		log.infof("skipping %s: %s", entry.path, os.error_string(err))
		return nil, false
	}
	actual := testkit.sha256_hex(data)
	if actual != entry.sha256 {
		log.infof("skipping %s: SHA-256 %s, recorded %s", entry.path, actual, entry.sha256)
		delete(data)
		return nil, false
	}
	return data, true
}

// `prefer_interpreter`, then what `hint_tables` reads.
tables_text :: proc(font: ^read_fonts.Font) -> string {
	tables := hint_tables(read_fonts.font_tables(font))
	return fmt.tprintf(
		"prefer=%v fpgm=%d prep=%d cvt=%d cvar=%v functions=%d instructions=%d twilight=%d stack=%d storage=%d axes=%d",
		prefer_interpreter(read_fonts.font_tables(font)),
		len(tables.fpgm),
		len(tables.prep),
		len(tables.cvt),
		tables.cvar != nil,
		tables.max_function_defs,
		tables.max_instruction_defs,
		tables.max_twilight_points,
		tables.max_stack_elements,
		tables.max_storage,
		tables.axis_count,
	)
}

// Reconfigures the hinter and writes the result and what it then says.
config_text :: proc(hinter: ^True_Type_Hinter, font: ^read_fonts.Font, config: Draw_Config) -> string {
	options := hint_options_with_engine(.Interpreter)
	options.target = config.target
	options.classic_cleartype = config.classic_cleartype
	options.symmetric_rendering = config.symmetric_rendering
	options.preserve_linear_metrics = config.linear_metrics
	options.pedantic = config.pedantic
	err := true_type_hinter_reconfigure(hinter, font, config.ppem, options)
	hdmx := "none"
	if range, ok := hinter.hdmx_widths.?; ok {
		hdmx = fmt.tprintf("%d..%d", range.start, range.end)
	}
	lengths := hinter.scratch_lengths
	return fmt.tprintf(
		"config %08x %d %d%d%d%d %s enabled=%v unhinted_ppem=%s ppem=%s hdmx=%s scratch=%d;%d;%d;%d",
		transmute(u32)config.ppem,
		int(config.target),
		int(config.classic_cleartype),
		int(config.symmetric_rendering),
		int(config.linear_metrics),
		int(config.pedantic),
		error_text(err),
		true_type_hinter_is_enabled(hinter),
		maybe_f32_text(true_type_hinter_program_unhinted_ppem(hinter)),
		maybe_f32_text(hinter.ppem),
		hdmx,
		lengths.stack,
		lengths.cvt,
		lengths.storage,
		lengths.twilight,
	)
}

draw_text :: proc(hinter: ^True_Type_Hinter, outline: ^read_fonts.Glyf_Glyph, memory: Maybe([]u8)) -> string {
	recorder := Recorder {
		path_sink = {vtable = &recorder_vtable},
		text = strings.builder_make(context.temp_allocator),
	}
	metrics, err := true_type_hinter_draw(hinter, outline, memory, &recorder.path_sink)
	if err != nil {
		return error_text(err)
	}
	path := strings.to_string(recorder.text)
	return fmt.tprintf(
		"ok %s %s %v %s %d %016x",
		maybe_f32_text(metrics.h_advance),
		maybe_f32_text(metrics.x_bearing),
		metrics.has_overlaps,
		read_fonts.dropout_control_debug_names[metrics.dropout_control],
		len(path),
		hash.fnv64a(transmute([]u8)path),
	)
}

// One hinter per font, reconfigured from one of its `config` lines to the next,
// holds and draws what the oracle's does. The lines of a macOS font that is not
// the recorded one are skipped.
@(test)
port__scaler__truetype__hinter_draws_the_corpus_as_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/glyf-engine-04/draws.txt")
	golden, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	defer delete(golden)
	rest := string(golden)
	for entry in draw_fonts {
		// The font's lines: from its `font` line to the next one.
		if !testing.expectf(
			t,
			strings.has_prefix(rest, fmt.tprintf("font %s ", entry.name)),
			"draws.txt does not go on with %s",
			entry.name,
		) {
			return
		}
		end := strings.index(rest, "\nfont ")
		block := rest if end < 0 else rest[:end + 1]
		rest = "" if end < 0 else rest[end + 1:]
		if data, ok := draw_font_read(t, entry); ok {
			defer delete(data)
			compare_font(t, entry, data, strings.trim_suffix(block, "\n"))
		}
		free_all(context.temp_allocator)
	}
	testing.expect(t, rest == "", "draws.txt has fonts this test does not know")
}

// Compares what the hinter does with a font with the lines of its block, or with
// the digest that a macOS font's block has in their place:
// `font <name> sha256:<hex>`.
compare_font :: proc(t: ^testing.T, entry: Draw_Font, data: []u8, block: string) {
	MAX_REPORTED :: 5
	Lines :: struct {
		t:        ^testing.T,
		name:     string,
		expected: []string,
		next:     int,
		differ:   int,
		// The lines, where the block has their digest.
		text:     strings.Builder,
		digest:   string,
	}
	lines := Lines {
		t        = t,
		name     = entry.name,
		expected = strings.split(block, "\n", context.temp_allocator),
		text     = strings.builder_make(),
	}
	defer strings.builder_destroy(&lines.text)
	digest_prefix := fmt.tprintf("font %s sha256:", entry.name)
	if strings.has_prefix(block, digest_prefix) {
		lines.digest = block[len(digest_prefix):]
	}
	line :: proc(lines: ^Lines, got: string) {
		if lines.digest != "" {
			strings.write_string(&lines.text, got)
			strings.write_byte(&lines.text, '\n')
			return
		}
		expected := lines.next < len(lines.expected) ? lines.expected[lines.next] : "<end>"
		lines.next += 1
		if got != expected {
			lines.differ += 1
			if lines.differ <= MAX_REPORTED {
				testing.expectf(
					lines.t,
					false,
					"%s, line %d of its block: got %s, expected %s",
					lines.name,
					lines.next,
					got,
					expected,
				)
			}
		}
	}
	font, font_ok := read_fonts.font_make(read_fonts.source_from_blob(data), 0)
	if !testing.expectf(t, font_ok, "%s holds no font", entry.name) {
		return
	}
	defer read_fonts.font_destroy(&font)
	if weight, ok := entry.weight.?; ok {
		builder := read_fonts.instance_builder_variations(
			read_fonts.font_instance_builder(&font),
			[]read_fonts.Variation{read_fonts.variation_from_string("wght", weight)},
		)
		varied := read_fonts.instance_builder_build(builder)
		read_fonts.font_destroy(&font)
		font = varied
	}
	line(&lines, fmt.tprintf("font %s %s", entry.name, tables_text(&font)))
	hinter := true_type_hinter_default()
	defer true_type_hinter_destroy(hinter)
	outlines := read_fonts.font_outline_glyphs(&font)
	for config in draw_configs {
		line(&lines, config_text(hinter, &font, config))
		// A hinter that was never configured, or is not enabled, still draws
		// what it is asked to.
		for gid := u32(0); gid < read_fonts.font_num_glyphs(&font); gid += entry.step {
			outline := read_fonts.outline_glyphs_get(&outlines, font_types.Glyph_Id(gid)) or_continue
			glyph := (&outline.(read_fonts.Glyf_Glyph)) or_continue
			size := true_type_hinter_required_memory_size(hinter, glyph)
			line(&lines, fmt.tprintf("%d %d %s", gid, size, draw_text(hinter, glyph, nil)))
			// Into the caller's memory: enough, half and none of it.
			if gid % 4 == 0 {
				for len_ in ([?]int{size, size / 2, 0}) {
					memory := make([]u8, len_)
					defer delete(memory)
					line(&lines, fmt.tprintf("%d in %d %s", gid, len_, draw_text(hinter, glyph, memory)))
				}
			}
		}
	}
	if lines.digest != "" {
		name := fmt.tprintf("skrifa/%s.draws.txt", entry.name)
		testkit.expect_sha256(t, name, lines.digest, strings.to_string(lines.text))
		return
	}
	testing.expectf(
		t,
		lines.differ == 0 && lines.next == len(lines.expected),
		"%s: %d of %d lines differ, %d expected",
		entry.name,
		lines.differ,
		lines.next,
		len(lines.expected),
	)
}
