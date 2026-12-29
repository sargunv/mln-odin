#+test
#+private file
package mln_third_party_read_fonts

// The fonts are under testdata/glyf-outline-01/, whose README.md says what each
// holds.

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// The fonts and their tables.

// The bytes of the font `name` (temp-allocated).
read_stand_in :: proc(t: ^testing.T, name: string, loc := #caller_location) -> []u8 {
	path := testkit.package_file(strings.concatenate({"testdata/glyf-outline-01/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, err == nil, "could not read %s: %s", path, os.error_string(err), loc = loc)
	return data
}

// The font `name`.
stand_in_font :: proc(t: ^testing.T, name: string, loc := #caller_location) -> Font_Ref {
	font, err := font_ref_make(read_stand_in(t, name, loc))
	testing.expect(t, err == nil, loc = loc)
	return font
}

// The `loca` table, in the format from `head`, which is read first.
stand_in_loca :: proc(font: ^Font_Ref) -> (loca: Loca, err: Read_Error) {
	head := table_provider_expect_table(font, Head) or_return
	data := table_provider_expect_data_for_tag(font, LOCA_TAG) or_return
	return loca_read(data, head_index_to_loc_format(&head) == 1)
}

// The `LOCA` table, whose data is looked up before `head`.
stand_in_loca_extended :: proc(font: ^Font_Ref) -> (loca: Loca, err: Read_Error) {
	data := table_provider_expect_data_for_tag(font, font_types.Tag{'L', 'O', 'C', 'A'}) or_return
	head := table_provider_expect_table(font, Head) or_return
	return loca_read(data, head_index_to_loc_format(&head) == 1)
}

Glyf_Loca :: struct {
	glyf: Glyf,
	loca: Loca,
}

// GLYF and LOCA, or glyf and loca if the font has no GLYF.
stand_in_selected_glyf_loca :: proc(font: ^Font_Ref) -> (pair: Glyf_Loca, err: Read_Error) {
	extended: Glyf_Loca
	extended_err: Read_Error
	data, data_err := table_provider_expect_data_for_tag(font, font_types.Tag{'G', 'L', 'Y', 'F'})
	if data_err != nil {
		extended_err = data_err
	} else {
		extended.glyf, extended_err = font_read_read(Glyf, data)
		if extended_err == nil {
			extended.loca, extended_err = stand_in_loca_extended(font)
		}
	}
	if !is_missing_table(extended_err, font_types.Tag{'G', 'L', 'Y', 'F'}) {
		return extended, extended_err
	}
	pair.glyf = table_provider_expect_table(font, Glyf) or_return
	pair.loca = stand_in_loca(font) or_return
	return pair, nil
}

// GVAR, or the original gvar table if the font has none.
stand_in_selected_gvar :: proc(font: ^Font_Ref) -> (Selected_Gvar, Read_Error) {
	extended, extended_err := table_provider_expect_table(font, Gvar_Extended)
	if extended_err == nil {
		return extended, nil
	}
	if !is_missing_table(extended_err, GVAR_EXTENDED_TAG) {
		return {}, extended_err
	}
	return table_provider_expect_table(font, Gvar)
}

// HMTX's records (the data, then HHEA), or hmtx's (hhea, then the data) when
// the font has no HMTX.
stand_in_h_glyph_metric_records :: proc(font: ^Font_Ref) -> (records: Glyph_Metric_Records, err: Read_Error) {
	extended_records: Glyph_Metric_Records
	extended_err: Read_Error
	data, data_err := table_provider_expect_data_for_tag(font, HMTX_EXTENDED_TAG)
	if data_err != nil {
		extended_err = data_err
	} else {
		hhea, hhea_err := table_provider_expect_table(font, Hhea_Extended)
		if hhea_err != nil {
			extended_err = hhea_err
		} else {
			table, table_err := hmtx_extended_read(data, hhea_extended_number_of_h_metrics(&hhea))
			if table_err != nil {
				extended_err = table_err
			} else {
				extended_records = glyph_metric_records_from_hmtx_extended(table)
			}
		}
	}
	if !is_missing_table(extended_err, HMTX_EXTENDED_TAG) {
		return extended_records, extended_err
	}
	hhea := table_provider_expect_table(font, Hhea) or_return
	original := table_provider_expect_data_for_tag(font, HMTX_TAG) or_return
	table := hmtx_read(original, hhea_number_of_h_metrics(&hhea)) or_return
	return glyph_metric_records_from_hmtx(table), nil
}

// An `Outline_Tables` of the tables that the procs above read.
stand_in_outline_tables_make :: proc(font: ^Font_Ref) -> (tables: Outline_Tables, err: Read_Error) {
	pair := stand_in_selected_glyf_loca(font) or_return
	gvar, gvar_err := stand_in_selected_gvar(font)
	hmtx, hmtx_err := stand_in_h_glyph_metric_records(font)
	os2, os2_err := table_provider_expect_table(font, Os2)
	hvar, hvar_err := table_provider_expect_table(font, Hvar)
	head := table_provider_expect_table(font, Head) or_return
	tables = Outline_Tables {
		outline_context = {vtable = &outline_tables_vtable},
		glyf = pair.glyf,
		loca = pair.loca,
		units_per_em = head_units_per_em(&head),
	}
	if gvar_err == nil {
		tables.gvar = gvar
	}
	if hmtx_err == nil {
		tables.hmtx = hmtx
	}
	if os2_err == nil {
		tables.os2 = os2
	}
	if hvar_err == nil {
		tables.hvar = hvar
	}
	return tables, nil
}

// The font `name` and its `Outline_Tables`, which borrow the font's
// temp-allocated bytes.
stand_in_tables :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (Font_Ref, Outline_Tables) {
	font := stand_in_font(t, name, loc)
	tables, err := stand_in_outline_tables_make(&font)
	testing.expect(t, err == nil, loc = loc)
	return font, tables
}

// The glyph count of `maxp`.
stand_in_num_glyphs :: proc(t: ^testing.T, font: ^Font_Ref, loc := #caller_location) -> u16 {
	maxp, err := table_provider_expect_table(font, Maxp)
	testing.expect(t, err == nil, loc = loc)
	return maxp_num_glyphs(&maxp)
}

COMPONENTS :: "standin-glyf-components.ttf"
VAZIRMATN :: "standin-vazirmatn-var.ttf"
COUSINE :: "standin-cousine-hint-subset.ttf"

// Outlines with their own buffers.

// An outline of coordinates `C` and deltas `D`, with buffers that grow to fit
// each glyph and never shrink.
Owned :: struct($C, $D: typeid) {
	points:           [dynamic]font_types.Point(C),
	flags:            [dynamic]Point_Flags,
	contours:         [dynamic]u16,
	phantom:          [PHANTOM_POINT_COUNT]font_types.Point(C),
	unscaled:         [dynamic]font_types.Point(i32),
	deltas:           [dynamic]font_types.Point(D),
	iup:              [dynamic]font_types.Point(D),
	composite_deltas: [dynamic]font_types.Point(D),
	point_count:      u32,
	contour_count:    u32,
}

Owned_Fx :: Owned(font_types.F26_Dot6, font_types.Fixed)
Owned_Raw :: Owned(i32, font_types.Fixed)

owned_destroy :: proc(self: ^Owned($C, $D)) {
	delete(self.points)
	delete(self.flags)
	delete(self.contours)
	delete(self.unscaled)
	delete(self.deltas)
	delete(self.iup)
	delete(self.composite_deltas)
}

grow :: proc(buf: ^[dynamic]$T, len_: u32) {
	if len(buf) < int(len_) {
		resize(buf, int(len_))
	}
}

// Plans, sizes and loads one glyph, through `hinter` unless that is nil.
owned_load_with :: proc(
	self: ^Owned($C, $D),
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
	scale: ^$S,
	hinter: ^Hinter(C),
) -> (
	outline: Outline_Ref(C),
	err: Error,
) where (S == Outline_Scale26_Dot6 && C == font_types.F26_Dot6 && D == font_types.Fixed) ||
	(S == Outline_Scale_F32 && C == f32 && D == f32) ||
	(S == Unscaled && C == i32 && D == font_types.Fixed) {
	plan := outline_plan_make(ctx, glyph) or_return
	lengths := outline_plan_buffer_lengths(&plan, S)
	grow(&self.points, lengths.points)
	grow(&self.flags, lengths.points)
	grow(&self.contours, lengths.contours)
	grow(&self.unscaled, lengths.unscaled)
	grow(&self.deltas, lengths.deltas)
	grow(&self.iup, lengths.iup)
	grow(&self.composite_deltas, lengths.composite_deltas)
	buffers := Buffers(C, D) {
		points           = self.points[:],
		flags            = self.flags[:],
		contours         = self.contours[:],
		unscaled         = self.unscaled[:],
		deltas           = self.deltas[:],
		iup              = self.iup[:],
		composite_deltas = self.composite_deltas[:],
	}
	outline = outline_plan_load(&plan, ctx, scale, buffers, hinter) or_return
	self.point_count = u32(len(outline.points))
	self.contour_count = u32(len(outline.contours))
	self.phantom = outline.phantom
	return outline, .None
}

owned_load_fx :: proc(
	self: ^Owned_Fx,
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
	ppem: Maybe(f32),
) -> (
	Outline_Ref(font_types.F26_Dot6),
	Error,
) {
	scale := outline_scale26_dot6_make(ppem, outline_context_units_per_em(ctx))
	return owned_load_with(self, ctx, glyph, &scale, nil)
}

owned_load_hinted :: proc(
	self: ^Owned_Fx,
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
	ppem: Maybe(f32),
	hinter: ^Hinter(font_types.F26_Dot6),
) -> (
	Outline_Ref(font_types.F26_Dot6),
	Error,
) {
	scale := outline_scale26_dot6_make(ppem, outline_context_units_per_em(ctx))
	return owned_load_with(self, ctx, glyph, &scale, hinter)
}

owned_load_raw :: proc(
	self: ^Owned_Raw,
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	Outline_Ref(i32),
	Error,
) {
	scale := Unscaled{}
	return owned_load_with(self, ctx, glyph, &scale, nil)
}

// The last load.
owned_outline :: proc(self: ^Owned($C, $D)) -> Outline_Ref(C) {
	return Outline_Ref(C) {
		points = self.points[:self.point_count],
		flags = self.flags[:self.point_count],
		contours = self.contours[:self.contour_count],
		phantom = self.phantom,
	}
}

// What one load produced, copied out (temp-allocated) so it outlives the
// outline.
Built :: struct($C: typeid) {
	points:   []font_types.Point(C),
	contours: []u16,
	phantom:  [PHANTOM_POINT_COUNT]font_types.Point(C),
}

// Loads one glyph of a stand-in that is known to be well formed.
build :: proc(
	t: ^testing.T,
	name: string,
	gid: u32,
	scale: ^$S,
	$C, $D: typeid,
	loc := #caller_location,
) -> Built(C) where (S == Outline_Scale26_Dot6 && C == font_types.F26_Dot6 && D == font_types.Fixed) ||
	(S == Outline_Scale_F32 && C == f32 && D == f32) ||
	(S == Unscaled && C == i32 && D == font_types.Fixed) {
	_, tables := stand_in_tables(t, name, loc)
	owned: Owned(C, D)
	defer owned_destroy(&owned)
	loaded, err := owned_load_with(&owned, &tables.outline_context, font_types.Glyph_Id(gid), scale, nil)
	testing.expect(t, err == .None, loc = loc)
	return Built(C) {
		points = slice.clone(loaded.points, context.temp_allocator),
		contours = slice.clone(loaded.contours, context.temp_allocator),
		phantom = loaded.phantom,
	}
}

build_fx :: proc(
	t: ^testing.T,
	gid: u32,
	scale: Outline_Scale26_Dot6,
	loc := #caller_location,
) -> Built(font_types.F26_Dot6) {
	scale := scale
	return build(t, COMPONENTS, gid, &scale, font_types.F26_Dot6, font_types.Fixed, loc)
}

build_f32 :: proc(t: ^testing.T, gid: u32, scale: Outline_Scale_F32, loc := #caller_location) -> Built(f32) {
	scale := scale
	return build(t, COMPONENTS, gid, &scale, f32, f32, loc)
}

build_raw :: proc(t: ^testing.T, gid: u32, loc := #caller_location) -> Built(i32) {
	scale := Unscaled{}
	return build(t, COMPONENTS, gid, &scale, i32, font_types.Fixed, loc)
}

points_equal :: proc(a, b: []font_types.Point($C)) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// A sink of SVG text.

Svg_Sink :: struct {
	sink: Path_Sink,
	text: strings.Builder,
}

svg_sink_make :: proc() -> Svg_Sink {
	return Svg_Sink{sink = {vtable = &svg_sink_vtable}, text = strings.builder_make(context.temp_allocator)}
}

svg_space :: proc(self: ^Svg_Sink) {
	if strings.builder_len(self.text) > 0 {
		strings.write_byte(&self.text, ' ')
	}
}

@(rodata)
svg_sink_vtable := Path_Sink_VTable {
	move_to = proc(sink: ^Path_Sink, x, y: f32) {
		self := container_of(sink, Svg_Sink, "sink")
		svg_space(self)
		fmt.sbprintf(&self.text, "M%.1f,%.1f", x, y) // lint: fmt-verb (these tests' values are whole or halves, which print exactly)
	},
	line_to = proc(sink: ^Path_Sink, x, y: f32) {
		self := container_of(sink, Svg_Sink, "sink")
		svg_space(self)
		fmt.sbprintf(&self.text, "L%.1f,%.1f", x, y) // lint: fmt-verb (these tests' values are whole or halves, which print exactly)
	},
	quad_to = proc(sink: ^Path_Sink, cx0, cy0, x, y: f32) {
		self := container_of(sink, Svg_Sink, "sink")
		svg_space(self)
		fmt.sbprintf(&self.text, "Q%.1f,%.1f %.1f,%.1f", cx0, cy0, x, y) // lint: fmt-verb (these tests' values are whole or halves, which print exactly)
	},
	curve_to = proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		self := container_of(sink, Svg_Sink, "sink")
		svg_space(self)
		fmt.sbprintf(&self.text, "C%.1f,%.1f %.1f,%.1f %.1f,%.1f", cx0, cy0, cx1, cy1, x, y) // lint: fmt-verb (these tests' values are whole or halves, which print exactly)
	},
	close = proc(sink: ^Path_Sink) {
		self := container_of(sink, Svg_Sink, "sink")
		svg_space(self)
		strings.write_byte(&self.text, 'Z')
	},
}

// Raw glyf and loca records.

push_be16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

push_be32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

// Builds a `glyf`/`loca` pair (long offsets) from raw glyph records.
raw_tables_from_glyphs :: proc(glyphs: [][]u8) -> (glyf: []u8, loca: []u8) {
	glyf_list := make([dynamic]u8, context.temp_allocator)
	loca_list := make([dynamic]u8, context.temp_allocator)
	for glyph in glyphs {
		push_be32(&loca_list, u32(len(glyf_list)))
		append(&glyf_list, ..glyph[:])
	}
	push_be32(&loca_list, u32(len(glyf_list)))
	return glyf_list[:], loca_list[:]
}

// A composite glyph record referencing each of `components` in turn, with word
// arguments; `xy_values` also sets ARGS_ARE_XY_VALUES.
raw_composite :: proc(components: []u16, xy_values: bool) -> []u8 {
	ARGS_ARE_WORDS :: u16(0x0001)
	ARGS_ARE_XY_VALUES :: u16(0x0002)
	MORE_COMPONENTS :: u16(0x0020)
	out := make([dynamic]u8, context.temp_allocator)
	push_be16(&out, transmute(u16)i16(-1)) // numberOfContours
	append(&out, 0, 0, 0, 0, 0, 0, 0, 0) // bounding box
	for gid, i in components {
		flags := ARGS_ARE_WORDS
		if xy_values {
			flags |= ARGS_ARE_XY_VALUES
		}
		if i + 1 < len(components) {
			flags |= MORE_COMPONENTS
		}
		push_be16(&out, flags)
		push_be16(&out, gid)
		push_be16(&out, 0) // arg1
		push_be16(&out, 0) // arg2
	}
	return out[:]
}

// An empty simple glyph record: zero contours, so it contributes nothing.
raw_empty_simple :: proc() -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	push_be16(&out, 0) // numberOfContours
	append(&out, 0, 0, 0, 0, 0, 0, 0, 0) // bounding box
	push_be16(&out, 0) // instructionLength
	return out[:]
}

// An `Outline_Tables` over raw `glyf` and long `loca` bytes, with nothing
// else.
raw_outline_tables :: proc(t: ^testing.T, glyf_bytes, loca_bytes: []u8, loc := #caller_location) -> Outline_Tables {
	glyf, glyf_err := font_read_read(Glyf, Font_Data{glyf_bytes})
	testing.expect(t, glyf_err == nil, loc = loc)
	loca, loca_err := loca_read(Font_Data{loca_bytes}, true)
	testing.expect(t, loca_err == nil, loc = loc)
	return Outline_Tables {
		outline_context = {vtable = &outline_tables_vtable},
		glyf = glyf,
		loca = loca,
		units_per_em = 1000,
	}
}

info_from_raw :: proc(t: ^testing.T, glyf_bytes, loca_bytes: []u8, gid: u32, loc := #caller_location) -> Error {
	tables := raw_outline_tables(t, glyf_bytes, loca_bytes, loc)
	_, err := outline_plan_make(&tables.outline_context, font_types.Glyph_Id(gid))
	return err
}

info_for :: proc(t: ^testing.T, gid: u32, loc := #caller_location) -> Outline_Plan {
	_, tables := stand_in_tables(t, COMPONENTS, loc)
	plan, err := outline_plan_make(&tables.outline_context, font_types.Glyph_Id(gid))
	testing.expect(t, err == .None, loc = loc)
	return plan
}

// The buffers.

// An outline built in one block of bytes matches one built in separate
// vectors, for every glyph of a font and at every scale.
packed_buffers_check :: proc(
	t: ^testing.T,
	scale: ^$S,
	$C, $D: typeid,
) where (S == Outline_Scale26_Dot6 && C == font_types.F26_Dot6 && D == font_types.Fixed) ||
	(S == Outline_Scale_F32 && C == f32 && D == f32) ||
	(S == Unscaled && C == i32 && D == font_types.Fixed) {
	font, tables := stand_in_tables(t, VAZIRMATN)
	owned: Owned(C, D)
	defer owned_destroy(&owned)
	for g in 0 ..< stand_in_num_glyphs(t, &font) {
		gid := font_types.Glyph_Id(g)
		plan, plan_err := outline_plan_make(&tables.outline_context, gid)
		testing.expect(t, plan_err == .None)
		lengths := outline_plan_buffer_lengths(&plan, S)

		expected, expected_err := owned_load_with(&owned, &tables.outline_context, gid, scale, nil)
		testing.expect(t, expected_err == .None)
		expected_points := slice.clone(expected.points, context.temp_allocator)
		expected_contours := slice.clone(expected.contours, context.temp_allocator)

		block := make([]u8, buffer_lengths_packed_len(&lengths, S))
		defer delete(block)
		buffers, buffers_err := buffers_from_bytes(C, D, block, &lengths)
		testing.expect(t, buffers_err == .None)
		actual, actual_err := outline_plan_load(&plan, &tables.outline_context, scale, buffers, nil)
		testing.expect(t, actual_err == .None)
		testing.expectf(t, points_equal(actual.points, expected_points), "gid %d", g)
		testing.expectf(t, slice.equal(actual.contours, expected_contours), "gid %d", g)
	}
}

@(test)
port__tables__glyf__outline__buffers__tests__packed_buffers_load_the_same_outline :: proc(t: ^testing.T) {
	testkit.begin(t)
	fx := outline_scale26_dot6_make(16.0, 1000)
	packed_buffers_check(t, &fx, font_types.F26_Dot6, font_types.Fixed)
	fl := outline_scale_f32_make(16.0, 1000)
	packed_buffers_check(t, &fl, f32, f32)
	raw := Unscaled{}
	packed_buffers_check(t, &raw, i32, font_types.Fixed)
}

// The reported size is enough, and one byte less is not.
@(test)
port__tables__glyf__outline__buffers__tests__the_reported_size_is_what_it_takes :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, tables := stand_in_tables(t, COMPONENTS)
	plan, plan_err := outline_plan_make(&tables.outline_context, 5)
	testing.expect(t, plan_err == .None)
	lengths := outline_plan_buffer_lengths(&plan, Outline_Scale26_Dot6)
	size := buffer_lengths_packed_len(&lengths, Outline_Scale26_Dot6)
	testing.expect(t, size > 0)

	block := make([]u8, size)
	defer delete(block)
	_, ok_err := buffers_from_bytes(font_types.F26_Dot6, font_types.Fixed, block, &lengths)
	testing.expect(t, ok_err == .None)

	// The slack is for alignment, so a short block only has to fail when it
	// is short by more than that slack.
	short := make([]u8, size - align_of(font_types.Point(font_types.F26_Dot6)) - 1)
	defer delete(short)
	_, short_err := buffers_from_bytes(font_types.F26_Dot6, font_types.Fixed, short, &lengths)
	testing.expect_value(t, short_err, Error.Insufficient_Memory)
}

