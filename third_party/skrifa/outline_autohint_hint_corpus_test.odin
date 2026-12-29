#+test
#+private file
package mln_third_party_skrifa

// Every row of `testdata/autohint-hint-10/*.tsv` holds the input of one call
// and what skrifa 0.49.0 makes of it; `testdata/autohint-hint-10/README.md`
// describes the columns and the oracle that writes them. These tests make
// each call, write its result as the oracle does and compare the texts.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

ENGINE :: "crates/core/engine"
RENDER_TEST :: "tools/render-test"

// A font of the corpus: the name rows use, the directory the file is a fixture
// of ("" for this package's), and the file's path from there.
Corpus_Font :: struct {
	name:  string,
	crate: string,
	file:  string,
}

@(rodata)
corpus := [?]Corpus_Font {
	{"cjk-100.otf", ENGINE, "tests/fixtures/cjk-100.otf"},
	{"cjk-vf.otf", ENGINE, "tests/fixtures/cjk-vf.otf"},
	{"khmer.ttf", ENGINE, "tests/fixtures/khmer.ttf"},
	{"mac-roman.ttf", ENGINE, "tests/fixtures/mac-roman.ttf"},
	{"serbian-forms.ttf", ENGINE, "tests/fixtures/serbian-forms.ttf"},
	{"unpositioned-marks.ttf", ENGINE, "tests/fixtures/unpositioned-marks.ttf"},
	{"noto-sans-devanagari.ttf", RENDER_TEST, "testdata/assets/glyphs/Noto Sans Regular/devanagari.ttf"},
	{"noto-sans-myanmar.ttf", RENDER_TEST, "testdata/assets/glyphs/Noto Sans Regular/myanmar.ttf"},
	{"ahem.ttf", "", "../read_fonts/testdata/model-font-01/fonts/ahem.ttf"},
	{"tinos_subset.ttf", "", "../read_fonts/testdata/model-font-01/fonts/tinos_subset.ttf"},
	{"vazirmatn_var_trimmed.ttf", "", "../read_fonts/testdata/model-font-01/fonts/vazirmatn_var_trimmed.ttf"},
	{"cantarell_vf_trimmed.ttf", "", "../read_fonts/testdata/cff-02/cantarell_vf_trimmed.ttf"},
	{"NotoSansJP-Regular.subset.otf", "", "../read_fonts/testdata/cff-02/NotoSansJP-Regular.subset.otf"},
	{"cubic_glyf.ttf", "", "../read_fonts/testdata/model-outline-01/fonts/cubic_glyf.ttf"},
	{"varc-6868.ttf", "", "../read_fonts/testdata/model-varc-01/fonts/varc-6868.ttf"},
	{"notoserif-regular.subset.pfb", "", "../read_fonts/testdata/type1-01/notoserif-regular.subset.pfb"},
	{
		"notoserifhebrew_autohint_metrics.ttf",
		"",
		"testdata/autohint-topo-09/fonts/notoserifhebrew_autohint_metrics.ttf",
	},
	{"notoseriftc_autohint_metrics.ttf", "", "testdata/autohint-topo-09/fonts/notoseriftc_autohint_metrics.ttf"},
}

