#+test
#+private file
package mln_third_party_skrifa

// Golden tests of the automatic hinter's metrics. The oracle that wrote the
// goldens with skrifa 0.49.0 (testdata/autohint-metrics-08/README.md) has the
// same inputs, in the same order, and the same text.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

GOLDEN_DIR :: "testdata/autohint-metrics-08/"

// A font of the corpus: the name golden rows use, and its path from the
// directory `dir` (empty for a path from this package).
Golden_Font :: struct {
	name: string,
	dir:  string,
	path: string,
}

ENGINE :: "crates/core/engine"
RENDER_TEST :: "tools/render-test"

@(rodata)
corpus := [?]Golden_Font {
	{"hebrew", "", METRICS_TEST_HEBREW},
	{"tc", "", METRICS_TEST_TC},
	{"shaping", "", METRICS_TEST_SHAPING},
	{"cantarell", "", METRICS_TEST_CANTARELL},
	{"tinos", "", "../read_fonts/testdata/model-font-01/fonts/tinos_subset.ttf"},
	{"vazirmatn", "", "../read_fonts/testdata/model-font-01/fonts/vazirmatn_var_trimmed.ttf"},
	{"symbol", "", "../read_fonts/testdata/model-charmap-01/fonts/cmap4_symbol_pua.ttf"},
	{"type1", "", "../read_fonts/testdata/type1-01/notoserif-regular.subset.pfb"},
	{"cjk-100", ENGINE, "tests/fixtures/cjk-100.otf"},
	{"cjk-400", ENGINE, "tests/fixtures/cjk-400.otf"},
	{"cjk-vf", ENGINE, "tests/fixtures/cjk-vf.otf"},
	{"fraction", ENGINE, "tests/fixtures/fraction.ttf"},
	{"khmer", ENGINE, "tests/fixtures/khmer.ttf"},
	{"mac-roman", ENGINE, "tests/fixtures/mac-roman.ttf"},
	{"serbian-forms", ENGINE, "tests/fixtures/serbian-forms.ttf"},
	{"unpositioned-marks", ENGINE, "tests/fixtures/unpositioned-marks.ttf"},
	{"noto-sans-devanagari", RENDER_TEST, "testdata/assets/glyphs/Noto Sans Regular/devanagari.ttf"},
	{"noto-sans-khmer", RENDER_TEST, "testdata/assets/glyphs/Noto Sans Regular/khmer.ttf"},
	{"noto-sans-myanmar", RENDER_TEST, "testdata/assets/glyphs/Noto Sans Regular/myanmar.ttf"},
}

// The size that a map draws glyphs at, and one at which more blue zones are
// active.
PPEMS :: [2]f32{24, 11}

// Splitmix64, the source of the synthesized inputs.
Rng :: struct {
	state: u64,
}

rng_next :: proc(rng: ^Rng) -> u64 {
	rng.state += 0x9E37_79B9_7F4A_7C15
	z := rng.state
	z = (z ~ (z >> 30)) * 0xBF58_476D_1CE4_E5B9
	z = (z ~ (z >> 27)) * 0x94D0_49BB_1331_11EB
	return z ~ (z >> 31)
}

// A value of `low..=high`.
rng_range :: proc(rng: ^Rng, low, high: i32) -> i32 {
	return low + i32(rng_next(rng) % u64(high - low + 1))
}

write_ints :: proc(out: ^strings.Builder, values: []i32) {
	strings.write_byte(out, '[')
	for value, i in values {
		if i != 0 {
			strings.write_byte(out, ' ')
		}
		fmt.sbprintf(out, "%d", value)
	}
	strings.write_byte(out, ']')
}

write_width_metrics :: proc(out: ^strings.Builder, m: Width_Metrics) {
	fmt.sbprintf(out, "%d %d %d ", m.edge_distance_threshold, m.standard_width, int(m.is_extra_light))
}