// A block that does not begin on an alignment boundary still works.
@(test)
port__tables__glyf__outline__buffers__tests__an_unaligned_block_is_fine :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, tables := stand_in_tables(t, COMPONENTS)
	plan, plan_err := outline_plan_make(&tables.outline_context, 5)
	testing.expect(t, plan_err == .None)
	lengths := outline_plan_buffer_lengths(&plan, Outline_Scale26_Dot6)
	scale := outline_scale26_dot6_make(16.0, 1000)

	aligned: []font_types.Point(font_types.F26_Dot6)
	{
		block := make([]u8, buffer_lengths_packed_len(&lengths, Outline_Scale26_Dot6))
		defer delete(block)
		buffers, buffers_err := buffers_from_bytes(font_types.F26_Dot6, font_types.Fixed, block, &lengths)
		testing.expect(t, buffers_err == .None)
		outline, err := outline_plan_load(&plan, &tables.outline_context, &scale, buffers, nil)
		testing.expect(t, err == .None)
		aligned = slice.clone(outline.points, context.temp_allocator)
	}
	for offset in 1 ..< 8 {
		block := make([]u8, buffer_lengths_packed_len(&lengths, Outline_Scale26_Dot6) + offset)
		defer delete(block)
		buffers, buffers_err := buffers_from_bytes(font_types.F26_Dot6, font_types.Fixed, block[offset:], &lengths)
		testing.expect(t, buffers_err == .None)
		outline, err := outline_plan_load(&plan, &tables.outline_context, &scale, buffers, nil)
		testing.expect(t, err == .None)
		testing.expectf(t, points_equal(outline.points, aligned), "offset %d", offset)
	}
}

