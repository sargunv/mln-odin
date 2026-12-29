#+test
#+private file
package mln_third_party_read_fonts

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

CJK_6868 :: "model-varc-01/fonts/varc-6868.ttf"
MATERIAL_SYMBOLS_SUBSET :: "model-varc-01/fonts/material_symbols_subset.ttf"

// The bytes of `testdata/<rel>`; free them with `delete`.
read_testdata :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// The font `CJK_6868`. Free `data`, which the font borrows, with `delete`.
cjk_font :: proc(t: ^testing.T, loc := #caller_location) -> (font: Font_Ref, data: []u8, ok: bool) {
	data = read_testdata(t, CJK_6868, loc) or_return
	err: Read_Error
	font, err = font_ref_make(data)
	if !testing.expect_value(t, err, nil, loc = loc) {
		delete(data)
		return {}, nil, false
	}
	return font, data, true
}

error_text :: proc(err: Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, err)
	return strings.to_string(b)
}

append_be_u32 :: proc(bytes_: ^[dynamic]u8, value: u32) {
	append(bytes_, u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value))
}

put_be_u32 :: proc(bytes_: []u8, value: u32) {
	copy(bytes_, []u8{u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value)})
}

// `count` zero bytes, in temp memory.
zeros :: proc(count: int) -> [dynamic]u8 {
	return make([dynamic]u8, count, context.temp_allocator)
}

coord :: font_types.f2_dot14_from_f32

test_outlines :: proc(t: ^testing.T, font: ^Font_Ref, loc := #caller_location) -> (outlines: Outlines, ok: bool) {
	axis_count := 0
	if fvar, fvar_err := table_provider_fvar(font); fvar_err == nil {
		axis_count = int(fvar_axis_count(&fvar))
	}
	head, head_err := table_provider_head(font)
	if !testing.expect_value(t, head_err, nil, loc = loc) {
		return {}, false
	}
	upem := head_units_per_em(&head)
	varc, varc_err := table_provider_varc(font)
	if !testing.expect_value(t, varc_err, nil, loc = loc) {
		return {}, false
	}
	err: Read_Error
	outlines, err = outlines_make(varc, upem, axis_count)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return {}, false
	}
	return outlines, true
}

// Returns working memory for the helpers, from temp memory.
//
// The size is computed for `outlines` with no leaves and at least eight
// axes, regardless of the fixture.
test_memory :: proc(t: ^testing.T, outlines: ^Outlines, loc := #caller_location) -> []u8 {
	layout := test_layout(outlines)
	packed_len, ok := layout_packed_len(&layout)
	testing.expect(t, ok, loc = loc)
	return make([]u8, packed_len, context.temp_allocator)
}

test_layout :: proc(outlines: ^Outlines) -> Layout {
	return Layout {
		depth = 1,
		axis_count = max(outlines.axis_count, 8),
		index_count = max(outlines.index_count, 8),
		region_count = outlines_region_count(outlines),
		leaf = 0,
	}
}

// The scratch of `test_layout`, carved out of `test_memory`.
test_scratch :: proc(t: ^testing.T, outlines: ^Outlines, loc := #caller_location) -> (scratch: Scratch, ok: bool) {
	buf := test_memory(t, outlines, loc)
	layout := test_layout(outlines)
	memory: Memory
	memory, ok = layout_carve(&layout, buf)
	testing.expect(t, ok, loc = loc)
	return memory.scratch, ok
}

// A context that draws nothing and needs no memory.
null_context :: proc() -> Varc_Context {
	return Varc_Context{vtable = &null_context_vtable}
}

@(rodata)
null_context_vtable := Varc_Context_VTable {
	coords = proc(self: ^Varc_Context) -> []font_types.F2_Dot14 {
		return nil
	},
	draw_glyph = proc(
		self: ^Varc_Context,
		_glyph: font_types.Glyph_Id,
		_coords: []font_types.F2_Dot14,
		_ppem: Maybe(f32),
		_buf: []u8,
		_pen: ^Path_Sink,
	) -> Error {
		return .None
	},
	glyph_buffer_size = proc(self: ^Varc_Context, _glyph: font_types.Glyph_Id) -> int {
		return 0
	},
}

assert_close :: proc(t: ^testing.T, actual: f32, expected: f32, loc := #caller_location) {
	diff := abs(actual - expected)
	testing.expectf(t, diff <= 1e-6, "expected %v, got %v, diff %v", expected, actual, diff, loc = loc)
}

@(test)
port__model__glyph__outline__varc__tests__expand_coords_pads_and_truncates :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		out: [4]font_types.F2_Dot14
		expand_coords(out[:], {coord(0.25), coord(-0.5)})
		testing.expect_value(
			t,
			out,
			[4]font_types.F2_Dot14{coord(0.25), coord(-0.5), font_types.F2_DOT14_ZERO, font_types.F2_DOT14_ZERO},
		)
	}
	{
		out: [1]font_types.F2_Dot14
		expand_coords(out[:], {coord(0.25), coord(-0.5)})
		testing.expect_value(t, out, [1]font_types.F2_Dot14{coord(0.25)})
	}
}

@(test)
port__model__glyph__outline__varc__tests__scale_matrix_only_scales_translation :: proc(t: ^testing.T) {
	testkit.begin(t)
	matrix_ := font_types.matrix_from_elements([6]f32{1.0, 2.0, 3.0, 4.0, 5.0, -6.0})
	scaled := scale_matrix(matrix_, 10.0)
	testing.expect_value(t, font_types.matrix_elements(&scaled), [6]f32{1.0, 2.0, 3.0, 4.0, 50.0, -60.0})
}

// The variation store of `varc` and its regions.
varc_store_regions :: proc(
	t: ^testing.T,
	varc: ^Varc,
	loc := #caller_location,
) -> (
	store: Multi_Item_Variation_Store,
	regions: Sparse_Variation_Region_List,
	ok: bool,
) {
	store_err: Read_Error
	store, store_err, ok = varc_multi_var_store(varc)
	if !testing.expect(t, ok, loc = loc) || !testing.expect_value(t, store_err, nil, loc = loc) {
		return {}, {}, false
	}
	regions_err: Read_Error
	regions, regions_err = multi_item_variation_store_region_list(&store)
	if !testing.expect_value(t, regions_err, nil, loc = loc) {
		return {}, {}, false
	}
	return store, regions, true
}

@(test)
port__model__glyph__outline__varc__tests__compute_tuple_deltas_no_variation_index_zeroes_the_tuple :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	font, data, font_ok := cjk_font(t)
	if !font_ok {
		return
	}
	defer delete(data)
	varc, varc_err := table_provider_varc(&font)
	testing.expect_value(t, varc_err, nil)
	store, regions, ok := varc_store_regions(t, &varc)
	if !ok {
		return
	}
	values := make([]f32, int(sparse_variation_region_list_region_count(&regions)), context.temp_allocator)
	cache := scalar_cache_make(values)
	out := [3]f64{42.0, 42.0, 42.0}

	testing.expect_value(
		t,
		compute_tuple_deltas(&store, &regions, NO_VARIATION_INDEX, {coord(0.0)}, &cache, out[:]),
		nil,
	)
	testing.expect_value(t, out, [3]f64{0.0, 0.0, 0.0})

	testing.expect_value(t, compute_tuple_deltas(&store, &regions, NO_VARIATION_INDEX, {coord(0.0)}, &cache, nil), nil)
}

@(test)
port__model__glyph__outline__varc__tests__compute_tuple_deltas_invalid_outer_index_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, data, font_ok := cjk_font(t)
	if !font_ok {
		return
	}
	defer delete(data)
	varc, varc_err := table_provider_varc(&font)
	testing.expect_value(t, varc_err, nil)
	store, regions, ok := varc_store_regions(t, &varc)
	if !ok {
		return
	}
	values := make([]f32, int(sparse_variation_region_list_region_count(&regions)), context.temp_allocator)
	cache := scalar_cache_make(values)
	out: [1]f64

	// an outer index past the end of the variation data is refused,
	// rather than silently contributing zero deltas
	testing.expect(t, compute_tuple_deltas(&store, &regions, 0xFFFF_0000, nil, &cache, out[:]) != nil)
}

