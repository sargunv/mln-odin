#+test
#+private file
package mln_third_party_skrifa

// The tests read their font through a `Font_Context`, or through a
// `Coords_Context` to give coordinates to a font without axes.

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

NOTOSERIF_AUTOHINT_SHAPING :: "testdata/fonts/notoserif_autohint_shaping.ttf"

// The bytes of `path`, relative to the package; free them with `delete`.
read_file :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(rel)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// A font of testdata and its bytes. Destroy with `test_font_destroy`; borrow
// `font` only once this has its final address.
Test_Font :: struct {
	font: read_fonts.Font, // Owned.
	data: []u8, // Owned.
}

// Fails the test if `rel` holds no font.
test_font :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (self: Test_Font, ok: bool) {
	self.data = read_file(t, rel, loc) or_return
	self.font, ok = read_fonts.font_make(read_fonts.source_from_blob(read_fonts.Blob(self.data)), 0)
	testing.expectf(t, ok, "%s: no font", rel, loc = loc)
	if !ok {
		delete(self.data)
		return {}, false
	}
	return self, true
}

test_font_destroy :: proc(self: ^Test_Font) {
	read_fonts.font_destroy(&self.font)
	delete(self.data)
	self^ = {}
}

// A context that reads a font as `inner` does, at coordinates of its own. It
// has only what a `Shaper` calls.
Coords_Context :: struct {
	autohint_context: Autohint_Context,
	inner:            ^Font_Context, // Borrowed: valid while the context is.
	coords:           []font_types.F2_Dot14, // Borrowed: valid while the context is.
}

coords_context_make :: proc(inner: ^Font_Context, coords: []font_types.F2_Dot14) -> Coords_Context {
	return {autohint_context = {vtable = &coords_context_vtable}, inner = inner, coords = coords}
}

@(rodata)
coords_context_vtable := Autohint_Context_VTable {
	coords = proc(cx: ^Autohint_Context) -> []font_types.F2_Dot14 {
		return container_of(cx, Coords_Context, "autohint_context").coords
	},
	map_ = proc(cx: ^Autohint_Context, ch: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
		self := container_of(cx, Coords_Context, "autohint_context")
		return autohint_context_map(&self.inner.autohint_context, ch)
	},
	gsub = proc(cx: ^Autohint_Context) -> (table: read_fonts.Gsub, ok: bool) {
		self := container_of(cx, Coords_Context, "autohint_context")
		return autohint_context_gsub(&self.inner.autohint_context)
	},
	gdef = proc(cx: ^Autohint_Context) -> (table: read_fonts.Gdef, ok: bool) {
		self := container_of(cx, Coords_Context, "autohint_context")
		return autohint_context_gdef(&self.inner.autohint_context)
	},
}

gsub_of :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> read_fonts.Gsub {
	gsub, err := read_fonts.font_read_read(read_fonts.Gsub, read_fonts.Font_Data{data})
	testing.expect(t, err == nil, "not a GSUB table", loc = loc)
	return gsub
}

lookup_list_of :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> read_fonts.Substitution_Lookup_List {
	list, err := read_fonts.font_read_read(read_fonts.Original_Substitution_Lookup_List, read_fonts.Font_Data{data})
	testing.expect(t, err == nil, "not a lookup list", loc = loc)
	return list
}

// Appends `values` as big-endian words.
append_words :: proc(data: ^[dynamic]u8, values: ..u16) {
	for value in values {
		append(data, u8(value >> 8), u8(value))
	}
}

// Checks the lookups of feature 0.
expect_lookups :: proc(t: ^testing.T, shaper: ^Shaper, all_locations: bool, expected: []u16, loc := #caller_location) {
	lookups, ok := shaper_lookup_indices(shaper, 0, all_locations)
	defer delete(lookups)
	testing.expect(t, ok, "no lookups", loc = loc)
	testing.expectf(t, slice.equal(lookups[:], expected), "got %v, expected %v", lookups[:], expected, loc = loc)
}

