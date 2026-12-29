#+test
#+private file
package mln_third_party_read_fonts

// testdata/metrics-tables-01 is described in testdata/README.md. The head flags
// that the `flags` test checks are those of its synth-metrics-b.ttf. The other
// tests read fonts built here, of an hhea and an hmtx table.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Big-endian values appended to a byte buffer.
be_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

be_i16 :: proc(b: ^[dynamic]u8, v: i16) {
	be_u16(b, u16(v))
}

be_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

be_i64 :: proc(b: ^[dynamic]u8, v: i64) {
	be_u32(b, u32(u64(v) >> 32))
	be_u32(b, u32(u64(v)))
}

// A TrueType font holding an hhea table whose metric count is `len(metrics)`
// and an hmtx table of `metrics` then `bearings`.
build_hmtx_font :: proc(metrics: [][2]i32, bearings: []i16) -> []u8 {
	hhea: [dynamic]u8
	defer delete(hhea)
	be_u16(&hhea, 1)
	be_u16(&hhea, 0)
	for _ in 0 ..< 15 {
		be_i16(&hhea, 0)
	}
	be_u16(&hhea, u16(len(metrics)))
	hmtx: [dynamic]u8
	defer delete(hmtx)
	for m in metrics {
		be_u16(&hmtx, u16(m[0]))
		be_i16(&hmtx, i16(m[1]))
	}
	for s in bearings {
		be_i16(&hmtx, s)
	}

	font: [dynamic]u8
	be_u32(&font, font_types.TT_SFNT_VERSION)
	be_u16(&font, 2) // num tables
	be_u16(&font, 0)
	be_u16(&font, 0)
	be_u16(&font, 0)
	hhea_offset := 12 + 2 * 16
	hmtx_offset := hhea_offset + len(hhea)
	append(&font, 'h', 'h', 'e', 'a')
	be_u32(&font, 0)
	be_u32(&font, u32(hhea_offset))
	be_u32(&font, u32(len(hhea)))
	append(&font, 'h', 'm', 't', 'x')
	be_u32(&font, 0)
	be_u32(&font, u32(hmtx_offset))
	be_u32(&font, u32(len(hmtx)))
	append(&font, ..hhea[:])
	append(&font, ..hmtx[:])
	return font[:]
}

// The font's hmtx table, read with the count of long metrics of its hhea table.
font_hmtx :: proc(font: ^Font_Ref) -> (hmtx: Hmtx, err: Read_Error) {
	hhea := table_provider_expect_table(font, Hhea) or_return
	number_of_h_metrics := hhea_number_of_h_metrics(&hhea)
	data := table_provider_expect_data_for_tag(font, HMTX_TAG) or_return
	return hmtx_read(data, number_of_h_metrics)
}

expect_some :: proc(t: ^testing.T, value: $T, ok: bool, want: T, loc := #caller_location) {
	testing.expectf(t, ok && value == want, "got (%v, %v), want Some(%v)", value, ok, want, loc = loc)
}

expect_none :: proc(t: ^testing.T, value: $T, ok: bool, loc := #caller_location) {
	testing.expectf(t, !ok, "got Some(%v), want None", value, loc = loc)
}

// ---- head ----

@(test)
port__tables__head__tests__smoke_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	be_u16(&buf, 1)
	be_u16(&buf, 0)
	be_u32(&buf, u32(i32(font_types.fixed_from_f64(2.8))))
	be_u32(&buf, 42)
	be_u32(&buf, 0x5f0f3cf5)
	be_u16(&buf, 16) // flags
	be_u16(&buf, 4096) // upm
	be_i64(&buf, i64(font_types.Long_Date_Time(-500)))
	be_i64(&buf, i64(font_types.Long_Date_Time(101)))
	be_i16(&buf, -100)
	be_i16(&buf, -50)
	be_i16(&buf, 400)
	be_i16(&buf, 711)
	be_u16(&buf, 0) // mac_style
	be_u16(&buf, 12) // ppem
	be_i16(&buf, 2)
	be_i16(&buf, 1)
	be_i16(&buf, 0)

	head, err := font_read_read(Head, Font_Data{buf[:]})
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, head_version(&head), font_types.MAJOR_MINOR_VERSION_1_0)
	testing.expect_value(t, head_font_revision(&head), font_types.fixed_from_f64(2.8))
	testing.expect_value(t, head_units_per_em(&head), 4096)
	testing.expect_value(t, i64(head_created(&head)), -500)
	testing.expect_value(t, head_y_min(&head), -50)
	testing.expect_value(t, head_flags(&head), Flags{.Instructions_May_Alter_Advance_Width})
}

@(test)
port__tables__head__tests__flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_testdata_font(t, "synth-metrics-b.ttf")
	if !ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	if !testing.expect(t, font_err == nil) {
		return
	}
	head, err := table_provider_expect_table(&font, Head)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(
		t,
		head_flags(&head),
		Flags{.Baseline_At_Y_0, .Force_Integer_Ppem, .Instructions_May_Alter_Advance_Width},
	)
}

// ---- hmtx ----