@(test)
port__model__glyph__outline__varc__tests__compute_tuple_deltas_matches_manual_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_bytes, font_ok := cjk_font(t)
	if !font_ok {
		return
	}
	defer delete(font_bytes)
	varc, varc_err := table_provider_varc(&font)
	testing.expect_value(t, varc_err, nil)
	store, regions, ok := varc_store_regions(t, &varc)
	if !ok {
		return
	}
	region_list := sparse_variation_region_list_regions(&regions)
	coords: [8]font_types.F2_Dot14
	for &c in coords {
		c = coord(0.5)
	}

	tried := 0
	variation_data := multi_item_variation_store_variation_data(&store)
	outer_it := array_of_offsets_iter(&variation_data)
	for outer := 0; true; outer += 1 {
		data, data_err := array_of_offsets_iter_next(&outer_it) or_break
		if !testing.expect_value(t, data_err, nil) {
			return
		}
		region_indices := multi_item_variation_data_region_indices(&data)
		region_count := len(region_indices)
		if region_count == 0 {
			continue
		}
		delta_sets, delta_sets_err := multi_item_variation_data_delta_sets(&data)
		if !testing.expect_value(t, delta_sets_err, nil) {
			return
		}
		delta_set_count := int(v2_index_count(&delta_sets))
		for inner in 0 ..< min(delta_set_count, 3) {
			delta_set, delta_set_err := multi_item_variation_data_delta_set(&data, inner)
			if !testing.expect_value(t, delta_set_err, nil) {
				return
			}
			decoded := make([dynamic]i32, context.temp_allocator)
			delta_it := packed_deltas_iter(&delta_set)
			for delta in delta_run_iter_next(&delta_it) {
				append(&decoded, delta)
			}
			if len(decoded) == 0 || len(decoded) % region_count != 0 {
				continue
			}
			tuple_len := len(decoded) / region_count
			var_idx := u32(outer) << 16 | u32(inner)

			values := make([]f32, int(sparse_variation_region_list_region_count(&regions)), context.temp_allocator)
			cache := scalar_cache_make(values)
			actual := make([]f64, tuple_len, context.temp_allocator)
			testing.expect_value(t, compute_tuple_deltas(&store, &regions, var_idx, coords[:], &cache, actual), nil)
			first := make([]f64, tuple_len, context.temp_allocator)
			copy(first, actual)

			// Same cache after population should not alter results.
			testing.expect_value(t, compute_tuple_deltas(&store, &regions, var_idx, coords[:], &cache, actual), nil)
			for value, i in actual {
				testing.expect_value(t, value, first[i])
			}

			expected := make([]f64, tuple_len, context.temp_allocator)
			for region_idx, region_order in region_indices {
				region, region_err := array_of_offsets_get(&region_list, int(font_types.big_endian_get(region_idx)))
				if !testing.expect_value(t, region_err, nil) {
					return
				}
				scalar := sparse_variation_region_compute_scalar_f32(&region, coords[:])
				if scalar == 0.0 {
					continue
				}
				base := region_order * tuple_len
				for &slot, i in expected {
					slot += f64(decoded[base + i]) * f64(scalar)
				}
			}
			testing.expect_value(t, len(actual), len(expected))
			for a, i in actual {
				testing.expect_value(t, a, expected[i])
			}
			tried += 1
		}
	}
	testing.expectf(t, tried > 0, "expected at least one tuple to be exercised")
}

apply_transform_variations_reference :: proc(
	component: ^Varc_Component,
	coords: []font_types.F2_Dot14,
	transform: ^Decomposed_Transform,
	var_store: ^Multi_Item_Variation_Store,
	regions: ^Sparse_Variation_Region_List,
	scalar_cache: ^Scalar_Cache,
	deltas: []f64,
) -> Error {
	var_idx, has_var_idx := component.transform_var_index.?
	if !has_var_idx {
		return .None
	}
	flags := component.flags
	TRANSFORM_MASK ::
		VARC_FLAGS_HAVE_TRANSLATE_X |
		VARC_FLAGS_HAVE_TRANSLATE_Y |
		VARC_FLAGS_HAVE_ROTATION |
		VARC_FLAGS_HAVE_SCALE_X |
		VARC_FLAGS_HAVE_SCALE_Y |
		VARC_FLAGS_HAVE_SKEW_X |
		VARC_FLAGS_HAVE_SKEW_Y |
		VARC_FLAGS_HAVE_TCENTER_X |
		VARC_FLAGS_HAVE_TCENTER_Y
	field_count := int(intrinsics.count_ones(u32(flags) & u32(TRANSFORM_MASK)))
	if field_count == 0 {
		return .None
	}

	if var_store == nil {
		return .Malformed
	}
	if regions == nil {
		return .Malformed
	}
	remaining := deltas[:field_count]
	error_from_read_error(compute_tuple_deltas(var_store, regions, var_idx, coords, scalar_cache, remaining)) or_return

	// The next delta, or zero past the last.
	next :: proc(deltas: ^[]f64) -> f32 {
		if len(deltas) == 0 {
			return 0.0
		}
		delta := f32(deltas[0])
		deltas^ = deltas[1:]
		return delta
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_TRANSLATE_X) {
		transform.translate_x += next(&remaining)
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_TRANSLATE_Y) {
		transform.translate_y += next(&remaining)
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_ROTATION) {
		transform.rotation += next(&remaining) / 4096.0
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_SCALE_X) {
		transform.scale_x += next(&remaining) / 1024.0
	}
	if varc_flags_contains(flags, VARC_FLAGS_HAVE_SCALE_Y) {
		transform.scale_y += next(&remaining) / 1024.0
	}
	SKEW_OR_CENTER ::
		VARC_FLAGS_HAVE_SKEW_X | VARC_FLAGS_HAVE_SKEW_Y | VARC_FLAGS_HAVE_TCENTER_X | VARC_FLAGS_HAVE_TCENTER_Y
	if varc_flags_intersects(flags, SKEW_OR_CENTER) {
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_SKEW_X) {
			transform.skew_x += next(&remaining) / 4096.0
		}
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_SKEW_Y) {
			transform.skew_y += next(&remaining) / 4096.0
		}
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_TCENTER_X) {
			transform.center_x += next(&remaining)
		}
		if varc_flags_contains(flags, VARC_FLAGS_HAVE_TCENTER_Y) {
			transform.center_y += next(&remaining)
		}
	}
	if !varc_flags_contains(flags, VARC_FLAGS_HAVE_SCALE_Y) {
		transform.scale_y = transform.scale_x
	}
	return .None
}