// `instance_draw` over each font's cached state: advances, overlap flags and
// paths, for every hinting target.
@(test)
port__outline__autohint__hint__golden__instances_draw_as_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	for_each_font_row(
		t,
		"draws.tsv",
		// font, instance, target, ppem, style, glyph
		6,
		1200,
		proc(font: ^read_fonts.Font, key: []string, b: ^strings.Builder) {
			outlines := read_fonts.font_outline_glyphs(font)
			instance := Instance {
				state  = located_state_of_outlines(font, outlines),
				target = parse_target(key[2]),
			}
			defer instance_destroy(&instance)
			cx := font_context_make(font, outlines)
			size := Size(nil) if key[3] == "unscaled" else Size(parse_f32(key[3]))
			style := Path_Style.Harf_Buzz if key[4] == "hb" else Path_Style.Free_Type
			glyph := font_types.Glyph_Id(u32(parse_int(key[5])))
			recorder := Recorder {
				sink = {vtable = &recorder_vtable},
			}
			recorder.path = strings.builder_make(context.temp_allocator)
			metrics, err := instance_draw(&instance, &cx.autohint_context, size, glyph, style, &recorder.sink)
			if err != nil {
				strings.write_string(b, "err\t")
				draw_error_format(b, err)
				return
			}
			strings.write_string(b, "ok\t")
			if advance, ok := metrics.advance_width.?; ok {
				write_coord(b, advance)
			} else {
				strings.write_string(b, "none")
			}
			fmt.sbprintf(b, "\t%v\t%s", metrics.has_overlaps, strings.to_string(recorder.path))
			if metrics.lsb != nil {
				strings.write_string(b, "\tan unexpected lsb")
			}
		},
	)
}

// `hint_outline_with_recorder` of a font's glyphs: the hinted metrics, both
// axes, the recorded actions and the hinted points.
@(test)
port__outline__autohint__hint__golden__plans_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	for_each_font_row(
		t,
		"plans.tsv",
		// font, instance, target, ppem, glyph
		5,
		250,
		proc(font: ^read_fonts.Font, key: []string, b: ^strings.Builder) {
			glyph := font_types.Glyph_Id(u32(parse_int(key[4])))
			if !write_plan(b, font, parse_target(key[2]), parse_f32(key[3]), glyph) {
				strings.write_string(b, "none")
			}
		},
	)
}

// `stem_width` and `hint_normal_stem_cjk` over their parameters.
@(test)
port__outline__autohint__hint__golden__stems_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, ok := read_golden(t, "stems.tsv")
	defer delete(text)
	if !ok {
		return
	}
	widths: []i32
	defer delete(widths)
	rows := 0
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		defer free_all(context.temp_allocator)
		if line == "" || strings.has_prefix(line, "# cjk") {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		if fields[0] == "# stem" {
			// The header's last field lists the widths.
			widths = parse_ints(fields[11], context.allocator)
			continue
		}
		b := strings.builder_make(context.temp_allocator)
		switch fields[0] {
		case "stem":
			// stem, group, dim, scale_flags, size, widths, extra_light, base_delta, base_flags, stem_flags
			metrics := axis_metrics(parse_dimension(fields[2]), fields[5], fields[6] == "true")
			scale := Scale {
				flags = transmute(Scale_Flags)u32(parse_int(fields[3])),
				size  = parse_f32(fields[4]),
			}
			for width, ix in widths {
				result := stem_width(
					&metrics,
					parse_group(fields[1]),
					&scale,
					width,
					i32(parse_int(fields[7])),
					transmute(Topo_Flags)u8(parse_int(fields[8])),
					transmute(Topo_Flags)u8(parse_int(fields[9])),
				)
				fmt.sbprintf(&b, " %d" if ix > 0 else "%d", result)
			}
		case "cjk":
			// cjk, dim, scale_flags, widths, edge_flags, anchor
			dim := parse_dimension(fields[1])
			metrics := axis_metrics(dim, fields[3], false)
			scale := Scale {
				flags = transmute(Scale_Flags)u32(parse_int(fields[2])),
				size  = 16,
			}
			for item, ix in strings.split(fields[6], " ", context.temp_allocator) {
				// opos/len/delta/pos/pos2
				pair := strings.split(item, "/", context.temp_allocator)
				opos := i32(parse_int(pair[0]))
				len_ := i32(parse_int(pair[1]))
				axis := topo_axis_default(context.temp_allocator)
				axis.dim = dim
				for edge_opos in ([2]i32{opos, opos + len_}) {
					edge := EDGE_DEFAULT
					edge.opos = edge_opos
					edge.flags = transmute(Topo_Flags)u8(parse_int(fields[4]))
					append(&axis.edges, edge)
				}
				delta := hint_normal_stem_cjk(&axis, &metrics, .Cjk, &scale, 0, 1, i32(parse_int(fields[5])))
				if ix > 0 {
					strings.write_byte(&b, ' ')
				}
				fmt.sbprintf(&b, "%d/%d/%d/%d/%d", opos, len_, delta, axis.edges[0].pos, axis.edges[1].pos)
			}
		case:
			testing.expectf(t, false, "an unknown row: %s", line)
			return
		}
		if !expect_text(t, line, strings.to_string(b), fields[len(fields) - 1]) {
			return
		}
		rows += 1
	}
	testing.expect_value(t, rows, 697)
}