// Test case where "long metric" array is short
@(test)
port__tables__hmtx__tests__trimmed_advances :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes := build_hmtx_font({{800, 100}}, {0, 100, 0})
	defer delete(font_bytes, context.allocator)
	font, font_err := font_ref_make(font_bytes)
	if !testing.expect(t, font_err == nil) {
		return
	}
	hmtx, err := font_hmtx(&font)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect(t, len(hmtx_left_side_bearings(&hmtx)) != 0, "if this fails then the test is no longer accurate")
	expected_lsbs := [?]i16{100, 0, 100, 0}
	for lsb, i in expected_lsbs {
		gid := font_types.Glyph_Id(u32(i))
		// All glyphs have 800 advance width
		advance, advance_ok := hmtx_advance(&hmtx, gid)
		expect_some(t, advance, advance_ok, 800)
		side_bearing, side_bearing_ok := hmtx_side_bearing(&hmtx, gid)
		expect_some(t, side_bearing, side_bearing_ok, lsb)
	}
}

@(test)
port__tables__hmtx__tests__missing_left_side_bearings :: proc(t: ^testing.T) {
	testkit.begin(t)
	hmtx_data: [dynamic]u8
	defer delete(hmtx_data)
	be_u16(&hmtx_data, 500) // advance width + lsb, glyph 0
	be_u16(&hmtx_data, 50)
	be_u16(&hmtx_data, 600) // advance width + lsb, glyph 1
	be_u16(&hmtx_data, 60)

	hmtx, err := hmtx_read(Font_Data{hmtx_data[:]}, 2)
	if !testing.expect(t, err == nil) {
		return
	}

	advance, advance_ok := hmtx_advance(&hmtx, font_types.Glyph_Id(0))
	expect_some(t, advance, advance_ok, 500)
	side_bearing, side_bearing_ok := hmtx_side_bearing(&hmtx, font_types.Glyph_Id(0))
	expect_some(t, side_bearing, side_bearing_ok, 50)

	advance, advance_ok = hmtx_advance(&hmtx, font_types.Glyph_Id(1))
	expect_some(t, advance, advance_ok, 600)
	side_bearing, side_bearing_ok = hmtx_side_bearing(&hmtx, font_types.Glyph_Id(1))
	expect_some(t, side_bearing, side_bearing_ok, 60)

	advance, advance_ok = hmtx_advance(&hmtx, font_types.Glyph_Id(2))
	expect_some(t, advance, advance_ok, 600)
	side_bearing, side_bearing_ok = hmtx_side_bearing(&hmtx, font_types.Glyph_Id(2))
	expect_none(t, side_bearing, side_bearing_ok)

	advance, advance_ok = hmtx_advance(&hmtx, font_types.Glyph_Id(3))
	expect_some(t, advance, advance_ok, 600)
	side_bearing, side_bearing_ok = hmtx_side_bearing(&hmtx, font_types.Glyph_Id(3))
	expect_none(t, side_bearing, side_bearing_ok)
}

@(test)
port__tables__hmtx__tests__metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_bytes := build_hmtx_font({{908, 100}, {1336, 29}, {1336, 29}, {633, 57}}, {})
	defer delete(font_bytes, context.allocator)
	font, font_err := font_ref_make(font_bytes)
	if !testing.expect(t, font_err == nil) {
		return
	}
	hmtx, err := font_hmtx(&font)
	if !testing.expect(t, err == nil) {
		return
	}
	expected := [?][2]i16{{908, 100}, {1336, 29}, {1336, 29}, {633, 57}}
	for e, i in expected {
		gid := font_types.Glyph_Id(u32(i))
		advance, advance_ok := hmtx_advance(&hmtx, gid)
		expect_some(t, advance, advance_ok, u16(e[0]))
		side_bearing, side_bearing_ok := hmtx_side_bearing(&hmtx, gid)
		expect_some(t, side_bearing, side_bearing_ok, e[1])
	}
}

// ---- golden: testdata/metrics-tables-01 ----
//
// Writes the text that the oracle writes, line by line.

// The fonts the oracle synthesizes for these tests, dumped after the corpus.
SYNTH_FONTS :: [?]string{"synth-metrics-a.ttf", "synth-metrics-b.ttf"}

read_testdata_font :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/metrics-tables-01/", name}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

opt_text :: proc(value: $T, ok: bool) -> string {
	if ok {
		return fmt.tprintf("Some(%v)", value)
	}
	return "None"
}

range_text :: proc(r: Range(int)) -> string {
	return fmt.tprintf("%d..%d", r.start, r.end)
}

error_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

version_text :: proc(v: font_types.Version16_Dot16) -> string {
	return fmt.tprintf("0x%08x", u32(v))
}

// The oracle's `Fnv`: FNV-1a (64-bit) over lookups.
Fnv :: struct {
	hash: u64,
}

fnv_make :: proc() -> Fnv {
	return Fnv{0xcbf2_9ce4_8422_2325}
}

fnv_byte :: proc(h: ^Fnv, b: u8) {
	h.hash ~= u64(b)
	h.hash *= 0x0000_0100_0000_01b3
}

fnv_opt_u16 :: proc(h: ^Fnv, v: u16, ok: bool) {
	if ok {
		fnv_byte(h, 1)
		fnv_byte(h, u8(v >> 8))
		fnv_byte(h, u8(v))
	} else {
		fnv_byte(h, 0)
	}
}

