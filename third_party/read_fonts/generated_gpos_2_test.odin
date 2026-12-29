#+test
#+private file
package mln_third_party_read_fonts

// `testdata/gpos-02/spec-<name>.bin` rebuild the GPOS examples 7 to 9 of the
// OpenType spec. The oracle that wrote them checked the assertions of the tests
// that read them.
//
// The golden tests check the mark attachment and extension subtables and
// `position_lookup_subtables`: the oracle wrote what it reads from the corpus's
// 'GPOS' tables and from synthesized ones, and these tests build the same text
// (testdata/gpos-02/README.md).

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Reads one of the spec's example subtables.
read_spec :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(fmt.tprintf("testdata/gpos-02/spec-%s.bin", name))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// Counts every item, read or not.
iter_count :: proc(array: ^Computed_Array($T, $A)) -> int {
	n := 0
	it := computed_array_iter(array)
	for _ in computed_array_iter_next(&it) {
		n += 1
	}
	return n
}

// ---- defaults ----

@(test)
port__tables__gpos__tests__default_for_generics :: proc(t: ^testing.T) {
	testkit.begin(t)
	ext := gpos_extension_subtable_default()
	inner, is_single := ext.(Extension_Pos_Format1(Single_Pos))
	if !is_single {
		testing.fail_now(t, "this is quite bad")
	}

	// This is invalid, but the extension's default is the first variant of the
	// union anyway.
	testing.expect_value(t, extension_pos_format1_extension_lookup_type(&inner), 0)

	sub, err := extension_pos_format1_extension(&inner)
	if err != nil {
		sub = single_pos_default()
	}
	if _, is_format1 := sub.(Single_Pos_Format1); !is_format1 {
		testing.fail_now(t, "unexpected")
	}
}

// ---- the spec's examples ----

@(test)
port__tables__gpos__spec_tests__markbaseposformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-7-markbaseposformat1-subtable
	raw, read_ok := read_spec(t, "markbaseposformat1")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Mark_Base_Pos_Format1, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	base_array, base_array_err := mark_base_pos_format1_base_array(&table)
	if !testing.expect_value(t, base_array_err, nil) {
		return
	}
	records := base_array_base_records(&base_array)
	testing.expect_value(t, iter_count(&records), 1)
	record, record_err := computed_array_get(&records, 0)
	if !testing.expect_value(t, record_err, nil) {
		return
	}
	if !testing.expect_value(t, len(record.base_anchor_offsets), 2) {
		return
	}
	anchor1, anchor1_err, anchor1_some := nullable_resolve(
		font_types.big_endian_get(record.base_anchor_offsets[1]),
		Anchor_Format1,
		base_array_offset_data(&base_array),
	)
	if !testing.expect(t, anchor1_some) || !testing.expect_value(t, anchor1_err, nil) {
		return
	}
	testing.expect_value(t, anchor_format1_x_coordinate(&anchor1), 830)
}

@(test)
port__tables__gpos__spec_tests__markligposformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-8-markligposformat1-subtable
	raw, read_ok := read_spec(t, "markligposformat1")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Mark_Lig_Pos_Format1, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	lig_array, lig_array_err := mark_lig_pos_format1_ligature_array(&table)
	if !testing.expect_value(t, lig_array_err, nil) {
		return
	}
	testing.expect_value(t, ligature_array_ligature_count(&lig_array), 1)
	attaches := ligature_array_ligature_attaches(&lig_array)
	lig_attach, lig_attach_err := array_of_offsets_get(&attaches, 0)
	if !testing.expect_value(t, lig_attach_err, nil) {
		return
	}
	testing.expect_value(t, ligature_attach_component_count(&lig_attach), 3)
	// The third component record.
	records := ligature_attach_component_records(&lig_attach)
	it := computed_array_iter(&records)
	comp_record: Component_Record
	comp_err: Read_Error
	comp_ok: bool
	for _ in 0 ..< 3 {
		comp_record, comp_err, comp_ok = computed_array_iter_next(&it)
	}
	if !testing.expect(t, comp_ok) || !testing.expect_value(t, comp_err, nil) {
		return
	}
	if !testing.expect_value(t, len(comp_record.ligature_anchor_offsets), 2) {
		return
	}
	testing.expect(t, font_types.nullable_is_null(font_types.big_endian_get(comp_record.ligature_anchor_offsets[0])))
	testing.expect(t, font_types.nullable_is_null(font_types.big_endian_get(comp_record.ligature_anchor_offsets[1])))
}

@(test)
port__tables__gpos__spec_tests__markmarkposformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-9-markmarkposformat1-subtable
	raw, read_ok := read_spec(t, "markmarkposformat1")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Mark_Mark_Pos_Format1, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, mark_mark_pos_format1_mark_class_count(&table), 1)
	mark2array, mark2array_err := mark_mark_pos_format1_mark2_array(&table)
	if !testing.expect_value(t, mark2array_err, nil) {
		return
	}
	testing.expect_value(t, mark2_array_mark2_count(&mark2array), 1)
	records := mark2_array_mark2_records(&mark2array)
	testing.expect_value(t, iter_count(&records), 1)
	record, record_err := computed_array_get(&records, 0)
	if !testing.expect_value(t, record_err, nil) {
		return
	}
	if !testing.expect_value(t, len(record.mark2_anchor_offsets), 1) {
		return
	}
	anchor_off := font_types.big_endian_get(record.mark2_anchor_offsets[0])
	anchor, anchor_err, anchor_some := nullable_resolve(
		anchor_off,
		Anchor_Format1,
		mark2_array_offset_data(&mark2array),
	)
	if !testing.expect(t, anchor_some) || !testing.expect_value(t, anchor_err, nil) {
		return
	}
	testing.expect_value(t, anchor_format1_x_coordinate(&anchor), 221)
	testing.expect_value(t, anchor_format1_y_coordinate(&anchor), 301)
}

// ---- golden tests: text of values ----

error_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

rg :: proc(r: Range(int)) -> string {
	return fmt.tprintf("%d..%d", r.start, r.end)
}

// The context anchors are read in: the GDEF item variation store and the
// locations a VariationIndex is evaluated at.
Ctx :: struct {
	ivs:     Item_Variation_Store,
	has_ivs: bool,
	coords:  [3][]font_types.F2_Dot14,
}