@(test)
port__outline__autohint__shape__tests__single_subst1_keeps_high_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, single_subst1(0x10005, 1), 0x10006)
	testing.expect_value(t, single_subst1(0x1FFFF, 1), 0x10000)
	testing.expect_value(t, single_subst1(5, -6), 0xFFFF)
}

@(test)
port__outline__autohint__shape__tests__feature_lookups_follow_lookup_list_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	// GSUB 1.0 with one feature listing lookups 1, 0 and 1.
	data := make([dynamic]u8)
	defer delete(data)
	append_words(&data, 1, 0, 0, 10, 0, 1, 0x6332, 0x7363, 8, 0, 3, 1, 0)
	append_words(&data, 1)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	shaper := shaper_make(&cx.autohint_context, .Best_Effort)
	shaper.gsub = gsub_of(t, data[:])
	expect_lookups(t, &shaper, false, {0, 1})
	expect_lookups(t, &shaper, true, {0, 1})
}

@(test)
port__outline__autohint__shape__tests__sort_and_dedup_lookups :: proc(t: ^testing.T) {
	testkit.begin(t)
	lookups := slice.clone_to_dynamic([]u16{300, 2, 65535, 2, 0, 300, 64, 63})
	defer delete(lookups)
	sort_and_dedup(&lookups)
	testing.expectf(t, slice.equal(lookups[:], []u16{0, 2, 63, 64, 300, 65535}), "%v", lookups[:])
	empty := make([dynamic]u16)
	defer delete(empty)
	sort_and_dedup(&empty)
	testing.expect_value(t, len(empty), 0)
}

@(test)
port__outline__autohint__shape__tests__small_caps_subst :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	shaper := shaper_make(&cx.autohint_context, .Best_Effort)
	style := &style_classes[STYLE_CLASS_LATN_C2SC]
	cluster_shaper := shaper_cluster_shaper(&shaper, style)
	defer cluster_shaper_destroy(&cluster_shaper)
	cluster := make(Shaped_Cluster)
	defer delete(cluster)
	cluster_shaper_shape(&cluster_shaper, "H", &cluster)
	if !testing.expect_value(t, len(cluster), 1) do return
	// from ttx, gid 8 is small caps "H"
	testing.expect_value(t, cluster[0].id, font_types.Glyph_Id(8))
}

@(test)
port__outline__autohint__shape__tests__small_caps_nominal :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	shaper := shaper_make(&cx.autohint_context, .Nominal)
	style := &style_classes[STYLE_CLASS_LATN_C2SC]
	cluster_shaper := shaper_cluster_shaper(&shaper, style)
	defer cluster_shaper_destroy(&cluster_shaper)
	cluster := make(Shaped_Cluster)
	defer delete(cluster)
	cluster_shaper_shape(&cluster_shaper, "H", &cluster)
	if !testing.expect_value(t, len(cluster), 1) do return
	// from ttx, gid 1 is "H"
	testing.expect_value(t, cluster[0].id, font_types.Glyph_Id(1))
}