@(test)
port__model__glyph__outline__varc__tests__apply_transform_variations_matches_reference_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_bytes, font_ok := cjk_font(t)
	if !font_ok {
		return
	}
	defer delete(font_bytes)
	outlines, outlines_ok := test_outlines(t, &font)
	if !outlines_ok {
		return
	}
	coverage, coverage_err := varc_coverage(&outlines.varc)
	testing.expect_value(t, coverage_err, nil)
	// Nil when the table has no variation store.
	var_store: ^Multi_Item_Variation_Store
	regions: ^Sparse_Variation_Region_List
	store_value, store_err, store_some := varc_multi_var_store(&outlines.varc)
	regions_value: Sparse_Variation_Region_List
	if store_some {
		testing.expect_value(t, store_err, nil)
		var_store = &store_value
		regions_err: Read_Error
		regions_value, regions_err = multi_item_variation_store_region_list(&store_value)
		testing.expect_value(t, regions_err, nil)
		regions = &regions_value
	}
	region_count := 0
	if regions != nil {
		region_count = int(sparse_variation_region_list_region_count(regions))
	}

	coords := make([]font_types.F2_Dot14, outlines.axis_count, context.temp_allocator)
	for &c, i in coords {
		switch i % 4 {
		case 0:
			c = coord(0.5)
		case 1:
			c = coord(-0.5)
		case 2:
			c = coord(0.25)
		case:
			c = coord(-0.25)
		}
	}

	tested := 0
	coverage_it := coverage_table_iter(&coverage)
	glyphs: for gid in coverage_table_iter_next(&coverage_it) {
		coverage_index, covered := coverage_table_get(&coverage, gid)
		testing.expect(t, covered)
		glyph, glyph_err := varc_glyph(&outlines.varc, int(coverage_index))
		if !testing.expect_value(t, glyph_err, nil) {
			return
		}
		components := varc_glyph_components(&glyph)
		for {
			component, component_err := varc_component_iter_next(&components) or_break
			if !testing.expect_value(t, component_err, nil) {
				return
			}
			if component.transform_var_index == nil {
				continue
			}

			transform_new := component.transform
			transform_ref := component.transform
			values_new := make([]f32, region_count, context.temp_allocator)
			values_ref := make([]f32, region_count, context.temp_allocator)
			cache_new := scalar_cache_make(values_new)
			cache_ref := scalar_cache_make(values_ref)
			deltas_ref: [TRANSFORM_FIELD_COUNT]f64
			scratch, scratch_ok := test_scratch(t, &outlines)
			if !scratch_ok {
				return
			}
			store_regions: Maybe(Draw_Context_Store_Regions)
			if var_store != nil && regions != nil {
				store_regions = Draw_Context_Store_Regions{var_store, regions}
			}

			testing.expect_value(
				t,
				apply_transform_variations(&component, coords, &transform_new, &cache_new, &scratch, store_regions),
				Error.None,
			)
			testing.expect_value(
				t,
				apply_transform_variations_reference(
					&component,
					coords,
					&transform_ref,
					var_store,
					regions,
					&cache_ref,
					deltas_ref[:],
				),
				Error.None,
			)

			assert_close(t, transform_new.translate_x, transform_ref.translate_x)
			assert_close(t, transform_new.translate_y, transform_ref.translate_y)
			assert_close(t, transform_new.rotation, transform_ref.rotation)
			assert_close(t, transform_new.scale_x, transform_ref.scale_x)
			assert_close(t, transform_new.scale_y, transform_ref.scale_y)
			assert_close(t, transform_new.skew_x, transform_ref.skew_x)
			assert_close(t, transform_new.skew_y, transform_ref.skew_y)
			assert_close(t, transform_new.center_x, transform_ref.center_x)
			assert_close(t, transform_new.center_y, transform_ref.center_y)
			tested += 1
			if tested >= 32 {
				break
			}
		}
		if tested >= 32 {
			break glyphs
		}
	}
	testing.expectf(t, tested > 0, "expected at least one transformed component")
}

// Build the store/regions needed by `eval_condition`'s signature. The
// conditions exercised below never touch the variation store, so any valid
// VARC store works here. Free `data`, which the results borrow, with
// `delete`.
condition_eval_env :: proc(
	t: ^testing.T,
	loc := #caller_location,
) -> (
	data: []u8,
	store: Multi_Item_Variation_Store,
	regions: Sparse_Variation_Region_List,
	ok: bool,
) {
	font: Font_Ref
	font, data = cjk_font(t, loc) or_return
	varc, varc_err := table_provider_varc(&font)
	testing.expect_value(t, varc_err, nil, loc = loc)
	store, regions, ok = varc_store_regions(t, &varc, loc)
	if !ok {
		delete(data)
		return {}, {}, {}, false
	}
	return data, store, regions, true
}

// The `VARC` table in `bytes_`, which it borrows.
read_varc :: proc(t: ^testing.T, bytes_: []u8, loc := #caller_location) -> (varc: Varc, ok: bool) {
	err: Read_Error
	varc, err = font_read_read(Varc, Font_Data{bytes_})
	return varc, testing.expect_value(t, err, nil, loc = loc)
}

// The first component of glyph 0. It borrows `varc`.
first_component :: proc(t: ^testing.T, varc: ^Varc, loc := #caller_location) -> (component: Varc_Component, ok: bool) {
	glyph, glyph_err := varc_glyph(varc, 0)
	if !testing.expect_value(t, glyph_err, nil, loc = loc) {
		return {}, false
	}
	components := varc_glyph_components(&glyph)
	component_err: Read_Error
	component, component_err, ok = varc_component_iter_next(&components)
	testing.expect(t, ok, loc = loc)
	testing.expect_value(t, component_err, nil, loc = loc)
	return component, ok && component_err == nil
}

@(test)
port__model__glyph__outline__varc__tests__component_conditions_without_variations_do_not_require_a_store :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		condition: []u8,
		expected:  bool,
	}
	leaf := []u8{0, 1, 0, 0, 0xE0, 0, 0x20, 0} // axis 0: [-0.5, 0.5]
	cases := make([dynamic]Case, context.temp_allocator)
	append(&cases, Case{leaf, false})
	for default in ([3]i16{-1, 0, 1}) {
		bytes := make([dynamic]u8, context.temp_allocator)
		append(&bytes, 0, 2)
		append(&bytes, u8(u16(default) >> 8), u8(u16(default)))
		append_be_u32(&bytes, NO_VARIATION_INDEX)
		append(&cases, Case{bytes[:], default > 0})
	}
	for format in ([2]u8{3, 4}) {
		bytes := make([dynamic]u8, context.temp_allocator)
		append(&bytes, 0, format, 1, 0, 0, 6)
		append(&bytes, ..leaf)
		append(&cases, Case{bytes[:], false})
	}
	negate := make([dynamic]u8, context.temp_allocator)
	append(&negate, 0, 5, 0, 0, 5)
	append(&negate, ..leaf)
	append(&cases, Case{negate[:], true})

	for case_ in cases {
		condition, expected := case_.condition, case_.expected
		bytes := zeros(24) // VARC header
		put_be_u32(bytes[:4], 0x00010000)
		put_be_u32(bytes[12:16], 24) // condition list
		append_be_u32(&bytes, 1) // one condition
		append_be_u32(&bytes, 8) // condition offset
		append(&bytes, ..condition)
		glyphs_offset := u32(len(bytes))
		put_be_u32(bytes[20:24], glyphs_offset)
		// One CFF2 INDEX entry: component with condition 0, gid 1.
		append(&bytes, 0, 0, 0, 1, 1, 1, 6, 0x80, 0x80, 0, 1, 0)
		varc, varc_ok := read_varc(t, bytes[:])
		if !varc_ok {
			return
		}
		font, font_bytes, font_ok := cjk_font(t)
		if !font_ok {
			return
		}
		defer delete(font_bytes)
		outlines, outlines_ok := test_outlines(t, &font)
		if !outlines_ok {
			return
		}
		outlines.varc = varc
		component, component_ok := first_component(t, &outlines.varc)
		if !component_ok {
			return
		}
		testing.expect_value(t, component.condition_index, Maybe(u32)(0))
		scratch, scratch_ok := test_scratch(t, &outlines)
		if !scratch_ok {
			return
		}
		scalar_cache := scalar_cache_make(nil)
		result, err := outlines_component_condition_met(
			&outlines,
			&component,
			{coord(0.75)},
			&scalar_cache,
			&scratch,
			nil,
		)
		testing.expect_value(t, err, Error.None)
		testing.expectf(t, result == expected, "condition bytes %v", condition)
	}
}