// Every carved buffer is at least as long as its count asks for, and
// correctly aligned.
@(test)
port__tables__glyf__outline__buffers__tests__every_buffer_is_sized_and_aligned :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, base := stand_in_tables(t, VAZIRMATN)
	// At a location, so the delta buffers are non-empty too.
	coords := [1]font_types.F2_Dot14{font_types.f2_dot14_from_f32(1.0)}
	tables := outline_tables_at(base, coords[:], {})
	plan, plan_err := outline_plan_make(&tables.outline_context, 2)
	testing.expect(t, plan_err == .None)
	testing.expect(t, plan.applies_variations)
	lengths := outline_plan_buffer_lengths(&plan, Outline_Scale26_Dot6)
	block := make([]u8, buffer_lengths_packed_len(&lengths, Outline_Scale26_Dot6))
	defer delete(block)
	buffers, err := buffers_from_bytes(font_types.F26_Dot6, font_types.Fixed, block, &lengths)
	testing.expect(t, err == .None)
	testing.expect_value(t, len(buffers.points), int(lengths.points))
	testing.expect_value(t, len(buffers.flags), int(lengths.points))
	testing.expect_value(t, len(buffers.contours), int(lengths.contours))
	testing.expect_value(t, len(buffers.unscaled), int(lengths.unscaled))
	testing.expect_value(t, len(buffers.deltas), int(lengths.deltas))
	testing.expect_value(t, len(buffers.iup), int(lengths.iup))
	testing.expect_value(t, len(buffers.composite_deltas), int(lengths.composite_deltas))
	testing.expect(t, lengths.deltas > 0, "expected a varying glyph")
	// Check the pointers rather than trust the carving.
	testing.expect_value(t, uintptr(raw_data(buffers.points)) % 4, 0)
	testing.expect_value(t, uintptr(raw_data(buffers.contours)) % 2, 0)
}

// An empty glyph needs no storage at all.
@(test)
port__tables__glyf__outline__buffers__tests__an_empty_outline_needs_no_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	lengths := Buffer_Lengths{}
	testing.expect_value(t, buffer_lengths_packed_len(&lengths, Outline_Scale26_Dot6), 0)
	buffers, err := buffers_from_bytes(font_types.F26_Dot6, font_types.Fixed, nil, &lengths)
	testing.expect(t, err == .None)
	testing.expect(t, len(buffers.points) == 0)
	testing.expect(t, len(buffers.flags) == 0)
}

// The context.

@(test)
port__tables__glyf__outline__context__tests__extended_outline_tables_load_wide_cubic_components :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for name in ([2]string{"standin-outlines-extended.ttf", "standin-outlines-extended-metrics.ttf"}) {
		_, tables := stand_in_tables(t, name)
		outline: Owned_Raw
		defer owned_destroy(&outline)
		for gid in ([2]u32{1, 65536}) {
			_, err := owned_load_raw(&outline, &tables.outline_context, font_types.Glyph_Id(gid))
			testing.expect(t, err == .None)
			loaded := owned_outline(&outline)
			testing.expect_value(t, outline_ref_adjusted_advance_width(&loaded), 1000)
			pen := svg_sink_make()
			testing.expect(t, outline_ref_to_path(&loaded, .Scan_Backward, &pen.sink))
			testing.expect_value(
				t,
				strings.to_string(pen.text),
				"M0.0,40.0 C0.0,0.0 80.0,0.0 80.0,40.0 C80.0,80.0 0.0,80.0 0.0,40.0 Z",
			)
		}
	}
}

// A context serving tables it already holds, and metrics from somewhere
// other than `hmtx`, the reason this is an interface.
Borrowed_Context :: struct {
	ctx:          Outline_Context,
	glyf:         Glyf,
	loca:         Loca,
	advance:      i32,
	vertical:     [2]i32,
	has_vertical: bool,
}

@(rodata)
borrowed_context_vtable := Outline_Context_VTable {
	glyph = proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (Loca_Glyph, bool) {
		self := container_of(ctx, Borrowed_Context, "ctx")
		return loca_get(&self.loca, glyph, &self.glyf)
	},
	glyph_variation_data = proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (Glyph_Variation_Data, bool) {
		return {}, false
	},
	has_gvar = proc(ctx: ^Outline_Context) -> bool {
		return false
	},
	phantom_point_deltas = proc(
		ctx: ^Outline_Context,
		glyph: font_types.Glyph_Id,
	) -> (
		[PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed),
		bool,
	) {
		return {}, false
	},
	units_per_em = proc(ctx: ^Outline_Context) -> u16 {
		return 1000
	},
	h_metrics = proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (i32, i32) {
		self := container_of(ctx, Borrowed_Context, "ctx")
		return 0, self.advance
	},
	v_metrics = proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (i32, i32, bool) {
		self := container_of(ctx, Borrowed_Context, "ctx")
		return self.vertical[0], self.vertical[1], self.has_vertical
	},
	h_line_metrics = proc(ctx: ^Outline_Context) -> (i32, i32) {
		return 800, -200
	},
}

borrowed_context :: proc(t: ^testing.T, font: ^Font_Ref, advance: i32, loc := #caller_location) -> Borrowed_Context {
	glyf, glyf_err := table_provider_expect_table(font, Glyf)
	testing.expect(t, glyf_err == nil, loc = loc)
	loca, loca_err := stand_in_loca(font)
	testing.expect(t, loca_err == nil, loc = loc)
	return Borrowed_Context{ctx = {vtable = &borrowed_context_vtable}, glyf = glyf, loca = loca, advance = advance}
}

// An outside implementation drives loading, and its metrics reach the
// phantom points.
@(test)
port__tables__glyf__outline__context__tests__a_custom_context_can_supply_everything :: proc(t: ^testing.T) {
	testkit.begin(t)
	font := stand_in_font(t, COMPONENTS)
	ctx := borrowed_context(t, &font, 1234)
	owned: Owned_Fx
	defer owned_destroy(&owned)
	outline, err := owned_load_fx(&owned, &ctx.ctx, 1, nil)
	testing.expect(t, err == .None)
	testing.expect(t, len(outline.points) != 0)
	testing.expect_value(t, outline_ref_adjusted_advance_width(&outline), font_types.F26_Dot6(1234 << 6))
}

// The glyph lookup reads through `loca`, so an implementation that does it
// itself agrees with one that owns the tables.
@(test)
port__tables__glyf__outline__context__tests__the_default_glyph_lookup_matches :: proc(t: ^testing.T) {
	testkit.begin(t)
	font := stand_in_font(t, COMPONENTS)
	borrowed := borrowed_context(t, &font, 0)
	owned, owned_err := stand_in_outline_tables_make(&font)
	testing.expect(t, owned_err == nil)
	for g in 0 ..< stand_in_num_glyphs(t, &font) {
		gid := font_types.Glyph_Id(g)
		b, b_ok := outline_context_glyph(&borrowed.ctx, gid)
		o, o_ok := outline_context_glyph(&owned.outline_context, gid)
		testing.expect(t, b_ok && o_ok)
		_, b_some := loca_glyph_into_glyph(b).?
		_, o_some := loca_glyph_into_glyph(o).?
		testing.expectf(t, b_some == o_some, "gid %d", g)
	}
}

// Vertical phantom points come from `v_metrics` when it has an answer.
@(test)
port__tables__glyf__outline__context__tests__per_glyph_vertical_metrics_win :: proc(t: ^testing.T) {
	testkit.begin(t)
	font := stand_in_font(t, COMPONENTS)
	glyph := font_types.Glyph_Id(1)
	loca, loca_err := stand_in_loca(&font)
	testing.expect(t, loca_err == nil)
	glyf, glyf_err := table_provider_expect_table(&font, Glyf)
	testing.expect(t, glyf_err == nil)
	found, found_err := loca_get_glyf(&loca, glyph, &glyf)
	testing.expect(t, found_err == nil)
	data, has_data := found.?
	testing.expect(t, has_data)
	y_max := i32(glyph_y_max(&data))
	vertical := [2]i32{70, 900}
	ctx := borrowed_context(t, &font, 0)
	ctx.vertical, ctx.has_vertical = vertical, true
	owned: Owned_Raw
	defer owned_destroy(&owned)
	outline, err := owned_load_raw(&owned, &ctx.ctx, glyph)
	testing.expect(t, err == .None)
	tsb, vadvance := vertical[0], vertical[1]
	testing.expect_value(t, outline.phantom[2].y, y_max + tsb)
	testing.expect_value(t, outline.phantom[3].y, y_max + tsb - vadvance)
}

// Without them, they are derived from the ascender and descender, which is
// what FreeType does for a font with no `vmtx`.
@(test)
port__tables__glyf__outline__context__tests__vertical_metrics_fall_back_to_ascent_and_descent :: proc(t: ^testing.T) {
	testkit.begin(t)
	font := stand_in_font(t, COMPONENTS)
	glyph := font_types.Glyph_Id(1)
	ctx := borrowed_context(t, &font, 0)
	ascent, descent := outline_context_h_line_metrics(&ctx.ctx)
	owned: Owned_Raw
	defer owned_destroy(&owned)
	outline, err := owned_load_raw(&owned, &ctx.ctx, glyph)
	testing.expect(t, err == .None)
	// tsb = ascent - y_max, so y_max + tsb is just the ascent.
	testing.expect_value(t, outline.phantom[2].y, ascent)
	testing.expect_value(t, outline.phantom[3].y, descent)
}

// The hinter.

// Any scaled size will do; the hook does not care which.
PPEM :: f32(16.0)

// Records what the hinting hook was handed.
Recording_Hinter :: struct {
	hinter:       Hinter(font_types.F26_Dot6),
	t:            ^testing.T,
	calls:        int,
	bytecode_len: int,
	points:       int,
	composite:    bool,
}

@(rodata)
recording_hinter_vtable := Hinter_VTable(font_types.F26_Dot6) {
	hint = proc(hinter: ^Hinter(font_types.F26_Dot6), zone: ^Glyph_Zone(font_types.F26_Dot6)) -> Maybe(Hint_Error) {
		self := container_of(hinter, Recording_Hinter, "hinter")
		self.calls += 1
		self.bytecode_len = len(zone.bytecode)
		self.points = len(zone.points)
		self.composite = zone.is_composite
		// The font unit copy must line up with the scaled points.
		testing.expect_value(self.t, len(zone.unscaled), len(zone.points))
		testing.expect(self.t, len(zone.contours) != 0)
		return nil
	},
}

// A hinter that always fails, at a place it can name.
Failing_Hinter :: struct {
	hinter: Hinter(font_types.F26_Dot6),
}

@(rodata)
failing_hinter_vtable := Hinter_VTable(font_types.F26_Dot6) {
	hint = proc(hinter: ^Hinter(font_types.F26_Dot6), zone: ^Glyph_Zone(font_types.F26_Dot6)) -> Maybe(Hint_Error) {
		return Hint_Error {
			program = .Glyph,
			glyph_id = zone.glyph,
			pc = 3,
			opcode = Opcode.SVTCA0,
			kind = Hint_Error_Kind_Value_Stack_Overflow{},
		}
	},
}