write_unscaled_axis :: proc(out: ^strings.Builder, axis: ^Unscaled_Axis_Metrics) {
	fmt.sbprintf(out, "u%d ", int(axis.dim))
	write_width_metrics(out, axis.width_metrics)
	write_ints(out, axis.widths[:])
	for b in axis.blues {
		fmt.sbprintf(out, " (%d %d %d %d %d)", b.position, b.overshoot, b.ascender, b.descender, transmute(u16)b.zones)
	}
	strings.write_byte(out, '\n')
}

write_scale :: proc(out: ^strings.Builder, scale: Scale) {
	fmt.sbprintf(
		out,
		"scale %d %d %d %d %d %08x %d\n",
		transmute(u32)scale.flags,
		scale.x_scale,
		scale.y_scale,
		scale.x_delta,
		scale.y_delta,
		transmute(u32)scale.size,
		scale.units_per_em,
	)
}

write_scaled :: proc(out: ^strings.Builder, metrics: ^Scaled_Style_Metrics) {
	write_scale(out, metrics.scale)
	for &axis in metrics.axes {
		fmt.sbprintf(out, "s%d %d %d ", int(axis.dim), axis.scale, axis.delta)
		write_width_metrics(out, axis.width_metrics)
		strings.write_byte(out, '[')
		for w, i in axis.widths {
			if i != 0 {
				strings.write_byte(out, ' ')
			}
			fmt.sbprintf(out, "%d/%d", w.scaled, w.fitted)
		}
		strings.write_byte(out, ']')
		for b in axis.blues {
			fmt.sbprintf(
				out,
				" (%d/%d %d/%d %d %d)",
				b.position.scaled,
				b.position.fitted,
				b.overshoot.scaled,
				b.overshoot.fitted,
				transmute(u16)b.zones,
				int(b.is_active),
			)
		}
		strings.write_byte(out, '\n')
	}
}

is_measured :: proc(metrics: ^Unscaled_Style_Metrics) -> bool {
	for axis in metrics.axes {
		if len(axis.widths) != 0 || len(axis.blues) != 0 {
			return true
		}
	}
	return false
}

// The text after a row's `style <index> <label> `.
write_unscaled :: proc(out: ^strings.Builder, metrics: ^Unscaled_Style_Metrics) {
	fmt.sbprintf(out, "%d %d", metrics.class_ix, int(metrics.digits_have_same_width))
	if is_measured(metrics) {
		strings.write_byte(out, '\n')
		for &axis in metrics.axes {
			write_unscaled_axis(out, &axis)
		}
	} else {
		// Only the derived widths, which the units per em decide.
		fmt.sbprintf(
			out,
			" unmeasured %d %d\n",
			metrics.axes[0].width_metrics.standard_width,
			metrics.axes[1].width_metrics.standard_width,
		)
	}
}

QUIRKS_LABELS :: [Quirks_Mode]string {
	.Jit = "jit",
	.Aot = "aot",
}

// Compares `actual` with the golden `name`, failing the test at the first
// line that differs.
golden_expect :: proc(t: ^testing.T, name: string, actual: string, loc := #caller_location) {
	path := testkit.package_file(strings.concatenate({GOLDEN_DIR, name}, context.temp_allocator))
	want_bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return
	}
	defer delete(want_bytes)
	want := string(want_bytes)
	if want == actual {
		return
	}
	want_rest, got_rest := want, actual
	line := 1
	for {
		w, w_ok := strings.split_lines_iterator(&want_rest)
		g, g_ok := strings.split_lines_iterator(&got_rest)
		if !w_ok && !g_ok {
			break
		}
		if w_ok != g_ok || w != g {
			testing.expectf(
				t,
				false,
				"%s: line %d differs\n  want: %s\n  got:  %s",
				name,
				line,
				w if w_ok else "<end>",
				g if g_ok else "<end>",
				loc = loc,
			)
			return
		}
		line += 1
	}
	testing.expectf(t, false, "%s: differs in its final newline", name, loc = loc)
}

