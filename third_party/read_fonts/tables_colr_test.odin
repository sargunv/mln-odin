#+test
#+private file
package mln_third_party_read_fonts

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Big-endian values appended to a byte buffer.
be_u8 :: proc(b: ^[dynamic]u8, v: u8) {
	append(b, v)
}

be_u24 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 16), u8(v >> 8), u8(v))
}

// A PaintGlyph2 (format 33) of glyph 0x012345 whose paint, at offset 7, is a
// PaintSolid of palette index 7 and alpha 1.0.
@(rodata)
paint_glyph2 := [?]u8{33, 0, 0, 7, 0x01, 0x23, 0x45, 2, 0, 7, 0x40, 0}

@(test)
port__tables__colr__tests__paint_glyph2_reads_full_glyph_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	for gid in ([?]u32{0, 0xffff, 0x10000, 0x123456, 0xffffff}) {
		data: [dynamic]u8
		defer delete(data)
		be_u8(&data, 33)
		be_u24(&data, font_types.offset24_to_u32(font_types.Offset24(font_types.uint24_make(7))))
		be_u24(&data, font_types.glyph_id24_to_u32(font_types.glyph_id24_make(gid)))
		append(&data, 2, 0, 7, 0x40, 0)
		read, err := font_read_read(Paint, Font_Data{data[:]})
		if !testing.expect_value(t, err, nil) {
			continue
		}
		paint, is_glyph2 := read.(Paint_Glyph2)
		if !testing.expect(t, is_glyph2, "expected PaintGlyph2") {
			continue
		}
		testing.expect_value(t, font_types.glyph_id24_to_u32(paint_glyph2_glyph_id(&paint)), gid)
		testing.expect_value(t, font_types.offset24_to_u32(paint_glyph2_paint_offset(&paint)), 7)
		child, child_err := paint_glyph2_paint(&paint)
		if !testing.expect_value(t, child_err, nil) {
			continue
		}
		solid, is_solid := child.(Paint_Solid)
		if !testing.expect(t, is_solid, "expected PaintSolid") {
			continue
		}
		testing.expect_value(t, paint_solid_palette_index(&solid), 7)
		testing.expect_value(t, paint_solid_alpha(&solid), font_types.F2_DOT14_ONE)
	}
}

@(test)
port__tables__colr__tests__paint_glyph2_rejects_truncated_header_and_child :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := paint_glyph2[:]
	for len_ in 0 ..< 7 {
		_, err := font_read_read(Paint, Font_Data{data[:len_]})
		testing.expect(t, err != nil)
	}
	for len_ in 7 ..< len(data) {
		read, err := font_read_read(Paint, Font_Data{data[:len_]})
		if !testing.expect_value(t, err, nil) {
			continue
		}
		paint, is_glyph2 := read.(Paint_Glyph2)
		if !testing.expect(t, is_glyph2, "expected PaintGlyph2") {
			continue
		}
		_, child_err := paint_glyph2_paint(&paint)
		testing.expect(t, child_err != nil)
	}
}

// ---- the golden dump ----

// The COLR test fonts, read from `testdata/colr-01/`.
EXTRA_FONTS :: [?]string{"colr_1.ttf", "colr_1_variable.ttf"}

// Paint tree depth past which a dump stops descending.
MAX_DEPTH :: 12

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

opt_off :: proc(offset: font_types.Nullable(font_types.Offset32), ok: bool) -> string {
	if ok {
		return fmt.tprintf("%d", u32(offset.offset))
	}
	return "none"
}

indent :: proc(depth: int) -> string {
	return strings.repeat("  ", depth, context.temp_allocator)
}

// The lengths a COLR table is truncated to: every length up to 64, then a
// spread up to the whole table.
cuts :: proc(len_: int) -> []int {
	v := make([dynamic]int, context.temp_allocator)
	for i in 0 ..< min(len_, 64) {
		append(&v, i)
	}
	n := 64
	for n < len_ {
		append(&v, n)
		n += 1 + n / 3
	}
	append(&v, len_)
	return v[:]
}

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	font, font_err := font_ref_from_index(data, 0)
	if font_err != nil {
		golden_line(d, "font %s", err_text(font_err))
		return
	}
	colr, err := table_provider_expect_table(&font, Colr)
	if err != nil {
		golden_line(d, "colr %s", err_text(err))
		return
	}
	dump_colr(d, &colr)
}

dump_colr_bytes :: proc(d: ^Golden_Dump, bytes_: []u8) {
	colr, err := font_read_read(Colr, Font_Data{bytes_})
	if err != nil {
		golden_line(d, "colr %s", err_text(err))
		return
	}
	dump_colr(d, &colr)
}

// `<n>`, `none` or `(err ..)`, as the oracle's `status`.
status :: proc(n: int, err: Read_Error, ok: bool) -> string {
	if !ok {
		return "none"
	}
	if err != nil {
		return fmt.tprintf("(%s)", err_text(err))
	}
	return fmt.tprintf("%d", n)
}