ctx_make :: proc(ivs: Item_Variation_Store, has_ivs: bool) -> Ctx {
	ctx := Ctx {
		ivs     = ivs,
		has_ivs = has_ivs,
	}
	axis_count := 0
	if has_ivs {
		if list, err := item_variation_store_variation_region_list(&ctx.ivs); err == nil {
			axis_count = int(variation_region_list_axis_count(&list))
		}
	}
	for v, i in ([3]i16{-0x4000, 0x2000, 0x4000}) {
		coords := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
		for &c in coords {
			c = font_types.F2_Dot14(v)
		}
		ctx.coords[i] = coords
	}
	return ctx
}

dev_text :: proc(ctx: ^Ctx, value: Device_Or_Variation_Index, err: Read_Error, ok: bool) -> string {
	if !ok {
		return "-"
	}
	if err != nil {
		return fmt.tprintf("err(%s)", error_text(err))
	}
	value := value
	switch &v in value {
	case Device:
		raw, _ := font_data_read_at(device_offset_data(&v), u16, 4)
		return fmt.tprintf(
			"dev(%d,%d,%d,%d,%d)",
			device_start_size(&v),
			device_end_size(&v),
			raw,
			len(device_delta_value(&v)),
			device_delta_for_ppem(&v, 24),
		)
	case Variation_Index:
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(
			&b,
			"var(%d,%d",
			variation_index_delta_set_outer_index(&v),
			variation_index_delta_set_inner_index(&v),
		)
		if ctx.has_ivs {
			index := Delta_Set_Index {
				outer = variation_index_delta_set_outer_index(&v),
				inner = variation_index_delta_set_inner_index(&v),
			}
			for coords in ctx.coords {
				if delta, in_store := item_variation_store_compute_delta(&ctx.ivs, index, coords); in_store {
					fmt.sbprintf(&b, ",%d", i64(delta))
				} else {
					strings.write_string(&b, ",none")
				}
			}
		}
		strings.write_byte(&b, ')')
		return strings.to_string(b)
	}
	return ""
}

anchor_text :: proc(ctx: ^Ctx, a: Anchor_Table, err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	a := a
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&b,
		"a%d %d %d min %s",
		anchor_table_anchor_format(&a),
		anchor_table_x_coordinate(&a),
		anchor_table_y_coordinate(&a),
		rg(anchor_table_min_byte_range(&a)),
	)
	if f, ok := &a.(Anchor_Format2); ok {
		fmt.sbprintf(&b, " point %d", anchor_format2_anchor_point(f))
	}
	x, x_err, has_x := anchor_table_x_device(&a)
	y, y_err, has_y := anchor_table_y_device(&a)
	fmt.sbprintf(&b, " xdev %s ydev %s", dev_text(ctx, x, x_err, has_x), dev_text(ctx, y, y_err, has_y))
	return strings.to_string(b)
}

opt_anchor_text :: proc(ctx: ^Ctx, a: Anchor_Table, err: Read_Error, ok: bool) -> string {
	if !ok {
		return "null"
	}
	return anchor_text(ctx, a, err)
}

cov_text :: proc(c_: Coverage_Table, err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	c_ := c_
	return fmt.tprintf(
		"format %d population %d min %s",
		coverage_table_coverage_format(&c_),
		coverage_table_population(&c_),
		rg(coverage_table_min_byte_range(&c_)),
	)
}

get_text :: proc(err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	return "ok"
}

hex_text :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for byte_ in bytes_ {
		fmt.sbprintf(&b, "%02x", byte_)
	}
	return strings.to_string(b)
}

// ---- anchor arrays ----

// An anchor offset's value, at either width.
offset_to_u32 :: proc {
	font_types.offset16_to_u32,
	font_types.offset24_to_u32,
}

// The anchor offsets of one base, component or mark2 record: each offset
// and the anchor it resolves to, then the anchor one past the end.
dump_anchor_offsets :: proc(
	d: ^Golden_Dump,
	ctx: ^Ctx,
	label: string,
	offsets: []font_types.Big_Endian(font_types.Nullable($O)),
	anchors: Array_Of_Nullable_Offsets(Anchor_Table, O, struct {}),
) {
	anchors := anchors
	n := array_of_nullable_offsets_len(&anchors)
	golden_line(d, "%s anchors %d len %d", label, len(offsets), n)
	for raw, k in offsets {
		off := font_types.big_endian_get(raw)
		a, err, ok := array_of_nullable_offsets_get(&anchors, k)
		golden_line(
			d,
			"%s.%d %d null %v %s",
			label,
			k,
			offset_to_u32(off.offset),
			font_types.nullable_is_null(off),
			opt_anchor_text(ctx, a, err, ok),
		)
	}
	{
		a, err, ok := array_of_nullable_offsets_get(&anchors, n)
		golden_line(d, "%s get_end %s", label, opt_anchor_text(ctx, a, err, ok))
	}
	some_count, none_count := 0, 0
	it := array_of_nullable_offsets_iter(&anchors)
	for {
		_, _, ok := array_of_nullable_offsets_iter_next(&it) or_break
		if ok {
			some_count += 1
		} else {
			none_count += 1
		}
	}
	golden_line(d, "%s iter some %d none %d", label, some_count, none_count)
}

// A computed array of anchor records (`Base_Array`, `Ligature_Attach`,
// `Mark2_Array` and their 24-bit forms), each record's anchors resolved
// against `data`.
dump_anchor_records :: proc(
	d: ^Golden_Dump,
	ctx: ^Ctx,
	label: string,
	prefix: string,
	records: Computed_Array($R, u16),
	data: Font_Data,
	offsets_of: proc(self: R) -> []font_types.Big_Endian(font_types.Nullable($O)),
	anchors_of: proc(self: R, data: Font_Data) -> Array_Of_Nullable_Offsets(Anchor_Table, O, struct {}),
) {
	records := records
	golden_line(d, "%s records len %d empty %v", label, records.len, computed_array_is_empty(&records))
	it := computed_array_iter(&records)
	j := 0
	for r, err in computed_array_iter_next(&it) {
		rl := fmt.tprintf("%s %s%d", label, prefix, j)
		if err == nil {
			dump_anchor_offsets(d, ctx, rl, offsets_of(r), anchors_of(r, data))
		} else {
			golden_line(d, "%s error %s", rl, error_text(err))
		}
		j += 1
	}
	_, end_err := computed_array_get(&records, records.len)
	golden_line(d, "%s records get_end %s", label, get_text(end_err))
}

