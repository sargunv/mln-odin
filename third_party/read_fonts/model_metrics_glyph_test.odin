#+test
#+private file
package mln_third_party_read_fonts

// The fonts are under testdata/ (testdata/model-metrics-01/README.md says where
// each comes from), and the extended ones are built below.

import "core:fmt"
import "core:hash"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

TINOS_SUBSET :: "model-font-01/fonts/tinos_subset.ttf"
VAZIRMATN_VAR :: "model-font-01/fonts/vazirmatn_var_trimmed.ttf"
MATERIAL_SYMBOLS_SUBSET :: "model-varc-01/fonts/material_symbols_subset.ttf"
CJK_6868 :: "model-varc-01/fonts/varc-6868.ttf"
NOTO_SANS_JP_CFF :: "cff-02/NotoSansJP-Regular.subset.otf"
CFF2_FONT :: "cff-02/NotoSansJP-VF.subset.otf"
CANTARELL_VF_TRIMMED :: "cff-02/cantarell_vf_trimmed.ttf"
NOTO_SERIF_DISPLAY_TRIMMED :: "cff-01/noto-serif-display-trimmed.ttf"
NOTO_SERIF_REGULAR_SUBSET_PFA :: "type1-01/notoserif-regular.subset.pfa"
NOTO_SERIF_REGULAR_SUBSET_PFB :: "type1-01/notoserif-regular.subset.pfb"
AMSTELVAR_AVAR2_A :: "model-font-02/fonts/Amstelvar-avar2.A.ttf"
MPLUS1CODE_VERTICAL_SUBSET :: "model-font-02/fonts/mplus1code_vertical_subset.ttf"
NAMES_ONLY :: "model-font-02/fonts/names_only.ttf"
VORG_FONT :: "model-charmap-01/fonts/vorg.ttf"
CBDT :: "model-bitmap-01/fonts/cbdt.ttf"
COLRV0V1 :: "model-color-01/fonts/test_glyphs-glyf_colr_1.ttf"
COLRV0V1_VARIABLE :: "model-color-01/fonts/test_glyphs-glyf_colr_1_variable.ttf"
NEGATIVE_VAR_ADVANCES :: "model-metrics-01/fonts/negative_var_advances.ttf"

F48 :: font_types.F48_Dot16
F26 :: font_types.F26_Dot6
Glyph_Id :: font_types.Glyph_Id
Extents_F48 :: Glyph_Extents(font_types.F48_Dot16)
Extents_F32 :: Glyph_Extents(f32)

unit :: font_types.f48_dot16_from_i32

exact :: font_types.f48_dot16_from_f64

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

// A font that owns a copy of `data`. Destroy it with `font_destroy`.
font_from :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (font: Font, ok: bool) {
	font, ok = font_make(source_from_blob(blob_from_dynamic(slice.clone_to_dynamic(data))), 0)
	testing.expect(t, ok, "not a font", loc = loc)
	return font, ok
}

// The font of `testdata/<rel>`. Destroy it with `font_destroy`.
font_of :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (font: Font, ok: bool) {
	data := read_testdata(t, rel, loc) or_return
	defer delete(data)
	return font_from(t, data, loc)
}

// The font in `data`, which it borrows.
font_ref_of :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (font: Font_Ref, ok: bool) {
	err: Read_Error
	font, err = font_ref_make(data)
	testing.expect_value(t, err, nil, loc = loc)
	return font, err == nil
}

// `font` with its one axis at `coord`. Destroy it with `font_destroy`.
at :: proc(font: ^Font, coord: f32) -> Font {
	coords := [1]Normalized_Coord{font_types.f2_dot14_from_f32(coord)}
	return instance_builder_build(instance_builder_normalized_coords(font_instance_builder(font), coords[:]))
}

// The glyphs from 0 to `count - 1`, in temporary memory.
glyph_ids :: proc(count: u32) -> []Glyph_Id {
	glyphs := make([]Glyph_Id, count, context.temp_allocator)
	for &glyph, i in glyphs {
		glyph = font_types.Glyph_Id(u32(i))
	}
	return glyphs
}

// `assert_eq!(actual, expected, "glyph {glyph}")`.
expect_glyph :: proc(t: ^testing.T, glyph: Glyph_Id, actual, expected: $T, loc := #caller_location) {
	testing.expectf(t, actual == expected, "glyph %d: got %v, expected %v", u32(glyph), actual, expected, loc = loc)
}

// Where the directory puts `tag`'s table in the file.
table_offset :: proc(t: ^testing.T, font: ^Font_Ref, tag: font_types.Tag) -> int {
	for record in table_directory_table_records(&font.table_directory) {
		if table_record_tag(record) == tag {
			return int(table_record_offset(record))
		}
	}
	testing.expectf(t, false, "no table %v", tag)
	return 0
}

put_u16 :: proc(bytes_: []u8, value: u16) {
	bytes_[0], bytes_[1] = u8(value >> 8), u8(value) // truncating
}

// ---------------------------------------------------------------------------
// Batches with the identity as `convert`.
// ---------------------------------------------------------------------------

keep_f48 :: proc(value: F48) -> F48 {
	return value
}

h_batch :: proc(metrics: ^Glyph_Metrics, glyphs: []Glyph_Id, out: []F48) {
	glyph_metrics_h_advance_batched(metrics, keep_f48, Glyph_Slots(F48){glyphs, out}, glyph_slots_next)
}

v_batch :: proc(metrics: ^Glyph_Metrics, glyphs: []Glyph_Id, out: []F48) {
	glyph_metrics_v_advance_batched(metrics, keep_f48, Glyph_Slots(F48){glyphs, out}, glyph_slots_next)
}

origin_batch :: proc(metrics: ^Glyph_Metrics, glyphs: []Glyph_Id, out: []F48) {
	glyph_metrics_v_origin_y_batched(metrics, keep_f48, Glyph_Slots(F48){glyphs, out}, glyph_slots_next)
}

extents_batch :: proc(metrics: ^Glyph_Metrics, glyphs: []Glyph_Id, out: []Maybe(Extents_F48)) {
	glyph_metrics_extents_batched(
		metrics,
		proc(extents: Maybe(Extents_F48)) -> Maybe(Extents_F48) {return extents},
		Glyph_Slots(Maybe(Extents_F48)){glyphs, out},
		glyph_slots_next,
	)
}

scaled_h_batch :: proc(metrics: ^Scaled_Glyph_Metrics($S, $V), glyphs: []Glyph_Id, out: []V) {
	scaled_glyph_metrics_h_advance_batched(
		metrics,
		proc(value: V, _: ^Scaled_Glyph_Metrics(S, V)) -> V {return value},
		Glyph_Slots(V){glyphs, out},
		glyph_slots_next,
		metrics,
	)
}

scaled_v_batch :: proc(metrics: ^Scaled_Glyph_Metrics($S, $V), glyphs: []Glyph_Id, out: []V) {
	scaled_glyph_metrics_v_advance_batched(
		metrics,
		proc(value: V, _: ^Scaled_Glyph_Metrics(S, V)) -> V {return value},
		Glyph_Slots(V){glyphs, out},
		glyph_slots_next,
		metrics,
	)
}

scaled_origin_batch :: proc(metrics: ^Scaled_Glyph_Metrics($S, $V), glyphs: []Glyph_Id, out: []V) {
	scaled_glyph_metrics_v_origin_y_batched(
		metrics,
		proc(value: V) -> V {return value},
		Glyph_Slots(V){glyphs, out},
		glyph_slots_next,
	)
}

scaled_extents_batch :: proc(
	metrics: ^Scaled_Glyph_Metrics($S, $V),
	glyphs: []Glyph_Id,
	out: []Maybe(Glyph_Extents(V)),
) {
	scaled_glyph_metrics_extents_batched(
		metrics,
		proc(extents: Maybe(Glyph_Extents(V)), _: ^Scaled_Glyph_Metrics(S, V)) -> Maybe(Glyph_Extents(V)) {
			return extents
		},
		Glyph_Slots(Maybe(Glyph_Extents(V))){glyphs, out},
		glyph_slots_next,
		metrics,
	)
}

// ---------------------------------------------------------------------------
// Fonts whose tables arrive one at a time
// ---------------------------------------------------------------------------

// What a table function was asked for, in order. It outlives the font.
Asked :: struct {
	mutex: sync.Mutex,
	tags:  [dynamic]font_types.Tag, // guarded by mutex
}

asked_destroy :: proc(asked: ^Asked) {
	delete(asked.tags)
}

asked_count :: proc(asked: ^Asked, tag: string) -> int {
	sync.mutex_lock(&asked.mutex)
	defer sync.mutex_unlock(&asked.mutex)
	count := 0
	for seen in asked.tags {
		seen := seen
		if string(seen[:]) == tag {
			count += 1
		}
	}
	return count
}

asked_for :: proc(asked: ^Asked, tag: string) -> bool {
	return asked_count(asked, tag) > 0
}

// The captures of a table function over the font in `data`.
Table_Env :: struct {
	data:          []u8, // Borrowed: valid while the font is.
	asked:         ^Asked, // Borrowed: valid while the font is; nil when not recorded.
	hide:          []font_types.Tag, // Borrowed: valid while the font is.
	// The font that provides `VORG` instead of `data`; nil for none.
	vorg:          []u8, // Borrowed: valid while the font is.
	// Changes the copy of a table before it is provided; nil for none.
	edit:          proc(e: ^Table_Env, tag: font_types.Tag, bytes_: ^[dynamic]u8),
	at:            int, // `edit`'s
	first, second: i16, // `edit`'s
}

// A font whose tables arrive one at a time. Destroy it with `font_destroy`.
callback_font :: proc(t: ^testing.T, env: Table_Env, loc := #caller_location) -> (font: Font, ok: bool) {
	table_fn := support.arc_closure_create(
		env,
		Table_Fn(proc(env: rawptr, tag: font_types.Tag) -> (blob: Blob, ok: bool) {
				e := (^Table_Env)(env)
				if e.asked != nil {
					sync.mutex_lock(&e.asked.mutex)
					append(&e.asked.tags, tag)
					sync.mutex_unlock(&e.asked.mutex)
				}
				if slice.contains(e.hide, tag) {
					return {}, false
				}
				data := e.data
				if e.vorg != nil && tag == (font_types.Tag{'V', 'O', 'R', 'G'}) {
					data = e.vorg
				}
				font, err := font_ref_make(data)
				if err != nil {
					return {}, false
				}
				table, found := font_ref_table_data(&font, tag)
				if !found {
					return {}, false
				}
				bytes := slice.clone_to_dynamic(table.bytes)
				if e.edit != nil {
					e.edit(e, tag, &bytes)
				}
				return blob_from_dynamic(bytes), true
			}),
	)
	font, ok = font_make(Source(table_function_make(table_fn)), 0)
	testing.expect(t, ok, "not a font", loc = loc)
	return font, ok
}

// ---------------------------------------------------------------------------
// The fonts with extended tables, built here
// ---------------------------------------------------------------------------

Raw_Table :: struct {
	tag:   font_types.Tag,
	bytes: []u8,
}

push_u16 :: proc(data: ^[dynamic]u8, value: u16) {
	append(data, u8(value >> 8), u8(value)) // truncating
}

push_i16 :: proc(data: ^[dynamic]u8, value: i16) {
	push_u16(data, u16(value)) // the bits
}

push_u24 :: proc(data: ^[dynamic]u8, value: u32) {
	append(data, u8(value >> 16), u8(value >> 8), u8(value)) // truncating
}

push_u32 :: proc(data: ^[dynamic]u8, value: u32) {
	push_u16(data, u16(value >> 16))
	push_u16(data, u16(value)) // truncating
}

// Builds an SFNT from raw tables without calculating checksums. The result
// is in temporary memory, as every table here is.
extended_font :: proc(raw_tables: []Raw_Table) -> []u8 {
	tables := slice.clone(raw_tables, context.temp_allocator)
	slice.sort_by(tables, proc(a, b: Raw_Table) -> bool {
		a, b := a, b
		return string(a.tag[:]) < string(b.tag[:])
	})
	size := 12 + 16 * len(tables)
	for table in tables {
		size += (len(table.bytes) + 3) & ~int(3)
	}
	data := make([dynamic]u8, 0, size, context.temp_allocator)
	push_u32(&data, 0x00010000)
	push_u16(&data, u16(len(tables)))
	resize(&data, 12)
	offset := 12 + 16 * len(tables)
	for table in tables {
		tag := table.tag
		append(&data, ..tag[:])
		push_u32(&data, 0)
		push_u32(&data, u32(offset))
		push_u32(&data, u32(len(table.bytes)))
		offset += (len(table.bytes) + 3) & ~int(3)
	}
	for table in tables {
		append(&data, ..table.bytes)
		resize(&data, (len(data) + 3) & ~int(3))
	}
	return data[:]
}

bytes_make :: proc(len_ := 0) -> [dynamic]u8 {
	return make([dynamic]u8, len_, context.temp_allocator)
}

// Builds a version 0.5 maximum profile with a 16- or 24-bit count.
extended_maxp :: proc(count: u32, extended: bool) -> [dynamic]u8 {
	data := bytes_make()
	push_u32(&data, 0x00005000)
	if extended {
		push_u24(&data, count)
	} else {
		push_u16(&data, u16(count))
	}
	return data
}

// Builds a metric header with a 16- or 32-bit long-metric count.
extended_metric_header :: proc(count: u32, extended: bool, vertical: bool) -> []u8 {
	data := bytes_make()
	push_u32(&data, 0x00011000 if vertical else 0x00010000)
	for value in ([15]i16{800, -200, 50, 2000, -100, -100, 2000, 1, 0, 0, 0, 0, 0, 0, 0}) {
		push_i16(&data, value)
	}
	if extended {
		push_u32(&data, count)
	} else {
		push_u16(&data, u16(count))
	}
	return data[:]
}

// Builds long metric records followed by trailing side bearings.
extended_metric_data :: proc(count, trailing: u32, advance: u16) -> []u8 {
	data := bytes_make()
	for i in 0 ..< count {
		push_u16(&data, advance + u16(i % 100))
		push_i16(&data, -i16(i % 300))
	}
	for i in 0 ..< trailing {
		push_i16(&data, -(10 + i16(i)))
	}
	return data[:]
}

extended_head :: proc() -> []u8 {
	head := bytes_make(54)
	head[1] = 1
	put_u16(head[18:], 1000)
	return head[:]
}

// Builds independent legacy/extended metrics, optionally with an outline tag.
// Extended metrics cover 70,002 glyphs; legacy metrics cover three.
metrics_font :: proc(extended, legacy: bool, outline_tag: Maybe(font_types.Tag)) -> []u8 {
	tables := make([dynamic]Raw_Table, context.temp_allocator)
	head := extended_head()
	append(&tables, Raw_Table{{'h', 'e', 'a', 'd'}, head})
	if extended {
		maxp := extended_maxp(70002, true)
		append(
			&tables,
			Raw_Table{{'M', 'A', 'X', 'P'}, maxp[:]},
			Raw_Table{{'H', 'H', 'E', 'A'}, extended_metric_header(70000, true, false)},
			Raw_Table{{'H', 'M', 'T', 'X'}, extended_metric_data(70000, 2, 1000)},
			Raw_Table{{'V', 'H', 'E', 'A'}, extended_metric_header(70000, true, true)},
			Raw_Table{{'V', 'M', 'T', 'X'}, extended_metric_data(70000, 2, 1200)},
		)
	}
	if legacy {
		maxp := extended_maxp(3, false)
		append(
			&tables,
			Raw_Table{{'m', 'a', 'x', 'p'}, maxp[:]},
			Raw_Table{{'h', 'h', 'e', 'a'}, extended_metric_header(2, false, false)},
			Raw_Table{{'h', 'm', 't', 'x'}, extended_metric_data(2, 1, 500)},
			Raw_Table{{'v', 'h', 'e', 'a'}, extended_metric_header(2, false, true)},
			Raw_Table{{'v', 'm', 't', 'x'}, extended_metric_data(2, 1, 600)},
		)
	}
	if tag, ok := outline_tag.?; ok {
		append(&tables, Raw_Table{tag, {}})
	}
	return extended_font(tables[:])
}

Simple_Point :: struct {
	x, y: i16,
	flag: u8,
}

// Builds a one-contour glyph using uncompressed coordinates and curve flags.
extended_simple_glyph :: proc(points: []Simple_Point) -> []u8 {
	x_min, y_min, x_max, y_max := points[0].x, points[0].y, points[0].x, points[0].y
	for p in points {
		x_min, y_min = min(x_min, p.x), min(y_min, p.y)
		x_max, y_max = max(x_max, p.x), max(y_max, p.y)
	}
	data := bytes_make()
	for value in ([5]i16{1, x_min, y_min, x_max, y_max}) {
		push_i16(&data, value)
	}
	push_u16(&data, u16(len(points) - 1))
	push_u16(&data, 0)
	for p in points {
		append(&data, p.flag)
	}
	for axis in 0 ..< 2 {
		previous: i16
		for p in points {
			value := p.x if axis == 0 else p.y
			push_i16(&data, value - previous)
			previous = value
		}
	}
	resize(&data, (len(data) + 1) & ~int(1))
	return data[:]
}

extended_locations :: proc(offsets: []u32, long: bool) -> []u8 {
	data := bytes_make()
	for offset in offsets {
		if long {
			push_u32(&data, offset)
		} else {
			push_u16(&data, u16(offset / 2))
		}
	}
	return data[:]
}

extended_profile :: proc(count: u32, extended: bool) -> []u8 {
	data := extended_maxp(count, extended)
	put_u16(data[0:], 1)
	put_u16(data[2:], 0)
	resize(&data, len(data) + 26)
	return data[:]
}

// The tables of `outlines_font`.
outlines_tables :: proc(extended, legacy, extended_metrics, long_loca: bool) -> [dynamic]Raw_Table {
	count: u32 = 65537 if extended else 3
	head := extended_head()
	put_u16(head[50:], 1 if long_loca else 0)
	tables := make([dynamic]Raw_Table, context.temp_allocator)
	append(&tables, Raw_Table{{'h', 'e', 'a', 'd'}, head})
	if extended {
		glyf := bytes_make()
		for value in ([5]i16{-1, 0, 0, 80, 80}) {
			push_i16(&glyf, value)
		}
		push_u16(&glyf, 0x2002)
		append(&glyf, 1, 0, 0) // Glyph 65,536.
		append(&glyf, 0, 0, 0) // Byte offsets and padding.
		offsets := make([]u32, count + 1, context.temp_allocator)
		slice.fill(offsets, u32(len(glyf)))
		offsets[0] = 0
		offsets[1] = 0
		append(&glyf, ..extended_simple_glyph({{0, 0, 0x80}, {80, 0, 0x80}, {80, 80, 0x80}, {0, 80, 0x80}}))
		offsets[count] = u32(len(glyf))
		append(
			&tables,
			Raw_Table{{'M', 'A', 'X', 'P'}, extended_profile(count, true)},
			Raw_Table{{'G', 'L', 'Y', 'F'}, glyf[:]},
			Raw_Table{{'L', 'O', 'C', 'A'}, extended_locations(offsets, long_loca)},
		)
	}
	if legacy {
		glyph := extended_simple_glyph({{0, 0, 1}, {10, 0, 1}, {10, 10, 1}})
		end := u32(len(glyph))
		append(
			&tables,
			Raw_Table{{'m', 'a', 'x', 'p'}, extended_profile(3, false)},
			Raw_Table{{'g', 'l', 'y', 'f'}, glyph},
			Raw_Table{{'l', 'o', 'c', 'a'}, extended_locations({0, 0, end, end}, long_loca)},
		)
	}
	metrics := bytes_make(4 + int(count - 1) * 2)
	put_u16(metrics[0:], 1000)
	hhea := font_types.Tag{'H', 'H', 'E', 'A'} if extended_metrics else font_types.Tag{'h', 'h', 'e', 'a'}
	hmtx := font_types.Tag{'H', 'M', 'T', 'X'} if extended_metrics else font_types.Tag{'h', 'm', 't', 'x'}
	append(&tables, Raw_Table{hhea, extended_metric_header(1, extended_metrics, false)}, Raw_Table{hmtx, metrics[:]})
	return tables
}

// Builds uppercase/legacy outlines with independently selected metrics.
// GLYF glyph 1 references cubic glyph 65,536 using a 24-bit component ID.
outlines_font :: proc(extended, legacy, extended_metrics, long_loca: bool) -> []u8 {
	tables := outlines_tables(extended, legacy, extended_metrics, long_loca)
	return extended_font(tables[:])
}

// Builds glyph variations for glyph 1 and the last glyph, sharing one peak
// tuple. The last glyph has four outline points and four phantom points.
extended_gvar :: proc(count: u32, extended, long_offsets: bool) -> []u8 {
	header_size: u32 = 21 if extended else 20
	shared_offset := header_size + (count + 1) * (4 if long_offsets else 2)
	body := bytes_make()
	offsets := make([dynamic]u32, 0, count + 1, context.temp_allocator)
	first := [2][5]i8{{20, 0, 60, 0, 0}, {}}
	last := [2][8]i8{{40, 40, 40, 40, 0, 100, 0, 0}, {0, 0, 0, 0, 0, 0, 40, -20}}
	for gid in 0 ..< count {
		append(&offsets, u32(len(body)))
		x, y: []i8
		if gid == 1 {
			x, y = first[0][:], first[1][:]
		} else if gid == count - 1 {
			x, y = last[0][:], last[1][:]
		} else {
			continue
		}
		push_u16(&body, 1)
		if extended {
			push_u24(&body, 9)
		} else {
			push_u16(&body, 8)
		}
		push_u16(&body, u16(len(x) + len(y) + 3))
		push_u16(&body, 0x2000) // Shared peak 0, private points.
		append(&body, 0) // Deltas for all points.
		for values in ([2][]i8{x, y}) {
			append(&body, u8(len(values) - 1)) // Byte delta run.
			for value in values {
				append(&body, u8(value)) // the bits
			}
		}
		if !long_offsets {
			resize(&body, (len(body) + 1) & ~int(1))
		}
	}
	append(&offsets, u32(len(body)))
	data := bytes_make()
	push_u32(&data, 0x00010000)
	push_u16(&data, 1) // Axis count.
	push_u16(&data, 1) // Shared tuple count.
	push_u32(&data, shared_offset)
	if extended {
		push_u24(&data, count)
	} else {
		push_u16(&data, u16(count))
	}
	push_u16(&data, 1 if long_offsets else 0)
	push_u32(&data, shared_offset + 2)
	append(&data, ..extended_locations(offsets[:], long_offsets))
	push_u16(&data, 0x4000) // Shared peak +1.
	append(&data, ..body[:])
	return data[:]
}