// The metrics of every style of `font`, for both hinters (the ahead of time
// one only where it differs), and, where something was measured, scaled to
// each of `PPEMS`.
write_font_metrics :: proc(out: ^strings.Builder, name, instance: string, font: ^read_fonts.Font) {
	font_context := font_context_make(font, read_fonts.font_outline_glyphs(font))
	context_ := &font_context.autohint_context
	shaper := shaper_make(context_, .Best_Effort)
	units_per_em := autohint_context_units_per_em(context_)
	fmt.sbprintf(out, "font %s %s %d %d\n", name, instance, units_per_em, int(autohint_context_is_symbol(context_)))
	labels := QUIRKS_LABELS
	for &class, class_ix in style_classes {
		texts: [Quirks_Mode]strings.Builder
		for &text in texts {
			text = strings.builder_make()
		}
		defer for &text in texts {
			strings.builder_destroy(&text)
		}
		for quirks in Quirks_Mode {
			metrics := compute_unscaled_style_metrics(&shaper, &class, quirks)
			defer unscaled_style_metrics_destroy(&metrics)
			write_unscaled(&texts[quirks], &metrics)
			text := strings.to_string(texts[quirks])
			if quirks == .Aot && text == strings.to_string(texts[.Jit]) {
				continue
			}
			fmt.sbprintf(out, "style %d %s %s", class_ix, labels[quirks], text)
			if !is_measured(&metrics) {
				continue
			}
			for ppem in PPEMS {
				scale := scale_make(
					ppem,
					units_per_em,
					autohint_context_style(context_),
					target_default(),
					unscaled_style_metrics_style_class(&metrics).script.group,
				)
				scaled := scale_style_metrics(&metrics, scale, quirks)
				defer scaled_style_metrics_destroy(&scaled)
				write_scaled(out, &scaled)
			}
		}
	}
}

read_corpus_font :: proc(t: ^testing.T, entry: Golden_Font) -> (data: []u8, ok: bool) {
	if entry.dir != "" {
		return testkit.read_crate_file(t, entry.dir, entry.path)
	}
	path := testkit.package_file(entry.path)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
		return nil, false
	}
	return data, true
}

@(test)
port__outline__autohint__metrics__corpus_fonts_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	for entry in corpus {
		data, data_ok := read_corpus_font(t, entry)
		if !data_ok {
			return
		}
		defer delete(data)
		font, font_ok := read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(data)), 0)
		if !testing.expectf(t, font_ok, "%s: not a font", entry.name) {
			return
		}
		defer read_fonts.font_destroy(&font)
		write_font_metrics(&out, entry.name, "default", &font)
		if read_fonts.axes_len(read_fonts.font_axes(&font)) != 0 {
			bold := read_fonts.instance_builder_build(
				read_fonts.instance_builder_variations(
					read_fonts.font_instance_builder(&font),
					{read_fonts.variation_from_string("wght", 700)},
				),
			)
			defer read_fonts.font_destroy(&bold)
			write_font_metrics(&out, entry.name, "wght=700", &bold)
		}
	}
	golden_expect(t, "fonts.txt", strings.to_string(out))
}