dump_mark_array :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: Mark_Array, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	a := a
	golden_line(
		d,
		"%s count %d ranges %s %s min %s bytes %d data %d",
		label,
		mark_array_mark_count(&a),
		rg(mark_array_mark_count_byte_range(&a)),
		rg(mark_array_mark_records_byte_range(&a)),
		rg(mark_array_min_byte_range(&a)),
		len(mark_array_min_table_bytes(&a)),
		len(mark_array_offset_data(&a).bytes),
	)
	data := mark_array_offset_data(&a)
	for m, i in mark_array_mark_records(&a) {
		anchor, anchor_err := mark_record_mark_anchor(m, data)
		golden_line(
			d,
			"%s m%d class %d offset %d %s",
			label,
			i,
			mark_record_mark_class(m),
			u32(mark_record_mark_anchor_offset(m)),
			anchor_text(ctx, anchor, anchor_err),
		)
	}
}

dump_mark_array2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: Mark_Array2, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	a := a
	golden_line(
		d,
		"%s count %d ranges %s %s min %s bytes %d data %d",
		label,
		font_types.uint24_to_u32(mark_array2_mark_count(&a)),
		rg(mark_array2_mark_count_byte_range(&a)),
		rg(mark_array2_mark_records_byte_range(&a)),
		rg(mark_array2_min_byte_range(&a)),
		len(mark_array2_min_table_bytes(&a)),
		len(mark_array2_offset_data(&a).bytes),
	)
	data := mark_array2_offset_data(&a)
	for m, i in mark_array2_mark_records(&a) {
		anchor, anchor_err := mark_record2_mark_anchor(m, data)
		golden_line(
			d,
			"%s m%d class %d offset %d %s",
			label,
			i,
			mark_record2_mark_class(m),
			font_types.offset24_to_u32(mark_record2_mark_anchor_offset(m)),
			anchor_text(ctx, anchor, anchor_err),
		)
	}
}

dump_base_array :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: Base_Array, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	a := a
	golden_line(
		d,
		"%s count %d ranges %s %s min %s bytes %d data %d",
		label,
		base_array_base_count(&a),
		rg(base_array_base_count_byte_range(&a)),
		rg(base_array_base_records_byte_range(&a)),
		rg(base_array_min_byte_range(&a)),
		len(base_array_min_table_bytes(&a)),
		len(base_array_offset_data(&a).bytes),
	)
	dump_anchor_records(
		d,
		ctx,
		label,
		"b",
		base_array_base_records(&a),
		base_array_offset_data(&a),
		base_record_base_anchor_offsets,
		base_record_base_anchors,
	)
}

dump_base_array2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: Base_Array2, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	a := a
	golden_line(
		d,
		"%s count %d ranges %s %s min %s bytes %d data %d",
		label,
		font_types.uint24_to_u32(base_array2_base_count(&a)),
		rg(base_array2_base_count_byte_range(&a)),
		rg(base_array2_base_records_byte_range(&a)),
		rg(base_array2_min_byte_range(&a)),
		len(base_array2_min_table_bytes(&a)),
		len(base_array2_offset_data(&a).bytes),
	)
	dump_anchor_records(
		d,
		ctx,
		label,
		"b",
		base_array2_base_records(&a),
		base_array2_offset_data(&a),
		base_record2_base_anchor_offsets,
		base_record2_base_anchors,
	)
}

dump_mark2_array :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: Mark2_Array, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	a := a
	golden_line(
		d,
		"%s count %d ranges %s %s min %s bytes %d data %d",
		label,
		mark2_array_mark2_count(&a),
		rg(mark2_array_mark2_count_byte_range(&a)),
		rg(mark2_array_mark2_records_byte_range(&a)),
		rg(mark2_array_min_byte_range(&a)),
		len(mark2_array_min_table_bytes(&a)),
		len(mark2_array_offset_data(&a).bytes),
	)
	dump_anchor_records(
		d,
		ctx,
		label,
		"n",
		mark2_array_mark2_records(&a),
		mark2_array_offset_data(&a),
		mark2_record_mark2_anchor_offsets,
		mark2_record_mark2_anchors,
	)
}

dump_mark2_array2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: Mark2_Array2, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	a := a
	golden_line(
		d,
		"%s count %d ranges %s %s min %s bytes %d data %d",
		label,
		mark2_array2_mark2_count(&a),
		rg(mark2_array2_mark2_count_byte_range(&a)),
		rg(mark2_array2_mark2_records_byte_range(&a)),
		rg(mark2_array2_min_byte_range(&a)),
		len(mark2_array2_min_table_bytes(&a)),
		len(mark2_array2_offset_data(&a).bytes),
	)
	dump_anchor_records(
		d,
		ctx,
		label,
		"n",
		mark2_array2_mark2_records(&a),
		mark2_array2_offset_data(&a),
		mark2_record2_mark2_anchor_offsets,
		mark2_record2_mark2_anchors,
	)
}

dump_ligature_attach :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: ^Ligature_Attach) {
	golden_line(
		d,
		"%s components %d ranges %s %s min %s bytes %d data %d",
		label,
		ligature_attach_component_count(a),
		rg(ligature_attach_component_count_byte_range(a)),
		rg(ligature_attach_component_records_byte_range(a)),
		rg(ligature_attach_min_byte_range(a)),
		len(ligature_attach_min_table_bytes(a)),
		len(ligature_attach_offset_data(a).bytes),
	)
	dump_anchor_records(
		d,
		ctx,
		label,
		"c",
		ligature_attach_component_records(a),
		ligature_attach_offset_data(a),
		component_record_ligature_anchor_offsets,
		component_record_ligature_anchors,
	)
}

dump_ligature_attach2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: ^Ligature_Attach2) {
	golden_line(
		d,
		"%s components %d ranges %s %s min %s bytes %d data %d",
		label,
		ligature_attach2_component_count(a),
		rg(ligature_attach2_component_count_byte_range(a)),
		rg(ligature_attach2_component_records_byte_range(a)),
		rg(ligature_attach2_min_byte_range(a)),
		len(ligature_attach2_min_table_bytes(a)),
		len(ligature_attach2_offset_data(a).bytes),
	)
	dump_anchor_records(
		d,
		ctx,
		label,
		"c",
		ligature_attach2_component_records(a),
		ligature_attach2_offset_data(a),
		component_record2_ligature_anchor_offsets,
		component_record2_ligature_anchors,
	)
}

