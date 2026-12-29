#+test
#+private file
package mln_third_party_skrifa

// The fonts are those of the unpublished `font-test-data` crate.
//
// The golden tests write what the context, the outlines and the shaper make of
// a corpus of fonts, and compare it with the text that the oracle makes with
// skrifa 0.49.0 (testdata/autohint-outline-07/README.md). The corpus, the glyph
// samples and the text are the oracle's.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

MATERIAL_SYMBOLS_SUBSET :: "../read_fonts/testdata/model-varc-01/fonts/material_symbols_subset.ttf"
NOTO_SERIF_REGULAR_SUBSET_PFA :: "../read_fonts/testdata/type1-01/notoserif-regular.subset.pfa"

// The bytes of `path`; free them with `delete`.
read_file :: proc(t: ^testing.T, path: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// The style table is bounded by the outlines a font stores, not the
// count its maximum profile declares.
@(test)
port__outline__autohint__context__tests__the_glyph_count_is_bounded_by_stored_outlines :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_file(t, testkit.package_file(MATERIAL_SYMBOLS_SUBSET))
	if !data_ok do return
	defer delete(data)
	source := support.arc_closure_create(
		data,
		read_fonts.Table_Fn(
		proc(env: rawptr, tag: font_types.Tag) -> (blob: read_fonts.Blob, ok: bool) {
			if tag == {'M', 'A', 'X', 'P'} {
				// Version 0.5 and a 24-bit glyph count.
				maxp := []u8{0, 0, 0x50, 0, 0xFF, 0xFF, 0xFF}
				return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(maxp)), true
			}
			base, base_err := read_fonts.font_ref_make((^[]u8)(env)^)
			if base_err != nil {
				return {}, false
			}
			table := read_fonts.font_ref_table_data(&base, tag) or_return
			return read_fonts.blob_from_dynamic(slice.clone_to_dynamic(table.bytes)), true
		},
		),
	)
	font, font_ok := read_fonts.font_make(read_fonts.source_from_arc(source), 0)
	if !testing.expect(t, font_ok) do return
	defer read_fonts.font_destroy(&font)
	cx := font_context_make(&font, read_fonts.font_outline_glyphs(&font))
	base, base_err := read_fonts.font_ref_make(data)
	testing.expect(t, base_err == nil)
	// The glyphs `loca` has room for.
	_, loca, loca_err := read_fonts.table_provider_selected_glyf_loca(&base, nil)
	testing.expect(t, loca_err == nil)
	stored := u32(read_fonts.loca_len(&loca))
	testing.expect(t, autohint_context_glyph_count(&cx.autohint_context) <= stored)
}

// Returns the Type 1 test font, with each `from` of its dictionary replaced
// by the `to` beside it. Destroy it with `font_destroy`.
type1_font :: proc(t: ^testing.T, edits: [][2]string, loc := #caller_location) -> (font: read_fonts.Font, ok: bool) {
	data := read_file(t, testkit.package_file(NOTO_SERIF_REGULAR_SUBSET_PFA), loc) or_return
	defer delete(data)
	source := string(data)
	for edit in edits {
		source, _ = strings.replace_all(source, edit[0], edit[1], context.temp_allocator)
	}
	owned := slice.clone_to_dynamic(transmute([]u8)source)
	font, ok = read_fonts.font_make(read_fonts.source_from_blob(read_fonts.blob_from_dynamic(owned)), 0)
	testing.expect(t, ok, "no font", loc = loc)
	return
}

// A PostScript font's own dictionary provides its style and pitch.
@(test)
port__outline__autohint__context__tests__a_type1_font_reports_its_italic_style_and_fixed_pitch :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := type1_font(
		t,
		{{"/ItalicAngle 0", "/ItalicAngle -12"}, {"/isFixedPitch false", "/isFixedPitch true"}},
	)
	if !font_ok do return
	defer read_fonts.font_destroy(&font)
	cx := font_context_make(&font, read_fonts.font_outline_glyphs(&font))
	testing.expect_value(t, autohint_context_style(&cx.autohint_context), Style(Style_Italic{}))
	testing.expect(t, autohint_context_is_fixed_pitch(&cx.autohint_context))
	upright, upright_ok := type1_font(t, {})
	if !upright_ok do return
	defer read_fonts.font_destroy(&upright)
	cx = font_context_make(&upright, read_fonts.font_outline_glyphs(&upright))
	testing.expect_value(t, autohint_context_style(&cx.autohint_context), Style(Style_Normal{}))
	testing.expect(t, !autohint_context_is_fixed_pitch(&cx.autohint_context))
}

