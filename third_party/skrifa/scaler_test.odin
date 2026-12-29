#+test
#+private file
package mln_third_party_skrifa

// Tests of the scaler over the fonts of testdata/README.md.
//
// What each engine draws in the font tests is compared with
// `testdata/hinted.tsv` and `testdata/advances.tsv`, and a corpus of fonts, as
// the text renderer draws it (`scaler_font_hinted(font, ppem,
// HINT_OPTIONS_AUTO_FALLBACK)`), with `testdata/fonts.tsv` and
// `testdata/outlines.tsv`. The oracle wrote these files, which have a macOS
// font's lines as their SHA-256 only. The corpus, samples and text below mirror
// the oracle's exactly.
//
// `force_unhinted`, `is_hinted` and `raster_policy` are helpers of this file,
// and the memory a draw needs is read from the error of a draw with too little.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:log"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Errors

@(test)
port__scaler__error__tests__each_variant_has_a_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	hinting := read_fonts.Hint_Error {
		program  = .Font,
		glyph_id = nil,
		pc       = 0,
		opcode   = nil,
		kind     = read_fonts.Hint_Error_Kind_Value_Stack_Underflow{},
	}
	Case :: struct {
		error: Scale_Error,
		kind:  read_fonts.Error,
	}
	cases := [?]Case {
		{Scale_Error_Glyph_Not_Found(font_types.Glyph_Id(3)), .Missing_Resource},
		{Scale_Error_Insufficient_Memory{required = 8, supplied = 4}, .Insufficient_Memory},
		{Scale_Error_Outline(.Limit_Exceeded), .Limit_Exceeded},
		{Scale_Error_Hinting(hinting), .Invalid_Operation},
	}
	for c in cases {
		testing.expectf(t, scale_error_kind(c.error) == c.kind, "%v", c.error)
	}
}

// The automatic hinter's memory error is the documented variant.
@(test)
port__scaler__error__tests__autohint_memory_errors_gain_the_memory_sizes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		scale_error_from_draw_error(Draw_Error_Insufficient_Memory{}, 0, 4),
		Scale_Error(Scale_Error_Insufficient_Memory{required = 0, supplied = 4}),
	)
}

// A short buffer reports the sizes, and anything else keeps its kind.
@(test)
port__scaler__error__tests__outline_errors_gain_the_memory_sizes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		scale_error_from_outline(.Insufficient_Memory, 64, 16),
		Scale_Error(Scale_Error_Insufficient_Memory{required = 64, supplied = 16}),
	)
	testing.expect_value(t, scale_error_from_outline(.Malformed, 64, 16), Scale_Error(Scale_Error_Outline(.Malformed)))
}

// The ClearType policy

// Tinos carries a version 1 gasp with ranges (10, 0xE), (16, 0x7) and
// (0xFFFF, 0xF), so symmetric smoothing is off from 11 through 16 ppem.
@(test)
port__outline__glyf__hint__cleartype__tests__policy_from_gasp_v1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	font, err := read_fonts.font_ref_make(data)
	testing.expect(t, err == nil)
	Case :: struct {
		ppem:      u16,
		symmetric: bool,
	}
	for c in ([?]Case{{8, true}, {10, true}, {11, false}, {16, false}, {17, true}}) {
		policy := raster_policy_resolve(&font, c.ppem)
		testing.expectf(t, policy.symmetric_smoothing == c.symmetric, "at %d ppem", c.ppem)
		testing.expectf(t, policy.grid_fit, "at %d ppem", c.ppem)
	}
}

// Every range of Cousine's gasp asks for both properties, so the policy
// never differs from the default.
@(test)
port__outline__glyf__hint__cleartype__tests__policy_from_permissive_gasp :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, COUSINE_HINT_SUBSET) or_else nil
	defer delete(data)
	font, err := read_fonts.font_ref_make(data)
	testing.expect(t, err == nil)
	for ppem in ([?]u16{8, 12, 20, 40}) {
		policy := raster_policy_resolve(&font, ppem)
		testing.expect(t, policy.symmetric_smoothing)
		testing.expect(t, policy.grid_fit)
	}
}

// Without a version 1 gasp, DirectWrite smooths asymmetrically through
// 20 ppem for a font that carries glyph instructions.
@(test)
port__outline__glyf__hint__cleartype__tests__fallback_policy :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		ppem:      u16,
		symmetric: bool,
	}
	for c in ([?]Case{{8, false}, {20, false}, {21, true}, {40, true}}) {
		testing.expectf(
			t,
			raster_policy_fallback(true, c.ppem) == Raster_Policy{symmetric_smoothing = c.symmetric, grid_fit = true},
			"at %d ppem",
			c.ppem,
		)
	}
	for ppem in ([?]u16{8, 20, 21, 40}) {
		testing.expectf(
			t,
			raster_policy_fallback(false, ppem) == Raster_Policy{symmetric_smoothing = true, grid_fit = false},
			"at %d ppem",
			ppem,
		)
	}
}

// A font with no glyph instructions is smoothed symmetrically at every
// size and is not grid fit.
@(test)
port__outline__glyf__hint__cleartype__tests__policy_for_uninstructed_font :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, AHEM) or_else nil
	defer delete(data)
	font, err := read_fonts.font_ref_make(data)
	testing.expect(t, err == nil)
	for ppem in ([?]u16{8, 12, 30}) {
		policy := raster_policy_resolve(&font, ppem)
		testing.expectf(t, policy.symmetric_smoothing, "at %d ppem", ppem)
		testing.expectf(t, !policy.grid_fit, "at %d ppem", ppem)
	}
}

// The policy applies through a font's parsed tables as well as a
// Font_Ref, which is how the scaler reads it.
@(test)
port__outline__glyf__hint__cleartype__tests__policy_through_the_font_model :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	font := font_make(t, data)
	defer read_fonts.font_destroy(&font)
	policy := raster_policy_resolve(read_fonts.font_tables(&font), 12)
	testing.expect(t, !policy.symmetric_smoothing)
	testing.expect(t, policy.grid_fit)
}

@(test)
port__outline__glyf__hint__cleartype__tests__classic_state_ignores_the_font :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	font, err := read_fonts.font_ref_make(data)
	testing.expect(t, err == nil)
	policy := raster_policy_resolve(&font, 12)
	state := clear_type_state_make(.Classic, true, policy)
	testing.expect(t, clear_type_state_symmetric_smoothing(state))
	testing.expect(t, !clear_type_state_is_native_enhanced(state))
}

@(test)
port__outline__glyf__hint__cleartype__tests__enhanced_state_follows_the_gasp :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	font, err := read_fonts.font_ref_make(data)
	testing.expect(t, err == nil)
	policy := raster_policy_resolve(&font, 12)
	state := clear_type_state_make(.Enhanced, false, policy)
	testing.expect(t, !clear_type_state_symmetric_smoothing(state))
	testing.expect(t, clear_type_state_is_native_enhanced(state))
	// A hint reliant font keeps the classic interpreter behavior.
	state = clear_type_state_make(.Enhanced, true, policy)
	testing.expect(t, !clear_type_state_is_native_enhanced(state))
}

// Fonts and helpers

// The fonts, by paths from this directory. read_fonts' tests hold the ones they
// read too.
TINOS_SUBSET :: "../read_fonts/testdata/model-font-01/fonts/tinos_subset.ttf"
AHEM :: "../read_fonts/testdata/model-font-01/fonts/ahem.ttf"
VAZIRMATN_VAR :: "../read_fonts/testdata/model-font-01/fonts/vazirmatn_var_trimmed.ttf"
MPLUS1CODE_VERTICAL_SUBSET :: "../read_fonts/testdata/model-font-02/fonts/mplus1code_vertical_subset.ttf"
NOTO_SERIF_DISPLAY_TRIMMED :: "../read_fonts/testdata/cff-01/noto-serif-display-trimmed.ttf"
CANTARELL_VF_TRIMMED :: "../read_fonts/testdata/cff-02/cantarell_vf_trimmed.ttf"
MATERIAL_ICONS_SUBSET_MATRIX :: "../read_fonts/testdata/cff-02/material_icons_subset_matrix.ttf"
NOTO_SANS_JP_CFF :: "../read_fonts/testdata/cff-02/NotoSansJP-Regular.subset.otf"
CJK_6868 :: "../read_fonts/testdata/model-varc-01/fonts/varc-6868.ttf"
NOTO_SERIF_REGULAR_SUBSET_PFA :: "../read_fonts/testdata/type1-01/notoserif-regular.subset.pfa"
CID_FONT :: "../read_fonts/testdata/type1-01/cid-font-binary.cid"
COUSINE_HINT_SUBSET :: "testdata/fonts/cousine_hint_subset.ttf"
TTHINT_SUBSET :: "testdata/fonts/tthint_subset.ttf"
CVAR :: "testdata/fonts/cvar.ttf"
NOTOSERIF_AUTOHINT_SHAPING :: "testdata/fonts/notoserif_autohint_shaping.ttf"
AVAR2_CHECKER :: "testdata/fonts/avar2checker.ttf"
NOTOSERIFTC_AUTOHINT_METRICS :: "testdata/autohint-topo-09/fonts/notoseriftc_autohint_metrics.ttf"

// The bytes of a test font or golden (free them with `delete`). A file that
// can't be read fails the test.
read_test_font :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(rel)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// The first font of `data`, which must outlive it. Destroy with `font_destroy`.
font_make :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> read_fonts.Font {
	font, ok := read_fonts.font_make(read_fonts.source_from_blob(data), 0)
	testing.expect(t, ok, "the data holds no font", loc = loc)
	return font
}

// `font` at a weight. Destroy with `font_destroy`.
font_with_weight :: proc(font: ^read_fonts.Font, weight: f32) -> read_fonts.Font {
	builder := read_fonts.font_instance_builder(font)
	builder = read_fonts.instance_builder_variations(
		builder,
		[]read_fonts.Variation{read_fonts.variation_from_string("wght", weight)},
	)
	return read_fonts.instance_builder_build(builder)
}

// Options that ask for the font's own instructions, or for the automatic
// hinter, with a target and the classic ClearType setting.
interpreter :: proc(target := Raster_Target.Normal, classic := false) -> Hint_Options {
	options := hint_options_with_engine(.Interpreter)
	options.target = target
	options.classic_cleartype = classic
	return options
}

auto :: proc(target := Raster_Target.Normal, classic := false) -> Hint_Options {
	options := hint_options_with_engine(.Auto)
	options.target = target
	options.classic_cleartype = classic
	return options
}

// A scaler that does not hint, whatever the font asks. Takes ownership of
// `source`.
force_unhinted :: proc(source: Scaler_Source, ppem: Maybe(f32)) -> Scaler_Font {
	order := source.order
	font, outlines := resolve_outlines(source)
	return Scaler_Font {
		font = font,
		outlines = outlines,
		order = order,
		ppem = ppem,
		hint_options = nil,
		state = Scaler_State_Unhinted{},
		allocator = context.allocator,
	}
}

// A hinted scaler of a source with an order of its own; `scaler_font_hinted`
// takes the font alone. Takes ownership of `source`.
hinted_source :: proc(source: Scaler_Source, ppem: f32, options: Hint_Options) -> Scaler_Font {
	scaler := force_unhinted(source, ppem)
	scaler.hint_options = options
	scaler_font_configure(&scaler)
	return scaler
}

// Whether the scaler hints at its size.
is_hinted :: proc(scaler: ^Scaler_Font) -> bool {
	switch state in scaler.state {
	case ^True_Type_Hinter:
		return state.scale != nil && hint_instance_is_enabled(&state.instance)
	case Post_Script_Hinter, Instance:
		return true
	case Scaler_State_Unhinted, ^Scale_Error:
	}
	return false
}

// The policy the interpreter was configured with, nil unless the interpreter
// runs.
raster_policy :: proc(scaler: ^Scaler_Font) -> Maybe(Raster_Policy) {
	if hinter, ok := scaler.state.(^True_Type_Hinter); ok {
		return hinter.instance.cleartype.policy
	}
	return nil
}

// The state the scaler's automatic hinter shares, borrowed. Another engine
// fails the test.
autohint_state :: proc(t: ^testing.T, scaler: ^Scaler_Font, loc := #caller_location) -> ^Located_State {
	instance, ok := scaler.state.(Instance)
	testing.expect(t, ok, "expected the automatic hinter", loc = loc)
	return instance.state
}

// Whether two states share the styles of their glyphs.
shares_styles :: proc(a, b: ^Located_State) -> bool {
	return a != nil && b != nil && a.styles == b.styles
}

// Draws `glyph` with scratch memory, or fails if the font has no outline. A nil
// `sink` discards the path.
draw :: proc(
	scaler: ^Scaler_Font,
	glyph: font_types.Glyph_Id,
	sink: ^read_fonts.Path_Sink = nil,
) -> (
	metrics: read_fonts.Drawn_Metrics,
	err: Scale_Error,
) {
	outline, ok := scaler_font_outline(scaler, glyph)
	if !ok {
		return {}, Scale_Error_Glyph_Not_Found(glyph)
	}
	null := read_fonts.path_null_sink_make()
	target := sink if sink != nil else &null.path_sink
	return scaler_outline_draw(&outline, read_fonts.Draw_Memory_Scratch{}, target)
}

// What a draw reports, with the path as `Recorder` writes it, in temp memory.
Drawn :: struct {
	path:    string,
	metrics: read_fonts.Drawn_Metrics,
}

// Draws `glyph`: nil where the draw fails.
drawn :: proc(scaler: ^Scaler_Font, glyph: font_types.Glyph_Id) -> Maybe(Drawn) {
	path := recorder_make(context.temp_allocator)
	metrics, err := draw(scaler, glyph, &path.sink)
	if err != nil {
		return nil
	}
	return Drawn{strings.to_string(path.text), metrics}
}

// Whether two draws agree, metrics included.
drawn_equal :: proc(a, b: Maybe(Drawn)) -> bool {
	x, has_x := a.?
	y, has_y := b.?
	if !has_x || !has_y {
		return has_x == has_y
	}
	return x.path == y.path && x.metrics == y.metrics
}

// Whether two draws agree on the path.
drawn_path_equal :: proc(a, b: Maybe(Drawn)) -> bool {
	x, has_x := a.?
	y, has_y := b.?
	return has_x == has_y && x.path == y.path
}

// What the hinters draw, against testdata/hinted.tsv

// Appends the `hinted.tsv` rows of one scaler: whether it hints, then each
// glyph's drawn metrics and the FNV-1a 64 of its path's text. Mirrors the
// oracle's `scaler_rows` (src/hinted.rs).
hinted_rows :: proc(out: ^strings.Builder, case_, font, options: string, scaler: ^Scaler_Font, first, end: u32) {
	prefix := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&prefix, "%s\t%s\t%s\t", case_, font, options)
	golden_maybe_f32(&prefix, scaler.ppem)
	fmt.sbprintf(out, "%s\thinted\t%v\n", strings.to_string(prefix), is_hinted(scaler))
	for gid in first ..< end {
		fmt.sbprintf(out, "%s\t%d\t", strings.to_string(prefix), gid)
		outline, ok := scaler_font_outline(scaler, font_types.Glyph_Id(gid))
		if !ok {
			strings.write_string(out, "none\n")
			continue
		}
		path := recorder_make(context.temp_allocator)
		metrics, err := scaler_outline_draw(&outline, read_fonts.Draw_Memory_Scratch{}, &path.sink)
		if err != nil {
			strings.write_string(out, "err\t")
			scale_error_format(out, err)
			strings.write_byte(out, '\n')
			continue
		}
		strings.write_string(out, "ok\t")
		golden_maybe_f32(out, metrics.h_advance)
		strings.write_byte(out, '\t')
		golden_maybe_f32(out, metrics.x_bearing)
		fmt.sbprintf(
			out,
			"\t%v\t%s\t%016x\n",
			metrics.has_overlaps,
			golden_dropout_text(metrics.dropout_control),
			hash.fnv64a(path.text.buf[:]),
		)
	}
}