dump_ligature_array :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: Ligature_Array, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	a := a
	golden_line(
		d,
		"%s count %d ranges %s %s min %s bytes %d data %d",
		label,
		ligature_array_ligature_count(&a),
		rg(ligature_array_ligature_count_byte_range(&a)),
		rg(ligature_array_ligature_attach_offsets_byte_range(&a)),
		rg(ligature_array_min_byte_range(&a)),
		len(ligature_array_min_table_bytes(&a)),
		len(ligature_array_offset_data(&a).bytes),
	)
	offsets := ligature_array_ligature_attach_offsets(&a)
	attaches := ligature_array_ligature_attaches(&a)
	n := array_of_offsets_len(&attaches)
	golden_line(d, "%s attaches %d len %d", label, len(offsets), n)
	for off, i in offsets {
		al := fmt.tprintf("%s l%d", label, i)
		golden_line(d, "%s offset %d", al, u32(font_types.big_endian_get(off)))
		att, att_err := array_of_offsets_get(&attaches, i)
		if att_err == nil {
			dump_ligature_attach(d, ctx, al, &att)
		} else {
			golden_line(d, "%s error %s", al, error_text(att_err))
		}
	}
	_, end_err := array_of_offsets_get(&attaches, n)
	golden_line(d, "%s attaches get_end %s", label, get_text(end_err))
	ok_count, err_count := 0, 0
	it := array_of_offsets_iter(&attaches)
	for _, item_err in array_of_offsets_iter_next(&it) {
		if item_err == nil {
			ok_count += 1
		} else {
			err_count += 1
		}
	}
	golden_line(d, "%s attaches iter ok %d err %d", label, ok_count, err_count)
}

dump_ligature_array2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, a: Ligature_Array2, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	a := a
	golden_line(
		d,
		"%s count %d ranges %s %s min %s bytes %d data %d",
		label,
		font_types.uint24_to_u32(ligature_array2_ligature_count(&a)),
		rg(ligature_array2_ligature_count_byte_range(&a)),
		rg(ligature_array2_ligature_attach_offsets_byte_range(&a)),
		rg(ligature_array2_min_byte_range(&a)),
		len(ligature_array2_min_table_bytes(&a)),
		len(ligature_array2_offset_data(&a).bytes),
	)
	offsets := ligature_array2_ligature_attach_offsets(&a)
	attaches := ligature_array2_ligature_attaches(&a)
	n := array_of_offsets_len(&attaches)
	golden_line(d, "%s attaches %d len %d", label, len(offsets), n)
	for off, i in offsets {
		al := fmt.tprintf("%s l%d", label, i)
		golden_line(d, "%s offset %d", al, font_types.offset24_to_u32(font_types.big_endian_get(off)))
		att, att_err := array_of_offsets_get(&attaches, i)
		if att_err == nil {
			dump_ligature_attach2(d, ctx, al, &att)
		} else {
			golden_line(d, "%s error %s", al, error_text(att_err))
		}
	}
	_, end_err := array_of_offsets_get(&attaches, n)
	golden_line(d, "%s attaches get_end %s", label, get_text(end_err))
	ok_count, err_count := 0, 0
	it := array_of_offsets_iter(&attaches)
	for _, item_err in array_of_offsets_iter_next(&it) {
		if item_err == nil {
			ok_count += 1
		} else {
			err_count += 1
		}
	}
	golden_line(d, "%s attaches iter ok %d err %d", label, ok_count, err_count)
}

// ---- the mark attachment subtables ----

dump_mark_base_f1 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Mark_Base_Pos_Format1) {
	golden_line(
		d,
		"%s f1 offsets %d %d %d %d ranges %s %s %s %s %s %s",
		label,
		u32(mark_base_pos_format1_mark_coverage_offset(t)),
		u32(mark_base_pos_format1_base_coverage_offset(t)),
		u32(mark_base_pos_format1_mark_array_offset(t)),
		u32(mark_base_pos_format1_base_array_offset(t)),
		rg(mark_base_pos_format1_pos_format_byte_range(t)),
		rg(mark_base_pos_format1_mark_coverage_offset_byte_range(t)),
		rg(mark_base_pos_format1_base_coverage_offset_byte_range(t)),
		rg(mark_base_pos_format1_mark_class_count_byte_range(t)),
		rg(mark_base_pos_format1_mark_array_offset_byte_range(t)),
		rg(mark_base_pos_format1_base_array_offset_byte_range(t)),
	)
	golden_line(d, "%s mark_coverage %s", label, cov_text(mark_base_pos_format1_mark_coverage(t)))
	golden_line(d, "%s base_coverage %s", label, cov_text(mark_base_pos_format1_base_coverage(t)))
	dump_mark_array(d, ctx, fmt.tprintf("%s mark_array", label), mark_base_pos_format1_mark_array(t))
	dump_base_array(d, ctx, fmt.tprintf("%s base_array", label), mark_base_pos_format1_base_array(t))
}

dump_mark_base_f2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Mark_Base_Pos_Format2) {
	golden_line(
		d,
		"%s f2 offsets %d %d %d %d ranges %s %s %s %s %s %s",
		label,
		u32(mark_base_pos_format2_mark_coverage_offset(t)),
		u32(mark_base_pos_format2_base_coverage_offset(t)),
		u32(mark_base_pos_format2_mark_array_offset(t)),
		u32(mark_base_pos_format2_base_array_offset(t)),
		rg(mark_base_pos_format2_pos_format_byte_range(t)),
		rg(mark_base_pos_format2_mark_coverage_offset_byte_range(t)),
		rg(mark_base_pos_format2_base_coverage_offset_byte_range(t)),
		rg(mark_base_pos_format2_mark_class_count_byte_range(t)),
		rg(mark_base_pos_format2_mark_array_offset_byte_range(t)),
		rg(mark_base_pos_format2_base_array_offset_byte_range(t)),
	)
	golden_line(d, "%s mark_coverage %s", label, cov_text(mark_base_pos_format2_mark_coverage(t)))
	golden_line(d, "%s base_coverage %s", label, cov_text(mark_base_pos_format2_base_coverage(t)))
	dump_mark_array2(d, ctx, fmt.tprintf("%s mark_array", label), mark_base_pos_format2_mark_array(t))
	dump_base_array2(d, ctx, fmt.tprintf("%s base_array", label), mark_base_pos_format2_base_array(t))
}