// The golden tests

// Where a corpus font's bytes come from.
Golden_Source :: enum u8 {
	// The file `path` of the directory `dir` (as `testkit.crate_file` takes it).
	Repo,
	// The file `path`, relative to this package.
	Package,
	// The first `len_` bytes of the corpus entry `of`.
	Truncated,
	// The corpus entry `of` with the `len_` bytes from `start` set to `byte_`.
	Filled,
}

Golden_Entry :: struct {
	// The name golden rows use for this font.
	name:   string,
	source: Golden_Source,
	dir:    string,
	path:   string,
	of:     string,
	start:  int,
	len:    int,
	byte:   u8,
}

ENGINE :: "crates/core/engine"
RENDER_TEST :: "tools/render-test"

// The corpus, in the order the goldens visit it.
@(rodata)
golden_corpus := [?]Golden_Entry {
	{name = "cjk-100.otf", source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-100.otf"},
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
		dir = RENDER_TEST,
		path = "testdata/assets/glyphs/Noto Sans Regular/devanagari.ttf",
	},
	{
		name = "noto-sans-khmer.ttf",
		source = .Repo,
		dir = RENDER_TEST,
		path = "testdata/assets/glyphs/Noto Sans Regular/khmer.ttf",
	},
	{
		name = "noto-sans-myanmar.ttf",
		source = .Repo,
		dir = RENDER_TEST,
		path = "testdata/assets/glyphs/Noto Sans Regular/myanmar.ttf",
	},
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
	{name = "trunc-mac-roman.ttf", source = .Truncated, of = "mac-roman.ttf", len = 3454},
	{
		name = "notoserif_autohint_shaping.ttf",
		source = .Package,
		path = "testdata/fonts/notoserif_autohint_shaping.ttf",
	},
	{
		name = "notoserifhebrew_autohint_metrics.ttf",
		source = .Package,
		path = "testdata/autohint-topo-09/fonts/notoserifhebrew_autohint_metrics.ttf",
	},
	{
		name = "notoseriftc_autohint_metrics.ttf",
		source = .Package,
		path = "testdata/autohint-topo-09/fonts/notoseriftc_autohint_metrics.ttf",
	},
	{
		name = "mostly_off_curve.ttf",
		source = .Package,
		path = "testdata/autohint-outline-07/fonts/mostly_off_curve.ttf",
	},
	{
		name = "starts_off_curve.ttf",
		source = .Package,
		path = "testdata/autohint-outline-07/fonts/starts_off_curve.ttf",
	},
	{
		name = "tinos_subset.ttf",
		source = .Package,
		path = "../read_fonts/testdata/model-font-01/fonts/tinos_subset.ttf",
	},
	{
		name = "vazirmatn_var_trimmed.ttf",
		source = .Package,
		path = "../read_fonts/testdata/model-font-01/fonts/vazirmatn_var_trimmed.ttf",
	},
	{
		name = "cubic_glyf.ttf",
		source = .Package,
		path = "../read_fonts/testdata/model-outline-01/fonts/cubic_glyf.ttf",
	},
	{
		name = "cantarell_vf_trimmed.ttf",
		source = .Package,
		path = "../read_fonts/testdata/cff-02/cantarell_vf_trimmed.ttf",
	},
	{
		name = "NotoSansJP-Regular.subset.otf",
		source = .Package,
		path = "../read_fonts/testdata/cff-02/NotoSansJP-Regular.subset.otf",
	},
	{name = "varc-6868.ttf", source = .Package, path = "../read_fonts/testdata/model-varc-01/fonts/varc-6868.ttf"},
	{
		name = "cmap4_symbol_pua.ttf",
		source = .Package,
		path = "../read_fonts/testdata/model-charmap-01/fonts/cmap4_symbol_pua.ttf",
	},
	{
		name = "notoserif-regular.subset.pfa",
		source = .Package,
		path = "../read_fonts/testdata/type1-01/notoserif-regular.subset.pfa",
	},
}