// Compares `actual` with the rows of `hinted.tsv` that belong to `case_`,
// failing the test at the first that differs.
expect_hinted_rows :: proc(t: ^testing.T, case_, actual: string, loc := #caller_location) {
	data := read_test_font(t, "testdata/hinted.tsv") or_else nil
	defer delete(data)
	want := strings.builder_make()
	defer strings.builder_destroy(&want)
	prefix := strings.concatenate({case_, "\t"}, context.temp_allocator)
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, prefix) {
			strings.write_string(&want, line)
			strings.write_byte(&want, '\n')
		}
	}
	testing.expect(t, strings.builder_len(want) > 0, "the golden has no rows for the case", loc = loc)
	golden_compare(t, case_, strings.to_string(want), actual, loc)
}

// A font of a parity test, under the name `hinted.tsv` gives it.
Parity_Font :: struct {
	name: string,
	path: string,
}

// Appends what a scaler with the classic behavior draws for every glyph at
// every size that `testdata/hinted.tsv` covers.
classic_parity_rows :: proc(
	t: ^testing.T,
	out: ^strings.Builder,
	case_: string,
	font: Parity_Font,
	label: string,
	hinting: Hint_Options,
) {
	data := read_test_font(t, font.path) or_else nil
	defer delete(data)
	options := hinting
	options.classic_cleartype = true
	for ppem in ([?]f32{9.0, 12.0, 16.0, 24.8, 48.0}) {
		scaler := scaler_font_hinted(font_make(t, data), ppem, options)
		defer scaler_font_destroy(&scaler)
		hinted_rows(out, case_, font.name, label, &scaler, 0, read_fonts.font_num_glyphs(scaler.font))
	}
}

@(test)
port__scaler__tests__truetype_interpreter_matches_the_hinting_instance :: proc(t: ^testing.T) {
	testkit.begin(t)
	CASE :: "truetype_interpreter_matches_the_hinting_instance"
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	for font in ([?]Parity_Font{{"TINOS_SUBSET", TINOS_SUBSET}, {"COUSINE_HINT_SUBSET", COUSINE_HINT_SUBSET}, {"TTHINT_SUBSET", TTHINT_SUBSET}, {"CVAR", CVAR}}) {
		classic_parity_rows(t, &out, CASE, font, "normal", interpreter(.Normal))
		classic_parity_rows(t, &out, CASE, font, "mono", interpreter(.Mono))
		classic_parity_rows(t, &out, CASE, font, "lcd", interpreter(.Lcd))
		classic_parity_rows(t, &out, CASE, font, "light", interpreter(.Light))
	}
	expect_hinted_rows(t, CASE, strings.to_string(out))
}

@(test)
port__scaler__tests__preserve_linear_metrics_matches_the_hinting_instance :: proc(t: ^testing.T) {
	testkit.begin(t)
	CASE :: "preserve_linear_metrics_matches_the_hinting_instance"
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	options := interpreter()
	options.preserve_linear_metrics = true
	classic_parity_rows(t, &out, CASE, {"TINOS_SUBSET", TINOS_SUBSET}, "preserve_linear_metrics", options)
	expect_hinted_rows(t, CASE, strings.to_string(out))
}

@(test)
port__scaler__tests__autohinter_matches_the_hinting_instance :: proc(t: ^testing.T) {
	testkit.begin(t)
	CASE :: "autohinter_matches_the_hinting_instance"
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	for font in ([?]Parity_Font{{"NOTOSERIF_AUTOHINT_SHAPING", NOTOSERIF_AUTOHINT_SHAPING}, {"VAZIRMATN_VAR", VAZIRMATN_VAR}, {"CANTARELL_VF_TRIMMED", CANTARELL_VF_TRIMMED}}) {
		classic_parity_rows(t, &out, CASE, font, "normal", auto(.Normal))
		classic_parity_rows(t, &out, CASE, font, "light", auto(.Light))
		classic_parity_rows(t, &out, CASE, font, "mono", auto(.Mono))
	}
	expect_hinted_rows(t, CASE, strings.to_string(out))
}

@(test)
port__scaler__tests__postscript_hinter_matches_the_hinting_instance :: proc(t: ^testing.T) {
	testkit.begin(t)
	CASE :: "postscript_hinter_matches_the_hinting_instance"
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	for font in ([?]Parity_Font{{"NOTO_SERIF_DISPLAY_TRIMMED", NOTO_SERIF_DISPLAY_TRIMMED}, {"CANTARELL_VF_TRIMMED", CANTARELL_VF_TRIMMED}, {"MATERIAL_ICONS_SUBSET_MATRIX", MATERIAL_ICONS_SUBSET_MATRIX}}) {
		classic_parity_rows(t, &out, CASE, font, "normal", interpreter())
	}
	expect_hinted_rows(t, CASE, strings.to_string(out))
}

// Tinos has programs, so the interpreter; Vazirmatn has none, so the
// automatic hinter.
@(test)
port__scaler__tests__auto_fallback_chooses_as_the_hinting_instance_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	CASE :: "auto_fallback_chooses_as_the_hinting_instance_does"
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	for font in ([?]Parity_Font{{"TINOS_SUBSET", TINOS_SUBSET}, {"VAZIRMATN_VAR", VAZIRMATN_VAR}}) {
		classic_parity_rows(t, &out, CASE, font, "normal", HINT_OPTIONS_AUTO_FALLBACK)
	}
	expect_hinted_rows(t, CASE, strings.to_string(out))
}

@(test)
port__scaler__tests__unhinted_matches_the_outline_collection :: proc(t: ^testing.T) {
	testkit.begin(t)
	CASE :: "unhinted_matches_the_outline_collection"
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	for font in ([?]Parity_Font{{"VAZIRMATN_VAR", VAZIRMATN_VAR}, {"CANTARELL_VF_TRIMMED", CANTARELL_VF_TRIMMED}, {"NOTO_SERIF_DISPLAY_TRIMMED", NOTO_SERIF_DISPLAY_TRIMMED}, {"varc::CJK_6868", CJK_6868}}) {
		data := read_test_font(t, font.path) or_else nil
		defer delete(data)
		for ppem in ([?]Maybe(f32){nil, 16.0, 100.5}) {
			scaler := force_unhinted(scaler_source_from_font(font_make(t, data)), ppem)
			defer scaler_font_destroy(&scaler)
			testing.expect(t, !is_hinted(&scaler))
			hinted_rows(&out, CASE, font.name, "unhinted", &scaler, 0, read_fonts.font_num_glyphs(scaler.font))
		}
	}
	expect_hinted_rows(t, CASE, strings.to_string(out))
}

@(test)
port__scaler__tests__a_location_is_the_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	CASE :: "a_location_is_the_fonts"
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	data := read_test_font(t, VAZIRMATN_VAR) or_else nil
	defer delete(data)
	model := font_make(t, data)
	defer read_fonts.font_destroy(&model)
	options := HINT_OPTIONS_AUTO_FALLBACK
	options.classic_cleartype = true
	scaler := scaler_font_hinted(font_with_weight(&model, 700.0), 20.0, options)
	defer scaler_font_destroy(&scaler)
	hinted_rows(&out, CASE, "VAZIRMATN_VAR", "wght=700", &scaler, 1, read_fonts.font_num_glyphs(&model))
	expect_hinted_rows(t, CASE, strings.to_string(out))
}

// A location can give a glyph a fractional advance through HVAR. FreeType
// rounds it to a whole unit before the autohinter scales it, as the hinting
// instance does, so the scaler must too.
@(test)
port__scaler__tests__autohinted_varied_advances_round_like_the_hinting_instance :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, CANTARELL_VF_TRIMMED) or_else nil
	defer delete(data)
	font := font_make(t, data)
	defer read_fonts.font_destroy(&font)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	strings.write_string(&out, "# wght\tppem\th_advance of each glyph\n")
	compared := 0
	for weight := 100; weight <= 900; weight += 10 {
		model := font_with_weight(&font, f32(weight))
		defer read_fonts.font_destroy(&model)
		for ppem in ([?]f32{9.0, 20.0, 64.0, 100.0}) {
			scaler := scaler_font_hinted(read_fonts.font_clone(&model), ppem, auto())
			defer scaler_font_destroy(&scaler)
			fmt.sbprintf(&out, "%d\t", weight)
			golden_f32(&out, ppem)
			for gid in 0 ..< read_fonts.font_num_glyphs(&font) {
				glyph := font_types.Glyph_Id(gid)
				strings.write_byte(&out, '\t')
				if _, ok := scaler_font_outline(&scaler, glyph); !ok {
					strings.write_byte(&out, '-')
					continue
				}
				ours, err := draw(&scaler, glyph)
				testing.expectf(t, err == nil, "glyph %d at wght %d, %v ppem: %v", gid, weight, ppem, err)
				golden_maybe_f32(&out, ours.h_advance)
				compared += 1
			}
			strings.write_byte(&out, '\n')
		}
	}
	testing.expect(t, compared > 0)
	golden_expect(t, "advances.tsv", strings.to_string(out))
}
// The scaler's behavior

// The memory the scaler's draw of `outline` needs, read from the error of a
// draw with an empty buffer. 0 when that draw needs none.
required_memory :: proc(t: ^testing.T, outline: ^Scaler_Outline, loc := #caller_location) -> int {
	null := read_fonts.path_null_sink_make()
	empty: [1]u8
	_, err := scaler_outline_draw(outline, empty[:0], &null.path_sink)
	if err == nil {
		return 0
	}
	short, ok := err.(Scale_Error_Insufficient_Memory)
	testing.expectf(t, ok, "expected a memory error, got %v", err, loc = loc)
	testing.expect_value(t, short.supplied, 0, loc = loc)
	return short.required
}

@(test)
port__scaler__tests__a_callers_memory_draws_the_same_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		path:    string,
		hinting: Maybe(Hint_Options),
	}
	for c in ([?]Case{{TINOS_SUBSET, interpreter()}, {TINOS_SUBSET, nil}, {CJK_6868, nil}}) {
		data := read_test_font(t, c.path) or_else nil
		defer delete(data)
		scaler: Scaler_Font
		if hinting, ok := c.hinting.?; ok {
			scaler = scaler_font_hinted(font_make(t, data), 16.0, hinting)
		} else {
			scaler = force_unhinted(scaler_source_from_font(font_make(t, data)), 16.0)
		}
		defer scaler_font_destroy(&scaler)
		for i in 0 ..< read_fonts.font_num_glyphs(scaler.font) {
			gid := font_types.Glyph_Id(i)
			expected := drawn(&scaler, gid).? or_continue
			glyph, ok := scaler_font_outline(&scaler, gid)
			testing.expect(t, ok)
			testing.expect_value(t, scaler_outline_glyph(&glyph), gid)
			memory := make([]u8, required_memory(t, &glyph))
			defer delete(memory)
			path := recorder_make(context.temp_allocator)
			_, err := scaler_outline_draw(&glyph, memory, &path.sink)
			testing.expectf(t, err == nil, "glyph %d: %v", i, err)
			testing.expectf(t, strings.to_string(path.text) == expected.path, "glyph %d", i)
		}
	}
}

@(test)
port__scaler__tests__too_little_memory_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	scaler := scaler_font_hinted(font_make(t, data), 16.0, interpreter())
	defer scaler_font_destroy(&scaler)
	glyph, ok := scaler_font_outline(&scaler, font_types.Glyph_Id(2))
	testing.expect(t, ok)
	needed := required_memory(t, &glyph)
	testing.expect(t, needed > 0)
	memory := make([]u8, needed / 2)
	defer delete(memory)
	null := read_fonts.path_null_sink_make()
	_, err := scaler_outline_draw(&glyph, memory, &null.path_sink)
	testing.expect_value(
		t,
		err,
		Scale_Error(Scale_Error_Insufficient_Memory{required = needed, supplied = needed / 2}),
	)
}

@(test)
port__scaler__tests__a_glyph_the_font_lacks_is_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	scaler := force_unhinted(scaler_source_from_font(font_make(t, data)), 16.0)
	defer scaler_font_destroy(&scaler)
	past_the_end := font_types.Glyph_Id(read_fonts.font_num_glyphs(scaler.font))
	_, ok := scaler_font_outline(&scaler, past_the_end)
	testing.expect(t, !ok)
}

// A composite states no advance, and the automatic hinter is no exception.
@(test)
port__scaler__tests__autohinted_composites_state_no_advance :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, CJK_6868) or_else nil
	defer delete(data)
	scaler := scaler_font_hinted(font_make(t, data), 16.0, auto())
	defer scaler_font_destroy(&scaler)
	composites := 0
	for gid in 0 ..< read_fonts.font_num_glyphs(scaler.font) {
		glyph, ok := scaler_font_outline(&scaler, font_types.Glyph_Id(gid))
		if !ok || scaler_outline_source(&glyph) != .Varc {
			continue
		}
		null := read_fonts.path_null_sink_make()
		metrics, err := scaler_outline_draw(&glyph, read_fonts.Draw_Memory_Scratch{}, &null.path_sink)
		testing.expectf(t, err == nil, "glyph %d: %v", gid, err)
		testing.expectf(t, metrics.h_advance == nil, "glyph %d", gid)
		composites += 1
	}
	testing.expect(t, composites > 0)
}

// The automatic hinter's state is kept for each set of outline sources, since
// drawing with VARC composites and drawing the base outlines alone measure
// different shapes. A varied instance takes its glyph styles from the default
// location's state for the same sources.
@(test)
port__scaler__tests__autohinter_state_is_kept_per_outline_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, CJK_6868) or_else nil
	defer delete(data)
	model := font_make(t, data)
	defer read_fonts.font_destroy(&model)
	base_order :: read_fonts.GLYPH_SOURCE_ORDER_BASE_OUTLINES
	default_order :: read_fonts.GLYPH_SOURCE_ORDER_DEFAULT
	outlines := read_fonts.font_outline_glyphs(&model)
	testing.expect(t, read_fonts.outline_glyphs_source(&outlines) == .Varc)
	outlines = read_fonts.font_outline_glyphs_with(&model, base_order)
	testing.expect(t, read_fonts.outline_glyphs_source(&outlines) == .Glyf)
	// A new strong reference: release it with `arc_release`.
	state :: proc(t: ^testing.T, font: ^read_fonts.Font, order: read_fonts.Glyph_Source_Order) -> ^Located_State {
		scaler := hinted_source(Scaler_Source{font = read_fonts.font_clone(font), order = order}, 16.0, auto())
		defer scaler_font_destroy(&scaler)
		return support.arc_clone(autohint_state(t, &scaler))
	}
	with_varc := state(t, &model, default_order)
	defer support.arc_release(with_varc)
	base := state(t, &model, base_order)
	defer support.arc_release(base)
	with_varc_again := state(t, &model, default_order)
	defer support.arc_release(with_varc_again)
	testing.expect(t, with_varc == with_varc_again)
	base_again := state(t, &model, base_order)
	defer support.arc_release(base_again)
	testing.expect(t, base == base_again)
	testing.expect(t, with_varc != base)
	bold := font_with_weight(&model, 700.0)
	defer read_fonts.font_destroy(&bold)
	bold_base := state(t, &bold, base_order)
	defer support.arc_release(bold_base)
	testing.expect(t, shares_styles(bold_base, base))
	bold_with_varc := state(t, &bold, default_order)
	defer support.arc_release(bold_with_varc)
	testing.expect(t, shares_styles(bold_with_varc, with_varc))
}

