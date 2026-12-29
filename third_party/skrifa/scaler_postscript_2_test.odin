#+test
#+private file
package mln_third_party_skrifa

// These compare the hinter with the oracle over every glyph of the fonts named
// in `testdata/cff-hint-05/subfonts.txt` and `draws.txt`
// (testdata/cff-hint-05/README.md).

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// A `font` line of the goldens: the font's path from mln-rs's root,
// the size and the normalized coordinates.
Golden_Font :: struct {
	path:   string,
	ppem:   f32,
	coords: []font_types.F2_Dot14, // In temp memory.
}

golden_font_line :: proc(t: ^testing.T, line: string) -> (font: Golden_Font, ok: bool) {
	fields := strings.split(line, " ", context.temp_allocator)
	font.path = fields[1]
	bits := strconv.parse_u64_of_base(strings.trim_prefix(fields[2], "ppem="), 16) or_return
	font.ppem = transmute(f32)u32(bits)
	coords := make([dynamic]font_types.F2_Dot14, context.temp_allocator)
	list := strings.trim_prefix(fields[3], "coords=")
	if list != "-" {
		for part in strings.split(list, ",", context.temp_allocator) {
			value := strconv.parse_i64_of_base(part, 10) or_return
			append(&coords, font_types.F2_Dot14(i16(value)))
		}
	}
	font.coords = coords[:]
	return font, true
}

// The bytes of a golden's font: free them with `delete`. Fonts under
// `third_party` are read beside this package, the others from
// mln-rs's files.
golden_font_read :: proc(t: ^testing.T, path: string) -> (data: []u8, ok: bool) {
	THIRD_PARTY :: "third_party/"
	if !strings.has_prefix(path, THIRD_PARTY) {
		return testkit.read_crate_file(t, "", path)
	}
	file := testkit.package_file(strings.concatenate({"../", path[len(THIRD_PARTY):]}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(file, context.allocator)
	return data, testing.expectf(t, err == nil, "could not read %s", file)
}

// The font's `CFF2` or `CFF` table with the em size of its `head`, as
// read_fonts' font model reads it. It borrows `data`.
golden_cff :: proc(t: ^testing.T, data: []u8) -> (cff: read_fonts.Cff_Font, ok: bool) {
	font, font_err := read_fonts.font_ref_make(data)
	testing.expect(t, font_err == nil) or_return
	table, table_ok := read_fonts.font_ref_table_data(&font, font_types.Tag{'C', 'F', 'F', '2'})
	if !table_ok {
		table, table_ok = read_fonts.font_ref_table_data(&font, font_types.Tag{'C', 'F', 'F', ' '})
	}
	testing.expect(t, table_ok) or_return
	upem: Maybe(i32)
	if head, head_err := read_fonts.table_provider_head(&font); head_err == nil {
		upem = i32(read_fonts.head_units_per_em(&head))
	}
	err: read_fonts.Error
	cff, err = read_fonts.cff_font_make(table.bytes, 0, upem)
	return cff, testing.expect_value(t, err, read_fonts.Error.None)
}

golden_maybe_fixed :: proc(b: ^strings.Builder, value: Maybe(font_types.Fixed)) {
	if v, ok := value.?; ok {
		strings.write_int(b, int(i32(v)))
	} else {
		strings.write_string(b, "none")
	}
}

// Records commands with their 16.16 bits in decimal, as ` M x y`, ` L x y`,
// ` C cx0 cy0 cx1 cy1 x y`, ` Z` and ` E` (`finish`).
Command_Recorder :: struct {
	command_sink: read_fonts.Command_Sink,
	text:         ^strings.Builder,
}

record_command :: proc(sink: ^read_fonts.Command_Sink, op: string, values: []font_types.Fixed) {
	self := container_of(sink, Command_Recorder, "command_sink")
	strings.write_byte(self.text, ' ')
	strings.write_string(self.text, op)
	for value in values {
		strings.write_byte(self.text, ' ')
		strings.write_int(self.text, int(i32(value)))
	}
}

@(rodata)
command_recorder_vtable := read_fonts.Command_Sink_VTable {
	move_to = proc(sink: ^read_fonts.Command_Sink, x, y: font_types.Fixed) {
		record_command(sink, "M", {x, y})
	},
	line_to = proc(sink: ^read_fonts.Command_Sink, x, y: font_types.Fixed) {
		record_command(sink, "L", {x, y})
	},
	curve_to = proc(sink: ^read_fonts.Command_Sink, cx0, cy0, cx1, cy1, x, y: font_types.Fixed) {
		record_command(sink, "C", {cx0, cy0, cx1, cy1, x, y})
	},
	close = proc(sink: ^read_fonts.Command_Sink) {
		record_command(sink, "Z", {})
	},
	finish = proc(sink: ^read_fonts.Command_Sink) {
		record_command(sink, "E", {})
	},
}

// Records a path with its `f32`s as eight lowercase hex digits of their bits.
Path_Recorder :: struct {
	path_sink: read_fonts.Path_Sink,
	text:      ^strings.Builder,
}

record_path :: proc(sink: ^read_fonts.Path_Sink, op: string, values: []f32) {
	self := container_of(sink, Path_Recorder, "path_sink")
	strings.write_byte(self.text, ' ')
	strings.write_string(self.text, op)
	for value in values {
		fmt.sbprintf(self.text, " %08x", transmute(u32)value)
	}
}

@(rodata)
path_recorder_vtable := read_fonts.Path_Sink_VTable {
	move_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		record_path(sink, "M", {x, y})
	},
	line_to = proc(sink: ^read_fonts.Path_Sink, x, y: f32) {
		record_path(sink, "L", {x, y})
	},
	quad_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, x, y: f32) {
		record_path(sink, "Q", {cx0, cy0, x, y})
	},
	curve_to = proc(sink: ^read_fonts.Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		record_path(sink, "C", {cx0, cy0, cx1, cy1, x, y})
	},
	close = proc(sink: ^read_fonts.Path_Sink) {
		record_path(sink, "Z", {})
	},
}