// One line of what a truncated COLR table still reads: each list's status,
// and the first and last v1 base glyph, layer and clip box.
summarize_colr_bytes :: proc(d: ^Golden_Dump, cut: int, bytes_: []u8) {
	colr, colr_err := font_read_read(Colr, Font_Data{bytes_})
	if colr_err != nil {
		golden_line(d, "cut %d %s", cut, err_text(colr_err))
		return
	}
	gids := make([dynamic]u32, context.temp_allocator)
	if list, err, ok := colr_base_glyph_list(&colr); ok && err == nil {
		for r in base_glyph_list_base_glyph_paint_records(&list) {
			append(&gids, u32(base_glyph_paint_glyph_id(r)))
		}
	}
	tail := strings.builder_make(context.temp_allocator)
	if len(gids) > 0 {
		for g in ([2]u32{gids[0], gids[len(gids) - 1]}) {
			if p, _, ok := colr_v1_base_glyph(&colr, font_types.Glyph_Id(g)); ok {
				fmt.sbprintf(&tail, " v1_base_glyph %d=%s", g, paint_name(p))
			} else {
				fmt.sbprintf(&tail, " v1_base_glyph %d=none", g)
			}
		}
	}
	num_layers := 0
	if list, err, ok := colr_layer_list(&colr); ok && err == nil {
		num_layers = int(layer_list_num_layers(&list))
	}
	if num_layers > 0 {
		for i in ([2]int{0, num_layers - 1}) {
			if p, _, ok := colr_v1_layer(&colr, i); ok {
				fmt.sbprintf(&tail, " v1_layer %d=%s", i, paint_name(p))
			} else {
				fmt.sbprintf(&tail, " v1_layer %d=none", i)
			}
		}
	}
	clip_gids := make([dynamic]u32, context.temp_allocator)
	if list, err, ok := colr_clip_list(&colr); ok && err == nil {
		for c in clip_list_clips(&list) {
			append(&clip_gids, u32(clip_start_glyph_id(c)))
		}
	}
	if len(clip_gids) > 0 {
		for g in ([2]u32{clip_gids[0], clip_gids[len(clip_gids) - 1]}) {
			if b, ok := colr_v1_clip_box(&colr, font_types.Glyph_Id(g)); ok {
				fmt.sbprintf(&tail, " v1_clip_box %d=%d", g, clip_box_format(&b))
			} else {
				fmt.sbprintf(&tail, " v1_clip_box %d=none", g)
			}
		}
	}
	base_glyph_records, bgr_err, bgr_some := colr_base_glyph_records(&colr)
	layer_records, lr_err, lr_some := colr_layer_records(&colr)
	base_glyph_list, bgl_err, bgl_some := colr_base_glyph_list(&colr)
	bgl_n := len(base_glyph_list_base_glyph_paint_records(&base_glyph_list)) if bgl_some && bgl_err == nil else 0
	layer_list, ll_err, ll_some := colr_layer_list(&colr)
	ll_n := len(layer_list_paint_offsets(&layer_list)) if ll_some && ll_err == nil else 0
	clip_list, cl_err, cl_some := colr_clip_list(&colr)
	cl_n := len(clip_list_clips(&clip_list)) if cl_some && cl_err == nil else 0
	var_index_map, vim_err, vim_some := colr_var_index_map(&colr)
	vim_n := int(delta_set_index_map_format(&var_index_map)) if vim_some && vim_err == nil else 0
	store, ivs_err, ivs_some := colr_item_variation_store(&colr)
	ivs_n := int(item_variation_store_item_variation_data_count(&store)) if ivs_some && ivs_err == nil else 0
	golden_line(
		d,
		"cut %d version=%d base_glyph_records=%s layer_records=%s base_glyph_list=%s layer_list=%s clip_list=%s var_index_map=%s item_variation_store=%s min_bytes=%d%s",
		cut,
		colr_version(&colr),
		status(len(base_glyph_records), bgr_err, bgr_some),
		status(len(layer_records), lr_err, lr_some),
		status(bgl_n, bgl_err, bgl_some),
		status(ll_n, ll_err, ll_some),
		status(cl_n, cl_err, cl_some),
		status(vim_n, vim_err, vim_some),
		status(ivs_n, ivs_err, ivs_some),
		len(colr_min_table_bytes(&colr)),
		strings.to_string(tail),
	)
}