// A scaler given a source order draws from those sources, and its automatic
// hinter is measured from them.
@(test)
port__scaler__tests__a_scaler_draws_from_the_sources_it_is_given :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, CJK_6868) or_else nil
	defer delete(data)
	model := font_make(t, data)
	defer read_fonts.font_destroy(&model)
	source :: proc(model: ^read_fonts.Font, order: read_fonts.Glyph_Source_Order) -> Scaler_Source {
		return Scaler_Source{font = read_fonts.font_clone(model), order = order}
	}
	varc := force_unhinted(scaler_source_from_font(read_fonts.font_clone(&model)), 16.0)
	defer scaler_font_destroy(&varc)
	base := force_unhinted(source(&model, read_fonts.GLYPH_SOURCE_ORDER_BASE_OUTLINES), 16.0)
	defer scaler_font_destroy(&base)
	testing.expect(t, testkit.maybe(scaler_font_outline_source(&varc)) == .Varc)
	varc_source, varc_ok := read_fonts.outline_glyphs_underlying_source(&varc.outlines)
	testing.expect(t, varc_ok && varc_source == .Glyf)
	testing.expect(t, testkit.maybe(scaler_font_outline_source(&base)) == .Glyf)
	base_source, base_ok := read_fonts.outline_glyphs_underlying_source(&base.outlines)
	testing.expect(t, base_ok && base_source == .Glyf)
	none := force_unhinted(source(&model, read_fonts.GLYPH_SOURCE_ORDER_COLOR), 16.0)
	defer scaler_font_destroy(&none)
	testing.expect(t, testkit.maybe(scaler_font_outline_source(&none)) == nil)
	_, none_ok := read_fonts.outline_glyphs_underlying_source(&none.outlines)
	testing.expect(t, !none_ok)
	found := false
	for i in 0 ..< read_fonts.font_num_glyphs(&model) {
		glyph := font_types.Glyph_Id(i)
		composite, ok := scaler_font_outline(&varc, glyph)
		if !ok || scaler_outline_source(&composite) != .Varc {
			continue
		}
		found = true
		plain, plain_ok := scaler_font_outline(&base, glyph)
		testing.expect(t, plain_ok)
		testing.expect_value(t, scaler_outline_source(&plain), read_fonts.Outline_Source.Glyf)
		break
	}
	testing.expect(t, found, "a VARC composite")
	auto_varc := scaler_font_hinted(read_fonts.font_clone(&model), 16.0, auto())
	defer scaler_font_destroy(&auto_varc)
	auto_base := hinted_source(source(&model, read_fonts.GLYPH_SOURCE_ORDER_BASE_OUTLINES), 16.0, auto())
	defer scaler_font_destroy(&auto_base)
	testing.expect(t, autohint_state(t, &auto_varc) != autohint_state(t, &auto_base))
}

// What the automatic hinter derives from a font is kept with it: every
// scaler of one instance shares it whatever its size or target, and another
// location gets its own.
@(test)
port__scaler__tests__scalers_of_one_font_share_the_autohinter_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, VAZIRMATN_VAR) or_else nil
	defer delete(data)
	model := font_make(t, data)
	defer read_fonts.font_destroy(&model)
	small := scaler_font_hinted(read_fonts.font_clone(&model), 12.0, auto())
	defer scaler_font_destroy(&small)
	large := scaler_font_hinted(read_fonts.font_clone(&model), 40.0, auto(.Light))
	defer scaler_font_destroy(&large)
	testing.expect(t, autohint_state(t, &small) == autohint_state(t, &large))
	bold := scaler_font_hinted(font_with_weight(&model, 700.0), 12.0, auto())
	defer scaler_font_destroy(&bold)
	testing.expect(t, autohint_state(t, &small) != autohint_state(t, &bold))
	// The glyph styles hold at every location, so the two share them.
	testing.expect(t, shares_styles(autohint_state(t, &small), autohint_state(t, &bold)))
	// A font without variations has one location, so asking for another
	// still shares the one copy.
	static_data := read_test_font(t, NOTOSERIF_AUTOHINT_SHAPING) or_else nil
	defer delete(static_data)
	static_font := font_make(t, static_data)
	defer read_fonts.font_destroy(&static_font)
	plain := scaler_font_hinted(read_fonts.font_clone(&static_font), 12.0, auto())
	defer scaler_font_destroy(&plain)
	asked := scaler_font_hinted(font_with_weight(&static_font, 700.0), 30.0, auto())
	defer scaler_font_destroy(&asked)
	testing.expect(t, autohint_state(t, &plain) == autohint_state(t, &asked))
	// A font read again from the same bytes is another font, with its own.
	again := scaler_font_hinted(font_make(t, data), 12.0, auto())
	defer scaler_font_destroy(&again)
	testing.expect(t, autohint_state(t, &small) != autohint_state(t, &again))
}

// Tinos asks for asymmetric ClearType smoothing from 11 through 16 ppem in
// its version 1 gasp, which changes what GETINFO reports and so changes the
// hinted outline.
@(test)
port__scaler__tests__cleartype_gasp_policy_changes_outlines :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	differing := 0
	classic := scaler_font_hinted(font_make(t, data), 13.0, interpreter(classic = true))
	defer scaler_font_destroy(&classic)
	enhanced := scaler_font_hinted(font_make(t, data), 13.0, interpreter())
	defer scaler_font_destroy(&enhanced)
	enhanced_policy, has_enhanced := raster_policy(&enhanced).?
	testing.expect(t, has_enhanced && !enhanced_policy.symmetric_smoothing)
	classic_policy, has_classic := raster_policy(&classic).?
	testing.expect(t, has_classic && classic_policy.symmetric_smoothing)
	for i in u32(0) ..< 20 {
		gid := font_types.Glyph_Id(i)
		a, has_a := drawn(&classic, gid).?
		b, has_b := drawn(&enhanced, gid).?
		if !has_a || !has_b {
			continue
		}
		if a.path != b.path {
			differing += 1
		}
	}
	testing.expect(t, differing > 0, "the gasp policy should reach the outlines")
}

// Above that range the gasp asks for symmetric smoothing, which is what the
// interpreter already assumed.
@(test)
port__scaler__tests__cleartype_gasp_policy_agrees_at_large_sizes :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	classic := scaler_font_hinted(font_make(t, data), 24.0, interpreter(classic = true))
	defer scaler_font_destroy(&classic)
	enhanced := scaler_font_hinted(font_make(t, data), 24.0, interpreter())
	defer scaler_font_destroy(&enhanced)
	for i in u32(0) ..< 20 {
		gid := font_types.Glyph_Id(i)
		testing.expectf(t, drawn_path_equal(drawn(&classic, gid), drawn(&enhanced, gid)), "glyph %d", i)
	}
}

// A font with no glyph instructions asks for no ClearType grid fitting,
// which every antialiased target honors.
@(test)
port__scaler__tests__cleartype_gasp_policy_disables_grid_fitting :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, AHEM) or_else nil
	defer delete(data)
	Case :: struct {
		target:   Raster_Target,
		classic:  bool,
		expected: bool,
	}
	for c in ([?]Case{{.Lcd, true, true}, {.Lcd, false, false}, {.Normal, true, true}, {.Normal, false, false}, {.Mono, false, true}}) {
		scaler := scaler_font_hinted(font_make(t, data), 12.0, interpreter(c.target, c.classic))
		defer scaler_font_destroy(&scaler)
		testing.expectf(t, is_hinted(&scaler) == c.expected, "%v %v", c.target, c.classic)
		policy, ok := raster_policy(&scaler).?
		testing.expect(t, ok)
		testing.expect_value(t, policy.grid_fit, c.classic)
	}
}

// Tinos asks for horizontal-only smoothing from 11 through 16 ppem, which a
// rasterizer needs to know as much as the interpreter does.
@(test)
port__scaler__tests__cleartype_policy_is_reachable :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	Case :: struct {
		ppem:      f32,
		symmetric: bool,
	}
	for c in ([?]Case{{8.0, true}, {13.0, false}, {24.0, true}}) {
		scaler := scaler_font_hinted(font_make(t, data), c.ppem, interpreter())
		defer scaler_font_destroy(&scaler)
		policy, ok := raster_policy(&scaler).?
		testing.expect(t, ok)
		testing.expectf(t, policy.symmetric_smoothing == c.symmetric, "at %v ppem", c.ppem)
		testing.expectf(t, policy.grid_fit, "at %v ppem", c.ppem)
	}
	// Only the TrueType interpreter has a policy to report.
	cff_data := read_test_font(t, NOTO_SERIF_DISPLAY_TRIMMED) or_else nil
	defer delete(cff_data)
	scaler := scaler_font_hinted(font_make(t, cff_data), 12.0, interpreter())
	defer scaler_font_destroy(&scaler)
	testing.expect(t, raster_policy(&scaler) == nil)
	testing.expect(t, is_hinted(&scaler))
	// And nothing is hinted in font units.
	unscaled := force_unhinted(scaler_source_from_font(read_fonts.font_clone(scaler.font)), nil)
	defer scaler_font_destroy(&unscaled)
	testing.expect(t, !is_hinted(&unscaled))
}

// Tinos turns on smart dropout control in its control value program, and a
// caller has to be able to see that to rasterize it to one bit a pixel.
@(test)
port__scaler__tests__dropout_control_reaches_the_caller :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	hinted := scaler_font_hinted(font_make(t, data), 16.0, interpreter())
	defer scaler_font_destroy(&hinted)
	unhinted := force_unhinted(scaler_source_from_font(font_make(t, data)), 16.0)
	defer scaler_font_destroy(&unhinted)
	seen := 0
	for i in u32(0) ..< 20 {
		gid := font_types.Glyph_Id(i)
		metrics, err := draw(&hinted, gid)
		if err != nil {
			continue
		}
		testing.expectf(t, metrics.dropout_control == .Smart, "glyph %d", i)
		testing.expect(t, read_fonts.dropout_control_is_enabled(metrics.dropout_control))
		testing.expect(t, read_fonts.dropout_control_is_smart(metrics.dropout_control))
		testing.expect(t, !read_fonts.dropout_control_includes_stubs(metrics.dropout_control))
		// Without a glyph program there is nothing to ask, so the TrueType
		// default stands.
		plain, plain_err := draw(&unhinted, gid)
		testing.expect(t, plain_err == nil)
		testing.expect_value(t, plain.dropout_control, read_fonts.Dropout_Control.Simple)
		seen += 1
	}
	testing.expect(t, seen > 0)
}

// A font whose control value program never touches scan control gets no
// dropout control at all, which is what FreeType does.
@(test)
port__scaler__tests__dropout_control_off_when_unrequested :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, CVAR) or_else nil
	defer delete(data)
	scaler := scaler_font_hinted(font_make(t, data), 16.0, interpreter())
	defer scaler_font_destroy(&scaler)
	seen := 0
	for i in u32(0) ..< 20 {
		metrics, err := draw(&scaler, font_types.Glyph_Id(i))
		if err != nil {
			continue
		}
		testing.expectf(t, metrics.dropout_control == .Ignore, "glyph %d", i)
		testing.expect(t, !read_fonts.dropout_control_is_enabled(metrics.dropout_control))
		seen += 1
	}
	testing.expect(t, seen > 0)
}

@(test)
port__scaler__tests__hinting_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	hinting := HINT_OPTIONS_AUTO_FALLBACK
	testing.expect_value(t, hinting.engine, Engine_Request.Auto_Fallback)
	testing.expect_value(t, hinting.target, Raster_Target.Normal)
	testing.expect(t, !hinting.classic_cleartype)
	testing.expect(t, hinting.symmetric_rendering)
	testing.expect(t, !hinting.preserve_linear_metrics)
	testing.expect(t, !hinting.pedantic)
	// The constant is `with_engine` written out.
	testing.expect_value(t, hint_options_with_engine(.Auto_Fallback), hinting)
}

// The first record of a font's `hdmx` table. It borrows `data`.
first_hdmx_record :: proc(t: ^testing.T, data: []u8) -> read_fonts.Device_Record {
	font, err := read_fonts.font_ref_make(data)
	testing.expect(t, err == nil)
	hdmx, hdmx_err := read_fonts.table_provider_hdmx(&font)
	testing.expect(t, hdmx_err == nil)
	records := read_fonts.hdmx_records(&hdmx)
	record, record_err := read_fonts.computed_array_get(&records, 0)
	testing.expect(t, record_err == nil)
	return record
}

// The bytes of table `tag` of the font in `data`, copied, or `ok = false`.
table_copy :: proc(data: []u8, tag: font_types.Tag) -> (table: [dynamic]u8, ok: bool) {
	font, err := read_fonts.font_ref_make(data)
	if err != nil {
		return nil, false
	}
	found := read_fonts.font_ref_table_data(&font, tag) or_return
	return slice.clone_to_dynamic(found.bytes), true
}

// The font whose tables `table_fn(env, tag)` returns. Destroy with
// `font_destroy`.
font_from_table_fn :: proc(
	t: ^testing.T,
	env: $E,
	table_fn: read_fonts.Table_Fn,
	loc := #caller_location,
) -> read_fonts.Font {
	closure := support.arc_closure_create(env, table_fn)
	font, ok := read_fonts.font_make(read_fonts.source_from_arc(closure), 0)
	testing.expect(t, ok, "the tables make no font", loc = loc)
	return font
}

// What `widened_tinos` does to the tables of Tinos.
Tinos_Edit :: struct {
	data:         []u8, // Borrowed: the test's.
	num_widths:   int,
	fixed_pitch:  bool,
	// Leaves `hdmx` out.
	without_hdmx: bool,
}

// Returns Tinos, in `data`, with each width in its first `hdmx` record widened
// by a pixel, and optionally marked fixed pitch in `post`.
//
// Tinos's device widths are its hinted advances, so widening them tells an
// advance taken from `hdmx` apart from a hinted one.
widened_tinos :: proc(t: ^testing.T, data: []u8, fixed_pitch: bool, without_hdmx := false) -> read_fonts.Font {
	record := first_hdmx_record(t, data)
	return font_from_table_fn(
		t,
		Tinos_Edit{data, len(record.widths), fixed_pitch, without_hdmx},
		proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
			env := (^Tinos_Edit)(env)
			is_hdmx := tag == {'h', 'd', 'm', 'x'}
			if is_hdmx && env.without_hdmx {
				return {}, false
			}
			table := table_copy(env.data, tag) or_return
			if is_hdmx {
				// The header, then the first record's size and maximum.
				for &width in table[10:10 + env.num_widths] {
					width += 1
				}
			}
			if tag == {'p', 'o', 's', 't'} && env.fixed_pitch {
				copy(table[12:16], []u8{0, 0, 0, 1})
			}
			return read_fonts.blob_from_dynamic(table), true
		},
	)
}

// The advance that `scaler` draws `gid` with.
drawn_advance :: proc(t: ^testing.T, scaler: ^Scaler_Font, gid: int, loc := #caller_location) -> Maybe(f32) {
	metrics, err := draw(scaler, font_types.Glyph_Id(u32(gid)))
	testing.expectf(t, err == nil, "gid %d: %v", gid, err, loc = loc)
	return metrics.h_advance
}