fnv_opt_i16 :: proc(h: ^Fnv, v: i16, ok: bool) {
	fnv_opt_u16(h, u16(v), ok)
}

// One table read for the metrics dump: its arrays, ranges and lookups.
Mtx_View :: struct {
	metrics:       []Long_Metric,
	bearings:      []font_types.Big_Endian(i16),
	metrics_range: Range(int),
	bearing_range: Range(int),
	min_range:     Range(int),
	min_bytes:     int,
	advance:       proc(env: rawptr, gid: font_types.Glyph_Id) -> (u16, bool),
	side_bearing:  proc(env: rawptr, gid: font_types.Glyph_Id) -> (i16, bool),
	records:       Glyph_Metric_Records,
	env:           rawptr,
}

// Reads one of the four metrics tables from `data` with `count` long
// metrics into `table` (its storage), returning the view of it.
Mtx_Reader :: proc(data: Font_Data, count: u32, table: rawptr) -> (view: Mtx_View, err: Read_Error)

read_hmtx_view :: proc(data: Font_Data, count: u32, table: rawptr) -> (view: Mtx_View, err: Read_Error) {
	t := (^Hmtx)(table)
	t^ = hmtx_read(data, u16(count)) or_return
	return Mtx_View {
			metrics = hmtx_h_metrics(t),
			bearings = hmtx_left_side_bearings(t),
			metrics_range = hmtx_h_metrics_byte_range(t),
			bearing_range = hmtx_left_side_bearings_byte_range(t),
			min_range = hmtx_min_byte_range(t),
			min_bytes = len(hmtx_min_table_bytes(t)),
			advance = proc(env: rawptr, gid: font_types.Glyph_Id) -> (u16, bool) {return hmtx_advance(
					(^Hmtx)(env),
					gid,
				)},
			side_bearing = proc(env: rawptr, gid: font_types.Glyph_Id) -> (i16, bool) {
				return hmtx_side_bearing((^Hmtx)(env), gid)
			},
			records = glyph_metric_records_from_hmtx(t^),
			env = t,
		},
		nil
}

read_hmtx_extended_view :: proc(data: Font_Data, count: u32, table: rawptr) -> (view: Mtx_View, err: Read_Error) {
	t := (^Hmtx_Extended)(table)
	t^ = hmtx_extended_read(data, count) or_return
	return Mtx_View {
			metrics = hmtx_extended_h_metrics(t),
			bearings = hmtx_extended_left_side_bearings(t),
			metrics_range = hmtx_extended_h_metrics_byte_range(t),
			bearing_range = hmtx_extended_left_side_bearings_byte_range(t),
			min_range = hmtx_extended_min_byte_range(t),
			min_bytes = len(hmtx_extended_min_table_bytes(t)),
			advance = proc(env: rawptr, gid: font_types.Glyph_Id) -> (u16, bool) {
				return hmtx_extended_advance((^Hmtx_Extended)(env), gid)
			},
			side_bearing = proc(env: rawptr, gid: font_types.Glyph_Id) -> (i16, bool) {
				return hmtx_extended_side_bearing((^Hmtx_Extended)(env), gid)
			},
			records = glyph_metric_records_from_hmtx_extended(t^),
			env = t,
		},
		nil
}

read_vmtx_view :: proc(data: Font_Data, count: u32, table: rawptr) -> (view: Mtx_View, err: Read_Error) {
	t := (^Vmtx)(table)
	t^ = vmtx_read(data, u16(count)) or_return
	return Mtx_View {
			metrics = vmtx_v_metrics(t),
			bearings = vmtx_top_side_bearings(t),
			metrics_range = vmtx_v_metrics_byte_range(t),
			bearing_range = vmtx_top_side_bearings_byte_range(t),
			min_range = vmtx_min_byte_range(t),
			min_bytes = len(vmtx_min_table_bytes(t)),
			advance = proc(env: rawptr, gid: font_types.Glyph_Id) -> (u16, bool) {return vmtx_advance(
					(^Vmtx)(env),
					gid,
				)},
			side_bearing = proc(env: rawptr, gid: font_types.Glyph_Id) -> (i16, bool) {
				return vmtx_side_bearing((^Vmtx)(env), gid)
			},
			records = glyph_metric_records_from_vmtx(t^),
			env = t,
		},
		nil
}

read_vmtx_extended_view :: proc(data: Font_Data, count: u32, table: rawptr) -> (view: Mtx_View, err: Read_Error) {
	t := (^Vmtx_Extended)(table)
	t^ = vmtx_extended_read(data, count) or_return
	return Mtx_View {
			metrics = vmtx_extended_v_metrics(t),
			bearings = vmtx_extended_top_side_bearings(t),
			metrics_range = vmtx_extended_v_metrics_byte_range(t),
			bearing_range = vmtx_extended_top_side_bearings_byte_range(t),
			min_range = vmtx_extended_min_byte_range(t),
			min_bytes = len(vmtx_extended_min_table_bytes(t)),
			advance = proc(env: rawptr, gid: font_types.Glyph_Id) -> (u16, bool) {
				return vmtx_extended_advance((^Vmtx_Extended)(env), gid)
			},
			side_bearing = proc(env: rawptr, gid: font_types.Glyph_Id) -> (i16, bool) {
				return vmtx_extended_side_bearing((^Vmtx_Extended)(env), gid)
			},
			records = glyph_metric_records_from_vmtx_extended(t^),
			env = t,
		},
		nil
}