// The size that a map draws glyphs at.
GOLDEN_PPEM :: f32(24)

// The variation every font with a `wght` axis is also read at.
GOLDEN_INSTANCE_WGHT :: f32(700)

// The bytes of the corpus entry `name`; free them with `delete`.
golden_read :: proc(t: ^testing.T, name: string) -> (data: []u8, ok: bool) {
	for entry in golden_corpus {
		if entry.name != name {
			continue
		}
		switch entry.source {
		case .Repo:
			return read_file(t, testkit.crate_file(entry.dir, entry.path))
		case .Package:
			return read_file(t, testkit.package_file(entry.path))
		case .Truncated:
			whole := golden_read(t, entry.of) or_return
			defer delete(whole)
			return slice.clone(whole[:entry.len]), true
		case .Filled:
			data = golden_read(t, entry.of) or_return
			slice.fill(data[entry.start:entry.start + entry.len], entry.byte)
			return data, true
		}
	}
	testing.expectf(t, false, "no corpus entry %s", name)
	return nil, false
}

// An `f32` as goldens write it: its IEEE bits as eight lowercase hex digits.
golden_f32 :: proc(b: ^strings.Builder, x: f32) {
	fmt.sbprintf(b, "%08x", transmute(u32)x)
}

// The 64-bit FNV-1a hash of `text`.
golden_fnv :: proc(text: string) -> u64 {
	hash := u64(0xcbf29ce484222325)
	for i in 0 ..< len(text) {
		hash = (hash ~ u64(text[i])) * 0x100000001b3
	}
	return hash
}

// The glyphs read from a face of `count` glyphs: the first four, twelve
// spread over the rest, the first glyph past the end and 65535, in
// increasing order without repeats. In temp memory.
golden_sample :: proc(count: u32) -> []u32 {
	glyphs := make([dynamic]u32, context.temp_allocator)
	for glyph in 0 ..< min(count, 4) {
		append(&glyphs, glyph)
	}
	if count > 4 {
		for i in 0 ..< u64(12) {
			append(&glyphs, 4 + u32(i * u64(count - 4) / 12))
		}
	}
	append(&glyphs, count, 65535)
	slice.sort(glyphs[:])
	return slice.unique(glyphs[:])
}

// Records path commands as `M x y`, `L x y`, `Q cx cy x y`,
// `C cx0 cy0 cx1 cy1 x y` and `Z`, separated by spaces.
Recorder :: struct {
	path_sink: read_fonts.Path_Sink,
	text:      strings.Builder, // Owned.
}

recorder_command :: proc(sink: ^read_fonts.Path_Sink, op: string, values: ..f32) {
	self := container_of(sink, Recorder, "path_sink")
	if strings.builder_len(self.text) != 0 {
		strings.write_byte(&self.text, ' ')
	}
	strings.write_string(&self.text, op)
	for v in values {
		strings.write_byte(&self.text, ' ')
		golden_f32(&self.text, v)
	}
}

@(rodata)
recorder_vtable := read_fonts.Path_Sink_VTable {
	move_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		recorder_command(sink, "M", x, y)
	},
	line_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		recorder_command(sink, "L", x, y)
	},
	quad_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, x, y: f32) {
		recorder_command(sink, "Q", cx0, cy0, x, y)
	},
	curve_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		recorder_command(sink, "C", cx0, cy0, cx1, cy1, x, y)
	},
	close = proc(sink: ^read_fonts.Path_Sink) {
		recorder_command(sink, "Z")
	},
}