// Builds a one-axis variable CAPS font, optionally also carrying legacy gvar.
variable_outlines_font :: proc(extended, legacy, long_offsets: bool) -> []u8 {
	tables := outlines_tables(true, true, true, true)
	if extended {
		append(&tables, Raw_Table{{'G', 'V', 'A', 'R'}, extended_gvar(65537, true, long_offsets)})
	}
	if legacy {
		append(&tables, Raw_Table{{'g', 'v', 'a', 'r'}, extended_gvar(3, false, long_offsets)})
	}
	fvar := bytes_make()
	push_u32(&fvar, 0x00010000)
	for value in ([6]u16{16, 2, 1, 20, 0, 8}) {
		push_u16(&fvar, value)
	}
	append(&fvar, "wght")
	for value in ([3]u32{100, 400, 900}) {
		push_u32(&fvar, value << 16)
	}
	push_u16(&fvar, 0)
	push_u16(&fvar, 256)
	metrics := bytes_make(4 + 65536 * 2)
	put_u16(metrics[0:], 1200)
	append(
		&tables,
		Raw_Table{{'f', 'v', 'a', 'r'}, fvar[:]},
		Raw_Table{{'V', 'H', 'E', 'A'}, extended_metric_header(1, true, true)},
		Raw_Table{{'V', 'M', 'T', 'X'}, metrics[:]},
	)
	return extended_font(tables[:])
}

// ---------------------------------------------------------------------------
// global.rs
// ---------------------------------------------------------------------------

// Returns Tinos with the sign of its `hhea` descender flipped, as some
// fonts store it. Free it with `delete`.
positive_descender :: proc(t: ^testing.T) -> (data: []u8, ok: bool) {
	data = read_testdata(t, TINOS_SUBSET) or_return
	font := font_ref_of(t, data) or_return
	// The descender follows the version and the ascender.
	offset := table_offset(t, &font, {'h', 'h', 'e', 'a'}) + 6
	descender := i16(u16(data[offset]) << 8 | u16(data[offset + 1])) // the bits
	testing.expect(t, descender < 0)
	put_u16(data[offset:], u16(-descender))
	return data, true
}

// A descender stored positive is read below the baseline, as is the
// vertical advance of a font without `vmtx`, which spans the line.
@(test)
port__model__metrics__global__tests__descenders_stored_positive_are_below_the_baseline :: proc(t: ^testing.T) {
	testkit.begin(t)
	flipped_data, flipped_ok := positive_descender(t)
	defer delete(flipped_data)
	original_data, original_ok := read_testdata(t, TINOS_SUBSET)
	defer delete(original_data)
	if !flipped_ok || !original_ok {
		return
	}
	flipped_ref, flipped_ref_ok := font_ref_of(t, flipped_data)
	original_ref, original_ref_ok := font_ref_of(t, original_data)
	if !flipped_ref_ok || !original_ref_ok {
		return
	}
	hhea, hhea_err := table_provider_hhea(&flipped_ref)
	testing.expect_value(t, hhea_err, nil)
	testing.expect(t, i16(hhea_descender(&hhea)) > 0)
	original := metrics_from_sfnt(&original_ref, {})
	metrics := metrics_from_sfnt(&flipped_ref, {})
	testing.expect_value(t, metrics.hhea_line, original.hhea_line)
	testing.expect_value(t, testkit.maybe(metrics_h_line(&metrics)), testkit.maybe(metrics_h_line(&original)))
	h_line, has_line := metrics_h_line(&metrics)
	testing.expect(t, has_line && h_line.descender < font_types.F48_DOT16_ZERO)

	original_font, original_font_ok := font_from(t, original_data)
	if !original_font_ok {
		return
	}
	defer font_destroy(&original_font)
	flipped_font, flipped_font_ok := font_from(t, flipped_data)
	if !flipped_font_ok {
		return
	}
	defer font_destroy(&flipped_font)
	_, vmtx_err := table_provider_vmtx(font_tables(&flipped_font))
	testing.expect(t, vmtx_err != nil)
	advances :: proc(font: ^Font) -> []F48 {
		out := make([]F48, font_num_glyphs(font), context.temp_allocator)
		for &advance, gid in out {
			glyph_metrics := font_glyph_metrics(font)
			advance = glyph_metrics_v_advance_exact(&glyph_metrics, font_types.Glyph_Id(u32(gid)))
		}
		return out
	}
	testing.expect(t, slice.equal(advances(&flipped_font), advances(&original_font)))
}

global_line :: proc(ascender, descender: i32) -> Maybe(Line_Box(F48)) {
	return Line_Box(F48){ascender = unit(ascender), descender = unit(descender), line_gap = font_types.F48_DOT16_ZERO}
}

@(test)
port__model__metrics__global__tests__the_typographic_line_is_read_when_the_font_asks :: proc(t: ^testing.T) {
	testkit.begin(t)
	metrics := Metrics {
		hhea_line        = global_line(800, -200),
		typo_line        = global_line(750, -250),
		use_typo_metrics = true,
	}
	testing.expect_value(t, testkit.maybe(metrics_h_line(&metrics)), global_line(750, -250))
}

@(test)
port__model__metrics__global__tests__hhea_is_read_when_it_does_not :: proc(t: ^testing.T) {
	testkit.begin(t)
	metrics := Metrics {
		hhea_line        = global_line(800, -200),
		typo_line        = global_line(750, -250),
		use_typo_metrics = false,
	}
	testing.expect_value(t, testkit.maybe(metrics_h_line(&metrics)), global_line(800, -200))
}

@(test)
port__model__metrics__global__tests__a_silent_hhea_gives_way_to_the_typographic_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	metrics := Metrics {
		hhea_line        = global_line(0, 0),
		typo_line        = global_line(750, -250),
		use_typo_metrics = false,
	}
	testing.expect_value(t, testkit.maybe(metrics_h_line(&metrics)), global_line(750, -250))
}

@(test)
port__model__metrics__global__tests__a_font_silent_twice_over_falls_back_to_the_clipping_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Arial Narrow Bold is the case: zeroed typographic metrics beside
	// usable clipping ones, where its siblings state all three.
	metrics := Metrics {
		hhea_line = global_line(0, 0),
		typo_line = global_line(0, 0),
		win_line = Line_Extents(F48){ascender = unit(905), descender = unit(-212)},
		use_typo_metrics = false,
	}
	// The clipping metrics state a descent below the baseline as a
	// positive number, so it is negated to describe the same line.
	testing.expect_value(t, testkit.maybe(metrics_h_line(&metrics)), global_line(905, -212))
}

@(test)
port__model__metrics__global__tests__a_font_stating_no_line_reports_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	metrics: Metrics
	testing.expect_value(t, testkit.maybe(metrics_h_line(&metrics)), nil)
}

// A horizontal font with `OS/2` and `post`, but no `vhea`.
HORIZONTAL :: TINOS_SUBSET
// A font set vertically as well, so it has `vhea`.
VERTICAL :: VORG_FONT
// A variable font whose `MVAR` varies its line metrics, among others.
VARIABLE :: AMSTELVAR_AVAR2_A

// Every one of that font's twelve axes at `coord`.
twelve :: proc(coord: f32) -> [12]Normalized_Coord {
	coords: [12]Normalized_Coord
	for &c in coords {
		c = font_types.f2_dot14_from_f32(coord)
	}
	return coords
}

// The metrics of the font `testdata/<rel>` at `coords`.
sfnt_metrics :: proc(t: ^testing.T, rel: string, coords: []Normalized_Coord) -> (metrics: Metrics, ok: bool) {
	data := read_testdata(t, rel) or_return
	defer delete(data)
	font := font_ref_of(t, data) or_return
	return metrics_from_sfnt(&font, coords), true
}

@(test)
port__model__metrics__global__tests__the_three_sets_of_line_metrics_are_kept_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	metrics, ok := sfnt_metrics(t, HORIZONTAL, {})
	if !ok {
		return
	}
	testing.expect_value(t, metrics.units_per_em, 2048)
	hhea, has_hhea := metrics.hhea_line.?
	testing.expect(t, has_hhea)
	testing.expect(t, hhea.ascender > font_types.F48_DOT16_ZERO)
	testing.expect(t, hhea.descender < font_types.F48_DOT16_ZERO)
	// The typographic set descends the same way `hhea` does.
	typo, has_typo := metrics.typo_line.?
	testing.expect(t, has_typo)
	testing.expect(t, typo.ascender > font_types.F48_DOT16_ZERO)
	testing.expect(t, typo.descender < font_types.F48_DOT16_ZERO)
	// The Windows pair does not: both are stated as positive extents.
	win, has_win := metrics.win_line.?
	testing.expect(t, has_win)
	testing.expect(t, win.ascender > font_types.F48_DOT16_ZERO)
	testing.expect(t, win.descender < font_types.F48_DOT16_ZERO)
}

@(test)
port__model__metrics__global__tests__a_font_without_a_table_leaves_its_measurements_unset :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A font with no `vhea`, which most horizontal fonts are.
	horizontal, horizontal_ok := sfnt_metrics(t, HORIZONTAL, {})
	if !horizontal_ok {
		return
	}
	testing.expect(t, horizontal.vhea_line == nil)
	testing.expect(t, horizontal.max_v_advance == nil)
	// And one that has it.
	vertical, vertical_ok := sfnt_metrics(t, VERTICAL, {})
	if !vertical_ok {
		return
	}
	testing.expect(t, vertical.vhea_line != nil)
	max_v_advance, has_max := vertical.max_v_advance.?
	testing.expect(t, has_max && max_v_advance > font_types.F48_DOT16_ZERO)
}

@(test)
port__model__metrics__global__tests__a_font_with_nothing_to_read_gives_up_rather_than_failing :: proc(t: ^testing.T) {
	testkit.begin(t)
	metrics, ok := sfnt_metrics(t, NAMES_ONLY, {})
	if !ok {
		return
	}
	// The font has no `head`, so only the em is set.
	testing.expect_value(t, metrics, Metrics{units_per_em = 1000})
}

@(test)
port__model__metrics__global__tests__a_font_stating_an_unusable_em_is_measured_on_a_thousand_units :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, TINOS_SUBSET)
	if !data_ok {
		return
	}
	defer delete(data)
	reference, reference_ok := font_ref_of(t, data)
	if !reference_ok {
		return
	}
	head := table_offset(t, &reference, {'h', 'e', 'a', 'd'})
	testing.expect_value(t, metrics_from_sfnt(&reference, {}).units_per_em, 2048)
	for stated in ([4]u16{0, 15, 16385, max(u16)}) {
		// The next pass overwrites the em. The em follows the version,
		// revision, checksum, magic and flags.
		put_u16(data[head + 18:], stated)
		font, font_ok := font_ref_of(t, data)
		if !font_ok {
			return
		}
		metrics := metrics_from_sfnt(&font, {})
		testing.expectf(t, metrics.units_per_em == 1000, "stated %d: got %d", stated, metrics.units_per_em)
		testing.expectf(t, metrics.raw_units_per_em == stated, "stated %d: got %d", stated, metrics.raw_units_per_em)
	}
	for stated in ([2]u16{16, 16384}) {
		testing.expect_value(t, global_units_per_em(stated), stated)
	}
}

@(test)
port__model__metrics__global__tests__a_default_location_leaves_every_measurement_on_a_whole_unit :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Nothing has moved them off one, so each is exactly what its table
	// states.
	metrics, ok := sfnt_metrics(t, HORIZONTAL, {})
	if !ok {
		return
	}
	hhea, has_hhea := metrics.hhea_line.?
	testing.expect(t, has_hhea)
	testing.expect_value(t, hhea.ascender, unit(font_types.f48_dot16_to_i32(hhea.ascender)))
}

// The variable font's metrics at its default location and at `coord` on
// every axis.
default_and_far :: proc(t: ^testing.T, coord: f32) -> (default, far: Metrics, ok: bool) {
	coords := twelve(coord)
	default = sfnt_metrics(t, VARIABLE, {}) or_return
	far = sfnt_metrics(t, VARIABLE, coords[:]) or_return
	return default, far, true
}

@(test)
port__model__metrics__global__tests__a_location_moves_what_mvar_varies :: proc(t: ^testing.T) {
	testkit.begin(t)
	default, far, ok := default_and_far(t, 1.0)
	if !ok {
		return
	}
	testing.expect(t, default != far)
	// This font varies its clipping extents and both of its heights.
	testing.expect(t, default.win_line != far.win_line)
	testing.expect(t, default.x_height != far.x_height)
	testing.expect(t, default.cap_height != far.cap_height)
}

@(test)
port__model__metrics__global__tests__the_two_horizontal_line_sets_move_together :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `MVAR` names one horizontal ascender between `hhea` and the
	// typographic set, so a location moves both by the same amount.
	default, far, ok := default_and_far(t, 1.0)
	if !ok {
		return
	}
	default_hhea, has_default_hhea := default.hhea_line.?
	far_hhea, has_far_hhea := far.hhea_line.?
	default_typo, has_default_typo := default.typo_line.?
	far_typo, has_far_typo := far.typo_line.?
	testing.expect(t, has_default_hhea && has_far_hhea && has_default_typo && has_far_typo)
	shift := far_hhea.ascender - default_hhea.ascender
	testing.expect(t, shift != font_types.F48_DOT16_ZERO)
	testing.expect_value(t, far_typo.ascender - default_typo.ascender, shift)
}

@(test)
port__model__metrics__global__tests__a_delta_keeps_the_fraction_the_variation_store_computed :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The whole reason these are not integers: some of this font's
	// metrics land off a whole design unit, and rounding them here would
	// decide for every caller how that fraction is spent.
	// Part way along the axes, where the region scalars are fractions;
	// at the far end of every one they are exactly one and the deltas
	// land on whole units by luck rather than by design.
	coords := twelve(0.4)
	far, ok := sfnt_metrics(t, VARIABLE, coords[:])
	if !ok {
		return
	}
	hhea, has_hhea := far.hhea_line.?
	win, has_win := far.win_line.?
	x_height, has_x_height := far.x_height.?
	cap_height, has_cap_height := far.cap_height.?
	testing.expect(t, has_hhea && has_win && has_x_height && has_cap_height)
	moved := [6]F48{hhea.ascender, hhea.descender, win.ascender, win.descender, x_height, cap_height}
	fractional := false
	for value in moved {
		fractional |= value != unit(font_types.f48_dot16_to_i32(value))
	}
	testing.expect(t, fractional)
}

@(test)
port__model__metrics__global__tests__what_mvar_cannot_say_does_not_move :: proc(t: ^testing.T) {
	testkit.begin(t)
	default, far, ok := default_and_far(t, 1.0)
	if !ok {
		return
	}
	testing.expect_value(t, default.units_per_em, far.units_per_em)
	testing.expect_value(t, default.num_glyphs, far.num_glyphs)
	testing.expect_value(t, default.bounds, far.bounds)
	testing.expect_value(t, default.max_h_advance, far.max_h_advance)
	testing.expect_value(t, default.average_char_width, far.average_char_width)
}

@(test)
port__model__metrics__global__tests__a_type1_font_states_what_little_it_can :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !data_ok {
		return
	}
	defer delete(data)
	font, err := type1_font_make(data)
	testing.expect_value(t, err, Error.None)
	defer type1_font_destroy(&font)
	metrics := metrics_from_type1(&font)
	testing.expect_value(t, metrics.units_per_em, 1000)
	testing.expect(t, metrics.num_glyphs > 0)
	testing.expect(t, metrics.bounds.y_max > font_types.F48_DOT16_ZERO)
	// No table states these, so the bounding box stands in for them.
	hhea, has_hhea := metrics.hhea_line.?
	testing.expect(t, has_hhea)
	testing.expect_value(t, hhea.ascender, metrics.bounds.y_max)
	testing.expect_value(t, hhea.descender, metrics.bounds.y_min)
	// And what such a font cannot express stays unset.
	testing.expect(t, metrics.vhea_line == nil)
	testing.expect(t, metrics.typo_line == nil)
	testing.expect(t, metrics.win_line == nil)
	testing.expect(t, metrics.cap_height == nil)
}

@(test)
port__model__metrics__global__tests__a_static_font_reads_the_same_at_every_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Coordinates a font has no way to use change nothing about it.
	far := twelve(1.0)
	default, default_ok := sfnt_metrics(t, HORIZONTAL, {})
	varied, varied_ok := sfnt_metrics(t, HORIZONTAL, far[:])
	testing.expect(t, default_ok && varied_ok)
	testing.expect_value(t, default, varied)
}

// ---------------------------------------------------------------------------
// style.rs
// ---------------------------------------------------------------------------

@(test)
port__model__metrics__style__tests__reads_os2_and_post_without_losing_stated_zeroes :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, TINOS_SUBSET)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_ok := font_ref_of(t, data)
	if !font_ok {
		return
	}
	os2, os2_err := table_provider_os2(&font)
	testing.expect_value(t, os2_err, nil)
	post, post_err := table_provider_post(&font)
	testing.expect_value(t, post_err, nil)
	metrics := style_metrics_from_sfnt(&font, {})
	subscript, has_subscript := metrics.subscript.?
	testing.expect(t, has_subscript)
	testing.expect_value(t, subscript.x_size, unit(i32(os2_y_subscript_x_size(&os2))))
	testing.expect_value(t, subscript.y_size, unit(i32(os2_y_subscript_y_size(&os2))))
	testing.expect_value(t, subscript.x_offset, unit(i32(os2_y_subscript_x_offset(&os2))))
	testing.expect_value(t, subscript.y_offset, unit(i32(os2_y_subscript_y_offset(&os2))))
	superscript, has_superscript := metrics.superscript.?
	testing.expect(t, has_superscript)
	testing.expect_value(t, superscript.x_size, unit(i32(os2_y_superscript_x_size(&os2))))
	testing.expect_value(t, superscript.y_size, unit(i32(os2_y_superscript_y_size(&os2))))
	testing.expect_value(t, superscript.x_offset, unit(i32(os2_y_superscript_x_offset(&os2))))
	testing.expect_value(t, superscript.y_offset, unit(i32(os2_y_superscript_y_offset(&os2))))
	strike_through, has_strike_through := metrics.strike_through.?
	testing.expect(t, has_strike_through)
	testing.expect_value(t, strike_through.position, unit(i32(os2_y_strikeout_position(&os2))))
	testing.expect_value(t, strike_through.thickness, unit(i32(os2_y_strikeout_size(&os2))))
	underline, has_underline := metrics.underline.?
	testing.expect(t, has_underline)
	testing.expect_value(t, underline.position, unit(i32(i16(post_underline_position(&post)))))
	testing.expect_value(t, underline.thickness, unit(i32(i16(post_underline_thickness(&post)))))
	testing.expect_value(t, metrics.italic_angle, Maybe(font_types.Fixed)(post_italic_angle(&post)))
	testing.expect_value(t, metrics.is_fixed_pitch, Maybe(bool)(post_is_fixed_pitch(&post) != 0))
}

@(test)
port__model__metrics__style__tests__absent_tables_leave_style_metrics_unset :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, NAMES_ONLY)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_ok := font_ref_of(t, data)
	if !font_ok {
		return
	}
	// Without `head`, the measurements are in a 1000 unit em.
	testing.expect_value(t, style_metrics_from_sfnt(&font, {}), Style_Metrics{units_per_em = 1000})
}

// Scaling to a size uses the font's own units per em.
@(test)
port__model__metrics__style__tests__scaling_to_a_size_uses_the_units_per_em :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, TINOS_SUBSET)
	if !ok {
		return
	}
	defer font_destroy(&font)
	upem := font_units_per_em(&font)
	glyph := font_types.Glyph_Id(1)
	f32_scale := metrics_scale_f32_from_ppem(16.0, upem)
	fixed_scale := metrics_scale26_dot6_from_ppem(16.0, upem)
	metrics := font_metrics(&font)
	{
		a := metrics_scaled_f32(metrics, 16.0)
		b := metrics_scaled(metrics, f32_scale, &metrics_scale_f32_type)
		testing.expect_value(t, testkit.maybe(scaled_metrics_h_line(&a)), testkit.maybe(scaled_metrics_h_line(&b)))
	}
	{
		a := metrics_scaled_26dot6(metrics, 16.0)
		b := metrics_scaled(metrics, fixed_scale, &metrics_scale26_dot6_type)
		testing.expect_value(t, testkit.maybe(scaled_metrics_h_line(&a)), testkit.maybe(scaled_metrics_h_line(&b)))
	}
	style := font_style_metrics(&font)
	testing.expect_value(t, style.units_per_em, upem)
	{
		a := style_metrics_scaled_f32(style, 16.0)
		b := style_metrics_scaled(style, f32_scale, &metrics_scale_f32_type)
		testing.expect_value(
			t,
			testkit.maybe(scaled_style_metrics_underline(&a)),
			testkit.maybe(scaled_style_metrics_underline(&b)),
		)
	}
	{
		a := style_metrics_scaled_26dot6(style, 16.0)
		b := style_metrics_scaled(style, fixed_scale, &metrics_scale26_dot6_type)
		testing.expect_value(
			t,
			testkit.maybe(scaled_style_metrics_underline(&a)),
			testkit.maybe(scaled_style_metrics_underline(&b)),
		)
	}
	glyphs := font_glyph_metrics(&font)
	{
		a := glyph_metrics_scaled_f32(glyphs, 16.0)
		b := glyph_metrics_scaled(glyphs, f32_scale, &metrics_scale_f32_type)
		testing.expect_value(t, scaled_glyph_metrics_h_advance(&a, glyph), scaled_glyph_metrics_h_advance(&b, glyph))
	}
	{
		a := glyph_metrics_scaled_26dot6(glyphs, 16.0)
		b := glyph_metrics_scaled(glyphs, fixed_scale, &metrics_scale26_dot6_type)
		testing.expect_value(t, scaled_glyph_metrics_h_advance(&a, glyph), scaled_glyph_metrics_h_advance(&b, glyph))
	}
}

@(test)
port__model__metrics__style__tests__mvar_moves_the_strikethrough_position :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, AMSTELVAR_AVAR2_A)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_ok := font_ref_of(t, data)
	if !font_ok {
		return
	}
	coords := twelve(1.0)
	default := style_metrics_from_sfnt(&font, {})
	varied := style_metrics_from_sfnt(&font, coords[:])
	mvar, mvar_err := table_provider_mvar(&font)
	testing.expect_value(t, mvar_err, nil)
	instance, instance_ok := mvar_at(&mvar, coords[:])
	testing.expect(t, instance_ok)
	delta, delta_ok := mvar_instance_get(&instance, TAGS_STRO)
	testing.expect(t, delta_ok)
	testing.expect(t, delta != font_types.F48_DOT16_ZERO)
	varied_strike, has_varied := varied.strike_through.?
	default_strike, has_default := default.strike_through.?
	testing.expect(t, has_varied && has_default)
	testing.expect_value(t, varied_strike.position - default_strike.position, delta)
	testing.expect_value(t, varied.italic_angle, default.italic_angle)
}

@(test)
port__model__metrics__style__tests__type1_exposes_its_font_info :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, NOTO_SERIF_REGULAR_SUBSET_PFB)
	if !data_ok {
		return
	}
	defer delete(data)
	font, err := type1_font_make(data)
	testing.expect_value(t, err, Error.None)
	defer type1_font_destroy(&font)
	metrics := style_metrics_from_type1(&font)
	underline, has_underline := metrics.underline.?
	testing.expect(t, has_underline)
	testing.expect_value(
		t,
		underline.position,
		unit(font.underline_position) + font_types.F48_Dot16(i64(font.underline_thickness) << 15),
	)
	testing.expect_value(t, underline.thickness, unit(font.underline_thickness))
	testing.expect_value(
		t,
		metrics.italic_angle,
		Maybe(font_types.Fixed)(font_types.fixed_from_i32(font.italic_angle)),
	)
	testing.expect_value(t, metrics.is_fixed_pitch, Maybe(bool)(font.is_fixed_pitch))
	testing.expect(t, metrics.subscript == nil)
}

