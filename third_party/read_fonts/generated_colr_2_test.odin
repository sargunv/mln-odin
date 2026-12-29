#+test
#+private file
package mln_third_party_read_fonts

// Golden tests of generated_colr_2.odin (testdata/colr-02/README.md). The oracle
// reads every table of that file from synthesized bytes, and every paint that the
// COLRv1 test fonts reach, through every accessor, and prints them; these tests
// build the same text. The dumps of the tables visit the accessors in the
// oracle's order.

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// ---- text of values ----

// `err <Display text>`, in temp memory.
err_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "err ")
	read_error_format(&b, err)
	return strings.to_string(b)
}

rng :: proc(r: Range(int)) -> string {
	return fmt.tprintf("%d..%d", r.start, r.end)
}

// Lowercase hex of `b`, `-` when it is empty, in temp memory.
hex_text :: proc(b: []u8) -> string {
	if len(b) == 0 {
		return "-"
	}
	s := strings.builder_make(context.temp_allocator)
	for x in b {
		fmt.sbprintf(&s, "%02x", x)
	}
	return strings.to_string(s)
}

indent :: proc(depth: int) -> string {
	return strings.repeat("  ", depth, context.temp_allocator)
}

paint_name :: proc(p: ^Paint) -> string {
	switch _ in p {
	case Paint_Colr_Layers:
		return "ColrLayers"
	case Paint_Solid:
		return "Solid"
	case Paint_Var_Solid:
		return "VarSolid"
	case Paint_Linear_Gradient:
		return "LinearGradient"
	case Paint_Var_Linear_Gradient:
		return "VarLinearGradient"
	case Paint_Radial_Gradient:
		return "RadialGradient"
	case Paint_Var_Radial_Gradient:
		return "VarRadialGradient"
	case Paint_Sweep_Gradient:
		return "SweepGradient"
	case Paint_Var_Sweep_Gradient:
		return "VarSweepGradient"
	case Paint_Glyph:
		return "Glyph"
	case Paint_Colr_Glyph:
		return "ColrGlyph"
	case Paint_Transform:
		return "Transform"
	case Paint_Var_Transform:
		return "VarTransform"
	case Paint_Translate:
		return "Translate"
	case Paint_Var_Translate:
		return "VarTranslate"
	case Paint_Scale:
		return "Scale"
	case Paint_Var_Scale:
		return "VarScale"
	case Paint_Scale_Around_Center:
		return "ScaleAroundCenter"
	case Paint_Var_Scale_Around_Center:
		return "VarScaleAroundCenter"
	case Paint_Scale_Uniform:
		return "ScaleUniform"
	case Paint_Var_Scale_Uniform:
		return "VarScaleUniform"
	case Paint_Scale_Uniform_Around_Center:
		return "ScaleUniformAroundCenter"
	case Paint_Var_Scale_Uniform_Around_Center:
		return "VarScaleUniformAroundCenter"
	case Paint_Rotate:
		return "Rotate"
	case Paint_Var_Rotate:
		return "VarRotate"
	case Paint_Rotate_Around_Center:
		return "RotateAroundCenter"
	case Paint_Var_Rotate_Around_Center:
		return "VarRotateAroundCenter"
	case Paint_Skew:
		return "Skew"
	case Paint_Var_Skew:
		return "VarSkew"
	case Paint_Skew_Around_Center:
		return "SkewAroundCenter"
	case Paint_Var_Skew_Around_Center:
		return "VarSkewAroundCenter"
	case Paint_Composite:
		return "Composite"
	case Paint_Glyph2:
		return "Glyph2"
	}
	return ""
}

// A resolved child paint: its variant, format, minimum range and data
// length, in temp memory.
paint_summary :: proc(p: ^Paint) -> string {
	return fmt.tprintf(
		"%s format=%d min=%s data_len=%d",
		paint_name(p),
		paint_format(p),
		rng(paint_min_byte_range(p)),
		len(paint_offset_data(p).bytes),
	)
}

// How the oracle prints an order.
ordering_text :: proc(a, b: Composite_Mode) -> string {
	if a < b {
		return "Less"
	}
	if a > b {
		return "Greater"
	}
	return "Equal"
}

// ---- fonts (the oracle's `dump_font`) ----

// The COLRv1 fonts of the test data; its other fonts have no COLR table.
FONTS :: [?]string{"colr_1.ttf", "colr_1_variable.ttf"}

// Every paint reachable from the font's base glyph list and layer list,
// once each (by its position in the COLR table), depth first; the paints of
// generated_colr_2.odin's tables with every accessor.
dump_font :: proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
	font, font_err := font_ref_make(data)
	if !testing.expect_value(t, font_err, nil) {
		return
	}
	colr, colr_err := table_provider_expect_table(&font, Colr)
	if !testing.expect_value(t, colr_err, nil) {
		return
	}
	base := uintptr(raw_data(colr_offset_data(&colr).bytes))
	seen := make(map[uintptr]struct{}, context.temp_allocator)
	if list, err, ok := colr_base_glyph_list(&colr); ok && err == nil {
		for r in base_glyph_list_base_glyph_paint_records(&list) {
			golden_line(d, "base_glyph %d", u32(base_glyph_paint_glyph_id(r)))
			if p, perr := base_glyph_paint_paint(r, base_glyph_list_offset_data(&list)); perr == nil {
				walk(d, &p, base, &seen, 1)
			} else {
				golden_line(d, "  %s", err_text(perr))
			}
		}
	}
	if list, err, ok := colr_layer_list(&colr); ok && err == nil {
		paints := layer_list_paints(&list)
		for i in 0 ..< array_of_offsets_len(&paints) {
			golden_line(d, "layer %d", i)
			if p, perr := array_of_offsets_get(&paints, i); perr == nil {
				walk(d, &p, base, &seen, 1)
			} else {
				golden_line(d, "  %s", err_text(perr))
			}
		}
	}
}