// Compares `actual` with the golden `testdata/autohint-outline-07/<name>`,
// failing the test at the first line that differs.
golden_expect :: proc(t: ^testing.T, name: string, actual: string) {
	want_bytes, ok := read_file(
		t,
		testkit.package_file(strings.concatenate({"testdata/autohint-outline-07/", name}, context.temp_allocator)),
	)
	if !ok do return
	defer delete(want_bytes)
	want_rest, got_rest := string(want_bytes), actual
	if want_rest == got_rest {
		return
	}
	line := 1
	for {
		want, want_ok := strings.split_lines_iterator(&want_rest)
		got, got_ok := strings.split_lines_iterator(&got_rest)
		if !want_ok && !got_ok {
			break
		}
		if want_ok != got_ok || want != got {
			testing.expectf(
				t,
				false,
				"%s: line %d differs\n  want: %s\n  got:  %s",
				name,
				line,
				want if want_ok else "<end>",
				got if got_ok else "<end>",
			)
			return
		}
		line += 1
	}
	testing.expectf(t, false, "%s: differs in its final newline", name)
}

// Calls `visit` with every face and location of the corpus and its
// `<font>\t<face>\t<instance>` label, and `no_font` with the
// `<font>\t<face>` of a face that is no font.
golden_visit :: proc(
	t: ^testing.T,
	out: ^strings.Builder,
	visit: proc(t: ^testing.T, out: ^strings.Builder, label: string, font: ^read_fonts.Font),
	no_font: proc(out: ^strings.Builder, label: string) = nil,
) {
	for entry in golden_corpus {
		data := golden_read(t, entry.name) or_continue
		defer delete(data)
		faces := u32(1)
		if file, file_err := read_fonts.file_make(data); file_err == nil {
			if collection, ok := &file.(read_fonts.Collection); ok {
				faces = read_fonts.collection_len(collection)
			}
		}
		for face in 0 ..< faces {
			label := fmt.tprintf("%s\t%d", entry.name, face)
			font, font_ok := read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(data)), face)
			if !font_ok {
				if no_font != nil {
					no_font(out, label)
				}
				continue
			}
			defer read_fonts.font_destroy(&font)
			visit(t, out, fmt.tprintf("%s\tdefault", label), &font)
			if _, varies := read_fonts.axes_get_by_tag(read_fonts.font_axes(&font), {'w', 'g', 'h', 't'}); varies {
				bold := read_fonts.instance_builder_build(
					read_fonts.instance_builder_variations(
						read_fonts.font_instance_builder(&font),
						{read_fonts.variation_from_string("wght", GOLDEN_INSTANCE_WGHT)},
					),
				)
				defer read_fonts.font_destroy(&bold)
				visit(t, out, fmt.tprintf("%s\twght=700", label), &bold)
			}
		}
	}
}

// What the autohinter's context reports of each font of the corpus, as
// skrifa's does.
@(test)
port__outline__autohint__context__golden__contexts_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	strings.write_string(
		&out,
		"# font\tface\tinstance\tglyphs\tunits_per_em\tstyle\tfixed_pitch\tsymbol\tmappings\tgsub\tgdef\tlookups\tcoords\n",
	)
	golden_visit(t, &out, proc(t: ^testing.T, out: ^strings.Builder, label: string, font: ^read_fonts.Font) {
		cx := font_context_make(font, read_fonts.font_outline_glyphs(font))
		golden_context_row(t, out, label, &cx.autohint_context)
	}, proc(out: ^strings.Builder, label: string) {
		fmt.sbprintf(out, "%s\tno font\n", label)
	})
	golden_expect(t, "contexts.tsv", strings.to_string(out))
}