// `hint_edges` over made-up edges and the three point passes over made-up
// outlines, which reach what no font of the corpus does.
@(test)
port__outline__autohint__hint__golden__passes_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, ok := read_golden(t, "passes.tsv")
	defer delete(text)
	if !ok {
		return
	}
	rows := 0
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		defer free_all(context.temp_allocator)
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		b := strings.builder_make(context.temp_allocator)
		want: string
		switch fields[0] {
		case "edges":
			// edges, group, dim, scale_flags, size, widths, top_to_bottom, edges
			want = fields_after(line, 8)
			group := parse_group(fields[1])
			dim := parse_dimension(fields[2])
			scale := Scale {
				flags = transmute(Scale_Flags)u32(parse_int(fields[3])),
				size  = parse_f32(fields[4]),
			}
			metrics := axis_metrics(dim, fields[5], false)
			top_to_bottom := fields[6] == "true"
			recorder := hints_recorder_default(context.temp_allocator)
			axis := parse_edges_axis(dim, fields[7])
			hint_edges(&axis, &metrics, group, &scale, top_to_bottom, &recorder)
			// Recording changes nothing.
			unrecorded := parse_edges_axis(dim, fields[7])
			hint_edges(&unrecorded, &metrics, group, &scale, top_to_bottom, nil)
			for edge, ix in axis.edges {
				if !testing.expectf(t, edge == unrecorded.edges[ix], "recording changed edge %d of %s", ix, line) {
					return
				}
				fmt.sbprintf(&b, " %d/%d" if ix > 0 else "%d/%d", edge.pos, transmute(u8)edge.flags)
			}
			strings.write_byte(&b, '\t')
			write_actions(&b, recorder.actions[:])
		case "points":
			// points, group, dim, scale_flags, edges, segments, contours
			want = fields_after(line, 7)
			align_points(&b, fields)
		case:
			testing.expectf(t, false, "an unknown row: %s", line)
			return
		}
		if !expect_text(t, line, strings.to_string(b), want) {
			return
		}
		rows += 1
	}
	testing.expect_value(t, rows, 280)
}