// Free with `delete`.
conditional_gsub :: proc(add_defaults, alternate, conditional: bool) -> []u8 {
	offset16 :: proc(data: []u8, pos: int, value: int) {
		data[pos] = u8(value >> 8)
		data[pos + 1] = u8(value)
	}
	offset32 :: proc(data: []u8, pos: int, value: int) {
		offset16(data, pos, value >> 16)
		offset16(data, pos + 2, value)
	}
	data := make([dynamic]u8)
	append_words(&data, 1, 1, 14, 0, 0, 0, 0)
	// Latin default language system with one c2sc feature.
	append_words(&data, 1, 0x6c61, 0x746e, 8, 4, 0, 0, 0xffff, 1, 0)
	offset16(data[:], 6, len(data))
	append_words(&data, 1, 0x6332, 0x7363, 8, 0, 1, 0)
	offset16(data[:], 8, len(data))
	// Lookup 0: H -> gid 8; lookup 1: H -> gid 9.
	append_words(&data, 2, 6, 28)
	for output in ([?]u16{8, 9}) {
		append_words(&data, 1, 0, 1, 8, 2, 8, 1, output, 1, 1, 1)
	}
	fv := len(data)
	offset32(data[:], 10, fv)
	append_words(&data, 1, 1, 0, u16(alternate))
	if alternate {
		// Universal feature variation; substitute lookup 1 for lookup 0.
		append_words(&data, 0, 0, 0, 0)
	}
	append_words(&data, 0, 1, 0, 0, 0)
	record := len(data) - 6
	fl := len(data)
	offset32(data[:], record + 2, fl - fv)
	append_words(&data, 1, 0, u16(add_defaults), 0, 1, 0, 0, 0, 0)
	list := len(data)
	offset32(data[:], fl + 14, list - fl)
	append_words(&data, 2, 1, 1) // Duplicate indices must be deduplicated.
	if conditional {
		condition := len(data)
		offset32(data[:], fl + 10, condition - fl)
		append_words(&data, 1, 0, 0x1000, 0x4000) // Axis 0 in [0.25, 1].
	}
	if alternate {
		substitution := len(data)
		offset32(data[:], fv + 12, substitution - fv)
		append_words(&data, 1, 0, 1, 0, 0, 12, 0, 1, 1)
	}
	return data[:]
}

@(test)
port__outline__autohint__shape__tests__conditional_lookups_shape_metrics_at_current_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	font_context := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	style := &style_classes[STYLE_CLASS_LATN_C2SC]
	for add_defaults in ([?]bool{false, true}) {
		for alternate in ([?]bool{false, true}) {
			for conditional in ([?]bool{false, true}) {
				data := conditional_gsub(add_defaults, alternate, conditional)
				defer delete(data, context.allocator)
				for coord in ([?]f32{0.0, 0.5}) {
					coords := [?]font_types.F2_Dot14{font_types.f2_dot14_from_f32(coord)}
					// Empty and explicitly zero coordinates select the same lookups.
					for coords in ([?][]font_types.F2_Dot14{coords[:], nil if coord == 0.0 else coords[:]}) {
						cx := coords_context_make(&font_context, coords)
						shaper := shaper_make(&cx.autohint_context, .Best_Effort)
						shaper.gsub = gsub_of(t, data)
						expected := make([dynamic]u16)
						defer delete(expected)
						if add_defaults {
							append(&expected, u16(alternate))
						}
						if !conditional || coord >= 0.25 {
							append(&expected, 1)
						}
						slice.sort(expected[:])
						resize(&expected, len(slice.unique(expected[:])))
						expect_lookups(t, &shaper, false, expected[:])
						expect_lookups(t, &shaper, true, {0, 1})
						cluster := make(Shaped_Cluster)
						defer delete(cluster)
						cluster_shaper := shaper_cluster_shaper(&shaper, style)
						defer cluster_shaper_destroy(&cluster_shaper)
						cluster_shaper_shape(&cluster_shaper, "H", &cluster)
						// The first glyph is that of the first lookup, if there
						// is one.
						output: Maybe(font_types.Glyph_Id)
						if len(expected) > 0 {
							output = font_types.Glyph_Id(8 + u32(expected[0]))
						}
						first: Maybe(font_types.Glyph_Id)
						if len(cluster) > 0 {
							first = cluster[0].id
						}
						testing.expect_value(t, first, output)
					}
				}
			}
		}
	}
}