golden_context_row :: proc(t: ^testing.T, out: ^strings.Builder, label: string, cx: ^Autohint_Context) {
	Mappings :: struct {
		t:     ^testing.T,
		cx:    ^Autohint_Context,
		text:  strings.Builder,
		count: int,
	}
	mappings := Mappings {
		t    = t,
		cx   = cx,
		text = strings.builder_make(),
	}
	defer strings.builder_destroy(&mappings.text)
	autohint_context_for_each_mapping(cx, {
		call = proc(env: rawptr, ch: u32, glyph: font_types.Glyph_Id) {
			mappings := (^Mappings)(env)
			fmt.sbprintf(&mappings.text, "%d=%d,", ch, u32(glyph))
			_, mapped := autohint_context_map(mappings.cx, ch)
			testing.expectf(mappings.t, mapped, "U+%04X is not mapped", ch)
			mappings.count += 1
		},
		env = &mappings,
	})
	_, has_gsub := autohint_context_gsub(cx)
	_, has_gdef := autohint_context_gdef(cx)
	shaper := shaper_make(cx, .Best_Effort)
	fmt.sbprintf(out, "%s\t%d\t%d\t", label, autohint_context_glyph_count(cx), autohint_context_units_per_em(cx))
	switch style in autohint_context_style(cx) {
	case Style_Normal:
		strings.write_string(out, "normal")
	case Style_Italic:
		strings.write_string(out, "italic")
	case Style_Oblique:
		strings.write_string(out, "oblique")
		if angle, ok := style.?; ok {
			strings.write_byte(out, '=')
			golden_f32(out, angle)
		}
	}
	fmt.sbprintf(
		out,
		"\t%t\t%t\t%d:%016x\t%t\t%t\t%d\t",
		autohint_context_is_fixed_pitch(cx),
		autohint_context_is_symbol(cx),
		mappings.count,
		golden_fnv(strings.to_string(mappings.text)),
		has_gsub,
		has_gdef,
		shaper_lookup_count(&shaper),
	)
	for coord, i in autohint_context_coords(cx) {
		if i > 0 {
			strings.write_byte(out, ',')
		}
		fmt.sbprintf(out, "%d", i16(coord))
	}
	strings.write_byte(out, '\n')
}

// The outlines the autohinter reads and analyzes, and the paths it draws from
// them, as skrifa's.
@(test)
port__outline__autohint__context__golden__outlines_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	strings.write_string(&out, "# font\tface\tinstance\tglyph\trow\t...\n")
	golden_visit(
		t,
		&out,
		proc(t: ^testing.T, out: ^strings.Builder, label: string, font: ^read_fonts.Font) {
			glyphs := read_fonts.font_outline_glyphs(font)
			cx := font_context_make(font, glyphs)
			for glyph, i in golden_sample(autohint_context_glyph_count(&cx.autohint_context)) {
				resolved, ok := read_fonts.outline_glyphs_get(&glyphs, font_types.Glyph_Id(glyph))
				// Every other glyph is read as one the caller resolved.
				if ok && i % 2 == 1 {
					cx = font_context_for_glyph(font, glyphs, &resolved)
				} else {
					cx = font_context_make(font, glyphs)
				}
				golden_unscaled_row(out, label, &cx.autohint_context, glyph)
				outline := outline_default()
				defer outline_destroy(&outline)
				filled := golden_filled_row(out, label, &cx.autohint_context, glyph, .Jit, &outline)
				if i % 4 == 0 {
					aot := outline_default()
					defer outline_destroy(&aot)
					golden_filled_row(out, label, &cx.autohint_context, glyph, .Aot, &aot)
					if filled {
						golden_path_rows(out, label, glyph, autohint_context_style(&cx.autohint_context), &outline)
					}
				}
			}
		},
	)
	golden_expect(t, "outlines.tsv", strings.to_string(out))
}

// The search for the first highest (or lowest) point.
Golden_Extremum :: struct {
	top:  bool,
	best: Maybe(i32),
}

// The contour and point `unscaled_outline_ref_find_last_contour` finds for the
// first highest (or lowest) point.
golden_extremum :: proc(out: ^strings.Builder, outline: Unscaled_Outline_Ref, top: bool) {
	search := Golden_Extremum {
		top = top,
	}
	contour, point, ok := unscaled_outline_ref_find_last_contour(
		outline,
		proc(point: ^Unscaled_Point, search: ^Golden_Extremum) -> bool {
			y, ok := search.best.?
			better := !ok || (point.y > y if search.top else point.y < y)
			if better {
				search.best = point.y
			}
			return better
		},
		&search,
	)
	if ok {
		fmt.sbprintf(out, "%d..%d@%d", contour.start, contour.end, point)
	} else {
		strings.write_string(out, "none")
	}
}