@(test)
port__model__metrics__style__tests__scales_lengths_on_their_own_axes_but_not_the_angle :: proc(t: ^testing.T) {
	testkit.begin(t)
	metrics := Style_Metrics {
		subscript = Script_Metrics(F48) {
			x_size = unit(100),
			y_size = unit(200),
			x_offset = unit(30),
			y_offset = unit(-40),
		},
		underline = Decoration(F48){position = unit(-50), thickness = unit(20)},
		italic_angle = font_types.fixed_from_i32(-12),
	}
	scaled := style_metrics_scaled(&metrics, metrics_scale_f32_make(100.0, 200.0, 1000), &metrics_scale_f32_type)
	subscript, has_subscript := scaled_style_metrics_subscript(&scaled)
	testing.expect(t, has_subscript)
	testing.expect_value(t, subscript.x_size, 10.0)
	testing.expect_value(t, subscript.y_size, 40.0)
	testing.expect_value(t, subscript.x_offset, 3.0)
	testing.expect_value(t, subscript.y_offset, -8.0)
	underline, has_underline := scaled_style_metrics_underline(&scaled)
	testing.expect(t, has_underline)
	testing.expect_value(t, underline.position, -10.0)
	testing.expect_value(t, underline.thickness, 4.0)
	testing.expect_value(t, scaled.metrics.italic_angle, metrics.italic_angle)
}

// ---------------------------------------------------------------------------
// scaled.rs
// ---------------------------------------------------------------------------

f32_add :: proc(a, b: f32) -> f32 {
	return a + b
}

f32_sub :: proc(a, b: f32) -> f32 {
	return a - b
}

f32_halve :: proc(value: f32) -> f32 {
	return value / 2.0
}

// Scales font units to pixels at a size, halving toward zero.
Ppem :: struct {
	ppem: f32,
	upem: u16,
}

ppem_scale_x :: proc(self: ^Ppem, value: F48) -> f32 {
	return font_types.f48_dot16_to_f32(value) * self.ppem / f32(self.upem)
}

ppem_scale_y :: ppem_scale_x

ppem_scale_glyph_extents :: proc(self: ^Ppem, extents: Extents_F48) -> Extents_F32 {
	return {
		x_bearing = ppem_scale_x(self, extents.x_bearing),
		y_bearing = ppem_scale_y(self, extents.y_bearing),
		width = ppem_scale_x(self, extents.width),
		height = ppem_scale_y(self, extents.height),
	}
}

ppem_scale_rect :: proc(self: ^Ppem, b: font_types.Bounding_Box(F48)) -> font_types.Bounding_Box(f32) {
	return {
		x_min = ppem_scale_x(self, b.x_min),
		y_min = ppem_scale_y(self, b.y_min),
		x_max = ppem_scale_x(self, b.x_max),
		y_max = ppem_scale_y(self, b.y_max),
	}
}

@(rodata)
ppem_type := Scale_Type(Ppem, f32) {
	add                 = f32_add,
	sub                 = f32_sub,
	half                = f32_halve,
	scale_x             = ppem_scale_x,
	scale_y             = ppem_scale_y,
	scale_glyph_extents = ppem_scale_glyph_extents,
	scale_rect          = ppem_scale_rect,
}

// Rounds every scaled value to a whole number, as a hinted scale does.
Rounding :: struct {
	ppem:         f32,
	units_per_em: u16,
}

rounding_scale_x :: proc(self: ^Rounding, value: F48) -> f32 {
	return math.round(font_types.f48_dot16_to_f32(value) * self.ppem / f32(self.units_per_em))
}

rounding_scale_y :: rounding_scale_x

@(rodata)
rounding_type := Scale_Type(Rounding, f32) {
	add = f32_add,
	sub = f32_sub,
	half = f32_halve,
	scale_x = rounding_scale_x,
	scale_y = rounding_scale_y,
	scale_glyph_extents = proc(self: ^Rounding, e: Extents_F48) -> Extents_F32 {
		return {
			x_bearing = rounding_scale_x(self, e.x_bearing),
			y_bearing = rounding_scale_y(self, e.y_bearing),
			width = rounding_scale_x(self, e.width),
			height = rounding_scale_y(self, e.height),
		}
	},
	scale_rect = proc(self: ^Rounding, b: font_types.Bounding_Box(F48)) -> font_types.Bounding_Box(f32) {
		return {
			x_min = rounding_scale_x(self, b.x_min),
			y_min = rounding_scale_y(self, b.y_min),
			x_max = rounding_scale_x(self, b.x_max),
			y_max = rounding_scale_y(self, b.y_max),
		}
	},
}

STATIC :: TINOS_SUBSET
VERT :: MPLUS1CODE_VERTICAL_SUBSET

// The font and a scale to `ppem`.
scaled_font :: proc(t: ^testing.T, rel: string, ppem: f32) -> (font: Font, scale: Ppem, ok: bool) {
	font = font_of(t, rel) or_return
	return font, Ppem{ppem, font_metrics(&font).units_per_em}, true
}

scaled_line :: proc(ascender, descender: f32) -> Maybe(Line_Extents(f32)) {
	return Line_Extents(f32){ascender = ascender, descender = descender}
}

// Measures a glyph in the font's place; nil where it can't.
Supplied :: support.Closure(proc(env: rawptr, glyph: Glyph_Id) -> Maybe(Extents_F32))

// Answers `ink` for every glyph.
always :: proc(ink: ^Extents_F32) -> Supplied {
	return {call = proc(env: rawptr, _: Glyph_Id) -> Maybe(Extents_F32) {return (^Extents_F32)(env)^}, env = ink}
}

// Answers for no glyph.
absent :: proc() -> Supplied {
	return {call = proc(_: rawptr, _: Glyph_Id) -> Maybe(Extents_F32) {return nil}}
}

@(test)
port__model__metrics__scaled__tests__a_rounding_scale_rounds_the_ends_of_the_line_not_the_height :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// A font with no `vmtx` stacks by the line, and the height comes
	// from two ends. Scaling each before subtracting is what a caller
	// stating its own line does, so doing it the other way round would
	// answer differently depending on whether one was supplied. It shows
	// up only where the scale rounds, and then by a whole unit.
	font, ok := font_of(t, STATIC)
	if !ok {
		return
	}
	defer font_destroy(&font)
	upem := font_metrics(&font).units_per_em
	h_line, has_line := metrics_h_line(font_metrics(&font))
	testing.expect(t, has_line)
	from_font := line_box_extents(&h_line)
	rounded_apart := 0
	glyph := font_types.Glyph_Id(1)
	for ppem in ([7]f32{11.0, 12.0, 13.0, 14.0, 16.0, 19.0, 24.0}) {
		scale := Rounding{ppem, upem}
		metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &rounding_type)
		ends := Line_Extents(f32) {
			ascender  = rounding_scale_y(&scale, from_font.ascender),
			descender = rounding_scale_y(&scale, from_font.descender),
		}
		from_ends := f32_sub(ends.ascender, ends.descender)
		testing.expectf(t, scaled_glyph_metrics_v_advance(&metrics, glyph) == from_ends, "at %vppem", ppem)
		// And stating the same line back gives the same answer.
		supplied := scaled_glyph_metrics_with_line_extents(metrics, ends)
		testing.expectf(t, scaled_glyph_metrics_v_advance(&supplied, glyph) == from_ends, "at %vppem, supplied", ppem)
		// The other way round: subtract in design units, scale once.
		if rounding_scale_y(&scale, from_font.ascender - from_font.descender) != from_ends {
			rounded_apart += 1
		}
	}
	testing.expect(t, rounded_apart > 0, "no size here rounds the two ways apart, so this proves nothing")
}

@(test)
port__model__metrics__scaled__tests__the_scaled_line_is_the_one_the_glyph_metrics_stack_by :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The reason both views exist. A caller reading the line from the
	// global metrics and subtracting its ends must land on the height
	// the glyph metrics give a font that stacks by that line, or the two
	// disagree about the same font at the same size.
	font, ok := font_of(t, STATIC)
	if !ok {
		return
	}
	defer font_destroy(&font)
	upem := font_metrics(&font).units_per_em
	for ppem in ([6]f32{11.0, 12.0, 13.0, 16.0, 19.0, 24.0}) {
		scale := Rounding{ppem, upem}
		global := metrics_scaled(font_metrics(&font), scale, &rounding_type)
		line, has_line := scaled_metrics_h_line(&global)
		testing.expect(t, has_line)
		height := f32_sub(line.ascender, line.descender)
		glyphs := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &rounding_type)
		for gid in glyph_ids(font_num_glyphs(&font)) {
			testing.expectf(
				t,
				scaled_glyph_metrics_v_advance(&glyphs, gid) == height,
				"glyph %d at %vppem",
				u32(gid),
				ppem,
			)
		}
	}
}

@(test)
port__model__metrics__scaled__tests__every_measurement_is_the_unscaled_one_through_the_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	// One case per field of `Metrics`, so that a field added there
	// without one here is a gap someone has to notice.
	font, ok := font_of(t, STATIC)
	if !ok {
		return
	}
	defer font_destroy(&font)
	global := font_metrics(&font)
	scale := Ppem {
		ppem = 16.0,
		upem = global.units_per_em,
	}
	scaled := metrics_scaled(global, scale, &ppem_type)
	y_line :: proc(scale: ^Ppem, line: Maybe(Line_Box(F48))) -> Maybe(Line_Box(f32)) {
		line, has_line := line.?
		if !has_line {
			return nil
		}
		return Line_Box(f32) {
			ascender = ppem_scale_y(scale, line.ascender),
			descender = ppem_scale_y(scale, line.descender),
			line_gap = ppem_scale_y(scale, line.line_gap),
		}
	}
	x_line :: proc(scale: ^Ppem, line: Maybe(Line_Box(F48))) -> Maybe(Line_Box(f32)) {
		line, has_line := line.?
		if !has_line {
			return nil
		}
		return Line_Box(f32) {
			ascender = ppem_scale_x(scale, line.ascender),
			descender = ppem_scale_x(scale, line.descender),
			line_gap = ppem_scale_x(scale, line.line_gap),
		}
	}
	y :: proc(scale: ^Ppem, value: Maybe(F48)) -> Maybe(f32) {
		if v, has_value := value.?; has_value {
			return ppem_scale_y(scale, v)
		}
		return nil
	}
	x :: proc(scale: ^Ppem, value: Maybe(F48)) -> Maybe(f32) {
		if v, has_value := value.?; has_value {
			return ppem_scale_x(scale, v)
		}
		return nil
	}
	testing.expect_value(t, scaled_metrics_bounds(&scaled), ppem_scale_rect(&scale, global.bounds))
	testing.expect_value(t, testkit.maybe(scaled_metrics_hhea_line(&scaled)), y_line(&scale, global.hhea_line))
	testing.expect_value(t, testkit.maybe(scaled_metrics_typo_line(&scaled)), y_line(&scale, global.typo_line))
	testing.expect_value(t, testkit.maybe(scaled_metrics_vhea_line(&scaled)), x_line(&scale, global.vhea_line))
	testing.expect_value(
		t,
		testkit.maybe(scaled_metrics_h_line(&scaled)),
		y_line(&scale, testkit.maybe(metrics_h_line(global))),
	)
	win: Maybe(Line_Extents(f32))
	if l, has_win := global.win_line.?; has_win {
		win = Line_Extents(f32) {
			ascender  = ppem_scale_y(&scale, l.ascender),
			descender = ppem_scale_y(&scale, l.descender),
		}
	}
	testing.expect_value(t, testkit.maybe(scaled_metrics_win_line(&scaled)), win)
	testing.expect_value(t, testkit.maybe(scaled_metrics_x_height(&scaled)), y(&scale, global.x_height))
	testing.expect_value(t, testkit.maybe(scaled_metrics_cap_height(&scaled)), y(&scale, global.cap_height))
	testing.expect_value(t, testkit.maybe(scaled_metrics_max_h_advance(&scaled)), x(&scale, global.max_h_advance))
	testing.expect_value(t, testkit.maybe(scaled_metrics_max_v_advance(&scaled)), y(&scale, global.max_v_advance))
	testing.expect_value(
		t,
		testkit.maybe(scaled_metrics_average_char_width(&scaled)),
		x(&scale, global.average_char_width),
	)
	// What carries no unit is reported unchanged.
	testing.expect_value(t, scaled.metrics.units_per_em, global.units_per_em)
	testing.expect_value(t, scaled.metrics.num_glyphs, global.num_glyphs)
	testing.expect_value(t, scaled.metrics.use_typo_metrics, global.use_typo_metrics)
	// And this font provides enough for the comparison to mean something.
	testing.expect(
		t,
		testkit.maybe(scaled_metrics_hhea_line(&scaled)) != nil &&
		testkit.maybe(scaled_metrics_typo_line(&scaled)) != nil,
	)
}

@(test)
port__model__metrics__scaled__tests__the_clipping_line_reports_its_descent_as_a_position :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `OS/2` gives the descent as a positive number below the baseline.
	// Reporting it as a position keeps the pair readable as a line.
	font, ok := font_of(t, STATIC)
	if !ok {
		return
	}
	defer font_destroy(&font)
	global := font_metrics(&font)
	win, has_win := global.win_line.?
	testing.expect(t, has_win, "this font provides clipping metrics")
	testing.expect(t, win.ascender > font_types.F48_DOT16_ZERO)
	testing.expect(t, win.descender < font_types.F48_DOT16_ZERO)
	scale := Ppem {
		ppem = 16.0,
		upem = global.units_per_em,
	}
	view := metrics_scaled(global, scale, &ppem_type)
	scaled, has_scaled := scaled_metrics_win_line(&view)
	testing.expect(t, has_scaled)
	testing.expect_value(t, scaled.ascender, ppem_scale_y(&scale, win.ascender))
	testing.expect_value(t, scaled.descender, ppem_scale_y(&scale, win.descender))
}

@(test)
port__model__metrics__scaled__tests__the_two_scales_agree_within_what_each_can_hold :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The same font at the same size, in two number types. They differ by
	// what each can represent, so the coarser rounds the finer rather
	// than disagreeing with it.
	font, ok := font_of(t, STATIC)
	if !ok {
		return
	}
	defer font_destroy(&font)
	upem := font_metrics(&font).units_per_em
	coarse := glyph_metrics_scaled(
		font_glyph_metrics(&font),
		metrics_scale26_dot6_from_ppem(16.0, upem),
		&metrics_scale26_dot6_type,
	)
	fine := glyph_metrics_scaled(
		font_glyph_metrics(&font),
		metrics_scale_f32_from_ppem(16.0, upem),
		&metrics_scale_f32_type,
	)
	for gid in glyph_ids(font_num_glyphs(&font)) {
		// 26.6 resolves 1/64 pixel, so it lands within one of those.
		apart := abs(
			font_types.f26_dot6_to_f32(scaled_glyph_metrics_h_advance(&coarse, gid)) -
			scaled_glyph_metrics_h_advance(&fine, gid),
		)
		testing.expectf(t, apart < 1.0 / 32.0, "glyph %d is %v apart", u32(gid), apart)
	}
}

@(test)
port__model__metrics__scaled__tests__a_scale_with_a_size_per_axis_uses_each_in_its_own_direction :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The axes are apart because HarfBuzz keeps them apart, so a scale
	// built from two factors has to use the right one in each direction.
	font, ok := font_of(t, VERT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	upem := font_metrics(&font).units_per_em
	em := f32(upem)
	wide := metrics_scale_f32_make(em * 2.0, em, upem)
	tall := metrics_scale_f32_make(em, em * 2.0, upem)
	plain := metrics_scale_f32_make(em, em, upem)
	gid := font_types.Glyph_Id(1)
	w := glyph_metrics_scaled(font_glyph_metrics(&font), wide, &metrics_scale_f32_type)
	tl := glyph_metrics_scaled(font_glyph_metrics(&font), tall, &metrics_scale_f32_type)
	p := glyph_metrics_scaled(font_glyph_metrics(&font), plain, &metrics_scale_f32_type)
	testing.expect_value(t, scaled_glyph_metrics_h_advance(&w, gid), scaled_glyph_metrics_h_advance(&p, gid) * 2.0)
	testing.expect_value(t, scaled_glyph_metrics_v_advance(&w, gid), scaled_glyph_metrics_v_advance(&p, gid))
	testing.expect_value(t, scaled_glyph_metrics_v_advance(&tl, gid), scaled_glyph_metrics_v_advance(&p, gid) * 2.0)
	testing.expect_value(t, scaled_glyph_metrics_h_advance(&tl, gid), scaled_glyph_metrics_h_advance(&p, gid))
}

@(test)
port__model__metrics__scaled__tests__freetype_scales_whole_design_units :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What separates the two: FreeType multiplies a whole design unit,
	// so a measurement carrying a fraction loses it before the multiply.
	// A varied advance carries one, which is why the other exists.
	upem: u16 = 1000
	fraction := exact(10.5)
	fixed := metrics_scale26_dot6_from_ppem(f32(upem), upem)
	testing.expect_value(t, metrics_scale26_dot6_scale_x(&fixed, fraction), font_types.f26_dot6_from_f64(11.0))
	float := metrics_scale_f32_from_ppem(f32(upem), upem)
	testing.expect_value(t, metrics_scale_f32_scale_x(&float, fraction), 10.5)
}

@(test)
port__model__metrics__scaled__tests__a_rounding_scale_rounds_extents_corners_before_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	extents := Extents_F48 {
		x_bearing = exact(10.6),
		y_bearing = exact(-0.5),
		width     = exact(9.8),
		height    = exact(20.0),
	}
	scale := metrics_scale26_dot6_from_ppem(1000.0, 1000)
	testing.expect_value(
		t,
		metrics_scale26_dot6_scale_glyph_extents(&scale, extents),
		Glyph_Extents(F26) {
			x_bearing = font_types.f26_dot6_from_f64(11.0),
			y_bearing = font_types.f26_dot6_from_f64(-1.0),
			width = font_types.f26_dot6_from_f64(9.0),
			height = font_types.f26_dot6_from_f64(20.0),
		},
	)

	below_half := font_types.F48_Dot16((100_000 << 16) + 0x7fff)
	extents = Extents_F48 {
		x_bearing = below_half,
		y_bearing = unit(10),
		width     = unit(2),
		height    = unit(2),
	}
	testing.expect_value(
		t,
		metrics_scale26_dot6_scale_glyph_extents(&scale, extents).x_bearing,
		font_types.f26_dot6_from_i32(100_000),
	)
}

@(test)
port__model__metrics__scaled__tests__halving_rounds_toward_negative_infinity_in_26_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Documented, because HarfBuzz halves two ways within one function
	// and a caller writing its own needs to know which it is getting.
	testing.expect_value(t, metrics_scale26_dot6_half(font_types.F26_Dot6(-3)), font_types.F26_Dot6(-2))
	testing.expect_value(t, metrics_scale_f32_half(-3.0), -1.5)
}

@(test)
port__model__metrics__scaled__tests__a_scaled_advance_is_the_design_unit_one_through_the_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := font_glyph_metrics(&font)
	scaled := glyph_metrics_scaled(metrics, scale, &ppem_type)
	for gid in glyph_ids(font_num_glyphs(&font)) {
		expect_glyph(
			t,
			gid,
			scaled_glyph_metrics_h_advance(&scaled, gid),
			ppem_scale_x(&scale, glyph_metrics_h_advance_exact(&metrics, gid)),
		)
	}
}

@(test)
port__model__metrics__scaled__tests__a_stated_line_measures_a_font_that_states_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	// This font has no `vmtx`, so its glyphs stack by the line.
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
	supplied := scaled_glyph_metrics_with_line_extents(metrics, scaled_line(12.0, -4.0))
	gid := font_types.Glyph_Id(1)
	testing.expect_value(t, scaled_glyph_metrics_v_advance(&supplied, gid), 16.0)
	testing.expect(t, scaled_glyph_metrics_v_advance(&metrics, gid) != 16.0)
}

@(test)
port__model__metrics__scaled__tests__a_font_that_states_its_own_ignores_the_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	// This one has `vmtx`, so the line is not what its glyphs stack by,
	// and stating one changes nothing.
	font, scale, ok := scaled_font(t, VERT, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
	supplied := scaled_glyph_metrics_with_line_extents(metrics, scaled_line(99.0, -99.0))
	for gid in glyph_ids(font_num_glyphs(&font)) {
		expect_glyph(
			t,
			gid,
			scaled_glyph_metrics_v_advance(&metrics, gid),
			scaled_glyph_metrics_v_advance(&supplied, gid),
		)
	}
}

@(test)
port__model__metrics__scaled__tests__stating_nothing_is_stating_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
	gid := font_types.Glyph_Id(1)
	nothing := scaled_glyph_metrics_with_line_extents(metrics, nil)
	testing.expect_value(
		t,
		scaled_glyph_metrics_v_advance(&nothing, gid),
		scaled_glyph_metrics_v_advance(&metrics, gid),
	)
}

@(test)
port__model__metrics__scaled__tests__a_batch_agrees_with_one_at_a_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		data:     string,
		supplied: Maybe(Line_Extents(f32)),
	}
	cases := [4]Case{{STATIC, nil}, {STATIC, scaled_line(12.0, -4.0)}, {VERT, nil}, {VERT, scaled_line(12.0, -4.0)}}
	for c in cases {
		font, scale, ok := scaled_font(t, c.data, 16.0)
		if !ok {
			return
		}
		defer font_destroy(&font)
		metrics := scaled_glyph_metrics_with_line_extents(
			glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type),
			c.supplied,
		)
		gids := glyph_ids(font_num_glyphs(&font))
		h := make([]f32, len(gids), context.temp_allocator)
		v := make([]f32, len(gids), context.temp_allocator)
		scaled_h_batch(&metrics, gids, h)
		scaled_v_batch(&metrics, gids, v)
		for gid, i in gids {
			testing.expectf(t, scaled_glyph_metrics_h_advance(&metrics, gid) == h[i], "h, glyph %d", u32(gid))
			testing.expectf(t, scaled_glyph_metrics_v_advance(&metrics, gid) == v[i], "v, glyph %d", u32(gid))
		}
	}
}

@(test)
port__model__metrics__scaled__tests__a_scaled_box_is_the_font_box_through_the_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := font_glyph_metrics(&font)
	scaled := glyph_metrics_scaled(metrics, scale, &ppem_type)
	measured := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		expected: Maybe(Extents_F32)
		if extents, has_ink := glyph_metrics_extents_exact(&metrics, gid).?; has_ink {
			expected = ppem_scale_glyph_extents(&scale, extents)
		}
		expect_glyph(t, gid, scaled_glyph_metrics_extents(&scaled, gid), expected)
		measured += int(expected != nil)
	}
	testing.expect(t, measured > 0)
}