// Compares `actual` with the golden text, reporting the first line that
// differs.
golden_compare :: proc(t: ^testing.T, name, want, actual: string) {
	if want == actual {
		return
	}
	want_rest, got_rest := want, actual
	for line := 1;; line += 1 {
		w, w_ok := strings.split_lines_iterator(&want_rest)
		g, g_ok := strings.split_lines_iterator(&got_rest)
		if !w_ok && !g_ok {
			break
		}
		if w_ok != g_ok || w != g {
			testing.expectf(
				t,
				false,
				"%s:%d differs\n  want: %s\n  got:  %s",
				name,
				line,
				w if w_ok else "<end>",
				g if g_ok else "<end>",
			)
			return
		}
	}
	testing.expectf(t, false, "%s: differs in its final newline", name)
}

golden_text :: proc(t: ^testing.T, name: string) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/cff-hint-05/", name}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	return data, testing.expectf(t, err == nil, "could not read %s", path)
}

// The hint state of every subfont, and every glyph's commands as the hinter
// and the matrix sink leave them, in 16.16.
@(test)
port__scaler__postscript__golden__subfonts_hint_as_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	want, want_ok := golden_text(t, "subfonts.txt")
	if !want_ok {
		return
	}
	defer delete(want)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	rest := string(want)
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "font ") {
			continue
		}
		fmt.sbprintfln(&out, "%s", line)
		golden, line_ok := golden_font_line(t, line)
		if !testing.expectf(t, line_ok, "bad line %q", line) {
			return
		}
		data, data_ok := golden_font_read(t, golden.path)
		if !data_ok {
			return
		}
		defer delete(data)
		cff, cff_ok := golden_cff(t, data)
		if !cff_ok {
			return
		}
		// One past the last, which fails.
		for index in 0 ..= read_fonts.cff_font_num_subfonts(&cff) {
			fmt.sbprintf(&out, "subfont %d ", index)
			hinted, err := hinted_subfont_make(&cff, index, golden.coords, golden.ppem)
			if err != .None {
				strings.write_string(&out, "err ")
				read_fonts.error_format(&out, err)
				strings.write_byte(&out, '\n')
				continue
			}
			strings.write_string(&out, "scale=")
			golden_maybe_fixed(&out, hinted.transform.scale)
			strings.write_string(&out, " matrix=")
			for element, i in font_types.matrix_elements(&hinted.transform.matrix_) {
				if i > 0 {
					strings.write_byte(&out, ',')
				}
				strings.write_int(&out, int(i32(element)))
			}
			state := &hinted.hint_state
			fmt.sbprintf(
				&out,
				" state scale=%d blue_scale=%d suppress=%d em_box=%d boost=%d zones=%d",
				i32(state.scale),
				i32(state.blue_scale),
				int(state.suppress_overshoot),
				int(state.do_em_box_hints),
				i32(state.boost),
				state.zone_count,
			)
			for zone in hint_state_zones(state) {
				fmt.sbprintf(
					&out,
					" %d:%d:%d:%d:%d",
					int(zone.is_bottom),
					i32(zone.cs_bottom_edge),
					i32(zone.cs_top_edge),
					i32(zone.cs_flat_edge),
					i32(zone.ds_flat_edge),
				)
			}
			strings.write_byte(&out, '\n')
		}
		for raw in 0 ..= read_fonts.cff_font_num_glyphs(&cff) {
			glyph := font_types.Glyph_Id(u32(raw))
			fmt.sbprintf(&out, "glyph %d ", raw)
			index, index_ok := read_fonts.cff_font_subfont_index(&cff, glyph)
			if !index_ok {
				strings.write_string(&out, "none\n")
				continue
			}
			fmt.sbprintf(&out, "%d ", index)
			commands := strings.builder_make(context.temp_allocator)
			recorder := Command_Recorder {
				command_sink = {vtable = &command_recorder_vtable},
				text = &commands,
			}
			hinted, err := hinted_subfont_make(&cff, index, golden.coords, golden.ppem)
			width: Maybe(font_types.Fixed)
			if err == .None {
				// As `post_script_hinter_draw` chains its sinks.
				transform := hinted_transforming_sink_make(&recorder.command_sink, hinted.transform.matrix_)
				inner := &recorder.command_sink
				if hinted.transform.matrix_ != font_types.matrix_identity(font_types.Fixed) {
					inner = &transform.command_sink
				}
				hinting := hinting_sink_make(&hinted.hint_state, inner)
				width, err = read_fonts.cff_font_evaluate_charstring(
					&cff,
					&hinted.subfont,
					glyph,
					golden.coords,
					&hinting.command_sink,
				)
			}
			if err != .None {
				strings.write_string(&out, "err ")
				read_fonts.error_format(&out, err)
			} else {
				strings.write_string(&out, "width=")
				golden_maybe_fixed(&out, width)
			}
			strings.write_string(&out, strings.to_string(commands))
			strings.write_byte(&out, '\n')
		}
	}
	golden_compare(t, "subfonts.txt", string(want), strings.to_string(out))
}