lookups :: proc(d: ^Golden_Dump, label: string, n: u32, count: u32, view: ^Mtx_View) {
	h := fnv_make()
	for gid in 0 ..< n {
		g := font_types.Glyph_Id(gid)
		a, a_ok := view.advance(view.env, g)
		fnv_opt_u16(&h, a, a_ok)
		s, s_ok := view.side_bearing(view.env, g)
		fnv_opt_i16(&h, s, s_ok)
	}
	golden_line(d, "%s lookups 0..%d fnv 0x%016x", label, n, h.hash)
	ids := make([dynamic]u32, context.temp_allocator)
	for base in ([?]u32{0, count, n}) {
		for delta in -2 ..= 2 {
			id := i64(base) + i64(delta)
			if id >= 0 && id <= i64(max(u32)) {
				append(&ids, u32(id))
			}
		}
	}
	append(&ids, 0xFFFF, 0x1_0000, 0xFF_FFFF, max(u32))
	slice.sort(ids[:])
	for id in slice.unique(ids[:]) {
		g := font_types.Glyph_Id(id)
		a, a_ok := view.advance(view.env, g)
		s, s_ok := view.side_bearing(view.env, g)
		golden_line(d, "%s gid %d advance %s side_bearing %s", label, id, opt_text(a, a_ok), opt_text(s, s_ok))
	}
}

long_metrics_text :: proc(metrics: []Long_Metric, bearings: []font_types.Big_Endian(i16)) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "long %d bare %d", len(metrics), len(bearings))
	if len(metrics) > 0 {
		first := metrics[0]
		fmt.sbprintf(&b, " first (%d, %d)", long_metric_advance(first), long_metric_side_bearing(first))
		last := metrics[len(metrics) - 1]
		fmt.sbprintf(&b, " last (%d, %d)", long_metric_advance(last), long_metric_side_bearing(last))
	}
	if len(bearings) > 0 {
		fmt.sbprintf(&b, " first_bare %d", font_types.big_endian_get(bearings[0]))
		fmt.sbprintf(&b, " last_bare %d", font_types.big_endian_get(bearings[len(bearings) - 1]))
	}
	return strings.to_string(b)
}

dump_mtx :: proc(
	d: ^Golden_Dump,
	label: string,
	data: Font_Data,
	count: u32,
	max_count: u32,
	num_glyphs: u32,
	read: Mtx_Reader,
) {
	bytes := data.bytes
	lens := make([dynamic]int, context.temp_allocator)
	append(&lens, len(bytes))
	for n in ([?]int{usize_saturating_sub(len(bytes), 1), usize_saturating_sub(int(count) * 4, 1)}) {
		if n < len(bytes) && !slice.contains(lens[:], n) {
			append(&lens, n)
		}
	}
	for n, pass in lens {
		counts := make([dynamic]u32, context.temp_allocator)
		append(&counts, count)
		if pass == 0 {
			append(&counts, 0)
			if count < max_count {
				append(&counts, count + 1)
			}
		}
		for c in counts {
			sub := fmt.tprintf("%s len %d count %d", label, n, c)
			storage: struct #raw_union {
				h:  Hmtx,
				he: Hmtx_Extended,
				v:  Vmtx,
				ve: Vmtx_Extended,
			}
			view, err := read(Font_Data{bytes[:n]}, c, &storage)
			if err != nil {
				golden_line(d, "%s error %s", sub, error_text(err))
				continue
			}
			golden_line(
				d,
				"%s %s ranges %s %s %s min_table_bytes %d",
				sub,
				long_metrics_text(view.metrics, view.bearings),
				range_text(view.metrics_range),
				range_text(view.bearing_range),
				range_text(view.min_range),
				view.min_bytes,
			)
			n_ids := max(num_glyphs, u32(len(view.metrics) + len(view.bearings))) + 2
			lookups(d, sub, n_ids, c, &view)
			rec := view.records
			h := fnv_make()
			for gid in 0 ..< n_ids {
				g := font_types.Glyph_Id(gid)
				a, a_ok := glyph_metric_records_advance(&rec, g)
				fnv_opt_u16(&h, a, a_ok)
				s, s_ok := glyph_metric_records_side_bearing(&rec, g)
				fnv_opt_i16(&h, s, s_ok)
			}
			golden_line(d, "%s records %s fnv 0x%016x", sub, long_metrics_text(rec.metrics, rec.bearings), h.hash)
		}
	}
}

