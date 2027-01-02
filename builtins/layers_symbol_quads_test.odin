#+test
#+private file
package mln_builtins

import "core:math"
import "core:os"
import "core:reflect"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The glyph `A` at the rectangle `size` × `size` in the atlas.
glyph :: proc(size: u16, metrics: mln_engine.Glyph_Layout) -> mln_engine.Positioned_Glyph {
	rect := mln_engine.Rect_U16 {
		x = 0,
		y = 0,
		w = size,
		h = size,
	}
	return {
		content = mln_engine.Glyph_ID{code = u16('A')},
		x = 0.0,
		y = 0.0,
		vertical = false,
		scale = 1.0,
		rect = rect,
		metrics = metrics,
		section_index = 0,
		group = 0,
	}
}

// A shaping of one line with one glyph. Free it with
// `mln_engine.shaping_destroy`.
shaping_of :: proc(glyph_: mln_engine.Positioned_Glyph) -> mln_engine.Shaping {
	return {
		glyphs = slice.clone_to_dynamic([]mln_engine.Positioned_Glyph{glyph_}),
		lines = slice.clone_to_dynamic([]mln_engine.Positioned_Line{{len = 1}}),
	}
}

// Atlas padding is not scaled with the texture scale, so a 2x glyph quad
// is 1 logical pixel smaller than its 1x equivalent. Fractional metrics
// keep its center aligned with the 1x quad.
@(test)
layers__symbol__quads__tests__a_double_resolution_glyphs_quad_keeps_the_center_of_its_single_resolution_one :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	metrics1x := mln_engine.Glyph_Layout {
		left          = 0.0,
		top           = -8.0,
		advance       = 24,
		texture_scale = 1.0,
	}

	metrics2x := metrics1x
	metrics2x.left += 0.5
	metrics2x.top -= 0.5
	metrics2x.texture_scale = 2.0

	// The glyphs' rectangles in the atlas, their bitmaps padded by a
	// pixel each side: 30 px at 1x, 60 px at 2x.
	shaped_text1x := shaping_of(glyph(32, metrics1x))
	defer mln_engine.shaping_destroy(&shaped_text1x)

	shaped_text2x := shaping_of(glyph(62, metrics2x))
	defer mln_engine.shaping_destroy(&shaped_text2x)

	image_map: mln_engine.Image_Positions
	quads1x := glyph_quads(&shaped_text1x, {0.0, 0.0}, 0.0, .Auto, .Point, &image_map, false)
	defer delete(quads1x)
	quads2x := glyph_quads(&shaped_text2x, {0.0, 0.0}, 0.0, .Auto, .Point, &image_map, false)
	defer delete(quads2x)

	testing.expect_value(t, len(quads1x), 1)
	testing.expect_value(t, len(quads2x), 1)
	if len(quads1x) != 1 || len(quads2x) != 1 {
		return
	}

	// The 2x quad is 1 logical pixel smaller, and shifted by 0.5px to keep the
	// same center as the 1x quad.
	testkit.expect_ulps_eq(t, quads1x[0].tl.x + 0.5, quads2x[0].tl.x)
	testkit.expect_ulps_eq(t, quads1x[0].tl.y + 0.5, quads2x[0].tl.y)
	testkit.expect_ulps_eq(t, quads1x[0].br.x - 0.5, quads2x[0].br.x)
	testkit.expect_ulps_eq(t, quads1x[0].br.y - 0.5, quads2x[0].br.y)

	testkit.expect_ulps_eq(t, quads1x[0].br.x - quads1x[0].tl.x, 32.0)
	testkit.expect_ulps_eq(t, quads2x[0].br.x - quads2x[0].tl.x, 31.0)
	testkit.expect_ulps_eq(t, quads1x[0].br.y - quads1x[0].tl.y, 32.0)
	testkit.expect_ulps_eq(t, quads2x[0].br.y - quads2x[0].tl.y, 31.0)
}

@(test)
layers__symbol__quads__tests__an_anisotropic_color_glyph_quad_scales_x_and_y_independently :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A bitmap of 48×24, padded by a pixel each side.
	positioned := glyph(
		0,
		{left = 0.0, top = -8.0, advance = 24, texture_scale = {2.0, 1.0}, paint = mln_engine.GLYPH_PAINT_FIXED},
	)
	positioned.rect = {
		w = 50,
		h = 26,
	}
	shaped_text := shaping_of(positioned)
	defer mln_engine.shaping_destroy(&shaped_text)
	image_map: mln_engine.Image_Positions
	quads := glyph_quads(&shaped_text, {0.0, 0.0}, 0.0, .Auto, .Point, &image_map, false)
	defer delete(quads)
	if testing.expect_value(t, len(quads), 1) {
		testkit.expect_ulps_eq(t, quads[0].tr.x - quads[0].tl.x, 25.0)
		testkit.expect_ulps_eq(t, quads[0].bl.y - quads[0].tl.y, 26.0)
	}
}