// Metrics made up from a seed, and what they scale to.
@(test)
port__outline__autohint__metrics__synthesized_metrics_scale_as_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	rng := Rng{49}
	classes := [?]int{STYLE_CLASS_LATN, STYLE_CLASS_HEBR, STYLE_CLASS_HANI, STYLE_CLASS_BENG}
	for case_ in 0 ..< 300 {
		class_ix := classes[rng_range(&rng, 0, len(classes) - 1)]
		metrics := Unscaled_Style_Metrics {
			class_ix = u16(class_ix),
		}
		defer unscaled_style_metrics_destroy(&metrics)
		for &axis, dim in metrics.axes {
			axis.dim = Dimension(dim)
			axis.width_metrics.edge_distance_threshold = rng_range(&rng, 0, 40)
			axis.width_metrics.standard_width = rng_range(&rng, 0, 200)
			axis.width_metrics.is_extra_light = rng_range(&rng, 0, 1) == 1
			width_count := rng_range(&rng, 0, 3)
			for _ in 0 ..< width_count {
				append(&axis.widths, rng_range(&rng, 0, 300))
			}
			blue_count := rng_range(&rng, 0, 8)
			for _ in 0 ..< blue_count {
				blue: Unscaled_Blue
				blue.position = rng_range(&rng, -300, 900)
				blue.overshoot = blue.position + rng_range(&rng, -40, 40)
				blue.ascender = rng_range(&rng, -100, 1200)
				blue.descender = rng_range(&rng, -500, 100)
				blue.zones = transmute(Blue_Zones)u16(rng_range(&rng, 0, 127))
				append(&axis.blues, blue)
			}
		}
		scale: Scale
		scale.flags = transmute(Scale_Flags)u32(rng_range(&rng, 0, 127))
		scale.x_scale = rng_range(&rng, 0, 200_000)
		scale.y_scale = rng_range(&rng, 0, 200_000)
		if rng_range(&rng, 0, 15) == 0 {
			scale.y_scale = 0
		}
		scale.x_delta = rng_range(&rng, -64, 64)
		scale.y_delta = rng_range(&rng, -64, 64)
		scale.size = f32(rng_range(&rng, 1, 100))
		scale.units_per_em = 1000 if rng_range(&rng, 0, 1) == 0 else 2048
		fmt.sbprintf(&out, "case %d %d\n", case_, class_ix)
		for &axis in metrics.axes {
			write_unscaled_axis(&out, &axis)
		}
		write_scale(&out, scale)
		labels := QUIRKS_LABELS
		for quirks in Quirks_Mode {
			fmt.sbprintf(&out, "%s\n", labels[quirks])
			scaled := scale_style_metrics(&metrics, scale, quirks)
			defer scaled_style_metrics_destroy(&scaled)
			write_scaled(&out, &scaled)
		}
	}
	golden_expect(t, "synthesized.txt", strings.to_string(out))
}

// A made up glyph.
Synth_Glyph :: struct {
	// 0 has no outline, 1 fails to draw, and any other draws `points`.
	kind:    i32,
	advance: Maybe(f32),
	points:  [dynamic]Synth_Point, // In temp memory.
}

Synth_Point :: struct {
	x, y:           i32,
	flags:          read_fonts.Point_Flags,
	starts_contour: bool,
}

// The glyphs of a synthesized font.
SYNTH_GLYPHS :: 29

// A context over made up glyphs.
Synth_Context :: struct {
	autohint_context: Autohint_Context,
	units_per_em:     i32,
	is_symbol:        bool,
	glyphs:           [SYNTH_GLYPHS]Synth_Glyph,
}

@(rodata)
synth_context_vtable := Autohint_Context_VTable {
	coords           = synth_context_coords,
	glyph_count      = synth_context_glyph_count,
	units_per_em     = synth_context_units_per_em,
	style            = synth_context_style,
	is_fixed_pitch   = synth_context_is_fixed_pitch,
	is_symbol        = synth_context_is_symbol,
	map_             = synth_context_map,
	for_each_mapping = synth_context_for_each_mapping,
	gsub             = synth_context_gsub,
	gdef             = synth_context_gdef,
	advance_width    = synth_context_advance_width,
	fill_outline     = synth_context_fill_outline,
	draw_unscaled    = synth_context_draw_unscaled,
}