@(test)
port__outline__autohint__shape__tests__feature_variation_work_is_bounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	RECORDS :: 100
	LOOKUPS :: 1000
	// Header, then a feature list with one empty feature.
	data := make([dynamic]u8)
	defer delete(data)
	append_words(&data, 1, 1, 0, 14, 0, 0, 30)
	append_words(&data, 1, 0x6332, 0x7363, 8, 0, 0)
	testing.expect_value(t, len(data), 26)
	append_words(&data, 0, 0)
	// Feature variations: each record has its own substitution table,
	// whose alternate feature repeats the record's index.
	fv := len(data)
	append_words(&data, 1, 0, 0, RECORDS)
	tables := 8 + RECORDS * 8
	table_len := 16 + LOOKUPS * 2
	for i in 0 ..< RECORDS {
		offset := u32(tables + i * table_len)
		append_words(&data, 0, 0)
		append_words(&data, u16(offset >> 16), u16(offset))
	}
	for i in 0 ..< u16(RECORDS) {
		append_words(&data, 1, 0, 1, 0, 0, 12, 0, LOOKUPS)
		for _ in 0 ..< LOOKUPS {
			append_words(&data, i)
		}
	}
	testing.expect_value(t, len(data), fv + tables + RECORDS * table_len)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	shaper := shaper_make(&cx.autohint_context, .Best_Effort)
	shaper.gsub = gsub_of(t, data[:])
	per_record := 1 + LOOKUPS
	expected := MAX_FEATURE_VARIATION_WORK / per_record
	testing.expect(t, expected < RECORDS)
	expected_lookups := make([dynamic]u16)
	defer delete(expected_lookups)
	for i in 0 ..< u16(expected) {
		append(&expected_lookups, i)
	}
	expect_lookups(t, &shaper, true, expected_lookups[:])
}

@(test)
port__outline__autohint__shape__tests__conditional_coverage_includes_outputs_from_all_locations :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	data := conditional_gsub(false, false, true)
	defer delete(data, context.allocator)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	shaper := shaper_make(&cx.autohint_context, .Best_Effort)
	shaper.gsub = gsub_of(t, data)
	style := &style_classes[STYLE_CLASS_LATN_C2SC]
	styles: [10]Glyph_Style
	slice.fill(styles[:], GLYPH_STYLE_DEFAULT)
	visited: [1]u8
	visited_set := Visited_Lookup_Set(visited[:])
	testing.expect(t, shaper_compute_coverage(&shaper, style, .Script, styles[:], &visited_set))
	for glyph in ([?]int{8, 9}) {
		index, ok := glyph_style_style_index(styles[glyph])
		testing.expect(t, ok)
		testing.expect_value(t, index, u16(style.index))
	}
}

@(test)
port__outline__autohint__shape__tests__extended_single_substitutions_preserve_and_wrap_24bit_ids :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	shaper := shaper_make(&cx.autohint_context, .Best_Effort)
	style := &style_classes[STYLE_CLASS_LATN_C2SC]
	Case :: struct {
		subtable: []u8,
		expected: u32,
	}
	cases := [?]Case {
		// SingleSubst3: gid 65536 plus -65537 wraps to 0xFFFFFF.
		{{0, 3, 0, 0, 0, 9, 0xFE, 0xFF, 0xFF}, 0xFFFFFF},
		// SingleSubst4: one explicit 24-bit replacement.
		{{0, 4, 0, 0, 0, 12, 0, 0, 1, 0x12, 0x34, 0x56}, 0x123456},
	}
	for c in cases {
		// LookupList with a single type-1 lookup and one subtable.
		data := slice.clone_to_dynamic([]u8{0, 1, 0, 4, 0, 1, 0, 0, 0, 1, 0, 8})
		defer delete(data)
		append(&data, ..c.subtable)
		append(&data, 0, 3, 0, 0, 1, 1, 0, 0) // Coverage3: gid 65536
		cluster_shaper := shaper_cluster_shaper(&shaper, style)
		defer cluster_shaper_destroy(&cluster_shaper)
		cluster_shaper.lookup_list = lookup_list_of(t, data[:])
		cluster := make(Shaped_Cluster)
		defer delete(cluster)
		append(&cluster, Shaped_Glyph{id = font_types.Glyph_Id(65536), y_offset = 0})
		testing.expect(t, cluster_shaper_apply_lookup(&cluster_shaper, 0, &cluster, 0, 0))
		testing.expect_value(t, cluster[0].id, font_types.Glyph_Id(c.expected))
	}
}