// Calls `replay` with each case of the replay oracle's corpus of `function`
// (testdata/replay/<function>.md), whose corpus has `cases`, up to the first
// whose quads differ from the oracle's. `replay` returns temp memory.
replay_corpus :: proc(
	t: ^testing.T,
	function: string,
	cases: int,
	replay: proc(input: serde_json.Value, line: int) -> Symbol_Quads,
) {
	path := testkit.package_file(strings.concatenate({"testdata/replay/", function, ".jsonl"}, context.temp_allocator))
	text, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(text)
	rest := string(text)
	line_number := 0
	for line in strings.split_lines_iterator(&rest) {
		line_number += 1
		doc: serde_json.Document
		defer serde_json.document_destroy(&doc)
		if err := serde_json.document_parse(&doc, line); err != nil {
			testing.expectf(t, false, "line %d is not JSON", line_number)
			return
		}
		found := replay(replay_member(doc.root, "in"), line_number - 1)
		expected := replay_array(replay_member(doc.root, "out"))
		same := len(found) == len(expected)
		for i := 0; same && i < len(found); i += 1 {
			is_sdf := replay_bool(replay_member(expected[i], "is_sdf"))
			same = same_quad(found[i], replay_quad(expected[i])) && same_paint(found[i].paint, is_sdf)
		}
		if !same {
			test, _ := serde_json.value_as_str(replay_member(doc.root, "test"))
			quads := make([dynamic]Symbol_Quad, context.temp_allocator)
			for value in expected {
				append(&quads, replay_quad(value))
			}
			testing.expectf(t, false, "line %d (%s): expected %v, got %v", line_number, test, quads, found)
			return
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, line_number, cases)
}

// Whether a quad of `paint` samples a distance field, if the oracle's quad says so
// with `is_sdf`. An icon's quad doesn't say: its bucket knows.
same_paint :: proc(paint: Quad_Paint, is_sdf: bool) -> bool {
	switch paint in paint {
	case Quad_Paint_Icon:
		return true
	case Quad_Paint_Inline_Sdf:
		return is_sdf
	case mln_engine.Glyph_Paint:
		return is_sdf == !mln_engine.glyph_paint_is_color(paint)
	}
	unreachable()
}

// Whether two quads are the same but for their paint, their floats by their bits,
// every NaN equal to every NaN.
same_quad :: proc(a, b: Symbol_Quad) -> bool {
	same_vec2 :: proc(a, b: [2]f32) -> bool {
		for x, i in a {
			if transmute(u32)x != transmute(u32)b[i] && !(math.is_nan(x) && math.is_nan(b[i])) {
				return false
			}
		}
		return true
	}
	return(
		same_vec2(a.tl, b.tl) &&
		same_vec2(a.tr, b.tr) &&
		same_vec2(a.bl, b.bl) &&
		same_vec2(a.br, b.br) &&
		a.tex == b.tex &&
		same_vec2(a.pixel_offset_tl, b.pixel_offset_tl) &&
		same_vec2(a.pixel_offset_br, b.pixel_offset_br) &&
		same_vec2(a.glyph_offset, b.glyph_offset) &&
		same_vec2({a.glyph_center_x, 0.0}, {b.glyph_center_x, 0.0}) &&
		a.section_index == b.section_index &&
		same_vec2(a.min_font_scale, b.min_font_scale) \
	)
}

// The member `key` of `v`, or null.
replay_member :: proc(v: serde_json.Value, key: string) -> serde_json.Value {
	member, _ := serde_json.value_get(v, key)
	return member
}

replay_array :: proc(v: serde_json.Value) -> []serde_json.Value {
	array, _ := v.(serde_json.Array)
	return array[:]
}

replay_bool :: proc(v: serde_json.Value) -> bool {
	value, _ := v.(bool)
	return value
}

replay_int :: proc(v: serde_json.Value) -> i64 {
	i, _ := serde_json.value_as_i64(v)
	return i
}

// An `f32` of the corpus: a number widened to `f64`, or the name of one that
// JSON lacks.
replay_f32 :: proc(v: serde_json.Value) -> f32 {
	if text, ok := serde_json.value_as_str(v); ok {
		switch text {
		case "NaN":
			return math.nan_f32()
		case "inf":
			return math.INF_F32
		case "-inf":
			return math.NEG_INF_F32
		}
	}
	number, _ := serde_json.value_as_f64(v)
	return f32(number)
}

// A list of `N` floats.
replay_f32s :: proc($N: int, v: serde_json.Value) -> [N]f32 {
	floats: [N]f32
	for value, i in replay_array(v) {
		floats[i] = replay_f32(value)
	}
	return floats
}

// The member of `E` that the oracle names `v`; false for null.
replay_enum :: proc($E: typeid, v: serde_json.Value) -> (value: E, ok: bool) {
	text := serde_json.value_as_str(v) or_return
	for field in reflect.enum_fields_zipped(E) {
		name, _ := strings.remove_all(field.name, "_", context.temp_allocator)
		if name == text {
			return E(field.value), true
		}
	}
	return
}

replay_rect :: proc(v: serde_json.Value) -> mln_engine.Rect_U16 {
	sides := replay_array(v)
	return {
		x = u16(replay_int(sides[0])),
		y = u16(replay_int(sides[1])),
		w = u16(replay_int(sides[2])),
		h = u16(replay_int(sides[3])),
	}
}

replay_quad :: proc(v: serde_json.Value) -> Symbol_Quad {
	return {
		tl = replay_f32s(2, replay_member(v, "tl")),
		tr = replay_f32s(2, replay_member(v, "tr")),
		bl = replay_f32s(2, replay_member(v, "bl")),
		br = replay_f32s(2, replay_member(v, "br")),
		tex = replay_rect(replay_member(v, "tex")),
		pixel_offset_tl = replay_f32s(2, replay_member(v, "pixel_offset_tl")),
		pixel_offset_br = replay_f32s(2, replay_member(v, "pixel_offset_br")),
		glyph_offset = replay_f32s(2, replay_member(v, "glyph_offset")),
		glyph_center_x = replay_f32(replay_member(v, "glyph_center_x")),
		section_index = int(replay_int(replay_member(v, "section_index"))),
		min_font_scale = replay_f32s(2, replay_member(v, "min_font_scale")),
	}
}

// In temp memory.
replay_image :: proc(v: serde_json.Value) -> mln_engine.Image_Position {
	stretches :: proc(v: serde_json.Value) -> [dynamic]mln_style.Image_Stretch {
		list := make([dynamic]mln_style.Image_Stretch, context.temp_allocator)
		for value in replay_array(v) {
			ends := replay_f32s(2, value)
			append(&list, mln_style.Image_Stretch{ends[0], ends[1]})
		}
		return list
	}
	image := mln_engine.Image_Position {
		padded_rect = replay_rect(replay_member(v, "padded_rect")),
		pixel_ratio = replay_f32(replay_member(v, "pixel_ratio")),
		sdf         = replay_bool(replay_member(v, "sdf")),
		stretch_x   = stretches(replay_member(v, "stretch_x")),
		stretch_y   = stretches(replay_member(v, "stretch_y")),
	}
	if content := replay_member(v, "content"); !serde_json.value_is_null(content) {
		sides := replay_f32s(4, content)
		image.content = mln_style.Image_Content{sides[0], sides[1], sides[2], sides[3]}
	}
	if fit, ok := replay_enum(mln_style.Text_Fit, replay_member(v, "text_fit_width")); ok {
		image.text_fit_width = fit
	}
	if fit, ok := replay_enum(mln_style.Text_Fit, replay_member(v, "text_fit_height")); ok {
		image.text_fit_height = fit
	}
	return image
}

@(test)
port__layers__symbol__quads__replay_symbol_icon_quads :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_corpus(t, "symbol_icon_quads", 511, proc(input: serde_json.Value, _: int) -> Symbol_Quads {
		icon := replay_member(input, "icon")
		bounds := replay_f32s(4, replay_member(icon, "bounds"))
		padding := replay_f32s(4, replay_member(icon, "collision_padding"))
		shaped_icon := mln_engine.Positioned_Icon {
			image             = replay_image(replay_member(icon, "image")),
			bounds            = {bounds[0], bounds[1], bounds[2], bounds[3]},
			collision_padding = {padding[0], padding[1], padding[2], padding[3]},
		}
		return icon_quads(
			&shaped_icon,
			replay_f32(replay_member(input, "icon_size")),
			replay_f32(replay_member(input, "icon_rotate")),
			replay_bool(replay_member(input, "has_icon_text_fit")),
			context.temp_allocator,
		)
	})
}