// The first glyph of the hinted stand-in that is instructed and not empty.
first_hinted_glyph :: proc(t: ^testing.T, font: ^Font_Ref, tables: ^Outline_Tables) -> (font_types.Glyph_Id, bool) {
	for g in 0 ..< stand_in_num_glyphs(t, font) {
		gid := font_types.Glyph_Id(g)
		plan, err := outline_plan_make(&tables.outline_context, gid)
		if err != .None {
			continue
		}
		if _, has_data := plan.glyph_data.?; plan.has_hinting && has_data {
			return gid, true
		}
	}
	return 0, false
}

// An instructed glyph reaches the hinter, with its bytecode and a point
// buffer that includes the phantom points.
@(test)
port__tables__glyf__outline__hinter__tests__instructed_glyph_reaches_the_hinter :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, tables := stand_in_tables(t, COUSINE)
	owned: Owned_Fx
	defer owned_destroy(&owned)
	hinted := 0
	for g in 0 ..< stand_in_num_glyphs(t, &font) {
		gid := font_types.Glyph_Id(g)
		plan, plan_err := outline_plan_make(&tables.outline_context, gid)
		testing.expect(t, plan_err == .None)
		if _, has_data := plan.glyph_data.?; !plan.has_hinting || !has_data {
			continue
		}
		hinter := Recording_Hinter {
			hinter = {vtable = &recording_hinter_vtable},
			t = t,
		}
		_, err := owned_load_hinted(&owned, &tables.outline_context, gid, PPEM, &hinter.hinter)
		testing.expect(t, err == .None)
		testing.expectf(t, hinter.calls == 1, "gid %d", g)
		testing.expect(t, hinter.bytecode_len > 0)
		testing.expect_value(t, u32(hinter.points), plan.num_points)
		hinted += 1
	}
	testing.expect(t, hinted > 0, "expected some instructed glyphs")
}

// Without a hinter, an instructed glyph is simply loaded unhinted.
@(test)
port__tables__glyf__outline__hinter__tests__hinting_is_optional :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, tables := stand_in_tables(t, COUSINE)
	gid, found := first_hinted_glyph(t, &font, &tables)
	testing.expect(t, found)
	owned: Owned_Fx
	defer owned_destroy(&owned)
	_, err := owned_load_fx(&owned, &tables.outline_context, gid, PPEM)
	testing.expect(t, err == .None)
}

// What the hinter reported reaches the caller, rather than being flattened
// into something the loader made up.
@(test)
port__tables__glyf__outline__hinter__tests__a_hinters_error_survives :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, tables := stand_in_tables(t, COUSINE)
	gid, found := first_hinted_glyph(t, &font, &tables)
	testing.expect(t, found)
	owned: Owned_Fx
	defer owned_destroy(&owned)
	hinter := Failing_Hinter {
		hinter = {vtable = &failing_hinter_vtable},
	}
	_, err := owned_load_hinted(&owned, &tables.outline_context, gid, PPEM, &hinter.hinter)
	// The hinter keeps its own detail; the load reports the kind.
	testing.expect_value(t, err, Error.Invalid_Operation)
}

// Loading.

// A `gvar` giving gids 0, 1 and 2 a tuple whose packed deltas are truncated,
// so reading any of them fails.
malformed_gvar_for_composites :: proc() -> []u8 {
	// One glyph's worth of variation data: a single tuple that claims deltas
	// for every point and then supplies none.
	g := make([dynamic]u8, context.temp_allocator)
	push_be16(&g, 1) // tupleVariationCount
	push_be16(&g, 10) // dataOffset
	push_be16(&g, 2) // variationDataSize
	push_be16(&g, 0xA000) // EMBEDDED_PEAK_TUPLE | PRIVATE_POINT_NUMBERS
	push_be16(&g, 0x4000) // peak of 1.0 on the only axis
	append(&g, 0) // private point numbers: zero means every point
	append(&g, 0x3F) // a run of 64 byte deltas, with none following
	blob := g[:]
	len_ := u32(len(blob))

	bytes := make([dynamic]u8, context.temp_allocator)
	push_be16(&bytes, 1) // version 1.0
	push_be16(&bytes, 0)
	push_be16(&bytes, 1) // axisCount
	// A shared tuple count of zero still needs a non-null offset.
	push_be16(&bytes, 0)
	push_be32(&bytes, 20)
	push_be16(&bytes, 4) // glyphCount
	push_be16(&bytes, 1) // flags: 32 bit offsets
	push_be32(&bytes, 0) // glyphVariationDataArrayOffset, patched below
	// Gids 0, 1 and 2 each get a copy; gid 3 is the simple glyph.
	push_be32(&bytes, 0)
	push_be32(&bytes, len_)
	push_be32(&bytes, len_ * 2)
	push_be32(&bytes, len_ * 3)
	push_be32(&bytes, len_ * 3)
	array_start := u32(len(bytes))
	bytes[16], bytes[17], bytes[18], bytes[19] =
		u8(array_start >> 24), u8(array_start >> 16), u8(array_start >> 8), u8(array_start)
	for _ in 0 ..< 3 {
		append(&bytes, ..blob)
	}
	return bytes[:]
}

// A composite whose variation data will not parse must not leak the delta
// stack reservation onto its siblings.
//
// `pass_load_composite` reserves space on the composite delta stack whenever
// the glyph has variation data, but only sets `have_deltas` when reading that
// data succeeded. Restoring the stack pointer only in that case would leave
// the reservation in place for a malformed glyph, so the next composite at
// the same level would start from a higher base and could run the buffer
// out.
@(test)
port__tables__glyf__outline__load__tests__a_malformed_composite_does_not_leak_the_delta_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	// gid 0 references two composites, each of which references the simple
	// glyph. Only gid 1 carries variation data, and it is malformed.
	glyphs := [4][]u8 {
		raw_composite({1, 2}, true),
		raw_composite({3}, true),
		raw_composite({3}, true),
		raw_empty_simple(),
	}
	glyf_bytes, loca_bytes := raw_tables_from_glyphs(glyphs[:])
	tables := raw_outline_tables(t, glyf_bytes, loca_bytes)
	gvar_bytes := malformed_gvar_for_composites()
	gvar, gvar_err := font_read_read(Gvar, Font_Data{gvar_bytes})
	testing.expect(t, gvar_err == nil)
	// Reading has to fail for each of them, or this proves nothing.
	for gid in 0 ..< 3 {
		data, data_err, ok := gvar_glyph_variation_data(&gvar, font_types.Glyph_Id(gid))
		testing.expect(t, data_err == nil && ok)
		coords := [1]font_types.F2_Dot14{font_types.f2_dot14_from_f32(1.0)}
		deltas: [8]font_types.Point(font_types.Fixed)
		testing.expectf(
			t,
			!glyph_variation_data_composite_deltas(&data, coords[:], deltas[:]),
			"gid %d parsed when it should not",
			gid,
		)
	}
	coords := [1]font_types.F2_Dot14{font_types.f2_dot14_from_f32(1.0)}
	tables.gvar = Selected_Gvar(gvar)
	tables.coords = coords[:]
	outline: Owned_Raw
	defer owned_destroy(&outline)
	// Without the unconditional restore this returns `Insufficient_Memory`:
	// gid 2 starts from the base gid 1 failed to give back.
	_, err := owned_load_raw(&outline, &tables.outline_context, 0)
	testing.expect_value(t, err, Error.None)
}

// `Unscaled` does the same arithmetic `Outline_Scale26_Dot6` does at no
// size, without the round trip through 26.6, so the two agree exactly.
@(test)
port__tables__glyf__outline__load__tests__unscaled_matches_26dot6_without_a_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	for gid in ([4]u32{0, 1, 5, 7}) {
		fixed := build_fx(t, gid, outline_scale26_dot6_make(nil, 1000))
		raw := build_raw(t, gid)
		testing.expectf(t, slice.equal(raw.contours, fixed.contours), "gid %d", gid)
		testing.expectf(t, len(raw.points) == len(fixed.points), "gid %d", gid)
		for i in 0 ..< min(len(raw.points), len(fixed.points)) {
			r, f := raw.points[i], fixed.points[i]
			testing.expectf(t, r.x == i32(f.x) >> 6, "gid %d", gid)
			testing.expectf(t, r.y == i32(f.y) >> 6, "gid %d", gid)
		}
	}
}

// A composite contributes its components' points and contours.
@(test)
port__tables__glyf__outline__load__tests__composite_inherits_its_components :: proc(t: ^testing.T) {
	testkit.begin(t)
	scale := outline_scale26_dot6_make(nil, 1000)
	simple := build_fx(t, 1, scale).points
	// Glyph 5 references glyph 1 twice, at different offsets.
	built := build_fx(t, 5, scale)
	composite := built.points
	testing.expect_value(t, len(composite), len(simple) * 2)
	testing.expect_value(t, len(built.contours), 2)
	// The two copies are placed differently.
	testing.expect(t, composite[0] != composite[len(simple)])
}

// An empty glyph produces no points but still carries metrics.
@(test)
port__tables__glyf__outline__load__tests__empty_glyph_has_metrics_but_no_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, tables := stand_in_tables(t, VAZIRMATN)
	outline: Owned_Fx
	defer owned_destroy(&outline)
	out, err := owned_load_fx(&outline, &tables.outline_context, 0, 16.0)
	testing.expect(t, err == .None)
	testing.expect(t, len(out.points) == 0)
	testing.expect(t, len(out.contours) == 0)
	testing.expect(t, outline_ref_adjusted_advance_width(&out) != 0)
}

// Buffers smaller than `outline_plan_buffer_lengths` asks for are reported
// rather than overrun.
@(test)
port__tables__glyf__outline__load__tests__short_buffers_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, tables := stand_in_tables(t, COMPONENTS)
	plan, plan_err := outline_plan_make(&tables.outline_context, 1)
	testing.expect(t, plan_err == .None)
	scale := outline_scale26_dot6_make(nil, 1000)
	lengths := outline_plan_buffer_lengths(&plan, Outline_Scale26_Dot6)
	// Deliberately one point long, which is why this cannot use `Owned`:
	// that sizes its buffers to fit.
	points := make([]font_types.Point(font_types.F26_Dot6), 1, context.temp_allocator)
	flags := make([]Point_Flags, lengths.points, context.temp_allocator)
	contours := make([]u16, lengths.contours, context.temp_allocator)
	unscaled := make([]font_types.Point(i32), lengths.unscaled, context.temp_allocator)
	buffers := Buffers(font_types.F26_Dot6, font_types.Fixed) {
		points   = points,
		flags    = flags,
		contours = contours,
		unscaled = unscaled,
	}
	_, err := outline_plan_load(&plan, &tables.outline_context, &scale, buffers, nil)
	testing.expect_value(t, err, Error.Insufficient_Memory)
}

// Paths.

// Builds points and flags from `(x, y, kind)`, where kind is 'n' for an
// on-curve point, 'q' for a quadratic control and 'c' for a cubic.
Kind_Point :: struct {
	x, y: f32,
	kind: rune,
}