dump_head :: proc(d: ^Golden_Dump, data: Font_Data) {
	h, err := font_read_read(Head, data)
	if err != nil {
		golden_line(d, "head error %s", error_text(err))
		return
	}
	v := head_version(&h)
	golden_line(d, "head version %d.%d", v.major, v.minor)
	golden_line(d, "head font_revision %d", i32(head_font_revision(&h)))
	golden_line(
		d,
		"head checksum_adjustment 0x%08x magic_number 0x%08x",
		head_checksum_adjustment(&h),
		head_magic_number(&h),
	)
	flags := head_flags(&h)
	flags_debug := strings.builder_make(context.temp_allocator)
	flags_debug_format(&flags_debug, flags)
	golden_line(d, "head flags 0x%04x %s", transmute(u16)flags, strings.to_string(flags_debug))
	golden_line(d, "head units_per_em %d", head_units_per_em(&h))
	golden_line(d, "head created %d modified %d", i64(head_created(&h)), i64(head_modified(&h)))
	golden_line(d, "head bbox %d %d %d %d", head_x_min(&h), head_y_min(&h), head_x_max(&h), head_y_max(&h))
	style := head_mac_style(&h)
	style_debug := strings.builder_make(context.temp_allocator)
	mac_style_debug_format(&style_debug, style)
	golden_line(d, "head mac_style 0x%04x %s", transmute(u16)style, strings.to_string(style_debug))
	golden_line(
		d,
		"head lowest_rec_ppem %d font_direction_hint %d index_to_loc_format %d glyph_data_format %d",
		head_lowest_rec_ppem(&h),
		head_font_direction_hint(&h),
		head_index_to_loc_format(&h),
		head_glyph_data_format(&h),
	)
	golden_line(
		d,
		"head ranges %s %s %s %s %s %s",
		range_text(head_version_byte_range(&h)),
		range_text(head_flags_byte_range(&h)),
		range_text(head_created_byte_range(&h)),
		range_text(head_mac_style_byte_range(&h)),
		range_text(head_glyph_data_format_byte_range(&h)),
		range_text(head_min_byte_range(&h)),
	)
	golden_line(d, "head min_table_bytes %d bytes", len(head_min_table_bytes(&h)))
}

// The oracle's `hea_fields!`: `adv` is the advance maximum's text.
hea_fields :: proc(
	d: ^Golden_Dump,
	label: string,
	ascender, descender, line_gap: font_types.F_Word,
	adv: string,
	min1, min2, ext: font_types.F_Word,
	rise, run, offset, format: i16,
) {
	golden_line(d, "%s ascender %d descender %d line_gap %d", label, ascender, descender, line_gap)
	golden_line(d, "%s %s %d %d %d %d %d", label, adv, min1, min2, ext, rise, run)
	golden_line(d, "%s caret_offset %d metric_data_format %d", label, offset, format)
}

dump_selected_hhea :: proc(d: ^Golden_Dump, label: string, s: ^Selected_Hhea) {
	v := selected_hhea_version(s)
	golden_line(
		d,
		"%s %d %d.%d %d %d %d %d %d %d %d %d %d %d",
		label,
		selected_hhea_number_of_h_metrics(s),
		v.major,
		v.minor,
		selected_hhea_ascender(s),
		selected_hhea_descender(s),
		selected_hhea_line_gap(s),
		selected_hhea_advance_width_max(s),
		selected_hhea_min_left_side_bearing(s),
		selected_hhea_min_right_side_bearing(s),
		selected_hhea_x_max_extent(s),
		selected_hhea_caret_slope_rise(s),
		selected_hhea_caret_slope_run(s),
		selected_hhea_caret_offset(s),
	)
	golden_line(d, "%s metric_data_format %d", label, selected_hhea_metric_data_format(s))
}

dump_hhea :: proc(d: ^Golden_Dump, data: Font_Data) -> (count: u16, ok: bool) {
	h, err := font_read_read(Hhea, data)
	if err != nil {
		golden_line(d, "hhea error %s", error_text(err))
		return
	}
	v := hhea_version(&h)
	golden_line(d, "hhea version %d.%d", v.major, v.minor)
	hea_fields(
		d,
		"hhea",
		hhea_ascender(&h),
		hhea_descender(&h),
		hhea_line_gap(&h),
		fmt.tprintf("advance_width_max %d", hhea_advance_width_max(&h)),
		hhea_min_left_side_bearing(&h),
		hhea_min_right_side_bearing(&h),
		hhea_x_max_extent(&h),
		hhea_caret_slope_rise(&h),
		hhea_caret_slope_run(&h),
		hhea_caret_offset(&h),
		hhea_metric_data_format(&h),
	)
	long := hhea_number_of_h_metrics(&h)
	golden_line(
		d,
		"hhea number_of_h_metrics %d %d ranges %s %s %s",
		hhea_number_of_h_metrics(&h),
		long,
		range_text(hhea_reserved1_byte_range(&h)),
		range_text(hhea_number_of_h_metrics_byte_range(&h)),
		range_text(hhea_min_byte_range(&h)),
	)
	selected: Selected_Hhea = h
	dump_selected_hhea(d, "hhea selected", &selected)
	return hhea_number_of_h_metrics(&h), true
}