dump_colr :: proc(d: ^Golden_Dump, colr: ^Colr) {
	base := int(uintptr(raw_data(colr_offset_data(colr).bytes)))
	golden_line(
		d,
		"colr version=%d num_base_glyph_records=%d base_glyph_records_offset=%d layer_records_offset=%d num_layer_records=%d",
		colr_version(colr),
		colr_num_base_glyph_records(colr),
		u32(colr_base_glyph_records_offset(colr).offset),
		u32(colr_layer_records_offset(colr).offset),
		colr_num_layer_records(colr),
	)
	golden_line(
		d,
		"colr base_glyph_list_offset=%s layer_list_offset=%s clip_list_offset=%s var_index_map_offset=%s item_variation_store_offset=%s",
		opt_off(colr_base_glyph_list_offset(colr)),
		opt_off(colr_layer_list_offset(colr)),
		opt_off(colr_clip_list_offset(colr)),
		opt_off(colr_var_index_map_offset(colr)),
		opt_off(colr_item_variation_store_offset(colr)),
	)
	golden_line(
		d,
		"colr ranges %s %s %s %s %s %s %s %s %s %s min=%s min_bytes=%d",
		rng(colr_version_byte_range(colr)),
		rng(colr_num_base_glyph_records_byte_range(colr)),
		rng(colr_base_glyph_records_offset_byte_range(colr)),
		rng(colr_layer_records_offset_byte_range(colr)),
		rng(colr_num_layer_records_byte_range(colr)),
		rng(colr_base_glyph_list_offset_byte_range(colr)),
		rng(colr_layer_list_offset_byte_range(colr)),
		rng(colr_clip_list_offset_byte_range(colr)),
		rng(colr_var_index_map_offset_byte_range(colr)),
		rng(colr_item_variation_store_offset_byte_range(colr)),
		rng(colr_min_byte_range(colr)),
		len(colr_min_table_bytes(colr)),
	)
	// COLRv0.
	v0_gids := make([dynamic]u32, context.temp_allocator)
	append(&v0_gids, 0, 0xffff, 0x10000)
	if records, err, ok := colr_base_glyph_records(colr); !ok {
		golden_line(d, "base_glyph_records none")
	} else if err != nil {
		golden_line(d, "base_glyph_records %s", err_text(err))
	} else {
		golden_line(d, "base_glyph_records %d", len(records))
		for r, i in records {
			golden_line(
				d,
				"  base_glyph %d gid=%d first_layer_index=%d num_layers=%d",
				i,
				u32(base_glyph_glyph_id(r)),
				base_glyph_first_layer_index(r),
				base_glyph_num_layers(r),
			)
			g := u32(base_glyph_glyph_id(r))
			append(&v0_gids, g - 1, g, g + 1)
		}
	}
	if records, err, ok := colr_layer_records(colr); !ok {
		golden_line(d, "layer_records none")
	} else if err != nil {
		golden_line(d, "layer_records %s", err_text(err))
	} else {
		golden_line(d, "layer_records %d", len(records))
		for r, i in records {
			golden_line(d, "  layer %d gid=%d palette_index=%d", i, u32(layer_glyph_id(r)), layer_palette_index(r))
		}
	}
	for g in v0_gids {
		if r, ok := colr_v0_base_glyph(colr, font_types.Glyph_Id(g)); ok {
			golden_line(d, "v0_base_glyph %d %s", g, rng(r))
		} else {
			golden_line(d, "v0_base_glyph %d none", g)
		}
	}
	for i in 0 ..< int(colr_num_layer_records(colr)) + 2 {
		if g, p, ok := colr_v0_layer(colr, i); ok {
			golden_line(d, "v0_layer %d gid=%d palette_index=%d", i, u32(g), p)
		} else {
			golden_line(d, "v0_layer %d none", i)
		}
	}
	// COLRv1.
	v1_gids := make([dynamic]u32, context.temp_allocator)
	append(&v1_gids, 0, 0xffff, 0x10000)
	if list, err, ok := colr_base_glyph_list(colr); !ok {
		golden_line(d, "base_glyph_list none")
	} else if err != nil {
		golden_line(d, "base_glyph_list %s", err_text(err))
	} else {
		golden_line(
			d,
			"base_glyph_list num=%d min=%s min_bytes=%d ranges %s %s",
			base_glyph_list_num_base_glyph_paint_records(&list),
			rng(base_glyph_list_min_byte_range(&list)),
			len(base_glyph_list_min_table_bytes(&list)),
			rng(base_glyph_list_num_base_glyph_paint_records_byte_range(&list)),
			rng(base_glyph_list_base_glyph_paint_records_byte_range(&list)),
		)
		for r, i in base_glyph_list_base_glyph_paint_records(&list) {
			golden_line(
				d,
				"  base_glyph_paint %d gid=%d paint_offset=%d",
				i,
				u32(base_glyph_paint_glyph_id(r)),
				u32(base_glyph_paint_paint_offset(r)),
			)
			if p, perr := base_glyph_paint_paint(r, base_glyph_list_offset_data(&list)); perr == nil {
				dump_paint(d, p, 2, 0)
			} else {
				golden_line(d, "    %s", err_text(perr))
			}
			g := u32(base_glyph_paint_glyph_id(r))
			append(&v1_gids, g - 1, g, g + 1)
		}
	}
	for g in v1_gids {
		if p, id, ok := colr_v1_base_glyph(colr, font_types.Glyph_Id(g)); ok {
			golden_line(d, "v1_base_glyph %d id=%d", g, id - base)
			dump_paint(d, p, 1, 0)
		} else {
			golden_line(d, "v1_base_glyph %d none", g)
		}
	}
	num_layers := 0
	if list, err, ok := colr_layer_list(colr); !ok {
		golden_line(d, "layer_list none")
	} else if err != nil {
		golden_line(d, "layer_list %s", err_text(err))
	} else {
		num_layers = int(layer_list_num_layers(&list))
		golden_line(
			d,
			"layer_list num=%d offsets=%d min=%s min_bytes=%d ranges %s %s",
			layer_list_num_layers(&list),
			len(layer_list_paint_offsets(&list)),
			rng(layer_list_min_byte_range(&list)),
			len(layer_list_min_table_bytes(&list)),
			rng(layer_list_num_layers_byte_range(&list)),
			rng(layer_list_paint_offsets_byte_range(&list)),
		)
		paints := layer_list_paints(&list)
		golden_line(d, "  paints len=%d empty=%v", array_of_offsets_len(&paints), array_of_offsets_is_empty(&paints))
		for i in 0 ..< array_of_offsets_len(&paints) + 1 {
			if p, perr := array_of_offsets_get(&paints, i); perr == nil {
				golden_line(d, "  paints %d %s", i, paint_name(p))
			} else {
				golden_line(d, "  paints %d %s", i, err_text(perr))
			}
		}
	}
	for i in 0 ..< min(num_layers, 4096) + 2 {
		if p, id, ok := colr_v1_layer(colr, i); ok {
			golden_line(d, "v1_layer %d id=%d", i, id - base)
			dump_paint(d, p, 1, 0)
		} else {
			golden_line(d, "v1_layer %d none", i)
		}
	}
	clip_gids := make([dynamic]u32, context.temp_allocator)
	append(&clip_gids, 0, 0xffff, 0x10000)
	if list, err, ok := colr_clip_list(colr); !ok {
		golden_line(d, "clip_list none")
	} else if err != nil {
		golden_line(d, "clip_list %s", err_text(err))
	} else {
		golden_line(
			d,
			"clip_list format=%d num=%d min=%s min_bytes=%d ranges %s %s %s",
			clip_list_format(&list),
			clip_list_num_clips(&list),
			rng(clip_list_min_byte_range(&list)),
			len(clip_list_min_table_bytes(&list)),
			rng(clip_list_format_byte_range(&list)),
			rng(clip_list_num_clips_byte_range(&list)),
			rng(clip_list_clips_byte_range(&list)),
		)
		for c, i in clip_list_clips(&list) {
			golden_line(
				d,
				"  clip %d start=%d end=%d clip_box_offset=%d",
				i,
				u32(clip_start_glyph_id(c)),
				u32(clip_end_glyph_id(c)),
				font_types.offset24_to_u32(clip_clip_box_offset(c)),
			)
			if b, berr := clip_clip_box(c, clip_list_offset_data(&list)); berr == nil {
				dump_clip_box(d, b, "    ")
			} else {
				golden_line(d, "    %s", err_text(berr))
			}
			s, e := u32(clip_start_glyph_id(c)), u32(clip_end_glyph_id(c))
			append(&clip_gids, s - 1, s, e, e + 1)
		}
	}
	for g in clip_gids {
		if b, ok := colr_v1_clip_box(colr, font_types.Glyph_Id(g)); ok {
			dump_clip_box(d, b, fmt.tprintf("v1_clip_box %d ", g))
		} else {
			golden_line(d, "v1_clip_box %d none", g)
		}
	}
	if m, err, ok := colr_var_index_map(colr); !ok {
		golden_line(d, "var_index_map none")
	} else if err != nil {
		golden_line(d, "var_index_map %s", err_text(err))
	} else {
		golden_line(
			d,
			"var_index_map format=%d min=%s",
			delta_set_index_map_format(&m),
			rng(delta_set_index_map_min_byte_range(&m)),
		)
		for i in u32(0) ..< 34 {
			if e, gerr := delta_set_index_map_get(&m, i); gerr == nil {
				golden_line(d, "  get %d outer=%d inner=%d", i, e.outer, e.inner)
			} else {
				golden_line(d, "  get %d %s", i, err_text(gerr))
			}
		}
	}
	if s, err, ok := colr_item_variation_store(colr); !ok {
		golden_line(d, "item_variation_store none")
	} else if err != nil {
		golden_line(d, "item_variation_store %s", err_text(err))
	} else {
		golden_line(
			d,
			"item_variation_store format=%d count=%d min=%s",
			item_variation_store_format(&s),
			item_variation_store_item_variation_data_count(&s),
			rng(item_variation_store_min_byte_range(&s)),
		)
	}
}