contour :: proc(points: []Kind_Point) -> (out_points: []font_types.Point(f32), out_flags: []Point_Flags) {
	out_points = make([]font_types.Point(f32), len(points), context.temp_allocator)
	out_flags = make([]Point_Flags, len(points), context.temp_allocator)
	for p, i in points {
		switch p.kind {
		case 'q':
			out_flags[i] = {}
		case 'c':
			out_flags[i] = {.Off_Curve_Cubic}
		case:
			out_flags[i] = {.On_Curve}
		}
		out_points[i] = {p.x, p.y}
	}
	return
}

// The path's SVG text, or `ok = false` when the points do not describe a path.
draw :: proc(points: []Kind_Point, contours: []u16, start: Path_Contour_Start) -> (text: string, ok: bool) {
	pts, flags := contour(points)
	pen := svg_sink_make()
	if !outline_to_path(pts, flags, contours, start, &pen.sink) {
		return "", false
	}
	return strings.to_string(pen.text), true
}

// Draws one four point contour in 26.6, with the second point on-curve unless
// `all_off_curve`.
draw_off_curve :: proc(
	t: ^testing.T,
	expected: string,
	start: Path_Contour_Start,
	all_off_curve: bool,
	loc := #caller_location,
) {
	pt :: proc(x, y: i32) -> font_types.Point(font_types.F26_Dot6) {
		return {font_types.F26_Dot6(x), font_types.F26_Dot6(y)}
	}
	flags := [4]Point_Flags{{}, {}, {}, {}}
	if !all_off_curve {
		flags[1] = {.On_Curve}
	}
	points := [4]font_types.Point(font_types.F26_Dot6){pt(640, 128), pt(256, 64), pt(640, 64), pt(128, 128)}
	pen := svg_sink_make()
	contours := [1]u16{3}
	testing.expect(t, outline_to_path(points[:], flags[:], contours[:], start, &pen.sink), loc = loc)
	testing.expect_value(t, strings.to_string(pen.text), expected, loc = loc)
}

// A contour of nothing but off-curve points starts at the midpoint between
// the first and last: [(640, 128) + (128, 128)] / 2 = (384, 128), which is
// (6.0, 2.0) once converted.
@(test)
port__tables__glyf__outline__path__tests__a_contour_of_off_curve_points_starts_between_its_ends_scanning_backward :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	draw_off_curve(
		t,
		"M6.0,2.0 Q10.0,2.0 7.0,1.5 Q4.0,1.0 7.0,1.0 Q10.0,1.0 6.0,1.5 Q2.0,2.0 6.0,2.0 Z",
		.Scan_Backward,
		true,
	)
}

@(test)
port__tables__glyf__outline__path__tests__a_contour_of_off_curve_points_starts_between_its_ends_scanning_forward :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	draw_off_curve(
		t,
		"M7.0,1.5 Q4.0,1.0 7.0,1.0 Q10.0,1.0 6.0,1.5 Q2.0,2.0 6.0,2.0 Q10.0,2.0 7.0,1.5 Z",
		.Scan_Forward,
		true,
	)
}

@(test)
port__tables__glyf__outline__path__tests__a_contour_beginning_off_curve_scans_backward_to_an_on_curve_point :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	draw_off_curve(t, "M6.0,2.0 Q10.0,2.0 4.0,1.0 Q10.0,1.0 6.0,1.5 Q2.0,2.0 6.0,2.0 Z", .Scan_Backward, false)
}

@(test)
port__tables__glyf__outline__path__tests__a_contour_beginning_off_curve_scans_forward_to_an_on_curve_point :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	draw_off_curve(t, "M4.0,1.0 Q10.0,1.0 6.0,1.5 Q2.0,2.0 6.0,2.0 Q10.0,2.0 4.0,1.0 Z", .Scan_Forward, false)
}

@(test)
port__tables__glyf__outline__path__tests__a_contour_of_on_curve_points_is_a_run_of_lines :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, ok := draw({{0.0, 0.0, 'n'}, {8.0, 0.0, 'n'}, {8.0, 8.0, 'n'}}, {2}, .Scan_Backward)
	testing.expect(t, ok)
	testing.expect_value(t, text, "M0.0,0.0 L8.0,0.0 L8.0,8.0 Z")
}

@(test)
port__tables__glyf__outline__path__tests__a_contour_beginning_off_curve_starts_where_the_caller_asks :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Nothing in the point stream says where such a contour begins, so the
	// two directions find different on-curve points to start from.
	points := [3]Kind_Point{{0.0, 0.0, 'q'}, {8.0, 0.0, 'n'}, {8.0, 8.0, 'n'}}
	backward, backward_ok := draw(points[:], {2}, .Scan_Backward)
	testing.expect(t, backward_ok)
	forward, forward_ok := draw(points[:], {2}, .Scan_Forward)
	testing.expect(t, forward_ok)
	testing.expectf(t, strings.has_prefix(backward, "M8.0,8.0"), "%s", backward)
	testing.expectf(t, strings.has_prefix(forward, "M8.0,0.0"), "%s", forward)
	testing.expect(t, backward != forward)
}

@(test)
port__tables__glyf__outline__path__tests__two_contours_are_drawn_in_turn :: proc(t: ^testing.T) {
	testkit.begin(t)
	drawn, ok := draw({{0.0, 0.0, 'n'}, {4.0, 0.0, 'n'}, {8.0, 8.0, 'n'}, {9.0, 9.0, 'n'}}, {1, 3}, .Scan_Backward)
	testing.expect(t, ok)
	testing.expect_value(t, drawn, "M0.0,0.0 L4.0,0.0 Z M8.0,8.0 L9.0,9.0 Z")
}

@(test)
port__tables__glyf__outline__path__tests__points_that_do_not_describe_a_path_are_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A cubic needs two controls before the point it bends toward, and a
	// contour cannot end past the points it was given.
	_, cubic_ok := draw({{0.0, 0.0, 'n'}, {4.0, 4.0, 'c'}, {8.0, 0.0, 'n'}}, {2}, .Scan_Backward)
	testing.expect(t, !cubic_ok)
	_, past_ok := draw({{0.0, 0.0, 'n'}, {8.0, 0.0, 'n'}}, {7}, .Scan_Backward)
	testing.expect(t, !past_ok)
}

@(test)
port__tables__glyf__outline__path__tests__a_flag_per_point_is_required :: proc(t: ^testing.T) {
	testkit.begin(t)
	points, _ := contour({{0.0, 0.0, 'n'}, {8.0, 0.0, 'n'}})
	pen := svg_sink_make()
	flags := [1]Point_Flags{{.On_Curve}}
	contours := [1]u16{1}
	testing.expect(t, !outline_to_path(points, flags[:], contours[:], .Scan_Backward, &pen.sink))
}

@(test)
port__tables__glyf__outline__path__tests__cubic_contours_can_start_with_controls :: proc(t: ^testing.T) {
	testkit.begin(t)
	for start in ([2]Path_Contour_Start{.Scan_Backward, .Scan_Forward}) {
		first, first_ok := draw({{0.0, 0.0, 'c'}, {80.0, 0.0, 'c'}, {80.0, 80.0, 'n'}}, {2}, start)
		testing.expect(t, first_ok)
		testing.expect_value(t, first, "M80.0,80.0 C0.0,0.0 80.0,0.0 80.0,80.0 Z")
		second, second_ok := draw({{0.0, 0.0, 'c'}, {80.0, 0.0, 'c'}, {80.0, 80.0, 'c'}, {0.0, 80.0, 'c'}}, {3}, start)
		testing.expect(t, second_ok)
		testing.expect_value(t, second, "M0.0,40.0 C0.0,0.0 80.0,0.0 80.0,40.0 C80.0,80.0 0.0,80.0 0.0,40.0 Z")
	}
}

@(test)
port__tables__glyf__outline__path__tests__cubic_flag_on_on_curve_points_is_allowed :: proc(t: ^testing.T) {
	testkit.begin(t)
	points, flags := contour({{0.0, 0.0, 'n'}, {10.0, 0.0, 'n'}, {10.0, 10.0, 'n'}})
	flags[0] = point_flags_from_bits(0x81)
	flags[1] = point_flags_from_bits(0x81)
	testing.expect(t, .On_Curve in flags[0])
	pen := svg_sink_make()
	contours := [1]u16{2}
	testing.expect(t, outline_to_path(points, flags, contours[:], .Scan_Backward, &pen.sink))
	testing.expect_value(t, strings.to_string(pen.text), "M0.0,0.0 L10.0,0.0 L10.0,10.0 Z")
	flags[0] ~= {.On_Curve}
	testing.expect(t, point_flags_is_off_curve_cubic(flags[0]))
}

@(test)
port__tables__glyf__outline__path__tests__invalid_cubic_runs_are_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	for kinds in ([5]string{"ccc", "cnc", "ccqn", "qccn", "ccnc"}) {
		points := make([dynamic]Kind_Point, context.temp_allocator)
		for kind in kinds {
			append(&points, Kind_Point{0.0, 0.0, kind})
		}
		for start in ([2]Path_Contour_Start{.Scan_Backward, .Scan_Forward}) {
			contours := [1]u16{u16(len(points) - 1)}
			_, ok := draw(points[:], contours[:], start)
			testing.expectf(t, !ok, "%s: %v", kinds, start)
		}
	}
}

// The doc example of `contour_to_path`: whatever the caller happens to
// hold, so long as points can be read out.
@(test)
port__tables__glyf__outline__path__contour_to_path_doc_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	My_Point :: struct {
		x, y:     f32,
		on_curve: bool,
		_more:    [8]u32,
	}
	contour := [3]My_Point {
		{x = 0.0, y = 0.0, on_curve = true},
		{x = 8.0, y = 0.0, on_curve = true},
		{x = 8.0, y = 8.0, on_curve = true},
	}
	pen := svg_sink_make()
	testing.expect(t, contour_to_path(contour[:], proc(p: ^My_Point) -> (font_types.Point(f32), Point_Flags) {
				flags := Point_Flags{.On_Curve} if p.on_curve else {}
				return {p.x, p.y}, flags
			}, .Scan_Backward, &pen.sink))
	testing.expect_value(t, strings.to_string(pen.text), "M0.0,0.0 L8.0,0.0 L8.0,8.0 Z")
}

// The plan.

@(test)
port__tables__glyf__outline__plan__tests__empty_glyph_has_only_phantom_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, tables := stand_in_tables(t, VAZIRMATN)
	// Glyph 0 in this font has no outline.
	plan, err := outline_plan_make(&tables.outline_context, 0)
	testing.expect(t, err == .None)
	_, has_data := plan.glyph_data.?
	testing.expect(t, !has_data)
	testing.expect_value(t, plan.num_points, u32(PHANTOM_POINT_COUNT))
	testing.expect_value(t, plan.num_contours, 0)
	testing.expect_value(t, plan.max_simple_points, 0)
	testing.expect_value(t, plan.max_component_delta_stack, 0)
	testing.expect(t, !plan.has_hinting)
}

@(test)
port__tables__glyf__outline__plan__tests__simple_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Glyph 1: one contour, four points.
	plan := info_for(t, 1)
	testing.expect_value(t, plan.num_points, 4 + u32(PHANTOM_POINT_COUNT))
	testing.expect_value(t, plan.num_contours, 1)
	testing.expect_value(t, plan.max_simple_points, 4 + u32(PHANTOM_POINT_COUNT))
	testing.expect_value(t, plan.max_hinted_composite_points, 0)
	testing.expect_value(t, plan.max_component_delta_stack, 0)
	testing.expect(t, !plan.has_hinting)
}