// Runs `align_edge_points`, `align_strong_points` and `align_weak_points`
// over the outline of a `points` row and writes what they return, the points,
// the edges' cached scales and the actions.
align_points :: proc(b: ^strings.Builder, fields: []string) {
	group := parse_group(fields[1])
	dim := parse_dimension(fields[2])
	scale := Scale {
		flags = transmute(Scale_Flags)u32(parse_int(fields[3])),
	}
	axis := topo_axis_default(context.temp_allocator)
	axis.dim = dim
	for item in split_list(fields[4], " ") {
		// fpos/opos/pos
		parts := strings.split(item, "/", context.temp_allocator)
		edge := EDGE_DEFAULT
		edge.fpos = i16(parse_int(parts[0]))
		edge.opos = i32(parse_int(parts[1]))
		edge.pos = i32(parse_int(parts[2]))
		append(&axis.edges, edge)
	}
	for item in split_list(fields[5], " ") {
		// first/last/edge
		parts := strings.split(item, "/", context.temp_allocator)
		segment := SEGMENT_DEFAULT
		segment.first_ix = u16(parse_int(parts[0]))
		segment.last_ix = u16(parse_int(parts[1]))
		segment.edge_ix = parse_option(parts[2])
		append(&axis.segments, segment)
	}
	outline := outline_default(context.temp_allocator)
	for contour in split_list(fields[6], ";") {
		first := len(outline.points)
		items := split_list(contour, " ")
		for item, ix in items {
			// font units/scaled/weak
			parts := strings.split(item, "/", context.temp_allocator)
			font_units := i32(parse_int(parts[0]))
			scaled := i32(parse_int(parts[1]))
			point := POINT_DEFAULT
			point.flags = {.On_Curve}
			point.fx, point.fy = font_units, font_units
			point.ox, point.oy = scaled, scaled
			point.x, point.y = scaled, scaled
			point.next_ix = u16(first + (ix + 1) % len(items))
			point.prev_ix = u16(first + (ix + len(items) - 1) % len(items))
			if parts[2] == "1" {
				point.flags |= {.Weak_Interpolation}
			}
			append(&outline.points, point)
		}
		append(&outline.contours, Contour{first_ix = u16(first), last_ix = u16(len(outline.points) - 1)})
	}
	recorder := hints_recorder_default(context.temp_allocator)
	edge := align_edge_points(&outline, &axis, group, &scale)
	strong := align_strong_points(&outline, &axis, &recorder)
	weak := align_weak_points(&outline, dim)
	fmt.sbprintf(b, "%d%d%d\t", int(edge), int(strong), int(weak))
	write_points(b, outline.points[:])
	strings.write_byte(b, '\t')
	for e, ix in axis.edges {
		fmt.sbprintf(b, " %d" if ix > 0 else "%d", e.scale)
	}
	strings.write_byte(b, '\t')
	write_actions(b, recorder.actions[:])
}

// Writes the plan of `glyph`, or returns false when the font has none for it.
write_plan :: proc(
	b: ^strings.Builder,
	font: ^read_fonts.Font,
	target: Target,
	ppem: f32,
	glyph: font_types.Glyph_Id,
) -> bool {
	outlines := read_fonts.font_outline_glyphs(font)
	cx := font_context_make(font, outlines)
	state := located_state_of_outlines(font, outlines)
	defer support.arc_release(state)
	style := glyph_style_map_style((^Glyph_Style_Map)(state.styles), glyph) or_return
	class := glyph_style_class(style)
	if class == nil {
		return false
	}
	outline := outline_default()
	defer outline_destroy(&outline)
	_, filled, err := autohint_context_fill_outline(&cx.autohint_context, glyph, &outline, .Aot)
	if !filled || err != nil {
		return false
	}
	shaper := shaper_make(&cx.autohint_context, .Best_Effort)
	metrics := compute_unscaled_style_metrics(&shaper, class, .Aot)
	defer unscaled_style_metrics_destroy(&metrics)
	scale := scale_make(
		ppem,
		outline.units_per_em,
		autohint_context_style(&cx.autohint_context),
		target,
		unscaled_style_metrics_style_class(&metrics).script.group,
	)
	recorder := hints_recorder_default()
	defer hints_recorder_destroy(&recorder)
	plan := hint_outline_with_recorder(&outline, &metrics, &scale, style, &recorder)
	defer hinted_plan_destroy(&plan)
	fmt.sbprintf(b, "%d ", plan.hinted_metrics.x_scale)
	if e, ok := plan.hinted_metrics.edge_metrics.?; ok {
		fmt.sbprintf(b, "%d %d %d %d", e.left_opos, e.left_pos, e.right_opos, e.right_pos)
	} else {
		strings.write_string(b, "none")
	}
	for &slot in plan.axes {
		strings.write_byte(b, '\t')
		axis, ok := &slot.?
		if !ok {
			strings.write_string(b, "none")
			continue
		}
		fmt.sbprintf(b, "%d %d", int(axis.dim), i8(axis.major_dir))
		for edge in axis.edges {
			strings.write_byte(b, ';')
			write_edge(b, edge)
		}
	}
	strings.write_byte(b, '\t')
	write_actions(b, recorder.actions[:])
	strings.write_byte(b, '\t')
	write_points(b, outline.points[:])
	return true
}