golden_unscaled_row :: proc(out: ^strings.Builder, label: string, cx: ^Autohint_Context, glyph: u32) {
	id := font_types.Glyph_Id(glyph)
	fmt.sbprintf(out, "%s\t%d\tunscaled\t", label, glyph)
	if advance_width, ok := autohint_context_advance_width(cx, id); ok {
		golden_f32(out, advance_width)
	} else {
		strings.write_string(out, "none")
	}
	strings.write_byte(out, '\t')
	buf := unscaled_outline_buf_make()
	defer unscaled_outline_buf_destroy(&buf)
	advance, ok, err := autohint_context_draw_unscaled(cx, id, &buf)
	if !ok {
		strings.write_string(out, "none\n")
		return
	}
	if err != nil {
		strings.write_string(out, "err\t")
		draw_error_format(out, err)
		strings.write_byte(out, '\n')
		return
	}
	outline := unscaled_outline_buf_as_ref(&buf)
	points := strings.builder_make()
	defer strings.builder_destroy(&points)
	for point in outline.points {
		fmt.sbprintf(
			&points,
			"%d,%d,%d,%t,%t ",
			point.x,
			point.y,
			transmute(u8)point.flags,
			unscaled_point_is_on_curve(point),
			point.is_contour_start,
		)
	}
	fmt.sbprintf(out, "ok\t%d\t%d:%016x\t", advance, len(outline.points), golden_fnv(strings.to_string(points)))
	golden_extremum(out, outline, true)
	strings.write_byte(out, '\t')
	golden_extremum(out, outline, false)
	strings.write_byte(out, '\n')
}

// Writes the row of `glyph` analyzed into `outline`. Returns whether it has an
// outline.
golden_filled_row :: proc(
	out: ^strings.Builder,
	label: string,
	cx: ^Autohint_Context,
	glyph: u32,
	quirks: Quirks_Mode,
	outline: ^Outline,
) -> bool {
	fmt.sbprintf(out, "%s\t%d\t%s\t", label, glyph, "aot" if quirks == .Aot else "jit")
	has_overlaps, ok, err := autohint_context_fill_outline(cx, font_types.Glyph_Id(glyph), outline, quirks)
	if !ok {
		strings.write_string(out, "none\n")
		return false
	}
	if err != nil {
		strings.write_string(out, "err\t")
		draw_error_format(out, err)
		strings.write_byte(out, '\n')
		return false
	}
	orientation := "none"
	if o, oriented := outline.orientation.?; oriented {
		orientation = "cw" if o == .Clockwise else "ccw"
	}
	fmt.sbprintf(out, "ok\t%t\t%d\t%d\t%s\t", has_overlaps, outline.units_per_em, outline.advance, orientation)
	for contour, i in outline.contours {
		if i > 0 {
			strings.write_byte(out, ' ')
		}
		fmt.sbprintf(out, "%d-%d", int(contour.first_ix), int(contour.last_ix))
	}
	strings.write_byte(out, '\t')
	for &p, i in outline.points {
		if i > 0 {
			strings.write_byte(out, ' ')
		}
		fmt.sbprintf(
			out,
			"%d,%d,%d,%d,%d,%d,%d,%d,%d",
			p.fx,
			p.fy,
			transmute(u8)p.flags,
			i8(p.in_dir),
			i8(p.out_dir),
			p.u,
			p.v,
			int(p.next_ix),
			int(p.prev_ix),
		)
	}
	strings.write_byte(out, '\n')
	return true
}

golden_path_rows :: proc(out: ^strings.Builder, label: string, glyph: u32, style: Style, outline: ^Outline) {
	scale := scale_make(GOLDEN_PPEM, outline.units_per_em, style, target_default(), .Default)
	outline_scale(outline, &scale)
	for path_style in Path_Style {
		name := "freetype" if path_style == .Free_Type else "harfbuzz"
		pen := Recorder {
			path_sink = {vtable = &recorder_vtable},
			text = strings.builder_make(),
		}
		defer strings.builder_destroy(&pen.text)
		fmt.sbprintf(out, "%s\t%d\t%s\t", label, glyph, name)
		if err := outline_to_path(outline, path_style, &pen.path_sink); err != nil {
			strings.write_string(out, "err\t")
			draw_error_format(out, err)
		} else {
			strings.write_string(out, "ok")
		}
		fmt.sbprintf(out, "\t%s\n", strings.to_string(pen.text))
	}
}