@(test)
port__outline__autohint__shape__tests__exceed_max_depth :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	shaper := shaper_make(&cx.autohint_context, .Best_Effort)
	style := &style_classes[STYLE_CLASS_LATN]
	// Build a lookup chain exceeding our max depth
	bad_lookups: [MAX_NESTING_DEPTH]u16
	for &lookup, i in bad_lookups {
		// each lookup calls the next
		lookup = u16(i) + 1
	}
	lookup_list_buf := build_bad_lookups(bad_lookups[:])
	defer delete(lookup_list_buf, context.allocator)
	lookup_list := lookup_list_of(t, lookup_list_buf)
	set_buf: [8192]u8
	visited_set := Visited_Lookup_Set(set_buf[:])
	gsub_handler := gsub_handler_make(shaper.context_, &lookup_list, style, {}, &visited_set)
	testing.expect_value(t, gsub_handler_process_lookup(&gsub_handler, 0), Process_Lookup_Error.Exceeded_Max_Depth)
}

@(test)
port__outline__autohint__shape__tests__dont_cycle_forever :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	shaper := shaper_make(&cx.autohint_context, .Best_Effort)
	style := &style_classes[STYLE_CLASS_LATN]
	// Build a lookup chain that cycles; 0 calls 1 which calls 0
	lookup_list_buf := build_bad_lookups({1, 0})
	defer delete(lookup_list_buf, context.allocator)
	lookup_list := lookup_list_of(t, lookup_list_buf)
	set_buf: [8192]u8
	visited_set := Visited_Lookup_Set(set_buf[:])
	gsub_handler := gsub_handler_make(shaper.context_, &lookup_list, style, {}, &visited_set)
	testing.expect_value(t, gsub_handler_process_lookup(&gsub_handler, 0), Process_Lookup_Error.None)
}

@(test)
port__outline__autohint__shape__tests__finish_with_empty_glyph_styles :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, font_ok := test_font(t, NOTOSERIF_AUTOHINT_SHAPING)
	if !font_ok do return
	defer test_font_destroy(&font)
	cx := font_context_make(&font.font, read_fonts.font_outline_glyphs(&font.font))
	shaper := shaper_make(&cx.autohint_context, .Best_Effort)
	style := &style_classes[STYLE_CLASS_LATN]
	lookup_list_buf := build_bad_lookups({})
	defer delete(lookup_list_buf, context.allocator)
	lookup_list := lookup_list_of(t, lookup_list_buf)
	set_buf: [8192]u8
	visited_set := Visited_Lookup_Set(set_buf[:])
	gsub_handler := gsub_handler_make(shaper.context_, &lookup_list, style, {}, &visited_set)
	_, ok := gsub_handler_finish(&gsub_handler)
	testing.expect(t, !ok)
}

@(test)
port__outline__autohint__shape__tests__visited_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := u16(2341)
	n_bytes := (int(count) + 7) / 8
	set_buf := make([]u8, n_bytes)
	defer delete(set_buf)
	set := Visited_Lookup_Set(set_buf)
	for i in 0 ..< count {
		testing.expect(t, visited_lookup_set_insert(&set, i))
		testing.expect(t, !visited_lookup_set_insert(&set, i))
	}
	for byte_ in set_buf[:len(set_buf) - 1] {
		testing.expect_value(t, byte_, 0xFF)
	}
	testing.expect_value(t, set_buf[len(set_buf) - 1], 0b00011111)
}