// FreeType looks a glyph's `hdmx` advance up by the size rounded to a whole
// pixel, so a fractional size still takes the device width. The classic
// behavior reads `hdmx` only at a whole size.
@(test)
port__scaler__tests__hdmx_is_looked_up_by_the_rounded_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	record := first_hdmx_record(t, data)
	size := f32(record.pixel_size) - 0.25
	// A bilevel target reads `hdmx`; a smooth one draws in backward
	// compatibility mode, which leaves it alone.
	enhanced := scaler_font_hinted(widened_tinos(t, data, false), size, interpreter(.Mono))
	defer scaler_font_destroy(&enhanced)
	classic := scaler_font_hinted(widened_tinos(t, data, false), size, interpreter(.Mono, classic = true))
	defer scaler_font_destroy(&classic)
	hinted := scaler_font_hinted(
		widened_tinos(t, data, false, without_hdmx = true),
		size,
		interpreter(.Mono, classic = true),
	)
	defer scaler_font_destroy(&hinted)
	testing.expect(t, is_hinted(&enhanced))
	testing.expect(t, is_hinted(&classic))
	for width, gid in record.widths {
		device_width := Maybe(f32)(f32(width) + 1.0)
		testing.expectf(t, drawn_advance(t, &enhanced, gid) == device_width, "gid %d", gid)
		advance := drawn_advance(t, &classic, gid)
		testing.expectf(t, advance == drawn_advance(t, &hinted, gid), "gid %d", gid)
		testing.expectf(t, advance != device_width, "gid %d", gid)
	}
}

// FreeType takes no advance from `hdmx` for a font whose `post` table says
// it is fixed pitch. The classic behavior does.
@(test)
port__scaler__tests__hdmx_is_ignored_for_a_fixed_pitch_font :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	record := first_hdmx_record(t, data)
	size := f32(record.pixel_size)
	proportional := scaler_font_hinted(widened_tinos(t, data, false), size, interpreter(.Mono))
	defer scaler_font_destroy(&proportional)
	fixed_pitch := scaler_font_hinted(widened_tinos(t, data, true), size, interpreter(.Mono))
	defer scaler_font_destroy(&fixed_pitch)
	classic := scaler_font_hinted(widened_tinos(t, data, true), size, interpreter(.Mono, classic = true))
	defer scaler_font_destroy(&classic)
	for width, gid in record.widths {
		width := f32(width)
		testing.expectf(t, drawn_advance(t, &proportional, gid) == width + 1.0, "gid %d", gid)
		testing.expectf(t, drawn_advance(t, &fixed_pitch, gid) == width, "gid %d", gid)
		testing.expectf(t, drawn_advance(t, &classic, gid) == width + 1.0, "gid %d", gid)
	}
}

@(test)
port__scaler__tests__a_type1_font_draws_unhinted :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFA) or_else nil
	defer delete(data)
	scaler := scaler_font_hinted(font_make(t, data), 16.0, interpreter())
	defer scaler_font_destroy(&scaler)
	testing.expect(t, !is_hinted(&scaler))
	count := 0
	for gid in 0 ..< read_fonts.font_num_glyphs(scaler.font) {
		metrics, err := draw(&scaler, font_types.Glyph_Id(gid))
		testing.expectf(t, err == nil, "glyph %d: %v", gid, err)
		// Hinting was asked for, so the advance is rounded.
		if advance, ok := metrics.h_advance.?; ok {
			testing.expect_value(t, advance, math.round_f32(advance))
		}
		count += 1
	}
	testing.expect(t, count > 0)
}

@(test)
port__scaler__tests__cid_type1_selects_the_dictionary_for_outlines_and_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, CID_FONT) or_else nil
	defer delete(data)
	scaler := force_unhinted(scaler_source_from_font(font_make(t, data)), nil)
	defer scaler_font_destroy(&scaler)
	Case :: struct {
		cid:   u32,
		width: f32,
	}
	for c in ([2]Case{{0, 600.0}, {1, 1210.0}}) {
		gid, ok := read_fonts.font_glyph_by_cid(scaler.font, c.cid)
		testing.expect(t, ok)
		metrics, err := draw(&scaler, gid)
		testing.expect(t, err == nil)
		testing.expect_value(t, metrics.h_advance, Maybe(f32)(c.width))
	}
	_, has_missing := read_fonts.font_glyph_by_cid(scaler.font, 2)
	testing.expect(t, !has_missing)
	_, missing_err := draw(&scaler, 2)
	testing.expect(t, missing_err != nil)
	hinted := scaler_font_hinted(font_make(t, data), 16.0, interpreter())
	defer scaler_font_destroy(&hinted)
	testing.expect(t, !is_hinted(&hinted))
	_, hinted_err := draw(&hinted, 1)
	testing.expect(t, hinted_err == nil)
}

@(test)
port__scaler__tests__glyph_styles_can_be_shared_between_scalers :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, NOTOSERIF_AUTOHINT_SHAPING) or_else nil
	defer delete(data)
	model := font_make(t, data)
	defer read_fonts.font_destroy(&model)
	shared := scaler_font_hinted(read_fonts.font_clone(&model), 14.0, auto())
	defer scaler_font_destroy(&shared)
	own := scaler_font_hinted(font_make(t, data), 14.0, auto())
	defer scaler_font_destroy(&own)
	for i in u32(1) ..< 10 {
		gid := font_types.Glyph_Id(i)
		testing.expectf(t, drawn_path_equal(drawn(&shared, gid), drawn(&own, gid)), "glyph %d", i)
	}
}

// The tables a configured hinter holds are those the font has.
@(test)
port__scaler__tests__hint_tables_match_the_outline_collection :: proc(t: ^testing.T) {
	testkit.begin(t)
	for path in ([?]string{TINOS_SUBSET, COUSINE_HINT_SUBSET, CVAR}) {
		data := read_test_font(t, path) or_else nil
		defer delete(data)
		font, err := read_fonts.font_ref_make(data)
		testing.expect(t, err == nil)
		scaler := scaler_font_hinted(font_make(t, data), 16.0, interpreter())
		defer scaler_font_destroy(&scaler)
		hinter, is_true_type := scaler.state.(^True_Type_Hinter)
		if !testing.expect(t, is_true_type) {
			continue
		}
		ours := &hinter.tables
		bytes_of :: proc(font: ^read_fonts.Font_Ref, tag: font_types.Tag) -> []u8 {
			table := read_fonts.font_ref_table_data(font, tag) or_else {}
			return table.bytes
		}
		testing.expect(t, slice.equal(ours.fpgm, bytes_of(&font, {'f', 'p', 'g', 'm'})))
		testing.expect(t, slice.equal(ours.prep, bytes_of(&font, {'p', 'r', 'e', 'p'})))
		cvt, cvt_err := read_fonts.table_provider_cvt(&font)
		testing.expect(t, slice.equal(ours.cvt, cvt if cvt_err == nil else nil))
		_, cvar_err := read_fonts.table_provider_cvar(&font)
		testing.expect_value(t, ours.cvar != nil, cvar_err == nil)
		maxp, maxp_err := read_fonts.table_provider_selected_maxp(&font)
		testing.expect(t, maxp_err == nil)
		testing.expect_value(t, ours.max_function_defs, read_fonts.selected_maxp_max_function_defs(&maxp) or_else 0)
		testing.expect_value(
			t,
			ours.max_instruction_defs,
			read_fonts.selected_maxp_max_instruction_defs(&maxp) or_else 0,
		)
		// Four more for the phantom points, and FreeType's allowance of
		// thirty two for buggy fonts.
		testing.expect_value(
			t,
			ours.max_twilight_points,
			intrinsics.saturating_add(read_fonts.selected_maxp_max_twilight_points(&maxp) or_else 0, 4),
		)
		testing.expect_value(
			t,
			ours.max_stack_elements,
			intrinsics.saturating_add(read_fonts.selected_maxp_max_stack_elements(&maxp) or_else 0, 32),
		)
		testing.expect_value(t, ours.max_storage, read_fonts.selected_maxp_max_storage(&maxp) or_else 0)
		axis_count: u16
		if gvar, gvar_err := read_fonts.table_provider_selected_gvar(&font); gvar_err == nil {
			axis_count = read_fonts.selected_gvar_axis_count(&gvar)
		}
		testing.expect_value(t, ours.axis_count, axis_count)
	}
}

// Monochrome rendering rounds a composite's horizontal offset to the pixel
// grid under the newer ClearType rules, and nothing else differs from the
// classic ones for a monochrome target, so only composites can move.
@(test)
port__scaler__tests__enhanced_mono_rounds_composite_x_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	moved := 0
	// Neither font has instructions, so the interpreter runs empty programs
	// and the loader's rounding is all that can differ.
	for path in ([?]string{VAZIRMATN_VAR, MPLUS1CODE_VERTICAL_SUBSET}) {
		data := read_test_font(t, path) or_else nil
		defer delete(data)
		font, err := read_fonts.font_ref_make(data)
		testing.expect(t, err == nil)
		glyf, glyf_err := read_fonts.table_provider_glyf(&font)
		testing.expect(t, glyf_err == nil)
		loca, loca_err := read_fonts.table_provider_loca(&font, nil)
		testing.expect(t, loca_err == nil)
		maxp, maxp_err := read_fonts.table_provider_maxp(&font)
		testing.expect(t, maxp_err == nil)
		for ppem in ([?]f32{9.0, 11.0, 13.0, 16.0, 24.0, 33.0}) {
			classic := scaler_font_hinted(font_make(t, data), ppem, interpreter(.Mono, classic = true))
			defer scaler_font_destroy(&classic)
			enhanced := scaler_font_hinted(font_make(t, data), ppem, interpreter(.Mono))
			defer scaler_font_destroy(&enhanced)
			for i in 0 ..< u32(read_fonts.maxp_num_glyphs(&maxp)) {
				gid := font_types.Glyph_Id(i)
				rounds_offsets := false
				if glyph, glyph_err := read_fonts.loca_get_glyf(&loca, gid, &glyf); glyph_err == nil {
					if g, present := glyph.?; present {
						if composite, ok := &g.(read_fonts.Composite_Glyph); ok {
							it := read_fonts.composite_glyph_component_glyphs_and_flags(composite)
							for _, flags in read_fonts.composite_glyph_component_glyphs_and_flags_next(&it) {
								if .Round_Xy_To_Grid in flags {
									rounds_offsets = true
									break
								}
							}
						}
					}
				}
				if !drawn_equal(drawn(&classic, gid), drawn(&enhanced, gid)) {
					testing.expectf(t, rounds_offsets, "glyph %d at %v moved without asking", i, ppem)
					moved += 1
				}
			}
		}
	}
	testing.expect(t, moved > 0, "no composite offset landed on the grid")
}

// Returns the charstrings of an SFNT CFF font as a standalone CFF font: a slice
// of `data`.
standalone_cff :: proc(t: ^testing.T, data: []u8) -> []u8 {
	font, err := read_fonts.font_ref_make(data)
	testing.expect(t, err == nil)
	cff, cff_err := read_fonts.table_provider_cff(&font)
	testing.expect(t, cff_err == nil)
	return read_fonts.cff_offset_data(&cff).bytes
}

// A standalone CFF font scales and hints as the same charstrings do inside
// an SFNT font: the scaler only ever reaches them through the outlines.
@(test)
port__scaler__tests__standalone_cff_scales_like_its_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, NOTO_SERIF_DISPLAY_TRIMMED) or_else nil
	defer delete(data)
	raw := standalone_cff(t, data)
	scaler_of :: proc(t: ^testing.T, data: []u8, ppem: f32, hinting: Maybe(Hint_Options)) -> Scaler_Font {
		if options, ok := hinting.?; ok {
			return scaler_font_hinted(font_make(t, data), ppem, options)
		}
		return force_unhinted(scaler_source_from_font(font_make(t, data)), ppem)
	}
	compared := 0
	for ppem in ([?]f32{9.0, 16.0, 24.8}) {
		hintings := [?]Maybe(Hint_Options) {
			nil,
			interpreter(),
			HINT_OPTIONS_AUTO_FALLBACK,
			// Not `auto()`: the automatic hinter finds its blue zones by
			// characters, which a standalone CFF font does not map.
		}
		for hinting in hintings {
			theirs := scaler_of(t, data, ppem, hinting)
			defer scaler_font_destroy(&theirs)
			ours := scaler_of(t, raw, ppem, hinting)
			defer scaler_font_destroy(&ours)
			testing.expectf(t, is_hinted(&ours) == is_hinted(&theirs), "%v at %v", hinting, ppem)
			for i in 0 ..< read_fonts.font_num_glyphs(theirs.font) {
				gid := font_types.Glyph_Id(i)
				testing.expectf(
					t,
					drawn_equal(drawn(&ours, gid), drawn(&theirs, gid)),
					"glyph %d with %v at %v",
					i,
					hinting,
					ppem,
				)
				compared += 1
			}
		}
	}
	testing.expect(t, compared > 0)
	// Without the names the automatic hinter still hints, without blue zones.
	ours := scaler_font_hinted(font_make(t, raw), 16.0, auto())
	defer scaler_font_destroy(&ours)
	testing.expect(t, is_hinted(&ours))
	for i in 1 ..< read_fonts.font_num_glyphs(ours.font) {
		result, ok := drawn(&ours, font_types.Glyph_Id(i)).?
		testing.expectf(t, ok && result.path != "", "glyph %d", i)
	}
}

// Where the control value program turns hinting off, FreeType has already
// chosen the interpreter's scale, so a font that asks for whole pixel sizes
// draws at the rounded one. Where the `gasp` table does, FreeType draws at
// the requested size. Either way the advance is rounded. HintingInstance
// draws both at the requested size, and is left as it is.
@(test)
port__scaler__tests__hinting_turned_off_draws_at_freetypes_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, AHEM) or_else nil
	defer delete(data)
	ahem := font_make(t, data)
	defer read_fonts.font_destroy(&ahem)
	head, head_err := read_fonts.table_provider_head(read_fonts.font_tables(&ahem))
	testing.expect(t, head_err == nil)
	testing.expect(t, .Force_Integer_Ppem in read_fonts.head_flags(&head))
	glyph, mapped := read_fonts.charmap_map_unicode(read_fonts.font_charmap(&ahem), 'X')
	testing.expect(t, mapped)
	unhinted_path :: proc(ahem: ^read_fonts.Font, size: f32, glyph: font_types.Glyph_Id) -> string {
		scaler := force_unhinted(scaler_source_from_font(read_fonts.font_clone(ahem)), size)
		defer scaler_font_destroy(&scaler)
		result := drawn(&scaler, glyph).? or_else Drawn{path = "none"}
		return result.path
	}
	{
		// The control value program: the outline at 13 pixels.
		scaler := scaler_font_hinted(read_fonts.font_clone(&ahem), 12.5, interpreter(classic = true))
		defer scaler_font_destroy(&scaler)
		hinter, is_true_type := scaler.state.(^True_Type_Hinter)
		if !testing.expect(t, is_true_type, "Ahem has glyf outlines") {
			return
		}
		// What a control value program that sets bit 0 of the instruction
		// control flags leaves.
		hinter.instance.graphics.instruct_control |= 1
		testing.expect(t, !is_hinted(&scaler))
		result, ok := drawn(&scaler, glyph).?
		testing.expect(t, ok)
		testing.expect_value(t, result.path, unhinted_path(&ahem, 13.0, glyph))
		testing.expect(t, result.metrics.h_advance == 13.0)
	}
	{
		// The gasp table, here through the policy for a font without
		// instructions: the outline at 12.5 pixels.
		scaler := scaler_font_hinted(read_fonts.font_clone(&ahem), 12.5, interpreter())
		defer scaler_font_destroy(&scaler)
		testing.expect(t, !is_hinted(&scaler))
		result, ok := drawn(&scaler, glyph).?
		testing.expect(t, ok)
		testing.expect_value(t, result.path, unhinted_path(&ahem, 12.5, glyph))
		testing.expect(t, result.path != unhinted_path(&ahem, 13.0, glyph))
		testing.expect(t, result.metrics.h_advance == 13.0)
	}
}