@(test)
port__tables__glyf__outline__plan__tests__simple_glyph_with_two_contours :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Glyph 0: two contours, eight points.
	plan := info_for(t, 0)
	testing.expect_value(t, plan.num_points, 8 + u32(PHANTOM_POINT_COUNT))
	testing.expect_value(t, plan.num_contours, 2)
	testing.expect_value(t, plan.max_simple_points, 8 + u32(PHANTOM_POINT_COUNT))
}

@(test)
port__tables__glyf__outline__plan__tests__composite_with_one_component :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Glyph 2 references glyph 1, so it inherits its points and contours.
	plan := info_for(t, 2)
	testing.expect_value(t, plan.num_points, 4 + u32(PHANTOM_POINT_COUNT))
	testing.expect_value(t, plan.num_contours, 1)
	testing.expect_value(t, plan.max_simple_points, 4 + u32(PHANTOM_POINT_COUNT))
	// One component plus the phantom points.
	testing.expect_value(t, plan.max_component_delta_stack, 1 + u32(PHANTOM_POINT_COUNT))
	// Nothing in this font is instructed.
	testing.expect_value(t, plan.max_hinted_composite_points, 0)
	testing.expect(t, !plan.has_hinting)
}

@(test)
port__tables__glyf__outline__plan__tests__composite_with_two_components :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Glyph 5 references glyph 1 twice.
	plan := info_for(t, 5)
	testing.expect_value(t, plan.num_points, 8 + u32(PHANTOM_POINT_COUNT))
	testing.expect_value(t, plan.num_contours, 2)
	// The largest single simple glyph is still glyph 1.
	testing.expect_value(t, plan.max_simple_points, 4 + u32(PHANTOM_POINT_COUNT))
	testing.expect_value(t, plan.max_component_delta_stack, 2 + u32(PHANTOM_POINT_COUNT))
}

// Nesting accumulates on the delta stack: each level contributes its own
// component count plus a set of phantom points.
@(test)
port__tables__glyf__outline__plan__tests__nested_composite_deepens_the_delta_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Glyph 7 references glyph 4, which references glyph 1.
	plan := info_for(t, 7)
	testing.expect_value(t, plan.num_points, 4 + u32(PHANTOM_POINT_COUNT))
	testing.expect_value(t, plan.num_contours, 1)
	// Two levels, each one component plus phantom points.
	testing.expect_value(t, plan.max_component_delta_stack, 2 * (1 + u32(PHANTOM_POINT_COUNT)))
}

@(test)
port__tables__glyf__outline__plan__tests__buffer_lengths_follow_the_walk :: proc(t: ^testing.T) {
	testkit.begin(t)
	plan := info_for(t, 5)

	// Static, at a scale that does not keep font units.
	plain := outline_plan_buffer_lengths(&plan, Outline_Scale_F32)
	testing.expect_value(t, plain.points, plan.num_points)
	testing.expect_value(t, plain.contours, plan.num_contours)
	testing.expect_value(t, plain.unscaled, 0)
	testing.expect_value(t, plain.deltas, 0)
	testing.expect_value(t, plain.iup, 0)
	testing.expect_value(t, plain.composite_deltas, 0)

	// A scale that keeps them sizes one more buffer, and nothing else.
	unscaled := outline_plan_buffer_lengths(&plan, Outline_Scale26_Dot6)
	testing.expect_value(t, unscaled.unscaled, plan.max_simple_points)
	testing.expect_value(t, unscaled.deltas, 0)

	// Variations size the three delta buffers. The plan settled that against
	// its context, so this is the same walk at a location.
	plan.applies_variations = true
	varied := outline_plan_buffer_lengths(&plan, Outline_Scale_F32)
	testing.expect_value(t, varied.unscaled, 0)
	testing.expect_value(t, varied.deltas, plan.max_simple_points)
	testing.expect_value(t, varied.iup, plan.max_simple_points)
	testing.expect_value(t, varied.composite_deltas, plan.max_component_delta_stack)
}

// The unscaled buffer has to hold whichever is larger: the biggest simple
// glyph, or the loaded points of an instructed composite.
@(test)
port__tables__glyf__outline__plan__tests__buffer_lengths_unscaled_takes_the_larger :: proc(t: ^testing.T) {
	testkit.begin(t)
	plan := Outline_Plan {
		max_simple_points           = 10,
		max_hinted_composite_points = 40,
	}
	testing.expect_value(t, outline_plan_buffer_lengths(&plan, Outline_Scale26_Dot6).unscaled, 40)
	plan.max_hinted_composite_points = 4
	testing.expect_value(t, outline_plan_buffer_lengths(&plan, Outline_Scale26_Dot6).unscaled, 10)
}

@(test)
port__tables__glyf__outline__plan__tests__detects_hinting :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, tables := stand_in_tables(t, COUSINE)
	hinted := 0
	for g in 0 ..< stand_in_num_glyphs(t, &font) {
		plan, err := outline_plan_make(&tables.outline_context, font_types.Glyph_Id(g))
		if err == .None && plan.has_hinting {
			hinted += 1
		}
	}
	testing.expect(t, hinted > 0, "expected some instructed glyphs")
}

// A composite that references itself recurses forever without the depth
// limit.
@(test)
port__tables__glyf__outline__plan__tests__self_referencing_composite_hits_the_recursion_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyphs := [1][]u8{raw_composite({0}, false)}
	glyf, loca := raw_tables_from_glyphs(glyphs[:])
	testing.expect_value(t, info_from_raw(t, glyf, loca, 0), Error.Limit_Exceeded)
}

// A chain of composites, each referencing the next, ending in a simple
// glyph. Depth is the number of composites.
recursion_chain :: proc(depth: int) -> (glyf: []u8, loca: []u8) {
	glyphs := make([dynamic][]u8, context.temp_allocator)
	for i in 0 ..< depth {
		next := [1]u16{u16(i + 1)}
		append(&glyphs, raw_composite(next[:], false))
	}
	append(&glyphs, raw_empty_simple())
	return raw_tables_from_glyphs(glyphs[:])
}

// A chain shorter than the limit is fine, and one past it is not.
@(test)
port__tables__glyf__outline__plan__tests__recursion_limit_boundary :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyf, loca := recursion_chain(MAX_RECURSION_DEPTH)
	testing.expect_value(t, info_from_raw(t, glyf, loca, 0), Error.None)
	glyf, loca = recursion_chain(MAX_RECURSION_DEPTH + 2)
	testing.expect_value(t, info_from_raw(t, glyf, loca, 0), Error.Limit_Exceeded)
}

// Fanning out wide stays shallow, so only the component limit catches it.
@(test)
port__tables__glyf__outline__plan__tests__wide_composite_hits_the_component_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	within := make([]u16, MAX_COMPOSITE_EDGES, context.temp_allocator)
	slice.fill(within, 1)
	glyphs := [2][]u8{raw_composite(within, false), raw_empty_simple()}
	glyf, loca := raw_tables_from_glyphs(glyphs[:])
	testing.expect_value(t, info_from_raw(t, glyf, loca, 0), Error.None)

	beyond := make([]u16, MAX_COMPOSITE_EDGES + 1, context.temp_allocator)
	slice.fill(beyond, 1)
	glyphs = [2][]u8{raw_composite(beyond, false), raw_empty_simple()}
	glyf, loca = raw_tables_from_glyphs(glyphs[:])
	testing.expect_value(t, info_from_raw(t, glyf, loca, 0), Error.Limit_Exceeded)
}

// A component pointing at an empty glyph is skipped rather than counted or
// treated as an error.
@(test)
port__tables__glyf__outline__plan__tests__empty_components_are_skipped :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Glyph 1 has a zero length loca entry, so it is empty.
	glyf := make([dynamic]u8, context.temp_allocator)
	loca := make([dynamic]u8, context.temp_allocator)
	root := raw_composite({1}, false)
	push_be32(&loca, 0)
	append(&glyf, ..root[:])
	// Both remaining offsets point at the end, giving glyph 1 no data.
	push_be32(&loca, u32(len(glyf)))
	push_be32(&loca, u32(len(glyf)))
	testing.expect_value(t, info_from_raw(t, glyf[:], loca[:], 0), Error.None)
}

// Plans, sizes and loads a glyph, as a caller would.
@(test)
port__tables__glyf__outline__plan__outline_plan__load_doc_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, tables := stand_in_tables(t, VAZIRMATN)
	plan, plan_err := outline_plan_make(&tables.outline_context, 1)
	testing.expect(t, plan_err == .None)

	// A static draw, and 26.6 keeps a font unit copy of the points.
	lengths := outline_plan_buffer_lengths(&plan, Outline_Scale26_Dot6)
	points := make([]font_types.Point(font_types.F26_Dot6), lengths.points, context.temp_allocator)
	flags := make([]Point_Flags, lengths.points, context.temp_allocator)
	contours := make([]u16, lengths.contours, context.temp_allocator)
	unscaled := make([]font_types.Point(i32), lengths.unscaled, context.temp_allocator)
	buffers := Buffers(font_types.F26_Dot6, font_types.Fixed) {
		points   = points,
		flags    = flags,
		contours = contours,
		unscaled = unscaled,
		// deltas, iup and composite_deltas are only needed when varying.
	}

	scale := outline_scale26_dot6_make(16.0, tables.units_per_em)
	outline, err := outline_plan_load(&plan, &tables.outline_context, &scale, buffers, nil)
	testing.expect(t, err == .None)
	testing.expect_value(t, len(outline.points), len(outline.flags))
}

// The scales.

// At no size `Outline_Scale26_Dot6` returns font units shifted left by six.
@(test)
port__tables__glyf__outline__scale__tests__unscaled_simple_glyph_is_font_units :: proc(t: ^testing.T) {
	testkit.begin(t)
	built := build_fx(t, 1, outline_scale26_dot6_make(nil, 1000))
	points, contours := built.points, built.contours
	testing.expect(t, slice.equal(contours, []u16{3}))
	testing.expect_value(t, len(points), 4)
	for point in points {
		testing.expect(t, i32(point.x) & 0x3F == 0, "expected whole font units")
	}
}

// True where the test font's glyph is a composite.
is_composite :: proc(t: ^testing.T, gid: u32) -> bool {
	_, tables := stand_in_tables(t, COMPONENTS)
	found, ok := outline_context_glyph(&tables.outline_context, font_types.Glyph_Id(gid))
	testing.expect(t, ok)
	glyph := loca_glyph_into_glyph(found).? or_return
	_, composite := glyph.(Composite_Glyph)
	return composite
}

// At no size the two modes agree exactly on a simple glyph, and within a font
// unit on a composite: 26.6 rounds a component's offset where floating point
// does not, which is FreeType and HarfBuzz respectively.
@(test)
port__tables__glyf__outline__scale__tests__modes_agree_without_a_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	for gid in ([4]u32{0, 1, 5, 7}) {
		slack := i32(is_composite(t, gid))
		fixed := build_fx(t, gid, outline_scale26_dot6_make(nil, 1000))
		float := build_f32(t, gid, outline_scale_f32_make(nil, 1000))
		testing.expectf(t, slice.equal(fixed.contours, float.contours), "gid %d", gid)
		testing.expectf(t, len(fixed.points) == len(float.points), "gid %d", gid)
		for i in 0 ..< min(len(fixed.points), len(float.points)) {
			a, b := fixed.points[i], float.points[i]
			testing.expectf(t, abs((i32(a.x) >> 6) - i32(b.x)) <= slack, "gid %d", gid)
			testing.expectf(t, abs((i32(a.y) >> 6) - i32(b.y)) <= slack, "gid %d", gid)
		}
	}
}