// A lookup list with a contextual lookup for each of `lookups`, the lookup it
// nests. Free with `delete`.
build_bad_lookups :: proc(lookups: []u16) -> []u8 {
	// Full byte size of a contextual format 3 lookup with one
	// subtable and one nested lookup
	CONTEXT3_FULL_SIZE :: 18
	buf := make([dynamic]u8)
	// LookupList table
	// count
	append_words(&buf, u16(len(lookups)))
	// offsets for each lookup
	base_offset := 2 + 2 * len(lookups)
	for i in 0 ..< len(lookups) {
		append_words(&buf, u16(base_offset + i * CONTEXT3_FULL_SIZE))
	}
	// now the actual lookups
	for nested_ix in lookups {
		// lookup type: GSUB contextual substitution
		append_words(&buf, 5)
		// lookup flag
		append_words(&buf, 0)
		// subtable count
		append_words(&buf, 1)
		// offset to single subtable (always 8 bytes from start of lookup)
		append_words(&buf, 8)
		// start of subtable, format == 3
		append_words(&buf, 3)
		// number of glyphs in sequence
		append_words(&buf, 0)
		// sequence lookup count
		append_words(&buf, 1)
		// (no coverage offsets)
		// sequence lookup (sequence index, lookup index)
		append_words(&buf, 0, nested_ix)
	}
	return buf[:]
}

// ---- made-up substitution tables ----

// A font that holds only a made-up `GSUB` and `GDEF`: seven characters of nine
// map to glyphs 1 to 7, one to glyph 65537 and one to none. It has only what a
// `Shaper` calls.
Gsub_Context :: struct {
	autohint_context: Autohint_Context,
	gsub:             []u8,
	gdef:             []u8,
	coords:           []font_types.F2_Dot14,
}

// Past 65535, as the tables of the extended formats go.
GSUB_GLYPHS :: 0x20030

@(rodata)
gsub_context_vtable := Autohint_Context_VTable {
	coords = proc(cx: ^Autohint_Context) -> []font_types.F2_Dot14 {
		return container_of(cx, Gsub_Context, "autohint_context").coords
	},
	map_ = proc(cx: ^Autohint_Context, ch: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
		switch index := (ch + 1) % 9; index {
		case 0:
			return {}, false
		case 8:
			return font_types.Glyph_Id(0x10001), true
		case:
			return font_types.Glyph_Id(index), true
		}
	},
	gsub = proc(cx: ^Autohint_Context) -> (table: read_fonts.Gsub, ok: bool) {
		data := container_of(cx, Gsub_Context, "autohint_context").gsub
		value, err := read_fonts.font_read_read(read_fonts.Gsub, read_fonts.Font_Data{data})
		return value, err == nil
	},
	gdef = proc(cx: ^Autohint_Context) -> (table: read_fonts.Gdef, ok: bool) {
		data := container_of(cx, Gsub_Context, "autohint_context").gdef
		value, err := read_fonts.font_read_read(read_fonts.Gdef, read_fonts.Font_Data{data})
		return value, err == nil
	},
}

// A style of each kind of script tag, and the features the tables have.
@(rodata)
gsub_styles := [?]int{1, 14, 23, 24, 48, 51, 52, 57, 61, 62}

// The styles covered as `.Default` after those.
@(rodata)
gsub_default_styles := [?]int{1, 24, 61, 14}

gsub_unhex :: proc(text: string) -> []u8 {
	digit :: proc(c_: u8) -> u8 {
		return c_ - '0' if c_ <= '9' else c_ - 'a' + 10
	}
	bytes_ := make([]u8, len(text) / 2, context.temp_allocator)
	for &byte_, i in bytes_ {
		byte_ = digit(text[2 * i]) << 4 | digit(text[2 * i + 1])
	}
	return bytes_
}