// Returns Tinos named as one of the fonts FreeType knows needs its
// instructions. Borrows `data`, Tinos.
hint_reliant_tinos :: proc(t: ^testing.T, data: []u8) -> read_fonts.Font {
	font := font_from_table_fn(
	t,
	data,
	proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
		if tag == {'n', 'a', 'm', 'e'} {
			// "MingLiU" in UTF-16BE.
			family := "\x00M\x00i\x00n\x00g\x00L\x00i\x00U"
			name := slice.clone_to_dynamic([]u8{0, 0, 0, 1, 0, 18})
			for field in ([?]u16{3, 1, 0x409, 1, u16(len(family)), 0}) {
				append(&name, u8(field >> 8), u8(field))
			}
			append(&name, family)
			return read_fonts.blob_from_dynamic(name), true
		}
		table := table_copy((^[]u8)(env)^, tag) or_return
		return read_fonts.blob_from_dynamic(table), true
	},
	)
	testing.expect(t, read_fonts.font_is_hint_reliant(&font))
	return font
}

// A font that needs its instructions to draw correct contours, which
// FreeType calls "tricky", is run through the interpreter whatever engine is
// asked for, and its glyph programs run without backward compatibility, as
// FreeType runs them. On DFKai-SB and DFTT-L5 this draws every glyph as the
// interpreter does for a monochrome target, which is what Skia asks of
// HintingInstance for such a font.
@(test)
port__scaler__tests__a_hint_reliant_font_runs_its_instructions_natively :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	tricky := hint_reliant_tinos(t, data)
	defer read_fonts.font_destroy(&tricky)
	for classic in ([?]bool{false, true}) {
		scaler := scaler_font_hinted(read_fonts.font_clone(&tricky), 16.0, auto(classic = classic))
		defer scaler_font_destroy(&scaler)
		hinter, ok := scaler.state.(^True_Type_Hinter)
		if !testing.expect(t, ok, "the interpreter runs a hint reliant font") {
			return
		}
		testing.expect(t, is_hinted(&scaler))
		testing.expectf(t, !hint_instance_backward_compatibility(&hinter.instance), "%v", classic)
	}
	// The same font under its own name keeps the engine it asked for.
	plain := scaler_font_hinted(font_make(t, data), 16.0, auto())
	defer scaler_font_destroy(&plain)
	_, is_auto := plain.state.(Instance)
	testing.expect(t, is_auto)
}

// The interpreter hints at a whole pixel size where the font asks for one;
// other engines hint at the size given.
@(test)
port__scaler__tests__hinted_ppem_is_the_size_hinting_runs_at :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	tinos := font_make(t, data)
	defer read_fonts.font_destroy(&tinos)
	head, head_err := read_fonts.table_provider_head(read_fonts.font_tables(&tinos))
	testing.expect(t, head_err == nil)
	whole := .Force_Integer_Ppem in read_fonts.head_flags(&head)
	testing.expect(t, whole, "Tinos asks for whole pixel sizes")
	// The size hinting runs at.
	hinted_ppem :: proc(scaler: ^Scaler_Font) -> Maybe(f32) {
		if hinter, ok := scaler.state.(^True_Type_Hinter); ok && hinter.scale != nil {
			return hinter.ppem
		}
		return scaler.ppem
	}
	scaler := scaler_font_hinted(read_fonts.font_clone(&tinos), 12.5, interpreter())
	defer scaler_font_destroy(&scaler)
	testing.expect(t, scaler.ppem == 12.5)
	testing.expect(t, hinted_ppem(&scaler) == 13.0)
	auto_scaler := scaler_font_hinted(read_fonts.font_clone(&tinos), 12.5, auto())
	defer scaler_font_destroy(&auto_scaler)
	testing.expect(t, hinted_ppem(&auto_scaler) == 12.5)
	unscaled := force_unhinted(scaler_source_from_font(read_fonts.font_clone(&tinos)), nil)
	defer scaler_font_destroy(&unscaled)
	testing.expect(t, hinted_ppem(&unscaled) == nil)
}

// The square glyph of `dropout_font`, with `program` as its instructions: one
// contour through (0, 0), (100, 0), (100, 100) and (0, 100), all on curve. Free
// with `delete`.
dropout_glyph :: proc(program: []u8) -> [dynamic]u8 {
	glyph := make([dynamic]u8)
	be16 :: proc(b: ^[dynamic]u8, v: i16) {
		append(b, u8(u16(v) >> 8), u8(u16(v) & 0xff))
	}
	// The contour count and the bounds.
	for value in ([?]i16{1, 0, 0, 100, 100}) {
		be16(&glyph, value)
	}
	// The contour's last point, then the instructions.
	be16(&glyph, 3)
	be16(&glyph, i16(len(program)))
	append(&glyph, ..program)
	// The flags: on curve, with two byte deltas.
	append(&glyph, 1, 1, 1, 1)
	for delta in ([?]i16{0, 100, 0, -100, 0, 0, 100, 0}) {
		be16(&glyph, delta)
	}
	// `simple_glyph` pads the glyph to an even length before the
	// instructions are spliced in: 14 + 4 + 16 bytes need no padding.
	return glyph
}

// Returns Tinos with one glyph whose program sets `SCANCTRL` to 255 and
// `SCANTYPE` to 0, then fails with a truncated `PUSHB` if `fail` is set.
// Borrows `data`, Tinos.
dropout_font :: proc(t: ^testing.T, data: []u8, fail: bool) -> read_fonts.Font {
	Env :: struct {
		data: []u8,
		fail: bool,
	}
	glyf_of :: proc(env: ^Env) -> [dynamic]u8 {
		program := [?]u8{0xb0, 255, 0x85, 0xb0, 0, 0x8d, 0xb0}
		return dropout_glyph(program[:] if env.fail else program[:6])
	}
	return font_from_table_fn(
		t,
		Env{data, fail},
		proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
			env := (^Env)(env)
			if tag == {'g', 'l', 'y', 'f'} {
				return read_fonts.blob_from_dynamic(glyf_of(env)), true
			}
			if tag == {'l', 'o', 'c', 'a'} {
				base, base_err := read_fonts.font_ref_make(env.data)
				if base_err != nil {
					return {}, false
				}
				maxp, maxp_err := read_fonts.table_provider_maxp(&base)
				if maxp_err != nil {
					return {}, false
				}
				glyf := glyf_of(env)
				defer delete(glyf)
				glyf_len := u32(len(glyf))
				loca := slice.clone_to_dynamic([]u8{0, 0, 0, 0})
				for _ in 0 ..< read_fonts.maxp_num_glyphs(&maxp) {
					append(&loca, u8(glyf_len >> 24), u8(glyf_len >> 16), u8(glyf_len >> 8), u8(glyf_len))
				}
				return read_fonts.blob_from_dynamic(loca), true
			}
			table := table_copy(env.data, tag) or_return
			if tag == {'h', 'e', 'a', 'd'} {
				// Long `loca` offsets.
				table[50], table[51] = 0, 1
			}
			return read_fonts.blob_from_dynamic(table), true
		},
	)
}

// A glyph program that fails after setting the dropout mode keeps that
// mode when hinting is not pedantic, as in FreeType.
@(test)
port__scaler__tests__a_tolerated_program_failure_keeps_its_dropout_control :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	for fail in ([?]bool{false, true}) {
		scaler := scaler_font_hinted(dropout_font(t, data, fail), 16.0, interpreter(.Mono))
		defer scaler_font_destroy(&scaler)
		_, failed := scaler.state.(^Scale_Error)
		testing.expect(t, !failed)
		metrics, err := draw(&scaler, font_types.Glyph_Id(0))
		testing.expectf(t, err == nil, "fail: %v: %v", fail, err)
		testing.expectf(t, metrics.dropout_control == .Simple_With_Stubs, "fail: %v", fail)
	}
}

// The fallback policy grid fits an instructed font whichever maximum profile
// says it has instructions.
@(test)
port__scaler__tests__an_extended_maxp_keeps_grid_fitting :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	Env :: struct {
		data:     []u8,
		extended: bool,
	}
	for extended in ([?]bool{false, true}) {
		font := font_from_table_fn(
		t,
		Env{data, extended},
		proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
			env := (^Env)(env)
			if tag == {'g', 'a', 's', 'p'} {
				return {}, false
			}
			if env.extended && tag == {'m', 'a', 'x', 'p'} {
				return {}, false
			}
			if env.extended && tag == {'M', 'A', 'X', 'P'} {
				maxp := table_copy(env.data, {'m', 'a', 'x', 'p'}) or_return
				// Widen numGlyphs to 24 bits.
				inject_at(&maxp, 4, 0)
				return read_fonts.blob_from_dynamic(maxp), true
			}
			table := table_copy(env.data, tag) or_return
			return read_fonts.blob_from_dynamic(table), true
		},
		)
		scaler := scaler_font_hinted(font, 16.0, interpreter())
		defer scaler_font_destroy(&scaler)
		testing.expectf(t, is_hinted(&scaler), "extended: %v", extended)
	}
}

// The autohinter draws outlines from GLYF and LOCA.
@(test)
port__scaler__tests__autohinter_draws_uppercase_glyf_outlines :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	lower := scaler_font_hinted(font_make(t, data), 16.0, auto())
	defer scaler_font_destroy(&lower)
	upper_data := uppercase_glyf(data)
	defer delete(upper_data)
	upper := scaler_font_hinted(font_make(t, upper_data), 16.0, auto())
	defer scaler_font_destroy(&upper)
	for gid in 0 ..< read_fonts.font_num_glyphs(lower.font) {
		glyph := font_types.Glyph_Id(gid)
		result := drawn(&upper, glyph)
		testing.expectf(t, result != nil, "glyph %d", gid)
		testing.expectf(t, drawn_equal(result, drawn(&lower, glyph)), "glyph %d", gid)
	}
}

// `data` with its `glyf` and `loca` tables renamed `GLYF` and `LOCA`. Free
// with `delete`.
uppercase_glyf :: proc(data: []u8) -> []u8 {
	font := slice.clone(data)
	if len(data) < 12 {
		return font
	}
	count := int(data[4]) << 8 | int(data[5])
	records := slice.reinterpret([][16]u8, font[12:12 + 16 * count])
	for &record in records {
		switch string(record[:4]) {
		case "glyf":
			copy(record[:4], "GLYF")
		case "loca":
			copy(record[:4], "LOCA")
		}
	}
	// The directory stays sorted by tag.
	slice.sort_by(records, proc(a, b: [16]u8) -> bool {
		a, b := a, b
		return string(a[:]) < string(b[:])
	})
	return font
}

// Returns the charstrings of a CID-keyed SFNT CFF font as a standalone
// font, with the private dict of font dict `damaged` made unreadable. Free
// with `delete`.
cid_cff_with_a_bad_private_dict :: proc(t: ^testing.T, data: []u8, damaged: int) -> []u8 {
	raw := slice.clone(standalone_cff(t, data))
	font, err := read_fonts.font_ref_make(data)
	testing.expect(t, err == nil)
	cff, cff_err := read_fonts.table_provider_cff(&font)
	testing.expect(t, cff_err == nil)
	top_dicts := cff.top_dicts
	top, top_ok := read_fonts.v1_index_get(&top_dicts, 0)
	testing.expect(t, top_ok)
	fd_array := -1
	it := read_fonts.entries(top, nil)
	for entry, entry_err in read_fonts.entries_iter_next(&it) {
		if entry_err != .None {
			continue
		}
		if offset, ok := entry.(read_fonts.Entry_Fd_Array_Offset); ok {
			fd_array = int(offset)
			break
		}
	}
	if !testing.expect(t, fd_array >= 0) {
		return raw
	}
	font_dicts, index_err := read_fonts.cff_index_make(raw[fd_array:], false)
	testing.expect(t, index_err == .None)
	font_dict, dict_ok := read_fonts.cff_index_get(&font_dicts, damaged)
	testing.expect(t, dict_ok)
	private: Maybe(read_fonts.Range(int))
	it = read_fonts.entries(font_dict, nil)
	for entry, entry_err in read_fonts.entries_iter_next(&it) {
		if entry_err != .None {
			continue
		}
		if range, ok := entry.(read_fonts.Range(int)); ok {
			private = range
			break
		}
	}
	range, has_range := private.?
	if !testing.expect(t, has_range) {
		return raw
	}
	// A Subrs offset of -1, which no private dict can resolve.
	damage := [?]u8{29, 0xff, 0xff, 0xff, 0xff, 19}
	testing.expect(t, range.end - range.start >= len(damage))
	copy(raw[range.start:range.start + len(damage)], damage[:])
	return raw
}

// A subfont that cannot be read fails only its own glyphs; the others hint
// as they would in the undamaged font.
@(test)
port__scaler__tests__a_bad_subfont_fails_only_its_own_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, NOTO_SANS_JP_CFF) or_else nil
	defer delete(data)
	damaged := 1
	raw := cid_cff_with_a_bad_private_dict(t, data, damaged)
	defer delete(raw)
	cff, cff_err := read_fonts.cff_font_make_cff(raw, 0, nil)
	testing.expect(t, cff_err == .None)
	testing.expect(t, int(read_fonts.cff_font_num_subfonts(&cff)) > damaged)
	theirs := scaler_font_hinted(font_make(t, standalone_cff(t, data)), 16.0, interpreter())
	defer scaler_font_destroy(&theirs)
	ours := scaler_font_hinted(font_make(t, raw), 16.0, interpreter())
	defer scaler_font_destroy(&ours)
	testing.expect(t, is_hinted(&ours))
	count := 0
	for gid in 0 ..< read_fonts.font_num_glyphs(ours.font) {
		glyph := font_types.Glyph_Id(gid)
		index, has_index := read_fonts.cff_font_subfont_index(&cff, glyph)
		if has_index && int(index) == damaged {
			testing.expectf(t, drawn(&ours, glyph) == nil, "glyph %d", gid)
			continue
		}
		testing.expectf(t, drawn_equal(drawn(&ours, glyph), drawn(&theirs, glyph)), "glyph %d", gid)
		count += 1
	}
	testing.expect(t, count > 0)
}

// Linear glyph metrics are the font's, scaled to the size, with extents
// measured from the sources the scaler draws from.
@(test)
port__scaler__tests__linear_glyph_metrics_follow_the_scaler :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	font := font_make(t, data)
	defer read_fonts.font_destroy(&font)
	scaler := scaler_font_hinted(read_fonts.font_clone(&font), 16.0, interpreter())
	defer scaler_font_destroy(&scaler)
	linear := scaler_font_linear_glyph_metrics(&scaler)
	expected := read_fonts.glyph_metrics_scaled_f32(read_fonts.font_glyph_metrics(&font), 16.0)
	differs := false
	for gid in 0 ..< read_fonts.font_num_glyphs(&font) {
		glyph := font_types.Glyph_Id(gid)
		advance := read_fonts.scaled_glyph_metrics_h_advance(&linear, glyph)
		testing.expect_value(t, advance, read_fonts.scaled_glyph_metrics_h_advance(&expected, glyph))
		testing.expect_value(
			t,
			read_fonts.scaled_glyph_metrics_extents(&linear, glyph),
			read_fonts.scaled_glyph_metrics_extents(&expected, glyph),
		)
		// Hinting rounds the drawn advance, which the linear one is not.
		metrics, err := draw(&scaler, glyph)
		testing.expectf(t, err == nil, "glyph %d: %v", gid, err)
		differs |= metrics.h_advance != advance
	}
	testing.expect(t, differs)
	// A scaler drawing only from `COLR` measures nothing in a font without
	// it.
	color := force_unhinted(
		Scaler_Source{font = read_fonts.font_clone(&font), order = read_fonts.GLYPH_SOURCE_ORDER_COLOR},
		16.0,
	)
	defer scaler_font_destroy(&color)
	one := font_types.Glyph_Id(1)
	testing.expect(t, read_fonts.scaled_glyph_metrics_extents(&expected, one) != nil)
	color_metrics := scaler_font_linear_glyph_metrics(&color)
	testing.expect(t, read_fonts.scaled_glyph_metrics_extents(&color_metrics, one) == nil)
}