@(test)
port__model__glyph__outline__varc__tests__component_zero_deltas_do_not_require_a_store :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		component_bytes:      []u8,
		axis_indices:         []u8,
		expected_coord:       f32,
		expected_translation: f32,
	}
	cases := [?]Case {
		// One explicit axis value with NO_VARIATION_INDEX.
		{
			{6, 0, 1, 0, 0x40, 0x10, 0, 0xF0, 0xFF, 0xFF, 0xFF, 0xFF},
			{0, 0}, // packed axis index 0
			0.25,
			0.0,
		},
		// An empty axis tuple consumes no deltas, even with a real index.
		{{6, 0, 1, 0, 0}, {}, 0.5, 0.0},
		// A translated component with NO_VARIATION_INDEX.
		{{0x18, 0, 1, 0xF0, 0xFF, 0xFF, 0xFF, 0xFF, 0, 7}, {}, 0.5, 7.0},
	}
	for case_ in cases {
		bytes := zeros(24)
		put_be_u32(bytes[:4], 0x00010000)
		put_be_u32(bytes[16:20], 24)
		append(&bytes, 0, 0, 0, 1, 1, 1, u8(len(case_.axis_indices)) + 1)
		append(&bytes, ..case_.axis_indices)
		glyphs_offset := u32(len(bytes))
		put_be_u32(bytes[20:24], glyphs_offset)
		append(&bytes, 0, 0, 0, 1, 1, 1, u8(len(case_.component_bytes)) + 1)
		append(&bytes, ..case_.component_bytes)
		font, font_bytes, font_ok := cjk_font(t)
		if !font_ok {
			return
		}
		defer delete(font_bytes)
		outlines, outlines_ok := test_outlines(t, &font)
		if !outlines_ok {
			return
		}
		varc, varc_ok := read_varc(t, bytes[:])
		if !varc_ok {
			return
		}
		outlines.varc = varc
		component, component_ok := first_component(t, &outlines.varc)
		if !component_ok {
			return
		}
		coords: [1]font_types.F2_Dot14
		cache := scalar_cache_make(nil)
		scratch, scratch_ok := test_scratch(t, &outlines)
		if !scratch_ok {
			return
		}
		// A stale scratch delta must not leak into the zero-delta case.
		for &delta in scratch.deltas {
			delta = 100.0
		}
		testing.expect_value(
			t,
			outlines_component_coords(
				&outlines,
				&component,
				{coord(0.5)},
				coords[:],
				&cache,
				&scratch,
				{coord(0.5)},
				nil,
			),
			Error.None,
		)
		testing.expect_value(t, coords, [1]font_types.F2_Dot14{coord(case_.expected_coord)})
		transform := component.transform
		testing.expect_value(
			t,
			apply_transform_variations(&component, {coord(0.5)}, &transform, &cache, &scratch, nil),
			Error.None,
		)
		testing.expect_value(t, transform.translate_x, case_.expected_translation)
	}
}

@(test)
port__model__glyph__outline__varc__tests__null_condition_offsets_are_unconditional :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		condition: Maybe([]u8),
		expected:  bool,
	}
	leaf := []u8{0, 1, 0, 0, 0xE0, 0, 0x20, 0} // false at 0.75
	cases := make([dynamic]Case, context.temp_allocator)
	append(
		&cases,
		Case{nil, true},
		Case{[]u8{0, 3, 1, 0, 0, 0}, true},
		Case{[]u8{0, 4, 1, 0, 0, 0}, true},
		Case{[]u8{0, 5, 0, 0, 0}, false},
	)
	for format in ([2]u8{3, 4}) {
		for null_first in ([2]bool{false, true}) {
			bytes := make([dynamic]u8, context.temp_allocator)
			append(&bytes, 0, format, 2)
			if null_first {
				append(&bytes, 0, 0, 0, 0, 0, 9)
			} else {
				append(&bytes, 0, 0, 9, 0, 0, 0)
			}
			append(&bytes, ..leaf)
			append(&cases, Case{bytes[:], format == 4})
		}
	}
	for case_ in cases {
		condition, has_condition := case_.condition.?
		expected := case_.expected
		bytes := zeros(24)
		put_be_u32(bytes[:4], 0x00010000)
		put_be_u32(bytes[12:16], 24)
		append_be_u32(&bytes, 1)
		append_be_u32(&bytes, 8 if has_condition else 0)
		if has_condition {
			append(&bytes, ..condition)
		}
		glyphs_offset := u32(len(bytes))
		put_be_u32(bytes[20:24], glyphs_offset)
		append(&bytes, 0, 0, 0, 1, 1, 1, 6, 0x80, 0x80, 0, 1, 0)
		font, font_bytes, font_ok := cjk_font(t)
		if !font_ok {
			return
		}
		defer delete(font_bytes)
		outlines, outlines_ok := test_outlines(t, &font)
		if !outlines_ok {
			return
		}
		varc, varc_ok := read_varc(t, bytes[:])
		if !varc_ok {
			return
		}
		outlines.varc = varc
		component, component_ok := first_component(t, &outlines.varc)
		if !component_ok {
			return
		}
		scratch, scratch_ok := test_scratch(t, &outlines)
		if !scratch_ok {
			return
		}
		scalar_cache := scalar_cache_make(nil)
		result, err := outlines_component_condition_met(
			&outlines,
			&component,
			{coord(0.75)},
			&scalar_cache,
			&scratch,
			nil,
		)
		testing.expect_value(t, err, Error.None)
		testing.expectf(t, result == expected, "condition %v", case_.condition)
	}
}

// A deeply nested condition tree must return an error instead of overflowing
// the stack. Regression test for the unbounded recursion in `eval_condition`.
@(test)
port__model__glyph__outline__varc__tests__eval_condition_bounds_recursion_depth :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Linear chain of Format5Negate tables: each is `format(u16 BE = 5)` +
	// `condition_offset(Offset24 BE = 5)`, so every table points 5 bytes
	// forward to the next -> an arbitrarily deep condition tree. `CHAIN_LEN`
	// is far larger than the limit, proving evaluation bails out early rather
	// than walking (and recursing into) the whole chain.
	CHAIN_LEN :: 4096
	bytes := make([dynamic]u8, 0, CHAIN_LEN * 5, context.temp_allocator)
	for _ in 0 ..< CHAIN_LEN {
		append(&bytes, 0x00, 0x05, 0x00, 0x00, 0x05)
	}
	cond, cond_err := font_read_read(Condition, Font_Data{bytes[:]})
	testing.expect_value(t, cond_err, nil)

	data, store, regions, ok := condition_eval_env(t)
	if !ok {
		return
	}
	defer delete(data)
	values := make([]f32, int(sparse_variation_region_list_region_count(&regions)), context.temp_allocator)
	cache := scalar_cache_make(values)
	deltas: [1]f64
	scratch := Scratch {
		deltas       = deltas[:],
		axis_values  = nil,
		axis_indices = nil,
		edges_left   = MAX_COMPOSITE_EDGES,
	}

	_, err := eval_condition(&cond, nil, Draw_Context_Store_Regions{&store, &regions}, &cache, &scratch)
	testing.expectf(t, err == .Limit_Exceeded, "expected RecursionLimitExceeded, got %v", err)
}

// A normal (shallow) condition tree must still evaluate correctly.
@(test)
port__model__glyph__outline__varc__tests__eval_condition_shallow_is_correct :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, store, regions, ok := condition_eval_env(t)
	if !ok {
		return
	}
	defer delete(data)
	values := make([]f32, int(sparse_variation_region_list_region_count(&regions)), context.temp_allocator)
	cache := scalar_cache_make(values)
	deltas: [1]f64
	scratch := Scratch {
		deltas       = deltas[:],
		axis_values  = nil,
		axis_indices = nil,
		edges_left   = MAX_COMPOSITE_EDGES,
	}
	store_regions := Draw_Context_Store_Regions{&store, &regions}

	// ConditionFormat1: axis 0, filter range [-1.0, 1.0].
	leaf := [8]u8{0x00, 0x01, 0x00, 0x00, 0xC0, 0x00, 0x40, 0x00}
	{
		cond, cond_err := font_read_read(Condition, Font_Data{leaf[:]})
		testing.expect_value(t, cond_err, nil)
		inside, inside_err := eval_condition(&cond, {coord(0.5)}, store_regions, &cache, &scratch)
		testing.expect_value(t, inside_err, Error.None)
		testing.expect(t, inside)
		outside, outside_err := eval_condition(&cond, {coord(1.5)}, store_regions, &cache, &scratch)
		testing.expect_value(t, outside_err, Error.None)
		testing.expect(t, !outside)
	}

	// Format5Negate wrapping the same leaf must negate the result, proving a
	// shallow nested tree still evaluates through the recursion guard.
	negate := make([dynamic]u8, context.temp_allocator)
	append(&negate, 0x00, 0x05, 0x00, 0x00, 0x05)
	append(&negate, ..leaf[:])
	cond, cond_err := font_read_read(Condition, Font_Data{negate[:]})
	testing.expect_value(t, cond_err, nil)
	negated, negated_err := eval_condition(&cond, {coord(0.5)}, store_regions, &cache, &scratch)
	testing.expect_value(t, negated_err, Error.None)
	testing.expect(t, !negated)
}