// Phantom points are scaled by their own scale procs, which the contour points
// never reach.
@(test)
port__tables__glyf__outline__scale__tests__modes_agree_on_phantom_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	for gid in ([4]u32{0, 1, 5, 7}) {
		fixed := build_fx(t, gid, outline_scale26_dot6_make(nil, 1000))
		float := build_f32(t, gid, outline_scale_f32_make(nil, 1000))
		for i in 0 ..< PHANTOM_POINT_COUNT {
			a, b := fixed.phantom[i], float.phantom[i]
			testing.expectf(t, i32(a.x) >> 6 == i32(b.x), "gid %d", gid)
			testing.expectf(t, i32(a.y) >> 6 == i32(b.y), "gid %d", gid)
		}
	}
}

// Every input to `outline_scale_component_offset` is bounded, so the
// arithmetic cannot overflow whatever the font says.
//
// An anchor offset is an `i16`. `Fixed_Transform` widens an `F2_Dot14` to at
// most two, so `hypot_fixed` of a pair is at most 2.75. `fixed_to_i32` is a
// shift by sixteen, so a delta contributes at most 2^15. The sum stays near
// 2^17; the measured worst case is 122,880, which `i32` clears by a factor of
// seventeen thousand. The bound is asserted so a later change that widens an
// input is caught here.
@(test)
port__tables__glyf__outline__scale__tests__component_offset_stays_far_inside_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	BOUND :: i32(1 << 18)
	extremes := [2]i16{min(i16), max(i16)}
	worst := i32(0)
	for x in extremes {
		for y in extremes {
			for basis in extremes {
				transform := Transform {
					xx = font_types.F2_Dot14(basis),
					yx = font_types.F2_Dot14(basis),
					xy = font_types.F2_Dot14(basis),
					yy = font_types.F2_Dot14(basis),
				}
				offset := font_types.Point(i32){i32(x), i32(y)}
				delta := font_types.Point(font_types.Fixed){font_types.Fixed(max(i32)), font_types.Fixed(min(i32))}
				for scale_offset in ([2]bool{false, true}) {
					unscaled := Unscaled{}
					raw := outline_scale_component_offset(
						&unscaled,
						offset,
						&transform,
						scale_offset,
						delta,
						Offset_Rounding{},
					)
					worst = max(worst, abs(raw.x), abs(raw.y))
					// The scaled modes run the same sum before scaling it.
					fx := outline_scale26_dot6_make(2048.0, 16)
					fixed := outline_scale_component_offset(
						&fx,
						offset,
						&transform,
						scale_offset,
						delta,
						Offset_Rounding{x = true, y = true},
					)
					testing.expect(t, abs(i32(fixed.x)) < max(i32) / 2)
					testing.expect(t, abs(i32(fixed.y)) < max(i32) / 2)
					fl := outline_scale_f32_make(2048.0, 16)
					float := outline_scale_component_offset(
						&fl,
						offset,
						&transform,
						scale_offset,
						font_types.Point(f32){f32(max(i16)), f32(min(i16))},
						Offset_Rounding{},
					)
					testing.expect(t, !math.is_inf(float.x) && !math.is_nan(float.x))
					testing.expect(t, !math.is_inf(float.y) && !math.is_nan(float.y))
				}
			}
		}
	}
	testing.expectf(t, worst < BOUND, "worst offset was %d", worst)
}

// Whether a size was asked for decides whether `outline_plan_load` hints, so
// this is checked directly rather than through its effect.
@(test)
port__tables__glyf__outline__scale__tests__a_scale_knows_whether_it_has_a_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := outline_scale26_dot6_make(nil, 1000)
	testing.expect(t, !outline_scale_is_scaled(&a))
	b := outline_scale26_dot6_make(16.0, 1000)
	testing.expect(t, outline_scale_is_scaled(&b))
	c := outline_scale_f32_make(nil, 1000)
	testing.expect(t, !outline_scale_is_scaled(&c))
	d := outline_scale_f32_make(16.0, 1000)
	testing.expect(t, outline_scale_is_scaled(&d))
	e := Unscaled{}
	testing.expect(t, !outline_scale_is_scaled(&e))
}

// `Unscaled` is measured against `glyf` itself rather than another scale, so
// a change that moved both is still caught.
@(test)
port__tables__glyf__outline__scale__tests__unscaled_output_is_the_glyf_coordinates :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, tables := stand_in_tables(t, COMPONENTS)
	found, ok := outline_context_glyph(&tables.outline_context, 1)
	testing.expect(t, ok)
	glyph, has_glyph := loca_glyph_into_glyph(found).?
	simple, is_simple := glyph.(Simple_Glyph)
	if !testing.expect(t, has_glyph && is_simple, "glyph 1 is simple") {
		return
	}
	raw := make([dynamic][2]i16, context.temp_allocator)
	points := simple_glyph_points(&simple)
	for point in simple_glyph_points_next(&points) {
		append(&raw, [2]i16{point.x, point.y})
	}
	built := build_raw(t, 1)
	testing.expect_value(t, len(built.points), len(raw))
	for i in 0 ..< min(len(built.points), len(raw)) {
		testing.expect_value(t, built.points[i], font_types.Point(i32){i32(raw[i][0]), i32(raw[i][1])})
	}
}

// `Unscaled` needs no separate font unit buffer, since its output already is
// one.
@(test)
port__tables__glyf__outline__scale__tests__unscaled_needs_no_second_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !outline_scale_needs_unscaled(Unscaled))
	_, tables := stand_in_tables(t, COMPONENTS)
	plan, err := outline_plan_make(&tables.outline_context, 1)
	testing.expect(t, err == .None)
	testing.expect_value(t, outline_plan_buffer_lengths(&plan, Unscaled).unscaled, 0)
}

// Scaling halves at half the size, for a composite as well as a simple glyph:
// a component's offset is scaled before it reaches points that are already
// scaled.
@(test)
port__tables__glyf__outline__scale__tests__scaling_is_proportional :: proc(t: ^testing.T) {
	testkit.begin(t)
	for gid in ([2]u32{1, 5}) {
		small := build_fx(t, gid, outline_scale26_dot6_make(16.0, 1000)).points
		large := build_fx(t, gid, outline_scale26_dot6_make(32.0, 1000)).points
		// Within a 26.6 unit of exactly double, and one more for a composite,
		// whose offset is rounded once at each size.
		slack := 1 + i32(is_composite(t, gid))
		for i in 0 ..< min(len(small), len(large)) {
			s, l := small[i], large[i]
			testing.expectf(t, abs(i32(l.x) - 2 * i32(s.x)) <= slack, "gid %d", gid)
			testing.expectf(t, abs(i32(l.y) - 2 * i32(s.y)) <= slack, "gid %d", gid)
		}
	}
}

// Golden tests.

// The variable macOS fonts with a gvar table (gvar-01's list), used only
// when their SHA-256 matches.
@(rodata)
extra_fonts := [?]Golden_Entry {
	{
		name = "system-sfarmenian.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/SFArmenian.ttf",
		sha256 = "0be96891f71de37d0bf3d0504c613ad852d0c04d9638dc7ba90f86a670d73904",
	},
	{
		name = "system-notosansnagmundari.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/NotoSansNagMundari-Regular.ttf",
		sha256 = "94789e3ed944ce32f1757e23df8ae3bd4d4d3c46539e8f986b02a5f8fe5954fc",
	},
	{
		name = "system-skia.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Skia.ttf",
		sha256 = "2b7486d3a830ce4b1e352717074383c686a5fe42c8721207b68fb3fdfe92b0db",
	},
}

// The fonts, in the golden's order.
@(rodata)
stand_in_fonts := [?]string {
	"standin-glyf-components.ttf",
	"standin-vazirmatn-var.ttf",
	"standin-cousine-hint-subset.ttf",
	"standin-outlines-extended.ttf",
	"standin-outlines-extended-metrics.ttf",
}

// Glyphs dumped from the start of each font; the last glyph and the one past
// it are dumped too when the font has more.
MAX_GLYPHS :: u32(120)
// Glyphs whose configuration lines are written out; the rest are folded into
// an FNV-1a 64 of the line.
FULL_GLYPHS :: u32(6)

fnv1a64 :: proc(bytes_: []u8) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x100000001b3
	}
	return h
}

// A coordinate as golden files write it: 26.6 and font units as integers,
// floats as their bits.
coord_text_f26_dot6 :: proc(b: ^strings.Builder, v: font_types.F26_Dot6) {
	fmt.sbprintf(b, "%d", i32(v))
}
coord_text_i32 :: proc(b: ^strings.Builder, v: i32) {
	fmt.sbprintf(b, "%d", v)
}
coord_text :: proc {
	coord_text_f26_dot6,
	golden_f32,
	coord_text_i32,
}

points_text :: proc(b: ^strings.Builder, points: []font_types.Point($C)) {
	for p, i in points {
		if i > 0 {
			strings.write_byte(b, ';')
		}
		coord_text(b, p.x)
		strings.write_byte(b, ',')
		coord_text(b, p.y)
	}
}

flags_text :: proc(b: ^strings.Builder, flags: []Point_Flags) {
	for f in flags {
		fmt.sbprintf(b, "%02x", transmute(u8)f)
	}
}

u16s_text :: proc(b: ^strings.Builder, values: []u16) {
	for v, i in values {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprintf(b, "%d", v)
	}
}

// Records path commands with the bits of each value.
Recorder :: struct {
	sink: Path_Sink,
	text: strings.Builder,
}

recorder_cmd :: proc(sink: ^Path_Sink, c_: u8, values: ..f32) {
	self := container_of(sink, Recorder, "sink")
	if strings.builder_len(self.text) > 0 {
		strings.write_byte(&self.text, ' ')
	}
	strings.write_byte(&self.text, c_)
	for v, i in values {
		if i > 0 {
			strings.write_byte(&self.text, ',')
		}
		golden_f32(&self.text, v)
	}
}

@(rodata)
recorder_vtable := Path_Sink_VTable {
	move_to = proc(sink: ^Path_Sink, x, y: f32) {
		recorder_cmd(sink, 'M', x, y)
	},
	line_to = proc(sink: ^Path_Sink, x, y: f32) {
		recorder_cmd(sink, 'L', x, y)
	},
	quad_to = proc(sink: ^Path_Sink, cx0, cy0, x, y: f32) {
		recorder_cmd(sink, 'Q', cx0, cy0, x, y)
	},
	curve_to = proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		recorder_cmd(sink, 'C', cx0, cy0, cx1, cy1, x, y)
	},
	close = proc(sink: ^Path_Sink) {
		recorder_cmd(sink, 'Z')
	},
}

// A hinter that records each zone, moves every zone point right by one unit,
// and fails glyphs whose id ends in 10 modulo 11.
Golden_Hinter :: struct {
	hinter:                 Hinter(font_types.F26_Dot6),
	backward_compatibility: bool,
	round_x:                bool,
	log:                    strings.Builder,
}