@(test)
port__model__metrics__scaled__tests__a_supplied_measurement_replaces_the_font_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A caller measuring ink elsewhere answers for every glyph, including
	// one it cannot measure where the font states a box.
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	supplied :: proc(_: rawptr, glyph: Glyph_Id) -> Maybe(Extents_F32) {
		if u32(glyph) % 2 == 0 {
			return Extents_F32{x_bearing = 1.0, y_bearing = 2.0, width = 3.0, height = 4.0}
		}
		return nil
	}
	metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
	overridden := scaled_glyph_metrics_with_glyph_extents(metrics, Supplied{call = supplied})
	replaced := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		expect_glyph(t, gid, scaled_glyph_metrics_extents(&overridden, gid), supplied(nil, gid))
		replaced += int(scaled_glyph_metrics_extents(&metrics, gid) != supplied(nil, gid))
	}
	testing.expect(t, replaced > 0, "the font already agreed everywhere")
}

@(test)
port__model__metrics__scaled__tests__a_supplied_measurement_answers_a_whole_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	supplied :: proc(_: rawptr, glyph: Glyph_Id) -> Maybe(Extents_F32) {
		if u32(glyph) % 3 != 0 {
			return Extents_F32{x_bearing = 5.0, y_bearing = 6.0, width = 7.0, height = 8.0}
		}
		return nil
	}
	metrics := scaled_glyph_metrics_with_glyph_extents(
		glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type),
		Supplied{call = supplied},
	)
	glyphs := glyph_ids(font_num_glyphs(&font))
	batched := make([]Maybe(Extents_F32), len(glyphs), context.temp_allocator)
	scaled_extents_batch(&metrics, glyphs, batched)
	for gid, i in glyphs {
		expect_glyph(t, gid, batched[i], supplied(nil, gid))
	}
}

@(test)
port__model__metrics__scaled__tests__no_supplied_measurement_leaves_the_font_in_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
	for gid in glyph_ids(font_num_glyphs(&font)) {
		none := scaled_glyph_metrics_with_glyph_extents(metrics, {})
		expect_glyph(t, gid, scaled_glyph_metrics_extents(&none, gid), scaled_glyph_metrics_extents(&metrics, gid))
	}
}

@(test)
port__model__metrics__scaled__tests__a_supplied_measurement_can_borrow_for_one_query :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
	glyph := font_types.Glyph_Id(1)
	original := scaled_glyph_metrics_extents(&metrics, glyph)
	supplied: Maybe(Extents_F32)
	{
		ink := Extents_F32 {
			x_bearing = 1.0,
			y_bearing = 2.0,
			width     = 3.0,
			height    = 4.0,
		}
		overridden := scaled_glyph_metrics_with_glyph_extents(metrics, always(&ink))
		supplied = scaled_glyph_metrics_extents(&overridden, glyph)
	}
	testing.expect(t, supplied != original)
	testing.expect_value(t, scaled_glyph_metrics_extents(&metrics, glyph), original)
}

@(test)
port__model__metrics__scaled__tests__vorg_answers_ahead_of_everything_else :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A font stating this states it outright, whatever its ink or its
	// vertical metrics would otherwise say.
	font, scale, ok := scaled_font(t, VORG_FONT, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
	data, data_ok := read_testdata(t, VORG_FONT)
	if !data_ok {
		return
	}
	defer delete(data)
	direct, direct_ok := font_ref_of(t, data)
	if !direct_ok {
		return
	}
	vorg, vorg_err := table_provider_vorg(&direct)
	testing.expect_value(t, vorg_err, nil)
	for gid in glyph_ids(4) {
		expect_glyph(
			t,
			gid,
			scaled_glyph_metrics_v_origin_y(&metrics, gid),
			ppem_scale_y(&scale, unit(i32(vorg_vertical_origin_y(&vorg, gid)))),
		)
	}
	// And it answers even where the ink is measured differently.
	ink := Extents_F32 {
		x_bearing = 0.0,
		y_bearing = 999.0,
		width     = 1.0,
		height    = 1.0,
	}
	overridden := scaled_glyph_metrics_with_glyph_extents(metrics, always(&ink))
	for gid in glyph_ids(4) {
		testing.expect_value(
			t,
			scaled_glyph_metrics_v_origin_y(&overridden, gid),
			scaled_glyph_metrics_v_origin_y(&metrics, gid),
		)
	}
}

@(test)
port__model__metrics__scaled__tests__vmtx_uses_the_glyf_top_phantom_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	// With no `VORG`, the top phantom point includes the top side bearing.
	font, scale, ok := scaled_font(t, VERT, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	glyph_metrics := font_glyph_metrics(&font)
	metrics := glyph_metrics_scaled(glyph_metrics, scale, &ppem_type)
	first := font_types.Glyph_Id(1)
	testing.expect(t, testkit.maybe(glyph_metrics_stated_v_origin(&glyph_metrics, first)) == nil)
	checked := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		extents, has_extents := glyph_metrics_extents_exact(&glyph_metrics, gid).?
		bearing, has_bearing := glyph_metrics_stated_v_bearing(&glyph_metrics, gid)
		if !has_extents || !has_bearing {
			continue
		}
		origin, has_origin := glyph_metrics_glyf_v_origin(&glyph_metrics, gid)
		testing.expect(t, has_origin)
		expect_glyph(t, gid, scaled_glyph_metrics_v_origin_y(&metrics, gid), ppem_scale_y(&scale, origin))
		expect_glyph(t, gid, origin, extents.y_bearing + bearing)
		checked += 1
	}
	testing.expect(t, checked > 0, "no glyph stated both")

	ink := Extents_F32 {
		x_bearing = 0.0,
		y_bearing = 999.0,
		width     = 1.0,
		height    = 1.0,
	}
	overridden := scaled_glyph_metrics_with_glyph_extents(metrics, always(&ink))
	testing.expect_value(
		t,
		scaled_glyph_metrics_v_origin_y(&overridden, first),
		scaled_glyph_metrics_v_origin_y(&metrics, first),
	)
}

@(test)
port__model__metrics__scaled__tests__without_vmtx_the_ink_is_centered_in_the_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The leftover of the line, half above the ink and half below it.
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	glyph_metrics := font_glyph_metrics(&font)
	metrics := glyph_metrics_scaled(glyph_metrics, scale, &ppem_type)
	testing.expect(t, testkit.maybe(glyph_metrics_stated_v_bearing(&glyph_metrics, font_types.Glyph_Id(1))) == nil)
	line, has_line := glyph_metrics_line_extents(&glyph_metrics)
	testing.expect(t, has_line)
	height := ppem_scale_y(&scale, line.ascender) - ppem_scale_y(&scale, line.descender)
	checked := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		stated, has_extents := glyph_metrics_extents_exact(&glyph_metrics, gid).?
		if !has_extents {
			continue
		}
		extents := ppem_scale_glyph_extents(&scale, stated)
		expect_glyph(
			t,
			gid,
			scaled_glyph_metrics_v_origin_y(&metrics, gid),
			extents.y_bearing + (height - extents.height) / 2.0,
		)
		checked += 1
	}
	testing.expect(t, checked > 0)
}

@(test)
port__model__metrics__scaled__tests__an_empty_glyph_is_centered_but_unavailable_extents_use_the_ascender :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	glyph_metrics := font_glyph_metrics(&font)
	metrics := glyph_metrics_scaled(glyph_metrics, scale, &ppem_type)
	line := scaled_glyph_metrics_origin_line(&metrics)
	overridden := scaled_glyph_metrics_with_glyph_extents(metrics, absent())
	checked := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		if glyph_metrics_extents(&glyph_metrics, gid) != Maybe(Extents_F32)(Extents_F32{}) {
			continue
		}
		expect_glyph(t, gid, scaled_glyph_metrics_v_origin_y(&metrics, gid), (line.ascender - line.descender) / 2.0)
		testing.expect_value(t, scaled_glyph_metrics_v_origin_y(&overridden, gid), line.ascender)
		checked += 1
	}
	testing.expect(t, checked > 0, "no glyph was empty")
}

@(test)
port__model__metrics__scaled__tests__a_supplied_measurement_moves_the_origin_with_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The two middle rungs read the ink, so a caller substituting its own
	// gets an origin consistent with it rather than with the font.
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
	ink := Extents_F32 {
		x_bearing = 0.0,
		y_bearing = 100.0,
		width     = 10.0,
		height    = 20.0,
	}
	overridden := scaled_glyph_metrics_with_glyph_extents(metrics, always(&ink))
	line := scaled_glyph_metrics_origin_line(&metrics)
	height := line.ascender - line.descender
	expected := ink.y_bearing + (height - ink.height) / 2.0
	moved := 0
	gids := glyph_ids(font_num_glyphs(&font))
	for gid in gids {
		expect_glyph(t, gid, scaled_glyph_metrics_v_origin_y(&overridden, gid), expected)
		moved += int(scaled_glyph_metrics_v_origin_y(&metrics, gid) != expected)
	}
	testing.expect(t, moved > 0, "the font already agreed everywhere")

	origins := make([]f32, len(gids), context.temp_allocator)
	scaled_origin_batch(&overridden, gids, origins)
	for origin in origins {
		testing.expect_value(t, origin, expected)
	}
}

@(test)
port__model__metrics__scaled__tests__a_supplied_line_moves_the_origin_with_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The centered rung measures against the line, so a caller laying out
	// against its own line gets an origin in that line.
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
	taller := scaled_glyph_metrics_with_line_extents(metrics, scaled_line(100.0, -20.0))
	gid, found := drawn_glyph(t, &font)
	if !found {
		return
	}
	testing.expect(t, scaled_glyph_metrics_v_origin_y(&taller, gid) != scaled_glyph_metrics_v_origin_y(&metrics, gid))
}

@(test)
port__model__metrics__scaled__tests__a_run_of_origins_agrees_with_one_at_a_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	for data in ([3]string{VORG_FONT, VERT, STATIC}) {
		font, scale, ok := scaled_font(t, data, 16.0)
		if !ok {
			return
		}
		defer font_destroy(&font)
		metrics := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
		glyphs := glyph_ids(font_num_glyphs(&font))
		batched := make([]f32, len(glyphs), context.temp_allocator)
		scaled_origin_batch(&metrics, glyphs, batched)
		for gid, i in glyphs {
			expect_glyph(t, gid, scaled_glyph_metrics_v_origin_y(&metrics, gid), batched[i])
		}
	}
}

@(test)
port__model__metrics__scaled__tests__a_font_stating_no_line_is_given_one_proportioned_to_its_em :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Four fifths of the em above the baseline and the rest below, which
	// is what a glyph with no ink to measure then sits on.
	data, data_ok := read_testdata(t, STATIC)
	if !data_ok {
		return
	}
	defer delete(data)
	hide := [2]font_types.Tag{{'h', 'h', 'e', 'a'}, {'O', 'S', '/', '2'}}
	font, ok := callback_font(t, {data = data, hide = hide[:]})
	if !ok {
		return
	}
	defer font_destroy(&font)
	glyph_metrics := font_glyph_metrics(&font)
	testing.expect(t, testkit.maybe(glyph_metrics_line_extents(&glyph_metrics)) == nil)
	em := font_units_per_em(&font)
	testing.expect(t, em > 0, "the em itself has to survive for this to mean anything")

	scale := Ppem {
		ppem = 16.0,
		upem = em,
	}
	metrics := glyph_metrics_scaled(glyph_metrics, scale, &ppem_type)
	ascender := exact(f64(em) * 0.8)
	empty, found := empty_glyph(t, &font)
	if !found {
		return
	}
	testing.expect_value(
		t,
		scaled_glyph_metrics_v_origin_y(&metrics, empty),
		ppem_scale_y(&scale, unit(i32(em))) / 2.0,
	)
	overridden := scaled_glyph_metrics_with_glyph_extents(metrics, absent())
	testing.expect_value(t, scaled_glyph_metrics_v_origin_y(&overridden, empty), ppem_scale_y(&scale, ascender))
	// And the line it implies is a whole em tall, so a glyph with no
	// vertical metrics still advances by one.
	testing.expect_value(
		t,
		scaled_glyph_metrics_v_advance(&metrics, empty),
		ppem_scale_y(&scale, ascender) - ppem_scale_y(&scale, ascender - unit(i32(em))),
	)
}

// `STATIC` with the ends of its `hhea` line replaced, and no `OS/2` to
// be read ahead of it. `data` is `STATIC`'s bytes.
font_with_hhea_ends :: proc(t: ^testing.T, data: []u8, ascender, descender: i16) -> (font: Font, ok: bool) {
	@(static, rodata)
	HIDE := [1]font_types.Tag{{'O', 'S', '/', '2'}}
	return callback_font(
		t,
		{
			data = data,
			hide = HIDE[:],
			first = ascender,
			second = descender,
			edit = proc(e: ^Table_Env, tag: font_types.Tag, bytes_: ^[dynamic]u8) {
				if tag == (font_types.Tag{'h', 'h', 'e', 'a'}) && len(bytes_) >= 8 {
					// Both ends sit right after the version.
					put_u16(bytes_[4:6], u16(e.first))
					put_u16(bytes_[6:8], u16(e.second))
				}
			},
		},
	)
}

@(test)
port__model__metrics__scaled__tests__the_ends_of_the_line_are_signed_whatever_the_font_says :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Fonts state these both ways round: some as positions, where the
	// descender runs down and is negative, and some as magnitudes, where
	// it is not. All three describe one line and have to measure as one.
	data, data_ok := read_testdata(t, STATIC)
	if !data_ok {
		return
	}
	defer delete(data)
	stated, stated_ok := font_with_hhea_ends(t, data, 1600, -400)
	if !stated_ok {
		return
	}
	defer font_destroy(&stated)
	scale := Ppem {
		ppem = 16.0,
		upem = font_units_per_em(&stated),
	}
	empty, has_empty := empty_glyph(t, &stated)
	ink, has_ink := drawn_glyph(t, &stated)
	if !has_empty || !has_ink {
		return
	}
	expected := glyph_metrics_scaled(font_glyph_metrics(&stated), scale, &ppem_type)
	for ends in ([3][2]i16{{1600, 400}, {-1600, 400}, {-1600, -400}}) {
		font, ok := font_with_hhea_ends(t, data, ends[0], ends[1])
		if !ok {
			return
		}
		defer font_destroy(&font)
		actual := glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type)
		// The line itself, through the two rungs that read it.
		testing.expectf(
			t,
			scaled_glyph_metrics_v_origin_y(&actual, empty) == scaled_glyph_metrics_v_origin_y(&expected, empty),
			"ascender %d, descender %d",
			ends[0],
			ends[1],
		)
		testing.expectf(
			t,
			scaled_glyph_metrics_v_origin_y(&actual, ink) == scaled_glyph_metrics_v_origin_y(&expected, ink),
			"ascender %d, descender %d",
			ends[0],
			ends[1],
		)
		// And the height a glyph advances by, which is that line too.
		testing.expectf(
			t,
			scaled_glyph_metrics_v_advance(&actual, ink) == scaled_glyph_metrics_v_advance(&expected, ink),
			"ascender %d, descender %d",
			ends[0],
			ends[1],
		)
	}
	// And the line really is the one the font states, not a fallback that
	// would agree by accident.
	testing.expect_value(t, scaled_glyph_metrics_v_origin_y(&expected, empty), ppem_scale_y(&scale, unit(1000)))
}

// A scale of its own with no size, which delegates everything else.
No_Size :: struct {
	scale: Metrics_Scale_F32,
}

// Without `ppem`, as the scale has no size.
@(rodata)
no_size_type := Scale_Type(No_Size, f32) {
	add = metrics_scale_f32_add,
	sub = metrics_scale_f32_sub,
	half = metrics_scale_f32_half,
	scale_x = proc(self: ^No_Size, value: F48) -> f32 {return metrics_scale_f32_scale_x(&self.scale, value)},
	scale_y = proc(self: ^No_Size, value: F48) -> f32 {return metrics_scale_f32_scale_y(&self.scale, value)},
	scale_glyph_extents = proc(self: ^No_Size, extents: Extents_F48) -> Extents_F32 {
		return metrics_scale_f32_scale_glyph_extents(&self.scale, extents)
	},
	scale_rect = proc(self: ^No_Size, bounds: font_types.Bounding_Box(F48)) -> font_types.Bounding_Box(f32) {
		return metrics_scale_f32_scale_rect(&self.scale, bounds)
	},
}

// A bitmap is measured from the strike for the scale's size, and a scale
// with no size measures from the largest strike.
@(test)
port__model__metrics__scaled__tests__the_scale_chooses_the_bitmap_strike :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, CBDT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	glyph := font_types.Glyph_Id(2)
	upem := font_units_per_em(&font)
	metrics := font_glyph_metrics(&font)
	at_12 := glyph_metrics_with_bitmap_ppem(metrics, 12.0)
	unsized := glyph_metrics_with_bitmap_ppem(metrics, nil)
	for scale in ([2]Metrics_Scale_F32{metrics_scale_f32_from_ppem(12.0, upem), metrics_scale_f32_make(12.0, 10.0, upem)}) {
		scale := scale
		testing.expect_value(t, scale.ppem, 12.0)
		expected: Maybe(Extents_F32)
		if extents, has_ink := glyph_metrics_extents_exact(&at_12, glyph).?; has_ink {
			expected = metrics_scale_f32_scale_glyph_extents(&scale, extents)
		}
		scaled := glyph_metrics_scaled(metrics, scale, &metrics_scale_f32_type)
		testing.expect_value(t, scaled_glyph_metrics_extents(&scaled, glyph), expected)
	}
	fixed := metrics_scale26_dot6_make(10.0, 14.0, upem)
	testing.expect_value(t, fixed.ppem, 14.0)
	// The 12 ppem strike and the largest measure the glyph differently.
	testing.expect(t, glyph_metrics_extents_exact(&at_12, glyph) != glyph_metrics_extents_exact(&unsized, glyph))
	// A scale of its own with no size gets the largest strike.
	no_size := No_Size{metrics_scale_f32_from_ppem(12.0, upem)}
	largest: Maybe(Extents_F32)
	if extents, has_ink := glyph_metrics_extents_exact(&unsized, glyph).?; has_ink {
		largest = metrics_scale_f32_scale_glyph_extents(&no_size.scale, extents)
	}
	scaled := glyph_metrics_scaled(metrics, no_size, &no_size_type)
	testing.expect_value(t, scaled_glyph_metrics_extents(&scaled, glyph), largest)
}

@(test)
port__model__metrics__scaled__tests__a_supplied_line_is_taken_as_it_was_given :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The signing is what HarfBuzz applies to what it reads from a font.
	// A caller stating its own line has already decided, so an ascender
	// below the baseline stays there.
	font, scale, ok := scaled_font(t, STATIC, 16.0)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := scaled_glyph_metrics_with_line_extents(
		glyph_metrics_scaled(font_glyph_metrics(&font), scale, &ppem_type),
		scaled_line(-100.0, 20.0),
	)
	overridden := scaled_glyph_metrics_with_glyph_extents(metrics, absent())
	empty, found := empty_glyph(t, &font)
	if !found {
		return
	}
	testing.expect_value(t, scaled_glyph_metrics_v_origin_y(&overridden, empty), -100.0)
}

// A present glyph of `font` with no outline and a zero box.
empty_glyph :: proc(t: ^testing.T, font: ^Font, loc := #caller_location) -> (glyph: Glyph_Id, ok: bool) {
	metrics := font_glyph_metrics(font)
	for gid in glyph_ids(font_num_glyphs(font)) {
		if glyph_metrics_extents(&metrics, gid) == Maybe(Extents_F32)(Extents_F32{}) {
			return gid, true
		}
	}
	testing.expect(t, false, "no glyph has a zero box", loc = loc)
	return {}, false
}

// A glyph of `font` with ink to measure against.
drawn_glyph :: proc(t: ^testing.T, font: ^Font, loc := #caller_location) -> (glyph: Glyph_Id, ok: bool) {
	metrics := font_glyph_metrics(font)
	for gid in glyph_ids(font_num_glyphs(font)) {
		if glyph_metrics_extents(&metrics, gid) != nil {
			return gid, true
		}
	}
	testing.expect(t, false, "no glyph drew anything", loc = loc)
	return {}, false
}

// ---------------------------------------------------------------------------
// glyph.rs
// ---------------------------------------------------------------------------

@(test)
port__model__metrics__glyph__tests__extended_metrics_in_the_cached_font_model :: proc(t: ^testing.T) {
	testkit.begin(t)
	outlines := [3]Maybe(font_types.Tag){nil, font_types.Tag{'g', 'l', 'y', 'f'}, font_types.Tag{'G', 'L', 'Y', 'F'}}
	for outline in outlines {
		for legacy in ([2]bool{false, true}) {
			font, ok := font_from(t, metrics_font(true, legacy, outline))
			if !ok {
				return
			}
			defer font_destroy(&font)
			testing.expect_value(t, font_num_glyphs(&font), 70002)
			maxp, maxp_err := table_provider_maxp_extended(font_tables(&font))
			testing.expect_value(t, maxp_err, nil)
			testing.expect_value(t, font_types.uint24_to_u32(maxp_extended_num_glyphs(&maxp)), 70002)
			hhea, hhea_err := table_provider_hhea_extended(font_tables(&font))
			testing.expect_value(t, hhea_err, nil)
			testing.expect_value(t, hhea_extended_number_of_h_metrics(&hhea), 70000)
			vhea, vhea_err := table_provider_vhea_extended(font_tables(&font))
			testing.expect_value(t, vhea_err, nil)
			testing.expect_value(t, vhea_extended_number_of_long_ver_metrics(&vhea), 70000)
			metrics := font_glyph_metrics(&font)
			for gid in ([4]u32{0, 65535, 65536, 69999}) {
				glyph := font_types.Glyph_Id(gid)
				testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, glyph), unit(i32(1000 + gid % 100)))
				testing.expect_value(t, glyph_metrics_v_advance_exact(&metrics, glyph), unit(i32(1200 + gid % 100)))
			}
			last := font_types.Glyph_Id(70001)
			testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, last), unit(1099))
			testing.expect_value(t, glyph_metrics_v_advance_exact(&metrics, last), unit(1299))
			past := font_types.Glyph_Id(70002)
			testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, past), font_types.F48_DOT16_ZERO)
		}
	}
}

@(test)
port__model__metrics__glyph__tests__extended_metrics_from_callback_tables_are_cached :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := metrics_font(true, true, nil)
	asked: Asked
	defer asked_destroy(&asked)
	font, ok := callback_font(t, {data = data, asked = &asked})
	if !ok {
		return
	}
	defer font_destroy(&font)
	for _ in 0 ..< 2 {
		metrics := font_glyph_metrics(&font)
		testing.expect_value(t, font_num_glyphs(&font), 70002)
		glyph := font_types.Glyph_Id(65536)
		testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, glyph), unit(1036))
		testing.expect_value(t, glyph_metrics_v_advance_exact(&metrics, glyph), unit(1236))
	}
	for tag in ([5]string{"MAXP", "HHEA", "HMTX", "VHEA", "VMTX"}) {
		testing.expect_value(t, asked_count(&asked, tag), 1)
	}
	for tag in ([5]string{"maxp", "hhea", "hmtx", "vhea", "vmtx"}) {
		testing.expect(t, !asked_for(&asked, tag))
	}
}

@(test)
port__model__metrics__glyph__tests__extended_outline_extents_in_the_cached_font_model :: proc(t: ^testing.T) {
	testkit.begin(t)
	for long_loca in ([2]bool{false, true}) {
		font, ok := font_from(t, outlines_font(true, true, true, long_loca))
		if !ok {
			return
		}
		defer font_destroy(&font)
		metrics := font_glyph_metrics(&font)
		for gid in ([2]u32{1, 65536}) {
			extents, has_ink := glyph_metrics_extents_exact(&metrics, font_types.Glyph_Id(gid)).?
			testing.expect(t, has_ink)
			testing.expect_value(t, extents.width, unit(80))
			testing.expect_value(t, extents.height, unit(80))
		}
	}
}