synth_context_make :: proc(rng: ^Rng) -> Synth_Context {
	self := Synth_Context {
		autohint_context = {vtable = &synth_context_vtable},
	}
	self.units_per_em = 1000 if rng_range(rng, 0, 1) == 0 else 2048
	self.is_symbol = rng_range(rng, 0, 19) == 0
	// The heights that horizontal strokes sit near.
	levels: [4]i32
	levels[0] = rng_range(rng, -300, -150)
	levels[1] = 0
	levels[2] = rng_range(rng, 350, 550)
	levels[3] = rng_range(rng, 600, 750)
	for &glyph in self.glyphs {
		glyph.kind = rng_range(rng, 0, 19)
		if advance := rng_range(rng, 0, 7); advance != 0 {
			glyph.advance = f32(500 + advance / 7)
		}
		glyph.points = make([dynamic]Synth_Point, context.temp_allocator)
		contour_count := rng_range(rng, 1, 3)
		for _ in 0 ..< contour_count {
			x := rng_range(rng, -50, 600)
			y := levels[rng_range(rng, 0, 3)]
			y += rng_range(rng, -12, 12)
			point_count := rng_range(rng, 1, 16)
			for i in 0 ..< point_count {
				flags: read_fonts.Point_Flags
				switch rng_range(rng, 0, 7) {
				case 0:
					flags = {}
				case 1:
					flags = {.Off_Curve_Cubic}
				case:
					flags = {.On_Curve}
				}
				append(&glyph.points, Synth_Point{x = x, y = y, flags = flags, starts_contour = i == 0})
				switch rng_range(rng, 0, 9) {
				case 0 ..= 4:
					// Along a stroke.
					x += rng_range(rng, -150, 150)
					y += rng_range(rng, -7, 7)
				case 5 ..= 7:
					// To another height.
					x += rng_range(rng, -8, 8)
					y = levels[rng_range(rng, 0, 3)]
					y += rng_range(rng, -12, 12)
				case:
					x += rng_range(rng, -300, 300)
					y += rng_range(rng, -300, 300)
				}
			}
		}
	}
	return self
}

synth_context_of :: proc(cx: ^Autohint_Context) -> ^Synth_Context {
	return container_of(cx, Synth_Context, "autohint_context")
}

// The glyph, nil past the font's glyphs.
synth_context_glyph :: proc(self: ^Synth_Context, glyph: font_types.Glyph_Id) -> ^Synth_Glyph {
	index := u32(glyph)
	return &self.glyphs[index] if index < SYNTH_GLYPHS else nil
}

synth_context_draw :: proc(
	self: ^Synth_Context,
	glyph_id: font_types.Glyph_Id,
	sink: ^read_fonts.Unscaled_Outline_Sink,
) -> (
	advance: i32,
	ok: bool,
	err: Draw_Error,
) {
	glyph := synth_context_glyph(self, glyph_id)
	if glyph == nil || glyph.kind == 0 {
		return 0, false, nil
	}
	if glyph.kind == 1 {
		return 0, true, Draw_Error_Malformed{}
	}
	for point, i in glyph.points {
		if point.starts_contour {
			if i != 0 {
				read_fonts.unscaled_outline_sink_end_contour(sink)
			}
			read_fonts.unscaled_outline_sink_start_contour(sink)
		}
		read_fonts.unscaled_outline_sink_point(sink, point.x, point.y, point.flags)
	}
	read_fonts.unscaled_outline_sink_end_contour(sink)
	return support.saturating_cast(i32, glyph.advance.? or_else 0), true, nil
}

synth_context_coords :: proc(cx: ^Autohint_Context) -> []font_types.F2_Dot14 {
	return nil
}

synth_context_glyph_count :: proc(cx: ^Autohint_Context) -> u32 {
	return SYNTH_GLYPHS
}

synth_context_units_per_em :: proc(cx: ^Autohint_Context) -> i32 {
	return synth_context_of(cx).units_per_em
}

synth_context_style :: proc(cx: ^Autohint_Context) -> Style {
	return Style_Normal{}
}

synth_context_is_fixed_pitch :: proc(cx: ^Autohint_Context) -> bool {
	return false
}

synth_context_is_symbol :: proc(cx: ^Autohint_Context) -> bool {
	return synth_context_of(cx).is_symbol
}

// Spreads the characters over the glyphs, leaving some unmapped.
synth_context_map :: proc(cx: ^Autohint_Context, ch: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	index := ch % (SYNTH_GLYPHS + 1)
	if index == SYNTH_GLYPHS {
		return {}, false
	}
	return font_types.Glyph_Id(index), true
}

synth_context_for_each_mapping :: proc(
	cx: ^Autohint_Context,
	f: support.Closure(proc(env: rawptr, ch: u32, glyph: font_types.Glyph_Id)),
) {
}

synth_context_gsub :: proc(cx: ^Autohint_Context) -> (table: read_fonts.Gsub, ok: bool) {
	return {}, false
}

synth_context_gdef :: proc(cx: ^Autohint_Context) -> (table: read_fonts.Gdef, ok: bool) {
	return {}, false
}