// What `post_script_hinter_draw` draws and reports for every glyph, from a
// hinter holding its subfonts and from one that reads each again, as it
// does past `CACHED_SUBFONTS`.
@(test)
port__scaler__postscript__golden__hinter_draws_as_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	want, want_ok := golden_text(t, "draws.txt")
	if !want_ok {
		return
	}
	defer delete(want)
	for cached in ([?]bool{true, false}) {
		out := strings.builder_make()
		defer strings.builder_destroy(&out)
		rest := string(want)
		for line in strings.split_lines_iterator(&rest) {
			if !strings.has_prefix(line, "font ") {
				continue
			}
			fmt.sbprintfln(&out, "%s", line)
			golden, line_ok := golden_font_line(t, line)
			if !testing.expectf(t, line_ok, "bad line %q", line) {
				return
			}
			data, data_ok := golden_font_read(t, golden.path)
			if !data_ok {
				return
			}
			defer delete(data)
			cff, cff_ok := golden_cff(t, data)
			if !cff_ok {
				return
			}
			default_font, font_ok := read_fonts.font_make(read_fonts.source_from_blob(data), 0)
			if !testing.expect(t, font_ok) {
				return
			}
			defer read_fonts.font_destroy(&default_font)
			font := read_fonts.instance_builder_build(
				read_fonts.instance_builder_normalized_coords(
					read_fonts.font_instance_builder(&default_font),
					golden.coords,
				),
			)
			defer read_fonts.font_destroy(&font)
			outlines := read_fonts.font_outline_glyphs(&font)
			hinter := post_script_hinter_default()
			defer post_script_hinter_destroy(&hinter)
			configured := false
			for raw in 0 ..= read_fonts.cff_font_num_glyphs(&cff) {
				fmt.sbprintf(&out, "glyph %d", raw)
				glyph, glyph_ok := read_fonts.outline_glyphs_get(&outlines, font_types.Glyph_Id(u32(raw)))
				outline, is_cff := &glyph.(read_fonts.Cff_Glyph)
				if !glyph_ok || !is_cff {
					strings.write_string(&out, " none\n")
					continue
				}
				if !configured {
					configured = true
					post_script_hinter_reconfigure(
						&hinter,
						outline.cff,
						read_fonts.font_normalized_coords(&font),
						golden.ppem,
					)
					if !cached {
						clear(&hinter.subfonts)
					}
				}
				path := strings.builder_make(context.temp_allocator)
				recorder := Path_Recorder {
					path_sink = {vtable = &path_recorder_vtable},
					text = &path,
				}
				metrics, err := post_script_hinter_draw(&hinter, &font, outline, &recorder.path_sink)
				if err != nil {
					strings.write_string(&out, " err ")
					scale_error_format(&out, err)
				} else if advance, stated := metrics.h_advance.?; stated {
					fmt.sbprintf(&out, " h_advance=%08x", transmute(u32)advance)
				} else {
					strings.write_string(&out, " h_advance=none")
				}
				strings.write_string(&out, strings.to_string(path))
				strings.write_byte(&out, '\n')
			}
		}
		golden_compare(t, "draws.txt", string(want), strings.to_string(out))
	}
}