write_edge :: proc(b: ^strings.Builder, edge: Edge) {
	fmt.sbprintf(b, "%d %d %d %d %d ", edge.fpos, edge.opos, edge.pos, transmute(u8)edge.flags, i8(edge.dir))
	if width, ok := edge.blue_edge.?; ok {
		fmt.sbprintf(b, "%d/%d ", width.scaled, width.fitted)
	} else {
		strings.write_string(b, "- ")
	}
	write_provenance(b, edge.blue_provenance)
	strings.write_byte(b, ' ')
	write_option(b, edge.link_ix)
	strings.write_byte(b, ' ')
	write_option(b, edge.serif_ix)
	fmt.sbprintf(b, " %d %d %d", edge.scale, edge.first_ix, edge.last_ix)
}

write_points :: proc(b: ^strings.Builder, points: []Point) {
	for point, ix in points {
		fmt.sbprintf(b, ";%d %d" if ix > 0 else "%d %d", point.x, point.y)
	}
}

@(rodata)
point_action_names := [Point_Action]string {
	.Ip_Before  = "before",
	.Ip_After   = "after",
	.Ip_On      = "on",
	.Ip_Between = "between",
}

@(rodata)
edge_action_names := [Edge_Action]string {
	.Blue         = "Blue",
	.Blue_Anchor  = "BlueAnchor",
	.Anchor       = "Anchor",
	.Adjust       = "Adjust",
	.Link         = "Link",
	.Stem         = "Stem",
	.Serif        = "Serif",
	.Serif_Anchor = "SerifAnchor",
	.Serif_Link1  = "SerifLink1",
	.Serif_Link2  = "SerifLink2",
	.Bound        = "Bound",
}

write_actions :: proc(b: ^strings.Builder, actions: []Hint_Action) {
	for action, ix in actions {
		if ix > 0 {
			strings.write_byte(b, ';')
		}
		switch hint in action {
		case Point_Hint:
			fmt.sbprintf(b, "%s %d %d ", point_action_names[hint.action], int(hint.dimension), hint.point_index)
			write_option(b, hint.edge_index)
			strings.write_byte(b, ' ')
			write_option(b, hint.edge2_index)
		case Edge_Hint:
			fmt.sbprintf(b, "%s %d %d ", edge_action_names[hint.action], int(hint.dimension), hint.edge_index)
			write_option(b, hint.edge2_index)
			strings.write_byte(b, ' ')
			write_option(b, hint.edge3_index)
			strings.write_byte(b, ' ')
			write_option(b, hint.lower_bound_index)
			strings.write_byte(b, ' ')
			write_option(b, hint.upper_bound_index)
			strings.write_byte(b, ' ')
			write_provenance(b, hint.blue)
		}
	}
}

write_option :: proc(b: ^strings.Builder, value: Maybe(u16)) {
	if v, ok := value.?; ok {
		fmt.sbprintf(b, "%d", v)
	} else {
		strings.write_byte(b, '-')
	}
}

write_provenance :: proc(b: ^strings.Builder, value: Maybe(Blue_Provenance)) {
	if blue, ok := value.?; ok {
		fmt.sbprintf(b, "%d/%d", blue.index, int(blue.is_shoot))
	} else {
		strings.write_byte(b, '-')
	}
}