walk :: proc(d: ^Golden_Dump, p: ^Paint, base: uintptr, seen: ^map[uintptr]struct{}, depth: int) {
	at := uintptr(raw_data(paint_offset_data(p).bytes)) - base
	ind := indent(depth)
	if at in seen {
		golden_line(d, "%sat %d %s (seen)", ind, at, paint_name(p))
		return
	}
	seen[at] = {}
	golden_line(d, "%sat %d %s", ind, at, paint_summary(p))
	if dump_paint_detail(d, p, depth + 1) {
		for &c in children(p) {
			if c.err == nil {
				walk(d, &c.paint, base, seen, depth + 1)
			} else {
				golden_line(d, "%s  child %s", ind, err_text(c.err))
			}
		}
	}
}

// ---- the tests ----

@(test)
port__tables__colr__font_paints_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for name in FONTS {
		rel := strings.concatenate({"testdata/colr-01/", name}, context.temp_allocator)
		path := testkit.package_file(rel)
		data, err := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, err == nil, "could not read %s: %s", path, os.error_string(err)) {
			continue
		}
		defer delete(data)
		d := golden_dump_make()
		defer golden_dump_destroy(&d)
		dump_font(t, &d, data)
		golden := strings.concatenate({"colr-02/", name, ".paints.txt"}, context.temp_allocator)
		golden_expect(t, golden, strings.to_string(d.text))
	}
}

@(test)
port__tables__colr__paint_tables_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The cases' bytes are the hex of the golden's `case` lines.
	path := testkit.package_file("testdata/colr-02/synth.txt")
	golden, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %s", path, os.error_string(read_err)) {
		return
	}
	defer delete(golden)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	rest := string(golden)
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "case ") {
			continue
		}
		fields := strings.split(line, " ", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 3, "bad case line %q", line) {
			return
		}
		bytes: []u8
		if fields[2] != "-" {
			hex_err: hex.Error
			bytes, hex_err = hex.decode(transmute([]u8)fields[2], context.temp_allocator)
			if !testing.expectf(t, hex_err == nil, "bad hex in %q", line) {
				return
			}
		}
		golden_line(&d, "%s", line)
		dump_case(t, &d, fields[1], bytes)
	}
	// Every raw composite mode.
	for raw in 0 ..= 255 {
		m := composite_mode_make(u8(raw))
		golden_line(
			&d,
			"composite_mode raw=%d new=%s from_raw=%s to_raw=%d cmp_default=%s",
			raw,
			composite_mode_debug_names[m],
			composite_mode_debug_names[composite_mode_from_raw([1]u8{u8(raw)})],
			composite_mode_to_raw(m)[0],
			ordering_text(m, COMPOSITE_MODE_DEFAULT),
		)
	}
	golden_line(&d, "default composite_mode=%s", composite_mode_debug_names[COMPOSITE_MODE_DEFAULT])
	golden_line(&d, "default Affine2x3")
	affine := affine2x3_default()
	dump_affine2x3(&d, &affine, 1)
	golden_line(&d, "default VarAffine2x3")
	var_affine := var_affine2x3_default()
	dump_var_affine2x3(&d, &var_affine, 1)
	golden_expect(t, "colr-02/synth.txt", strings.to_string(d.text))
}

// ---- one dump per table ----