// `post_script_hinter_reconfigure` keeps the first subfonts, at most
// `CACHED_SUBFONTS`, for the last size only; one that cannot be read fails
// its own glyphs with `Malformed` and draws nothing.
@(test)
port__scaler__postscript__unreadable_subfont_fails_only_its_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := golden_font_read(t, "third_party/read_fonts/testdata/cff-02/material_icons_subset_matrix.ttf")
	if !data_ok {
		return
	}
	defer delete(data)
	cff, cff_ok := golden_cff(t, data)
	if !cff_ok {
		return
	}
	hinter := post_script_hinter_default()
	defer post_script_hinter_destroy(&hinter)
	post_script_hinter_reconfigure(&hinter, &cff, {}, 13.0)
	post_script_hinter_reconfigure(&hinter, &cff, {}, 24.0)
	testing.expect_value(t, hinter.ppem, 24.0)
	testing.expect_value(t, len(hinter.subfonts), int(min(read_fonts.cff_font_num_subfonts(&cff), CACHED_SUBFONTS)))
	if len(hinter.subfonts) == 0 {
		return
	}
	hinted, readable := hinter.subfonts[0].?
	testing.expect(t, readable)
	expected, expected_err := hinted_subfont_make(&cff, 0, {}, 24.0)
	testing.expect_value(t, expected_err, read_fonts.Error.None)
	testing.expect(t, hinted.hint_state == expected.hint_state)

	hinter.subfonts[0] = nil
	outline := read_fonts.Cff_Glyph {
		cff           = &cff,
		glyph         = font_types.Glyph_Id(1),
		subfont_index = 0,
		source        = .Cff,
	}
	path := strings.builder_make(context.temp_allocator)
	recorder := Path_Recorder {
		path_sink = {vtable = &path_recorder_vtable},
		text = &path,
	}
	font: read_fonts.Font
	_, err := post_script_hinter_draw(&hinter, &font, &outline, &recorder.path_sink)
	testing.expect_value(t, err, Scale_Error(Scale_Error_Outline(.Malformed)))
	testing.expect_value(t, strings.to_string(path), "")
}