first_nested_varc_edge :: proc(outlines: ^Outlines) -> (gid: font_types.Glyph_Id, coverage_index: u32, ok: bool) {
	coverage_it := coverage_table_iter(&outlines.coverage)
	for covered in coverage_table_iter_next(&coverage_it) {
		index := coverage_table_get(&outlines.coverage, covered) or_return
		glyph, glyph_err := varc_glyph(&outlines.varc, int(index))
		if glyph_err != nil {
			return
		}
		components := varc_glyph_components(&glyph)
		for {
			component, component_err := varc_component_iter_next(&components) or_break
			if component_err != nil {
				return
			}
			// Pick an unconditional child edge so the traversal always attempts
			// to recurse for this component.
			_, child_covered := coverage_table_get(&outlines.coverage, component.gid)
			if component.condition_index == nil && component.gid != covered && child_covered {
				return covered, index, true
			}
		}
	}
	return
}

@(test)
port__model__glyph__outline__varc__tests__draw_glyph_respects_total_edge_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_bytes, font_ok := cjk_font(t)
	if !font_ok {
		return
	}
	defer delete(font_bytes)
	outlines, outlines_ok := test_outlines(t, &font)
	if !outlines_ok {
		return
	}
	root_gid, _, edge_ok := first_nested_varc_edge(&outlines)
	testing.expectf(t, edge_ok, "expected at least one VARC->VARC component edge in fixture font")
	outline, outline_ok := outlines_outline(&outlines, root_gid)
	testing.expect(t, outline_ok)
	ctx := null_context()
	layout, layout_err := outlines_layout_of(&outlines, &outline, &ctx)
	testing.expect_value(t, layout_err, Error.None)
	packed_len, packed_len_ok := layout_packed_len(&layout)
	testing.expect(t, packed_len_ok)
	buf := make([]u8, packed_len)
	defer delete(buf)
	memory, memory_ok := layout_carve(&layout, buf)
	testing.expect(t, memory_ok)
	// Budget of one edge allows entering the root glyph only; any recursive
	// component edge must be rejected as over budget.
	memory.scratch.edges_left = 1
	elements := make([dynamic]Path_Element)
	defer delete(elements)
	pen := dynamic_path_sink_make(&elements)
	result := outlines_draw_tree(&outlines, &outline, &layout, &ctx, nil, memory, &pen.path_sink)
	testing.expectf(
		t,
		result == .Limit_Exceeded,
		"expected RecursionLimitExceeded when edge budget is exhausted, got %v",
		result,
	)
}

@(test)
port__model__glyph__outline__varc__tests__measuring_respects_total_edge_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_bytes, font_ok := cjk_font(t)
	if !font_ok {
		return
	}
	defer delete(font_bytes)
	outlines, outlines_ok := test_outlines(t, &font)
	if !outlines_ok {
		return
	}
	root_gid, root_cov_idx, edge_ok := first_nested_varc_edge(&outlines)
	testing.expectf(t, edge_ok, "expected at least one VARC->VARC component edge in fixture font")
	walk := Walk {
		edges_left = MAX_COMPOSITE_EDGES,
	}
	walk.edges_left = 0
	ctx := null_context()
	leaf, err := outlines_measure(&outlines, root_gid, root_cov_idx, &ctx, &walk)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, leaf, 0)
	testing.expect_value(t, walk.edges_left, 0)
	testing.expect(t, walk.truncated)
}

@(test)
port__model__glyph__outline__varc__tests__malformed_axis_index_lists_fail_initialization :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?][]u8 {
		// Truncated offset array.
		{0, 0, 0, 2, 1, 1},
		// Fuzzer regression: over two billion entries with off_size = 0.
		{0x85, 0x85, 0x85, 0x85, 0, 0x62, 0},
		// A huge count with a valid off_size but no offsets.
		{0xFF, 0xFF, 0xFF, 0xFF, 1},
		// Invalid off_size.
		{0, 0, 0, 1, 5},
		// A backwards offset after a valid list.
		{0, 0, 0, 3, 1, 1, 2, 1, 2, 0x80},
		// An object extending past the end of the data.
		{0, 0, 0, 1, 1, 1, 3, 0x80},
	}
	for index in cases {
		// version, coverage offset, axis index lists offset
		bytes := make([dynamic]u8, 24, context.temp_allocator)
		bytes[1], bytes[7], bytes[19] = 1, 24, 28
		append(&bytes, 0, 1, 0, 0) // empty coverage
		append(&bytes, ..index)
		varc, varc_err := font_read_read(Varc, Font_Data{bytes[:]})
		if !testing.expect_value(t, varc_err, nil) {
			continue
		}
		_, err := outlines_make(varc, 1000, 0)
		_, out_of_bounds := err.(Read_Error_Out_Of_Bounds)
		testing.expectf(t, out_of_bounds, "INDEX bytes %v: %v", index, err)
	}
}

// The index scratch holds the longest list in the table, which may be
// longer than the axis count when a list repeats an axis.
@(test)
port__model__glyph__outline__varc__tests__axis_index_scratch_holds_the_longest_list :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_bytes, font_ok := cjk_font(t)
	if !font_ok {
		return
	}
	defer delete(font_bytes)
	outlines, outlines_ok := test_outlines(t, &font)
	if !outlines_ok {
		return
	}
	varc, varc_err := table_provider_varc(&font)
	testing.expect_value(t, varc_err, nil)
	index, index_err, index_some := varc_axis_indices_list(&varc)
	testing.expect(t, index_some)
	testing.expect_value(t, index_err, nil)
	lists := int(v2_index_count(&index))
	testing.expect(t, lists > 0)
	longest := 0
	for nth in 0 ..< lists {
		list, list_err := varc_axis_indices(&varc, nth)
		testing.expect_value(t, list_err, nil)
		count := 0
		it := packed_deltas_iter(&list)
		for _ in delta_run_iter_next(&it) {
			count += 1
		}
		longest = max(longest, count)
	}
	testing.expect_value(t, outlines.index_count, longest)
	// A layout whose lists are longer than its axes carves slices of the
	// list length for indices and values, and of the axis count for
	// coordinates.
	layout := Layout {
		depth        = 2,
		axis_count   = 2,
		index_count  = 5,
		region_count = 3,
		leaf         = 0,
	}
	packed_len, packed_len_ok := layout_packed_len(&layout)
	testing.expect(t, packed_len_ok)
	buf := make([]u8, packed_len)
	defer delete(buf)
	memory, memory_ok := layout_carve(&layout, buf)
	testing.expect(t, memory_ok)
	testing.expect_value(t, len(memory.scratch.axis_indices), 5)
	testing.expect_value(t, len(memory.scratch.axis_values), 5)
	testing.expect_value(t, len(memory.scratch.deltas), TRANSFORM_FIELD_COUNT)
	testing.expect_value(t, len(memory.font_coords), 2)
	testing.expect_value(t, len(memory.coords), 4)
}

// Making an outline reads only the coverage. The tree is measured the
// first time its memory is needed, once, and a clone keeps the result.
@(test)
port__model__glyph__outline__varc__tests__the_tree_is_measured_on_first_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_bytes, font_ok := cjk_font(t)
	if !font_ok {
		return
	}
	defer delete(font_bytes)
	outlines, outlines_ok := test_outlines(t, &font)
	if !outlines_ok {
		return
	}
	root_gid, _, edge_ok := first_nested_varc_edge(&outlines)
	testing.expect(t, edge_ok)
	outline, outline_ok := outlines_outline(&outlines, root_gid)
	testing.expect(t, outline_ok)
	testing.expect_value(t, sync.atomic_load_explicit(&outline.measured.state, .Relaxed), MEASURED_UNMEASURED)
	ctx := null_context()
	size := outlines_required_memory_size(&outlines, &outline, &ctx)
	testing.expect(t, size > 0)
	state := sync.atomic_load_explicit(&outline.measured.state, .Relaxed)
	testing.expect_value(t, state & 3, MEASURED_MEASURED)
	copy_ := outline_clone(&outline)
	testing.expect_value(t, sync.atomic_load_explicit(&copy_.measured.state, .Relaxed), state)
	testing.expect_value(t, outlines_required_memory_size(&outlines, &copy_, &ctx), size)
	// A glyph the table does not cover has no outline.
	maxp, maxp_err := table_provider_maxp(&font)
	testing.expect_value(t, maxp_err, nil)
	uncovered: font_types.Glyph_Id
	found := false
	for gid in 0 ..< u32(maxp_num_glyphs(&maxp)) {
		if !outlines_covers(&outlines, font_types.Glyph_Id(gid)) {
			uncovered, found = font_types.Glyph_Id(gid), true
			break
		}
	}
	testing.expect(t, found)
	_, uncovered_ok := outlines_outline(&outlines, uncovered)
	testing.expect(t, !uncovered_ok)
}