// The engine a scaler runs follows the options and the font.
@(test)
port__scaler__tests__hint_engine_reports_what_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	tinos_data := read_test_font(t, TINOS_SUBSET) or_else nil
	defer delete(tinos_data)
	tinos := font_make(t, tinos_data)
	defer read_fonts.font_destroy(&tinos)
	cff_data := read_test_font(t, NOTO_SERIF_DISPLAY_TRIMMED) or_else nil
	defer delete(cff_data)
	cff := font_make(t, cff_data)
	defer read_fonts.font_destroy(&cff)
	engine :: proc(font: ^read_fonts.Font, options: Hint_Options) -> Maybe(Hint_Engine) {
		scaler := scaler_font_hinted(read_fonts.font_clone(font), 16.0, options)
		defer scaler_font_destroy(&scaler)
		return testkit.maybe(scaler_font_hint_engine(&scaler))
	}
	testing.expect(t, engine(&tinos, interpreter()) == .True_Type)
	testing.expect(t, engine(&tinos, HINT_OPTIONS_AUTO_FALLBACK) == .True_Type)
	testing.expect(t, engine(&tinos, auto()) == .Auto)
	testing.expect(t, engine(&cff, interpreter()) == .Post_Script)
	// A PostScript font always runs its own hints when they are allowed.
	testing.expect(t, engine(&cff, HINT_OPTIONS_AUTO_FALLBACK) == .Post_Script)
	testing.expect(t, engine(&cff, auto()) == .Auto)
	unhinted := force_unhinted(scaler_source_from_font(read_fonts.font_clone(&tinos)), 16.0)
	defer scaler_font_destroy(&unhinted)
	testing.expect(t, testkit.maybe(scaler_font_hint_engine(&unhinted)) == nil)
}

// Locations

// The coordinates of AVAR2_CHECKER at a location in user space, normalized
// through read_fonts' font model. A default location, which the model keeps as
// no coordinates, has a zero for each axis. Destroy with `location_destroy`.
avar2_checker_location :: proc(t: ^testing.T, avar, avwk: f32) -> Location {
	data := read_test_font(t, AVAR2_CHECKER) or_else nil
	defer delete(data)
	font := font_make(t, data)
	defer read_fonts.font_destroy(&font)
	builder := read_fonts.instance_builder_variations(
		read_fonts.font_instance_builder(&font),
		[]read_fonts.Variation {
			read_fonts.variation_from_string("AVAR", avar),
			read_fonts.variation_from_string("AVWK", avwk),
		},
	)
	instance := read_fonts.instance_builder_build(builder)
	defer read_fonts.font_destroy(&instance)
	location := location_make(int(read_fonts.axes_len(read_fonts.font_axes(&font))))
	copy(location.coords[:], read_fonts.font_normalized_coords(&instance))
	return location
}

@(test)
port__instance__tests__effective_coords :: proc(t: ^testing.T) {
	testkit.begin(t)
	location := avar2_checker_location(t, 50.0, 75.0)
	defer location_destroy(&location)
	loc_ref := location_ref_from_location(&location)
	testing.expect(t, !location_ref_is_default(loc_ref))
	testing.expect_value(t, len(location_ref_effective_coords(loc_ref)), 2)
}

@(test)
port__instance__tests__effective_coords_for_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	location := avar2_checker_location(t, 0.0, 0.0)
	defer location_destroy(&location)
	loc_ref := location_ref_from_location(&location)
	testing.expect(t, location_ref_is_default(loc_ref))
	testing.expect_value(t, len(location_ref_effective_coords(loc_ref)), 0)
	testing.expect_value(t, len(loc_ref), 2)
}

// The autohinter state's cells and references

// A cell runs its initializer once, and returns the same value after.
@(test)
port__outline__autohint__instance__once_runs_init_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	calls := 0
	init :: proc(calls: ^int) -> int {
		calls^ += 1
		return 40 + calls^
	}
	cell: Once(int)
	first := once_get_or_init(&cell, init, &calls)
	testing.expect_value(t, first^, 41)
	testing.expect(t, once_get_or_init(&cell, init, &calls) == first)
	testing.expect_value(t, first^, 41)
	testing.expect_value(t, calls, 1)
}

// Every reference to the located state and its styles frees them once: the
// slot of the font's `Scaling_Data`, an `Instance` and its clone, and the
// styles another location shares. The run's leak check sees one missed.
@(test)
port__outline__autohint__instance__destroy_releases_the_shared_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := Glyph_Style_Map {
		styles = make([dynamic]Glyph_Style, 4),
	}
	styles := Glyph_Styles(support.arc_create(map_, glyph_style_map_destroy))
	widths := make(Unscaled_Widths, 2)
	metrics := make([dynamic]Maybe(Unscaled_Style_Metrics))
	append(&metrics, nil, Unscaled_Style_Metrics{axes = {0 = {widths = widths}}})
	lazy := support.arc_create(
		Unscaled_Style_Metrics_Set_Lazy{metrics = metrics},
		unscaled_style_metrics_set_lazy_destroy,
	)
	state := support.arc_create(
		Located_State{styles = glyph_styles_clone(styles), metrics = lazy},
		located_state_destroy,
	)
	testing.expect_value(t, support.arc_strong_count(styles), 2)
	data: Scaling_Data
	data.autohint[2].value = state
	instance := Instance {
		state  = support.arc_clone(state),
		target = target_default(),
	}
	other := instance_clone(instance)
	testing.expect_value(t, support.arc_strong_count(state), 3)
	scaling_data_destroy(&data)
	instance_destroy(&instance)
	testing.expect(t, instance.state == nil)
	testing.expect_value(t, support.arc_strong_count(other.state), 1)
	instance_destroy(&other)
	// The last reference to the state released its styles; this one is left.
	testing.expect_value(t, support.arc_strong_count(styles), 1)
	glyph_styles_destroy(&styles)
	glyph_styles_destroy(&styles)
}

// The scaler golden test

// Where a corpus font's bytes come from.
Golden_Source :: enum u8 {
	// A file of mln-rs: `dir` is relative to its root, and `path` to
	// `dir`.
	Repo,
	// A macOS font at `path`, used only when its SHA-256 (lowercase hex) is
	// `sha256`.
	System,
	// The first `len` bytes of the corpus entry `of`.
	Truncated,
	// The corpus entry `of` with the `len` bytes from `start` set to `byte`.
	Filled,
}

Golden_Entry :: struct {
	// The name golden rows use for this font.
	name:   string,
	source: Golden_Source,
	dir:    string,
	path:   string,
	sha256: string,
	of:     string,
	start:  int,
	len:    int,
	byte:   u8,
}

ENGINE :: "crates/core/engine"
READ_FONTS :: "third_party/read_fonts"

// The corpus, in the order the goldens visit it.
@(rodata)
golden_corpus := [?]Golden_Entry {
	{name = "cjk-100.otf", source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-100.otf"},
	{name = "cjk-400.otf", source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-400.otf"},
	{name = "cjk-vf.otf", source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-vf.otf"},
	{name = "collection.ttc", source = .Repo, dir = ENGINE, path = "tests/fixtures/collection.ttc"},
	{name = "fraction.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/fraction.ttf"},
	{name = "khmer.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/khmer.ttf"},
	{name = "mac-roman.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/mac-roman.ttf"},
	{name = "serbian-forms.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/serbian-forms.ttf"},
	{name = "unpositioned-marks.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/unpositioned-marks.ttf"},
	{
		name = "noto-sans-devanagari.ttf",
		source = .Repo,
		dir = READ_FONTS,
		path = "testdata/fonts/noto-sans-devanagari.ttf",
	},
	{name = "noto-sans-khmer.ttf", source = .Repo, dir = READ_FONTS, path = "testdata/fonts/noto-sans-khmer.ttf"},
	{name = "noto-sans-myanmar.ttf", source = .Repo, dir = READ_FONTS, path = "testdata/fonts/noto-sans-myanmar.ttf"},
	{name = "trunc-mac-roman.ttf", source = .Truncated, of = "mac-roman.ttf", len = 3454},
	// fpgm starts at 1796: MIRP with an empty stack.
	{name = "fill-fpgm-fraction.ttf", source = .Filled, of = "fraction.ttf", start = 1796, len = 16, byte = 0xff},
	// prep starts at 4204: CALL with an empty stack.
	{name = "fill-prep-mac-roman.ttf", source = .Filled, of = "mac-roman.ttf", start = 4204, len = 8, byte = 0x2b},
	// glyf spans 284..620.
	{
		name = "fill-glyf-serbian-forms.ttf",
		source = .Filled,
		of = "serbian-forms.ttf",
		start = 294,
		len = 50,
		byte = 0xff,
	},
	// CFF2 spans 356..915.
	{name = "fill-cff2-cjk-vf.otf", source = .Filled, of = "cjk-vf.otf", start = 656, len = 100, byte = 0xff},
	{name = "trunc-cjk-vf.otf", source = .Truncated, of = "cjk-vf.otf", len = 4000},
	{
		name = "system-lastresort.otf",
		source = .System,
		path = "/System/Library/Fonts/LastResort.otf",
		sha256 = "c6fd31c2d68597249258d931c88b28060b545599d4817559245db33ebea82bcb",
	},
	{
		name = "system-geneva.ttf",
		source = .System,
		path = "/System/Library/Fonts/Geneva.ttf",
		sha256 = "dee335fb5951cd4793e2cc6640061460d5531df578e6e987d444ffa7be4b4496",
	},
	{
		name = "system-nisc18030.ttf",
		source = .System,
		path = "/System/Library/Fonts/Supplemental/NISC18030.ttf",
		sha256 = "16873a59395e34beeaa8e79d20a2ba437711352c59aa438bb1fe491aec6c4401",
	},
	{
		name = "system-raanana.ttc",
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Raanana.ttc",
		sha256 = "471b7adcea8cd54842b1fa4da8b6afc49d0ec98dfc0c6d7a22d30fb6a2ba7e13",
	},
	{
		name = "system-helvetica.ttc",
		source = .System,
		path = "/System/Library/Fonts/Helvetica.ttc",
		sha256 = "658718d77497145281cb0ec45ff2fe7c6e18062b2a38f837d0d792d9be3a9ba3",
	},
	{
		name = "system-arial.ttf",
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Arial.ttf",
		sha256 = "525979822591a3447cfc49d943d6f7683508e25543407871c0ed8fed05fd2bd9",
	},
	{
		name = "system-tahoma.ttf",
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Tahoma.ttf",
		sha256 = "359413e76969fc8a03e0acf91b355a98bb13c42472614e54bff5c8e4f4817fbb",
	},
	{
		name = "system-stixgeneral.otf",
		source = .System,
		path = "/System/Library/Fonts/Supplemental/STIXGeneral.otf",
		sha256 = "5add3f3f2bd7fd897d2fa5ccbe468607c52111dc44cdfaaf2d851a574f5357a7",
	},
	{
		name = "system-notosansjavanese.otf",
		source = .System,
		path = "/System/Library/Fonts/Supplemental/NotoSansJavanese-Regular.otf",
		sha256 = "18254c5855aa9ec145cbcbf3c2db69daf52f323e3ac2b049d137b6ec85c50a28",
	},
	{
		name = "system-newyork.ttf",
		source = .System,
		path = "/System/Library/Fonts/NewYork.ttf",
		sha256 = "2f2a5b0e743cd2d954dd407a7281dc0e974d93144c0cdbbc82fee43c32caa926",
	},
}

// The size every sampled glyph is drawn at: mln-rs's `SDF_FONT_SIZE`.
GOLDEN_PPEM :: f32(24.0)

// Further sizes, each drawing every fourth sampled glyph.
golden_extra_ppems := [?]f32{9.5, 13.0}

// The variation every variable font is also drawn at.
GOLDEN_INSTANCE_WGHT :: f32(700.0)

// The bytes of a corpus entry (free them with `delete`), or `ok = false`
// for a system font that is missing or whose hash differs from the recorded
// one. A repository file that can't be read fails the test.
golden_read :: proc(t: ^testing.T, entry: Golden_Entry) -> (data: []u8, ok: bool) {
	switch entry.source {
	case .Repo:
		return testkit.read_crate_file(t, entry.dir, entry.path)
	case .System:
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
	case .Truncated, .Filled:
		for base in golden_corpus {
			if base.name != entry.of {
				continue
			}
			data = golden_read(t, base) or_return
			if entry.source == .Truncated {
				truncated := slice.clone(data[:entry.len])
				delete(data)
				return truncated, true
			}
			slice.fill(data[entry.start:entry.start + entry.len], entry.byte)
			return data, true
		}
		testing.expectf(t, false, "no corpus entry %s", entry.of)
	}
	return nil, false
}

// An `f32` as goldens write it: `0x` and its IEEE bits as eight lowercase
// hex digits.
golden_f32 :: proc(b: ^strings.Builder, x: f32) {
	fmt.sbprintf(b, "0x%08x", transmute(u32)x)
}

golden_maybe_f32 :: proc(b: ^strings.Builder, x: Maybe(f32)) {
	if v, ok := x.?; ok {
		golden_f32(b, v)
	} else {
		strings.write_string(b, "none")
	}
}

// Records path commands as text: `M x y`, `L x y`, `Q cx cy x y`,
// `C cx0 cy0 cx1 cy1 x y` and `Z`, with coordinates as `golden_f32`,
// separated by spaces.
Recorder :: struct {
	sink: read_fonts.Path_Sink,
	text: strings.Builder,
}

@(rodata)
recorder_vtable := read_fonts.Path_Sink_VTable {
	move_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		recorder_command(container_of(sink, Recorder, "sink"), "M", {x, y})
	},
	line_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		recorder_command(container_of(sink, Recorder, "sink"), "L", {x, y})
	},
	quad_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, x, y: f32) {
		recorder_command(container_of(sink, Recorder, "sink"), "Q", {cx0, cy0, x, y})
	},
	curve_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		recorder_command(container_of(sink, Recorder, "sink"), "C", {cx0, cy0, cx1, cy1, x, y})
	},
	close = proc(sink: ^read_fonts.Path_Sink) {
		recorder_command(container_of(sink, Recorder, "sink"), "Z", {})
	},
}

// An empty recorder, its text from `allocator`.
recorder_make :: proc(allocator := context.allocator) -> Recorder {
	return Recorder{sink = {vtable = &recorder_vtable}, text = strings.builder_make(allocator)}
}

recorder_command :: proc(self: ^Recorder, op: string, values: []f32) {
	if strings.builder_len(self.text) != 0 {
		strings.write_byte(&self.text, ' ')
	}
	strings.write_string(&self.text, op)
	for v in values {
		strings.write_byte(&self.text, ' ')
		golden_f32(&self.text, v)
	}
}