@(test)
port__model__metrics__glyph__tests__extended_gvar_metrics_and_extents_in_the_cached_font_model :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		gid:   u32,
		delta: f64,
		shift: f64,
	}
	for long_offsets in ([2]bool{false, true}) {
		for legacy in ([2]bool{false, true}) {
			font, ok := font_from(t, variable_outlines_font(true, legacy, long_offsets))
			if !ok {
				return
			}
			defer font_destroy(&font)
			gvar, gvar_err := table_provider_selected_gvar(font_tables(&font))
			testing.expect_value(t, gvar_err, nil)
			testing.expect_value(t, selected_gvar_glyph_count(&gvar), 65537)
			for coord in ([3]f32{0.0, 0.5, 1.0}) {
				instance := at(&font, coord)
				defer font_destroy(&instance)
				metrics := font_glyph_metrics(&instance)
				for c in ([2]Case{{65536, 100.0, 40.0}, {1, 60.0, 60.0}}) {
					id := font_types.Glyph_Id(c.gid)
					testing.expect_value(
						t,
						glyph_metrics_h_advance_exact(&metrics, id),
						exact(1000.0 + c.delta * f64(coord)),
					)
					v_delta: f64 = 60.0 if c.gid == 65536 else 0.0
					testing.expect_value(
						t,
						glyph_metrics_v_advance_exact(&metrics, id),
						exact(1200.0 + v_delta * f64(coord)),
					)
					extents, has_ink := glyph_metrics_extents_exact(&metrics, id).?
					testing.expect(t, has_ink)
					testing.expectf(
						t,
						extents.x_bearing == exact(c.shift * f64(coord)),
						"gid %d, coord %v",
						c.gid,
						coord,
					)
					testing.expect_value(t, extents.width, unit(80))
					testing.expect_value(t, extents.height, unit(80))
				}
			}
		}
	}
}

// Has both `HVAR` and `gvar`, so it can answer either way.
VAR :: VAZIRMATN_VAR
// Eleven glyphs but one long metric, so ten of them are in the tail.
TAIL :: MATERIAL_SYMBOLS_SUBSET
// Charstring outlines, with no `glyf` to answer ahead of them.
CFF :: NOTO_SANS_JP_CFF
CFF2 :: CFF2_FONT

@(test)
port__model__metrics__glyph__tests__vertical_origins_in_design_units_match_their_sources_and_batch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for data in ([3]string{VORG_FONT, MPLUS1CODE_VERTICAL_SUBSET, STATIC}) {
		font, ok := font_of(t, data)
		if !ok {
			return
		}
		defer font_destroy(&font)
		metrics := font_glyph_metrics(&font)
		glyphs := glyph_ids(font_num_glyphs(&font))
		batched := make([]F48, len(glyphs), context.temp_allocator)
		origin_batch(&metrics, glyphs, batched)
		for glyph, i in glyphs {
			origin := batched[i]
			expect_glyph(t, glyph, origin, glyph_metrics_v_origin_y_exact(&metrics, glyph))
			testing.expect_value(t, font_types.f48_dot16_to_f32(origin), glyph_metrics_v_origin_y(&metrics, glyph))
			if stated, has_stated := glyph_metrics_stated_v_origin(&metrics, glyph); has_stated {
				testing.expect_value(t, origin, stated)
			} else if phantom, has_phantom := glyph_metrics_glyf_v_origin(&metrics, glyph); has_phantom {
				testing.expect_value(t, origin, phantom)
			}
		}
	}
}

@(test)
port__model__metrics__glyph__tests__a_width_is_what_hmtx_stores :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A font with a tail, so this covers both halves of `hmtx`.
	data, data_ok := read_testdata(t, TAIL)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	direct, direct_ok := font_ref_of(t, data)
	if !direct_ok {
		return
	}
	hmtx, hmtx_err := table_provider_hmtx(&direct)
	testing.expect_value(t, hmtx_err, nil)
	maxp, maxp_err := table_provider_maxp(&direct)
	testing.expect_value(t, maxp_err, nil)
	num_glyphs := maxp_num_glyphs(&maxp)
	testing.expect(t, num_glyphs > 1)
	metrics := font_glyph_metrics(&font)
	for gid in glyph_ids(u32(num_glyphs)) {
		expected, has_advance := hmtx_advance(&hmtx, gid)
		testing.expect(t, has_advance)
		testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, gid), unit(i32(expected)))
	}
}

@(test)
port__model__metrics__glyph__tests__a_glyph_past_the_end_advances_by_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Deliberately unlike `hmtx_advance`, which clamps to the last long
	// metric and so reports a width for a glyph the font does not have.
	// HarfBuzz returns zero once a font has metrics at all, and a shaper
	// handed a bad glyph id is better served by nothing than by whatever
	// the last real glyph happened to measure.
	data, data_ok := read_testdata(t, STATIC)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	direct, direct_ok := font_ref_of(t, data)
	if !direct_ok {
		return
	}
	maxp, maxp_err := table_provider_maxp(&direct)
	testing.expect_value(t, maxp_err, nil)
	past := font_types.Glyph_Id(u32(maxp_num_glyphs(&maxp)))

	metrics := font_glyph_metrics(&font)
	testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, past), font_types.F48_DOT16_ZERO)
	hmtx, hmtx_err := table_provider_hmtx(&direct)
	testing.expect_value(t, hmtx_err, nil)
	clamped, has_clamped := hmtx_advance(&hmtx, past)
	testing.expect(t, has_clamped && clamped > 0)
	testing.expect_value(
		t,
		glyph_metrics_h_advance_exact(&metrics, font_types.Glyph_Id(60000)),
		font_types.F48_DOT16_ZERO,
	)
}

@(test)
port__model__metrics__glyph__tests__a_font_with_no_widths_gives_every_glyph_half_an_em :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, NAMES_ONLY)
	if !ok {
		return
	}
	defer font_destroy(&font)
	// That font has no `head` either, so the em is 1000.
	metrics := font_glyph_metrics(&font)
	testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, font_types.Glyph_Id(1)), unit(500))
}

@(test)
port__model__metrics__glyph__tests__glyphs_past_the_long_metrics_share_the_last_advance :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `hmtx` stores a full metric for the first `numberOfHMetrics`
	// glyphs and a bare side bearing for the rest, which all advance by
	// the last stated width. That tail is how a font records a run of
	// glyphs of equal width, and it is most of this font.
	data, data_ok := read_testdata(t, TAIL)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	direct, direct_ok := font_ref_of(t, data)
	if !direct_ok {
		return
	}
	maxp, maxp_err := table_provider_maxp(&direct)
	testing.expect_value(t, maxp_err, nil)
	hhea, hhea_err := table_provider_hhea(&direct)
	testing.expect_value(t, hhea_err, nil)
	num_glyphs := u32(maxp_num_glyphs(&maxp))
	num_long := u32(hhea_number_of_h_metrics(&hhea))
	testing.expect(t, num_long < num_glyphs, "this font has no tail to test")

	metrics := font_glyph_metrics(&font)
	last := glyph_metrics_h_advance_exact(&metrics, font_types.Glyph_Id(num_long - 1))
	testing.expect(t, last > font_types.F48_DOT16_ZERO)
	for gid in num_long ..< num_glyphs {
		testing.expectf(
			t,
			glyph_metrics_h_advance_exact(&metrics, font_types.Glyph_Id(gid)) == last,
			"glyph %d is in the tail and should share the last advance",
			gid,
		)
	}
	// And the tail stops at the end of the font rather than running on.
	testing.expect_value(
		t,
		glyph_metrics_h_advance_exact(&metrics, font_types.Glyph_Id(num_glyphs)),
		font_types.F48_DOT16_ZERO,
	)
}

@(test)
port__model__metrics__glyph__tests__glyphs_beyond_the_font_measure_zero_at_any_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The delta set index map clamps an out of range glyph onto its
	// last entry, so without a check these would take the last real
	// glyph's delta and report an advance, and a negative one at that.
	font, ok := font_of(t, VAR)
	if !ok {
		return
	}
	defer font_destroy(&font)
	num_glyphs := font_num_glyphs(&font)
	instance := at(&font, -1.0)
	defer font_destroy(&instance)
	varied, plain := font_glyph_metrics(&instance), font_glyph_metrics(&font)
	last := font_types.Glyph_Id(num_glyphs - 1)
	testing.expect(
		t,
		glyph_metrics_h_advance_exact(&varied, last) != glyph_metrics_h_advance_exact(&plain, last),
		"the last real glyph should move, or this proves nothing",
	)
	for raw in ([3]u32{num_glyphs, num_glyphs + 1, max(u32)}) {
		gid := font_types.Glyph_Id(raw)
		testing.expectf(
			t,
			glyph_metrics_h_advance_exact(&varied, gid) == font_types.F48_DOT16_ZERO,
			"glyph %d is beyond the font",
			raw,
		)
		testing.expect_value(t, glyph_metrics_h_advance_exact(&plain, gid), font_types.F48_DOT16_ZERO)
	}
}

// Has `vmtx`, `VVAR` and one axis, so it can vary vertically.
VERT_VAR :: CFF2_FONT
// `VERT`, declared with scaled.rs's tests, has `vmtx`, `VVAR` and `gvar`,
// which disagree about the advance.

@(test)
port__model__metrics__glyph__tests__a_type1_glyph_stacks_by_the_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Type 1 has no `vmtx`, so its glyphs take the line, which such a
	// font derives from its bounding box. Every glyph gets the same
	// height while their widths differ, and no location moves either.
	//
	// FreeType instead gives each Type 1 glyph 12/10 of its own ink
	// height. Nothing here follows it: one rule for every font without
	// vertical metrics is easier to predict than a per-glyph heuristic,
	// and HarfBuzz has no opinion because it does not read Type 1.
	font, ok := font_of(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer font_destroy(&font)
	line, has_line := metrics_h_line(font_metrics(&font))
	testing.expect(t, has_line)
	height := line.ascender - line.descender
	testing.expect(t, height > font_types.F48_DOT16_ZERO)
	metrics := font_glyph_metrics(&font)
	widths := make(map[i64]struct{}, context.temp_allocator)
	for gid in glyph_ids(font_num_glyphs(&font)) {
		expect_glyph(t, gid, glyph_metrics_v_advance_exact(&metrics, gid), height)
		widths[i64(glyph_metrics_h_advance_exact(&metrics, gid))] = {}
	}
	testing.expect(t, len(widths) > 1, "every glyph is the same width, so this proves nothing")
}

@(test)
port__model__metrics__glyph__tests__vertical_advances_come_from_vmtx :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VERT_VAR)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	direct, direct_ok := font_ref_of(t, data)
	if !direct_ok {
		return
	}
	vmtx, vmtx_err := table_provider_vmtx(&direct)
	testing.expect_value(t, vmtx_err, nil)
	metrics := font_glyph_metrics(&font)
	checked := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		stated := vmtx_advance(&vmtx, gid) or_continue
		expect_glyph(t, gid, glyph_metrics_v_advance_exact(&metrics, gid), unit(i32(stated)))
		checked += 1
	}
	testing.expect(t, checked > 1, "this font states no vertical advances")
}

@(test)
port__model__metrics__glyph__tests__vorg_reads_the_vvar_origin_delta_at_a_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Pair the VORG fixture with a variable CFF2 font so both tables
	// answer. This VVAR fixture's origin deltas are zero, but requesting
	// the table proves the varied branch is taken.
	data, data_ok := read_testdata(t, VERT_VAR)
	defer delete(data)
	vorg_data, vorg_data_ok := read_testdata(t, VORG_FONT)
	defer delete(vorg_data)
	if !data_ok || !vorg_data_ok {
		return
	}
	asked: Asked
	defer asked_destroy(&asked)
	font, ok := callback_font(t, {data = data, asked = &asked, vorg = vorg_data})
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -1.0)
	defer font_destroy(&instance)
	gid := font_types.Glyph_Id(1)
	direct, direct_ok := font_ref_of(t, vorg_data)
	if !direct_ok {
		return
	}
	vorg, vorg_err := table_provider_vorg(&direct)
	testing.expect_value(t, vorg_err, nil)
	metrics := font_glyph_metrics(&instance)
	testing.expect_value(
		t,
		testkit.maybe(glyph_metrics_stated_v_origin(&metrics, gid)),
		Maybe(F48)(unit(i32(vorg_vertical_origin_y(&vorg, gid)))),
	)
	testing.expect(t, asked_for(&asked, "VVAR"))
}

@(test)
port__model__metrics__glyph__tests__without_vmtx_glyphs_advance_by_the_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A horizontal font stacks by the line it lays text on, so every
	// glyph gets the same height whatever its width.
	font, ok := font_of(t, STATIC)
	if !ok {
		return
	}
	defer font_destroy(&font)
	line, has_line := metrics_h_line(font_metrics(&font))
	testing.expect(t, has_line)
	expected := line.ascender - line.descender
	testing.expect(t, expected > font_types.F48_DOT16_ZERO)
	metrics := font_glyph_metrics(&font)
	for gid in glyph_ids(min(font_num_glyphs(&font), 16)) {
		expect_glyph(t, gid, glyph_metrics_v_advance_exact(&metrics, gid), expected)
	}
}

@(test)
port__model__metrics__glyph__tests__a_location_moves_a_vertical_advance :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, VERT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -1.0)
	defer font_destroy(&instance)
	varied, plain := font_glyph_metrics(&instance), font_glyph_metrics(&font)
	moved := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		moved += int(glyph_metrics_v_advance_exact(&varied, gid) != glyph_metrics_v_advance_exact(&plain, gid))
	}
	testing.expect(t, moved > 0, "no glyph moved at the light end of the axis")
}

@(test)
port__model__metrics__glyph__tests__phantom_points_measure_a_glyph_the_same_as_vvar :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Both describe the same font, so where the font is written
	// consistently they agree. Withholding `VVAR` drives the phantom
	// point path rather than reimplementing it alongside.
	data, data_ok := read_testdata(t, VERT)
	if !data_ok {
		return
	}
	defer delete(data)
	with, with_ok := font_from(t, data)
	if !with_ok {
		return
	}
	defer font_destroy(&with)
	asked: Asked
	defer asked_destroy(&asked)
	hide := [1]font_types.Tag{{'V', 'V', 'A', 'R'}}
	without, without_ok := callback_font(t, {data = data, asked = &asked, hide = hide[:]})
	if !without_ok {
		return
	}
	defer font_destroy(&without)
	a, b := at(&with, -1.0), at(&without, -1.0)
	defer font_destroy(&a)
	defer font_destroy(&b)
	ma, mb := font_glyph_metrics(&a), font_glyph_metrics(&b)
	// The composite is the exception: it carries its component's metrics
	// through `USE_MY_METRICS`, and this font states a delta there that
	// its own `vmtx` has already counted, so the two differ by it.
	composite := font_types.Glyph_Id(2)
	for gid in glyph_ids(font_num_glyphs(&with)) {
		if gid == composite {
			continue
		}
		expect_glyph(t, gid, glyph_metrics_v_advance_exact(&ma, gid), glyph_metrics_v_advance_exact(&mb, gid))
	}
	testing.expect_value(
		t,
		glyph_metrics_v_advance_exact(&mb, composite) - glyph_metrics_v_advance_exact(&ma, composite),
		unit(235),
	)
}

@(test)
port__model__metrics__glyph__tests__vvar_answering_keeps_gvar_and_the_outlines_unread :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VERT)
	if !data_ok {
		return
	}
	defer delete(data)
	asked: Asked
	defer asked_destroy(&asked)
	font, ok := callback_font(t, {data = data, asked = &asked})
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -1.0)
	defer font_destroy(&instance)
	metrics := font_glyph_metrics(&instance)
	for gid in glyph_ids(font_num_glyphs(&font)) {
		testing.expect(t, glyph_metrics_v_advance_exact(&metrics, gid) > font_types.F48_DOT16_ZERO)
	}
	testing.expect(t, asked_for(&asked, "VVAR"))
	for unread in ([3]string{"gvar", "glyf", "loca"}) {
		testing.expectf(t, !asked_for(&asked, unread), "%s was read", unread)
	}
}

@(test)
port__model__metrics__glyph__tests__a_vertical_batch_agrees_with_one_at_a_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		data:  string,
		coord: f32,
	}
	for c in ([3]Case{{VERT_VAR, 0.0}, {VERT_VAR, -1.0}, {STATIC, 0.0}}) {
		font, ok := font_of(t, c.data)
		if !ok {
			return
		}
		defer font_destroy(&font)
		instance := at(&font, c.coord)
		defer font_destroy(&instance)
		metrics := font_glyph_metrics(&instance)
		gids := glyph_ids(16)
		batch: [16]F48
		v_batch(&metrics, gids, batch[:])
		for gid, i in gids {
			expect_glyph(t, gid, glyph_metrics_v_advance_exact(&metrics, gid), batch[i])
		}
	}
}

@(test)
port__model__metrics__glyph__tests__the_tables_are_parsed_once_for_the_font :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, VAR)
	if !ok {
		return
	}
	defer font_destroy(&font)
	first := font_h_metric_records(&font)
	for _ in 0 ..< 8 {
		testing.expect(t, font_h_metric_records(&font) == first)
	}
	// And clones share it, since they share one font behind a refcount.
	clone := font_clone(&font)
	defer font_destroy(&clone)
	testing.expect(t, font_h_metric_records(&clone) == first)
}

@(test)
port__model__metrics__glyph__tests__a_batch_agrees_with_one_at_a_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, STATIC)
	if !ok {
		return
	}
	defer font_destroy(&font)
	gids := glyph_ids(16)
	batch: [16]F48
	metrics := font_glyph_metrics(&font)
	h_batch(&metrics, gids, batch[:])
	for gid, i in gids {
		testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, gid), batch[i])
	}
}

@(test)
port__model__metrics__glyph__tests__a_type1_glyph_is_measured_by_its_charstring :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Type 1 states no metrics table, so a width that is neither zero
	// nor half an em can only have come from running the charstring.
	font, ok := font_of(t, NOTO_SERIF_REGULAR_SUBSET_PFB)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := font_glyph_metrics(&font)
	half_em := unit(i32(font_units_per_em(&font)) / 2)
	testing.expect(t, font_num_glyphs(&font) > 1)

	any_width, any_other := false, false
	for gid in glyph_ids(font_num_glyphs(&font)) {
		width := glyph_metrics_h_advance_exact(&metrics, gid)
		any_width |= width > font_types.F48_DOT16_ZERO
		any_other |= width != half_em
	}
	testing.expect(t, any_width)
	testing.expect(t, any_other, "every glyph reported the fallback, so no charstring was run")
}

// The fixture with its font matrix replaced, same length so the rest of
// the header is untouched. `xx` becomes 2, so every advance doubles. Free it
// with `delete`.
type1_with_a_stretched_matrix :: proc(t: ^testing.T) -> (data: []u8, ok: bool) {
	FROM :: "/FontMatrix [0.001 0 0 0.001 0 0 ]"
	TO :: "/FontMatrix [0.002 0 0 0.001 0 0 ]"
	data = read_testdata(t, NOTO_SERIF_REGULAR_SUBSET_PFA) or_return
	start := strings.index(string(data), FROM)
	testing.expect(t, start >= 0, "the fixture states the matrix this test rewrites")
	if start < 0 {
		delete(data)
		return nil, false
	}
	copy(data[start:], TO)
	return data, true
}

@(test)
port__model__metrics__glyph__tests__a_type1_width_is_mapped_by_the_font_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The charstring states a width in its own space, which the matrix
	// maps to design units. The fixture states the usual matrix, where
	// that mapping is the identity and a missing one would go unnoticed,
	// so this stretches it: every advance must double.
	plain, plain_ok := font_of(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !plain_ok {
		return
	}
	defer font_destroy(&plain)
	stretched_data, data_ok := type1_with_a_stretched_matrix(t)
	if !data_ok {
		return
	}
	defer delete(stretched_data)
	stretched, stretched_ok := font_from(t, stretched_data)
	if !stretched_ok {
		return
	}
	defer font_destroy(&stretched)
	a, b := font_glyph_metrics(&plain), font_glyph_metrics(&stretched)
	testing.expect_value(t, font_num_glyphs(&plain), font_num_glyphs(&stretched))

	stretched_any := false
	for gid in glyph_ids(font_num_glyphs(&plain)) {
		width := glyph_metrics_h_advance_exact(&a, gid)
		expect_glyph(t, gid, glyph_metrics_h_advance_exact(&b, gid), font_types.f48_dot16_saturating_add(width, width))
		stretched_any |= width > font_types.F48_DOT16_ZERO
	}
	testing.expect(t, stretched_any, "no glyph had a width to stretch")
}

@(test)
port__model__metrics__glyph__tests__a_type1_matrix_can_make_advances_negative :: proc(t: ^testing.T) {
	testkit.begin(t)
	FROM :: "/FontMatrix [0.001 0 0 0.001 0 0 ]"
	TO :: "/FontMatrix [-0.001 0 0 0.001 0 0 ]"
	original, original_ok := read_testdata(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !original_ok {
		return
	}
	defer delete(original)
	at := strings.index(string(original), FROM)
	if !testing.expect(t, at >= 0) {
		return
	}
	to := TO
	data := slice.concatenate([][]u8{original[:at], transmute([]u8)to, original[at + len(FROM):]})
	defer delete(data)
	direct, direct_err := type1_font_make(data)
	testing.expect_value(t, direct_err, Error.None)
	defer type1_font_destroy(&direct)
	model, model_ok := font_from(t, data)
	if !model_ok {
		return
	}
	defer font_destroy(&model)
	plain, plain_ok := font_from(t, original)
	if !plain_ok {
		return
	}
	defer font_destroy(&plain)
	metrics, plain_metrics := font_glyph_metrics(&model), font_glyph_metrics(&plain)
	negative := false
	for gid in glyph_ids(font_num_glyphs(&model)) {
		expected := -glyph_metrics_h_advance(&plain_metrics, gid)
		expect_glyph(t, gid, glyph_metrics_h_advance(&metrics, gid), expected)
		advance, advance_err := type1_font_advance(&direct, gid, nil)
		testing.expect_value(t, advance_err, Error.None)
		testing.expect_value(t, advance, Maybe(f32)(expected))
		sink := path_null_sink_make()
		drawn, draw_err := type1_font_draw(&direct, gid, nil, &sink.path_sink)
		testing.expect_value(t, draw_err, Error.None)
		testing.expect_value(t, drawn, Maybe(f32)(expected))
		negative |= expected < 0
	}
	testing.expect(t, negative)
}

@(test)
port__model__metrics__glyph__tests__a_type1_advance_is_what_drawing_the_glyph_reports :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `type1_font_draw` is the reference: it maps the charstring's own space
	// to design units through the font matrix. Note that this font states
	// the usual matrix for an em of 1000, where that mapping is the
	// identity, so this pins agreement with it rather than proving
	// the matrix is applied.
	data, data_ok := read_testdata(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	direct, direct_err := type1_font_make(data)
	testing.expect_value(t, direct_err, Error.None)
	defer type1_font_destroy(&direct)
	metrics := font_glyph_metrics(&font)
	for gid in glyph_ids(font_num_glyphs(&font)) {
		sink := path_null_sink_make()
		expected, draw_err := type1_font_draw(&direct, gid, nil, &sink.path_sink)
		if draw_err != .None {
			expected = nil
		}
		expect_glyph(t, gid, glyph_metrics_h_advance(&metrics, gid), expected.? or_else 0.0)
	}
}

@(test)
port__model__metrics__glyph__tests__the_narrowed_advance_agrees_with_the_exact_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	for data in ([3]string{STATIC, TAIL, VAR}) {
		font, ok := font_of(t, data)
		if !ok {
			return
		}
		defer font_destroy(&font)
		metrics := font_glyph_metrics(&font)
		for gid in glyph_ids(font_num_glyphs(&font)) {
			testing.expect_value(
				t,
				glyph_metrics_h_advance(&metrics, gid),
				font_types.f48_dot16_to_f32(glyph_metrics_h_advance_exact(&metrics, gid)),
			)
		}
	}
}