// Gives each leaf a size in bytes equal to its glyph id, so the
// largest is known.
leaf_sizes :: proc() -> Varc_Context {
	return Varc_Context{vtable = &leaf_sizes_vtable}
}

@(rodata)
leaf_sizes_vtable := Varc_Context_VTable {
	coords = proc(self: ^Varc_Context) -> []font_types.F2_Dot14 {
		return nil
	},
	draw_glyph = proc(
		self: ^Varc_Context,
		_glyph: font_types.Glyph_Id,
		_coords: []font_types.F2_Dot14,
		_ppem: Maybe(f32),
		_buf: []u8,
		_pen: ^Path_Sink,
	) -> Error {
		return .None
	},
	glyph_buffer_size = proc(self: ^Varc_Context, glyph: font_types.Glyph_Id) -> int {
		return int(glyph)
	},
}

@(test)
port__model__glyph__outline__varc__tests__the_layout_counts_the_nesting_and_the_largest_leaf :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_bytes, font_ok := cjk_font(t)
	if !font_ok {
		return
	}
	defer delete(font_bytes)
	outlines, outlines_ok := test_outlines(t, &font)
	if !outlines_ok {
		return
	}
	root_gid, _, edge_ok := first_nested_varc_edge(&outlines)
	testing.expect(t, edge_ok)
	outline, outline_ok := outlines_outline(&outlines, root_gid)
	testing.expect(t, outline_ok)
	ctx := leaf_sizes()
	layout, layout_err := outlines_layout_of(&outlines, &outline, &ctx)
	if !testing.expect_value(t, layout_err, Error.None) {
		return
	}
	testing.expectf(t, layout.depth >= 2, "a nested composite is two levels deep")
	testing.expect_value(t, layout.axis_count, outlines.axis_count)
	testing.expect_value(t, layout.index_count, outlines.index_count)
	testing.expect_value(t, layout.region_count, outlines_region_count(&outlines))
	testing.expect(t, layout.leaf > 0)
	// The block carves at exactly its stated size and not one byte short
	// of the leaf.
	packed_len, packed_len_ok := layout_packed_len(&layout)
	if !testing.expect(t, packed_len_ok) {
		return
	}
	buf := make([]u8, packed_len)
	defer delete(buf)
	_, carved := layout_carve(&layout, buf)
	testing.expect(t, carved)
	short := make([]u8, packed_len - layout.leaf - 1)
	defer delete(short)
	_, short_carved := layout_carve(&layout, short)
	testing.expect(t, !short_carved)
	// More regions than memory can hold is refused rather than wrapped.
	huge := layout
	huge.region_count = max(int)
	_, huge_ok := layout_packed_len(&huge)
	testing.expect(t, !huge_ok)
}

// The captures of `varc_over_base`'s table function.
Varc_Over_Base_Env :: struct {
	varc: []u8, // Borrowed: valid while the font lives.
	base: []u8, // Borrowed: valid while the font lives.
}

// The tests' table function: `varc` as the `VARC` table, over the other
// tables of the font file `base`. Both are borrowed, and must outlive the
// font made from it.
varc_over_base :: proc(varc: []u8, base: []u8) -> Source {
	return source_from_arc(
		support.arc_closure_create(
			Varc_Over_Base_Env{varc = varc, base = base},
			Table_Fn(proc(env: rawptr, tag: font_types.Tag) -> (blob: Blob, ok: bool) {
					self := (^Varc_Over_Base_Env)(env)
					if tag == (font_types.Tag{'V', 'A', 'R', 'C'}) {
						return blob_copy(self.varc), true
					}
					base, base_err := font_ref_make(self.base)
					if base_err != nil {
						return {}, false
					}
					data := font_ref_table_data(&base, tag) or_return
					return blob_copy(data.bytes), true
				}),
		),
	)
}

// A blob that owns a copy of `data`.
blob_copy :: proc(data: []u8) -> Blob {
	bytes := make([dynamic]u8, len(data))
	copy(bytes[:], data)
	return blob_from_dynamic(bytes)
}

// Every component reference counts against the edge limit, leaves
// included, so a flat composite with too many components is refused
// before anything is drawn.
@(test)
port__model__glyph__outline__varc__tests__leaf_components_count_against_the_edge_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := MAX_COMPOSITE_EDGES + 1
	varc := zeros(24)
	put_be_u32(varc[:4], 0x00010000)
	put_be_u32(varc[4:8], 24)
	// Coverage of glyph 0 alone.
	append(&varc, 0, 1, 0, 1, 0, 0)
	offset := u32(len(varc))
	put_be_u32(varc[20:24], offset)
	// One CFF2 INDEX entry with 32 bit offsets.
	append_be_u32(&varc, 1)
	append(&varc, 4)
	append_be_u32(&varc, 1)
	append_be_u32(&varc, u32(count * 3 + 1))
	for _ in 0 ..< count {
		// No flags, glyph 1.
		append(&varc, 0, 0, 1)
	}
	base, base_ok := read_testdata(t, MATERIAL_SYMBOLS_SUBSET)
	if !base_ok {
		return
	}
	defer delete(base)
	font, font_ok := font_make(varc_over_base(varc[:], base), 0)
	if !testing.expect(t, font_ok) {
		return
	}
	defer font_destroy(&font)
	glyphs := font_outline_glyphs(&font)
	outline, outline_ok := outline_glyphs_get(&glyphs, font_types.Glyph_Id(0))
	if !testing.expect(t, outline_ok) {
		return
	}
	testing.expect_value(t, outline_glyph_source(&outline), Outline_Source.Varc)
	testing.expect_value(t, outline_glyph_required_memory_size(&outline), 0)
	path := make([dynamic]Path_Element)
	defer delete(path)
	sink := dynamic_path_sink_make(&path)
	options: Draw_Options
	_, err := outline_glyph_draw(&outline, &options, Draw_Memory_Scratch{}, &sink.path_sink)
	testing.expect_value(t, err, Error.Limit_Exceeded)
	testing.expect_value(t, len(path), 0)
}

// The path of `glyph`, in temp memory.
draw_path :: proc(t: ^testing.T, font: ^Font, glyph: u8, loc := #caller_location) -> []Path_Element {
	path := make([dynamic]Path_Element, context.temp_allocator)
	glyphs := font_outline_glyphs(font)
	outline, outline_ok := outline_glyphs_get(&glyphs, font_types.Glyph_Id(u32(glyph)))
	if !testing.expect(t, outline_ok, loc = loc) {
		return nil
	}
	sink := dynamic_path_sink_make(&path)
	options: Draw_Options
	_, err := outline_glyph_draw(&outline, &options, Draw_Memory_Scratch{}, &sink.path_sink)
	testing.expect_value(t, err, Error.None, loc = loc)
	return path[:]
}

// A component that leads back to a glyph being drawn closes a cycle and
// draws nothing; the glyph's other components still draw.
@(test)
port__model__glyph__outline__varc__tests__a_cycle_draws_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	LEAF :: u8(2)
	varc := zeros(24)
	put_be_u32(varc[:4], 0x00010000)
	put_be_u32(varc[4:8], 24)
	// Coverage of glyphs 1 and 3, which have outlines of their own.
	append(&varc, 0, 1, 0, 2, 0, 1, 0, 3)
	offset := u32(len(varc))
	put_be_u32(varc[20:24], offset)
	// Glyph 1 uses glyph 3, which uses glyph 1 and the leaf. Each
	// component has no flags and a 16 bit glyph.
	records := [2][]u8{{0, 0, 3}, {0, 0, 1, 0, 0, LEAF}}
	append_be_u32(&varc, 2)
	append(&varc, 4)
	end := u32(1)
	append_be_u32(&varc, end)
	for record in records {
		end += u32(len(record))
		append_be_u32(&varc, end)
	}
	for record in records {
		append(&varc, ..record)
	}
	base_bytes, base_ok := read_testdata(t, MATERIAL_SYMBOLS_SUBSET)
	if !base_ok {
		return
	}
	defer delete(base_bytes)
	base, base_font_ok := font_make(source_from_blob(Blob(base_bytes)), 0)
	if !testing.expect(t, base_font_ok) {
		return
	}
	defer font_destroy(&base)
	leaf := draw_path(t, &base, LEAF)
	testing.expect(t, len(leaf) != 0)
	testing.expect(t, len(draw_path(t, &base, 1)) != 0)
	font, font_ok := font_make(varc_over_base(varc[:], base_bytes), 0)
	if !testing.expect(t, font_ok) {
		return
	}
	defer font_destroy(&font)
	composite := draw_path(t, &font, 1)
	testing.expect_value(t, len(composite), len(leaf))
	for element, i in composite {
		testing.expect(t, i < len(leaf) && element == leaf[i])
	}
}