dump_mark_base :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Mark_Base_Pos) {
	golden_line(
		d,
		"%s mark_base format %d class_count %d data %d min %s bytes %d",
		label,
		mark_base_pos_pos_format(t),
		mark_base_pos_mark_class_count(t),
		len(mark_base_pos_offset_data(t).bytes),
		rg(mark_base_pos_min_byte_range(t)),
		len(mark_base_pos_min_table_bytes(t)),
	)
	switch &t in t {
	case Mark_Base_Pos_Format1:
		dump_mark_base_f1(d, ctx, label, &t)
	case Mark_Base_Pos_Format2:
		dump_mark_base_f2(d, ctx, label, &t)
	}
}

dump_mark_lig_f1 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Mark_Lig_Pos_Format1) {
	golden_line(
		d,
		"%s f1 offsets %d %d %d %d ranges %s %s %s %s %s %s",
		label,
		u32(mark_lig_pos_format1_mark_coverage_offset(t)),
		u32(mark_lig_pos_format1_ligature_coverage_offset(t)),
		u32(mark_lig_pos_format1_mark_array_offset(t)),
		u32(mark_lig_pos_format1_ligature_array_offset(t)),
		rg(mark_lig_pos_format1_pos_format_byte_range(t)),
		rg(mark_lig_pos_format1_mark_coverage_offset_byte_range(t)),
		rg(mark_lig_pos_format1_ligature_coverage_offset_byte_range(t)),
		rg(mark_lig_pos_format1_mark_class_count_byte_range(t)),
		rg(mark_lig_pos_format1_mark_array_offset_byte_range(t)),
		rg(mark_lig_pos_format1_ligature_array_offset_byte_range(t)),
	)
	golden_line(d, "%s mark_coverage %s", label, cov_text(mark_lig_pos_format1_mark_coverage(t)))
	golden_line(d, "%s ligature_coverage %s", label, cov_text(mark_lig_pos_format1_ligature_coverage(t)))
	dump_mark_array(d, ctx, fmt.tprintf("%s mark_array", label), mark_lig_pos_format1_mark_array(t))
	dump_ligature_array(d, ctx, fmt.tprintf("%s ligature_array", label), mark_lig_pos_format1_ligature_array(t))
}

dump_mark_lig_f2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Mark_Lig_Pos_Format2) {
	golden_line(
		d,
		"%s f2 offsets %d %d %d %d ranges %s %s %s %s %s %s",
		label,
		u32(mark_lig_pos_format2_mark_coverage_offset(t)),
		u32(mark_lig_pos_format2_ligature_coverage_offset(t)),
		u32(mark_lig_pos_format2_mark_array_offset(t)),
		u32(mark_lig_pos_format2_ligature_array_offset(t)),
		rg(mark_lig_pos_format2_pos_format_byte_range(t)),
		rg(mark_lig_pos_format2_mark_coverage_offset_byte_range(t)),
		rg(mark_lig_pos_format2_ligature_coverage_offset_byte_range(t)),
		rg(mark_lig_pos_format2_mark_class_count_byte_range(t)),
		rg(mark_lig_pos_format2_mark_array_offset_byte_range(t)),
		rg(mark_lig_pos_format2_ligature_array_offset_byte_range(t)),
	)
	golden_line(d, "%s mark_coverage %s", label, cov_text(mark_lig_pos_format2_mark_coverage(t)))
	golden_line(d, "%s ligature_coverage %s", label, cov_text(mark_lig_pos_format2_ligature_coverage(t)))
	dump_mark_array2(d, ctx, fmt.tprintf("%s mark_array", label), mark_lig_pos_format2_mark_array(t))
	dump_ligature_array2(d, ctx, fmt.tprintf("%s ligature_array", label), mark_lig_pos_format2_ligature_array(t))
}

dump_mark_lig :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Mark_Lig_Pos) {
	golden_line(
		d,
		"%s mark_lig format %d class_count %d data %d min %s bytes %d",
		label,
		mark_lig_pos_pos_format(t),
		mark_lig_pos_mark_class_count(t),
		len(mark_lig_pos_offset_data(t).bytes),
		rg(mark_lig_pos_min_byte_range(t)),
		len(mark_lig_pos_min_table_bytes(t)),
	)
	switch &t in t {
	case Mark_Lig_Pos_Format1:
		dump_mark_lig_f1(d, ctx, label, &t)
	case Mark_Lig_Pos_Format2:
		dump_mark_lig_f2(d, ctx, label, &t)
	}
}

dump_mark_mark_f1 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Mark_Mark_Pos_Format1) {
	golden_line(
		d,
		"%s f1 offsets %d %d %d %d ranges %s %s %s %s %s %s",
		label,
		u32(mark_mark_pos_format1_mark1_coverage_offset(t)),
		u32(mark_mark_pos_format1_mark2_coverage_offset(t)),
		u32(mark_mark_pos_format1_mark1_array_offset(t)),
		u32(mark_mark_pos_format1_mark2_array_offset(t)),
		rg(mark_mark_pos_format1_pos_format_byte_range(t)),
		rg(mark_mark_pos_format1_mark1_coverage_offset_byte_range(t)),
		rg(mark_mark_pos_format1_mark2_coverage_offset_byte_range(t)),
		rg(mark_mark_pos_format1_mark_class_count_byte_range(t)),
		rg(mark_mark_pos_format1_mark1_array_offset_byte_range(t)),
		rg(mark_mark_pos_format1_mark2_array_offset_byte_range(t)),
	)
	golden_line(d, "%s mark1_coverage %s", label, cov_text(mark_mark_pos_format1_mark1_coverage(t)))
	golden_line(d, "%s mark2_coverage %s", label, cov_text(mark_mark_pos_format1_mark2_coverage(t)))
	dump_mark_array(d, ctx, fmt.tprintf("%s mark1_array", label), mark_mark_pos_format1_mark1_array(t))
	dump_mark2_array(d, ctx, fmt.tprintf("%s mark2_array", label), mark_mark_pos_format1_mark2_array(t))
}