synth_context_advance_width :: proc(cx: ^Autohint_Context, glyph: font_types.Glyph_Id) -> (advance: f32, ok: bool) {
	synth_glyph := synth_context_glyph(synth_context_of(cx), glyph)
	if synth_glyph == nil {
		return 0, false
	}
	return synth_glyph.advance.?
}

synth_context_fill_outline :: proc(
	cx: ^Autohint_Context,
	glyph: font_types.Glyph_Id,
	outline: ^Outline,
	quirks: Quirks_Mode,
) -> (
	has_overlaps: bool,
	ok: bool,
	err: Draw_Error,
) {
	self := synth_context_of(cx)
	synth_glyph := synth_context_glyph(self, glyph)
	if synth_glyph == nil || synth_glyph.kind == 0 {
		return false, false, nil
	}
	outline_reset(outline, self.units_per_em)
	outline.advance, _, err = synth_context_draw(self, glyph, &outline.unscaled_outline_sink)
	if err == nil {
		err = outline_analyze_and_validate(outline, glyph, quirks)
	}
	return false, true, err
}

synth_context_draw_unscaled :: proc(
	cx: ^Autohint_Context,
	glyph: font_types.Glyph_Id,
	buf: ^Blue_Outline_Buf,
) -> (
	advance: i32,
	ok: bool,
	err: Draw_Error,
) {
	return synth_context_draw(synth_context_of(cx), glyph, &buf.unscaled_outline_sink)
}

// A blue string, and its zones in the class of each script group.
Synth_Blue :: struct {
	chars: string,
	zones: [Script_Group]Blue_Zones,
}

// Blue strings that reach what the crate's own do not: more zones than the
// hinter keeps, clusters of several characters, flat values only, fills only
// and every flag.
@(rodata)
synth_blues := [12]Synth_Blue {
	{"a b c d e f", {.Default = {.Top}, .Cjk = {.Long}, .Indic = {.Top}}},
	{"| a b c d", {.Default = {.Top}, .Cjk = {}, .Indic = {.Top, .Long}}},
	{"g h i | j k l", {.Default = {}, .Cjk = {.Top}, .Indic = {.Neutral}}},
	{"m n o p q", {.Default = {.Sub_Top}, .Cjk = {.Sub_Top}, .Indic = {.Sub_Top}}},
	{"ab cd ef gh", {.Default = {.X_Height}, .Cjk = {.Top}, .Indic = {.Top, .X_Height}}},
	{"r s t u | v w", {.Default = {.Top}, .Cjk = {.Top}, .Indic = {.Long}}},
	{"A B C D E F G", {.Default = {}, .Cjk = {}, .Indic = {.Top, .Neutral}}},
	{"H I J K L", {.Default = {.Top, .Long}, .Cjk = {.Top}, .Indic = {.Top, .Long}}},
	{"M N O P | Q R", {.Default = {.Long}, .Cjk = {}, .Indic = {.Long}}},
	{"| S T U V W X", {.Default = {.Top}, .Cjk = {.Top}, .Indic = {.Sub_Top, .Neutral}}},
	{"Y Z 0 1 2", {.Default = {}, .Cjk = {}, .Indic = {.Top}}},
	{"3 4 5 6 7 8 9", {.Default = {.Top}, .Cjk = {.Top}, .Indic = {}}},
}

// The metrics of `class` for both hinters, the ahead of time one only where
// it differs.
write_measured :: proc(out: ^strings.Builder, shaper: ^Shaper, class: ^Style_Class, label: string) {
	labels := QUIRKS_LABELS
	texts: [Quirks_Mode]strings.Builder
	for &text in texts {
		text = strings.builder_make()
	}
	defer for &text in texts {
		strings.builder_destroy(&text)
	}
	for quirks in Quirks_Mode {
		metrics := compute_unscaled_style_metrics(shaper, class, quirks)
		defer unscaled_style_metrics_destroy(&metrics)
		fmt.sbprintf(&texts[quirks], "%d %d\n", metrics.class_ix, int(metrics.digits_have_same_width))
		for &axis in metrics.axes {
			write_unscaled_axis(&texts[quirks], &axis)
		}
		text := strings.to_string(texts[quirks])
		if quirks == .Aot && text == strings.to_string(texts[.Jit]) {
			continue
		}
		fmt.sbprintf(out, "class %s %s %s", label, labels[quirks], text)
	}
}