// ---------------------------------------------------------------------------
// Goldens: testdata/model-varc-01, written by the oracle.
// ---------------------------------------------------------------------------

// A font whose composites are dumped: the name of the golden, and the file
// under `testdata/`.
Golden_Font :: struct {
	name: string,
	rel:  string,
}

@(rodata)
fonts := [?]Golden_Font {
	{"varc-6868.ttf", "model-varc-01/fonts/varc-6868.ttf"},
	{"varc-ac00-ac01.ttf", "model-varc-01/fonts/varc-ac00-ac01.ttf"},
	{"varc-ac01-conditional.ttf", "model-varc-01/fonts/varc-ac01-conditional.ttf"},
	{"varc-delta-precision.ttf", "model-varc-01/fonts/varc-delta-precision.ttf"},
	{"varc-static-gvar.ttf", "model-varc-01/fonts/varc-static-gvar.ttf"},
	{"synth-varc-cjk.ttf", "varc-01/synth-varc-cjk.ttf"},
	{"synth-varc-conditionals.ttf", "varc-01/synth-varc-conditionals.ttf"},
	{"synth-varc-edges.ttf", "varc-01/synth-varc-edges.ttf"},
	{"synth-varc-empty.ttf", "varc-01/synth-varc-empty.ttf"},
	{"synth-varc-null.ttf", "varc-01/synth-varc-null.ttf"},
	{"synth-varc-cff2-axes.otf", "model-varc-01/fonts/synth-varc-cff2-axes.otf"},
	{"synth-varc-gvar-extended-axes.ttf", "model-varc-01/fonts/synth-varc-gvar-extended-axes.ttf"},
	{"synth-varc-cid.otf", "model-varc-01/fonts/synth-varc-cid.otf"},
}

// The locations a font of `axes` axes is drawn at, in temp memory: its
// default, then, with axes, every axis at 0.5, 1 and -1, and a mix.
golden_locations :: proc(axes: int) -> [][]font_types.F2_Dot14 {
	out := make([dynamic][]font_types.F2_Dot14, context.temp_allocator)
	append(&out, []font_types.F2_Dot14{})
	if axes != 0 {
		for bits in ([3]i16{8192, 16384, -16384}) {
			coords := make([]font_types.F2_Dot14, axes, context.temp_allocator)
			for &c in coords {
				c = font_types.F2_Dot14(bits)
			}
			append(&out, coords)
		}
		mix := [7]i16{4915, -11469, 8192, -8192, 12288, 0, 16383}
		coords := make([]font_types.F2_Dot14, axes, context.temp_allocator)
		for &c, i in coords {
			c = font_types.F2_Dot14(mix[i % len(mix)])
		}
		append(&out, coords)
	}
	return out[:]
}

// Every composite of `font`, or its glyph `only`, at each location.
dump_varc_font :: proc(t: ^testing.T, d: ^Golden_Dump, font: ^Font, only: Maybe(u32)) {
	axes := int(axes_len(font_axes(font)))
	path, buffer_path: [dynamic]Path_Element
	path.allocator, buffer_path.allocator = context.allocator, context.allocator
	defer delete(path)
	defer delete(buffer_path)
	ppems := [3]Maybe(f32){nil, 16.0, 37.5}
	for coords, i in golden_locations(axes) {
		instance := instance_builder_build(instance_builder_normalized_coords(font_instance_builder(font), coords))
		defer font_destroy(&instance)
		glyphs := font_outline_glyphs(&instance)
		golden_line(d, "location %d source=%s", i, source_text(outline_glyphs_source(&glyphs)))
		for gid in 0 ..< outline_glyphs_len(&glyphs) {
			if only_gid, ok := only.?; ok && only_gid != gid {
				continue
			}
			glyph := outline_glyphs_get(&glyphs, font_types.Glyph_Id(gid)) or_continue
			varc, is_varc := &glyph.(Outline_Varc_Glyph)
			if !is_varc {
				continue
			}
			size := outline_glyph_required_memory_size(&glyph)
			testing.expect_value(t, outline_varc_glyph_required_memory_size(varc), size)
			// A copy keeps the measured size.
			copy_ := outline_varc_glyph_clone(varc)
			testing.expect_value(t, outline_varc_glyph_required_memory_size(&copy_), size)
			golden_line(d, "glyph %d size=%d", u32(varc.outline.glyph), size)
			units_err := Error.None
			for label, ppem_index in ([3]string{"units", "16", "37.5"}) {
				ppem := ppems[ppem_index]
				err := draw_golden(t, &glyph, ppem, Draw_Memory_Scratch{}, &path)
				if ppem_index == 0 {
					units_err = err
				}
				fmt.sbprintf(&d.text, "  %s %s ", label, result_text(err))
				write_path(&d.text, path[:], ppem == nil)
				strings.write_byte(&d.text, '\n')
			}
			extents, extents_err := outline_glyph_extents(&glyph)
			if extents_err == .None {
				strings.write_string(&d.text, "  extents ")
				write_bits(&d.text, extents.x_bearing)
				strings.write_byte(&d.text, ',')
				write_bits(&d.text, extents.y_bearing)
				strings.write_byte(&d.text, ',')
				write_bits(&d.text, extents.width)
				strings.write_byte(&d.text, ',')
				write_bits(&d.text, extents.height)
				strings.write_byte(&d.text, '\n')
			} else {
				golden_line(d, "  extents %s", result_text(extents_err))
			}
			if size != 0 {
				testing.expect_value(t, draw_golden(t, &glyph, nil, Draw_Memory_Scratch{}, &path), units_err)
				dump_buffers(t, d, &glyph, size, units_err, path[:], &buffer_path)
			}
		}
	}
}

// Draws into the caller's memory: at three alignments, the size less the
// eight bytes `layout_packed_len` allows for alignment plus the padding that
// alignment needs, which is exactly enough, and one byte less, which is
// refused. Whether each draw is the one with scratch memory, or its result.
dump_buffers :: proc(
	t: ^testing.T,
	d: ^Golden_Dump,
	glyph: ^Outline_Glyph,
	size: int,
	want_err: Error,
	want_path: []Path_Element,
	path: ^[dynamic]Path_Element,
) {
	strings.write_string(&d.text, "  buffers ")
	words := make([]u64, size / 8 + 3)
	defer delete(words)
	bytes := slice.reinterpret([]u8, words)
	for shift in ([3]int{0, 1, 7}) {
		enough := size - 8 + (8 - shift) % 8
		for len_ in ([2]int{enough, enough - 1}) {
			slice.fill(words, 0xAAAA_AAAA_AAAA_AAAA)
			err := draw_golden(t, glyph, nil, Draw_Memory(bytes[shift:shift + len_]), path)
			if err == want_err && same_path(path[:], want_path) {
				strings.write_string(&d.text, "same")
			} else {
				fmt.sbprintf(&d.text, "%s n=%d", result_text(err), len(path))
			}
			strings.write_string(&d.text, ", ")
		}
	}
	err := draw_golden(t, glyph, nil, Draw_Memory([]u8{}), path)
	fmt.sbprintf(&d.text, "%s n=%d\n", result_text(err), len(path))
}