dump_mark_mark_f2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Mark_Mark_Pos_Format2) {
	golden_line(
		d,
		"%s f2 offsets %d %d %d %d ranges %s %s %s %s %s %s",
		label,
		u32(mark_mark_pos_format2_mark1_coverage_offset(t)),
		u32(mark_mark_pos_format2_mark2_coverage_offset(t)),
		u32(mark_mark_pos_format2_mark1_array_offset(t)),
		u32(mark_mark_pos_format2_mark2_array_offset(t)),
		rg(mark_mark_pos_format2_pos_format_byte_range(t)),
		rg(mark_mark_pos_format2_mark1_coverage_offset_byte_range(t)),
		rg(mark_mark_pos_format2_mark2_coverage_offset_byte_range(t)),
		rg(mark_mark_pos_format2_mark_class_count_byte_range(t)),
		rg(mark_mark_pos_format2_mark1_array_offset_byte_range(t)),
		rg(mark_mark_pos_format2_mark2_array_offset_byte_range(t)),
	)
	golden_line(d, "%s mark1_coverage %s", label, cov_text(mark_mark_pos_format2_mark1_coverage(t)))
	golden_line(d, "%s mark2_coverage %s", label, cov_text(mark_mark_pos_format2_mark2_coverage(t)))
	dump_mark_array2(d, ctx, fmt.tprintf("%s mark1_array", label), mark_mark_pos_format2_mark1_array(t))
	dump_mark2_array2(d, ctx, fmt.tprintf("%s mark2_array", label), mark_mark_pos_format2_mark2_array(t))
}

dump_mark_mark :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Mark_Mark_Pos) {
	golden_line(
		d,
		"%s mark_mark format %d class_count %d data %d min %s bytes %d",
		label,
		mark_mark_pos_pos_format(t),
		mark_mark_pos_mark_class_count(t),
		len(mark_mark_pos_offset_data(t).bytes),
		rg(mark_mark_pos_min_byte_range(t)),
		len(mark_mark_pos_min_table_bytes(t)),
	)
	switch &t in t {
	case Mark_Mark_Pos_Format1:
		dump_mark_mark_f1(d, ctx, label, &t)
	case Mark_Mark_Pos_Format2:
		dump_mark_mark_f2(d, ctx, label, &t)
	}
}

// ---- the other subtables, by format and range ----

dump_single :: proc(d: ^Golden_Dump, _: ^Ctx, label: string, t: ^Single_Pos) {
	golden_line(
		d,
		"%s single format %d min %s bytes %d",
		label,
		single_pos_pos_format(t),
		rg(single_pos_min_byte_range(t)),
		len(single_pos_min_table_bytes(t)),
	)
}

dump_pair :: proc(d: ^Golden_Dump, _: ^Ctx, label: string, t: ^Pair_Pos) {
	golden_line(
		d,
		"%s pair format %d min %s bytes %d",
		label,
		pair_pos_pos_format(t),
		rg(pair_pos_min_byte_range(t)),
		len(pair_pos_min_table_bytes(t)),
	)
}

dump_cursive :: proc(d: ^Golden_Dump, _: ^Ctx, label: string, t: ^Cursive_Pos) {
	golden_line(
		d,
		"%s cursive format %d min %s bytes %d",
		label,
		cursive_pos_pos_format(t),
		rg(cursive_pos_min_byte_range(t)),
		len(cursive_pos_min_table_bytes(t)),
	)
}

dump_context :: proc(d: ^Golden_Dump, _: ^Ctx, label: string, t: ^Position_Sequence_Context) {
	golden_line(
		d,
		"%s context format %d min %s bytes %d",
		label,
		sequence_context_format(t),
		rg(sequence_context_min_byte_range(t)),
		len(sequence_context_min_table_bytes(t)),
	)
}

dump_chain :: proc(d: ^Golden_Dump, _: ^Ctx, label: string, t: ^Position_Chain_Context) {
	golden_line(
		d,
		"%s chain format %d min %s bytes %d",
		label,
		chained_sequence_context_format(t),
		rg(chained_sequence_context_min_byte_range(t)),
		len(chained_sequence_context_min_table_bytes(t)),
	)
}

// ---- extension subtables ----

dump_ext_inner :: proc(
	d: ^Golden_Dump,
	ctx: ^Ctx,
	label: string,
	name: string,
	t: ^Extension_Pos_Format1($T),
	f: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^T),
) {
	golden_line(
		d,
		"%s ext %s format %d type %d offset %d ranges %s %s %s min %s bytes %d data %d",
		label,
		name,
		extension_pos_format1_pos_format(t),
		extension_pos_format1_extension_lookup_type(t),
		u32(extension_pos_format1_extension_offset(t)),
		rg(extension_pos_format1_pos_format_byte_range(t)),
		rg(extension_pos_format1_extension_lookup_type_byte_range(t)),
		rg(extension_pos_format1_extension_offset_byte_range(t)),
		rg(extension_pos_format1_min_byte_range(t)),
		len(extension_pos_format1_min_table_bytes(t)),
		len(extension_pos_format1_offset_data(t).bytes),
	)
	inner, err := extension_pos_format1_extension(t)
	if err == nil {
		f(d, ctx, fmt.tprintf("%s ext", label), &inner)
	} else {
		golden_line(d, "%s ext error %s", label, error_text(err))
	}
}

// Reads `data` as a `Gpos_Extension_Subtable` and dumps it.
dump_ext :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, data: Font_Data) {
	ext, err := font_read_read(Gpos_Extension_Subtable, data)
	if err != nil {
		golden_line(d, "%s ext error %s", label, error_text(err))
		return
	}
	switch &t in ext {
	case Extension_Pos_Format1(Single_Pos):
		dump_ext_inner(d, ctx, label, "single", &t, dump_single)
	case Extension_Pos_Format1(Pair_Pos):
		dump_ext_inner(d, ctx, label, "pair", &t, dump_pair)
	case Extension_Pos_Format1(Cursive_Pos):
		dump_ext_inner(d, ctx, label, "cursive", &t, dump_cursive)
	case Extension_Pos_Format1(Mark_Base_Pos):
		dump_ext_inner(d, ctx, label, "mark_to_base", &t, dump_mark_base)
	case Extension_Pos_Format1(Mark_Lig_Pos):
		dump_ext_inner(d, ctx, label, "mark_to_lig", &t, dump_mark_lig)
	case Extension_Pos_Format1(Mark_Mark_Pos):
		dump_ext_inner(d, ctx, label, "mark_to_mark", &t, dump_mark_mark)
	case Extension_Pos_Format1(Position_Sequence_Context):
		dump_ext_inner(d, ctx, label, "contextual", &t, dump_context)
	case Extension_Pos_Format1(Position_Chain_Context):
		dump_ext_inner(d, ctx, label, "chain_contextual", &t, dump_chain)
	}
}