dump_paint_glyph :: proc(d: ^Golden_Dump, t: ^Paint_Glyph, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintGlyph format=%d paint_offset=%d glyph_id=%d",
		ind,
		paint_glyph_format(t),
		font_types.offset24_to_u32(paint_glyph_paint_offset(t)),
		u32(paint_glyph_glyph_id(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s glyph_id=%s",
		ind,
		rng(paint_glyph_format_byte_range(t)),
		rng(paint_glyph_paint_offset_byte_range(t)),
		rng(paint_glyph_glyph_id_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_glyph_min_byte_range(t)),
		hex_text(paint_glyph_min_table_bytes(t)),
		len(paint_glyph_offset_data(t).bytes),
	)
	if p, err := paint_glyph_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_glyph_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_glyph_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o))); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_glyph2 :: proc(d: ^Golden_Dump, t: ^Paint_Glyph2, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintGlyph2 format=%d paint_offset=%d glyph_id=%d",
		ind,
		paint_glyph2_format(t),
		font_types.offset24_to_u32(paint_glyph2_paint_offset(t)),
		font_types.glyph_id24_to_u32(paint_glyph2_glyph_id(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s glyph_id=%s",
		ind,
		rng(paint_glyph2_format_byte_range(t)),
		rng(paint_glyph2_paint_offset_byte_range(t)),
		rng(paint_glyph2_glyph_id_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_glyph2_min_byte_range(t)),
		hex_text(paint_glyph2_min_table_bytes(t)),
		len(paint_glyph2_offset_data(t).bytes),
	)
	if p, err := paint_glyph2_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_glyph2_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_glyph2_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_colr_glyph :: proc(d: ^Golden_Dump, t: ^Paint_Colr_Glyph, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintColrGlyph format=%d glyph_id=%d",
		ind,
		paint_colr_glyph_format(t),
		u32(paint_colr_glyph_glyph_id(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s glyph_id=%s",
		ind,
		rng(paint_colr_glyph_format_byte_range(t)),
		rng(paint_colr_glyph_glyph_id_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_colr_glyph_min_byte_range(t)),
		hex_text(paint_colr_glyph_min_table_bytes(t)),
		len(paint_colr_glyph_offset_data(t).bytes),
	)
	n := u32(min(len(paint_colr_glyph_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_colr_glyph_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_transform :: proc(d: ^Golden_Dump, t: ^Paint_Transform, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintTransform format=%d paint_offset=%d transform_offset=%d",
		ind,
		paint_transform_format(t),
		font_types.offset24_to_u32(paint_transform_paint_offset(t)),
		font_types.offset24_to_u32(paint_transform_transform_offset(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s transform_offset=%s",
		ind,
		rng(paint_transform_format_byte_range(t)),
		rng(paint_transform_paint_offset_byte_range(t)),
		rng(paint_transform_transform_offset_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_transform_min_byte_range(t)),
		hex_text(paint_transform_min_table_bytes(t)),
		len(paint_transform_offset_data(t).bytes),
	)
	if p, err := paint_transform_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	if c, err := paint_transform_transform(t); err == nil {
		golden_line(d, "%s  transform:", ind)
		dump_affine2x3(d, &c, depth + 2)
	} else {
		golden_line(d, "%s  transform: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_transform_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_transform_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_transform :: proc(d: ^Golden_Dump, t: ^Paint_Var_Transform, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarTransform format=%d paint_offset=%d transform_offset=%d",
		ind,
		paint_var_transform_format(t),
		font_types.offset24_to_u32(paint_var_transform_paint_offset(t)),
		font_types.offset24_to_u32(paint_var_transform_transform_offset(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s transform_offset=%s",
		ind,
		rng(paint_var_transform_format_byte_range(t)),
		rng(paint_var_transform_paint_offset_byte_range(t)),
		rng(paint_var_transform_transform_offset_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_transform_min_byte_range(t)),
		hex_text(paint_var_transform_min_table_bytes(t)),
		len(paint_var_transform_offset_data(t).bytes),
	)
	if p, err := paint_var_transform_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	if c, err := paint_var_transform_transform(t); err == nil {
		golden_line(d, "%s  transform:", ind)
		dump_var_affine2x3(d, &c, depth + 2)
	} else {
		golden_line(d, "%s  transform: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_transform_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_transform_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_affine2x3 :: proc(d: ^Golden_Dump, t: ^Affine2x3, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sAffine2x3 xx=%d yx=%d xy=%d yy=%d dx=%d dy=%d",
		ind,
		i32(affine2x3_xx(t)),
		i32(affine2x3_yx(t)),
		i32(affine2x3_xy(t)),
		i32(affine2x3_yy(t)),
		i32(affine2x3_dx(t)),
		i32(affine2x3_dy(t)),
	)
	golden_line(
		d,
		"%s  ranges xx=%s yx=%s xy=%s yy=%s dx=%s dy=%s",
		ind,
		rng(affine2x3_xx_byte_range(t)),
		rng(affine2x3_yx_byte_range(t)),
		rng(affine2x3_xy_byte_range(t)),
		rng(affine2x3_yy_byte_range(t)),
		rng(affine2x3_dx_byte_range(t)),
		rng(affine2x3_dy_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(affine2x3_min_byte_range(t)),
		hex_text(affine2x3_min_table_bytes(t)),
		len(affine2x3_offset_data(t).bytes),
	)
	n := u32(min(len(affine2x3_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := affine2x3_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o))); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_var_affine2x3 :: proc(d: ^Golden_Dump, t: ^Var_Affine2x3, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sVarAffine2x3 xx=%d yx=%d xy=%d yy=%d dx=%d dy=%d var_index_base=%d",
		ind,
		i32(var_affine2x3_xx(t)),
		i32(var_affine2x3_yx(t)),
		i32(var_affine2x3_xy(t)),
		i32(var_affine2x3_yy(t)),
		i32(var_affine2x3_dx(t)),
		i32(var_affine2x3_dy(t)),
		var_affine2x3_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges xx=%s yx=%s xy=%s yy=%s dx=%s dy=%s var_index_base=%s",
		ind,
		rng(var_affine2x3_xx_byte_range(t)),
		rng(var_affine2x3_yx_byte_range(t)),
		rng(var_affine2x3_xy_byte_range(t)),
		rng(var_affine2x3_yy_byte_range(t)),
		rng(var_affine2x3_dx_byte_range(t)),
		rng(var_affine2x3_dy_byte_range(t)),
		rng(var_affine2x3_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(var_affine2x3_min_byte_range(t)),
		hex_text(var_affine2x3_min_table_bytes(t)),
		len(var_affine2x3_offset_data(t).bytes),
	)
	n := u32(min(len(var_affine2x3_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := var_affine2x3_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_translate :: proc(d: ^Golden_Dump, t: ^Paint_Translate, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintTranslate format=%d paint_offset=%d dx=%d dy=%d",
		ind,
		paint_translate_format(t),
		font_types.offset24_to_u32(paint_translate_paint_offset(t)),
		i16(paint_translate_dx(t)),
		i16(paint_translate_dy(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s dx=%s dy=%s",
		ind,
		rng(paint_translate_format_byte_range(t)),
		rng(paint_translate_paint_offset_byte_range(t)),
		rng(paint_translate_dx_byte_range(t)),
		rng(paint_translate_dy_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_translate_min_byte_range(t)),
		hex_text(paint_translate_min_table_bytes(t)),
		len(paint_translate_offset_data(t).bytes),
	)
	if p, err := paint_translate_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_translate_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_translate_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_translate :: proc(d: ^Golden_Dump, t: ^Paint_Var_Translate, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarTranslate format=%d paint_offset=%d dx=%d dy=%d var_index_base=%d",
		ind,
		paint_var_translate_format(t),
		font_types.offset24_to_u32(paint_var_translate_paint_offset(t)),
		i16(paint_var_translate_dx(t)),
		i16(paint_var_translate_dy(t)),
		paint_var_translate_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s dx=%s dy=%s var_index_base=%s",
		ind,
		rng(paint_var_translate_format_byte_range(t)),
		rng(paint_var_translate_paint_offset_byte_range(t)),
		rng(paint_var_translate_dx_byte_range(t)),
		rng(paint_var_translate_dy_byte_range(t)),
		rng(paint_var_translate_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_translate_min_byte_range(t)),
		hex_text(paint_var_translate_min_table_bytes(t)),
		len(paint_var_translate_offset_data(t).bytes),
	)
	if p, err := paint_var_translate_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_translate_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_translate_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_scale :: proc(d: ^Golden_Dump, t: ^Paint_Scale, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintScale format=%d paint_offset=%d scale_x=%d scale_y=%d",
		ind,
		paint_scale_format(t),
		font_types.offset24_to_u32(paint_scale_paint_offset(t)),
		i16(paint_scale_scale_x(t)),
		i16(paint_scale_scale_y(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s scale_x=%s scale_y=%s",
		ind,
		rng(paint_scale_format_byte_range(t)),
		rng(paint_scale_paint_offset_byte_range(t)),
		rng(paint_scale_scale_x_byte_range(t)),
		rng(paint_scale_scale_y_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_scale_min_byte_range(t)),
		hex_text(paint_scale_min_table_bytes(t)),
		len(paint_scale_offset_data(t).bytes),
	)
	if p, err := paint_scale_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_scale_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_scale_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o))); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_scale :: proc(d: ^Golden_Dump, t: ^Paint_Var_Scale, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarScale format=%d paint_offset=%d scale_x=%d scale_y=%d var_index_base=%d",
		ind,
		paint_var_scale_format(t),
		font_types.offset24_to_u32(paint_var_scale_paint_offset(t)),
		i16(paint_var_scale_scale_x(t)),
		i16(paint_var_scale_scale_y(t)),
		paint_var_scale_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s scale_x=%s scale_y=%s var_index_base=%s",
		ind,
		rng(paint_var_scale_format_byte_range(t)),
		rng(paint_var_scale_paint_offset_byte_range(t)),
		rng(paint_var_scale_scale_x_byte_range(t)),
		rng(paint_var_scale_scale_y_byte_range(t)),
		rng(paint_var_scale_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_scale_min_byte_range(t)),
		hex_text(paint_var_scale_min_table_bytes(t)),
		len(paint_var_scale_offset_data(t).bytes),
	)
	if p, err := paint_var_scale_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_scale_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_scale_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_scale_around_center :: proc(d: ^Golden_Dump, t: ^Paint_Scale_Around_Center, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintScaleAroundCenter format=%d paint_offset=%d scale_x=%d scale_y=%d center_x=%d center_y=%d",
		ind,
		paint_scale_around_center_format(t),
		font_types.offset24_to_u32(paint_scale_around_center_paint_offset(t)),
		i16(paint_scale_around_center_scale_x(t)),
		i16(paint_scale_around_center_scale_y(t)),
		i16(paint_scale_around_center_center_x(t)),
		i16(paint_scale_around_center_center_y(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s scale_x=%s scale_y=%s center_x=%s center_y=%s",
		ind,
		rng(paint_scale_around_center_format_byte_range(t)),
		rng(paint_scale_around_center_paint_offset_byte_range(t)),
		rng(paint_scale_around_center_scale_x_byte_range(t)),
		rng(paint_scale_around_center_scale_y_byte_range(t)),
		rng(paint_scale_around_center_center_x_byte_range(t)),
		rng(paint_scale_around_center_center_y_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_scale_around_center_min_byte_range(t)),
		hex_text(paint_scale_around_center_min_table_bytes(t)),
		len(paint_scale_around_center_offset_data(t).bytes),
	)
	if p, err := paint_scale_around_center_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_scale_around_center_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_scale_around_center_resolve_offset(
			t,
			Paint,
			font_types.Offset24(font_types.uint24_make(o)),
		); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_scale_around_center :: proc(d: ^Golden_Dump, t: ^Paint_Var_Scale_Around_Center, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarScaleAroundCenter format=%d paint_offset=%d scale_x=%d scale_y=%d center_x=%d center_y=%d var_index_base=%d",
		ind,
		paint_var_scale_around_center_format(t),
		font_types.offset24_to_u32(paint_var_scale_around_center_paint_offset(t)),
		i16(paint_var_scale_around_center_scale_x(t)),
		i16(paint_var_scale_around_center_scale_y(t)),
		i16(paint_var_scale_around_center_center_x(t)),
		i16(paint_var_scale_around_center_center_y(t)),
		paint_var_scale_around_center_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s scale_x=%s scale_y=%s center_x=%s center_y=%s var_index_base=%s",
		ind,
		rng(paint_var_scale_around_center_format_byte_range(t)),
		rng(paint_var_scale_around_center_paint_offset_byte_range(t)),
		rng(paint_var_scale_around_center_scale_x_byte_range(t)),
		rng(paint_var_scale_around_center_scale_y_byte_range(t)),
		rng(paint_var_scale_around_center_center_x_byte_range(t)),
		rng(paint_var_scale_around_center_center_y_byte_range(t)),
		rng(paint_var_scale_around_center_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_scale_around_center_min_byte_range(t)),
		hex_text(paint_var_scale_around_center_min_table_bytes(t)),
		len(paint_var_scale_around_center_offset_data(t).bytes),
	)
	if p, err := paint_var_scale_around_center_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_scale_around_center_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_scale_around_center_resolve_offset(
			t,
			Paint,
			font_types.Offset24(font_types.uint24_make(o)),
		); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_scale_uniform :: proc(d: ^Golden_Dump, t: ^Paint_Scale_Uniform, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintScaleUniform format=%d paint_offset=%d scale=%d",
		ind,
		paint_scale_uniform_format(t),
		font_types.offset24_to_u32(paint_scale_uniform_paint_offset(t)),
		i16(paint_scale_uniform_scale(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s scale=%s",
		ind,
		rng(paint_scale_uniform_format_byte_range(t)),
		rng(paint_scale_uniform_paint_offset_byte_range(t)),
		rng(paint_scale_uniform_scale_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_scale_uniform_min_byte_range(t)),
		hex_text(paint_scale_uniform_min_table_bytes(t)),
		len(paint_scale_uniform_offset_data(t).bytes),
	)
	if p, err := paint_scale_uniform_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_scale_uniform_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_scale_uniform_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_scale_uniform :: proc(d: ^Golden_Dump, t: ^Paint_Var_Scale_Uniform, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarScaleUniform format=%d paint_offset=%d scale=%d var_index_base=%d",
		ind,
		paint_var_scale_uniform_format(t),
		font_types.offset24_to_u32(paint_var_scale_uniform_paint_offset(t)),
		i16(paint_var_scale_uniform_scale(t)),
		paint_var_scale_uniform_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s scale=%s var_index_base=%s",
		ind,
		rng(paint_var_scale_uniform_format_byte_range(t)),
		rng(paint_var_scale_uniform_paint_offset_byte_range(t)),
		rng(paint_var_scale_uniform_scale_byte_range(t)),
		rng(paint_var_scale_uniform_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_scale_uniform_min_byte_range(t)),
		hex_text(paint_var_scale_uniform_min_table_bytes(t)),
		len(paint_var_scale_uniform_offset_data(t).bytes),
	)
	if p, err := paint_var_scale_uniform_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_scale_uniform_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_scale_uniform_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_scale_uniform_around_center :: proc(d: ^Golden_Dump, t: ^Paint_Scale_Uniform_Around_Center, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintScaleUniformAroundCenter format=%d paint_offset=%d scale=%d center_x=%d center_y=%d",
		ind,
		paint_scale_uniform_around_center_format(t),
		font_types.offset24_to_u32(paint_scale_uniform_around_center_paint_offset(t)),
		i16(paint_scale_uniform_around_center_scale(t)),
		i16(paint_scale_uniform_around_center_center_x(t)),
		i16(paint_scale_uniform_around_center_center_y(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s scale=%s center_x=%s center_y=%s",
		ind,
		rng(paint_scale_uniform_around_center_format_byte_range(t)),
		rng(paint_scale_uniform_around_center_paint_offset_byte_range(t)),
		rng(paint_scale_uniform_around_center_scale_byte_range(t)),
		rng(paint_scale_uniform_around_center_center_x_byte_range(t)),
		rng(paint_scale_uniform_around_center_center_y_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_scale_uniform_around_center_min_byte_range(t)),
		hex_text(paint_scale_uniform_around_center_min_table_bytes(t)),
		len(paint_scale_uniform_around_center_offset_data(t).bytes),
	)
	if p, err := paint_scale_uniform_around_center_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_scale_uniform_around_center_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_scale_uniform_around_center_resolve_offset(
			t,
			Paint,
			font_types.Offset24(font_types.uint24_make(o)),
		); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_scale_uniform_around_center :: proc(
	d: ^Golden_Dump,
	t: ^Paint_Var_Scale_Uniform_Around_Center,
	depth: int,
) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarScaleUniformAroundCenter format=%d paint_offset=%d scale=%d center_x=%d center_y=%d var_index_base=%d",
		ind,
		paint_var_scale_uniform_around_center_format(t),
		font_types.offset24_to_u32(paint_var_scale_uniform_around_center_paint_offset(t)),
		i16(paint_var_scale_uniform_around_center_scale(t)),
		i16(paint_var_scale_uniform_around_center_center_x(t)),
		i16(paint_var_scale_uniform_around_center_center_y(t)),
		paint_var_scale_uniform_around_center_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s scale=%s center_x=%s center_y=%s var_index_base=%s",
		ind,
		rng(paint_var_scale_uniform_around_center_format_byte_range(t)),
		rng(paint_var_scale_uniform_around_center_paint_offset_byte_range(t)),
		rng(paint_var_scale_uniform_around_center_scale_byte_range(t)),
		rng(paint_var_scale_uniform_around_center_center_x_byte_range(t)),
		rng(paint_var_scale_uniform_around_center_center_y_byte_range(t)),
		rng(paint_var_scale_uniform_around_center_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_scale_uniform_around_center_min_byte_range(t)),
		hex_text(paint_var_scale_uniform_around_center_min_table_bytes(t)),
		len(paint_var_scale_uniform_around_center_offset_data(t).bytes),
	)
	if p, err := paint_var_scale_uniform_around_center_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_scale_uniform_around_center_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_scale_uniform_around_center_resolve_offset(
			t,
			Paint,
			font_types.Offset24(font_types.uint24_make(o)),
		); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_rotate :: proc(d: ^Golden_Dump, t: ^Paint_Rotate, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintRotate format=%d paint_offset=%d angle=%d",
		ind,
		paint_rotate_format(t),
		font_types.offset24_to_u32(paint_rotate_paint_offset(t)),
		i16(paint_rotate_angle(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s angle=%s",
		ind,
		rng(paint_rotate_format_byte_range(t)),
		rng(paint_rotate_paint_offset_byte_range(t)),
		rng(paint_rotate_angle_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_rotate_min_byte_range(t)),
		hex_text(paint_rotate_min_table_bytes(t)),
		len(paint_rotate_offset_data(t).bytes),
	)
	if p, err := paint_rotate_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_rotate_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_rotate_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_rotate :: proc(d: ^Golden_Dump, t: ^Paint_Var_Rotate, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarRotate format=%d paint_offset=%d angle=%d var_index_base=%d",
		ind,
		paint_var_rotate_format(t),
		font_types.offset24_to_u32(paint_var_rotate_paint_offset(t)),
		i16(paint_var_rotate_angle(t)),
		paint_var_rotate_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s angle=%s var_index_base=%s",
		ind,
		rng(paint_var_rotate_format_byte_range(t)),
		rng(paint_var_rotate_paint_offset_byte_range(t)),
		rng(paint_var_rotate_angle_byte_range(t)),
		rng(paint_var_rotate_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_rotate_min_byte_range(t)),
		hex_text(paint_var_rotate_min_table_bytes(t)),
		len(paint_var_rotate_offset_data(t).bytes),
	)
	if p, err := paint_var_rotate_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_rotate_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_rotate_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_rotate_around_center :: proc(d: ^Golden_Dump, t: ^Paint_Rotate_Around_Center, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintRotateAroundCenter format=%d paint_offset=%d angle=%d center_x=%d center_y=%d",
		ind,
		paint_rotate_around_center_format(t),
		font_types.offset24_to_u32(paint_rotate_around_center_paint_offset(t)),
		i16(paint_rotate_around_center_angle(t)),
		i16(paint_rotate_around_center_center_x(t)),
		i16(paint_rotate_around_center_center_y(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s angle=%s center_x=%s center_y=%s",
		ind,
		rng(paint_rotate_around_center_format_byte_range(t)),
		rng(paint_rotate_around_center_paint_offset_byte_range(t)),
		rng(paint_rotate_around_center_angle_byte_range(t)),
		rng(paint_rotate_around_center_center_x_byte_range(t)),
		rng(paint_rotate_around_center_center_y_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_rotate_around_center_min_byte_range(t)),
		hex_text(paint_rotate_around_center_min_table_bytes(t)),
		len(paint_rotate_around_center_offset_data(t).bytes),
	)
	if p, err := paint_rotate_around_center_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_rotate_around_center_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_rotate_around_center_resolve_offset(
			t,
			Paint,
			font_types.Offset24(font_types.uint24_make(o)),
		); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_rotate_around_center :: proc(d: ^Golden_Dump, t: ^Paint_Var_Rotate_Around_Center, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarRotateAroundCenter format=%d paint_offset=%d angle=%d center_x=%d center_y=%d var_index_base=%d",
		ind,
		paint_var_rotate_around_center_format(t),
		font_types.offset24_to_u32(paint_var_rotate_around_center_paint_offset(t)),
		i16(paint_var_rotate_around_center_angle(t)),
		i16(paint_var_rotate_around_center_center_x(t)),
		i16(paint_var_rotate_around_center_center_y(t)),
		paint_var_rotate_around_center_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s angle=%s center_x=%s center_y=%s var_index_base=%s",
		ind,
		rng(paint_var_rotate_around_center_format_byte_range(t)),
		rng(paint_var_rotate_around_center_paint_offset_byte_range(t)),
		rng(paint_var_rotate_around_center_angle_byte_range(t)),
		rng(paint_var_rotate_around_center_center_x_byte_range(t)),
		rng(paint_var_rotate_around_center_center_y_byte_range(t)),
		rng(paint_var_rotate_around_center_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_rotate_around_center_min_byte_range(t)),
		hex_text(paint_var_rotate_around_center_min_table_bytes(t)),
		len(paint_var_rotate_around_center_offset_data(t).bytes),
	)
	if p, err := paint_var_rotate_around_center_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_rotate_around_center_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_rotate_around_center_resolve_offset(
			t,
			Paint,
			font_types.Offset24(font_types.uint24_make(o)),
		); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_skew :: proc(d: ^Golden_Dump, t: ^Paint_Skew, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintSkew format=%d paint_offset=%d x_skew_angle=%d y_skew_angle=%d",
		ind,
		paint_skew_format(t),
		font_types.offset24_to_u32(paint_skew_paint_offset(t)),
		i16(paint_skew_x_skew_angle(t)),
		i16(paint_skew_y_skew_angle(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s x_skew_angle=%s y_skew_angle=%s",
		ind,
		rng(paint_skew_format_byte_range(t)),
		rng(paint_skew_paint_offset_byte_range(t)),
		rng(paint_skew_x_skew_angle_byte_range(t)),
		rng(paint_skew_y_skew_angle_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_skew_min_byte_range(t)),
		hex_text(paint_skew_min_table_bytes(t)),
		len(paint_skew_offset_data(t).bytes),
	)
	if p, err := paint_skew_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_skew_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_skew_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o))); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_skew :: proc(d: ^Golden_Dump, t: ^Paint_Var_Skew, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarSkew format=%d paint_offset=%d x_skew_angle=%d y_skew_angle=%d var_index_base=%d",
		ind,
		paint_var_skew_format(t),
		font_types.offset24_to_u32(paint_var_skew_paint_offset(t)),
		i16(paint_var_skew_x_skew_angle(t)),
		i16(paint_var_skew_y_skew_angle(t)),
		paint_var_skew_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s x_skew_angle=%s y_skew_angle=%s var_index_base=%s",
		ind,
		rng(paint_var_skew_format_byte_range(t)),
		rng(paint_var_skew_paint_offset_byte_range(t)),
		rng(paint_var_skew_x_skew_angle_byte_range(t)),
		rng(paint_var_skew_y_skew_angle_byte_range(t)),
		rng(paint_var_skew_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_skew_min_byte_range(t)),
		hex_text(paint_var_skew_min_table_bytes(t)),
		len(paint_var_skew_offset_data(t).bytes),
	)
	if p, err := paint_var_skew_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_skew_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_skew_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_skew_around_center :: proc(d: ^Golden_Dump, t: ^Paint_Skew_Around_Center, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintSkewAroundCenter format=%d paint_offset=%d x_skew_angle=%d y_skew_angle=%d center_x=%d center_y=%d",
		ind,
		paint_skew_around_center_format(t),
		font_types.offset24_to_u32(paint_skew_around_center_paint_offset(t)),
		i16(paint_skew_around_center_x_skew_angle(t)),
		i16(paint_skew_around_center_y_skew_angle(t)),
		i16(paint_skew_around_center_center_x(t)),
		i16(paint_skew_around_center_center_y(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s x_skew_angle=%s y_skew_angle=%s center_x=%s center_y=%s",
		ind,
		rng(paint_skew_around_center_format_byte_range(t)),
		rng(paint_skew_around_center_paint_offset_byte_range(t)),
		rng(paint_skew_around_center_x_skew_angle_byte_range(t)),
		rng(paint_skew_around_center_y_skew_angle_byte_range(t)),
		rng(paint_skew_around_center_center_x_byte_range(t)),
		rng(paint_skew_around_center_center_y_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_skew_around_center_min_byte_range(t)),
		hex_text(paint_skew_around_center_min_table_bytes(t)),
		len(paint_skew_around_center_offset_data(t).bytes),
	)
	if p, err := paint_skew_around_center_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_skew_around_center_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_skew_around_center_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_var_skew_around_center :: proc(d: ^Golden_Dump, t: ^Paint_Var_Skew_Around_Center, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintVarSkewAroundCenter format=%d paint_offset=%d x_skew_angle=%d y_skew_angle=%d center_x=%d center_y=%d var_index_base=%d",
		ind,
		paint_var_skew_around_center_format(t),
		font_types.offset24_to_u32(paint_var_skew_around_center_paint_offset(t)),
		i16(paint_var_skew_around_center_x_skew_angle(t)),
		i16(paint_var_skew_around_center_y_skew_angle(t)),
		i16(paint_var_skew_around_center_center_x(t)),
		i16(paint_var_skew_around_center_center_y(t)),
		paint_var_skew_around_center_var_index_base(t),
	)
	golden_line(
		d,
		"%s  ranges format=%s paint_offset=%s x_skew_angle=%s y_skew_angle=%s center_x=%s center_y=%s var_index_base=%s",
		ind,
		rng(paint_var_skew_around_center_format_byte_range(t)),
		rng(paint_var_skew_around_center_paint_offset_byte_range(t)),
		rng(paint_var_skew_around_center_x_skew_angle_byte_range(t)),
		rng(paint_var_skew_around_center_y_skew_angle_byte_range(t)),
		rng(paint_var_skew_around_center_center_x_byte_range(t)),
		rng(paint_var_skew_around_center_center_y_byte_range(t)),
		rng(paint_var_skew_around_center_var_index_base_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_var_skew_around_center_min_byte_range(t)),
		hex_text(paint_var_skew_around_center_min_table_bytes(t)),
		len(paint_var_skew_around_center_offset_data(t).bytes),
	)
	if p, err := paint_var_skew_around_center_paint(t); err == nil {
		golden_line(d, "%s  paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_var_skew_around_center_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_var_skew_around_center_resolve_offset(
			t,
			Paint,
			font_types.Offset24(font_types.uint24_make(o)),
		); err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

dump_paint_composite :: proc(d: ^Golden_Dump, t: ^Paint_Composite, depth: int) {
	ind := indent(depth)
	golden_line(
		d,
		"%sPaintComposite format=%d source_paint_offset=%d composite_mode=%s backdrop_paint_offset=%d",
		ind,
		paint_composite_format(t),
		font_types.offset24_to_u32(paint_composite_source_paint_offset(t)),
		composite_mode_debug_names[paint_composite_composite_mode(t)],
		font_types.offset24_to_u32(paint_composite_backdrop_paint_offset(t)),
	)
	golden_line(
		d,
		"%s  ranges format=%s source_paint_offset=%s composite_mode=%s backdrop_paint_offset=%s",
		ind,
		rng(paint_composite_format_byte_range(t)),
		rng(paint_composite_source_paint_offset_byte_range(t)),
		rng(paint_composite_composite_mode_byte_range(t)),
		rng(paint_composite_backdrop_paint_offset_byte_range(t)),
	)
	golden_line(
		d,
		"%s  min=%s min_bytes=%s data_len=%d",
		ind,
		rng(paint_composite_min_byte_range(t)),
		hex_text(paint_composite_min_table_bytes(t)),
		len(paint_composite_offset_data(t).bytes),
	)
	if p, err := paint_composite_source_paint(t); err == nil {
		golden_line(d, "%s  source_paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  source_paint: %s", ind, err_text(err))
	}
	if p, err := paint_composite_backdrop_paint(t); err == nil {
		golden_line(d, "%s  backdrop_paint: %s", ind, paint_summary(&p))
	} else {
		golden_line(d, "%s  backdrop_paint: %s", ind, err_text(err))
	}
	n := u32(min(len(paint_composite_offset_data(t).bytes), 0xff_ffff))
	for o in ([3]u32{0, 1, n}) {
		if p, err := paint_composite_resolve_offset(t, Paint, font_types.Offset24(font_types.uint24_make(o)));
		   err == nil {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, paint_summary(&p))
		} else {
			golden_line(d, "%s  resolve_offset %d: %s", ind, o, err_text(err))
		}
	}
}

// Reads `bytes` as the table named `name` and dumps it.
dump_case :: proc(t: ^testing.T, d: ^Golden_Dump, name: string, bytes_: []u8) {
	data := Font_Data{bytes_}
	switch name {
	case "PaintGlyph":
		if v, err := font_read_read(Paint_Glyph, data); err == nil {
			dump_paint_glyph(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintGlyph2":
		if v, err := font_read_read(Paint_Glyph2, data); err == nil {
			dump_paint_glyph2(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintColrGlyph":
		if v, err := font_read_read(Paint_Colr_Glyph, data); err == nil {
			dump_paint_colr_glyph(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintTransform":
		if v, err := font_read_read(Paint_Transform, data); err == nil {
			dump_paint_transform(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarTransform":
		if v, err := font_read_read(Paint_Var_Transform, data); err == nil {
			dump_paint_var_transform(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "Affine2x3":
		if v, err := font_read_read(Affine2x3, data); err == nil {
			dump_affine2x3(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "VarAffine2x3":
		if v, err := font_read_read(Var_Affine2x3, data); err == nil {
			dump_var_affine2x3(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintTranslate":
		if v, err := font_read_read(Paint_Translate, data); err == nil {
			dump_paint_translate(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarTranslate":
		if v, err := font_read_read(Paint_Var_Translate, data); err == nil {
			dump_paint_var_translate(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintScale":
		if v, err := font_read_read(Paint_Scale, data); err == nil {
			dump_paint_scale(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarScale":
		if v, err := font_read_read(Paint_Var_Scale, data); err == nil {
			dump_paint_var_scale(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintScaleAroundCenter":
		if v, err := font_read_read(Paint_Scale_Around_Center, data); err == nil {
			dump_paint_scale_around_center(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarScaleAroundCenter":
		if v, err := font_read_read(Paint_Var_Scale_Around_Center, data); err == nil {
			dump_paint_var_scale_around_center(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintScaleUniform":
		if v, err := font_read_read(Paint_Scale_Uniform, data); err == nil {
			dump_paint_scale_uniform(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarScaleUniform":
		if v, err := font_read_read(Paint_Var_Scale_Uniform, data); err == nil {
			dump_paint_var_scale_uniform(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintScaleUniformAroundCenter":
		if v, err := font_read_read(Paint_Scale_Uniform_Around_Center, data); err == nil {
			dump_paint_scale_uniform_around_center(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarScaleUniformAroundCenter":
		if v, err := font_read_read(Paint_Var_Scale_Uniform_Around_Center, data); err == nil {
			dump_paint_var_scale_uniform_around_center(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintRotate":
		if v, err := font_read_read(Paint_Rotate, data); err == nil {
			dump_paint_rotate(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarRotate":
		if v, err := font_read_read(Paint_Var_Rotate, data); err == nil {
			dump_paint_var_rotate(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintRotateAroundCenter":
		if v, err := font_read_read(Paint_Rotate_Around_Center, data); err == nil {
			dump_paint_rotate_around_center(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarRotateAroundCenter":
		if v, err := font_read_read(Paint_Var_Rotate_Around_Center, data); err == nil {
			dump_paint_var_rotate_around_center(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintSkew":
		if v, err := font_read_read(Paint_Skew, data); err == nil {
			dump_paint_skew(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarSkew":
		if v, err := font_read_read(Paint_Var_Skew, data); err == nil {
			dump_paint_var_skew(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintSkewAroundCenter":
		if v, err := font_read_read(Paint_Skew_Around_Center, data); err == nil {
			dump_paint_skew_around_center(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintVarSkewAroundCenter":
		if v, err := font_read_read(Paint_Var_Skew_Around_Center, data); err == nil {
			dump_paint_var_skew_around_center(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case "PaintComposite":
		if v, err := font_read_read(Paint_Composite, data); err == nil {
			dump_paint_composite(d, &v, 1)
		} else {
			golden_line(d, "  %s", err_text(err))
		}
	case:
		testing.expectf(t, false, "unknown table %s", name)
	}
}

// Dumps a paint of generated_colr_2.odin; false for the other paints.
dump_paint_detail :: proc(d: ^Golden_Dump, p: ^Paint, depth: int) -> bool {
	switch &v in p {
	case Paint_Colr_Layers:
		return false
	case Paint_Solid:
		return false
	case Paint_Var_Solid:
		return false
	case Paint_Linear_Gradient:
		return false
	case Paint_Var_Linear_Gradient:
		return false
	case Paint_Radial_Gradient:
		return false
	case Paint_Var_Radial_Gradient:
		return false
	case Paint_Sweep_Gradient:
		return false
	case Paint_Var_Sweep_Gradient:
		return false
	case Paint_Glyph:
		dump_paint_glyph(d, &v, depth)
		return true
	case Paint_Glyph2:
		dump_paint_glyph2(d, &v, depth)
		return true
	case Paint_Colr_Glyph:
		dump_paint_colr_glyph(d, &v, depth)
		return true
	case Paint_Transform:
		dump_paint_transform(d, &v, depth)
		return true
	case Paint_Var_Transform:
		dump_paint_var_transform(d, &v, depth)
		return true
	case Paint_Translate:
		dump_paint_translate(d, &v, depth)
		return true
	case Paint_Var_Translate:
		dump_paint_var_translate(d, &v, depth)
		return true
	case Paint_Scale:
		dump_paint_scale(d, &v, depth)
		return true
	case Paint_Var_Scale:
		dump_paint_var_scale(d, &v, depth)
		return true
	case Paint_Scale_Around_Center:
		dump_paint_scale_around_center(d, &v, depth)
		return true
	case Paint_Var_Scale_Around_Center:
		dump_paint_var_scale_around_center(d, &v, depth)
		return true
	case Paint_Scale_Uniform:
		dump_paint_scale_uniform(d, &v, depth)
		return true
	case Paint_Var_Scale_Uniform:
		dump_paint_var_scale_uniform(d, &v, depth)
		return true
	case Paint_Scale_Uniform_Around_Center:
		dump_paint_scale_uniform_around_center(d, &v, depth)
		return true
	case Paint_Var_Scale_Uniform_Around_Center:
		dump_paint_var_scale_uniform_around_center(d, &v, depth)
		return true
	case Paint_Rotate:
		dump_paint_rotate(d, &v, depth)
		return true
	case Paint_Var_Rotate:
		dump_paint_var_rotate(d, &v, depth)
		return true
	case Paint_Rotate_Around_Center:
		dump_paint_rotate_around_center(d, &v, depth)
		return true
	case Paint_Var_Rotate_Around_Center:
		dump_paint_var_rotate_around_center(d, &v, depth)
		return true
	case Paint_Skew:
		dump_paint_skew(d, &v, depth)
		return true
	case Paint_Var_Skew:
		dump_paint_var_skew(d, &v, depth)
		return true
	case Paint_Skew_Around_Center:
		dump_paint_skew_around_center(d, &v, depth)
		return true
	case Paint_Var_Skew_Around_Center:
		dump_paint_var_skew_around_center(d, &v, depth)
		return true
	case Paint_Composite:
		dump_paint_composite(d, &v, depth)
		return true
	}
	return false
}

// A child of a paint: the paint, or the error resolving it.
Child :: struct {
	paint: Paint,
	err:   Read_Error,
}

// The children that a paint points at, in temp memory.
children :: proc(p: ^Paint) -> []Child {
	out := make([dynamic]Child, context.temp_allocator)
	switch &v in p {
	case Paint_Colr_Layers:
	case Paint_Solid:
	case Paint_Var_Solid:
	case Paint_Linear_Gradient:
	case Paint_Var_Linear_Gradient:
	case Paint_Radial_Gradient:
	case Paint_Var_Radial_Gradient:
	case Paint_Sweep_Gradient:
	case Paint_Var_Sweep_Gradient:
	case Paint_Glyph:
		{
			c, err := paint_glyph_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Glyph2:
		{
			c, err := paint_glyph2_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Colr_Glyph:
	case Paint_Transform:
		{
			c, err := paint_transform_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Transform:
		{
			c, err := paint_var_transform_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Translate:
		{
			c, err := paint_translate_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Translate:
		{
			c, err := paint_var_translate_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Scale:
		{
			c, err := paint_scale_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Scale:
		{
			c, err := paint_var_scale_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Scale_Around_Center:
		{
			c, err := paint_scale_around_center_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Scale_Around_Center:
		{
			c, err := paint_var_scale_around_center_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Scale_Uniform:
		{
			c, err := paint_scale_uniform_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Scale_Uniform:
		{
			c, err := paint_var_scale_uniform_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Scale_Uniform_Around_Center:
		{
			c, err := paint_scale_uniform_around_center_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Scale_Uniform_Around_Center:
		{
			c, err := paint_var_scale_uniform_around_center_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Rotate:
		{
			c, err := paint_rotate_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Rotate:
		{
			c, err := paint_var_rotate_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Rotate_Around_Center:
		{
			c, err := paint_rotate_around_center_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Rotate_Around_Center:
		{
			c, err := paint_var_rotate_around_center_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Skew:
		{
			c, err := paint_skew_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Skew:
		{
			c, err := paint_var_skew_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Skew_Around_Center:
		{
			c, err := paint_skew_around_center_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Var_Skew_Around_Center:
		{
			c, err := paint_var_skew_around_center_paint(&v)
			append(&out, Child{c, err})
		}
	case Paint_Composite:
		{
			c, err := paint_composite_source_paint(&v)
			append(&out, Child{c, err})
		}
		{
			c, err := paint_composite_backdrop_paint(&v)
			append(&out, Child{c, err})
		}
	}
	return out[:]
}