// What fonts made up from a seed measure as: with classes of the crate, and
// with synthesized ones of each script group.
@(test)
port__outline__autohint__metrics__synthesized_outlines_measure_as_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	rng := Rng{7}
	classes := [?]int{STYLE_CLASS_LATN, STYLE_CLASS_HEBR, STYLE_CLASS_ARAB, STYLE_CLASS_HANI, STYLE_CLASS_BENG}
	for case_ in 0 ..< 48 {
		synth := synth_context_make(&rng)
		fmt.sbprintf(&out, "case %d %d %d\n", case_, synth.units_per_em, int(synth.is_symbol))
		for glyph in synth.glyphs {
			// Shows whether both sides made up the same outlines.
			hash: u32
			for p in glyph.points {
				bits := i32(transmute(u8)p.flags)
				for v in ([4]i32{p.x, p.y, bits, i32(p.starts_contour)}) {
					hash = hash * 31 + u32(v)
				}
			}
			fmt.sbprintf(&out, " %d:%d:%x", glyph.kind, len(glyph.points), hash)
		}
		strings.write_byte(&out, '\n')
		shaper := shaper_make(&synth.autohint_context, .Best_Effort)
		for class_ix in classes {
			write_measured(&out, &shaper, &style_classes[class_ix], fmt.tprintf("%d", class_ix))
		}
		for group in Script_Group {
			// Rotated, so that each blue is among those kept for some font.
			blues := make([dynamic]Script_Class_Blue, context.temp_allocator)
			for blue in synth_blues {
				append(&blues, Script_Class_Blue{blue.chars, blue.zones[group]})
			}
			slice.rotate_left(blues[:], case_ % len(blues))
			script := Script_Class {
				name               = "synthetic",
				group              = group,
				tag                = font_types.Tag{'D', 'F', 'L', 'T'},
				hint_top_to_bottom = false,
				std_chars          = "ab o e x",
				blues              = blues[:],
			}
			class := Style_Class {
				name    = "synthetic",
				index   = 0,
				script  = &script,
				feature = nil,
			}
			write_measured(&out, &shaper, &class, fmt.tprintf("synthetic-%d", int(group)))
		}
	}
	golden_expect(t, "outlines.txt", strings.to_string(out))
}

FIXED :: [24]i32 {
	0,
	1,
	-1,
	31,
	32,
	33,
	63,
	64,
	-32,
	-33,
	-64,
	-65,
	1000,
	-1000,
	32767,
	65535,
	65536,
	-65536,
	67109,
	1 << 24,
	-(1 << 24),
	max(i32),
	min(i32),
	min(i32) + 1,
}

smooth :: proc(mode: Smooth_Mode, preserve_linear_metrics: bool) -> Target {
	return Target_Smooth{mode = mode, symmetric_rendering = true, preserve_linear_metrics = preserve_linear_metrics}
}