// ---- lookups ----

// `Subtables`: its length, each subtable by index, the index one past the
// end, and the iteration's count.
dump_subs :: proc(
	d: ^Golden_Dump,
	ctx: ^Ctx,
	label: string,
	name: string,
	s: ^Subtables($T, $Ext),
	f: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^T),
) {
	n := subtables_len(s)
	golden_line(d, "%s subtables %s len %d empty %v", label, name, n, subtables_is_empty(s))
	for k in 0 ..< n {
		sub := fmt.tprintf("%s sub %d", label, k)
		t, err := subtables_get(s, k)
		if err == nil {
			f(d, ctx, sub, &t)
		} else {
			golden_line(d, "%s error %s", sub, error_text(err))
		}
	}
	_, end_err := subtables_get(s, n)
	golden_line(d, "%s subtables get_end %s", label, get_text(end_err))
	ok_count, err_count := 0, 0
	it := subtables_iter(s)
	for _, err in subtables_iter_next(&it) {
		if err == nil {
			ok_count += 1
		} else {
			err_count += 1
		}
	}
	golden_line(d, "%s subtables iter ok %d err %d", label, ok_count, err_count)
}

lookup_variant :: proc(lk: ^Position_Lookup) -> string {
	switch _ in lk {
	case Position_Lookup_Single:
		return "single"
	case Position_Lookup_Pair:
		return "pair"
	case Position_Lookup_Cursive:
		return "cursive"
	case Position_Lookup_Mark_To_Base:
		return "mark_to_base"
	case Position_Lookup_Mark_To_Lig:
		return "mark_to_lig"
	case Position_Lookup_Mark_To_Mark:
		return "mark_to_mark"
	case Position_Lookup_Contextual:
		return "contextual"
	case Position_Lookup_Chain_Contextual:
		return "chain_contextual"
	case Position_Lookup_Extension:
		return "extension"
	}
	return ""
}

dump_lookup :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, lk: ^Position_Lookup) {
	mfs := "none"
	if v, ok := position_lookup_mark_filtering_set(lk); ok {
		mfs = fmt.tprintf("%d", v)
	}
	golden_line(
		d,
		"%s %s type %d flag %d mark_filtering_set %s",
		label,
		lookup_variant(lk),
		position_lookup_lookup_type(lk),
		u16(position_lookup_lookup_flag(lk)),
		mfs,
	)
	// An extension lookup's subtables, read as `Gpos_Extension_Subtable`s.
	if l, ok := &lk.(Position_Lookup_Extension); ok {
		inner := (^Layout_Lookup)(l)
		data := layout_lookup_offset_data(inner)
		for off, k in layout_lookup_subtable_offsets(inner) {
			el := fmt.tprintf("%s raw %d", label, k)
			target, err := offset_resolve(font_types.big_endian_get(off), Font_Data, data)
			if err == nil {
				dump_ext(d, ctx, el, target)
			} else {
				golden_line(d, "%s error %s", el, error_text(err))
			}
		}
	}
	subs, err := position_lookup_subtables(lk)
	if err != nil {
		golden_line(d, "%s subtables error %s", label, error_text(err))
		return
	}
	switch &s in subs {
	case Position_Subtables_Single:
		dump_subs(d, ctx, label, "single", &s, dump_single)
	case Position_Subtables_Pair:
		dump_subs(d, ctx, label, "pair", &s, dump_pair)
	case Position_Subtables_Cursive:
		dump_subs(d, ctx, label, "cursive", &s, dump_cursive)
	case Position_Subtables_Mark_To_Base:
		dump_subs(d, ctx, label, "mark_to_base", &s, dump_mark_base)
	case Position_Subtables_Mark_To_Lig:
		dump_subs(d, ctx, label, "mark_to_lig", &s, dump_mark_lig)
	case Position_Subtables_Mark_To_Mark:
		dump_subs(d, ctx, label, "mark_to_mark", &s, dump_mark_mark)
	case Position_Subtables_Contextual:
		dump_subs(d, ctx, label, "contextual", &s, dump_context)
	case Position_Subtables_Chain_Contextual:
		dump_subs(d, ctx, label, "chain_contextual", &s, dump_chain)
	case Position_Subtables_Empty_Extension:
		golden_line(d, "%s subtables empty_extension", label)
	}
}

dump_gpos :: proc(d: ^Golden_Dump, ctx: ^Ctx, g: ^Gpos) {
	list, list_err := gpos_lookup_list(g)
	if list_err != nil {
		golden_line(d, "lookup_list error %s", error_text(list_err))
		return
	}
	golden_line(d, "lookup_list count %d", selected_lookup_list_lookup_count(&list))
	lookups := selected_lookup_list_lookups(&list, Position_Lookup)
	it := layout_offset_array_iter(&lookups)
	i := 0
	for {
		lk, err := layout_offset_array_iter_next(&it) or_break
		if err == nil {
			dump_lookup(d, ctx, fmt.tprintf("lookup %d", i), &lk)
		} else {
			golden_line(d, "lookup %d error %s", i, error_text(err))
		}
		i += 1
	}
}

// ---- the font dump ----

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file %d", len(data))
	it := font_ref_fonts(data)
	i := 0
	for {
		font, err := font_ref_fonts_next(&it) or_break
		defer i += 1
		if err != nil {
			golden_line(d, "font %d error %s", i, error_text(err))
			continue
		}
		golden_line(d, "font %d", i)
		ivs: Item_Variation_Store
		has_ivs := false
		if gdef, found := font_ref_table_data(&font, GDEF_TAG); found {
			if g, g_err := font_read_read(Gdef, gdef); g_err == nil {
				if s, s_err, ok := gdef_item_var_store(&g); ok && s_err == nil {
					ivs, has_ivs = s, true
				}
			}
		}
		ctx := ctx_make(ivs, has_ivs)
		if gpos, found := font_ref_table_data(&font, GPOS_TAG); !found {
			golden_line(d, "GPOS missing")
		} else {
			golden_line(d, "GPOS len %d", len(gpos.bytes))
			g, g_err := font_read_read(Gpos, gpos)
			if g_err == nil {
				dump_gpos(d, &ctx, &g)
			} else {
				golden_line(d, "gpos error %s", error_text(g_err))
			}
		}
	}
}