@(test)
port__layers__symbol__quads__replay_symbol_glyph_quads :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_corpus(
		t,
		"symbol_glyph_quads",
		1000,
		proc(input: serde_json.Value, line_index: int) -> Symbol_Quads {
			group_size := 1 + line_index % 3
			shaping := replay_member(input, "shaping")
			icons := make(mln_engine.Image_Positions, context.temp_allocator)
			images, _ := replay_member(input, "icons").(serde_json.Object)
			for member in images {
				icons[member.key] = replay_image(member.value)
			}
			shaped_text := mln_engine.shaping_default(context.temp_allocator)
			shaped_text.verticalizable = replay_bool(replay_member(shaping, "verticalizable"))
			for line in replay_array(replay_member(shaping, "lines")) {
				start := len(shaped_text.glyphs)
				for glyph in replay_array(replay_member(line, "glyphs")) {
					content: mln_engine.Positioned_Content
					paint := mln_engine.GLYPH_PAINT_SDF
					if image, ok := serde_json.value_get(replay_member(glyph, "content"), "image"); ok {
						id, _ := serde_json.value_as_str(image)
						content = id
						// As shaping says, which the corpus doesn't have.
						if !icons[id].sdf {
							paint = mln_engine.GLYPH_PAINT_FIXED
						}
					} else {
						code := replay_int(replay_member(replay_member(glyph, "content"), "glyph"))
						content = mln_engine.Glyph_ID {
							code = u16(code),
						}
					}
					metrics := replay_member(glyph, "metrics")
					append(
						&shaped_text.glyphs,
						mln_engine.Positioned_Glyph {
							content = content,
							x = replay_f32(replay_member(glyph, "x")),
							y = replay_f32(replay_member(glyph, "y")),
							vertical = replay_bool(replay_member(glyph, "vertical")),
							scale = replay_f32(replay_member(glyph, "scale")),
							rect = replay_rect(replay_member(glyph, "rect")),
							metrics = {
								left = replay_f32(replay_member(metrics, "left")),
								top = replay_f32(replay_member(metrics, "top")),
								advance = u32(replay_int(replay_member(metrics, "advance"))),
								texture_scale = 2.0 if replay_bool(replay_member(metrics, "is_double_resolution")) else 1.0,
								paint = paint,
							},
							section_index = int(replay_int(replay_member(glyph, "section_index"))),
							group = u32((len(shaped_text.glyphs) - start) / group_size),
						},
					)
				}
				append(
					&shaped_text.lines,
					mln_engine.Positioned_Line {
						start = u32(start),
						len = u32(len(shaped_text.glyphs) - start),
						line_offset = replay_f32(replay_member(line, "line_offset")),
					},
				)
			}
			alignment, _ := replay_enum(
				mln_style.Text_Rotation_Alignment_Type,
				replay_member(input, "text_rotation_alignment"),
			)
			placement, _ := replay_enum(mln_style.Symbol_Placement_Type, replay_member(input, "placement"))
			return glyph_quads(
				&shaped_text,
				replay_f32s(2, replay_member(input, "text_offset")),
				replay_f32(replay_member(input, "text_rotate")),
				alignment,
				placement,
				&icons,
				replay_bool(replay_member(input, "allow_vertical_placement")),
				context.temp_allocator,
			)
		},
	)
}