golden_engine_text :: proc(engine: Maybe(Hint_Engine)) -> string {
	if e, ok := engine.?; ok {
		switch e {
		case .True_Type:
			return "TrueType"
		case .Post_Script:
			return "PostScript"
		case .Auto:
			return "Auto"
		}
	}
	return "none"
}

golden_source_text :: proc(source: Maybe(read_fonts.Outline_Source)) -> string {
	if s, ok := source.?; ok {
		switch s {
		case .Varc:
			return "Varc"
		case .Glyf:
			return "Glyf"
		case .Cff2:
			return "Cff2"
		case .Cff:
			return "Cff"
		case .Type1:
			return "Type1"
		}
	}
	return "none"
}

// The dropout control as testdata/outlines.tsv names it.
golden_dropout_text :: proc(dropout: read_fonts.Dropout_Control) -> string {
	switch dropout {
	case .Ignore:
		return "Ignore"
	case .Simple:
		return "Simple"
	case .Simple_With_Stubs:
		return "SimpleWithStubs"
	case .Smart:
		return "Smart"
	case .Smart_With_Stubs:
		return "SmartWithStubs"
	}
	return ""
}

// The glyphs drawn from a face of `count` glyphs: the first eight, 24 spread
// over the rest, the first glyph past the end and 65535, in increasing order
// without repeats. In temp memory.
golden_sample :: proc(count: u32) -> []u32 {
	glyphs := make([dynamic]u32, context.temp_allocator)
	for g in 0 ..< min(count, 8) {
		append(&glyphs, g)
	}
	if count > 8 {
		for i in 0 ..< u64(24) {
			append(&glyphs, 8 + u32(i * u64(count - 8) / 24))
		}
	}
	append(&glyphs, count)
	append(&glyphs, 65535)
	slice.sort(glyphs[:])
	unique := slice.unique(glyphs[:])
	return unique
}

// The memory a draw is given: scratch (0) or a buffer of this many bytes.
Golden_Memory :: distinct int

golden_memory_text :: proc(b: ^strings.Builder, memory: Golden_Memory) {
	if memory == 0 {
		strings.write_string(b, "scratch")
	} else {
		fmt.sbprintf(b, "buf%d", int(memory))
	}
}

// Appends one outlines.tsv row for `glyph` drawn by `scaler`.
golden_draw_row :: proc(
	out: ^strings.Builder,
	name: string,
	face: u32,
	instance: string,
	scaler: ^Scaler_Font,
	ppem: f32,
	glyph: u32,
	memory: Golden_Memory,
) {
	id := font_types.Glyph_Id(glyph)
	metrics := scaler_font_linear_glyph_metrics(scaler)
	linear := read_fonts.scaled_glyph_metrics_h_advance(&metrics, id)
	fmt.sbprintf(out, "%s\t%d\t%s\t", name, face, instance)
	golden_f32(out, ppem)
	fmt.sbprintf(out, "\t%d\t", glyph)
	golden_memory_text(out, memory)
	strings.write_byte(out, '\t')
	golden_f32(out, linear)
	outline, ok := scaler_font_outline(scaler, id)
	if !ok {
		strings.write_string(out, "\tnone\n")
		return
	}
	fmt.sbprintf(out, "\t%s", golden_source_text(scaler_outline_source(&outline)))
	path := recorder_make()
	defer strings.builder_destroy(&path.text)
	buffer := make([]u8, int(memory))
	defer delete(buffer)
	draw_memory: read_fonts.Draw_Memory = read_fonts.Draw_Memory_Scratch{}
	if memory != 0 {
		draw_memory = buffer
	}
	drawn, err := scaler_outline_draw(&outline, draw_memory, &path.sink)
	if err == nil {
		strings.write_string(out, "\tok\t")
		golden_maybe_f32(out, drawn.h_advance)
		strings.write_byte(out, '\t')
		golden_maybe_f32(out, drawn.x_bearing)
		fmt.sbprintf(
			out,
			"\t%v\t%s\t%s\n",
			drawn.has_overlaps,
			golden_dropout_text(drawn.dropout_control),
			strings.to_string(path.text),
		)
	} else {
		strings.write_string(out, "\terr\t")
		scale_error_format(out, err)
		strings.write_byte(out, '\n')
	}
}

// Compares `actual` with the golden `testdata/<rel>`, without the lines of
// the `skipped` fonts, failing the test at the first line that differs (or
// when the golden can't be read).
golden_expect :: proc(t: ^testing.T, rel: string, actual: string, skipped: []string = nil, loc := #caller_location) {
	want := read_test_font(t, strings.concatenate({"testdata/", rel}, context.temp_allocator)) or_else nil
	if want == nil {
		return
	}
	defer delete(want)
	if len(skipped) == 0 {
		golden_compare(t, rel, string(want), actual, loc)
		return
	}
	kept := strings.builder_make()
	defer strings.builder_destroy(&kept)
	rest := string(want)
	for line in strings.split_lines_iterator(&rest) {
		if name, _, _ := strings.partition(line, "\t"); !slice.contains(skipped, name) {
			strings.write_string(&kept, line)
			strings.write_byte(&kept, '\n')
		}
	}
	golden_compare(t, rel, strings.to_string(kept), actual, loc)
}

// Compares `actual`, the lines of the macOS font `name`, with the digest that
// `testdata/<rel>` has in their place: `<name>\tsha256:<hex>`.
golden_expect_digest :: proc(t: ^testing.T, rel, name, actual: string, loc := #caller_location) {
	golden, ok := read_test_font(t, strings.concatenate({"testdata/", rel}, context.temp_allocator))
	if !ok {
		return
	}
	defer delete(golden)
	prefix := strings.concatenate({name, "\tsha256:"}, context.temp_allocator)
	rest := string(golden)
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, prefix) {
			file := strings.concatenate({"skrifa/", name, ".", rel}, context.temp_allocator)
			testkit.expect_sha256(t, file, line[len(prefix):], actual, loc)
			return
		}
	}
	testing.expectf(t, false, "%s has no digest of %s", rel, name, loc = loc)
}

// Compares two texts, failing the test at the first line that differs.
golden_compare :: proc(t: ^testing.T, name, want, actual: string, loc := #caller_location) {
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

// A font of the corpus at one location, with its golden label.
Golden_Instance :: struct {
	label: string,
	font:  read_fonts.Font, // Owned.
}

// What the oracle draws from the corpus, hinted at 24 ppem (and 9.5 and 13 for
// some glyphs) with `HINT_OPTIONS_AUTO_FALLBACK`, as `testdata/fonts.tsv` and
// `testdata/outlines.tsv` record it.
@(test)
port__scaler__golden__scaler_draws_the_corpus_as_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := strings.builder_make()
	defer strings.builder_destroy(&fonts)
	outlines := strings.builder_make()
	defer strings.builder_destroy(&outlines)
	strings.write_string(&fonts, "# font\tface\tinstance\tglyphs\tengine\toutline_source\n")
	strings.write_string(
		&outlines,
		"# font\tface\tinstance\tppem\tglyph\tmemory\tlinear_advance\tsource\tresult\th_advance\tx_bearing\thas_overlaps\tdropout_control\tpath\n",
	)
	// The fonts whose lines are not in `fonts` and `outlines`.
	skipped := make([dynamic]string)
	defer delete(skipped)
	for entry in golden_corpus {
		fonts_start, outlines_start := strings.builder_len(fonts), strings.builder_len(outlines)
		data, ok := golden_read(t, entry)
		if !ok {
			append(&skipped, entry.name)
			continue
		}
		defer delete(data)
		face_count := u32(1)
		if file, err := read_fonts.file_make(data); err == nil {
			if collection, is_collection := &file.(read_fonts.Collection); is_collection {
				face_count = read_fonts.collection_len(collection)
			}
		}
		for face in 0 ..< face_count {
			glyph_count := u32(0)
			if font_ref, err := read_fonts.font_ref_from_index(data, face); err == nil {
				if maxp, maxp_err := read_fonts.table_provider_expect_table(&font_ref, read_fonts.Maxp);
				   maxp_err == nil {
					glyph_count = u32(read_fonts.maxp_num_glyphs(&maxp))
				}
			}
			font, font_ok := read_fonts.font_make(read_fonts.source_from_blob(data), face)
			if !font_ok {
				fmt.sbprintf(&fonts, "%s\t%d\tdefault\t%d\tno font\n", entry.name, face, glyph_count)
				continue
			}
			instances := make([dynamic]Golden_Instance, context.temp_allocator)
			append(&instances, Golden_Instance{label = "default", font = font})
			if !read_fonts.axes_is_empty(read_fonts.font_axes(&font)) {
				bold := font_with_weight(&font, GOLDEN_INSTANCE_WGHT)
				append(&instances, Golden_Instance{label = "wght=700", font = bold})
			}
			for &instance in instances {
				defer read_fonts.font_destroy(&instance.font)
				scaler := scaler_font_hinted(
					read_fonts.font_clone(&instance.font),
					GOLDEN_PPEM,
					HINT_OPTIONS_AUTO_FALLBACK,
				)
				defer scaler_font_destroy(&scaler)
				fmt.sbprintf(
					&fonts,
					"%s\t%d\t%s\t%d\t%s\t%s\n",
					entry.name,
					face,
					instance.label,
					glyph_count,
					golden_engine_text(testkit.maybe(scaler_font_hint_engine(&scaler))),
					golden_source_text(testkit.maybe(scaler_font_outline_source(&scaler))),
				)
				glyphs := golden_sample(glyph_count)
				for glyph, i in glyphs {
					golden_draw_row(&outlines, entry.name, face, instance.label, &scaler, GOLDEN_PPEM, glyph, 0)
					if i % 8 == 0 {
						for len_ in ([?]Golden_Memory{16, 65536}) {
							golden_draw_row(
								&outlines,
								entry.name,
								face,
								instance.label,
								&scaler,
								GOLDEN_PPEM,
								glyph,
								len_,
							)
						}
					}
				}
				for ppem in golden_extra_ppems {
					extra := scaler_font_hinted(
						read_fonts.font_clone(&instance.font),
						ppem,
						HINT_OPTIONS_AUTO_FALLBACK,
					)
					defer scaler_font_destroy(&extra)
					for i := 0; i < len(glyphs); i += 4 {
						golden_draw_row(&outlines, entry.name, face, instance.label, &extra, ppem, glyphs[i], 0)
					}
				}
			}
		}
		if entry.source == .System {
			golden_expect_digest(t, "fonts.tsv", entry.name, strings.to_string(fonts)[fonts_start:])
			golden_expect_digest(t, "outlines.tsv", entry.name, strings.to_string(outlines)[outlines_start:])
			resize(&fonts.buf, fonts_start)
			resize(&outlines.buf, outlines_start)
			append(&skipped, entry.name)
		}
	}
	golden_expect(t, "fonts.tsv", strings.to_string(fonts), skipped[:])
	golden_expect(t, "outlines.tsv", strings.to_string(outlines), skipped[:])
}

// Texts of errors

// The texts of `Draw_Error` and `Scale_Error`.
@(test)
port__outline__error__each_variant_displays_its_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyph := font_types.Glyph_Id(7)
	hinting := read_fonts.Hint_Error {
		program = .Font,
		pc      = 3,
		kind    = read_fonts.Hint_Error_Kind_Value_Stack_Underflow{},
	}
	hinting_text := strings.builder_make(context.temp_allocator)
	read_fonts.hint_error_format(&hinting_text, hinting)
	testing.expect(t, strings.builder_len(hinting_text) != 0)
	Case :: struct {
		error: Draw_Error,
		text:  string,
	}
	cases := [?]Case {
		{nil, ""},
		{Draw_Error_No_Sources{}, "No glyph sources are available for the given font"},
		{Draw_Error_Glyph_Not_Found(glyph), "Glyph GID_7 was not found in the given font"},
		{Draw_Error_Insufficient_Memory{}, "exceeded memory limits"},
		{
			Draw_Error_Recursion_Limit_Exceeded(glyph),
			"Recursion limit (64) exceeded when loading composite component GID_7",
		},
		{Draw_Error_Too_Many_Points(glyph), "Glyph GID_7 contains more than 64k points"},
		{Draw_Error_Hinting_Failed(hinting), strings.to_string(hinting_text)},
		{Draw_Error_Invalid_Anchor_Point{glyph, 9}, "Invalid anchor point index (9) for composite glyph GID_7"},
		{draw_error_from_cff_error(.Malformed), "font data was malformed"},
		{draw_error_from_cff_error(.None), ""},
		{Draw_Error_Malformed{}, "font data was absent or malformed"},
		{Draw_Error_Harf_Buzz_Hinting_Unsupported{}, "HarfBuzz style paths with hinting is not (yet?) supported"},
	}
	for c in cases {
		b := strings.builder_make(context.temp_allocator)
		draw_error_format(&b, c.error)
		testing.expect_value(t, strings.to_string(b), c.text)
	}
	b := strings.builder_make(context.temp_allocator)
	scale_error_format(&b, Scale_Error_Glyph_Not_Found(glyph))
	testing.expect_value(t, strings.to_string(b), "glyph GID_7 has no outline")
}

// Threads

// The glyphs one scaler draws, on threads that start together and share what it
// computes on first use, are those a scaler draws alone.
@(test)
port__scaler__threads_draw_from_one_scaler :: proc(t: ^testing.T) {
	testkit.begin(t)
	Worker :: struct {
		scaler: ^Scaler_Font, // Borrowed: valid until the thread is joined.
		start:  ^sync.Barrier,
		text:   strings.Builder, // Owned.
	}
	draw_all :: proc(scaler: ^Scaler_Font, out: ^strings.Builder) {
		for glyph in golden_sample(read_fonts.font_num_glyphs(scaler.font)) {
			golden_draw_row(out, "", 0, "", scaler, GOLDEN_PPEM, glyph, 0)
		}
	}
	for name in ([?]string{NOTOSERIFTC_AUTOHINT_METRICS, VAZIRMATN_VAR, TINOS_SUBSET, CANTARELL_VF_TRIMMED}) {
		data := read_test_font(t, name) or_else nil
		defer delete(data)
		font := font_make(t, data)
		defer read_fonts.font_destroy(&font)
		// Another font, so that nothing is shared with the threads' one.
		alone_font := font_make(t, data)
		alone := scaler_font_hinted(alone_font, GOLDEN_PPEM, HINT_OPTIONS_AUTO_FALLBACK)
		defer scaler_font_destroy(&alone)
		want := strings.builder_make()
		defer strings.builder_destroy(&want)
		draw_all(&alone, &want)

		scaler := scaler_font_hinted(read_fonts.font_clone(&font), GOLDEN_PPEM, HINT_OPTIONS_AUTO_FALLBACK)
		defer scaler_font_destroy(&scaler)
		start: sync.Barrier
		workers: [4]Worker
		sync.barrier_init(&start, len(workers))
		threads: [len(workers)]^thread.Thread
		for &worker, i in workers {
			worker = Worker{&scaler, &start, strings.builder_make()}
			threads[i] = thread.create_and_start_with_poly_data(&worker, proc(worker: ^Worker) {
					defer runtime.free_all(context.temp_allocator)
					sync.barrier_wait(worker.start)
					draw_all(worker.scaler, &worker.text)
				}, context)
		}
		for &worker, i in workers {
			thread.join(threads[i])
			thread.destroy(threads[i])
			testing.expectf(
				t,
				strings.to_string(worker.text) == strings.to_string(want),
				"%s: thread %d differs",
				name,
				i,
			)
			strings.builder_destroy(&worker.text)
		}
	}
}

// Damaged fonts