// What a line of `gsub.tsv` holds after its inputs, in temp memory: mirrors
// the oracle's `gsub_results`.
gsub_results :: proc(cx: ^Autohint_Context) -> string {
	shaper := shaper_make(cx, .Best_Effort)
	out := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&out, "%d\t", shaper_lookup_count(&shaper))
	nominal := ""
	for index in gsub_styles {
		cluster_shaper := shaper_cluster_shaper(&shaper, &style_classes[index])
		defer cluster_shaper_destroy(&cluster_shaper)
		cluster := make(Shaped_Cluster, context.temp_allocator)
		text := strings.builder_make(context.temp_allocator)
		for input in ([?]string{"H", "abcdefgh", "αx"}) {
			cluster_shaper_shape(&cluster_shaper, input, &cluster)
			for glyph in cluster {
				fmt.sbprintf(&text, "%x,", u32(glyph.id))
			}
			strings.write_byte(&text, '/')
		}
		// Arabic, the first, has no feature.
		if nominal == "" {
			nominal = strings.to_string(text)
		}
		if strings.to_string(text) != nominal {
			fmt.sbprintf(&out, "%d:%s ", index, strings.to_string(text))
		}
	}
	strings.write_byte(&out, '\t')
	styles := make([]Glyph_Style, GSUB_GLYPHS, context.temp_allocator)
	slice.fill(styles, GLYPH_STYLE_DEFAULT)
	storage := make([]u8, (int(shaper_lookup_count(&shaper)) + 7) / 8, context.temp_allocator)
	visited := Visited_Lookup_Set(storage)
	for index in gsub_styles {
		gsub_cover(&out, &shaper, index, .Script, styles, &visited)
	}
	for index in gsub_default_styles {
		gsub_cover(&out, &shaper, index, .Default, styles, &visited)
	}
	return strings.to_string(out)
}

// Covers a style: writes whether it was assigned, and the FNV-1a 64 of the raw
// styles as `count*style` runs if any changed.
gsub_cover :: proc(
	out: ^strings.Builder,
	shaper: ^Shaper,
	index: int,
	kind: Shaper_Coverage_Kind,
	styles: []Glyph_Style,
	visited: ^Visited_Lookup_Set,
) {
	before := slice.clone(styles, context.temp_allocator)
	assigned := shaper_compute_coverage(shaper, &style_classes[index], kind, styles, visited)
	fmt.sbprintf(out, "%d:%d", index, int(assigned))
	if !slice.equal(styles, before) {
		runs := strings.builder_make(context.temp_allocator)
		for start := 0; start < len(styles); {
			end := start + 1
			for end < len(styles) && styles[end] == styles[start] {
				end += 1
			}
			fmt.sbprintf(&runs, "%d*%d ", end - start, u16(styles[start]))
			start = end
		}
		fmt.sbprintf(out, ":%016x", hash.fnv64a(runs.buf[:]))
	}
	strings.write_byte(out, ' ')
}

// Made-up `GSUB` tables of every lookup type and format, some of them damaged,
// shape and cover glyphs as in skrifa (`testdata/autohint-outline-07/gsub.tsv`).
@(test)
port__outline__autohint__shape__golden__gsub_tables_match_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, ok := read_file(t, "testdata/autohint-outline-07/gsub.tsv")
	if !ok do return
	defer delete(golden)
	rest := string(golden)
	line_number, differing := 0, 0
	for line in strings.split_lines_iterator(&rest) {
		line_number += 1
		if strings.has_prefix(line, "#") {
			continue
		}
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		fields := strings.split_n(line, "\t", 4, context.temp_allocator)
		coords := make([dynamic]font_types.F2_Dot14, context.temp_allocator)
		if fields[2] != "" {
			for text in strings.split(fields[2], ",", context.temp_allocator) {
				value, _ := strconv.parse_int(text, 10)
				append(&coords, font_types.F2_Dot14(i16(value)))
			}
		}
		cx := Gsub_Context{{vtable = &gsub_context_vtable}, gsub_unhex(fields[0]), gsub_unhex(fields[1]), coords[:]}
		actual := gsub_results(&cx.autohint_context)
		if actual != fields[3] {
			differing += 1
			if differing <= 5 {
				testing.expectf(t, false, "gsub.tsv:%d:\n  want: %s\n  got:  %s", line_number, fields[3], actual)
			}
		}
	}
	testing.expect_value(t, differing, 0)
	testing.expectf(t, line_number > 100, "gsub.tsv has %d lines", line_number)
}