// Records path commands as text: the command's letter and its coordinates,
// separated by spaces.
Recorder :: struct {
	sink: read_fonts.Path_Sink,
	path: strings.Builder,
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

recorder_command :: proc(self: ^Recorder, op: string, values: []f32) {
	if strings.builder_len(self.path) > 0 {
		strings.write_byte(&self.path, ' ')
	}
	strings.write_string(&self.path, op)
	for v in values {
		strings.write_byte(&self.path, ' ')
		write_coord(&self.path, v)
	}
}

// A coordinate as the goldens write it: an exact multiple of 1/64 as the
// integer count of them, any other value as `0x` and its IEEE bits.
write_coord :: proc(b: ^strings.Builder, v: f32) {
	scaled := v * 64
	if abs(scaled) < 16777216 && scaled == f32(support.saturating_cast(i32, scaled)) {
		fmt.sbprintf(b, "%d", support.saturating_cast(i32, scaled))
	} else {
		fmt.sbprintf(b, "0x%08x", transmute(u32)v)
	}
}

// Calls `write` for every row of the golden `file`, whose first two columns
// name a font and an instance, with that font and the row's `key_len` first
// columns, and compares what it writes with the rest of the row. Stops at the
// first row that differs. `min_rows` guards against a cut golden.
for_each_font_row :: proc(
	t: ^testing.T,
	file: string,
	key_len: int,
	min_rows: int,
	write: proc(font: ^read_fonts.Font, key: []string, b: ^strings.Builder),
	loc := #caller_location,
) {
	text, ok := read_golden(t, file, loc)
	defer delete(text)
	if !ok {
		return
	}
	// The open font, kept while rows name it.
	name, instance: string
	data: []u8
	font: read_fonts.Font
	is_open := false
	defer if is_open {
		read_fonts.font_destroy(&font)
		delete(data)
	}
	rows := 0
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		defer free_all(context.temp_allocator)
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		if !is_open || fields[0] != name || fields[1] != instance {
			if is_open {
				read_fonts.font_destroy(&font)
				delete(data)
				is_open = false
			}
			// Borrowed from `text`.
			name, instance = fields[0], fields[1]
			data, font, is_open = open_font(t, name, instance, loc)
			if !is_open {
				return
			}
		}
		b := strings.builder_make(context.temp_allocator)
		write(&font, fields[:key_len], &b)
		if !expect_text(t, line, strings.to_string(b), fields_after(line, key_len), loc) {
			return
		}
		rows += 1
	}
	testing.expectf(t, rows >= min_rows, "%s has only %d rows", file, rows, loc = loc)
}

// Reads the corpus font `name` and returns its `instance` ("default", or
// "wght=700"), with the bytes it borrows.
open_font :: proc(
	t: ^testing.T,
	name: string,
	instance: string,
	loc := #caller_location,
) -> (
	data: []u8,
	font: read_fonts.Font,
	ok: bool,
) {
	path: string
	for entry in corpus {
		if entry.name == name {
			path =
				testkit.package_file(entry.file) if entry.crate == "" else testkit.crate_file(entry.crate, entry.file)
		}
	}
	if !testing.expectf(t, path != "", "%s is not in the corpus", name, loc = loc) {
		return
	}
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "could not read %s", path, loc = loc) {
		return
	}
	font, ok = read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(data)), 0)
	if !testing.expectf(t, ok, "%s holds no font", name, loc = loc) {
		delete(data)
		return nil, {}, false
	}
	if instance != "default" {
		builder := read_fonts.font_instance_builder(&font)
		wght := parse_f32(strings.trim_prefix(instance, "wght="))
		builder = read_fonts.instance_builder_variations(builder, {read_fonts.variation_from_string("wght", wght)})
		varied := read_fonts.instance_builder_build(builder)
		read_fonts.font_destroy(&font)
		font = varied
	}
	return data, font, true
}

// Fails the test with the row's start and the first difference, and returns
// false, when `got` is not `want`.
expect_text :: proc(t: ^testing.T, line, got, want: string, loc := #caller_location) -> bool {
	if got == want {
		return true
	}
	at := 0
	for at < min(len(got), len(want)) && got[at] == want[at] {
		at += 1
	}
	from := max(at - 40, 0)
	return testing.expectf(
		t,
		false,
		"the row that starts %q differs at byte %d of its result:\n got: ..%s\nwant: ..%s",
		line[:min(len(line), 100)],
		at,
		got[from:min(len(got), at + 80)],
		want[from:min(len(want), at + 80)],
		loc = loc,
	)
}

// A golden's text; free it with `delete`.
read_golden :: proc(t: ^testing.T, file: string, loc := #caller_location) -> (text: string, ok: bool) {
	path := testkit.package_file(fmt.tprintf("testdata/autohint-hint-10/%s", file))
	data, err := os.read_entire_file(path, context.allocator)
	ok = testing.expectf(t, err == nil, "could not read %s", path, loc = loc)
	return string(data), ok
}