@(test)
port__model__metrics__glyph__tests__the_conversion_decides_what_a_caller_gets_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, STATIC)
	if !ok {
		return
	}
	defer font_destroy(&font)
	gids := [2]Glyph_Id{font_types.Glyph_Id(1), font_types.Glyph_Id(2)}
	exacts: [2]F48
	floats: [2]f32
	metrics := font_glyph_metrics(&font)
	h_batch(&metrics, gids[:], exacts[:])
	glyph_metrics_h_advance_batched(
		&metrics,
		font_types.f48_dot16_to_f32,
		Glyph_Slots(f32){gids[:], floats[:]},
		glyph_slots_next,
	)
	for i in 0 ..< 2 {
		testing.expect_value(t, floats[i], font_types.f48_dot16_to_f32(exacts[i]))
	}
}

@(test)
port__model__metrics__glyph__tests__a_box_is_the_one_the_glyph_states :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Nothing has to be loaded at the default location: the glyph header
	// carries the box.
	data, data_ok := read_testdata(t, STATIC)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := font_glyph_metrics(&font)
	direct, direct_ok := font_ref_of(t, data)
	if !direct_ok {
		return
	}
	glyf, glyf_err := table_provider_glyf(&direct)
	testing.expect_value(t, glyf_err, nil)
	loca, loca_err := table_provider_loca(&direct, nil)
	testing.expect_value(t, loca_err, nil)
	hmtx, hmtx_err := table_provider_hmtx(&direct)
	testing.expect_value(t, hmtx_err, nil)
	drawn, empty := 0, 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		found, err := loca_get_glyf(&loca, gid, &glyf)
		testing.expect_value(t, err, nil)
		if glyph, has_outline := found.?; has_outline {
			glyph := glyph
			if glyph_number_of_contours(&glyph) == 0 {
				expect_glyph(t, gid, glyph_metrics_extents_exact(&metrics, gid), Maybe(Extents_F48)(Extents_F48{}))
				empty += 1
				continue
			}
			bearing, _ := hmtx_side_bearing(&hmtx, gid) // zero if it states none
			x_min, y_min := unit(i32(glyph_x_min(&glyph))), unit(i32(glyph_y_min(&glyph)))
			x_max, y_max := unit(i32(glyph_x_max(&glyph))), unit(i32(glyph_y_max(&glyph)))
			expect_glyph(
				t,
				gid,
				glyph_metrics_extents_exact(&metrics, gid),
				Maybe(Extents_F48)(
				Extents_F48 {
					x_bearing = unit(i32(bearing)),
					y_bearing = y_max,
					width = x_max - x_min,
					height = y_max - y_min,
				},
				),
			)
			drawn += 1
		} else {
			// A valid empty glyph has a zero box.
			expect_glyph(t, gid, glyph_metrics_extents_exact(&metrics, gid), Maybe(Extents_F48)(Extents_F48{}))
			empty += 1
		}
	}
	testing.expectf(t, drawn > 0 && empty > 0, "%d drawn, %d empty", drawn, empty)
}

// `glyph` loaded into temporary memory. `C` and `D` are the types of the
// coordinates and deltas that go with `S`.
load_outline :: proc(
	ctx: ^Outline_Context,
	glyph: Glyph_Id,
	scale: ^$S,
	$C, $D: typeid,
) -> (
	outline: Outline_Ref(C),
	err: Error,
) {
	plan := outline_plan_make(ctx, glyph) or_return
	lengths := outline_plan_buffer_lengths(&plan, S)
	bytes := make([]u8, buffer_lengths_packed_len(&lengths, S), context.temp_allocator)
	buffers := buffers_from_bytes(C, D, bytes, &lengths) or_return
	return outline_plan_load(&plan, ctx, scale, buffers, nil)
}

// `glyph`'s points in font units, as the font's tables load them.
unscaled_points :: proc(t: ^testing.T, font: ^Font, glyph: Glyph_Id) -> []font_types.Point(i32) {
	tables, tables_err := outline_tables_make(font_tables(font))
	testing.expect_value(t, tables_err, nil)
	scale: Unscaled
	loaded, err := load_outline(&tables.outline_context, glyph, &scale, i32, font_types.Fixed)
	testing.expect_value(t, err, Error.None)
	return slice.clone(loaded.points, context.temp_allocator)
}

@(test)
port__model__metrics__glyph__tests__glyf_ink_starts_at_the_stated_left_side_bearing :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, STATIC)
	if !data_ok {
		return
	}
	defer delete(data)
	direct, direct_ok := font_ref_of(t, data)
	if !direct_ok {
		return
	}
	loca, loca_err := table_provider_loca(&direct, nil)
	testing.expect_value(t, loca_err, nil)
	glyf, glyf_err := table_provider_glyf(&direct)
	testing.expect_value(t, glyf_err, nil)
	hmtx, hmtx_err := table_provider_hmtx(&direct)
	testing.expect_value(t, hmtx_err, nil)
	gid: Glyph_Id
	x_min: i16
	found := false
	for candidate in glyph_ids(u32(len(hmtx_h_metrics(&hmtx)))) {
		stated, err := loca_get_glyf(&loca, candidate, &glyf)
		glyph, ok := stated.?
		if err == nil && ok && glyph_number_of_contours(&glyph) > 0 {
			gid, x_min, found = candidate, glyph_x_min(&glyph), true
			break
		}
	}
	testing.expect(t, found)
	if !found {
		return
	}
	bearing := x_min + 17
	font, ok := callback_font(t, {
		data = data,
		at = int(u32(gid)) * 4 + 2,
		first = bearing,
		edit = proc(e: ^Table_Env, tag: font_types.Tag, bytes_: ^[dynamic]u8) {
			if tag == (font_types.Tag{'h', 'm', 't', 'x'}) {
				put_u16(bytes_[e.at:][:2], u16(e.first))
			}
		},
	})
	if !ok {
		return
	}
	defer font_destroy(&font)
	testing.expect(t, bearing != x_min)
	points := unscaled_points(t, &font, gid)
	testing.expect(t, len(points) > 0)
	if len(points) == 0 {
		return
	}
	lo, hi := points[0], points[0]
	for point in points {
		lo = {min(lo.x, point.x), min(lo.y, point.y)}
		hi = {max(hi.x, point.x), max(hi.y, point.y)}
	}
	metrics := font_glyph_metrics(&font)
	testing.expect_value(
		t,
		glyph_metrics_extents_exact(&metrics, gid),
		Maybe(Extents_F48)(
		Extents_F48 {
			x_bearing = unit(lo.x),
			y_bearing = unit(hi.y),
			width = unit(hi.x - lo.x),
			height = unit(hi.y - lo.y),
		},
		),
	)
}

@(test)
port__model__metrics__glyph__tests__glyf_bearing_uses_hmtx_tail_then_falls_back_to_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, TAIL)
	if !data_ok {
		return
	}
	defer delete(data)
	direct, direct_ok := font_ref_of(t, data)
	if !direct_ok {
		return
	}
	loca, loca_err := table_provider_loca(&direct, nil)
	testing.expect_value(t, loca_err, nil)
	glyf, glyf_err := table_provider_glyf(&direct)
	testing.expect_value(t, glyf_err, nil)
	hmtx, hmtx_err := table_provider_hmtx(&direct)
	testing.expect_value(t, hmtx_err, nil)
	maxp, maxp_err := table_provider_maxp(&direct)
	testing.expect_value(t, maxp_err, nil)
	long_count := len(hmtx_h_metrics(&hmtx))
	gid: Glyph_Id
	found := false
	for raw in u32(long_count) ..< u32(maxp_num_glyphs(&maxp)) {
		candidate := font_types.Glyph_Id(raw)
		if stated, err := loca_get_glyf(&loca, candidate, &glyf); err == nil && stated != nil {
			gid, found = candidate, true
			break
		}
	}
	testing.expect(t, found)
	if !found {
		return
	}
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := font_glyph_metrics(&font)
	extents, has_ink := glyph_metrics_extents_exact(&metrics, gid).?
	testing.expect(t, has_ink)
	bearing, has_bearing := hmtx_side_bearing(&hmtx, gid)
	testing.expect(t, has_bearing)
	testing.expect_value(t, extents.x_bearing, unit(i32(bearing)))

	shortened, shortened_ok := callback_font(t, {
		data = data,
		at = long_count * 4,
		edit = proc(e: ^Table_Env, tag: font_types.Tag, bytes_: ^[dynamic]u8) {
			if tag == (font_types.Tag{'h', 'm', 't', 'x'}) {
				resize(bytes_, e.at)
			}
		},
	})
	if !shortened_ok {
		return
	}
	defer font_destroy(&shortened)
	shortened_metrics := font_glyph_metrics(&shortened)
	extents, has_ink = glyph_metrics_extents_exact(&shortened_metrics, gid).?
	testing.expect(t, has_ink)
	testing.expect_value(t, extents.x_bearing, font_types.F48_DOT16_ZERO)
	points := unscaled_points(t, &shortened, gid)
	testing.expect(t, len(points) > 0)
	x_min := max(i32)
	for point in points {
		x_min = min(x_min, point.x)
	}
	testing.expect_value(t, x_min, 0)
}

@(test)
port__model__metrics__glyph__tests__a_varied_box_holds_the_outline_it_describes :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The stated box is the one the glyph has at the default location, so
	// a location away from it is measured from the loaded points. Drawing
	// those points reaches the same box by another route, which is what
	// catches a phantom point counted as ink.
	data, data_ok := read_testdata(t, VAR)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -1.0)
	defer font_destroy(&instance)
	metrics := font_glyph_metrics(&instance)
	direct, direct_ok := font_ref_of(t, data)
	if !direct_ok {
		return
	}
	default_tables, tables_err := outline_tables_make(&direct)
	testing.expect_value(t, tables_err, nil)
	tables := outline_tables_at(default_tables, font_normalized_coords(&instance), {})
	scale := outline_scale_f32_make(nil, tables.units_per_em)
	checked := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		loaded, err := load_outline(&tables.outline_context, gid, &scale, f32, f32)
		if err != .None {
			continue
		}
		pen := path_control_bounds_sink_make()
		_ = outline_ref_to_path(&loaded, .Scan_Backward, &pen.path_sink)
		expected: Extents_F48
		if b, is_drawn := pen.bounds.?; is_drawn {
			expected = extents_from_corners(
				exact(f64(b.x_min)),
				exact(f64(b.y_min)),
				exact(f64(b.x_max)),
				exact(f64(b.y_max)),
			)
		}
		expect_glyph(t, gid, glyph_metrics_extents_exact(&metrics, gid), Maybe(Extents_F48)(expected))
		checked += 1
	}
	testing.expect(t, checked > 0)
}

@(test)
port__model__metrics__glyph__tests__a_location_moves_the_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, VAR)
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -1.0)
	defer font_destroy(&instance)
	varied, plain := font_glyph_metrics(&instance), font_glyph_metrics(&font)
	moved := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		moved += int(glyph_metrics_extents_exact(&varied, gid) != glyph_metrics_extents_exact(&plain, gid))
	}
	testing.expect(t, moved > 0, "no glyph ink moved at the end of the axis")
}

// What a drawing's control box measures: zero extents if nothing was drawn.
drawn_extents :: proc(pen: ^Path_Control_Bounds_Sink) -> Maybe(Extents_F48) {
	b, ok := pen.bounds.?
	if !ok {
		return Extents_F48{}
	}
	return Extents_F48 {
		x_bearing = exact(f64(b.x_min)),
		y_bearing = exact(f64(b.y_max)),
		width = exact(f64(b.x_max - b.x_min)),
		height = exact(f64(b.y_max - b.y_min)),
	}
}

@(test)
port__model__metrics__glyph__tests__a_charstring_box_is_the_box_it_draws_within :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A charstring states no box, so the two have to agree by running it
	// the same way twice: once collecting bounds, once drawing.
	for rel in ([2]string{CFF, CFF2}) {
		data, data_ok := read_testdata(t, rel)
		if !data_ok {
			return
		}
		defer delete(data)
		font, ok := font_from(t, data)
		if !ok {
			return
		}
		defer font_destroy(&font)
		metrics := font_glyph_metrics(&font)
		direct, direct_ok := font_ref_of(t, data)
		if !direct_ok {
			return
		}
		cff := font_charstrings(&font, .Cff2)
		if cff == nil {
			cff = font_charstrings(&font, .Cff)
		}
		testing.expect(t, cff != nil, "no charstrings")
		if cff == nil {
			return
		}
		_, glyf_err := table_provider_glyf(&direct)
		testing.expect(t, glyf_err != nil, "glyf would answer first")
		checked := 0
		for gid in glyph_ids(font_num_glyphs(&font)) {
			index, has_index := cff_font_subfont_index(cff, gid)
			testing.expect(t, has_index)
			subfont, subfont_err := cff_font_subfont(cff, index, {})
			testing.expect(t, subfont_err == .None, "no subfont")
			pen := path_control_bounds_sink_make()
			_, draw_err := cff_font_draw(cff, &subfont, gid, {}, nil, &pen.path_sink)
			testing.expect_value(t, draw_err, Error.None)
			expect_glyph(t, gid, glyph_metrics_extents_exact(&metrics, gid), drawn_extents(&pen))
			checked += 1
		}
		testing.expect(t, checked > 0)
	}
}

@(test)
port__model__metrics__glyph__tests__a_type1_box_is_the_box_it_draws_within :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := font_glyph_metrics(&font)
	direct, direct_err := type1_font_make(data)
	testing.expect_value(t, direct_err, Error.None)
	defer type1_font_destroy(&direct)
	checked := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		pen := path_control_bounds_sink_make()
		_, draw_err := type1_font_draw(&direct, gid, nil, &pen.path_sink)
		testing.expect_value(t, draw_err, Error.None)
		expect_glyph(t, gid, glyph_metrics_extents_exact(&metrics, gid), drawn_extents(&pen))
		checked += 1
	}
	testing.expect(t, checked > 0)
}

// Asserts that a batch over every glyph of the font measures as one at a
// time.
expect_run_measures_as_one :: proc(t: ^testing.T, font: ^Font) {
	metrics := font_glyph_metrics(font)
	glyphs := glyph_ids(font_num_glyphs(font))
	batched := make([]Maybe(Extents_F48), len(glyphs), context.temp_allocator)
	extents_batch(&metrics, glyphs, batched)
	for gid, i in glyphs {
		expect_glyph(t, gid, glyph_metrics_extents_exact(&metrics, gid), batched[i])
	}
}

@(test)
port__model__metrics__glyph__tests__every_source_measures_a_run_as_it_measures_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Each source keeps something across a run: buffers, a subfont, a
	// table read once. None of it may change an answer.
	Case :: struct {
		data:  string,
		coord: f32,
	}
	for c in ([4]Case{{STATIC, 0.0}, {VAR, -1.0}, {CFF, 0.0}, {CFF2, 0.0}}) {
		font, ok := font_of(t, c.data)
		if !ok {
			return
		}
		defer font_destroy(&font)
		instance := font_clone(&font) if c.coord == 0.0 else at(&font, c.coord)
		defer font_destroy(&instance)
		expect_run_measures_as_one(t, &instance)
	}
}

// Converts a box in font units the same way the sources do.
extents_of :: proc(bounds: font_types.Bounding_Box(f32)) -> Extents_F48 {
	return exact_extents(glyph_extents_from_bounding_box(bounds))
}

@(test)
port__model__metrics__glyph__tests__bitmaps_answer_before_outlines_in_the_default_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, CBDT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	gid := font_types.Glyph_Id(2)
	bitmaps := font_bitmap_strikes(&font)
	from_strike :: proc(
		t: ^testing.T,
		bitmaps: ^Bitmap_Strikes,
		gid: Glyph_Id,
		ppem: Maybe(f32),
	) -> Maybe(Extents_F48) {
		bitmap, found := bitmap_strikes_select_bitmap(bitmaps, gid, ppem)
		testing.expect(t, found)
		return exact_extents(bitmap_glyph_extents(&bitmap))
	}
	// No size picks the largest strike, as HarfBuzz does for a font
	// with no size set.
	metrics := font_glyph_metrics(&font)
	testing.expect_value(t, glyph_metrics_extents_exact(&metrics, gid), from_strike(t, &bitmaps, gid, nil))
	// A size picks the smallest strike that covers it.
	at_16 := glyph_metrics_with_bitmap_ppem(metrics, 12.0)
	testing.expect_value(t, glyph_metrics_extents_exact(&at_16, gid), from_strike(t, &bitmaps, gid, 12.0))
	testing.expect(t, from_strike(t, &bitmaps, gid, nil) != from_strike(t, &bitmaps, gid, 12.0))
	// Leaving the bitmaps out of the order measures the outlines.
	outlines_only := glyph_metrics_with_extents_source_order(metrics, GLYPH_SOURCE_ORDER_OUTLINES)
	outlines := font_outline_glyphs(&font)
	expected: Maybe(Extents_F48)
	if glyph, has_outline := outline_glyphs_get(&outlines, gid); has_outline {
		extents, err := outline_glyph_extents(&glyph)
		testing.expect_value(t, err, Error.None)
		expected = exact_extents(extents)
	}
	testing.expect_value(t, glyph_metrics_extents_exact(&outlines_only, gid), expected)
	testing.expect(t, glyph_metrics_extents_exact(&outlines_only, gid) != glyph_metrics_extents_exact(&metrics, gid))
	// And a glyph the strike lacks falls through to the next source.
	past := font_types.Glyph_Id(font_num_glyphs(&font))
	testing.expect_value(t, glyph_metrics_extents_exact(&metrics, past), nil)
}

// Returns the `CBDT` test font with glyph 2 left out of its 16 ppem
// strike, so that only the larger strikes have it. Free it with `delete`.
cbdt_without_glyph_2_at_16 :: proc(t: ^testing.T) -> (data: []u8, ok: bool) {
	data = read_testdata(t, CBDT) or_return
	source := font_ref_of(t, data) or_return
	cblc_start := table_offset(t, &source, {'C', 'B', 'L', 'C'})
	cblc, cblc_err := table_provider_cblc(&source)
	testing.expect_value(t, cblc_err, nil)
	list, count := 0, 0
	for &size in cblc_bitmap_sizes(&cblc) {
		if size.ppem_x == 16 {
			list = cblc_start + int(bitmap_size_index_subtable_list_offset(&size))
			count = int(bitmap_size_number_of_index_subtables(&size))
			break
		}
	}
	testing.expect(t, count > 0)
	read :: proc(data: []u8, offset: int) -> u16 {
		return u16(data[offset]) << 8 | u16(data[offset + 1])
	}
	for index in 0 ..< count {
		record := list + index * 8
		first, last := read(data, record), read(data, record + 2)
		if first <= 2 && 2 <= last {
			// End the range before the glyph, or start it after.
			if first < 2 {
				put_u16(data[record + 2:], 1)
			} else {
				put_u16(data[record:], 3)
			}
		}
	}
	return data, true
}

// A glyph missing from the strike for the size is measured by the next
// source, as in HarfBuzz, though drawing still finds a larger strike.
@(test)
port__model__metrics__glyph__tests__a_bitmap_the_selected_strike_lacks_is_measured_by_the_next_source :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	data, data_ok := cbdt_without_glyph_2_at_16(t)
	defer delete(data)
	if !data_ok {
		return
	}
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	gid := font_types.Glyph_Id(2)
	strikes := font_bitmap_strikes(&font)
	selected, has_selected := bitmap_strikes_select(&strikes, 12.0)
	testing.expect(t, has_selected)
	testing.expect_value(t, bitmap_strike_ppem(&selected), 16)
	_, in_selected := bitmap_strike_get(&selected, gid)
	testing.expect(t, !in_selected)
	larger_bitmap, has_larger := bitmap_strikes_select_bitmap(&strikes, gid, 12.0)
	testing.expect(t, has_larger)
	testing.expect_value(t, bitmap_glyph_ppem(&larger_bitmap), 64)
	larger := Maybe(Extents_F48)(exact_extents(bitmap_glyph_extents(&larger_bitmap)))
	// The font has no outline for the glyph, so nothing measures it.
	outline: Maybe(Extents_F48)
	outlines := font_outline_glyphs(&font)
	if glyph, has_outline := outline_glyphs_get(&outlines, gid); has_outline {
		if extents, err := outline_glyph_extents(&glyph); err == .None {
			outline = exact_extents(extents)
		}
	}
	at_12 := glyph_metrics_with_bitmap_ppem(font_glyph_metrics(&font), 12.0)
	testing.expect_value(t, glyph_metrics_extents_exact(&at_12, gid), outline)
	testing.expect(t, glyph_metrics_extents_exact(&at_12, gid) != larger)
	// At 64 ppem the selected strike has it.
	at_64 := glyph_metrics_with_bitmap_ppem(font_glyph_metrics(&font), 64.0)
	testing.expect_value(t, glyph_metrics_extents_exact(&at_64, gid), larger)
}

// The glyph that `font` maps `ch` to.
map_char :: proc(t: ^testing.T, font: ^Font, ch: rune, loc := #caller_location) -> Glyph_Id {
	glyph, ok := charmap_map_unicode(font_charmap(font), u32(ch))
	testing.expectf(t, ok, "U+%04X is not mapped", u32(ch), loc = loc)
	return glyph
}