@(rodata)
golden_hinter_vtable := Hinter_VTable(font_types.F26_Dot6) {
	backward_compatibility = proc(hinter: ^Hinter(font_types.F26_Dot6)) -> bool {
		return container_of(hinter, Golden_Hinter, "hinter").backward_compatibility
	},
	round_composite_x_offset = proc(hinter: ^Hinter(font_types.F26_Dot6)) -> bool {
		return container_of(hinter, Golden_Hinter, "hinter").round_x
	},
	hint = proc(hinter: ^Hinter(font_types.F26_Dot6), zone: ^Glyph_Zone(font_types.F26_Dot6)) -> Maybe(Hint_Error) {
		self := container_of(hinter, Golden_Hinter, "hinter")
		b := &self.log
		fmt.sbprintf(
			b,
			"[g%d b%d:%016x c%d pts=",
			u32(zone.glyph),
			len(zone.bytecode),
			fnv1a64(zone.bytecode),
			u8(zone.is_composite),
		)
		points_text(b, zone.points)
		strings.write_string(b, " un=")
		points_text(b, zone.unscaled)
		strings.write_string(b, " fl=")
		flags_text(b, zone.flags)
		strings.write_string(b, " ct=")
		u16s_text(b, zone.contours)
		strings.write_string(b, " ph=")
		points_text(b, zone.phantom[:])
		fmt.sbprintf(b, " co%d]", len(zone.coords))
		for &p in zone.points {
			p.x = p.x + font_types.F26_Dot6(1)
		}
		if u32(zone.glyph) % 11 == 10 {
			return Hint_Error {
				program = .Glyph,
				glyph_id = zone.glyph,
				pc = 0,
				opcode = nil,
				kind = Hint_Error_Kind_Invalid_Jump{},
			}
		}
		return nil
	},
}

lengths_text :: proc(b: ^strings.Builder, l: ^Buffer_Lengths, packed: int) {
	fmt.sbprintf(
		b,
		"len=%d,%d,%d,%d,%d,%d packed=%d",
		l.points,
		l.contours,
		l.unscaled,
		l.deltas,
		l.iup,
		l.composite_deltas,
		packed,
	)
}

// One configuration's load: the outline, or the load's error.
load_text :: proc(
	b: ^strings.Builder,
	plan: ^Outline_Plan,
	tables: ^Outline_Tables,
	scale: ^$S,
	$C, $D: typeid,
	hinter: ^Hinter(C),
	path: Maybe(Path_Contour_Start),
) where (S == Outline_Scale26_Dot6 && C == font_types.F26_Dot6 && D == font_types.Fixed) ||
	(S == Outline_Scale_F32 && C == f32 && D == f32) ||
	(S == Unscaled && C == i32 && D == font_types.Fixed) {
	lengths := outline_plan_buffer_lengths(plan, S)
	packed := buffer_lengths_packed_len(&lengths, S)
	lengths_text(b, &lengths, packed)
	block := make([]u8, packed)
	defer delete(block)
	buffers, buffers_err := buffers_from_bytes(C, D, block, &lengths)
	if buffers_err != .None {
		strings.write_string(b, " buffers error ")
		error_format(b, buffers_err)
		return
	}
	outline, err := outline_plan_load(plan, &tables.outline_context, scale, buffers, hinter)
	if err != .None {
		strings.write_string(b, " error ")
		error_format(b, err)
		return
	}
	fmt.sbprintf(b, " n=%d c=%d pts=", len(outline.points), len(outline.contours))
	points_text(b, outline.points)
	strings.write_string(b, " fl=")
	flags_text(b, outline.flags)
	strings.write_string(b, " ct=")
	u16s_text(b, outline.contours)
	strings.write_string(b, " ph=")
	points_text(b, outline.phantom[:])
	strings.write_string(b, " lsb=")
	coord_text(b, outline_ref_adjusted_lsb(&outline))
	strings.write_string(b, " adv=")
	coord_text(b, outline_ref_adjusted_advance_width(&outline))
	if start, has_path := path.?; has_path {
		rec := Recorder {
			sink = {vtable = &recorder_vtable},
			text = strings.builder_make(context.temp_allocator),
		}
		ok := outline_ref_to_path(&outline, start, &rec.sink)
		fmt.sbprintf(b, " path=%s:%s", "ok" if ok else "bad", strings.to_string(rec.text))
	}
}

// `load_text` for the hinted configurations.
hinted_text :: proc(
	b: ^strings.Builder,
	plan: ^Outline_Plan,
	tables: ^Outline_Tables,
	ppem: f32,
	backward_compatibility: bool,
	round_x: bool,
) {
	scale := outline_scale26_dot6_make(ppem, tables.units_per_em)
	hinter := Golden_Hinter {
		hinter = {vtable = &golden_hinter_vtable},
		backward_compatibility = backward_compatibility,
		round_x = round_x,
		log = strings.builder_make(context.temp_allocator),
	}
	load_text(
		b,
		plan,
		tables,
		&scale,
		font_types.F26_Dot6,
		font_types.Fixed,
		&hinter.hinter,
		Path_Contour_Start.Scan_Backward,
	)
	fmt.sbprintf(b, " zones=%s", strings.to_string(hinter.log))
}

glyph_lines :: proc(d: ^Golden_Dump, tables: ^Outline_Tables, gid: u32) {
	golden_line(d, "glyph %d", gid)
	plan, plan_err := outline_plan_make(&tables.outline_context, font_types.Glyph_Id(gid))
	if plan_err != .None {
		b := strings.builder_make(context.temp_allocator)
		error_format(&b, plan_err)
		golden_line(d, " plan error %s", strings.to_string(b))
		return
	}
	plan_text := strings.builder_make(context.temp_allocator)
	outline_plan_debug_format(&plan_text, &plan)
	golden_line(d, " plan %s", strings.to_string(plan_text))
	upem := tables.units_per_em
	NAMES :: [9]string{"fx-none", "fx-12", "fx-24", "f32-none", "f32-12", "f32-24", "raw", "hint-a-12", "hint-b-24"}
	for name, i in NAMES {
		b := strings.builder_make(context.temp_allocator)
		switch i {
		case 0:
			s := outline_scale26_dot6_make(nil, upem)
			load_text(
				&b,
				&plan,
				tables,
				&s,
				font_types.F26_Dot6,
				font_types.Fixed,
				nil,
				Path_Contour_Start.Scan_Backward,
			)
		case 1:
			s := outline_scale26_dot6_make(12.0, upem)
			load_text(&b, &plan, tables, &s, font_types.F26_Dot6, font_types.Fixed, nil, nil)
		case 2:
			s := outline_scale26_dot6_make(24.0, upem)
			load_text(
				&b,
				&plan,
				tables,
				&s,
				font_types.F26_Dot6,
				font_types.Fixed,
				nil,
				Path_Contour_Start.Scan_Backward,
			)
		case 3:
			s := outline_scale_f32_make(nil, upem)
			load_text(&b, &plan, tables, &s, f32, f32, nil, nil)
		case 4:
			s := outline_scale_f32_make(12.0, upem)
			load_text(&b, &plan, tables, &s, f32, f32, nil, nil)
		case 5:
			s := outline_scale_f32_make(24.0, upem)
			load_text(&b, &plan, tables, &s, f32, f32, nil, Path_Contour_Start.Scan_Forward)
		case 6:
			s := Unscaled{}
			load_text(&b, &plan, tables, &s, i32, font_types.Fixed, nil, Path_Contour_Start.Scan_Backward)
		case 7:
			hinted_text(&b, &plan, tables, 12.0, true, false)
		case 8:
			hinted_text(&b, &plan, tables, 24.0, false, true)
		}
		text := strings.to_string(b)
		if gid < FULL_GLYPHS {
			golden_line(d, " %s %s", name, text)
		} else {
			golden_line(d, " %s fnv=%016x", name, fnv1a64(transmute([]u8)text))
		}
	}
}

err_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

// The tables that an `Outline_Tables` reads.
dump_member :: proc(d: ^Golden_Dump, font: ^Font_Ref) {
	tables, err := stand_in_outline_tables_make(font)
	if err != nil {
		golden_line(d, "tables error %s", err_text(err))
		return
	}
	axes := u16(0)
	if gvar, ok := &tables.gvar.?; ok {
		axes = selected_gvar_axis_count(gvar)
	}
	_, has_gvar := tables.gvar.?
	_, has_hmtx := tables.hmtx.?
	_, has_os2 := tables.os2.?
	_, has_hvar := tables.hvar.?
	count := u32(loca_len(&tables.loca))
	golden_line(
		d,
		"tables upem=%d gvar=%d hmtx=%d os2=%d hvar=%d glyphs=%d axes=%d",
		tables.units_per_em,
		u8(has_gvar),
		u8(has_hmtx),
		u8(has_os2),
		u8(has_hvar),
		count,
		axes,
	)
	gids := make([dynamic]u32, context.temp_allocator)
	for gid in 0 ..< min(count, MAX_GLYPHS) {
		append(&gids, gid)
	}
	if count > MAX_GLYPHS {
		append(&gids, count - 1)
	}
	append(&gids, count)
	Location :: struct {
		name:         string,
		value:        f32,
		with_scalars: bool,
	}
	locations := make([dynamic]Location, context.temp_allocator)
	append(&locations, Location{name = "default"})
	if has_gvar && axes > 0 {
		append(&locations, Location{"-1", -1.0, false}, Location{"0.3", 0.3, true}, Location{"1", 1.0, false})
	}
	for location, i in locations {
		coords: []font_types.F2_Dot14
		if i > 0 {
			coords = make([]font_types.F2_Dot14, int(axes), context.temp_allocator)
			slice.fill(coords, font_types.f2_dot14_from_f32(location.value))
		}
		scalars: []font_types.Fixed
		if location.with_scalars {
			gvar := &tables.gvar.?
			scalars = make([]font_types.Fixed, int(selected_gvar_shared_tuple_count(gvar)), context.temp_allocator)
			written := selected_gvar_compute_scalars(gvar, coords, scalars)
			golden_line(d, "loc %s scalars=%d", location.name, written)
		} else {
			golden_line(d, "loc %s", location.name)
		}
		at := outline_tables_at(tables, coords, scalars)
		for gid in gids {
			glyph_lines(d, &at, gid)
		}
	}
}

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	file, err := file_make(data)
	if err != nil {
		golden_line(d, "file error %s", err_text(err))
		return
	}
	switch &f in file {
	case Font_Ref:
		golden_line(d, "member 0")
		dump_member(d, &f)
	case Collection:
		for i in 0 ..< collection_len(&f) {
			font, font_err := collection_get(&f, i)
			if font_err != nil {
				golden_line(d, "member %d error %s", i, err_text(font_err))
			} else {
				golden_line(d, "member %d", i)
				dump_member(d, &font)
			}
		}
	}
}

@(test)
port__tables__glyf__outline__goldens_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for name in stand_in_fonts {
		data := read_stand_in(t, name)
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("glyf-outline-01/%s.outline.txt", name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		free_all(context.temp_allocator)
	}
	entries := make([dynamic]Golden_Entry, context.allocator)
	defer delete(entries)
	append(&entries, ..golden_corpus[:])
	append(&entries, ..extra_fonts[:])
	for entry in entries {
		data := golden_read(t, entry) or_continue
		defer delete(data)
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("glyf-outline-01/%s.outline.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		free_all(context.temp_allocator)
	}
}