// What follows the first `count` tab-separated fields of `line`.
fields_after :: proc(line: string, count: int) -> string {
	rest := line
	for _ in 0 ..< count {
		at := strings.index_byte(rest, '\t')
		assert(at >= 0, "a golden row has too few fields")
		rest = rest[at + 1:]
	}
	return rest
}

// The items of `text`, none for "". In temp memory.
split_list :: proc(text: string, sep: string) -> []string {
	if text == "" {
		return nil
	}
	return strings.split(text, sep, context.temp_allocator)
}

parse_int :: proc(text: string) -> int {
	value, ok := strconv.parse_int(text, 10)
	assert(ok, "a golden holds a bad integer")
	return value
}

parse_f32 :: proc(text: string) -> f32 {
	value, ok := strconv.parse_f32(text)
	assert(ok, "a golden holds a bad number")
	return value
}

parse_ints :: proc(text: string, allocator: mem.Allocator) -> []i32 {
	items := split_list(text, " ")
	values := make([]i32, len(items), allocator)
	for item, ix in items {
		values[ix] = i32(parse_int(item))
	}
	return values
}

// An index, or `-` for none.
parse_option :: proc(text: string) -> Maybe(u16) {
	if text == "-" {
		return nil
	}
	return u16(parse_int(text))
}

parse_group :: proc(text: string) -> Script_Group {
	return Script_Group(parse_int(text))
}

parse_dimension :: proc(text: string) -> Dimension {
	return Dimension(parse_int(text))
}

parse_target :: proc(name: string) -> Target {
	switch name {
	case "mono":
		return Target_Mono{}
	case "normal":
		return target_from_smooth_mode(.Normal)
	case "light":
		return target_from_smooth_mode(.Light)
	case "lcd":
		return target_from_smooth_mode(.Lcd)
	case "vlcd":
		return target_from_smooth_mode(.Vertical_Lcd)
	case "linear":
		return Target_Smooth{mode = .Normal, symmetric_rendering = true, preserve_linear_metrics = true}
	}
	assert(false, "a golden holds an unknown target")
	return {}
}

// Metrics with the scaled standard widths `widths` lists. In temp memory.
axis_metrics :: proc(dim: Dimension, widths: string, extra_light: bool) -> Scaled_Axis_Metrics {
	metrics := Scaled_Axis_Metrics {
		dim = dim,
		widths = make([dynamic]Scaled_Width, context.temp_allocator),
		width_metrics = {is_extra_light = extra_light},
	}
	for scaled in parse_ints(widths, context.temp_allocator) {
		append(&metrics.widths, Scaled_Width{scaled = scaled, fitted = 0})
	}
	return metrics
}

// The axis of an `edges` row, whose edges are
// fpos/opos/flags/link/serif/blue scaled/blue fitted. In temp memory.
parse_edges_axis :: proc(dim: Dimension, text: string) -> Topo_Axis {
	axis := topo_axis_default(context.temp_allocator)
	axis.dim = dim
	for item, ix in split_list(text, " ") {
		parts := strings.split(item, "/", context.temp_allocator)
		edge := EDGE_DEFAULT
		edge.fpos = i16(parse_int(parts[0]))
		edge.opos = i32(parse_int(parts[1]))
		edge.pos = edge.opos
		edge.flags = transmute(Topo_Flags)u8(parse_int(parts[2]))
		edge.link_ix = parse_option(parts[3])
		edge.serif_ix = parse_option(parts[4])
		if parts[5] != "-" {
			edge.blue_edge = Scaled_Width {
				scaled = i32(parse_int(parts[5])),
				fitted = i32(parse_int(parts[6])),
			}
			edge.blue_provenance = Blue_Provenance {
				index    = u16(ix),
				is_shoot = ix % 2 == 1,
			}
		}
		append(&axis.edges, edge)
	}
	return axis
}