dump_hhea_extended :: proc(d: ^Golden_Dump, data: Font_Data) -> (count: u32, ok: bool) {
	h, err := font_read_read(Hhea_Extended, data)
	if err != nil {
		golden_line(d, "HHEA error %s", error_text(err))
		return
	}
	v := hhea_extended_version(&h)
	golden_line(d, "HHEA version %d.%d", v.major, v.minor)
	hea_fields(
		d,
		"HHEA",
		hhea_extended_ascender(&h),
		hhea_extended_descender(&h),
		hhea_extended_line_gap(&h),
		fmt.tprintf("advance_width_max %d", hhea_extended_advance_width_max(&h)),
		hhea_extended_min_left_side_bearing(&h),
		hhea_extended_min_right_side_bearing(&h),
		hhea_extended_x_max_extent(&h),
		hhea_extended_caret_slope_rise(&h),
		hhea_extended_caret_slope_run(&h),
		hhea_extended_caret_offset(&h),
		hhea_extended_metric_data_format(&h),
	)
	golden_line(
		d,
		"HHEA number_of_h_metrics %d ranges %s %s",
		hhea_extended_number_of_h_metrics(&h),
		range_text(hhea_extended_number_of_h_metrics_byte_range(&h)),
		range_text(hhea_extended_min_byte_range(&h)),
	)
	selected: Selected_Hhea = h
	dump_selected_hhea(d, "HHEA selected", &selected)
	return hhea_extended_number_of_h_metrics(&h), true
}

dump_selected_vhea :: proc(d: ^Golden_Dump, label: string, s: ^Selected_Vhea) {
	golden_line(
		d,
		"%s %d %s %d %d %d %d %d %d %d %d %d %d",
		label,
		selected_vhea_number_of_long_ver_metrics(s),
		version_text(selected_vhea_version(s)),
		selected_vhea_ascender(s),
		selected_vhea_descender(s),
		selected_vhea_line_gap(s),
		selected_vhea_advance_height_max(s),
		selected_vhea_min_top_side_bearing(s),
		selected_vhea_min_bottom_side_bearing(s),
		selected_vhea_y_max_extent(s),
		selected_vhea_caret_slope_rise(s),
		selected_vhea_caret_slope_run(s),
		selected_vhea_caret_offset(s),
	)
	golden_line(d, "%s metric_data_format %d", label, selected_vhea_metric_data_format(s))
}

dump_vhea :: proc(d: ^Golden_Dump, data: Font_Data) -> (count: u16, ok: bool) {
	h, err := font_read_read(Vhea, data)
	if err != nil {
		golden_line(d, "vhea error %s", error_text(err))
		return
	}
	golden_line(d, "vhea version %s", version_text(vhea_version(&h)))
	hea_fields(
		d,
		"vhea",
		vhea_ascender(&h),
		vhea_descender(&h),
		vhea_line_gap(&h),
		fmt.tprintf("advance_height_max %d", vhea_advance_height_max(&h)),
		vhea_min_top_side_bearing(&h),
		vhea_min_bottom_side_bearing(&h),
		vhea_y_max_extent(&h),
		vhea_caret_slope_rise(&h),
		vhea_caret_slope_run(&h),
		vhea_caret_offset(&h),
		vhea_metric_data_format(&h),
	)
	golden_line(
		d,
		"vhea number_of_long_ver_metrics %d ranges %s %s",
		vhea_number_of_long_ver_metrics(&h),
		range_text(vhea_number_of_long_ver_metrics_byte_range(&h)),
		range_text(vhea_min_byte_range(&h)),
	)
	selected: Selected_Vhea = h
	dump_selected_vhea(d, "vhea selected", &selected)
	return vhea_number_of_long_ver_metrics(&h), true
}

dump_vhea_extended :: proc(d: ^Golden_Dump, data: Font_Data) -> (count: u32, ok: bool) {
	h, err := font_read_read(Vhea_Extended, data)
	if err != nil {
		golden_line(d, "VHEA error %s", error_text(err))
		return
	}
	golden_line(d, "VHEA version %s", version_text(vhea_extended_version(&h)))
	hea_fields(
		d,
		"VHEA",
		vhea_extended_ascender(&h),
		vhea_extended_descender(&h),
		vhea_extended_line_gap(&h),
		fmt.tprintf("advance_height_max %d", vhea_extended_advance_height_max(&h)),
		vhea_extended_min_top_side_bearing(&h),
		vhea_extended_min_bottom_side_bearing(&h),
		vhea_extended_y_max_extent(&h),
		vhea_extended_caret_slope_rise(&h),
		vhea_extended_caret_slope_run(&h),
		vhea_extended_caret_offset(&h),
		vhea_extended_metric_data_format(&h),
	)
	golden_line(
		d,
		"VHEA number_of_long_ver_metrics %d ranges %s %s",
		vhea_extended_number_of_long_ver_metrics(&h),
		range_text(vhea_extended_number_of_long_ver_metrics_byte_range(&h)),
		range_text(vhea_extended_min_byte_range(&h)),
	)
	selected: Selected_Vhea = h
	dump_selected_vhea(d, "VHEA selected", &selected)
	return vhea_extended_number_of_long_ver_metrics(&h), true
}