// Draws `glyph` into `path`, emptied first: the result, and the commands
// sent before it returned.
draw_golden :: proc(
	t: ^testing.T,
	glyph: ^Outline_Glyph,
	ppem: Maybe(f32),
	memory: Draw_Memory,
	path: ^[dynamic]Path_Element,
	loc := #caller_location,
) -> Error {
	clear(path)
	sink := dynamic_path_sink_make(path)
	options := Draw_Options {
		ppem = ppem,
	}
	metrics, err := outline_glyph_draw(glyph, &options, memory, &sink.path_sink)
	if err == .None {
		testing.expect_value(t, metrics, DRAWN_METRICS_DEFAULT, loc = loc)
	}
	return err
}

// A draw's result as the oracle writes it.
result_text :: proc(err: Error) -> string {
	if err == .None {
		return "Ok"
	}
	return fmt.tprintf("Err(%s)", error_text(err))
}

source_text :: proc(source: Maybe(Outline_Source)) -> string {
	value, ok := source.?
	if !ok {
		return "None"
	}
	switch value {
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
	return {}
}

// A float as its bits in eight lowercase hex digits, every NaN as `NaN`.
write_bits :: proc(b: ^strings.Builder, v: f32) {
	if v != v {
		strings.write_string(b, "NaN")
		return
	}
	HEX := "0123456789abcdef"
	bits := transmute(u32)v
	digits: [8]u8
	for &digit, i in digits {
		digit = HEX[(bits >> uint(28 - 4 * i)) & 0xF]
	}
	strings.write_bytes(b, digits[:])
}

write_points :: proc(b: ^strings.Builder, command: u8, values: []f32) {
	strings.write_byte(b, command)
	for v, i in values {
		if i != 0 {
			strings.write_byte(b, ',')
		}
		write_bits(b, v)
	}
}

write_element :: proc(b: ^strings.Builder, element: Path_Element) {
	switch e in element {
	case Path_Element_Move_To:
		write_points(b, 'M', {e.x, e.y})
	case Path_Element_Line_To:
		write_points(b, 'L', {e.x, e.y})
	case Path_Element_Quad_To:
		write_points(b, 'Q', {e.cx0, e.cy0, e.x, e.y})
	case Path_Element_Curve_To:
		write_points(b, 'C', {e.cx0, e.cy0, e.cx1, e.cy1, e.x, e.y})
	case Path_Element_Close:
		strings.write_byte(b, 'Z')
	}
}

// The number of commands, then the commands themselves when `spell` and
// there are at most 24, else the FNV-1a 64 of their text.
write_path :: proc(b: ^strings.Builder, path: []Path_Element, spell: bool) {
	fmt.sbprintf(b, "n=%d ", len(path))
	if spell && len(path) <= 24 {
		for element, i in path {
			if i != 0 {
				strings.write_byte(b, ' ')
			}
			write_element(b, element)
		}
		return
	}
	hash := u64(0xcbf2_9ce4_8422_2325)
	storage: [128]u8
	element_text := strings.builder_from_bytes(storage[:])
	for element, i in path {
		strings.builder_reset(&element_text)
		if i != 0 {
			strings.write_byte(&element_text, ' ')
		}
		write_element(&element_text, element)
		for byte_ in element_text.buf {
			hash = (hash ~ u64(byte_)) * 0x0000_0100_0000_01b3
		}
	}
	fmt.sbprintf(b, "fnv=%016x", hash)
}

// Whether two paths are the same commands, their floats equal bit by bit and
// every NaN equal to every NaN.
same_path :: proc(a, b: []Path_Element) -> bool {
	if len(a) != len(b) {
		return false
	}
	storage_a, storage_b: [128]u8
	text_a := strings.builder_from_bytes(storage_a[:])
	text_b := strings.builder_from_bytes(storage_b[:])
	for element, i in a {
		strings.builder_reset(&text_a)
		strings.builder_reset(&text_b)
		write_element(&text_a, element)
		write_element(&text_b, b[i])
		if strings.to_string(text_a) != strings.to_string(text_b) {
			return false
		}
	}
	return true
}

@(test)
port__model__glyph__outline__varc__fonts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in fonts {
		data := read_testdata(t, entry.rel) or_continue
		defer delete(data)
		font, font_ok := font_make(source_from_blob(Blob(data)), 0)
		if !testing.expectf(t, font_ok, "%s: not a font", entry.name) {
			continue
		}
		defer font_destroy(&font)
		d := golden_dump_make()
		defer golden_dump_destroy(&d)
		dump_varc_font(t, &d, &font, nil)
		golden_expect(t, fmt.tprintf("model-varc-01/%s.model-varc.txt", entry.name), strings.to_string(d.text))
	}
}

// The composite glyph 0 of each table of cases.bin over the other tables of
// a base font, whose glyphs are its leaves.
cases_match_read_fonts :: proc(t: ^testing.T, name: string, base: []u8, loc := #caller_location) {
	cases, cases_ok := read_testdata(t, "model-varc-01/cases.bin", loc)
	if !cases_ok {
		return
	}
	defer delete(cases)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	take_u32 :: proc(rest: ^[]u8) -> int {
		b := rest^
		rest^ = b[4:]
		return int(u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3]))
	}
	rest := cases
	count := take_u32(&rest)
	for _ in 0 ..< count {
		name_len := int(rest[0])
		golden_line(&d, "case %s", string(rest[1:][:name_len]))
		rest = rest[1 + name_len:]
		varc_len := take_u32(&rest)
		font, font_ok := font_make(varc_over_base(rest[:varc_len], base), 0)
		rest = rest[varc_len:]
		if !testing.expect(t, font_ok, loc = loc) {
			return
		}
		defer font_destroy(&font)
		dump_varc_font(t, &d, &font, 0)
	}
	testing.expect_value(t, len(rest), 0, loc = loc)
	golden_expect(t, fmt.tprintf("model-varc-01/cases.%s.model-varc.txt", name), strings.to_string(d.text), loc)
}

// Leaves from `glyf`, in a font without axes.
@(test)
port__model__glyph__outline__varc__cases_match_read_fonts__glyf :: proc(t: ^testing.T) {
	testkit.begin(t)
	base, base_ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/fraction.ttf")
	if !base_ok {
		return
	}
	defer delete(base)
	cases_match_read_fonts(t, "fraction", base)
}

// Leaves from `glyf` with `gvar`, over four axes.
@(test)
port__model__glyph__outline__varc__cases_match_read_fonts__gvar :: proc(t: ^testing.T) {
	testkit.begin(t)
	base, base_ok := read_testdata(t, MATERIAL_SYMBOLS_SUBSET)
	if !base_ok {
		return
	}
	defer delete(base)
	cases_match_read_fonts(t, "material_symbols_subset", base)
}

// Leaves from `CFF2`, over one axis.
@(test)
port__model__glyph__outline__varc__cases_match_read_fonts__cff2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	base, base_ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/cjk-vf.otf")
	if !base_ok {
		return
	}
	defer delete(base)
	cases_match_read_fonts(t, "cjk-vf", base)
}

// Leaves from a CID-keyed `CFF`, in a font without axes.
@(test)
port__model__glyph__outline__varc__cases_match_read_fonts__cff :: proc(t: ^testing.T) {
	testkit.begin(t)
	base, base_ok := read_testdata(t, "cff-02/NotoSansJP-Regular.subset.otf")
	if !base_ok {
		return
	}
	defer delete(base)
	cases_match_read_fonts(t, "NotoSansJP-Regular.subset", base)
}

// Fonts whose mutants (`golden_expect_mutants`) are dumped.
@(rodata)
mutant_fonts := [?]string {
	"model-varc-01/fonts/varc-ac01-conditional.ttf",
	"model-varc-01/fonts/varc-ac00-ac01.ttf",
	"model-varc-01/fonts/varc-delta-precision.ttf",
	"model-varc-01/fonts/synth-varc-cff2-axes.otf",
	"model-varc-01/fonts/synth-varc-cid.otf",
	"varc-01/synth-varc-cjk.ttf",
}

// Fonts with a few bytes overwritten, or cut short, read the same way.
@(test)
port__model__glyph__outline__varc__mutants_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_expect_mutants(t, "model-varc-01", mutant_fonts[:], 48, proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
		font, ok := font_make(source_from_blob(Blob(data)), 0)
		if !ok {
			golden_line(d, "none")
			return
		}
		defer font_destroy(&font)
		dump_varc_font(t, d, &font, nil)
	})
}