dump_clip_box :: proc(d: ^Golden_Dump, b: Clip_Box, prefix: string) {
	b := b
	tail: string
	switch &f in b {
	case Clip_Box_Format1:
		tail = fmt.tprintf(
			"Format1 ranges %s %s %s %s %s",
			rng(clip_box_format1_format_byte_range(&f)),
			rng(clip_box_format1_x_min_byte_range(&f)),
			rng(clip_box_format1_y_min_byte_range(&f)),
			rng(clip_box_format1_x_max_byte_range(&f)),
			rng(clip_box_format1_y_max_byte_range(&f)),
		)
	case Clip_Box_Format2:
		tail = fmt.tprintf(
			"Format2 var_index_base=%d ranges %s %s",
			clip_box_format2_var_index_base(&f),
			rng(clip_box_format2_y_max_byte_range(&f)),
			rng(clip_box_format2_var_index_base_byte_range(&f)),
		)
	}
	golden_line(
		d,
		"%sclip_box format=%d x_min=%d y_min=%d x_max=%d y_max=%d min=%s min_bytes=%d %s",
		prefix,
		clip_box_format(&b),
		i16(clip_box_x_min(&b)),
		i16(clip_box_y_min(&b)),
		i16(clip_box_x_max(&b)),
		i16(clip_box_y_max(&b)),
		rng(clip_box_min_byte_range(&b)),
		len(clip_box_min_table_bytes(&b)),
		tail,
	)
}