maxp_fields_text :: proc(m: ^Maxp) -> string {
	fields := [?]string {
		opt_text(maxp_max_points(m)),
		opt_text(maxp_max_contours(m)),
		opt_text(maxp_max_composite_points(m)),
		opt_text(maxp_max_composite_contours(m)),
		opt_text(maxp_max_zones(m)),
		opt_text(maxp_max_twilight_points(m)),
		opt_text(maxp_max_storage(m)),
		opt_text(maxp_max_function_defs(m)),
		opt_text(maxp_max_instruction_defs(m)),
		opt_text(maxp_max_stack_elements(m)),
		opt_text(maxp_max_size_of_instructions(m)),
		opt_text(maxp_max_component_elements(m)),
		opt_text(maxp_max_component_depth(m)),
	}
	return strings.join(fields[:], " ", context.temp_allocator)
}

maxp_extended_fields_text :: proc(m: ^Maxp_Extended) -> string {
	fields := [?]string {
		opt_text(maxp_extended_max_points(m)),
		opt_text(maxp_extended_max_contours(m)),
		opt_text(maxp_extended_max_composite_points(m)),
		opt_text(maxp_extended_max_composite_contours(m)),
		opt_text(maxp_extended_max_zones(m)),
		opt_text(maxp_extended_max_twilight_points(m)),
		opt_text(maxp_extended_max_storage(m)),
		opt_text(maxp_extended_max_function_defs(m)),
		opt_text(maxp_extended_max_instruction_defs(m)),
		opt_text(maxp_extended_max_stack_elements(m)),
		opt_text(maxp_extended_max_size_of_instructions(m)),
		opt_text(maxp_extended_max_component_elements(m)),
		opt_text(maxp_extended_max_component_depth(m)),
	}
	return strings.join(fields[:], " ", context.temp_allocator)
}

selected_maxp_fields_text :: proc(m: ^Selected_Maxp) -> string {
	fields := [?]string {
		opt_text(selected_maxp_max_points(m)),
		opt_text(selected_maxp_max_contours(m)),
		opt_text(selected_maxp_max_composite_points(m)),
		opt_text(selected_maxp_max_composite_contours(m)),
		opt_text(selected_maxp_max_zones(m)),
		opt_text(selected_maxp_max_twilight_points(m)),
		opt_text(selected_maxp_max_storage(m)),
		opt_text(selected_maxp_max_function_defs(m)),
		opt_text(selected_maxp_max_instruction_defs(m)),
		opt_text(selected_maxp_max_stack_elements(m)),
		opt_text(selected_maxp_max_size_of_instructions(m)),
		opt_text(selected_maxp_max_component_elements(m)),
		opt_text(selected_maxp_max_component_depth(m)),
	}
	return strings.join(fields[:], " ", context.temp_allocator)
}

dump_selected_maxp :: proc(d: ^Golden_Dump, label: string, s: ^Selected_Maxp) {
	golden_line(
		d,
		"%s %d %s %s",
		label,
		selected_maxp_num_glyphs(s),
		version_text(selected_maxp_version(s)),
		selected_maxp_fields_text(s),
	)
}

dump_maxp :: proc(d: ^Golden_Dump, data: Font_Data) -> (glyphs: u32, ok: bool) {
	m, err := font_read_read(Maxp, data)
	if err != nil {
		golden_line(d, "maxp error %s", error_text(err))
	} else {
		golden_line(d, "maxp version %s num_glyphs %d", version_text(maxp_version(&m)), maxp_num_glyphs(&m))
		golden_line(d, "maxp fields %s", maxp_fields_text(&m))
		golden_line(
			d,
			"maxp ranges %s %s %s",
			range_text(maxp_max_points_byte_range(&m)),
			range_text(maxp_max_component_depth_byte_range(&m)),
			range_text(maxp_min_byte_range(&m)),
		)
		s: Selected_Maxp = m
		dump_selected_maxp(d, "maxp selected", &s)
		glyphs, ok = selected_maxp_num_glyphs(&s), true
	}
	// Truncated copies: the optional fields appear as the data allows.
	bytes := data.bytes
	for n in 0 ..= min(len(bytes), 40) {
		t, t_err := font_read_read(Maxp, Font_Data{bytes[:n]})
		if t_err != nil {
			golden_line(d, "maxp trunc %d error %s", n, error_text(t_err))
		} else {
			golden_line(d, "maxp trunc %d %s", n, maxp_fields_text(&t))
		}
	}
	return
}

dump_maxp_extended :: proc(d: ^Golden_Dump, data: Font_Data) {
	m, err := font_read_read(Maxp_Extended, data)
	if err != nil {
		golden_line(d, "MAXP error %s", error_text(err))
	} else {
		golden_line(
			d,
			"MAXP version %s num_glyphs %d",
			version_text(maxp_extended_version(&m)),
			font_types.uint24_to_u32(maxp_extended_num_glyphs(&m)),
		)
		golden_line(d, "MAXP fields %s", maxp_extended_fields_text(&m))
		golden_line(
			d,
			"MAXP ranges %s %s %s",
			range_text(maxp_extended_max_points_byte_range(&m)),
			range_text(maxp_extended_max_component_depth_byte_range(&m)),
			range_text(maxp_extended_min_byte_range(&m)),
		)
		s: Selected_Maxp = m
		dump_selected_maxp(d, "MAXP selected", &s)
	}
	bytes := data.bytes
	for n in 0 ..= min(len(bytes), 40) {
		t, t_err := font_read_read(Maxp_Extended, Font_Data{bytes[:n]})
		if t_err != nil {
			golden_line(d, "MAXP trunc %d error %s", n, error_text(t_err))
		} else {
			golden_line(d, "MAXP trunc %d %s", n, maxp_extended_fields_text(&t))
		}
	}
}