// The fonts the damage golden damages, by their paths in mln-rs. Mirrors the
// oracle's `FONTS`.
@(rodata)
damage_fonts := [?]string {
	"crates/core/engine/tests/fixtures/bare.cff",
	"crates/core/engine/tests/fixtures/cjk-400.otf",
	"crates/core/engine/tests/fixtures/cjk-vf.otf",
	"crates/core/engine/tests/fixtures/collection.ttc",
	"crates/core/engine/tests/fixtures/fraction.ttf",
	"crates/core/engine/tests/fixtures/khmer.ttf",
	"crates/core/engine/tests/fixtures/mac-roman.ttf",
	"crates/core/engine/tests/fixtures/serbian-forms.ttf",
	"crates/core/engine/tests/fixtures/unpositioned-marks.ttf",
	"third_party/read_fonts/testdata/cff-01/noto-serif-display-trimmed.ttf",
	"third_party/read_fonts/testdata/cff-02/NotoSansJP-Regular.subset.otf",
	"third_party/read_fonts/testdata/cff-02/NotoSansJP-VF.subset.otf",
	"third_party/read_fonts/testdata/cff-02/cantarell_vf_trimmed.ttf",
	"third_party/read_fonts/testdata/cff-02/material_icons_subset.ttf",
	"third_party/read_fonts/testdata/cff-02/material_icons_subset_matrix.ttf",
	"third_party/read_fonts/testdata/model-font-01/fonts/ahem.ttf",
	"third_party/read_fonts/testdata/model-font-01/fonts/tinos_subset.ttf",
	"third_party/read_fonts/testdata/model-font-01/fonts/vazirmatn_var_trimmed.ttf",
	"third_party/read_fonts/testdata/model-font-02/fonts/Amstelvar-avar2.A.ttf",
	"third_party/read_fonts/testdata/model-font-02/fonts/mplus1code_vertical_subset.ttf",
	"third_party/read_fonts/testdata/model-metrics-01/fonts/negative_var_advances.ttf",
	"third_party/read_fonts/testdata/model-outline-01/fonts/cubic_glyf.ttf",
	"third_party/read_fonts/testdata/model-varc-01/fonts/material_symbols_subset.ttf",
	"third_party/read_fonts/testdata/model-varc-01/fonts/varc-6868.ttf",
	"third_party/read_fonts/testdata/model-varc-01/fonts/varc-ac01-conditional.ttf",
	"third_party/read_fonts/testdata/model-varc-01/fonts/varc-static-gvar.ttf",
	"third_party/read_fonts/testdata/type1-01/notoserif-regular.subset.pfa",
	"third_party/skrifa/testdata/autohint-outline-07/fonts/mostly_off_curve.ttf",
	"third_party/skrifa/testdata/autohint-outline-07/fonts/starts_off_curve.ttf",
	"third_party/skrifa/testdata/autohint-style-06/fonts/autohint_cmap.ttf",
	"third_party/skrifa/testdata/autohint-topo-09/fonts/notoserifhebrew_autohint_metrics.ttf",
	"third_party/skrifa/testdata/autohint-topo-09/fonts/notoseriftc_autohint_metrics.ttf",
	"third_party/skrifa/testdata/cff-hint-05/fonts/charstring_path_ops.ttf",
	"third_party/skrifa/testdata/fonts/avar2checker.ttf",
	"third_party/skrifa/testdata/fonts/cousine_hint_subset.ttf",
	"third_party/skrifa/testdata/fonts/cvar.ttf",
	"third_party/skrifa/testdata/fonts/notoserif_autohint_shaping.ttf",
	"third_party/skrifa/testdata/fonts/tthint_subset.ttf",
}

// How many cases the golden holds.
DAMAGE_CASES :: 2000

// The tables whose damage is worth more tries than another table's.
@(rodata)
damage_tags := [?]string {
	"CFF ",
	"CFF2",
	"GDEF",
	"GSUB",
	"VARC",
	"avar",
	"cmap",
	"cvar",
	"cvt ",
	"fpgm",
	"gasp",
	"glyf",
	"gvar",
	"head",
	"hhea",
	"hmtx",
	"loca",
	"maxp",
	"prep",
}

// splitmix64, as the oracle's `Rng`.
damage_next :: proc(rng: ^u64) -> u64 {
	rng^ += 0x9E3779B97F4A7C15
	z := rng^
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}

damage_below :: proc(rng: ^u64, n: int) -> int {
	return int(damage_next(rng) % u64(n))
}

Damage_Table :: struct {
	tag:   string,
	start: int,
	len:   int,
}

damage_be32 :: proc(data: []u8, at: int) -> int {
	if at + 4 > len(data) {
		return 0
	}
	return int(u32(data[at]) << 24 | u32(data[at + 1]) << 16 | u32(data[at + 2]) << 8 | u32(data[at + 3]))
}

// The tags and ranges of `data`'s tables, those that lie in the file, in
// temp memory. None for a file that is not one sfnt.
damage_tables :: proc(data: []u8) -> []Damage_Table {
	tables := make([dynamic]Damage_Table, context.temp_allocator)
	if len(data) < 12 {
		return nil
	}
	switch string(data[:4]) {
	case "\x00\x01\x00\x00", "OTTO", "true":
	case:
		return nil
	}
	count := int(data[4]) << 8 | int(data[5])
	for i in 0 ..< count {
		at := 12 + 16 * i
		start, len_ := damage_be32(data, at + 8), damage_be32(data, at + 12)
		if at + 16 <= len(data) && len_ > 0 && start + len_ <= len(data) {
			append(&tables, Damage_Table{strings.clone(string(data[at:at + 4]), context.temp_allocator), start, len_})
		}
	}
	return tables[:]
}

// Hides the font and control value programs of `data` and clears `maxp`'s
// maxSizeOfInstructions, so that the automatic hinter draws it.
damage_unhint :: proc(data: []u8) {
	if len(damage_tables(data)) == 0 {
		return
	}
	count := int(data[4]) << 8 | int(data[5])
	for i in 0 ..< count {
		at := 12 + 16 * i
		if at + 16 > len(data) {
			break
		}
		switch string(data[at:at + 4]) {
		case "fpgm", "prep":
			data[at] = 'x'
		case "maxp":
			start := damage_be32(data, at + 8)
			if damage_be32(data, at + 12) >= 28 && start + 28 <= len(data) {
				slice.fill(data[start + 26:start + 28], 0)
			}
		}
	}
}

// Overwrites up to four places of `data`, and one time in 32 cuts it short:
// returns what is left of it.
damage :: proc(rng: ^u64, data: []u8) -> []u8 {
	tables := damage_tables(data)
	count := damage_below(rng, 5)
	for _ in 0 ..< count {
		at := damage_below(rng, len(data))
		if len(tables) != 0 && damage_below(rng, 10) != 0 {
			table := tables[damage_below(rng, len(tables))]
			for _ in 0 ..< 3 {
				if slice.contains(damage_tags[:], table.tag) {
					break
				}
				table = tables[damage_below(rng, len(tables))]
			}
			reach := min(table.len, 64) if damage_below(rng, 2) == 0 else table.len
			at = table.start + damage_below(rng, reach)
		}
		switch damage_below(rng, 5) {
		case 0:
			data[at] = u8(damage_next(rng))
		case 1:
			data[at] ~= 1 << uint(damage_below(rng, 8))
		case 2:
			data[at] = 0xff
		case 3:
			data[at] = 0
		case:
			data[at] = u8(damage_next(rng))
			if at + 1 < len(data) {
				data[at + 1] = u8(damage_next(rng))
			}
		}
	}
	if damage_below(rng, 32) == 0 {
		return data[:damage_below(rng, len(data))]
	}
	return data
}

// Records a path as `Recorder` does, with every NaN one: which one arithmetic
// makes is not specified.
damage_f32 :: proc(b: ^strings.Builder, x: f32) {
	if math.is_nan(x) {
		strings.write_string(b, "nan")
	} else {
		golden_f32(b, x)
	}
}

damage_maybe_f32 :: proc(b: ^strings.Builder, x: Maybe(f32)) {
	if v, ok := x.?; ok {
		damage_f32(b, v)
	} else {
		strings.write_string(b, "none")
	}
}

// `Recorder`, over `damage_f32`.
Damage_Path :: struct {
	sink: read_fonts.Path_Sink,
	text: ^strings.Builder,
}

damage_command :: proc(sink: ^read_fonts.Path_Sink, op: string, values: []f32) {
	text := container_of(sink, Damage_Path, "sink").text
	if strings.builder_len(text^) != 0 {
		strings.write_byte(text, ' ')
	}
	strings.write_string(text, op)
	for v in values {
		strings.write_byte(text, ' ')
		damage_f32(text, v)
	}
}

@(rodata)
damage_path_vtable := read_fonts.Path_Sink_VTable {
	move_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		damage_command(sink, "M", {x, y})
	},
	line_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		damage_command(sink, "L", {x, y})
	},
	quad_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, x, y: f32) {
		damage_command(sink, "Q", {cx0, cy0, x, y})
	},
	curve_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		damage_command(sink, "C", {cx0, cy0, cx1, cy1, x, y})
	},
	close = proc(sink: ^read_fonts.Path_Sink) {
		damage_command(sink, "Z", {})
	},
}

damage_draw :: proc(out: ^strings.Builder, outline: ^Scaler_Outline) {
	text := strings.builder_make(context.temp_allocator)
	path := Damage_Path{{vtable = &damage_path_vtable}, &text}
	drawn, err := scaler_outline_draw(outline, read_fonts.Draw_Memory_Scratch{}, &path.sink)
	if err != nil {
		// The path so far is not part of the contract.
		strings.write_string(out, " err ")
		scale_error_format(out, err)
		strings.write_byte(out, '\n')
		return
	}
	strings.write_byte(out, ' ')
	damage_maybe_f32(out, drawn.h_advance)
	strings.write_byte(out, ' ')
	damage_maybe_f32(out, drawn.x_bearing)
	fmt.sbprintf(
		out,
		" %v %s %s\n",
		drawn.has_overlaps,
		golden_dropout_text(drawn.dropout_control),
		strings.to_string(text),
	)
}

// The text the hash of case `index` covers, in temp memory: what the oracle's
// `case` writes.
damage_case :: proc(index: u64, fonts: [][]u8, names: []string) -> string {
	out := strings.builder_make(context.temp_allocator)
	rng := index * 0xD1342543DE82EF95
	font_index := damage_below(&rng, len(fonts))
	data := slice.clone(fonts[font_index], context.temp_allocator)
	if damage_below(&rng, 2) == 0 {
		damage_unhint(data)
	}
	data = damage(&rng, data)
	ppem := f32(24.0)
	switch damage_below(&rng, 16) {
	case 0:
		special := [3]f32{0.0, 100.0, 5000.0}
		ppem = special[damage_below(&rng, len(special))]
	case 1 ..= 8:
	case:
		ppem = 4.0 + f32(damage_below(&rng, 1024)) / 16.0
	}
	weight := damage_below(&rng, 1100)
	varied := damage_below(&rng, 2) == 0
	name := names[font_index]
	if slash := strings.last_index_byte(name, '/'); slash >= 0 {
		name = name[slash + 1:]
	}
	fmt.sbprintf(&out, "%s %d ", name, len(data))
	damage_f32(&out, ppem)
	fmt.sbprintf(&out, " %d\n", weight)

	glyph_count := 0
	if font, err := read_fonts.font_ref_from_index(data, 0); err == nil {
		if maxp, maxp_err := read_fonts.table_provider_maxp(&font); maxp_err == nil {
			glyph_count = int(read_fonts.maxp_num_glyphs(&maxp))
		}
		charmap := font_ref_charmap(&font)
		strings.write_string(&out, "map")
		for _ in 0 ..< 24 {
			glyph, _ := charmap_map(&charmap, 32 + u32(damage_below(&rng, 0x800)))
			fmt.sbprintf(&out, " %d", u32(glyph))
		}
		axes := font_ref_axes(&font)
		location := axis_collection_location(
			&axes,
			{variation_setting_from_string("wght", f32(weight))},
			context.temp_allocator,
		)
		location_ref: Location_Ref
		if varied {
			location_ref = location_ref_from_location(&location)
		}
		metrics := font_ref_glyph_metrics(&font, Size(ppem), location_ref)
		strings.write_string(&out, "\nadvances")
		for _ in 0 ..< 8 {
			glyph := font_types.Glyph_Id(u32(damage_below(&rng, glyph_count + 2)))
			strings.write_byte(&out, ' ')
			if advance, ok := glyph_metrics_advance_width(&metrics, glyph); ok {
				damage_f32(&out, advance)
			} else {
				strings.write_string(&out, "none")
			}
		}
		strings.write_byte(&out, '\n')
	} else {
		strings.write_string(&out, "no font\n")
	}

	font, font_ok := read_fonts.font_make(read_fonts.source_from_blob(data), 0)
	if !font_ok {
		strings.write_string(&out, "no model\n")
		return strings.to_string(out)
	}
	if varied && !read_fonts.axes_is_empty(read_fonts.font_axes(&font)) {
		instance := font_with_weight(&font, f32(weight))
		read_fonts.font_destroy(&font)
		font = instance
	}
	unhinted := force_unhinted(scaler_source_from_font(read_fonts.font_clone(&font)), ppem)
	defer scaler_font_destroy(&unhinted)
	scaler := scaler_font_hinted(font, ppem, HINT_OPTIONS_AUTO_FALLBACK)
	defer scaler_font_destroy(&scaler)
	fmt.sbprintf(
		&out,
		"%s %s\n",
		golden_engine_text(testkit.maybe(scaler_font_hint_engine(&scaler))),
		golden_source_text(testkit.maybe(scaler_font_outline_source(&scaler))),
	)
	for i in 0 ..< 12 {
		glyph := u32(i) if i < 4 else u32(damage_below(&rng, glyph_count + 2))
		id := font_types.Glyph_Id(glyph)
		metrics := scaler_font_linear_glyph_metrics(&scaler)
		fmt.sbprintf(&out, "%d ", glyph)
		damage_f32(&out, read_fonts.scaled_glyph_metrics_h_advance(&metrics, id))
		outline, ok := scaler_font_outline(&scaler, id)
		if !ok {
			strings.write_string(&out, " none\n")
			continue
		}
		damage_draw(&out, &outline)
		// Without hinting the advance keeps its fraction.
		if i < 3 {
			if unhinted_outline, drawable := scaler_font_outline(&unhinted, id); drawable {
				damage_draw(&out, &unhinted_outline)
			}
		}
	}
	return strings.to_string(out)
}

// Damaged copies of small fonts, a few bytes overwritten each, draw as the
// oracle draws them: the same maps, advances, hinting engine, outlines and
// errors, and no crash. `testdata/damage.tsv` holds the hash of each case's
// text.
@(test)
port__scaler__golden__damaged_fonts_draw_as_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden := read_test_font(t, "testdata/damage.tsv") or_else nil
	defer delete(golden)
	fonts: [len(damage_fonts)][]u8
	defer for font in fonts {
		delete(font)
	}
	for name, i in damage_fonts {
		fonts[i] = testkit.read_crate_file(t, "", name) or_else nil
		if fonts[i] == nil {
			return
		}
	}
	cases, differing := 0, 0
	rest := string(golden)
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "#") {
			continue
		}
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		text := damage_case(u64(cases), fonts[:], damage_fonts[:])
		actual := fmt.tprintf("%d\t%016x", cases, hash.fnv64a(transmute([]u8)text))
		if actual != line {
			differing += 1
			if differing <= 5 {
				testing.expectf(t, false, "want %s, got %s", line, actual)
			}
		}
		cases += 1
	}
	testing.expect_value(t, cases, DAMAGE_CASES)
	testing.expect_value(t, differing, 0)
}