@(test)
port__model__metrics__glyph__tests__a_color_glyph_measures_by_its_clip_box_or_its_paint :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := font_glyph_metrics(&font)
	colors := font_color_glyphs(&font)
	// A glyph with a clip box is measured by it.
	clipped := map_char(t, &font, CLIPBOX[0])
	clipped_glyph, has_clipped := color_glyphs_get(colors, clipped)
	testing.expect(t, has_clipped)
	clip_box, has_clip_box := color_glyph_clip_box(&clipped_glyph)
	testing.expect(t, has_clip_box)
	testing.expect_value(t, glyph_metrics_extents_exact(&metrics, clipped), Maybe(Extents_F48)(extents_of(clip_box)))
	// One without is measured by what it paints, which here is a set of
	// layered outlines and so the union of their boxes.
	painted := map_char(t, &font, COLORED_CIRCLES_V0[0])
	glyph, has_glyph := color_glyphs_get(colors, painted)
	testing.expect(t, has_glyph)
	testing.expect(t, testkit.maybe(color_glyph_clip_box(&glyph)) == nil)
	painted_extents, painted_err := color_glyph_extents(&glyph)
	testing.expect_value(t, painted_err, Error.None)
	testing.expect_value(
		t,
		glyph_metrics_extents_exact(&metrics, painted),
		Maybe(Extents_F48)(exact_extents(painted_extents)),
	)
	// The base glyph of a color glyph is usually empty, so taking color
	// out of the order measures something else.
	outlines_only := glyph_metrics_with_extents_source_order(metrics, GLYPH_SOURCE_ORDER_OUTLINES)
	testing.expect(
		t,
		glyph_metrics_extents_exact(&outlines_only, clipped) != glyph_metrics_extents_exact(&metrics, clipped),
	)
	// A glyph the table does not paint is measured by its outline.
	plain := font_types.Glyph_Id(1)
	_, has_plain := color_glyphs_get(colors, plain)
	testing.expect(t, !has_plain)
	testing.expect_value(
		t,
		glyph_metrics_extents_exact(&metrics, plain),
		glyph_metrics_extents_exact(&outlines_only, plain),
	)
}

// HarfBuzz measures a version 0 table's layered glyphs too.
// A color-only order still clips with outlines, so a painted glyph
// measures as it does on its own.
@(test)
port__model__metrics__glyph__tests__a_color_only_order_keeps_the_clips :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_with_extents_source_order(font_glyph_metrics(&font), GLYPH_SOURCE_ORDER_COLOR)
	measured := 0
	for gid in glyph_ids(font_num_glyphs(&font)) {
		color := color_glyphs_get(font_color_glyphs(&font), gid) or_continue
		direct, err := color_glyph_extents(&color)
		if err != .None {
			continue
		}
		if testkit.maybe(color_glyph_clip_box(&color)) != nil || direct.width == 0.0 || direct.height == 0.0 {
			continue
		}
		expect_glyph(t, gid, glyph_metrics_extents(&metrics, gid), Maybe(Extents_F32)(direct))
		measured += 1
	}
	testing.expect(t, measured > 0)
}

@(test)
port__model__metrics__glyph__tests__a_version_0_color_glyph_measures_by_its_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, COLRV0V1)
	if !data_ok {
		return
	}
	defer delete(data)
	source, source_ok := font_ref_of(t, data)
	if !source_ok {
		return
	}
	colr := table_offset(t, &source, {'C', 'O', 'L', 'R'})
	// A version 0 reader stops before the version 1 fields, so this is a
	// valid version 0 table holding the same layer records.
	put_u16(data[colr:], 0)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	colors := font_color_glyphs(&font)
	testing.expect_value(t, testkit.maybe(color_glyphs_version(colors)), Maybe(Color_Version)(.V0))
	metrics := font_glyph_metrics(&font)
	outlines_only := glyph_metrics_with_extents_source_order(metrics, GLYPH_SOURCE_ORDER_OUTLINES)
	glyph := map_char(t, &font, COLORED_CIRCLES_V0[0])
	color, has_color := color_glyphs_get(colors, glyph)
	testing.expect(t, has_color)
	extents, err := color_glyph_extents(&color)
	testing.expect_value(t, err, Error.None)
	layers := Maybe(Extents_F48)(exact_extents(extents))
	testing.expect_value(t, glyph_metrics_extents_exact(&metrics, glyph), layers)
	testing.expect(t, glyph_metrics_extents_exact(&outlines_only, glyph) != layers)
	// A glyph without layers is measured by its outline.
	plain := font_types.Glyph_Id(1)
	_, has_plain := color_glyphs_get(colors, plain)
	testing.expect(t, !has_plain)
	testing.expect_value(
		t,
		glyph_metrics_extents_exact(&metrics, plain),
		glyph_metrics_extents_exact(&outlines_only, plain),
	)
}

@(test)
port__model__metrics__glyph__tests__a_color_glyph_at_a_location_moves_its_clip_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer font_destroy(&font)
	gid := map_char(t, &font, CLIPBOX[0])
	variations := [1]Variation{{tag = {'C', 'L', 'X', 'I'}, value = 200.0}}
	moved := instance_builder_build(instance_builder_variations(font_instance_builder(&font), variations[:]))
	defer font_destroy(&moved)
	default_metrics, moved_metrics := font_glyph_metrics(&font), font_glyph_metrics(&moved)
	at_default, has_default := glyph_metrics_extents_exact(&default_metrics, gid).?
	at_moved, has_moved := glyph_metrics_extents_exact(&moved_metrics, gid).?
	testing.expect(t, has_default && has_moved)
	testing.expect(t, at_default.x_bearing != at_moved.x_bearing)
	// The clip box moves by a fraction of a unit, and the extents by the
	// whole units HarfBuzz rounds each delta to.
	color, has_color := color_glyphs_get(font_color_glyphs(&moved), gid)
	testing.expect(t, has_color)
	clip_box, has_clip_box := color_glyph_clip_box(&color)
	testing.expect(t, has_clip_box)
	testing.expect(t, clip_box.x_min != math.round(clip_box.x_min))
	rounded := font_types.Bounding_Box(f32) {
		x_min = math.round(clip_box.x_min),
		y_min = math.round(clip_box.y_min),
		x_max = math.round(clip_box.x_max),
		y_max = math.round(clip_box.y_max),
	}
	testing.expect_value(t, at_moved, extents_of(rounded))
}

@(test)
port__model__metrics__glyph__tests__a_varc_composite_measures_by_what_it_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, CJK_6868)
	if !ok {
		return
	}
	defer font_destroy(&font)
	outlines := font_outline_glyphs(&font)
	testing.expect(t, outline_glyphs_has_varc(&outlines), "the fixture has VARC")
	metrics := font_glyph_metrics(&font)
	base_only := glyph_metrics_with_extents_source_order(metrics, GLYPH_SOURCE_ORDER_BASE_OUTLINES)
	composites := 0
	composite: Glyph_Id
	for gid in glyph_ids(font_num_glyphs(&font)) {
		glyph, found := outline_glyphs_get(&outlines, gid)
		testing.expect(t, found)
		extents, err := outline_glyph_extents(&glyph)
		testing.expect_value(t, err, Error.None)
		expected := exact_extents(extents)
		if outline_glyphs_varc_covers(&outlines, gid) {
			_, is_varc := glyph.(Outline_Varc_Glyph)
			testing.expect(t, is_varc)
			expect_glyph(t, gid, glyph_metrics_extents_exact(&metrics, gid), Maybe(Extents_F48)(expected))
			if composites == 0 {
				composite = gid
			}
			composites += 1
		} else {
			// The base measures it either way.
			expect_glyph(
				t,
				gid,
				glyph_metrics_extents_exact(&metrics, gid),
				glyph_metrics_extents_exact(&base_only, gid),
			)
		}
	}
	testing.expect(t, composites > 0)
	// Without VARC in the order, a composite is measured by the empty
	// base glyph beneath it.
	testing.expect(
		t,
		glyph_metrics_extents_exact(&base_only, composite) != glyph_metrics_extents_exact(&metrics, composite),
	)
}

@(test)
port__model__metrics__glyph__tests__mixed_sources_measure_a_run_as_they_measure_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	for data in ([3]string{CBDT, COLRV0V1_VARIABLE, CJK_6868}) {
		font, ok := font_of(t, data)
		if !ok {
			return
		}
		defer font_destroy(&font)
		expect_run_measures_as_one(t, &font)
	}
}

// Measures `glyph` by trying every source the order finds, as the
// general path does.
extents_through_every_source :: proc(metrics: ^Glyph_Metrics, glyph: Glyph_Id) -> Maybe(Extents_F48) {
	sources := extents_sources_make(metrics)
	it := extents_sources_iter(&sources)
	for source in extents_sources_iter_next(&it) {
		if extents := glyph_metrics_extents_from_source(metrics, source, glyph); extents != nil {
			return extents
		}
	}
	return nil
}

// Skipping the list of sources when only a base outline can answer gives
// the same extents as trying every source.
@(test)
port__model__metrics__glyph__tests__the_base_outline_shortcut_matches_every_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := make([dynamic]Font, 0, 8)
	defer {
		support.destroy_list(&fonts, font_destroy)
	}
	for rel in ([6]string{STATIC, NOTO_SERIF_DISPLAY_TRIMMED, CBDT, COLRV0V1_VARIABLE, CJK_6868, NOTO_SERIF_REGULAR_SUBSET_PFA}) {
		font, ok := font_of(t, rel)
		if !ok {
			return
		}
		append(&fonts, font)
	}
	cantarell, cantarell_ok := font_of(t, CANTARELL_VF_TRIMMED)
	if !cantarell_ok {
		return
	}
	variations := [1]Variation{{tag = {'w', 'g', 'h', 't'}, value = 650.0}}
	append(
		&fonts,
		instance_builder_build(instance_builder_variations(font_instance_builder(&cantarell), variations[:])),
	)
	append(&fonts, cantarell)
	orders := [7]Glyph_Source_Order {
		GLYPH_SOURCE_ORDER_DEFAULT,
		GLYPH_SOURCE_ORDER_OUTLINES,
		GLYPH_SOURCE_ORDER_BASE_OUTLINES,
		GLYPH_SOURCE_ORDER_BITMAPS,
		GLYPH_SOURCE_ORDER_COLOR,
		glyph_source_order_make({.Cff, .Glyf, .Colr}),
		GLYPH_SOURCE_ORDER_EMPTY,
	}
	for &font, index in fonts {
		for order in orders {
			metrics := glyph_metrics_with_extents_source_order(font_glyph_metrics(&font), order)
			for glyph in glyph_ids(font_num_glyphs(&font) + 1) {
				actual := glyph_metrics_extents_exact(&metrics, glyph)
				expected := extents_through_every_source(&metrics, glyph)
				testing.expectf(
					t,
					actual == expected,
					"font %d order %x glyph %d: got %v, expected %v",
					index,
					u64(order),
					u32(glyph),
					actual,
					expected,
				)
			}
		}
	}
}

// An order without bitmap, color or composite sources probes none of
// those tables.
@(test)
port__model__metrics__glyph__tests__an_outline_order_probes_no_other_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, CBDT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	glyph := font_types.Glyph_Id(1)
	base := glyph_metrics_with_extents_source_order(font_glyph_metrics(&font), GLYPH_SOURCE_ORDER_BASE_OUTLINES)
	_ = glyph_metrics_extents_exact(&base, glyph)
	testing.expect_value(t, font_probed_glyph_sources(&font), 0)
	// The default order asks for the bitmaps, and the answer is kept.
	metrics := font_glyph_metrics(&font)
	_ = glyph_metrics_extents_exact(&metrics, glyph)
	testing.expect(t, font_probed_glyph_sources(&font) != 0)
	testing.expect(t, font_has_layered_source(&font, .Cbdt))
	testing.expect(t, !font_has_layered_source(&font, .Colr))
}

@(test)
port__model__metrics__glyph__tests__an_empty_order_measures_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, STATIC)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := glyph_metrics_with_extents_source_order(font_glyph_metrics(&font), GLYPH_SOURCE_ORDER_EMPTY)
	testing.expect_value(t, glyph_metrics_extents_exact(&metrics, font_types.Glyph_Id(1)), nil)
	testing.expect_value(t, metrics.order, GLYPH_SOURCE_ORDER_EMPTY)
}

@(test)
port__model__metrics__glyph__tests__a_font_stating_no_outlines_measures_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, NAMES_ONLY)
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := font_glyph_metrics(&font)
	for gid in glyph_ids(8) {
		testing.expect_value(t, glyph_metrics_extents_exact(&metrics, gid), nil)
	}
}

@(test)
port__model__metrics__glyph__tests__a_glyph_past_the_font_has_no_extents :: proc(t: ^testing.T) {
	testkit.begin(t)
	for data in ([5]string{STATIC, VAR, CFF, CFF2, NOTO_SERIF_REGULAR_SUBSET_PFA}) {
		font, ok := font_of(t, data)
		if !ok {
			return
		}
		defer font_destroy(&font)
		past := font_types.Glyph_Id(font_num_glyphs(&font))
		metrics := font_glyph_metrics(&font)
		testing.expect_value(t, glyph_metrics_extents_exact(&metrics, past), nil)
		if data == VAR {
			instance := at(&font, -1.0)
			defer font_destroy(&instance)
			varied := font_glyph_metrics(&instance)
			testing.expect_value(t, glyph_metrics_extents_exact(&varied, past), nil)
		}
	}
}

@(test)
port__model__metrics__glyph__tests__a_reversed_box_still_measures_a_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A size is never negative, whichever way round a font states its
	// corners.
	testing.expect_value(
		t,
		extents_from_corners(unit(70), unit(50), unit(10), unit(-30)),
		Extents_F48{x_bearing = unit(10), y_bearing = unit(50), width = unit(60), height = unit(80)},
	)
}

@(test)
port__model__metrics__glyph__tests__an_instance_varies_what_the_font_does_not :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, VAR)
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -1.0)
	defer font_destroy(&instance)
	varied, plain := font_glyph_metrics(&instance), font_glyph_metrics(&font)
	moved := false
	for gid in glyph_ids(font_num_glyphs(&font)) {
		moved |= glyph_metrics_h_advance_exact(&varied, gid) != glyph_metrics_h_advance_exact(&plain, gid)
	}
	testing.expect(t, moved, "no glyph moved at the far end of the axis")
}

@(test)
port__model__metrics__glyph__tests__an_advance_keeps_the_fraction_a_location_adds :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The stated width is whole and the delta is not, so a varied advance
	// should carry a fraction that rounding would have thrown away. If
	// nothing here is fractional the exactness is untested.
	font, ok := font_of(t, VAR)
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -0.4)
	defer font_destroy(&instance)
	metrics := font_glyph_metrics(&instance)
	fractional := false
	for gid in glyph_ids(font_num_glyphs(&font)) {
		fractional |= i64(glyph_metrics_h_advance_exact(&metrics, gid)) & 0xffff != 0
	}
	testing.expect(t, fractional, "no advance carried a fraction")
}

@(test)
port__model__metrics__glyph__tests__negative_varied_advances_are_clamped_before_scaling :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, NEGATIVE_VAR_ADVANCES)
	if !data_ok {
		return
	}
	defer delete(data)
	Case :: struct {
		coord:   f32,
		widths:  [3]f64,
		heights: [3]f64,
	}
	// A crosses zero; B remains positive, with fractional advances
	// at intermediate locations. The two metric sources agree. The third
	// glyph is past the font.
	cases := [3]Case {
		{0.0, {500.0, 500.0, 0.0}, {1000.0, 1000.0, 0.0}},
		{0.5, {199.5, 550.5, 0.0}, {399.5, 1100.5, 0.0}},
		{1.0, {0.0, 601.0, 0.0}, {0.0, 1201.0, 0.0}},
	}
	hidden := [2]font_types.Tag{{'H', 'V', 'A', 'R'}, {'V', 'V', 'A', 'R'}}
	for hide in ([2][]font_types.Tag{hidden[:0], hidden[:]}) {
		asked: Asked
		defer asked_destroy(&asked)
		font, ok := callback_font(t, {data = data, asked = &asked, hide = hide})
		if !ok {
			return
		}
		defer font_destroy(&font)
		for c in cases {
			instance := at(&font, c.coord)
			defer font_destroy(&instance)
			metrics := font_glyph_metrics(&instance)
			gids := [3]Glyph_Id{font_types.Glyph_Id(1), font_types.Glyph_Id(2), font_types.Glyph_Id(3)}
			h, v: [3]F48
			h_batch(&metrics, gids[:], h[:])
			v_batch(&metrics, gids[:], v[:])
			for gid, i in gids {
				testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, gid), exact(c.widths[i]))
				testing.expect_value(t, glyph_metrics_v_advance_exact(&metrics, gid), exact(c.heights[i]))
				testing.expect_value(t, h[i], glyph_metrics_h_advance_exact(&metrics, gid))
				testing.expect_value(t, v[i], glyph_metrics_v_advance_exact(&metrics, gid))
				testing.expect_value(t, glyph_metrics_h_advance(&metrics, gid), f32(c.widths[i]))
				testing.expect_value(t, glyph_metrics_v_advance(&metrics, gid), f32(c.heights[i]))
			}
			for factor in ([5]f32{-2.0, -1.0, 0.0, 1.0, 2.0}) {
				scaled := glyph_metrics_scaled(
					metrics,
					metrics_scale_f32_make(factor * 1000.0, -factor * 1000.0, 1000),
					&metrics_scale_f32_type,
				)
				scaled_h, scaled_v: [3]f32
				scaled_h_batch(&scaled, gids[:], scaled_h[:])
				scaled_v_batch(&scaled, gids[:], scaled_v[:])
				for gid, i in gids {
					testing.expect_value(t, scaled_glyph_metrics_h_advance(&scaled, gid), f32(c.widths[i]) * factor)
					testing.expect_value(t, scaled_glyph_metrics_v_advance(&scaled, gid), f32(c.heights[i]) * -factor)
					testing.expect_value(t, scaled_h[i], scaled_glyph_metrics_h_advance(&scaled, gid))
					testing.expect_value(t, scaled_v[i], scaled_glyph_metrics_v_advance(&scaled, gid))
				}
			}
		}
		if len(hide) > 0 {
			testing.expect(t, asked_for(&asked, "gvar"))
		}
	}
}

@(test)
port__model__metrics__glyph__tests__a_batch_agrees_with_one_at_a_time_at_a_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, VAR)
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -0.6)
	defer font_destroy(&instance)
	metrics := font_glyph_metrics(&instance)
	gids := glyph_ids(16)
	batch: [16]F48
	h_batch(&metrics, gids, batch[:])
	for gid, i in gids {
		testing.expect_value(t, glyph_metrics_h_advance_exact(&metrics, gid), batch[i])
	}
}

@(test)
port__model__metrics__glyph__tests__gvar_answers_the_same_as_hvar :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The two rungs of the ladder describe the same font, so a font that
	// has both must measure the same either way. Withholding `HVAR`
	// forces the second rung, which exercises the real fallback rather
	// than a reimplementation of it.
	data, data_ok := read_testdata(t, VAR)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_from(t, data)
	if !ok {
		return
	}
	defer font_destroy(&font)
	asked: Asked
	defer asked_destroy(&asked)
	hide := [1]font_types.Tag{{'H', 'V', 'A', 'R'}}
	no_hvar, no_hvar_ok := callback_font(t, {data = data, asked = &asked, hide = hide[:]})
	if !no_hvar_ok {
		return
	}
	defer font_destroy(&no_hvar)
	for coord in ([5]f32{-1.0, -0.8, -0.25, 0.75, 1.0}) {
		a, b := at(&font, coord), at(&no_hvar, coord)
		defer font_destroy(&a)
		defer font_destroy(&b)
		with, without := font_glyph_metrics(&a), font_glyph_metrics(&b)
		for gid in glyph_ids(font_num_glyphs(&font)) {
			testing.expectf(
				t,
				glyph_metrics_h_advance_exact(&with, gid) == glyph_metrics_h_advance_exact(&without, gid),
				"glyph %d disagrees at %v",
				u32(gid),
				coord,
			)
		}
	}
	// And it really did take the other path.
	testing.expect(t, asked_for(&asked, "gvar"))
}

@(test)
port__model__metrics__glyph__tests__a_default_location_reads_no_variation_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The point of the whole arrangement: `gvar` is typically about half
	// a variable font, and on a platform that hands tables over one at a
	// time, asking for it means copying it. Static text must not.
	data, data_ok := read_testdata(t, VAR)
	if !data_ok {
		return
	}
	defer delete(data)
	asked: Asked
	defer asked_destroy(&asked)
	font, ok := callback_font(t, {data = data, asked = &asked})
	if !ok {
		return
	}
	defer font_destroy(&font)
	metrics := font_glyph_metrics(&font)
	for gid in glyph_ids(8) {
		_ = glyph_metrics_h_advance_exact(&metrics, gid)
	}
	testing.expect(t, !asked_for(&asked, "gvar"))
	testing.expect(t, !asked_for(&asked, "HVAR"))
	testing.expect(t, asked_for(&asked, "hmtx"), "but it should read hmtx")
}

@(test)
port__model__metrics__glyph__tests__an_instance_at_the_default_location_reads_no_variation_table :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAR)
	if !data_ok {
		return
	}
	defer delete(data)
	asked: Asked
	defer asked_destroy(&asked)
	font, ok := callback_font(t, {data = data, asked = &asked})
	if !ok {
		return
	}
	defer font_destroy(&font)
	// All-zero coordinates are the default location, and an instance
	// collapses them to none.
	instance := at(&font, 0.0)
	defer font_destroy(&instance)
	testing.expect(t, len(font_normalized_coords(&instance)) == 0)
	metrics := font_glyph_metrics(&instance)
	_ = glyph_metrics_h_advance_exact(&metrics, font_types.Glyph_Id(1))
	testing.expect(t, !asked_for(&asked, "gvar"))
	testing.expect(t, !asked_for(&asked, "HVAR"))
}

@(test)
port__model__metrics__glyph__tests__hvar_answering_keeps_gvar_and_the_outlines_unread :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAR)
	if !data_ok {
		return
	}
	defer delete(data)
	asked: Asked
	defer asked_destroy(&asked)
	font, ok := callback_font(t, {data = data, asked = &asked})
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -0.75)
	defer font_destroy(&instance)
	metrics := font_glyph_metrics(&instance)
	_ = glyph_metrics_h_advance_exact(&metrics, font_types.Glyph_Id(1))
	testing.expect(t, asked_for(&asked, "HVAR"))
	for cold in ([3]string{"gvar", "glyf", "loca"}) {
		testing.expectf(t, !asked_for(&asked, cold), "HVAR answered, so %s should never have been copied", cold)
	}
}

@(test)
port__model__metrics__glyph__tests__taking_the_metrics_reads_hmtx_but_nothing_that_varies :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Every measurement needs `hmtx`, so it is read up front. What a
	// location changes is not: that waits until something asks.
	data, data_ok := read_testdata(t, VAR)
	if !data_ok {
		return
	}
	defer delete(data)
	asked: Asked
	defer asked_destroy(&asked)
	font, ok := callback_font(t, {data = data, asked = &asked})
	if !ok {
		return
	}
	defer font_destroy(&font)
	instance := at(&font, -0.75)
	defer font_destroy(&instance)
	metrics := font_glyph_metrics(&instance)
	testing.expect(t, asked_for(&asked, "hmtx"))
	for cold in ([4]string{"HVAR", "gvar", "glyf", "loca"}) {
		testing.expectf(t, !asked_for(&asked, cold), "read %s", cold)
	}
	// And measuring one glyph then reads only what answers.
	_ = glyph_metrics_h_advance_exact(&metrics, font_types.Glyph_Id(1))
	testing.expect(t, asked_for(&asked, "HVAR"))
	testing.expect(t, !asked_for(&asked, "gvar"))
}

// ---------------------------------------------------------------------------
// The golden tests (testdata/model-metrics-01/README.md)
// ---------------------------------------------------------------------------