@(test)
layers__symbol__quads__tests__grouped_line_quads_share_curve_anchor_but_preserve_ungrouped_centers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	base_metrics := mln_engine.Glyph_Layout {
		left          = 0.0,
		top           = -8.0,
		advance       = 20,
		texture_scale = 1.0,
	}
	mark_metrics := base_metrics
	mark_metrics.advance = 0
	first := glyph(24, base_metrics)
	first.x = -30.0
	mark := glyph(16, mark_metrics)
	mark.x = -25.0
	second := glyph(24, base_metrics)
	second.x = -10.0
	third := glyph(24, base_metrics)
	third.x = 10.0
	// All four glyphs share group 0, which spans -30 to 30 around the center 0.
	shaped := mln_engine.Shaping {
		glyphs = slice.clone_to_dynamic([]mln_engine.Positioned_Glyph{first, mark, second, third}),
		lines  = slice.clone_to_dynamic([]mln_engine.Positioned_Line{{len = 4}}),
	}
	defer mln_engine.shaping_destroy(&shaped)
	icons: mln_engine.Image_Positions
	quads := glyph_quads(&shaped, {0.0, 0.0}, 0.0, .Map, .Line, &icons, false)
	defer delete(quads)
	testing.expect_value(t, len(quads), 4)
	centers := [4]f32{-20.0, 0.0, 0.0, 20.0}
	for center, i in centers {
		testing.expect_value(t, quads[i].glyph_offset.x, 0.0)
		testing.expect_value(t, quads[i].glyph_center_x, center)
	}
}