paint_name :: proc(p: Paint) -> string {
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

// A child paint: its dump, or the error resolving it.
dump_child :: proc(d: ^Golden_Dump, what: string, p: Paint, err: Read_Error, depth, level: int) {
	if err != nil {
		golden_line(d, "%s%s: %s", indent(depth), what, err_text(err))
		return
	}
	golden_line(d, "%s%s:", indent(depth), what)
	dump_paint(d, p, depth + 1, level + 1)
}

dump_color_line :: proc(d: ^Golden_Dump, l: Color_Line, err: Read_Error, depth: int) {
	l := l
	ind := indent(depth)
	if err != nil {
		golden_line(d, "%scolor_line: %s", ind, err_text(err))
		return
	}
	golden_line(
		d,
		"%scolor_line extend=%s num_stops=%d stops=%d min=%s min_bytes=%d",
		ind,
		extend_debug_names[color_line_extend(&l)],
		color_line_num_stops(&l),
		len(color_line_color_stops(&l)),
		rng(color_line_min_byte_range(&l)),
		len(color_line_min_table_bytes(&l)),
	)
	for s in color_line_color_stops(&l) {
		golden_line(
			d,
			"%s  stop offset=%d palette_index=%d alpha=%d",
			ind,
			i16(colr_color_stop_stop_offset(s)),
			colr_color_stop_palette_index(s),
			i16(colr_color_stop_alpha(s)),
		)
	}
}

dump_var_color_line :: proc(d: ^Golden_Dump, l: Var_Color_Line, err: Read_Error, depth: int) {
	l := l
	ind := indent(depth)
	if err != nil {
		golden_line(d, "%svar_color_line: %s", ind, err_text(err))
		return
	}
	golden_line(
		d,
		"%svar_color_line extend=%s num_stops=%d stops=%d min=%s min_bytes=%d",
		ind,
		extend_debug_names[var_color_line_extend(&l)],
		var_color_line_num_stops(&l),
		len(var_color_line_color_stops(&l)),
		rng(var_color_line_min_byte_range(&l)),
		len(var_color_line_min_table_bytes(&l)),
	)
	for s in var_color_line_color_stops(&l) {
		golden_line(
			d,
			"%s  stop offset=%d palette_index=%d alpha=%d var_index_base=%d",
			ind,
			i16(var_color_stop_stop_offset(s)),
			var_color_stop_palette_index(s),
			i16(var_color_stop_alpha(s)),
			var_color_stop_var_index_base(s),
		)
	}
}

dump_affine :: proc(d: ^Golden_Dump, a: Affine2x3, err: Read_Error, depth: int) {
	a := a
	ind := indent(depth)
	if err != nil {
		golden_line(d, "%stransform: %s", ind, err_text(err))
		return
	}
	golden_line(
		d,
		"%stransform xx=%d yx=%d xy=%d yy=%d dx=%d dy=%d min=%s",
		ind,
		i32(affine2x3_xx(&a)),
		i32(affine2x3_yx(&a)),
		i32(affine2x3_xy(&a)),
		i32(affine2x3_yy(&a)),
		i32(affine2x3_dx(&a)),
		i32(affine2x3_dy(&a)),
		rng(affine2x3_min_byte_range(&a)),
	)
}

dump_var_affine :: proc(d: ^Golden_Dump, a: Var_Affine2x3, err: Read_Error, depth: int) {
	a := a
	ind := indent(depth)
	if err != nil {
		golden_line(d, "%svar_transform: %s", ind, err_text(err))
		return
	}
	golden_line(
		d,
		"%svar_transform xx=%d yx=%d xy=%d yy=%d dx=%d dy=%d var_index_base=%d min=%s",
		ind,
		i32(var_affine2x3_xx(&a)),
		i32(var_affine2x3_yx(&a)),
		i32(var_affine2x3_xy(&a)),
		i32(var_affine2x3_yy(&a)),
		i32(var_affine2x3_dx(&a)),
		i32(var_affine2x3_dy(&a)),
		var_affine2x3_var_index_base(&a),
		rng(var_affine2x3_min_byte_range(&a)),
	)
}

dump_paint :: proc(d: ^Golden_Dump, p: Paint, depth, level: int) {
	p := p
	ind := indent(depth)
	golden_line(
		d,
		"%s%s format=%d min=%s min_bytes=%d data_len=%d",
		ind,
		paint_name(p),
		paint_format(&p),
		rng(paint_min_byte_range(&p)),
		len(paint_min_table_bytes(&p)),
		len(paint_offset_data(&p).bytes),
	)
	if level >= MAX_DEPTH {
		golden_line(d, "%s  ...", ind)
		return
	}
	c := depth + 1
	ci := indent(c)
	switch &t in p {
	case Paint_Colr_Layers:
		golden_line(
			d,
			"%snum_layers=%d first_layer_index=%d",
			ci,
			paint_colr_layers_num_layers(&t),
			paint_colr_layers_first_layer_index(&t),
		)
	case Paint_Solid:
		golden_line(d, "%spalette_index=%d alpha=%d", ci, paint_solid_palette_index(&t), i16(paint_solid_alpha(&t)))
	case Paint_Var_Solid:
		golden_line(
			d,
			"%spalette_index=%d alpha=%d var_index_base=%d",
			ci,
			paint_var_solid_palette_index(&t),
			i16(paint_var_solid_alpha(&t)),
			paint_var_solid_var_index_base(&t),
		)
	case Paint_Linear_Gradient:
		golden_line(
			d,
			"%scolor_line_offset=%d p0=(%d, %d) p1=(%d, %d) p2=(%d, %d)",
			ci,
			font_types.offset24_to_u32(paint_linear_gradient_color_line_offset(&t)),
			i16(paint_linear_gradient_x0(&t)),
			i16(paint_linear_gradient_y0(&t)),
			i16(paint_linear_gradient_x1(&t)),
			i16(paint_linear_gradient_y1(&t)),
			i16(paint_linear_gradient_x2(&t)),
			i16(paint_linear_gradient_y2(&t)),
		)
		l, err := paint_linear_gradient_color_line(&t)
		dump_color_line(d, l, err, c)
	case Paint_Var_Linear_Gradient:
		golden_line(
			d,
			"%scolor_line_offset=%d p0=(%d, %d) p1=(%d, %d) p2=(%d, %d) var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_linear_gradient_color_line_offset(&t)),
			i16(paint_var_linear_gradient_x0(&t)),
			i16(paint_var_linear_gradient_y0(&t)),
			i16(paint_var_linear_gradient_x1(&t)),
			i16(paint_var_linear_gradient_y1(&t)),
			i16(paint_var_linear_gradient_x2(&t)),
			i16(paint_var_linear_gradient_y2(&t)),
			paint_var_linear_gradient_var_index_base(&t),
		)
		l, err := paint_var_linear_gradient_color_line(&t)
		dump_var_color_line(d, l, err, c)
	case Paint_Radial_Gradient:
		golden_line(
			d,
			"%scolor_line_offset=%d c0=(%d, %d) r0=%d c1=(%d, %d) r1=%d",
			ci,
			font_types.offset24_to_u32(paint_radial_gradient_color_line_offset(&t)),
			i16(paint_radial_gradient_x0(&t)),
			i16(paint_radial_gradient_y0(&t)),
			u16(paint_radial_gradient_radius0(&t)),
			i16(paint_radial_gradient_x1(&t)),
			i16(paint_radial_gradient_y1(&t)),
			u16(paint_radial_gradient_radius1(&t)),
		)
		l, err := paint_radial_gradient_color_line(&t)
		dump_color_line(d, l, err, c)
	case Paint_Var_Radial_Gradient:
		golden_line(
			d,
			"%scolor_line_offset=%d c0=(%d, %d) r0=%d c1=(%d, %d) r1=%d var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_radial_gradient_color_line_offset(&t)),
			i16(paint_var_radial_gradient_x0(&t)),
			i16(paint_var_radial_gradient_y0(&t)),
			u16(paint_var_radial_gradient_radius0(&t)),
			i16(paint_var_radial_gradient_x1(&t)),
			i16(paint_var_radial_gradient_y1(&t)),
			u16(paint_var_radial_gradient_radius1(&t)),
			paint_var_radial_gradient_var_index_base(&t),
		)
		l, err := paint_var_radial_gradient_color_line(&t)
		dump_var_color_line(d, l, err, c)
	case Paint_Sweep_Gradient:
		golden_line(
			d,
			"%scolor_line_offset=%d center=(%d, %d) start_angle=%d end_angle=%d",
			ci,
			font_types.offset24_to_u32(paint_sweep_gradient_color_line_offset(&t)),
			i16(paint_sweep_gradient_center_x(&t)),
			i16(paint_sweep_gradient_center_y(&t)),
			i16(paint_sweep_gradient_start_angle(&t)),
			i16(paint_sweep_gradient_end_angle(&t)),
		)
		l, err := paint_sweep_gradient_color_line(&t)
		dump_color_line(d, l, err, c)
	case Paint_Var_Sweep_Gradient:
		golden_line(
			d,
			"%scolor_line_offset=%d center=(%d, %d) start_angle=%d end_angle=%d var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_sweep_gradient_color_line_offset(&t)),
			i16(paint_var_sweep_gradient_center_x(&t)),
			i16(paint_var_sweep_gradient_center_y(&t)),
			i16(paint_var_sweep_gradient_start_angle(&t)),
			i16(paint_var_sweep_gradient_end_angle(&t)),
			paint_var_sweep_gradient_var_index_base(&t),
		)
		l, err := paint_var_sweep_gradient_color_line(&t)
		dump_var_color_line(d, l, err, c)
	case Paint_Glyph:
		golden_line(
			d,
			"%spaint_offset=%d glyph_id=%d",
			ci,
			font_types.offset24_to_u32(paint_glyph_paint_offset(&t)),
			u32(paint_glyph_glyph_id(&t)),
		)
		child, err := paint_glyph_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Colr_Glyph:
		golden_line(d, "%sglyph_id=%d", ci, u32(paint_colr_glyph_glyph_id(&t)))
	case Paint_Transform:
		golden_line(
			d,
			"%spaint_offset=%d transform_offset=%d",
			ci,
			font_types.offset24_to_u32(paint_transform_paint_offset(&t)),
			font_types.offset24_to_u32(paint_transform_transform_offset(&t)),
		)
		a, aerr := paint_transform_transform(&t)
		dump_affine(d, a, aerr, c)
		child, err := paint_transform_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Transform:
		golden_line(
			d,
			"%spaint_offset=%d transform_offset=%d",
			ci,
			font_types.offset24_to_u32(paint_var_transform_paint_offset(&t)),
			font_types.offset24_to_u32(paint_var_transform_transform_offset(&t)),
		)
		a, aerr := paint_var_transform_transform(&t)
		dump_var_affine(d, a, aerr, c)
		child, err := paint_var_transform_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Translate:
		golden_line(
			d,
			"%spaint_offset=%d dx=%d dy=%d",
			ci,
			font_types.offset24_to_u32(paint_translate_paint_offset(&t)),
			i16(paint_translate_dx(&t)),
			i16(paint_translate_dy(&t)),
		)
		child, err := paint_translate_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Translate:
		golden_line(
			d,
			"%spaint_offset=%d dx=%d dy=%d var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_translate_paint_offset(&t)),
			i16(paint_var_translate_dx(&t)),
			i16(paint_var_translate_dy(&t)),
			paint_var_translate_var_index_base(&t),
		)
		child, err := paint_var_translate_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Scale:
		golden_line(
			d,
			"%spaint_offset=%d scale=(%d, %d)",
			ci,
			font_types.offset24_to_u32(paint_scale_paint_offset(&t)),
			i16(paint_scale_scale_x(&t)),
			i16(paint_scale_scale_y(&t)),
		)
		child, err := paint_scale_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Scale:
		golden_line(
			d,
			"%spaint_offset=%d scale=(%d, %d) var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_scale_paint_offset(&t)),
			i16(paint_var_scale_scale_x(&t)),
			i16(paint_var_scale_scale_y(&t)),
			paint_var_scale_var_index_base(&t),
		)
		child, err := paint_var_scale_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Scale_Around_Center:
		golden_line(
			d,
			"%spaint_offset=%d scale=(%d, %d) center=(%d, %d)",
			ci,
			font_types.offset24_to_u32(paint_scale_around_center_paint_offset(&t)),
			i16(paint_scale_around_center_scale_x(&t)),
			i16(paint_scale_around_center_scale_y(&t)),
			i16(paint_scale_around_center_center_x(&t)),
			i16(paint_scale_around_center_center_y(&t)),
		)
		child, err := paint_scale_around_center_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Scale_Around_Center:
		golden_line(
			d,
			"%spaint_offset=%d scale=(%d, %d) center=(%d, %d) var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_scale_around_center_paint_offset(&t)),
			i16(paint_var_scale_around_center_scale_x(&t)),
			i16(paint_var_scale_around_center_scale_y(&t)),
			i16(paint_var_scale_around_center_center_x(&t)),
			i16(paint_var_scale_around_center_center_y(&t)),
			paint_var_scale_around_center_var_index_base(&t),
		)
		child, err := paint_var_scale_around_center_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Scale_Uniform:
		golden_line(
			d,
			"%spaint_offset=%d scale=%d",
			ci,
			font_types.offset24_to_u32(paint_scale_uniform_paint_offset(&t)),
			i16(paint_scale_uniform_scale(&t)),
		)
		child, err := paint_scale_uniform_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Scale_Uniform:
		golden_line(
			d,
			"%spaint_offset=%d scale=%d var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_scale_uniform_paint_offset(&t)),
			i16(paint_var_scale_uniform_scale(&t)),
			paint_var_scale_uniform_var_index_base(&t),
		)
		child, err := paint_var_scale_uniform_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Scale_Uniform_Around_Center:
		golden_line(
			d,
			"%spaint_offset=%d scale=%d center=(%d, %d)",
			ci,
			font_types.offset24_to_u32(paint_scale_uniform_around_center_paint_offset(&t)),
			i16(paint_scale_uniform_around_center_scale(&t)),
			i16(paint_scale_uniform_around_center_center_x(&t)),
			i16(paint_scale_uniform_around_center_center_y(&t)),
		)
		child, err := paint_scale_uniform_around_center_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Scale_Uniform_Around_Center:
		golden_line(
			d,
			"%spaint_offset=%d scale=%d center=(%d, %d) var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_scale_uniform_around_center_paint_offset(&t)),
			i16(paint_var_scale_uniform_around_center_scale(&t)),
			i16(paint_var_scale_uniform_around_center_center_x(&t)),
			i16(paint_var_scale_uniform_around_center_center_y(&t)),
			paint_var_scale_uniform_around_center_var_index_base(&t),
		)
		child, err := paint_var_scale_uniform_around_center_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Rotate:
		golden_line(
			d,
			"%spaint_offset=%d angle=%d",
			ci,
			font_types.offset24_to_u32(paint_rotate_paint_offset(&t)),
			i16(paint_rotate_angle(&t)),
		)
		child, err := paint_rotate_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Rotate:
		golden_line(
			d,
			"%spaint_offset=%d angle=%d var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_rotate_paint_offset(&t)),
			i16(paint_var_rotate_angle(&t)),
			paint_var_rotate_var_index_base(&t),
		)
		child, err := paint_var_rotate_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Rotate_Around_Center:
		golden_line(
			d,
			"%spaint_offset=%d angle=%d center=(%d, %d)",
			ci,
			font_types.offset24_to_u32(paint_rotate_around_center_paint_offset(&t)),
			i16(paint_rotate_around_center_angle(&t)),
			i16(paint_rotate_around_center_center_x(&t)),
			i16(paint_rotate_around_center_center_y(&t)),
		)
		child, err := paint_rotate_around_center_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Rotate_Around_Center:
		golden_line(
			d,
			"%spaint_offset=%d angle=%d center=(%d, %d) var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_rotate_around_center_paint_offset(&t)),
			i16(paint_var_rotate_around_center_angle(&t)),
			i16(paint_var_rotate_around_center_center_x(&t)),
			i16(paint_var_rotate_around_center_center_y(&t)),
			paint_var_rotate_around_center_var_index_base(&t),
		)
		child, err := paint_var_rotate_around_center_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Skew:
		golden_line(
			d,
			"%spaint_offset=%d skew=(%d, %d)",
			ci,
			font_types.offset24_to_u32(paint_skew_paint_offset(&t)),
			i16(paint_skew_x_skew_angle(&t)),
			i16(paint_skew_y_skew_angle(&t)),
		)
		child, err := paint_skew_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Skew:
		golden_line(
			d,
			"%spaint_offset=%d skew=(%d, %d) var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_skew_paint_offset(&t)),
			i16(paint_var_skew_x_skew_angle(&t)),
			i16(paint_var_skew_y_skew_angle(&t)),
			paint_var_skew_var_index_base(&t),
		)
		child, err := paint_var_skew_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Skew_Around_Center:
		golden_line(
			d,
			"%spaint_offset=%d skew=(%d, %d) center=(%d, %d)",
			ci,
			font_types.offset24_to_u32(paint_skew_around_center_paint_offset(&t)),
			i16(paint_skew_around_center_x_skew_angle(&t)),
			i16(paint_skew_around_center_y_skew_angle(&t)),
			i16(paint_skew_around_center_center_x(&t)),
			i16(paint_skew_around_center_center_y(&t)),
		)
		child, err := paint_skew_around_center_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Var_Skew_Around_Center:
		golden_line(
			d,
			"%spaint_offset=%d skew=(%d, %d) center=(%d, %d) var_index_base=%d",
			ci,
			font_types.offset24_to_u32(paint_var_skew_around_center_paint_offset(&t)),
			i16(paint_var_skew_around_center_x_skew_angle(&t)),
			i16(paint_var_skew_around_center_y_skew_angle(&t)),
			i16(paint_var_skew_around_center_center_x(&t)),
			i16(paint_var_skew_around_center_center_y(&t)),
			paint_var_skew_around_center_var_index_base(&t),
		)
		child, err := paint_var_skew_around_center_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	case Paint_Composite:
		golden_line(
			d,
			"%ssource_paint_offset=%d composite_mode=%s backdrop_paint_offset=%d",
			ci,
			font_types.offset24_to_u32(paint_composite_source_paint_offset(&t)),
			composite_mode_debug_names[paint_composite_composite_mode(&t)],
			font_types.offset24_to_u32(paint_composite_backdrop_paint_offset(&t)),
		)
		source, serr := paint_composite_source_paint(&t)
		dump_child(d, "source", source, serr, c, level)
		backdrop, berr := paint_composite_backdrop_paint(&t)
		dump_child(d, "backdrop", backdrop, berr, c, level)
	case Paint_Glyph2:
		golden_line(
			d,
			"%spaint_offset=%d glyph_id=%d",
			ci,
			font_types.offset24_to_u32(paint_glyph2_paint_offset(&t)),
			font_types.glyph_id24_to_u32(paint_glyph2_glyph_id(&t)),
		)
		child, err := paint_glyph2_paint(&t)
		dump_child(d, "paint", child, err, c, level)
	}
}

// A buffer of `n` bytes counting up from `start` (wrapping), with `head`
// over its first bytes, in temp memory.
pattern :: proc(head: []u8, n: int, start: u8) -> []u8 {
	v := make([]u8, n, context.temp_allocator)
	for i in 0 ..< n {
		v[i] = start + u8(i)
	}
	copy(v, head)
	return v
}

dump_synth :: proc(d: ^Golden_Dump) {
	// Every Paint format over patterned data, whole and cut short.
	for format in 0 ..= 40 {
		for c in ([3]struct {
				n:     int,
				start: u8,
			}{{64, 1}, {40, 0x80}, {6, 0}}) {
			data := pattern({u8(format)}, c.n, c.start)
			if p, err := font_read_read(Paint, Font_Data{data}); err == nil {
				golden_line(d, "paint format=%d n=%d start=%d", format, c.n, c.start)
				dump_paint(d, p, 1, 0)
			} else {
				golden_line(d, "paint format=%d n=%d start=%d %s", format, c.n, c.start, err_text(err))
			}
		}
	}
	// Paints whose child offsets point at a solid paint, and at nothing.
	for format in 0 ..= 33 {
		data := make([dynamic]u8, context.temp_allocator)
		append(&data, u8(format), 0, 0, 16)
		for _ in 0 ..< 12 {
			append(&data, 0)
		}
		append(&data, 2, 0, 5, 0x20, 0)
		for _ in 0 ..< 43 {
			append(&data, 0)
		}
		if p, err := font_read_read(Paint, Font_Data{data[:]}); err == nil {
			golden_line(d, "child format=%d", format)
			dump_paint(d, p, 1, 0)
		} else {
			golden_line(d, "child format=%d %s", format, err_text(err))
		}
	}
	// Color lines of each extend value.
	for extend in 0 ..= 4 {
		data := [?]u8{u8(extend), 0, 2, 0, 0, 0, 1, 0x40, 0, 0x40, 0, 0, 2, 0x20, 0}
		l, err := font_read_read(Color_Line, Font_Data{data[:]})
		dump_color_line(d, l, err, 0)
		vl, verr := font_read_read(Var_Color_Line, Font_Data{data[:]})
		dump_var_color_line(d, vl, verr, 0)
	}
	// Composite modes, known and not.
	for mode in ([?]u8{0, 3, 27, 28, 255}) {
		data := [?]u8{32, 0, 0, 8, mode, 0, 0, 8, 2, 0, 1, 0x40, 0}
		if p, err := font_read_read(Paint, Font_Data{data[:]}); err == nil {
			dump_paint(d, p, 0, 0)
		} else {
			golden_line(d, "composite %s", err_text(err))
		}
	}
	// Clip boxes of each format, whole and cut short.
	for format in 0 ..= 3 {
		for n in ([?]int{13, 9, 4}) {
			data := pattern({u8(format)}, n, 0xf0)
			if b, err := font_read_read(Clip_Box, Font_Data{data}); err == nil {
				dump_clip_box(d, b, fmt.tprintf("clip_box n=%d ", n))
			} else {
				golden_line(d, "clip_box format=%d n=%d %s", format, n, err_text(err))
			}
		}
	}
	// The PaintGlyph2 stand-in, cut at every length.
	for len_ in 0 ..= len(paint_glyph2) {
		if p, err := font_read_read(Paint, Font_Data{paint_glyph2[:len_]}); err == nil {
			golden_line(d, "paint_glyph2 len=%d", len_)
			dump_paint(d, p, 1, 0)
		} else {
			golden_line(d, "paint_glyph2 len=%d %s", len_, err_text(err))
		}
	}
	// Defaults.
	dump_paint(d, paint_default(), 0, 0)
	dump_clip_box(d, clip_box_default(), "default ")
	colr := colr_default()
	layer_list := layer_list_default()
	base_glyph_list := base_glyph_list_default()
	clip_list := clip_list_default()
	color_line := color_line_default()
	var_color_line := var_color_line_default()
	extend: Extend
	golden_line(
		d,
		"default extend=%s composite_mode=%s colr_version=%d layer_list=%d base_glyph_list=%d clip_list=%d color_line=%d var_color_line=%d",
		extend_debug_names[extend],
		composite_mode_debug_names[COMPOSITE_MODE_DEFAULT],
		colr_version(&colr),
		layer_list_num_layers(&layer_list),
		base_glyph_list_num_base_glyph_paint_records(&base_glyph_list),
		clip_list_format(&clip_list),
		color_line_num_stops(&color_line),
		var_color_line_num_stops(&var_color_line),
	)
	// Synthesized COLR tables: v0 records out of order and with
	// duplicates, a v1 table whose offsets point past its end, and a table
	// of an unknown version.
	v0 := make([dynamic]u8, context.temp_allocator)
	append(&v0, 0, 0, 0, 4, 0, 0, 0, 14, 0, 0, 0, 38, 0, 3)
	for r in ([?][3]u16{{5, 0, 2}, {5, 1, 1}, {3, 2, 1}, {9, 0xffff, 3}}) {
		for v in r {
			append(&v0, u8(v >> 8), u8(v))
		}
	}
	for r in ([?][2]u16{{10, 1}, {11, 2}, {12, 3}}) {
		for v in r {
			append(&v0, u8(v >> 8), u8(v))
		}
	}
	golden_line(d, "synth v0")
	dump_colr_bytes(d, v0[:])
	v1 := make([dynamic]u8, context.temp_allocator)
	append(&v1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
	for off in ([?]u32{34, 1000, 0, 0xffff_fff0, 0}) {
		append(&v1, u8(off >> 24), u8(off >> 16), u8(off >> 8), u8(off))
	}
	append(&v1, 0, 0, 0, 1, 0, 7, 0, 0, 0, 10, 2, 0, 1, 0x40, 0)
	golden_line(d, "synth v1")
	dump_colr_bytes(d, v1[:])
	v2 := make([]u8, len(v1), context.temp_allocator)
	copy(v2, v1[:])
	v2[1] = 2
	golden_line(d, "synth v2")
	dump_colr_bytes(d, v2)
}

// The bytes of `testdata/colr-01/<name>` (free them with `delete`).
read_colr_testdata :: proc(t: ^testing.T, name: string) -> (data: []u8, ok: bool) {
	path := testkit.package_file(fmt.tprintf("testdata/colr-01/%s", name))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
		return nil, false
	}
	return data, true
}

@(test)
port__tables__colr__goldens_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("colr-01/%s.colr.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
	for name in EXTRA_FONTS {
		data := read_colr_testdata(t, name) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("colr-01/%s.colr.txt", name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		// Truncations of the font's COLR table.
		font, font_err := font_ref_make(data)
		if testing.expect_value(t, font_err, nil) {
			colr, found := font_ref_table_data(&font, COLR_TAG)
			if testing.expect(t, found, "a COLR table") {
				bytes := colr.bytes
				d = golden_dump_make()
				for cut in cuts(len(bytes)) {
					summarize_colr_bytes(&d, cut, bytes[:cut])
				}
				golden_expect(t, fmt.tprintf("colr-01/%s.cuts.txt", name), strings.to_string(d.text))
				golden_dump_destroy(&d)
			}
		}
		delete(data)
		free_all(context.temp_allocator)
	}
	d := golden_dump_make()
	dump_synth(&d)
	golden_expect(t, "colr-01/synth.colr.txt", strings.to_string(d.text))
	golden_dump_destroy(&d)
	free_all(context.temp_allocator)
}