// Truncation lengths of a header table: empty, one short of its minimum
// size, its minimum size.
dump_header_truncations :: proc(d: ^Golden_Dump, label: string, data: Font_Data, min_size: int, $T: typeid) {
	bytes := data.bytes
	for n in ([?]int{0, usize_saturating_sub(min_size, 1), min_size}) {
		if n > len(bytes) {
			continue
		}
		_, err := font_read_read(T, Font_Data{bytes[:n]})
		if err == nil {
			golden_line(d, "%s trunc %d ok", label, n)
		} else {
			golden_line(d, "%s trunc %d error %s", label, n, error_text(err))
		}
	}
}

dump_font :: proc(d: ^Golden_Dump, font: ^Font_Ref) {
	if data, ok := font_ref_table_data(font, HEAD_TAG); ok {
		dump_head(d, data)
		dump_header_truncations(d, "head", data, HEAD_MIN_SIZE, Head)
	} else {
		golden_line(d, "head missing")
	}
	num_glyphs: u32
	if data, ok := font_ref_table_data(font, MAXP_TAG); ok {
		num_glyphs, _ = dump_maxp(d, data)
	} else {
		golden_line(d, "maxp missing")
	}
	if data, ok := font_ref_table_data(font, MAXP_EXTENDED_TAG); ok {
		dump_maxp_extended(d, data)
	}

	hcount: u16
	hcount_ok: bool
	if data, ok := font_ref_table_data(font, HHEA_TAG); ok {
		dump_header_truncations(d, "hhea", data, HHEA_MIN_SIZE, Hhea)
		hcount, hcount_ok = dump_hhea(d, data)
	} else {
		golden_line(d, "hhea missing")
	}
	hmtx_data, hmtx_ok := font_ref_table_data(font, HMTX_TAG)
	if hmtx_ok && hcount_ok {
		dump_mtx(d, "hmtx", hmtx_data, u32(hcount), u32(max(u16)), num_glyphs, read_hmtx_view)
	} else {
		golden_line(d, "hmtx present %v", hmtx_ok)
	}
	hcount_ext: u32
	hcount_ext_ok: bool
	if data, ok := font_ref_table_data(font, HHEA_EXTENDED_TAG); ok {
		dump_header_truncations(d, "HHEA", data, HHEA_EXTENDED_MIN_SIZE, Hhea_Extended)
		hcount_ext, hcount_ext_ok = dump_hhea_extended(d, data)
	}
	if data, ok := font_ref_table_data(font, HMTX_EXTENDED_TAG); ok && hcount_ext_ok {
		dump_mtx(d, "HMTX", data, hcount_ext, max(u32), num_glyphs, read_hmtx_extended_view)
	}

	vcount: u16
	vcount_ok: bool
	if data, ok := font_ref_table_data(font, VHEA_TAG); ok {
		dump_header_truncations(d, "vhea", data, VHEA_MIN_SIZE, Vhea)
		vcount, vcount_ok = dump_vhea(d, data)
	} else {
		golden_line(d, "vhea missing")
	}
	vmtx_data, vmtx_ok := font_ref_table_data(font, VMTX_TAG)
	if vmtx_ok && vcount_ok {
		dump_mtx(d, "vmtx", vmtx_data, u32(vcount), u32(max(u16)), num_glyphs, read_vmtx_view)
	} else {
		golden_line(d, "vmtx present %v", vmtx_ok)
	}
	vcount_ext: u32
	vcount_ext_ok: bool
	if data, ok := font_ref_table_data(font, VHEA_EXTENDED_TAG); ok {
		dump_header_truncations(d, "VHEA", data, VHEA_EXTENDED_MIN_SIZE, Vhea_Extended)
		vcount_ext, vcount_ext_ok = dump_vhea_extended(d, data)
	}
	if data, ok := font_ref_table_data(font, VMTX_EXTENDED_TAG); ok && vcount_ext_ok {
		dump_mtx(d, "VMTX", data, vcount_ext, max(u32), num_glyphs, read_vmtx_extended_view)
	}
}

dump_metrics_file :: proc(d: ^Golden_Dump, data: []u8) {
	it := font_ref_fonts(data)
	for i := 0;; i += 1 {
		font, err := font_ref_fonts_next(&it) or_break
		if err != nil {
			golden_line(d, "font %d error %s", i, error_text(err))
			continue
		}
		golden_line(d, "font %d", i)
		dump_font(d, &font)
	}
}

@(test)
port__tables__metrics_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_metrics_file(&d, data)
		golden_expect(t, fmt.tprintf("metrics-tables-01/%s.metrics.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
	}
	for name in SYNTH_FONTS {
		data := read_testdata_font(t, name) or_continue
		d := golden_dump_make()
		dump_metrics_file(&d, data)
		golden_expect(t, fmt.tprintf("metrics-tables-01/%s.metrics.txt", name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
	}
}