@(test)
port__tables__gpos__gpos_marks_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("gpos-02/%s.gpos-marks.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
}

// ---- synthesized tables ----

// The bytes of the golden's `case <kind> <name> <hex>` lines, in order: the
// oracle's synthesized tables, read back rather than built a second time.
Synth_Case :: struct {
	kind:  string,
	name:  string,
	bytes: []u8,
}

synth_cases :: proc(t: ^testing.T, golden: string) -> (cases: []Synth_Case, ok: bool) {
	cases_list := make([dynamic]Synth_Case, context.temp_allocator)
	rest := golden
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "case ") {
			continue
		}
		// An empty table's line ends in the space before its (empty) hex.
		fields := strings.split(line, " ", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 4, "bad case line: %s", line) {
			return cases_list[:], false
		}
		bytes, hex_err := hex.decode(transmute([]u8)fields[3], context.temp_allocator)
		if !testing.expectf(t, hex_err == nil, "bad case hex: %s", line) {
			return cases_list[:], false
		}
		append(&cases_list, Synth_Case{kind = fields[1], name = fields[2], bytes = bytes})
	}
	return cases_list[:], true
}

// Dumps a synthesized case of `kind`.
dump_case :: proc(d: ^Golden_Dump, kind: string, data: Font_Data) {
	ctx := ctx_make({}, false)
	switch kind {
	case "markbase":
		t, err := font_read_read(Mark_Base_Pos, data)
		if err == nil {
			dump_mark_base(d, &ctx, "t", &t)
		} else {
			golden_line(d, "t error %s", error_text(err))
		}
	case "marklig":
		t, err := font_read_read(Mark_Lig_Pos, data)
		if err == nil {
			dump_mark_lig(d, &ctx, "t", &t)
		} else {
			golden_line(d, "t error %s", error_text(err))
		}
	case "markmark":
		t, err := font_read_read(Mark_Mark_Pos, data)
		if err == nil {
			dump_mark_mark(d, &ctx, "t", &t)
		} else {
			golden_line(d, "t error %s", error_text(err))
		}
	case "ext":
		dump_ext(d, &ctx, "t", data)
	case "lookup":
		lk, err := font_read_read(Position_Lookup, data)
		if err == nil {
			dump_lookup(d, &ctx, "t", &lk)
		} else {
			golden_line(d, "t error %s", error_text(err))
		}
	}
}

// The default of every table: what each reads as.
defaults :: proc(d: ^Golden_Dump) {
	ctx := ctx_make({}, false)
	{
		t := mark_base_pos_default()
		dump_mark_base(d, &ctx, "default mark_base", &t)
	}
	{
		t := mark_lig_pos_default()
		dump_mark_lig(d, &ctx, "default mark_lig", &t)
	}
	{
		t := mark_mark_pos_default()
		dump_mark_mark(d, &ctx, "default mark_mark", &t)
	}
	{
		t := mark_base_pos_format1_default()
		dump_mark_base_f1(d, &ctx, "default mark_base_f1", &t)
	}
	{
		t := mark_lig_pos_format1_default()
		dump_mark_lig_f1(d, &ctx, "default mark_lig_f1", &t)
	}
	{
		t := mark_mark_pos_format1_default()
		dump_mark_mark_f1(d, &ctx, "default mark_mark_f1", &t)
	}
	dump_base_array(d, &ctx, "default base_array", base_array_default(), nil)
	dump_base_array2(d, &ctx, "default base_array2", base_array2_default(), nil)
	dump_ligature_array(d, &ctx, "default ligature_array", ligature_array_default(), nil)
	dump_ligature_array2(d, &ctx, "default ligature_array2", ligature_array2_default(), nil)
	{
		a := ligature_attach_default()
		dump_ligature_attach(d, &ctx, "default ligature_attach", &a)
	}
	{
		a := ligature_attach2_default()
		dump_ligature_attach2(d, &ctx, "default ligature_attach2", &a)
	}
	dump_mark2_array(d, &ctx, "default mark2_array", mark2_array_default(), nil)
	dump_mark2_array2(d, &ctx, "default mark2_array2", mark2_array2_default(), nil)
	dump_mark_array2(d, &ctx, "default mark_array2", mark_array2_default(), nil)
	{
		ext := gpos_extension_subtable_default()
		inner, is_single := &ext.(Extension_Pos_Format1(Single_Pos))
		if is_single {
			dump_ext_inner(d, &ctx, "default ext", "single", inner, dump_single)
		}
	}
	{
		e := extension_pos_format1_default(Mark_Base_Pos)
		dump_ext_inner(d, &ctx, "default ext_mark_base", "mark_to_base", &e, dump_mark_base)
	}
	// records read with too few bytes, and with none
	{
		_, err := component_record_read(Font_Data{[]u8{0, 1}}, 2)
		golden_line(d, "component_record short %s", get_text(err))
	}
	{
		r, err := component_record2_read(Font_Data{[]u8{0, 0, 1, 0, 0, 2}}, 2)
		if err == nil {
			offsets := r.ligature_anchor_offsets
			golden_line(
				d,
				"component_record2 offsets %d %d",
				font_types.offset24_to_u32(font_types.big_endian_get(offsets[0]).offset),
				font_types.offset24_to_u32(font_types.big_endian_get(offsets[1]).offset),
			)
		} else {
			golden_line(d, "component_record2 error %s", error_text(err))
		}
	}
}

synth :: proc(d: ^Golden_Dump, cases: []Synth_Case) {
	defaults(d)
	for c in cases {
		golden_line(d, "case %s %s %s", c.kind, c.name, hex_text(c.bytes))
		dump_case(d, c.kind, Font_Data{c.bytes})
	}
}

@(test)
port__tables__gpos__synthesized_gpos_marks_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The cases' bytes are the hex of the golden's case lines.
	path := testkit.package_file("testdata/gpos-02/synth.txt")
	golden, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %s", path, os.error_string(read_err)) {
		return
	}
	defer delete(golden)
	cases, ok := synth_cases(t, string(golden))
	if !ok {
		return
	}
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	synth(&d, cases)
	golden_expect(t, "gpos-02/synth.txt", strings.to_string(d.text))
}