// Fonts under testdata/, dumped after the corpus.
@(rodata)
other_fonts := [?]string {
	"metrics-tables-01/synth-metrics-a.ttf",
	"metrics-tables-01/synth-metrics-b.ttf",
	"glyf-outline-01/standin-outlines-extended-metrics.ttf",
	"axis-tables-01/synth-axes-a.ttf",
	"axis-tables-01/standin-cff2-vvar.ttf",
	"bitmap-01/fonts/synth-bitmaps.ttf",
	"cff-01/noto-serif-display-trimmed.ttf",
	"cff-02/NotoSansJP-Regular.subset.otf",
	"cff-02/NotoSansJP-VF.subset.otf",
	"cff-02/cantarell_vf_trimmed.ttf",
	"cff-02/material_icons_subset.ttf",
	"cff-02/material_icons_subset_matrix.ttf",
	"type1-01/notoserif-regular.subset.pfa",
	"type1-01/notoserif-regular.subset.pfb",
	"type1-01/fonts/mm-two-axes.pfa",
	"type1-01/fonts/synth-matrix-braces.pfa",
	"model-font-01/fonts/tinos_subset.ttf",
	"model-font-01/fonts/vazirmatn_var_trimmed.ttf",
	"model-font-02/fonts/Amstelvar-avar2.A.ttf",
	"model-font-02/fonts/mplus1code_vertical_subset.ttf",
	"model-font-02/fonts/names_only.ttf",
	"model-charmap-01/fonts/vorg.ttf",
	"model-bitmap-01/fonts/cbdt.ttf",
	"model-bitmap-01/fonts/embedded_bitmaps.ttf",
	"model-bitmap-01/fonts/noto_handwriting-sbix.ttf",
	"model-color-01/fonts/test_glyphs-glyf_colr_1.ttf",
	"model-color-01/fonts/test_glyphs-glyf_colr_1_variable.ttf",
	"model-varc-01/fonts/material_symbols_subset.ttf",
	"model-varc-01/fonts/varc-6868.ttf",
	"model-varc-01/fonts/varc-ac01-conditional.ttf",
	"model-metrics-01/fonts/negative_var_advances.ttf",
	"model-metrics-01/fonts/synth-varied-metrics.ttf",
	"model-metrics-01/fonts/synth-varied-ink.ttf",
	"model-metrics-01/fonts/synth-negative-width.pfa",
	"model-outline-01/fonts/synth-cid-twelve-fds.otf",
	"model-outline-01/fonts/synth-cid-twelve-fds.cff",
	"model-outline-01/fonts/synth-cff-and-cff2.otf",
}

// The oracle's `Text`: fixed-point values as the decimal of their bits,
// `f32` as the hex of theirs.
write_value :: proc(b: ^strings.Builder, value: $T) {
	when T == f32 {
		if math.is_nan(value) {
			strings.write_string(b, "NaN")
		} else {
			golden_f32(b, value)
		}
	} else {
		strings.write_i64(b, i64(value))
	}
}

// The values joined by commas, in temporary memory.
values :: proc(all: []$T) -> string {
	b := strings.builder_make(context.temp_allocator)
	for value, i in all {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		write_value(&b, value)
	}
	return strings.to_string(b)
}

one :: proc(value: Maybe($T)) -> string {
	v, ok := value.?
	return values([]T{v}) if ok else "-"
}

rect_text :: proc(b: font_types.Bounding_Box($T)) -> string {
	return values([]T{b.x_min, b.y_min, b.x_max, b.y_max})
}

line_box_text :: proc(line: Maybe(Line_Box($T))) -> string {
	l, ok := line.?
	return values([]T{l.ascender, l.descender, l.line_gap}) if ok else "-"
}

ends_text :: proc(line: Maybe(Line_Extents($T))) -> string {
	l, ok := line.?
	return values([]T{l.ascender, l.descender}) if ok else "-"
}

extents_text :: proc(extents: Maybe(Glyph_Extents($T))) -> string {
	e, ok := extents.?
	return values([]T{e.x_bearing, e.y_bearing, e.width, e.height}) if ok else "-"
}

script_text :: proc(m: Script_Metrics($T), ok: bool) -> string {
	return values([]T{m.x_size, m.y_size, m.x_offset, m.y_offset}) if ok else "-"
}

decoration_text :: proc(m: Decoration($T), ok: bool) -> string {
	return values([]T{m.position, m.thickness}) if ok else "-"
}

fixed_pitch_text :: proc(is_fixed_pitch: Maybe(bool)) -> string {
	fixed, ok := is_fixed_pitch.?
	if !ok {
		return "-"
	}
	return "true" if fixed else "false"
}

// The most glyphs a run measures from the front of a font.
MAX_GLYPHS :: u32(500)

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	faces: u32
	if format, ok := format_make(data); ok {
		faces = min(format_num_fonts(format), 16)
	}
	golden_line(d, "file len=%d faces=%d", len(data), faces)
	Location :: struct {
		label:     string,
		even, odd: f32,
	}
	locations := [4]Location{{"-1", -1.0, -1.0}, {"0.3", 0.3, 0.3}, {"1", 1.0, 1.0}, {"0.5/-0.5", 0.5, -0.5}}
	for index in 0 ..< faces {
		font, ok := font_make(source_from_blob(blob_from_dynamic(slice.clone_to_dynamic(data))), index)
		if !ok {
			golden_line(d, "face %d none", index)
			continue
		}
		defer font_destroy(&font)
		axes := axes_len(font_axes(&font))
		golden_line(d, "face %d axes=%d", index, axes)
		dump_font(d, "default", &font)
		if axes == 0 {
			continue
		}
		for location in locations {
			coords := make([]Normalized_Coord, axes, context.temp_allocator)
			for &coord, i in coords {
				coord = font_types.f2_dot14_from_f32(location.even if i % 2 == 0 else location.odd)
			}
			instance := instance_builder_build(
				instance_builder_normalized_coords(font_instance_builder(&font), coords),
			)
			defer font_destroy(&instance)
			dump_font(d, location.label, &instance)
		}
	}
}

dump_font :: proc(d: ^Golden_Dump, location: string, font: ^Font) {
	golden_line(d, "at %s", location)
	m := font_metrics(font)
	golden_line(
		d,
		" metrics upem=%d raw=%d glyphs=%d bounds=%s hhea=%s vhea=%s typo=%s win=%s h_line=%s",
		m.units_per_em,
		m.raw_units_per_em,
		m.num_glyphs,
		rect_text(m.bounds),
		line_box_text(m.hhea_line),
		line_box_text(m.vhea_line),
		line_box_text(m.typo_line),
		ends_text(m.win_line),
		line_box_text(testkit.maybe(metrics_h_line(m))),
	)
	golden_line(
		d,
		"  max_h=%s max_v=%s x_height=%s cap_height=%s average=%s use_typo=%v",
		one(m.max_h_advance),
		one(m.max_v_advance),
		one(m.x_height),
		one(m.cap_height),
		one(m.average_char_width),
		m.use_typo_metrics,
	)
	s := font_style_metrics(font)
	golden_line(
		d,
		" style upem=%d sub=%s super=%s underline=%s strike=%s angle=%s fixed=%s",
		s.units_per_em,
		script_text(s.subscript.? or_else {}, s.subscript != nil),
		script_text(s.superscript.? or_else {}, s.superscript != nil),
		decoration_text(s.underline.? or_else {}, s.underline != nil),
		decoration_text(s.strike_through.? or_else {}, s.strike_through != nil),
		one(s.italic_angle),
		fixed_pitch_text(s.is_fixed_pitch),
	)
	upem := m.units_per_em
	dump_scaled(d, "f32 16", font, metrics_scale_f32_from_ppem(16.0, upem), &metrics_scale_f32_type)
	dump_scaled(d, "f32 20,-11", font, metrics_scale_f32_make(20.0, -11.0, upem), &metrics_scale_f32_type)
	dump_scaled(d, "26.6 13.3", font, metrics_scale26_dot6_from_ppem(13.3, upem), &metrics_scale26_dot6_type)
	dump_scaled(d, "26.6 31,7", font, metrics_scale26_dot6_make(31.0, 7.0, upem), &metrics_scale26_dot6_type)

	glyphs := golden_run(font_num_glyphs(font))
	metrics := font_glyph_metrics(font)
	texts := make([]string, len(glyphs), context.temp_allocator)
	{
		h := make([]F48, len(glyphs), context.temp_allocator)
		v := make([]F48, len(glyphs), context.temp_allocator)
		o := make([]F48, len(glyphs), context.temp_allocator)
		e := make([]Maybe(Extents_F48), len(glyphs), context.temp_allocator)
		h_batch(&metrics, glyphs, h)
		v_batch(&metrics, glyphs, v)
		origin_batch(&metrics, glyphs, o)
		extents_batch(&metrics, glyphs, e)
		for &text, i in texts {
			text = fmt.tprintf("h=%d v=%d o=%d e=%s", i64(h[i]), i64(v[i]), i64(o[i]), extents_text(e[i]))
		}
	}
	dump_run(d, "exact", 16, glyphs, texts)
	for &text, i in texts {
		g := glyphs[i]
		text = fmt.tprintf(
			"h=%s v=%s o=%s e=%s",
			values([]f32{glyph_metrics_h_advance(&metrics, g)}),
			values([]f32{glyph_metrics_v_advance(&metrics, g)}),
			values([]f32{glyph_metrics_v_origin_y(&metrics, g)}),
			extents_text(glyph_metrics_extents(&metrics, g)),
		)
	}
	dump_run(d, "narrowed", 2, glyphs, texts)
	Order :: struct {
		label: string,
		order: Glyph_Source_Order,
	}
	orders := [8]Order {
		{"all", GLYPH_SOURCE_ORDER_ALL},
		{"outlines", GLYPH_SOURCE_ORDER_OUTLINES},
		{"base", GLYPH_SOURCE_ORDER_BASE_OUTLINES},
		{"bitmaps", GLYPH_SOURCE_ORDER_BITMAPS},
		{"color", GLYPH_SOURCE_ORDER_COLOR},
		{"cff,glyf,colr", glyph_source_order_make({.Cff, .Glyf, .Colr})},
		{"cff,colr,glyf", glyph_source_order_make({.Cff, .Colr, .Glyf})},
		{"empty", GLYPH_SOURCE_ORDER_EMPTY},
	}
	for o in orders {
		ordered := glyph_metrics_with_extents_source_order(metrics, o.order)
		e := make([]Maybe(Extents_F48), len(glyphs), context.temp_allocator)
		extents_batch(&ordered, glyphs, e)
		for &text, i in texts {
			text = fmt.tprintf("e=%s", extents_text(e[i]))
		}
		dump_run(d, o.label, 2, glyphs, texts)
	}
	free_all(context.temp_allocator)
}

// The glyphs a run measures: the first of the font, its last, and some past
// its end.
golden_run :: proc(num_glyphs: u32) -> []Glyph_Id {
	glyphs := make([dynamic]Glyph_Id, context.temp_allocator)
	for gid in 0 ..< min(num_glyphs, MAX_GLYPHS) {
		append(&glyphs, font_types.Glyph_Id(gid))
	}
	if num_glyphs > MAX_GLYPHS {
		append(&glyphs, font_types.Glyph_Id(num_glyphs - 1))
	}
	next := num_glyphs + 1 if num_glyphs < max(u32) else num_glyphs
	append(&glyphs, font_types.Glyph_Id(num_glyphs), font_types.Glyph_Id(next), font_types.Glyph_Id(max(u32)))
	return glyphs[:]
}

// Writes the first `full` glyphs' lines, the three glyphs' past the end, and
// the FNV-1a 64 of every line with its `\n`.
dump_run :: proc(d: ^Golden_Dump, label: string, full: int, glyphs: []Glyph_Id, texts: []string) {
	golden_line(d, " run %s", label)
	digest: u64 = 0xcbf2_9ce4_8422_2325
	for glyph, i in glyphs {
		line := fmt.tprintf("  %d %s", u32(glyph), texts[i])
		if i < full || i + 3 >= len(glyphs) {
			golden_line(d, "%s", line)
		}
		digest = hash.fnv64a(transmute([]u8)line, digest)
		digest = hash.fnv64a({'\n'}, digest)
	}
	golden_line(d, "  all n=%d fnv=%016x", len(glyphs), digest)
}

scaled_texts :: proc(metrics: ^Scaled_Glyph_Metrics($S, $V), glyphs: []Glyph_Id) -> []string {
	h := make([]V, len(glyphs), context.temp_allocator)
	v := make([]V, len(glyphs), context.temp_allocator)
	o := make([]V, len(glyphs), context.temp_allocator)
	e := make([]Maybe(Glyph_Extents(V)), len(glyphs), context.temp_allocator)
	scaled_h_batch(metrics, glyphs, h)
	scaled_v_batch(metrics, glyphs, v)
	scaled_origin_batch(metrics, glyphs, o)
	scaled_extents_batch(metrics, glyphs, e)
	texts := make([]string, len(glyphs), context.temp_allocator)
	for &text, i in texts {
		text = fmt.tprintf(
			"h=%s v=%s o=%s e=%s",
			values(h[i:][:1]),
			values(v[i:][:1]),
			values(o[i:][:1]),
			extents_text(e[i]),
		)
	}
	return texts
}

dump_scaled :: proc(d: ^Golden_Dump, label: string, font: ^Font, scale: $S, scale_type: ^Scale_Type(S, $V)) {
	scale := scale
	m := metrics_scaled(font_metrics(font), scale, scale_type)
	golden_line(
		d,
		" scaled %s ppem=%s upem=%d glyphs=%d bounds=%s hhea=%s vhea=%s typo=%s win=%s h_line=%s",
		label,
		one(scale_type.ppem(&scale)),
		m.metrics.units_per_em,
		m.metrics.num_glyphs,
		rect_text(scaled_metrics_bounds(&m)),
		line_box_text(testkit.maybe(scaled_metrics_hhea_line(&m))),
		line_box_text(testkit.maybe(scaled_metrics_vhea_line(&m))),
		line_box_text(testkit.maybe(scaled_metrics_typo_line(&m))),
		ends_text(testkit.maybe(scaled_metrics_win_line(&m))),
		line_box_text(testkit.maybe(scaled_metrics_h_line(&m))),
	)
	golden_line(
		d,
		"  max_h=%s max_v=%s x_height=%s cap_height=%s average=%s use_typo=%v",
		one(testkit.maybe(scaled_metrics_max_h_advance(&m))),
		one(testkit.maybe(scaled_metrics_max_v_advance(&m))),
		one(testkit.maybe(scaled_metrics_x_height(&m))),
		one(testkit.maybe(scaled_metrics_cap_height(&m))),
		one(testkit.maybe(scaled_metrics_average_char_width(&m))),
		m.metrics.use_typo_metrics,
	)
	s := style_metrics_scaled(font_style_metrics(font), scale, scale_type)
	golden_line(
		d,
		"  sub=%s super=%s underline=%s strike=%s angle=%s fixed=%s",
		script_text(scaled_style_metrics_subscript(&s)),
		script_text(scaled_style_metrics_superscript(&s)),
		decoration_text(scaled_style_metrics_underline(&s)),
		decoration_text(scaled_style_metrics_strike_through(&s)),
		one(s.metrics.italic_angle),
		fixed_pitch_text(s.metrics.is_fixed_pitch),
	)
	glyphs := golden_run(font_num_glyphs(font))
	metrics := glyph_metrics_scaled(font_glyph_metrics(font), scale, scale_type)
	dump_run(d, label, 4, glyphs, scaled_texts(&metrics, glyphs))
	// A supplied line and supplied ink, in place of the font's.
	line := Line_Extents(V) {
		ascender  = scale_type.scale_y(&scale, exact(700.25)),
		descender = scale_type.scale_y(&scale, exact(-300.5)),
	}
	ink := scale_type.scale_glyph_extents(
		&scale,
		{x_bearing = exact(10.5), y_bearing = exact(600.75), width = exact(400.25), height = exact(500.0)},
	)
	metrics = scaled_glyph_metrics_with_line_extents(metrics, line)
	dump_run(d, "line", 2, glyphs, scaled_texts(&metrics, glyphs))
	metrics = scaled_glyph_metrics_with_glyph_extents(
		scaled_glyph_metrics_with_extents_source_order(metrics, GLYPH_SOURCE_ORDER_OUTLINES),
		support.Closure(proc(env: rawptr, glyph: Glyph_Id) -> Maybe(Glyph_Extents(V))) {
			call = proc(env: rawptr, glyph: Glyph_Id) -> Maybe(Glyph_Extents(V)) {
				if u32(glyph) % 3 != 0 {
					return (^Glyph_Extents(V))(env)^
				}
				return nil
			},
			env = &ink,
		},
	)
	dump_run(d, "line and ink", 3, glyphs, scaled_texts(&metrics, glyphs))
}

check_dump :: proc(t: ^testing.T, name: string, data: []u8) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_file(&d, data)
	golden_expect(t, fmt.tprintf("model-metrics-01/%s.model-metrics.txt", name), strings.to_string(d.text))
	free_all(context.temp_allocator)
}

@(test)
port__model__metrics__fonts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		check_dump(t, entry.name, data)
		delete(data)
	}
	for rel in other_fonts {
		data := read_testdata(t, rel) or_continue
		check_dump(t, rel[strings.last_index_byte(rel, '/') + 1:], data)
		delete(data)
	}
	if data, ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/bare.cff", context.allocator); ok {
		check_dump(t, "bare.cff", data)
		delete(data)
	}
}

dump_scale :: proc(d: ^Golden_Dump, scale: $S, scale_type: ^Scale_Type(S, $V), all_samples: []F48) {
	scale := scale
	golden_line(d, " ppem=%s", one(scale_type.ppem(&scale)))
	x := make([]V, len(all_samples), context.temp_allocator)
	y := make([]V, len(all_samples), context.temp_allocator)
	for value, i in all_samples {
		x[i] = scale_type.scale_x(&scale, value)
		y[i] = scale_type.scale_y(&scale, value)
	}
	golden_line(d, " x=%s", values(x))
	golden_line(d, " y=%s", values(y))
	// The last four samples' sums would overflow.
	samples := all_samples[:len(all_samples) - 4]
	n := len(samples)
	for width, i in samples {
		e := Extents_F48 {
			x_bearing = samples[(i + 3) % n],
			y_bearing = samples[(i + 7) % n],
			width     = width,
			height    = samples[(i + 5) % n],
		}
		golden_line(d, " extents=%s", extents_text(Maybe(Glyph_Extents(V))(scale_type.scale_glyph_extents(&scale, e))))
		b := font_types.Bounding_Box(F48) {
			x_min = samples[(i + 1) % n],
			y_min = samples[(i + 2) % n],
			x_max = width,
			y_max = samples[(i + 9) % n],
		}
		golden_line(d, " rect=%s", rect_text(scale_type.scale_rect(&scale, b)))
	}
}

dump_arithmetic :: proc(d: ^Golden_Dump, scale_type: ^Scale_Type($S, $V), samples: []V) {
	for a in samples {
		golden_line(d, " half=%s", values([]V{scale_type.half(a)}))
		sums := make([]V, len(samples), context.temp_allocator)
		differences := make([]V, len(samples), context.temp_allocator)
		for b, i in samples {
			sums[i] = scale_type.add(a, b)
			differences[i] = scale_type.sub(a, b)
		}
		golden_line(d, " add=%s", values(sums))
		golden_line(d, " sub=%s", values(differences))
	}
}

@(test)
port__model__metrics__scales_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	samples := [20]F48 {
		0,
		1,
		-1,
		exact(0.5),
		exact(-0.5),
		exact(1.0),
		exact(-1.0),
		exact(10.5),
		exact(-10.5),
		exact(10.499),
		exact(-10.501),
		exact(1000.0),
		exact(-1000.25),
		exact(16384.0),
		exact(65535.75),
		font_types.F48_Dot16((100_000 << 16) + 0x7fff),
		unit(max(i32)),
		unit(min(i32)),
		font_types.F48_Dot16(max(i64) >> 2),
		font_types.F48_Dot16(min(i64) >> 2),
	}
	Case :: struct {
		x_ppem, y_ppem: f32,
		upem:           u16,
	}
	nan, inf := math.nan_f32(), math.inf_f32(1)
	cases := [12]Case {
		{16.0, 16.0, 1000},
		{16.0, 16.0, 2048},
		{12.0, 10.0, 1000},
		{10.0, 14.0, 1000},
		{1000.0, 1000.0, 1000},
		{13.37, -21.5, 1024},
		{0.0, math.copy_sign(f32(0.0), -1.0), 1000},
		{1.0, 1.0, 0},
		{0.01, 1.0e9, 65535},
		{nan, 9.0, 1000},
		{9.0, nan, 1000},
		{inf, -inf, 16},
	}
	for c in cases {
		sizes := fmt.tprintf("%s %s %d", values([]f32{c.x_ppem}), values([]f32{c.y_ppem}), c.upem)
		golden_line(&d, "f32 %s", sizes)
		dump_scale(&d, metrics_scale_f32_make(c.x_ppem, c.y_ppem, c.upem), &metrics_scale_f32_type, samples[:])
		golden_line(&d, "26.6 %s", sizes)
		dump_scale(&d, metrics_scale26_dot6_make(c.x_ppem, c.y_ppem, c.upem), &metrics_scale26_dot6_type, samples[:])
	}
	golden_line(&d, "f32 arithmetic")
	floats := [9]f32{0.0, math.copy_sign(f32(0.0), -1.0), 1.5, -3.0, 1.0e-45, max(f32), min(f32), inf, nan}
	dump_arithmetic(&d, &metrics_scale_f32_type, floats[:])
	golden_line(&d, "26.6 arithmetic")
	fixed := [10]F26{0, 1, -1, 3, -3, 64, -65, F26(max(i32)), F26(min(i32)), F26(min(i32) + 1)}
	dump_arithmetic(&d, &metrics_scale26_dot6_type, fixed[:])
	golden_line(&d, "extents of boxes")
	corners := [4]f32{0.0, -1.5, 20.25, nan}
	for x_min in corners {
		for y_min in corners {
			for x_max in corners {
				for y_max in corners {
					box := font_types.Bounding_Box(f32){x_min, y_min, x_max, y_max}
					golden_line(&d, " %s", extents_text(Maybe(Extents_F32)(glyph_extents_from_bounding_box(box))))
				}
			}
		}
	}
	golden_expect(t, "model-metrics-01/scales.txt", strings.to_string(d.text))
}

// Fonts whose mutants (`golden_expect_mutants`) are dumped.
@(rodata)
mutant_fonts := [?]string {
	"metrics-tables-01/synth-metrics-a.ttf",
	"model-metrics-01/fonts/negative_var_advances.ttf",
	"model-charmap-01/fonts/vorg.ttf",
	"model-font-02/fonts/mplus1code_vertical_subset.ttf",
	"axis-tables-01/standin-cff2-vvar.ttf",
	"cff-02/cantarell_vf_trimmed.ttf",
	"model-bitmap-01/fonts/synth-model-bitmaps.ttf",
	"varc-01/synth-varc-conditionals.ttf",
	"type1-01/fonts/mm-one-axis.pfa",
	"crates/core/engine/tests/fixtures/bare.cff",
}

// Fonts with a few bytes overwritten, or cut short, read the same way.
@(test)
port__model__metrics__mutants_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_expect_mutants(
		t,
		"model-metrics-01",
		mutant_fonts[:],
		48,
		proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
			dump_file(d, data)
		},
	)
}