// The glyphs the shaper makes of each style's characters, and the styles it
// gives the glyphs `GSUB` makes, as skrifa's.
@(test)
port__outline__autohint__context__golden__shaping_matches_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	strings.write_string(&out, "# font\tface\tinstance\trow\tstyle(s)\tglyphs\n")
	golden_visit(t, &out, proc(t: ^testing.T, out: ^strings.Builder, label: string, font: ^read_fonts.Font) {
		cx := font_context_make(font, read_fonts.font_outline_glyphs(font))
		golden_shaping_rows(t, out, label, &cx.autohint_context)
	})
	golden_expect(t, "shaping.tsv", strings.to_string(out))
}

// The clusters of the style's standard and blue characters, as glyphs joined
// by `,`, clusters by ` ` and strings by `|`; `mapped = false` if the font maps
// none of them. In temp memory.
golden_clusters :: proc(t: ^testing.T, shaper: ^Shaper, style: ^Style_Class) -> (text: string, mapped: bool) {
	cluster_shaper := shaper_cluster_shaper(shaper, style)
	defer cluster_shaper_destroy(&cluster_shaper)
	cluster := make(Shaped_Cluster)
	defer delete(cluster)
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..= len(style.script.blues) {
		if i > 0 {
			strings.write_byte(&b, '|')
		}
		characters := style.script.std_chars if i == 0 else style.script.blues[i - 1].chars
		for input, j in strings.split(characters, " ", context.temp_allocator) {
			if j > 0 {
				strings.write_byte(&b, ' ')
			}
			cluster_shaper_shape(&cluster_shaper, input, &cluster)
			for glyph, k in cluster {
				if k > 0 {
					strings.write_byte(&b, ',')
				}
				testing.expect_value(t, glyph.y_offset, 0)
				id := u32(glyph.id)
				mapped |= id != 0
				fmt.sbprintf(&b, "%d", id)
			}
		}
	}
	return strings.to_string(b), mapped
}

golden_shaping_rows :: proc(t: ^testing.T, out: ^strings.Builder, label: string, cx: ^Autohint_Context) {
	for mode in Shaper_Mode {
		shaper := shaper_make(cx, mode)
		for &style in style_classes {
			if mode == .Nominal && style.feature != nil {
				continue
			}
			if text, mapped := golden_clusters(t, &shaper, &style); mapped {
				fmt.sbprintf(
					out,
					"%s\t%s\t%d\t%s\n",
					label,
					"nominal" if mode == .Nominal else "best",
					style.index,
					text,
				)
			}
		}
	}
	shaper := shaper_make(cx, .Best_Effort)
	styles := make([]Glyph_Style, int(autohint_context_glyph_count(cx)))
	defer delete(styles)
	slice.fill(styles, GLYPH_STYLE_DEFAULT)
	storage := make([]u8, (int(shaper_lookup_count(&shaper)) + 7) / 8)
	defer delete(storage)
	visited := Visited_Lookup_Set(storage)
	fmt.sbprintf(out, "%s\tcoverage\t", label)
	assigned := false
	for &style in style_classes {
		if shaper_compute_coverage(&shaper, &style, .Script, styles, &visited) {
			if assigned {
				strings.write_byte(out, ',')
			}
			fmt.sbprintf(out, "%d", style.index)
			assigned = true
		}
	}
	latin := &style_classes[STYLE_CLASS_LATN]
	if shaper_compute_coverage(&shaper, latin, .Default, styles, &visited) {
		if assigned {
			strings.write_byte(out, ',')
		}
		strings.write_string(out, "default")
	}
	strings.write_byte(out, '\t')
	// Runs of one style, as `count*style`.
	for start := 0; start < len(styles); {
		end := start + 1
		for end < len(styles) && styles[end] == styles[start] {
			end += 1
		}
		if start > 0 {
			strings.write_byte(out, ' ')
		}
		fmt.sbprintf(out, "%d*%d", end - start, u16(styles[start]))
		start = end
	}
	strings.write_byte(out, '\n')
}