// What the module's arithmetic, flags and scale constructor return.
@(test)
port__outline__autohint__metrics__helpers_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	fixed := FIXED
	results: [len(FIXED)]i32
	for a in fixed {
		for b, i in fixed {
			results[i] = fixed_mul(a, b)
		}
		fmt.sbprintf(&out, "mul %d ", a)
		write_ints(&out, results[:])
		for b, i in fixed {
			results[i] = fixed_div(a, b)
		}
		fmt.sbprintf(&out, "\ndiv %d ", a)
		write_ints(&out, results[:])
		fmt.sbprintf(&out, "\npix %d %d %d\n", a, pix_round(a), pix_floor(a))
	}
	// Every other value, for a table of three operands.
	for i := 0; i < len(fixed); i += 2 {
		for j := 0; j < len(fixed); j += 2 {
			for c, k in fixed {
				results[k] = fixed_mul_div(fixed[i], fixed[j], c)
			}
			fmt.sbprintf(&out, "mul_div %d %d ", fixed[i], fixed[j])
			write_ints(&out, results[:])
			strings.write_byte(&out, '\n')
		}
	}
	rng := Rng{8}
	thresholds := [?]i32{0, 5, 10, 20, 40}
	maxima := [?]i32{30, 120, 600}
	for _ in 0 ..< 300 {
		threshold := thresholds[rng_range(&rng, 0, 4)]
		max_ := maxima[rng_range(&rng, 0, 2)]
		widths := make(Unscaled_Widths)
		defer delete(widths)
		width_count := rng_range(&rng, 0, MAX_WIDTHS)
		for _ in 0 ..< width_count {
			append(&widths, rng_range(&rng, 0, max_))
		}
		fmt.sbprintf(&out, "widths %d ", threshold)
		write_ints(&out, widths[:])
		strings.write_byte(&out, ' ')
		sort_and_quantize_widths(&widths, threshold)
		write_ints(&out, widths[:])
		strings.write_byte(&out, '\n')
	}
	for contour_last in ([?]int{3, 4, 9}) {
		for first_ix in 0 ..= contour_last {
			fmt.sbprintf(&out, "min_long %d %d ", contour_last, first_ix)
			for last_ix in 0 ..= contour_last {
				results[last_ix] = i32(satisfies_min_long_segment_len(first_ix, last_ix, contour_last))
			}
			write_ints(&out, results[:contour_last + 1])
			strings.write_byte(&out, '\n')
		}
	}
	for bits in 0 ..< 128 {
		zones := transmute(Blue_Zones)u16(bits)
		fmt.sbprintf(
			&out,
			"zones %d %d%d%d%d%d%d%d%d %d\n",
			bits,
			int(blue_zones_is_top_like(zones)),
			int(blue_zones_is_top(zones)),
			int(blue_zones_is_sub_top(zones)),
			int(blue_zones_is_neutral(zones)),
			int(blue_zones_is_x_height(zones)),
			int(blue_zones_is_long(zones)),
			int(blue_zones_is_horizontal(zones)),
			int(blue_zones_is_right(zones)),
			transmute(u16)blue_zones_retain_top_like_or_neutral(zones),
		)
	}
	sizes := [?]f32 {
		0,
		9.5,
		11,
		24,
		100.3,
		2048,
		1.0e9,
		-12,
		transmute(f32)u32(0x7f80_0000),
		transmute(f32)u32(0x7fc0_0000),
	}
	for size in sizes {
		for units_per_em in ([?]i32{0, 1, 16, 1000, 2048, 65535}) {
			write_scale(&out, scale_make(size, units_per_em, Style_Normal{}, target_default(), .Default))
		}
	}
	targets := [?]Target {
		Target_Mono{},
		smooth(.Normal, false),
		smooth(.Light, false),
		smooth(.Lcd, false),
		smooth(.Vertical_Lcd, false),
		smooth(.Normal, true),
		smooth(.Light, true),
		smooth(.Lcd, true),
		smooth(.Vertical_Lcd, true),
	}
	styles := [?]Style{Style_Normal{}, Style_Italic{}, Style_Oblique(nil), Style_Oblique(f32(12))}
	flags := [?]Scale_Flags {
		{.Horizontal_Snap},
		{.Vertical_Snap},
		{.Stem_Adjust},
		{.Mono},
		{.No_Horizontal},
		{.No_Vertical},
		{.No_Advance},
	}
	for target, target_ix in targets {
		for style, style_ix in styles {
			for group in Script_Group {
				scale := scale_make(24, 1000, style, target, group)
				fmt.sbprintf(&out, "flags %d %d %d %d ", target_ix, style_ix, int(group), transmute(u32)scale.flags)
				for flag, i in flags {
					results[i] = i32(flag <= scale.flags)
				}
				write_ints(&out, results[:len(flags)])
				strings.write_byte(&out, '\n')
			}
		}
	}
	golden_expect(t, "helpers.txt", strings.to_string(out))
}
