#+test
#+private file
package mln_third_party_read_fonts

// The fonts come from the font-test-data crate: `example` is its
// `cff2::example`, `NOTO_SERIF_DISPLAY_TRIMMED` is
// testdata/cff-01/noto-serif-display-trimmed.ttf, and the others are under
// testdata/cff-02/ by their file names in the crate. The `be_*` procs write
// big-endian values. The golden tests compare with testdata/cff-02
// (testdata/cff-02/README.md).

import "core:fmt"
import "core:log"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

Fixed :: font_types.Fixed

// font-test-data's `cff2::example`: the CFF2 example table of the CFF2
// specification.
// odinfmt: disable
@(rodata)
example := [?]u8 {
	0x02, 0x00, 0x05, 0x00, 0x07, 0xCF, 0x0C, 0x24, 0xC3, 0x11, 0x9B, 0x18, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x26, 0x00, 0x01, 0x00, 0x00, 0x00, 0x0C, 0x00, 0x01, 0x00, 0x00, 0x00, 0x1C,
	0x00, 0x01, 0x00, 0x02, 0xC0, 0x00, 0xE0, 0x00, 0x00, 0x00, 0xC0, 0x00, 0xC0, 0x00, 0xE0,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x02,
	0x01, 0x01, 0x03, 0x05, 0x20, 0x0A, 0x20, 0x0A, 0x00, 0x00, 0x00, 0x01, 0x01, 0x01, 0x05,
	0xF7, 0x06, 0xDA, 0x12, 0x77, 0x9F, 0xF8, 0x6C, 0x9D, 0xAE, 0x9A, 0xF4, 0x9A, 0x95, 0x9F,
	0xB3, 0x9F, 0x8B, 0x8B, 0x8B, 0x8B, 0x85, 0x9A, 0x8B, 0x8B, 0x97, 0x73, 0x8B, 0x8B, 0x8C,
	0x80, 0x8B, 0x8B, 0x8B, 0x8D, 0x8B, 0x8B, 0x8C, 0x8A, 0x8B, 0x8B, 0x97, 0x17, 0x06, 0xFB,
	0x8E, 0x95, 0x86, 0x9D, 0x8B, 0x8B, 0x8D, 0x17, 0x07, 0x77, 0x9F, 0xF8, 0x6D, 0x9D, 0xAD,
	0x9A, 0xF3, 0x9A, 0x95, 0x9F, 0xB3, 0x9F, 0x08, 0xFB, 0x8D, 0x95, 0x09, 0x1E, 0xA0, 0x37,
	0x5F, 0x0C, 0x09, 0x8B, 0x0C, 0x0B, 0xC2, 0x6E, 0x9E, 0x8C, 0x17, 0x0A, 0xDB, 0x57, 0xF7,
	0x02, 0x8C, 0x17, 0x0B, 0xB3, 0x9A, 0x77, 0x9F, 0x82, 0x8A, 0x8D, 0x17, 0x0C, 0x0C, 0xDB,
	0x95, 0x57, 0xF7, 0x02, 0x85, 0x8B, 0x8D, 0x17, 0x0C, 0x0D, 0xF7, 0x06, 0x13, 0x00, 0x00,
	0x00, 0x01, 0x01, 0x01, 0x1B, 0xBD, 0xBD, 0xEF, 0x8C, 0x10, 0x8B, 0x15, 0xF8, 0x88, 0x27,
	0xFB, 0x5C, 0x8C, 0x10, 0x06, 0xF8, 0x88, 0x07, 0xFC, 0x88, 0xEF, 0xF7, 0x5C, 0x8C, 0x10,
	0x06,
}
// odinfmt: enable

// The font-test-data fonts, relative to the package directory.
NOTO_SERIF_DISPLAY_TRIMMED :: "testdata/cff-01/noto-serif-display-trimmed.ttf"
CANTARELL_VF_TRIMMED :: "testdata/cff-02/cantarell_vf_trimmed.ttf"
MATERIAL_ICONS_SUBSET :: "testdata/cff-02/material_icons_subset.ttf"
MATERIAL_ICONS_SUBSET_MATRIX :: "testdata/cff-02/material_icons_subset_matrix.ttf"
IFT_CFF_FONT :: "testdata/cff-02/NotoSansJP-Regular.subset.otf"
IFT_CFF2_FONT :: "testdata/cff-02/NotoSansJP-VF.subset.otf"

// The bytes of the package file `rel`. Free them with `delete`.
read_font_file :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(rel)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// The bytes of the font's CFF table, or of its CFF2 table when `is_cff2`. The
// table borrows `data`.
font_cff_table :: proc(t: ^testing.T, data: []u8, is_cff2: bool, loc := #caller_location) -> (table: []u8, ok: bool) {
	font, font_err := font_ref_make(data)
	if !testing.expectf(t, font_err == nil, "FontRef::new: %v", font_err, loc = loc) {
		return
	}
	if is_cff2 {
		cff2, err := table_provider_expect_table(&font, Cff2)
		if !testing.expectf(t, err == nil, "reading CFF2: %v", err, loc = loc) {
			return
		}
		return cff2_offset_data(&cff2).bytes, true
	}
	cff, err := table_provider_expect_table(&font, Cff)
	if !testing.expectf(t, err == nil, "reading CFF: %v", err, loc = loc) {
		return
	}
	return cff_offset_data(&cff).bytes, true
}

// `BeBuffer`: big-endian values appended to a byte buffer.
be_u8 :: proc(b: ^[dynamic]u8, v: u8) {
	append(b, v)
}

be_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

be_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

be_i32 :: proc(b: ^[dynamic]u8, v: i32) {
	be_u32(b, u32(v))
}

// `Option<&str> == Option<&str>`.
opt_str_eq :: proc(a: Maybe(string), b: Maybe(string)) -> bool {
	x, x_ok := a.?
	y, y_ok := b.?
	return x_ok == y_ok && x == y
}

// `Option<Fixed> == Option<Fixed>`.
opt_fixed_eq :: proc(a: Maybe(Fixed), b: Maybe(Fixed)) -> bool {
	x, x_ok := a.?
	y, y_ok := b.?
	return x_ok == y_ok && x == y
}

// `Option<f32> == Option<f32>`.
opt_f32_eq :: proc(a: Maybe(f32), b: Maybe(f32)) -> bool {
	x, x_ok := a.?
	y, y_ok := b.?
	return x_ok == y_ok && (!x_ok || x == y)
}

// `Option<[f32; 4]> == Option<[f32; 4]>`.
opt_corners_eq :: proc(a: Maybe([4]f32), b: Maybe([4]f32)) -> bool {
	x, x_ok := a.?
	y, y_ok := b.?
	return x_ok == y_ok && (!x_ok || x == y)
}

// ---- fonts ----

@(test)
port__ps__cff__font__tests__read_cff_static :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, false)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff(table, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	testing.expect_value(t, cff_font_version(&cff), 1)
	testing.expect(t, cff_font_var_store(&cff) == nil)
	sid, is_sid := cff.top_dict.kind.(Cff_Font_Kind_Sid)
	if !testing.expectf(t, is_sid, "this is an SID font") {
		return
	}
	testing.expect(t, sid.private_dict.start < sid.private_dict.end)
	testing.expect_value(t, cff_font_num_glyphs(&cff), 5)
	testing.expect_value(t, cff_font_num_subfonts(&cff), 1)
	index, index_ok := cff_font_subfont_index(&cff, font_types.Glyph_Id(1))
	testing.expect(t, index_ok && index == 0)
	testing.expect_value(t, cff_index_count(&cff.global_subrs), 17)
}

@(test)
port__ps__cff__font__tests__read_cff_metadata :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		data, data_ok := read_font_file(t, NOTO_SERIF_DISPLAY_TRIMMED)
		if !data_ok {
			return
		}
		defer delete(data)
		table, table_ok := font_cff_table(t, data, false)
		if !table_ok {
			return
		}
		cff, err := cff_font_make(table, 0, nil)
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		meta, meta_ok := cff_font_metadata(&cff)
		if !testing.expect(t, meta_ok) {
			return
		}
		testing.expect(t, opt_str_eq(meta.name, "NotoSerifDisplay-Regular"))
		testing.expect(t, opt_str_eq(meta.full_name, "Noto Serif Display Regular"))
		testing.expect(t, opt_str_eq(meta.family_name, "Noto Serif Display"))
		testing.expect(t, opt_str_eq(meta.weight, nil))
		testing.expect_value(
			t,
			meta.bbox,
			font_types.Bounding_Box(Fixed) {
				x_min = font_types.fixed_from_i32(-693),
				y_min = font_types.fixed_from_i32(-470),
				x_max = font_types.fixed_from_i32(2797),
				y_max = font_types.fixed_from_i32(1048),
			},
		)
		testing.expect_value(t, meta.italic_angle, font_types.FIXED_ZERO)
		testing.expect(t, !meta.is_fixed_pitch)
		testing.expect_value(t, meta.underline_position, font_types.fixed_from_i32(-100))
		testing.expect_value(t, meta.underline_thickness, font_types.fixed_from_i32(50))
	}
	data, data_ok := read_font_file(t, MATERIAL_ICONS_SUBSET)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, false)
	if !table_ok {
		return
	}
	cff, err := cff_font_make(table, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	meta, meta_ok := cff_font_metadata(&cff)
	if !testing.expect(t, meta_ok) {
		return
	}
	testing.expect(t, opt_str_eq(meta.name, "GoogleMaterialIcons-Regular"))
	testing.expect(t, opt_str_eq(meta.full_name, "GoogleMaterialIcons-Regular"))
	testing.expect(t, opt_str_eq(meta.family_name, nil))
	testing.expect(t, opt_str_eq(meta.weight, nil))
	testing.expect_value(
		t,
		meta.bbox,
		font_types.Bounding_Box(Fixed) {
			x_min = font_types.fixed_from_i32(-1),
			y_min = font_types.FIXED_ZERO,
			x_max = font_types.fixed_from_i32(513),
			y_max = font_types.fixed_from_i32(512),
		},
	)
	testing.expect_value(t, meta.italic_angle, font_types.FIXED_ZERO)
	testing.expect(t, !meta.is_fixed_pitch)
	testing.expect_value(t, meta.underline_position, font_types.fixed_from_i32(-100))
	testing.expect_value(t, meta.underline_thickness, font_types.fixed_from_i32(50))
}

@(test)
port__ps__cff__font__tests__read_cff2_static :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, CANTARELL_VF_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, true)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff2(table, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	testing.expect_value(t, cff_font_version(&cff), 2)
	testing.expect(t, cff_font_var_store(&cff) != nil)
	kind, is_cff2 := &cff.top_dict.kind.(Cff_Font_Kind_Cff2)
	if !testing.expectf(t, is_cff2, "this is a CFF2 font") {
		return
	}
	testing.expect_value(t, cff_index_count(&kind.fd_array), 1)
	testing.expect_value(t, cff_font_num_glyphs(&cff), 6)
	testing.expect_value(t, cff_font_num_subfonts(&cff), 1)
	index, index_ok := cff_font_subfont_index(&cff, font_types.Glyph_Id(1))
	testing.expect(t, index_ok && index == 0)
	testing.expect_value(t, cff_index_count(&cff.global_subrs), 0)
}

@(test)
port__ps__cff__font__tests__read_example_cff2_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	cff, err := cff_font_make_cff2(example[:], nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	testing.expect_value(t, cff_font_version(&cff), 2)
	testing.expect(t, cff_font_var_store(&cff) != nil)
	kind, is_cff2 := &cff.top_dict.kind.(Cff_Font_Kind_Cff2)
	if !testing.expectf(t, is_cff2, "this is a CFF2 font") {
		return
	}
	testing.expect_value(t, cff_index_count(&kind.fd_array), 1)
	testing.expect_value(t, cff_font_num_glyphs(&cff), 2)
	testing.expect_value(t, cff_font_num_subfonts(&cff), 1)
	index, index_ok := cff_font_subfont_index(&cff, font_types.Glyph_Id(1))
	testing.expect(t, index_ok && index == 0)
	testing.expect_value(t, cff_index_count(&cff.global_subrs), 0)
}

@(test)
port__ps__cff__font__tests__charset :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, false)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff(table, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	charset, charset_ok := cff_font_charset(&cff)
	if !testing.expect(t, charset_ok) {
		return
	}
	Glyph_Name :: struct {
		gid:  u32,
		name: string,
	}
	glyph_names: [dynamic]Glyph_Name
	defer delete(glyph_names)
	it := charset_iter(&charset)
	for gid, sid in charset_iter_next(&it) {
		name, _, is_standard := sid_resolve_standard(sid)
		testing.expect(t, is_standard)
		testing.expect(t, utf8.valid_string(string(name)))
		append(&glyph_names, Glyph_Name{u32(gid), string(name)})
	}
	expected := [?]Glyph_Name{{0, ".notdef"}, {1, "i"}, {2, "j"}, {3, "k"}, {4, "l"}}
	testing.expect_value(t, len(glyph_names), len(expected))
	for want, i in expected {
		if i < len(glyph_names) {
			testing.expect_value(t, glyph_names[i], want)
		}
	}
}

// Fuzzer caught add with overflow when computing offset to
// var store.
// See <https://issues.oss-fuzz.com/issues/377574377>
@(test)
port__ps__cff__font__tests__top_dict_ivs_offset_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A top DICT with a var store offset of -1 which will cause an
	// overflow
	top_dict: [dynamic]u8
	defer delete(top_dict)
	be_u8(&top_dict, 29) // integer operator
	be_i32(&top_dict, -1) // integer value
	be_u8(&top_dict, 24) // var store offset operator
	// Just don't panic with overflow
	_, err := top_dict_make(nil, top_dict[:], Cff_Index_Empty{}, true)
	testing.expect(t, err != .None)
}

// Fuzzer caught add with overflow when computing subrs offset.
// See <https://issues.oss-fuzz.com/issues/377965575>
@(test)
port__ps__cff__font__tests__subrs_offset_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A private DICT with an overflowing subrs offset
	private_dict: [dynamic]u8
	defer delete(private_dict)
	be_u32(&private_dict, 0) // pad so that range doesn't start with 0 and we overflow
	be_u8(&private_dict, 29) // integer operator
	be_i32(&private_dict, -1) // integer value
	be_u8(&private_dict, 19) // subrs offset operator
	// Just don't panic with overflow
	_, err := subfont_make(private_dict[:], Range(int){4, len(private_dict)}, nil, nil)
	testing.expect(t, err != .None)
}

// Ensure we don't reject an empty Private DICT
@(test)
port__ps__cff__font__tests__empty_private_dict :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, MATERIAL_ICONS_SUBSET)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, false)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff(table, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	sid, is_sid := cff.top_dict.kind.(Cff_Font_Kind_Sid)
	if !testing.expectf(t, is_sid, "this is an SID font") {
		return
	}
	testing.expect(t, !(sid.private_dict.start < sid.private_dict.end))
}

// We were overwriting family_other_blues with family_blues.
@(test)
port__ps__cff__font__tests__capture_family_other_blues :: proc(t: ^testing.T) {
	testkit.begin(t)
	private_dict_data := example[0x4f:0xc1]
	store, store_err := font_read_read(Item_Variation_Store, Font_Data{example[18:]})
	if !testing.expectf(t, store_err == nil, "reading the example store: %v", store_err) {
		return
	}
	coords := [?]font_types.F2_Dot14{font_types.f2_dot14_from_f32(0.0)}
	blend_state, blend_err := blend_state_make(store, coords[:], 0)
	if !testing.expect_value(t, blend_err, Error.None) {
		return
	}
	_, hint_params, err := subfont_make_hinted(
		private_dict_data,
		Range(int){0, len(private_dict_data)},
		blend_state,
		nil,
	)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	want := [?]Fixed{font_types.fixed_from_f64(-249.0), font_types.fixed_from_f64(-239.0)}
	testing.expect_value(t, hint_params.family_other_blues, blues_make(want[:]))
}

@(test)
port__ps__cff__font__tests__subfont_cff :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, false)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff(table, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	subfont, subfont_err := cff_font_subfont(&cff, 0, nil)
	if !testing.expect_value(t, subfont_err, Error.None) {
		return
	}
	testing.expect(t, opt_fixed_eq(subfont.default_width, nil))
	testing.expect_value(t, subfont.nominal_width, font_types.fixed_from_i32(598))
	testing.expect_value(t, subfont.vs_index, 0)
	_, has_matrix := subfont.matrix_.?
	testing.expect(t, !has_matrix)
}

make_blues :: proc(values: []i32) -> Blues {
	fixed: [MAX_BLUE_VALUES * 2]Fixed
	n := min(len(values), len(fixed))
	for v, i in values[:n] {
		fixed[i] = font_types.fixed_from_i32(v)
	}
	return blues_make(fixed[:n])
}

@(test)
port__ps__cff__font__tests__hinted_subfont_cff :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, false)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff(table, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	subfont, hinting, subfont_err := cff_font_subfont_hinted(&cff, 0, nil)
	if !testing.expect_value(t, subfont_err, Error.None) {
		return
	}
	testing.expect(t, opt_fixed_eq(subfont.default_width, nil))
	testing.expect_value(t, subfont.nominal_width, font_types.fixed_from_i32(598))
	testing.expect_value(t, subfont.vs_index, 0)
	_, has_matrix := subfont.matrix_.?
	testing.expect(t, !has_matrix)
	expected_hinting := Hinting_Params {
		blues              = make_blues({-15, 0, 536, 547, 571, 582, 714, 726, 760, 772}),
		family_blues       = Blues{},
		other_blues        = make_blues({-255, -240}),
		family_other_blues = Blues{},
		blue_scale         = font_types.fixed_from_f64(0.0500030517578125),
		blue_shift         = font_types.fixed_from_f64(7.0),
		blue_fuzz          = font_types.FIXED_ZERO,
		language_group     = 0,
	}
	testing.expect_value(t, hinting, expected_hinting)
}

@(test)
port__ps__cff__font__tests__subfont_cff2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, CANTARELL_VF_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, true)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff2(table, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	subfont, subfont_err := cff_font_subfont(&cff, 0, nil)
	if !testing.expect_value(t, subfont_err, Error.None) {
		return
	}
	testing.expect(t, opt_fixed_eq(subfont.default_width, nil))
	testing.expect_value(t, subfont.nominal_width, font_types.FIXED_ZERO)
	testing.expect_value(t, subfont.vs_index, 0)
	_, has_matrix := subfont.matrix_.?
	testing.expect(t, !has_matrix)
}

@(test)
port__ps__cff__font__tests__hinted_subfont_cff2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, CANTARELL_VF_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, true)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff2(table, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	subfont, hinting, subfont_err := cff_font_subfont_hinted(&cff, 0, nil)
	if !testing.expect_value(t, subfont_err, Error.None) {
		return
	}
	testing.expect(t, opt_fixed_eq(subfont.default_width, nil))
	testing.expect_value(t, subfont.nominal_width, font_types.FIXED_ZERO)
	testing.expect_value(t, subfont.vs_index, 0)
	_, has_matrix := subfont.matrix_.?
	testing.expect(t, !has_matrix)
	expected_hinting := Hinting_Params {
		blues              = make_blues({-10, 0, 482, 492, 694, 704, 739, 749}),
		family_blues       = Blues{},
		other_blues        = make_blues({-227, -217}),
		family_other_blues = Blues{},
		blue_scale         = font_types.fixed_from_f64(0.0625),
		blue_shift         = font_types.fixed_from_f64(7.0),
		blue_fuzz          = font_types.FIXED_ONE,
		language_group     = 0,
	}
	testing.expect_value(t, hinting, expected_hinting)
}

@(test)
port__ps__cff__font__tests__subfont_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, MATERIAL_ICONS_SUBSET_MATRIX)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, false)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff(table, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	subfont, subfont_err := cff_font_subfont(&cff, 0, nil)
	if !testing.expect_value(t, subfont_err, Error.None) {
		return
	}
	testing.expect(t, opt_fixed_eq(subfont.default_width, nil))
	testing.expect_value(t, subfont.nominal_width, font_types.FIXED_ZERO)
	testing.expect_value(t, subfont.vs_index, 0)
	expected_matrix := font_types.matrix_from_elements(
		[6]Fixed {
			font_types.fixed_from_i32(5),
			font_types.FIXED_ZERO,
			font_types.FIXED_ZERO,
			font_types.fixed_from_i32(5),
			font_types.FIXED_ZERO,
			font_types.FIXED_ZERO,
		},
	)
	expected_scale := i32(10)
	got, has_matrix := subfont.matrix_.?
	testing.expect(t, has_matrix)
	testing.expect_value(t, got, Scaled_Font_Matrix{matrix_ = expected_matrix, scale = expected_scale})
}

@(test)
port__ps__cff__font__tests__eval_charstring_cff :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, false)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff(table, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	sink := charstring_command_counter_default()
	subfont, subfont_err := cff_font_subfont(&cff, 0, nil)
	if !testing.expect_value(t, subfont_err, Error.None) {
		return
	}
	_, eval_err := cff_font_evaluate_charstring(&cff, &subfont, font_types.Glyph_Id(2), nil, &sink.command_sink)
	testing.expect_value(t, eval_err, Error.None)
	// Charstring eval is tested elsewhere so just make sure we're processing the
	// *correct* charstring.
	testing.expect_value(t, sink.count, 18)
}

@(test)
port__ps__cff__font__tests__eval_charstring_cff2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, CANTARELL_VF_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, true)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff2(table, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	sink := charstring_command_counter_default()
	subfont, subfont_err := cff_font_subfont(&cff, 0, nil)
	if !testing.expect_value(t, subfont_err, Error.None) {
		return
	}
	_, eval_err := cff_font_evaluate_charstring(&cff, &subfont, font_types.Glyph_Id(2), nil, &sink.command_sink)
	testing.expect_value(t, eval_err, Error.None)
	// Charstring eval is tested elsewhere so just make sure we're processing the
	// *correct* charstring.
	testing.expect_value(t, sink.count, 11)
}

@(test)
port__ps__cff__font__tests__select_version :: proc(t: ^testing.T) {
	testkit.begin(t)
	// CFF2 font
	{
		data, data_ok := read_font_file(t, CANTARELL_VF_TRIMMED)
		if !data_ok {
			return
		}
		defer delete(data)
		table, table_ok := font_cff_table(t, data, true)
		if !table_ok {
			return
		}
		cff, err := cff_font_make(table, 0, nil)
		if testing.expect_value(t, err, Error.None) {
			testing.expect_value(t, cff_font_version(&cff), 2)
		}
	}
	// CFF font
	{
		data, data_ok := read_font_file(t, MATERIAL_ICONS_SUBSET_MATRIX)
		if !data_ok {
			return
		}
		defer delete(data)
		table, table_ok := font_cff_table(t, data, false)
		if !table_ok {
			return
		}
		cff, err := cff_font_make(table, 0, nil)
		if testing.expect_value(t, err, Error.None) {
			testing.expect_value(t, cff_font_version(&cff), 1)
		}
	}
	// Not a CFF font
	not_cff := [?]u8{0, 1, 4, 5}
	_, not_cff_err := cff_font_make(not_cff[:], 0, nil)
	testing.expect(t, not_cff_err != .None)
	// Spoof version 1
	spoof1 := [?]u8{1, 1, 4, 5}
	_, spoof1_err := cff_font_make(spoof1[:], 0, nil)
	testing.expect(t, spoof1_err != .None)
	// Spoof version 2
	spoof2 := [?]u8{2, 1, 4, 5}
	_, spoof2_err := cff_font_make(spoof2[:], 0, nil)
	testing.expect(t, spoof2_err != .None)
}

@(test)
port__ps__cff__font__tests__transform :: proc(t: ^testing.T) {
	testkit.begin(t)
	// font with gnarly nested matrices
	data, data_ok := read_font_file(t, MATERIAL_ICONS_SUBSET_MATRIX)
	if !data_ok {
		return
	}
	defer delete(data)
	table, table_ok := font_cff_table(t, data, false)
	if !table_ok {
		return
	}
	// this font has a fun upem of 512
	cff, err := cff_font_make(table, 0, 512)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	subfont, subfont_err := cff_font_subfont(&cff, 0, nil)
	if !testing.expect_value(t, subfont_err, Error.None) {
		return
	}
	// Extracted from FreeType
	expected_matrix: [6]Fixed
	for bits, i in ([6]i32{65536, 0, 5604, 65536, 0, 0}) {
		expected_matrix[i] = font_types.Fixed(bits)
	}
	// Unscaled
	transform := cff_font_transform(&cff, &subfont, nil)
	testing.expect_value(t, font_types.matrix_elements(&transform.matrix_), expected_matrix)
	testing.expect(t, opt_fixed_eq(transform.scale, font_types.Fixed(32 << 16)))
	// Scaled at 16px
	transform = cff_font_transform(&cff, &subfont, 16.0)
	testing.expect_value(t, font_types.matrix_elements(&transform.matrix_), expected_matrix)
	testing.expect(t, opt_fixed_eq(transform.scale, font_types.Fixed(1 << 16)))
}

// ---- widths without drawing ----

@(rodata)
width_only_fonts := [3]string {
	NOTO_SERIF_DISPLAY_TRIMMED,
	IFT_CFF_FONT,
	// A nested matrix, so the charstring's space and the font's differ
	// and the two widths are not the same number.
	MATERIAL_ICONS_SUBSET_MATRIX,
}

// `for_each_glyph`'s setup: the font's CFF and its `maxp` glyph count. The
// font borrows `data`.
width_only_font :: proc(t: ^testing.T, data: []u8) -> (cff: Cff_Font, num_glyphs: u32, ok: bool) {
	font, font_err := font_ref_make(data)
	if !testing.expectf(t, font_err == nil, "FontRef::new: %v", font_err) {
		return
	}
	table, table_err := table_provider_expect_table(&font, Cff)
	if !testing.expectf(t, table_err == nil, "reading CFF: %v", table_err) {
		return
	}
	err: Error
	cff, err = cff_font_make_cff(cff_offset_data(&table).bytes, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	maxp, maxp_err := table_provider_expect_table(&font, Maxp)
	if !testing.expectf(t, maxp_err == nil, "reading maxp: %v", maxp_err) {
		return
	}
	num_glyphs = u32(maxp_num_glyphs(&maxp))
	testing.expect(t, num_glyphs > 1)
	return cff, num_glyphs, true
}

// The subfont `gid` belongs to at `coords` (`for_each_glyph` and
// `each_glyph`).
glyph_subfont :: proc(
	t: ^testing.T,
	cff: ^Cff_Font,
	gid: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	subfont: Subfont,
	ok: bool,
) {
	index, index_ok := cff_font_subfont_index(cff, gid)
	if !index_ok {
		index = 0
	}
	err: Error
	subfont, err = cff_font_subfont(cff, index, coords)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	return subfont, true
}

@(test)
port__ps__cff__font__width_only_tests__the_quick_width_is_what_a_full_run_reports :: proc(t: ^testing.T) {
	testkit.begin(t)
	mapped := 0
	for rel in width_only_fonts {
		data := read_font_file(t, rel) or_continue
		defer delete(data)
		stated := 0
		cff, num_glyphs, cff_ok := width_only_font(t, data)
		if !cff_ok {
			continue
		}
		for g in 0 ..< num_glyphs {
			gid := font_types.Glyph_Id(g)
			subfont := glyph_subfont(t, &cff, gid, nil) or_continue
			// `evaluate_charstring` answers in the charstring's own space
			// and `evaluate_width` in design units, so the matrix goes on
			// the full run before the two can be compared.
			transform := cff_font_transform(&cff, &subfont, nil)
			null_sink := charstring_null_sink_make()
			full, full_err := cff_font_evaluate_charstring(&cff, &subfont, gid, nil, &null_sink.command_sink)
			testing.expect_value(t, full_err, Error.None)
			quick, quick_err := cff_font_evaluate_width(&cff, &subfont, gid, nil)
			testing.expect_value(t, quick_err, Error.None)
			full_mapped: Maybe(Fixed)
			if width, has := full.?; has {
				full_mapped = ps_transform_h_metric(&transform, width)
			}
			testing.expectf(t, opt_fixed_eq(full_mapped, quick), "glyph %d", g)
			if _, has := full.?; has {
				stated += 1
			}
			full_width, full_has := full.?
			quick_width, quick_has := quick.?
			if full_has && quick_has && full_width != quick_width {
				mapped += 1
			}
		}
		// The comparison is worthless if nothing reported a width at all.
		testing.expectf(t, stated > 0, "no glyph reported a width")
	}
	// And worthless again if the matrix never moved one, since then the
	// two spaces coincide and the comparison spans nothing.
	testing.expectf(t, mapped > 0, "no width was moved by a matrix")
}

@(test)
port__ps__cff__font__width_only_tests__the_quick_advance_is_what_drawing_reports :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Drawing scales the width by the font matrix, and by ppem where one
	// is given, so this is what catches an advance that skipped either.
	for rel in width_only_fonts {
		data := read_font_file(t, rel) or_continue
		defer delete(data)
		for ppem in ([3]Maybe(f32){nil, 16.0, 72.0}) {
			cff, num_glyphs, cff_ok := width_only_font(t, data)
			if !cff_ok {
				continue
			}
			for g in 0 ..< num_glyphs {
				gid := font_types.Glyph_Id(g)
				subfont := glyph_subfont(t, &cff, gid, nil) or_continue
				null_sink := path_null_sink_make()
				drawn, drawn_err := cff_font_draw(&cff, &subfont, gid, nil, ppem, &null_sink.path_sink)
				testing.expect_value(t, drawn_err, Error.None)
				quick, quick_err := cff_font_advance(&cff, &subfont, gid, nil, ppem)
				testing.expect_value(t, quick_err, Error.None)
				testing.expectf(t, opt_f32_eq(drawn, quick), "glyph %d at %v", g, ppem)
			}
		}
	}
}

// ---- extents ----

// Has a sheared top level matrix over a scaled one, so where the box is
// measured is observable.
SHEARED :: MATERIAL_ICONS_SUBSET_MATRIX

// The box of every point a drawing passes, control points included. Make one
// with `bounds_pen_default`.
Bounds_Pen :: struct {
	path_sink: Path_Sink,
	bounds:    Maybe([4]f32),
}

bounds_pen_default :: proc() -> Bounds_Pen {
	return Bounds_Pen{path_sink = {vtable = &bounds_pen_vtable}}
}

bounds_pen_add :: proc(self: ^Bounds_Pen, x, y: f32) {
	if b, ok := self.bounds.?; ok {
		self.bounds = [4]f32{min(b[0], x), min(b[1], y), max(b[2], x), max(b[3], y)}
	} else {
		self.bounds = [4]f32{x, y, x, y}
	}
}

@(rodata)
bounds_pen_vtable := Path_Sink_VTable {
	move_to = proc(sink: ^Path_Sink, x, y: f32) {
		bounds_pen_add(container_of(sink, Bounds_Pen, "path_sink"), x, y)
	},
	line_to = proc(sink: ^Path_Sink, x, y: f32) {
		bounds_pen_add(container_of(sink, Bounds_Pen, "path_sink"), x, y)
	},
	quad_to = proc(sink: ^Path_Sink, cx, cy, x, y: f32) {
		self := container_of(sink, Bounds_Pen, "path_sink")
		bounds_pen_add(self, cx, cy)
		bounds_pen_add(self, x, y)
	},
	curve_to = proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		self := container_of(sink, Bounds_Pen, "path_sink")
		bounds_pen_add(self, cx0, cy0)
		bounds_pen_add(self, cx1, cy1)
		bounds_pen_add(self, x, y)
	},
	close = proc(sink: ^Path_Sink) {},
}

corners :: proc(b: font_types.Bounding_Box(f32)) -> [4]f32 {
	return {b.x_min, b.y_min, b.x_max, b.y_max}
}

// `extents` mapped through `corners`.
extents_corners :: proc(b: Maybe(font_types.Bounding_Box(f32))) -> Maybe([4]f32) {
	if box, ok := b.?; ok {
		return corners(box)
	}
	return nil
}

// The CFF table of the font `data`, as a font. The font borrows `data`.
cff_of :: proc(t: ^testing.T, data: []u8) -> (cff: Cff_Font, ok: bool) {
	table := font_cff_table(t, data, false) or_return
	err: Error
	cff, err = cff_font_make_cff(table, 0, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	return cff, true
}

@(test)
port__ps__cff__font__extents_tests__the_extents_are_the_box_drawing_stays_within :: proc(t: ^testing.T) {
	testkit.begin(t)
	for rel in ([3]string{NOTO_SERIF_DISPLAY_TRIMMED, IFT_CFF_FONT, SHEARED}) {
		data := read_font_file(t, rel) or_continue
		defer delete(data)
		for ppem in ([2]Maybe(f32){nil, 16.0}) {
			drew := 0
			cff := cff_of(t, data) or_continue
			for g in 0 ..< cff_font_num_glyphs(&cff) {
				gid := font_types.Glyph_Id(g)
				subfont := glyph_subfont(t, &cff, gid, nil) or_continue
				pen := bounds_pen_default()
				_, draw_err := cff_font_draw(&cff, &subfont, gid, nil, ppem, &pen.path_sink)
				testing.expect_value(t, draw_err, Error.None)
				measured, measured_err := cff_font_extents(&cff, &subfont, gid, nil, ppem)
				testing.expect_value(t, measured_err, Error.None)
				testing.expectf(t, opt_corners_eq(extents_corners(measured), pen.bounds), "glyph %d at %v", g, ppem)
				if _, has := pen.bounds.?; has {
					drew += 1
				}
			}
			testing.expectf(t, drew > 0, "nothing drew, so this proves nothing")
		}
	}
}

@(test)
port__ps__cff__font__extents_tests__a_sheared_matrix_measures_smaller_than_a_box_turned_afterwards :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Why the matrix is applied while measuring rather than to the
	// finished box: a shear tilts the drawing inside a box that has to
	// grow to hold the corners of a turned box.
	tighter := 0
	data, data_ok := read_font_file(t, SHEARED)
	if !data_ok {
		return
	}
	defer delete(data)
	cff, cff_ok := cff_of(t, data)
	if !cff_ok {
		return
	}
	for g in 0 ..< cff_font_num_glyphs(&cff) {
		gid := font_types.Glyph_Id(g)
		subfont := glyph_subfont(t, &cff, gid, nil) or_continue
		// The box before the matrix. No method answers with one, since
		// it cannot be brought through the matrix afterwards, which is
		// what this test is about; the sink gives it.
		before := charstring_control_bounds_sink_make()
		filter := nop_filter_sink_make(&before.command_sink)
		_, eval_err := cff_font_evaluate_charstring(&cff, &subfont, gid, nil, &filter.command_sink)
		testing.expect_value(t, eval_err, Error.None)
		plain := before.bounds.? or_continue
		turned := charstring_control_bounds_sink_make()
		transform := cff_font_transform(&cff, &subfont, nil)
		sink := charstring_transform_sink_make(&turned.command_sink, transform)
		for p in ([4][2]Fixed{{plain.x_min, plain.y_min}, {plain.x_min, plain.y_max}, {plain.x_max, plain.y_min}, {plain.x_max, plain.y_max}}) {
			command_sink_move_to(&sink.command_sink, p[0], p[1])
		}
		turned_box, turned_ok := turned.bounds.?
		if !testing.expect(t, turned_ok) {
			continue
		}
		measured_opt, measured_err := cff_font_extents(&cff, &subfont, gid, nil, nil)
		testing.expect_value(t, measured_err, Error.None)
		measured, measured_ok := measured_opt.?
		if !testing.expect(t, measured_ok) {
			continue
		}
		// Measuring during never reaches outside measuring after.
		testing.expect(t, measured.x_min >= font_types.fixed_to_f32(turned_box.x_min))
		testing.expect(t, measured.x_max <= font_types.fixed_to_f32(turned_box.x_max))
		if measured.x_min > font_types.fixed_to_f32(turned_box.x_min) ||
		   measured.x_max < font_types.fixed_to_f32(turned_box.x_max) {
			tighter += 1
		}
	}
	testing.expectf(t, tighter > 0, "no glyph measured tighter, so the shear went unnoticed")
}

@(test)
port__ps__cff__font__extents_tests__a_location_moves_a_cff2_box_as_it_moves_the_drawing :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Coordinates reach the box the way they reach the drawing, through
	// the blend the charstring runs with. Most glyphs here have no ink;
	// the count guards against a subset leaving none that move.
	data, data_ok := read_font_file(t, IFT_CFF2_FONT)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	if !testing.expectf(t, font_err == nil, "FontRef::new: %v", font_err) {
		return
	}
	table, table_ok := font_cff_table(t, data, true)
	if !table_ok {
		return
	}
	cff, err := cff_font_make_cff2(table, nil)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	fvar, fvar_err := table_provider_expect_table(&font, Fvar)
	if !testing.expectf(t, fvar_err == nil, "reading fvar: %v", fvar_err) {
		return
	}
	axes := int(fvar_axis_count(&fvar))
	at_default: [dynamic]Maybe([4]f32)
	defer delete(at_default)
	moved := 0
	for coord in ([3]f32{0.0, -1.0, 1.0}) {
		coords := make([]font_types.F2_Dot14, axes)
		defer delete(coords)
		for &c in coords {
			c = font_types.f2_dot14_from_f32(coord)
		}
		for g, i in 0 ..< cff_font_num_glyphs(&cff) {
			gid := font_types.Glyph_Id(g)
			subfont := glyph_subfont(t, &cff, gid, coords) or_continue
			measured_box, measured_err := cff_font_extents(&cff, &subfont, gid, coords, nil)
			testing.expect_value(t, measured_err, Error.None)
			measured := extents_corners(measured_box)
			pen := bounds_pen_default()
			_, draw_err := cff_font_draw(&cff, &subfont, gid, coords, nil, &pen.path_sink)
			testing.expect_value(t, draw_err, Error.None)
			testing.expectf(t, opt_corners_eq(measured, pen.bounds), "glyph %d at %v", g, coord)
			if coord == 0.0 {
				append(&at_default, measured)
			} else if !opt_corners_eq(at_default[i], measured) {
				moved += 1
			}
		}
	}
	testing.expectf(t, moved > 0, "no box moved, so the location went unread")
}

// ---- FDSelect ----

// A `Range<GID> -> font index` entry of `make_fd_selects`' map.
Fd_Map_Entry :: struct {
	start, end: u16,
	font_index: u8,
}

// Builds FDSelect structures in all three formats for the given
// Range<GID> -> font index mapping. Free each with `delete`.
make_fd_selects :: proc(fd_map: []Fd_Map_Entry) -> [3][]u8 {
	glyph_count := fd_map[len(fd_map) - 1].end
	format0: [dynamic]u8
	{
		be_u8(&format0, 0)
		fds := make([]u8, int(glyph_count))
		defer delete(fds)
		for entry in fd_map {
			for gid in entry.start ..< entry.end {
				fds[gid] = entry.font_index
			}
		}
		append(&format0, ..fds)
	}
	format3: [dynamic]u8
	{
		be_u8(&format3, 3)
		be_u16(&format3, u16(len(fd_map)))
		for entry in fd_map {
			be_u16(&format3, entry.start)
			be_u8(&format3, entry.font_index)
		}
		be_u16(&format3, glyph_count)
	}
	format4: [dynamic]u8
	{
		be_u8(&format4, 4)
		be_u32(&format4, u32(len(fd_map)))
		for entry in fd_map {
			be_u32(&format4, u32(entry.start))
			be_u16(&format4, u16(entry.font_index))
		}
		be_u32(&format4, u32(glyph_count))
	}
	return {format0[:], format3[:], format4[:]}
}

@(test)
port__ps__cff__fd_select__tests__select_font_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	fd_map := [?]Fd_Map_Entry{{0, 10, 0}, {10, 32, 4}, {32, 34, 1}, {34, 128, 12}, {128, 1024, 2}}
	fd_selects := make_fd_selects(fd_map[:])
	defer for b in fd_selects {
		delete(b, context.allocator)
	}
	for data in fd_selects {
		fd_select, err := font_read_read(Fd_Select, Font_Data{data[:]})
		if !testing.expectf(t, err == nil, "FdSelect::read: %v", err) {
			continue
		}
		for entry in fd_map {
			for gid in entry.start ..< entry.end {
				font_index, ok := fd_select_font_index(&fd_select, font_types.Glyph_Id(u32(gid)))
				testing.expect(t, ok)
				testing.expect_value(t, u8(font_index), entry.font_index)
			}
		}
	}
}

@(test)
port__ps__cff__fd_select__tests__select_font_index_out_of_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	fd_map := [?]Fd_Map_Entry{{3, 10, 0}, {10, 20, 1}}
	fd_selects := make_fd_selects(fd_map[:])
	defer for b in fd_selects {
		delete(b, context.allocator)
	}
	// Format 0 doesn't allow a range that doesn't start at 0, so we
	// skip it here
	for data in fd_selects[1:] {
		fd_select, err := font_read_read(Fd_Select, Font_Data{data[:]})
		if !testing.expectf(t, err == nil, "FdSelect::read: %v", err) {
			continue
		}
		for gid in ([?]u32{0, 1, 2, 20, 40}) {
			_, ok := fd_select_font_index(&fd_select, font_types.Glyph_Id(gid))
			testing.expect(t, !ok)
		}
	}
}

// ---- CFF ----

@(test)
port__ps__cff__v1__tests__read_noto_serif_display_cff :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, NOTO_SERIF_DISPLAY_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	if !testing.expectf(t, font_err == nil, "FontRef::new: %v", font_err) {
		return
	}
	cff, err := table_provider_expect_table(&font, Cff)
	if !testing.expectf(t, err == nil, "reading CFF: %v", err) {
		return
	}
	header := cff.header
	testing.expect_value(t, cff_header_major(&header), 1)
	testing.expect_value(t, cff_header_minor(&header), 0)
	top_dicts := cff.top_dicts
	testing.expect_value(t, v1_index_count(&top_dicts), 1)
	names := cff.names
	testing.expect_value(t, v1_index_count(&names), 1)
	testing.expect_value(t, v1_index_count(&cff.global_subrs), 17)
	name, name_ok := v1_index_get(&names, 0)
	testing.expect(t, name_ok)
	testing.expect_value(t, string(name), "NotoSerifDisplay-Regular")
	strings_ := cff.strings
	testing.expect_value(t, v1_index_count(&strings_), 5)
	Want_String :: struct {
		sid:  u16,
		want: string,
	}
	for c in ([?]Want_String {
			// Version
			{391, "2.9"},
			// Notice
			{392, "Noto is a trademark of Google LLC."},
			// Copyright
			{393, "Copyright 2022 The Noto Project Authors https:github.comnotofontslatin-greek-cyrillic"},
			// FullName
			{394, "Noto Serif Display Regular"},
			// FamilyName
			{395, "Noto Serif Display"},
		}) {
		s, ok := cff_string(&cff, Sid(c.sid))
		testing.expect(t, ok)
		testing.expect_value(t, string(s), c.want)
	}
}

@(test)
port__ps__cff__v1__tests__glyph_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_glyph_names(t, NOTO_SERIF_DISPLAY_TRIMMED, {".notdef", "i", "j", "k", "l"})
}

@(test)
port__ps__cff__v1__tests__icons_glyph_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_glyph_names(t, MATERIAL_ICONS_SUBSET, {".notdef", "_10k"})
}

// The string of `sid`, failing the test if there is none or it isn't UTF-8.
sid_to_string :: proc(t: ^testing.T, cff: ^Cff, sid: Sid) -> string {
	s, ok := cff_string(cff, sid)
	testing.expect(t, ok)
	testing.expect(t, utf8.valid_string(string(s)))
	return string(s)
}

test_glyph_names :: proc(t: ^testing.T, rel: string, expected_names: []string) {
	data, data_ok := read_font_file(t, rel)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	if !testing.expectf(t, font_err == nil, "FontRef::new: %v", font_err) {
		return
	}
	cff, err := table_provider_expect_table(&font, Cff)
	if !testing.expectf(t, err == nil, "reading CFF: %v", err) {
		return
	}
	charset, charset_ok := cff_charset(&cff, 0)
	if !testing.expect(t, charset_ok) {
		return
	}
	names_by_lookup: [dynamic]string
	defer delete(names_by_lookup)
	for gid in 0 ..< charset.num_glyphs {
		sid, ok := charset_string_id(&charset, font_types.Glyph_Id(gid))
		testing.expect(t, ok)
		append(&names_by_lookup, sid_to_string(t, &cff, sid))
	}
	testing.expect_value(t, len(names_by_lookup), len(expected_names))
	for want, i in expected_names {
		if i < len(names_by_lookup) {
			testing.expect_value(t, names_by_lookup[i], want)
		}
	}
	names_by_iter: [dynamic]string
	defer delete(names_by_iter)
	it := charset_iter(&charset)
	for _, sid in charset_iter_next(&it) {
		append(&names_by_iter, sid_to_string(t, &cff, sid))
	}
	testing.expect_value(t, len(names_by_iter), len(expected_names))
	for want, i in expected_names {
		if i < len(names_by_iter) {
			testing.expect_value(t, names_by_iter[i], want)
		}
	}
}

// ---- CFF2 ----

@(test)
port__ps__cff__v2__tests__read_example_cff2_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	cff2, err := font_read_read(Cff2, Font_Data{example[:]})
	if !testing.expectf(t, err == nil, "Cff2::read: %v", err) {
		return
	}
	testing.expect_value(t, cff2_header_major_version(&cff2.header), 2)
	testing.expect_value(t, cff2_header_minor_version(&cff2.header), 0)
	testing.expect_value(t, cff2_header_header_size(&cff2.header), 5)
	testing.expect_value(t, len(cff2_top_dict_data(&cff2)), 7)
	global_subrs := cff2.global_subrs
	testing.expect_value(t, v2_index_count(&global_subrs), 0)
}

@(test)
port__ps__cff__v2__tests__read_cantarell :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_font_file(t, CANTARELL_VF_TRIMMED)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	if !testing.expectf(t, font_err == nil, "FontRef::new: %v", font_err) {
		return
	}
	cff2, err := table_provider_expect_table(&font, Cff2)
	if !testing.expectf(t, err == nil, "reading CFF2: %v", err) {
		return
	}
	testing.expect_value(t, cff2_header_major_version(&cff2.header), 2)
	testing.expect_value(t, cff2_header_minor_version(&cff2.header), 0)
	testing.expect_value(t, cff2_header_header_size(&cff2.header), 5)
	testing.expect_value(t, len(cff2_top_dict_data(&cff2)), 7)
	global_subrs := cff2.global_subrs
	testing.expect_value(t, v2_index_count(&global_subrs), 0)
}

// ---- golden tests ----
//
// They build the text that the oracle, which wrote the goldens, builds of the
// same inputs, and compare it with them. The inputs of cases.txt are read back
// from the golden itself.

// The coordinate sets (F2Dot14 bits) a CFF2 font is read at, each repeated
// for every axis of the font.
@(rodata)
coord_bits := [?]i16{0, -16384, 16384, 8192, -5000}

// At most this many subfonts and glyphs (plus one past the end) are walked.
MAX_SUBFONTS :: 64
MAX_GLYPHS :: 2048

// The sizes (ppem; nil for unscaled) of `transform` and `advance`.
PPEMS :: [3]Maybe(f32){nil, 16.0, 72.0}

// The sizes of `extents` and `draw`.
DRAW_PPEMS :: [2]Maybe(f32){nil, 16.0}

// The font-test-data fonts, relative to testdata/, and the names their
// goldens take.
Test_Font :: struct {
	path, name: string,
}

@(rodata)
test_fonts := [?]Test_Font {
	{"cff-01/noto-serif-display-trimmed.ttf", "noto_serif_display_trimmed.ttf"},
	{"cff-02/cantarell_vf_trimmed.ttf", "cantarell_vf_trimmed.ttf"},
	{"cff-02/material_icons_subset.ttf", "material_icons_subset.ttf"},
	{"cff-02/material_icons_subset_matrix.ttf", "material_icons_subset_matrix.ttf"},
	{"cff-02/NotoSansJP-Regular.subset.otf", "NotoSansJP-Regular.subset.otf"},
	{"cff-02/NotoSansJP-VF.subset.otf", "NotoSansJP-VF.subset.otf"},
}

// ---- text of values ----

write_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	for byte in bytes_ {
		fmt.sbprintf(b, "%02x", byte)
	}
}

write_opt_bytes :: proc(b: ^strings.Builder, bytes_: []u8, ok: bool) {
	if ok {
		strings.write_byte(b, '=')
		write_hex(b, bytes_)
	} else {
		strings.write_byte(b, '-')
	}
}

write_opt_str :: proc(b: ^strings.Builder, s: Maybe(string)) {
	str, ok := s.?
	write_opt_bytes(b, transmute([]u8)str, ok)
}

write_fixed :: proc(b: ^strings.Builder, x: Fixed) {
	fmt.sbprintf(b, "%08x", u32(i32(x)))
}

write_opt_fixed :: proc(b: ^strings.Builder, w: Maybe(Fixed)) {
	if x, ok := w.?; ok {
		write_fixed(b, x)
	} else {
		strings.write_byte(b, '-')
	}
}

write_opt_f32 :: proc(b: ^strings.Builder, w: Maybe(f32)) {
	if x, ok := w.?; ok {
		golden_f32(b, x)
	} else {
		strings.write_byte(b, '-')
	}
}

// The error's name, as the oracle writes it.
error_debug_name :: proc(err: Error) -> string {
	switch err {
	case .None:
		return "None"
	case .Malformed:
		return "Malformed"
	case .Missing_Resource:
		return "MissingResource"
	case .Invalid_Operation:
		return "InvalidOperation"
	case .Limit_Exceeded:
		return "LimitExceeded"
	case .Insufficient_Memory:
		return "InsufficientMemory"
	}
	return ""
}

// A size as the oracle writes it; the sizes here are whole numbers, which it
// writes without a fraction.
write_ppem :: proc(b: ^strings.Builder, ppem: Maybe(f32)) {
	if p, ok := ppem.?; ok {
		fmt.sbprintf(b, "%d", int(p))
	} else {
		strings.write_byte(b, '-')
	}
}

write_matrix :: proc(b: ^strings.Builder, m: ^Scaled_Font_Matrix) {
	if m == nil {
		strings.write_byte(b, '-')
		return
	}
	e := font_types.matrix_elements(&m.matrix_)
	for x, i in e {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		write_fixed(b, x)
	}
	fmt.sbprintf(b, "/%d", m.scale)
}

write_blues :: proc(b: ^strings.Builder, blues: ^Blues) {
	strings.write_byte(b, '[')
	for v, i in blues_values(blues) {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		write_fixed(b, v.bottom)
		strings.write_byte(b, ':')
		write_fixed(b, v.top)
	}
	strings.write_byte(b, ']')
}

write_bbox_fixed :: proc(b: ^strings.Builder, box: font_types.Bounding_Box(Fixed)) {
	write_fixed(b, box.x_min)
	strings.write_byte(b, ',')
	write_fixed(b, box.y_min)
	strings.write_byte(b, ',')
	write_fixed(b, box.x_max)
	strings.write_byte(b, ',')
	write_fixed(b, box.y_max)
}

write_bbox_f32 :: proc(b: ^strings.Builder, box: font_types.Bounding_Box(f32)) {
	golden_f32(b, box.x_min)
	strings.write_byte(b, ',')
	golden_f32(b, box.y_min)
	strings.write_byte(b, ',')
	golden_f32(b, box.x_max)
	strings.write_byte(b, ',')
	golden_f32(b, box.y_max)
}

write_subfont :: proc(b: ^strings.Builder, s: ^Subfont) {
	fmt.sbprintf(b, "subrs=%d default=", s.subrs_offset)
	write_opt_fixed(b, s.default_width)
	strings.write_string(b, " nominal=")
	write_fixed(b, s.nominal_width)
	strings.write_string(b, " matrix=")
	write_matrix(b, subfont_matrix(s))
	fmt.sbprintf(b, " vs=%d", s.vs_index)
}

write_transform :: proc(b: ^strings.Builder, tr: Ps_Transform) {
	tr := tr
	strings.write_string(b, "matrix=")
	for x, i in font_types.matrix_elements(&tr.matrix_) {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		write_fixed(b, x)
	}
	strings.write_string(b, " scale=")
	write_opt_fixed(b, tr.scale)
}

// A charset line: `<prefix> -` or `<prefix> n=<n>` and the SIDs of its
// first glyphs.
write_charset_line :: proc(b: ^strings.Builder, prefix: string, charset: ^Charset, ok: bool) {
	strings.write_string(b, prefix)
	if !ok {
		strings.write_string(b, " -\n")
		return
	}
	fmt.sbprintf(b, " n=%d", charset.num_glyphs)
	for gid in 0 ..< min(charset.num_glyphs, MAX_GLYPHS) {
		if sid, sid_ok := charset_string_id(charset, font_types.Glyph_Id(gid)); sid_ok {
			fmt.sbprintf(b, " %d", u16(sid))
		} else {
			strings.write_string(b, " -")
		}
	}
	strings.write_byte(b, '\n')
}

// A coordinate set and its label.
Coord_Set :: struct {
	label:  string,
	coords: []font_types.F2_Dot14,
}

// The coordinate sets a font is read at. Free with `coord_sets_destroy`.
coord_sets :: proc(is_cff2: bool, axes: int) -> []Coord_Set {
	sets: [dynamic]Coord_Set
	if !is_cff2 || axes == 0 {
		append(&sets, Coord_Set{label = strings.clone("-"), coords = nil})
		return sets[:]
	}
	for bits in coord_bits {
		coords := make([]font_types.F2_Dot14, axes)
		for &c in coords {
			c = font_types.F2_Dot14(bits)
		}
		append(&sets, Coord_Set{label = fmt.aprintf("%d", bits), coords = coords})
	}
	return sets[:]
}

coord_sets_destroy :: proc(sets: []Coord_Set) {
	for s in sets {
		delete(s.label)
		delete(s.coords)
	}
	delete(sets, context.allocator)
}

// The string identifiers a walk resolves: the first standard strings, the
// last ones, and the font's own plus one past them.
sids :: proc(count: u32) -> []u16 {
	v: [dynamic]u16
	append(&v, 0, 1, 2, 389, 390)
	for i in 0 ..= min(count, MAX_GLYPHS) {
		append(&v, u16(min(391 + i, u32(max(u16)))))
	}
	return v[:]
}

// ---- the table walks ----

// `Cff::read` or `Cff2::read` of `table`.
dump_table :: proc(d: ^strings.Builder, table: []u8, is_cff2: bool) {
	if is_cff2 {
		cff2, err := font_read_read(Cff2, Font_Data{table})
		if err != nil {
			strings.write_string(d, "cff2 err ")
			read_error_format(d, err)
			strings.write_byte(d, '\n')
		} else {
			header := &cff2.header
			fmt.sbprintf(
				d,
				"cff2 header=%d.%d size=%d top=",
				cff2_header_major_version(header),
				cff2_header_minor_version(header),
				cff2_header_header_size(header),
			)
			write_hex(d, cff2_top_dict_data(&cff2))
			global_subrs := cff2.global_subrs
			fmt.sbprintf(d, " gsubrs=%d\n", v2_index_count(&global_subrs))
		}
		return
	}
	cff, err := font_read_read(Cff, Font_Data{table})
	if err != nil {
		strings.write_string(d, "cff err ")
		read_error_format(d, err)
		strings.write_byte(d, '\n')
		return
	}
	header := cff.header
	names := cff.names
	top_dicts := cff.top_dicts
	strings_ := cff.strings
	global_subrs := cff.global_subrs
	fmt.sbprintf(
		d,
		"cff header=%d.%d names=%d top_dicts=%d strings=%d gsubrs=%d\n",
		cff_header_major(&header),
		cff_header_minor(&header),
		v1_index_count(&names),
		v1_index_count(&top_dicts),
		v1_index_count(&strings_),
		v1_index_count(&global_subrs),
	)
	for i in 0 ..= int(v1_index_count(&names)) {
		fmt.sbprintf(d, "  name %d ", i)
		name, ok := cff_name(&cff, i)
		write_opt_bytes(d, name, ok)
		strings.write_byte(d, '\n')
	}
	string_ids := sids(u32(v1_index_count(&strings_)))
	defer delete(string_ids, context.allocator)
	for sid in string_ids {
		fmt.sbprintf(d, "  string %d ", sid)
		s, ok := cff_string(&cff, Sid(sid))
		write_opt_bytes(d, s, ok)
		strings.write_byte(d, '\n')
	}
	for i in 0 ..= int(v1_index_count(&top_dicts)) {
		charset, ok := cff_charset(&cff, i)
		write_charset_line(d, fmt.tprintf("  charset %d", i), &charset, ok)
	}
}

write_ctor :: proc(d: ^strings.Builder, label: string, font: ^Cff_Font, err: Error) {
	fmt.sbprintf(d, "ctor %s ", label)
	if err != .None {
		fmt.sbprintf(d, "err %s\n", error_debug_name(err))
	} else {
		fmt.sbprintf(d, "ok version=%d upem=%d\n", cff_font_version(font), font.upem)
	}
}

path_lines :: proc(d: ^strings.Builder, elements: []Path_Element) {
	for el in elements {
		switch e in el {
		case Path_Element_Move_To:
			strings.write_string(d, "    m ")
			golden_f32(d, e.x)
			strings.write_byte(d, ' ')
			golden_f32(d, e.y)
		case Path_Element_Line_To:
			strings.write_string(d, "    l ")
			golden_f32(d, e.x)
			strings.write_byte(d, ' ')
			golden_f32(d, e.y)
		case Path_Element_Quad_To:
			strings.write_string(d, "    q ")
			golden_f32(d, e.cx0)
			strings.write_byte(d, ' ')
			golden_f32(d, e.cy0)
			strings.write_byte(d, ' ')
			golden_f32(d, e.x)
			strings.write_byte(d, ' ')
			golden_f32(d, e.y)
		case Path_Element_Curve_To:
			strings.write_string(d, "    c ")
			golden_f32(d, e.cx0)
			strings.write_byte(d, ' ')
			golden_f32(d, e.cy0)
			strings.write_byte(d, ' ')
			golden_f32(d, e.cx1)
			strings.write_byte(d, ' ')
			golden_f32(d, e.cy1)
			strings.write_byte(d, ' ')
			golden_f32(d, e.x)
			strings.write_byte(d, ' ')
			golden_f32(d, e.y)
		case Path_Element_Close:
			strings.write_string(d, "    z")
		}
		strings.write_byte(d, '\n')
	}
}

// The font `Cff_Font` builds over `table`: its constructors, properties,
// strings, charset and metadata, every subfont at every coordinate set, and
// every glyph's widths, extents and drawing.
dump_font :: proc(d: ^strings.Builder, table: []u8, is_cff2: bool, axes: int, head_upem: Maybe(i32)) {
	{
		f, e := cff_font_make(table, 0, nil)
		write_ctor(d, "new(0)", &f, e)
	}
	{
		f, e := cff_font_make(table, 1, nil)
		write_ctor(d, "new(1)", &f, e)
	}
	{
		f, e := cff_font_make(table, 65536, nil)
		write_ctor(d, "new(65536)", &f, e)
	}
	{
		f, e := cff_font_make_cff(table, 0, nil)
		write_ctor(d, "new_cff(0)", &f, e)
	}
	{
		f, e := cff_font_make_cff2(table, nil)
		write_ctor(d, "new_cff2", &f, e)
	}
	with_upem: Maybe(Cff_Font)
	if upem, ok := head_upem.?; ok {
		if f, e := cff_font_make(table, 0, upem); e == .None {
			with_upem = f
		}
	}
	if upem, ok := head_upem.?; ok {
		f, e := cff_font_make(table, 0, upem)
		write_ctor(d, fmt.tprintf("new(0,%d)", upem), &f, e)
	}
	cff, cff_err := cff_font_make(table, 0, nil)
	if cff_err != .None {
		return
	}
	strings_count: Maybe(u32)
	if s := cff_font_strings(&cff); s != nil {
		strings_count = cff_index_count(s)
	}
	fmt.sbprintf(
		d,
		"props version=%d upem=%d cid=%d glyphs=%d subfonts=%d gsubrs=%d charstrings=%d strings=",
		cff_font_version(&cff),
		cff.upem,
		1 if cff_font_is_cid(&cff) else 0,
		cff_font_num_glyphs(&cff),
		cff_font_num_subfonts(&cff),
		cff_index_count(&cff.global_subrs),
		cff_index_count(&cff.top_dict.charstrings),
	)
	if c, ok := strings_count.?; ok {
		fmt.sbprintf(d, "%d", c)
	} else {
		strings.write_byte(d, '-')
	}
	strings.write_string(d, " matrix=")
	write_matrix(d, cff_font_matrix(&cff))
	fmt.sbprintf(d, " vstore=%d data=%d\n", 1 if cff_font_var_store(&cff) != nil else 0, len(cff.data))
	string_ids := sids(strings_count.? or_else 0)
	defer delete(string_ids, context.allocator)
	for sid in string_ids {
		fmt.sbprintf(d, "  string %d ", sid)
		s, ok := cff_font_string(&cff, Sid(sid))
		write_opt_bytes(d, s, ok)
		strings.write_byte(d, '\n')
	}
	{
		charset, ok := cff_font_charset(&cff)
		write_charset_line(d, "  charset", &charset, ok)
	}
	if m, ok := cff_font_metadata(&cff); !ok {
		strings.write_string(d, "  metadata -\n")
	} else {
		strings.write_string(d, "  metadata name=")
		write_opt_str(d, m.name)
		strings.write_string(d, " version=")
		write_opt_str(d, m.version)
		strings.write_string(d, " notice=")
		write_opt_str(d, m.notice)
		strings.write_string(d, " copyright=")
		write_opt_str(d, m.copyright)
		strings.write_string(d, " full=")
		write_opt_str(d, m.full_name)
		strings.write_string(d, " family=")
		write_opt_str(d, m.family_name)
		strings.write_string(d, " weight=")
		write_opt_str(d, m.weight)
		strings.write_string(d, " bbox=")
		write_bbox_fixed(d, m.bbox)
		strings.write_string(d, " italic=")
		write_fixed(d, m.italic_angle)
		fmt.sbprintf(d, " pitch=%d upos=", 1 if m.is_fixed_pitch else 0)
		write_fixed(d, m.underline_position)
		strings.write_string(d, " uthick=")
		write_fixed(d, m.underline_thickness)
		strings.write_byte(d, '\n')
	}
	coords := coord_sets(is_cff2, axes)
	defer coord_sets_destroy(coords)
	for index_u32 in 0 ..= min(u32(cff_font_num_subfonts(&cff)), MAX_SUBFONTS) {
		index := u16(index_u32)
		for &cs in coords {
			if s, e := cff_font_subfont(&cff, index, cs.coords); e != .None {
				fmt.sbprintf(d, "subfont %d coords %s err %s\n", index, cs.label, error_debug_name(e))
			} else {
				fmt.sbprintf(d, "subfont %d coords %s ", index, cs.label)
				write_subfont(d, &s)
				strings.write_byte(d, '\n')
				for ppem in PPEMS {
					strings.write_string(d, "  transform ")
					write_ppem(d, ppem)
					strings.write_byte(d, ' ')
					write_transform(d, cff_font_transform(&cff, &s, ppem))
					strings.write_byte(d, '\n')
					if f, ok := &with_upem.?; ok {
						strings.write_string(d, "  transform-upem ")
						write_ppem(d, ppem)
						strings.write_byte(d, ' ')
						write_transform(d, cff_font_transform(f, &s, ppem))
						strings.write_byte(d, '\n')
					}
				}
			}
			if s, p, e := cff_font_subfont_hinted(&cff, index, cs.coords); e != .None {
				fmt.sbprintf(d, "  hinted err %s\n", error_debug_name(e))
			} else {
				strings.write_string(d, "  hinted ")
				write_subfont(d, &s)
				strings.write_string(d, " blues=")
				write_blues(d, &p.blues)
				strings.write_string(d, " fblues=")
				write_blues(d, &p.family_blues)
				strings.write_string(d, " oblues=")
				write_blues(d, &p.other_blues)
				strings.write_string(d, " foblues=")
				write_blues(d, &p.family_other_blues)
				strings.write_string(d, " scale=")
				write_fixed(d, p.blue_scale)
				strings.write_string(d, " shift=")
				write_fixed(d, p.blue_shift)
				strings.write_string(d, " fuzz=")
				write_fixed(d, p.blue_fuzz)
				fmt.sbprintf(d, " lang=%d\n", p.language_group)
			}
		}
	}
	for gid_u32 in 0 ..= min(cff_font_num_glyphs(&cff), MAX_GLYPHS) {
		glyph := font_types.Glyph_Id(gid_u32)
		index, index_ok := cff_font_subfont_index(&cff, glyph)
		if index_ok {
			fmt.sbprintf(d, "glyph %d subfont=%d\n", gid_u32, index)
		} else {
			fmt.sbprintf(d, "glyph %d subfont=-\n", gid_u32)
		}
		for &cs in coords {
			subfont, subfont_err := cff_font_subfont(&cff, index if index_ok else 0, cs.coords)
			if subfont_err != .None {
				fmt.sbprintf(d, "  at %s subfont err %s\n", cs.label, error_debug_name(subfont_err))
				continue
			}
			fmt.sbprintf(d, "  at %s\n", cs.label)
			if w, e := cff_font_evaluate_width(&cff, &subfont, glyph, cs.coords); e == .None {
				strings.write_string(d, "    width ")
				write_opt_fixed(d, w)
				strings.write_byte(d, '\n')
			} else {
				fmt.sbprintf(d, "    width err %s\n", error_debug_name(e))
			}
			{
				null_sink := charstring_null_sink_make()
				if w, e := cff_font_evaluate_charstring(&cff, &subfont, glyph, cs.coords, &null_sink.command_sink);
				   e == .None {
					strings.write_string(d, "    eval ")
					write_opt_fixed(d, w)
					strings.write_byte(d, '\n')
				} else {
					fmt.sbprintf(d, "    eval err %s\n", error_debug_name(e))
				}
			}
			for ppem in PPEMS {
				strings.write_string(d, "    advance ")
				write_ppem(d, ppem)
				if w, e := cff_font_advance(&cff, &subfont, glyph, cs.coords, ppem); e == .None {
					strings.write_byte(d, ' ')
					write_opt_f32(d, w)
					strings.write_byte(d, '\n')
				} else {
					fmt.sbprintf(d, " err %s\n", error_debug_name(e))
				}
			}
			if b, e := cff_font_evaluate_extents(&cff, &subfont, glyph, cs.coords); e == .None {
				strings.write_string(d, "    dextents ")
				if box, ok := b.?; ok {
					write_bbox_fixed(d, box)
				} else {
					strings.write_byte(d, '-')
				}
				strings.write_byte(d, '\n')
			} else {
				fmt.sbprintf(d, "    dextents err %s\n", error_debug_name(e))
			}
			for ppem in DRAW_PPEMS {
				strings.write_string(d, "    extents ")
				write_ppem(d, ppem)
				if b, e := cff_font_extents(&cff, &subfont, glyph, cs.coords, ppem); e == .None {
					strings.write_byte(d, ' ')
					if box, ok := b.?; ok {
						write_bbox_f32(d, box)
					} else {
						strings.write_byte(d, '-')
					}
					strings.write_byte(d, '\n')
				} else {
					fmt.sbprintf(d, " err %s\n", error_debug_name(e))
				}
			}
			for ppem in DRAW_PPEMS {
				strings.write_string(d, "    draw ")
				write_ppem(d, ppem)
				strings.write_byte(d, '\n')
				elements: [dynamic]Path_Element
				defer delete(elements)
				pen := dynamic_path_sink_make(&elements)
				w, e := cff_font_draw(&cff, &subfont, glyph, cs.coords, ppem, &pen.path_sink)
				path_lines(d, elements[:])
				if e == .None {
					strings.write_string(d, "    = ")
					write_opt_f32(d, w)
					strings.write_byte(d, '\n')
				} else {
					fmt.sbprintf(d, "    = err %s\n", error_debug_name(e))
				}
			}
		}
	}
}

// The walk of every `CFF ` and `CFF2` table of the file `data`; `any` is
// false when it has neither.
font_text :: proc(d: ^strings.Builder, name: string, data: []u8) -> (any: bool) {
	file, file_err := file_make(data)
	if file_err != nil {
		return false
	}
	fonts: [dynamic]Font_Ref
	defer delete(fonts)
	it := file_fonts(&file)
	for font, err in file_fonts_next(&it) {
		if err == nil {
			append(&fonts, font)
		}
	}
	for &font, member in fonts {
		axes := 0
		if fvar, fvar_err := table_provider_expect_table(&font, Fvar); fvar_err == nil {
			axes = int(fvar_axis_count(&fvar))
		}
		head_upem: Maybe(i32)
		if head, head_err := table_provider_expect_table(&font, Head); head_err == nil {
			head_upem = i32(head_units_per_em(&head))
		}
		Table_Kind :: struct {
			tag:     font_types.Tag,
			is_cff2: bool,
		}
		for kind in ([2]Table_Kind{{CFF_TAG, false}, {CFF2_TAG, true}}) {
			table_data := font_ref_table_data(&font, kind.tag) or_continue
			any = true
			table := table_data.bytes
			fmt.sbprintf(
				d,
				"font %s member %d %s len=%d axes=%d head_upem=",
				name,
				member,
				"CFF2" if kind.is_cff2 else "CFF",
				len(table),
				axes,
			)
			if upem, ok := head_upem.?; ok {
				fmt.sbprintf(d, "%d\n", upem)
			} else {
				strings.write_string(d, "-\n")
			}
			dump_table(d, table, kind.is_cff2)
			dump_font(d, table, kind.is_cff2, axes, head_upem)
		}
	}
	return any
}

// The text of the golden `testdata/<rel>` (free it with `delete`).
read_golden_text :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (text: string, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return "", false
	}
	return string(data), true
}

// The bytes of lowercase hex `s` (free them with `delete`).
parse_hex :: proc(s: string) -> (bytes_: []u8, ok: bool) {
	if len(s) % 2 != 0 {
		return nil, false
	}
	bytes_ = make([]u8, len(s) / 2)
	for i in 0 ..< len(bytes_) {
		v, v_ok := strconv.parse_uint(s[2 * i:2 * i + 2], 16)
		if !v_ok {
			delete(bytes_)
			return nil, false
		}
		bytes_[i] = u8(v)
	}
	return bytes_, true
}

// The corpus fonts with a `CFF ` or `CFF2` table, as fonts.txt lists them.
@(test)
port__ps__cff__font__corpus_fonts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	index, index_ok := read_golden_text(t, "cff-02/fonts.txt")
	if !index_ok {
		return
	}
	defer delete(index)
	listed := make(map[string]bool)
	defer delete(listed)
	rest := index
	for name in strings.split_lines_iterator(&rest) {
		listed[name] = true
	}
	checked := 0
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		defer delete(data)
		d := golden_dump_make()
		defer golden_dump_destroy(&d)
		has_cff := font_text(&d.text, entry.name, data)
		if entry.name in listed {
			testing.expectf(t, has_cff, "%s: no CFF or CFF2 table", entry.name)
			rel := fmt.tprintf("cff-02/%s.cff-font.txt", entry.name)
			golden_expect(t, rel, strings.to_string(d.text))
			checked += 1
		} else {
			testing.expectf(t, !has_cff, "%s has a CFF or CFF2 table but no golden", entry.name)
		}
	}
	if checked < len(listed) {
		log.infof("checked %d of the %d fonts of fonts.txt; the others are not on this machine", checked, len(listed))
	}
	testing.expect(t, checked > 0)
}

// The fonts of the font-test-data crate.
@(test)
port__ps__cff__font__test_fonts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for f in test_fonts {
		data := read_font_file(t, fmt.tprintf("testdata/%s", f.path)) or_continue
		defer delete(data)
		d := golden_dump_make()
		defer golden_dump_destroy(&d)
		has_cff := font_text(&d.text, f.name, data)
		testing.expectf(t, has_cff, "%s: a CFF or CFF2 table", f.name)
		golden_expect(t, fmt.tprintf("cff-02/%s.cff-font.txt", f.name), strings.to_string(d.text))
	}
}

// The table `tag` of the testdata font `rel` (relative to testdata/); it
// borrows `data`, which the caller frees.
table_of :: proc(t: ^testing.T, rel: string, tag: font_types.Tag) -> (data: []u8, table: []u8, ok: bool) {
	data = read_font_file(t, fmt.tprintf("testdata/%s", rel)) or_return
	font, font_err := font_ref_make(data)
	if !testing.expectf(t, font_err == nil, "%s: FontRef::new: %v", rel, font_err) {
		return data, nil, false
	}
	table_data, table_ok := font_ref_table_data(&font, tag)
	if !testing.expectf(t, table_ok, "%s: no table", rel) {
		return data, nil, false
	}
	return data, table_data.bytes, true
}

// FDSelect tables, every prefix of four real tables and synthesized CFF and
// CFF2 blobs, each with what this package makes of it.
@(test)
port__ps__cff__font__cases_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, golden_ok := read_golden_text(t, "cff-02/cases.txt")
	if !golden_ok {
		return
	}
	defer delete(golden)
	fdselect_lines: [dynamic]string
	defer delete(fdselect_lines)
	bytes_lines: [dynamic]string
	defer delete(bytes_lines)
	rest := golden
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "fdselect ") {
			append(&fdselect_lines, line)
		} else if strings.has_prefix(line, "bytes ") {
			append(&bytes_lines, line)
		}
	}
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	for line in fdselect_lines {
		fds, fds_ok := parse_hex(strings.trim_prefix(line, "fdselect "))
		if !testing.expectf(t, fds_ok, "%s: bad hex", line) {
			return
		}
		defer delete(fds)
		strings.write_string(&d.text, "fdselect ")
		write_hex(&d.text, fds)
		strings.write_byte(&d.text, '\n')
		sel, err := font_read_read(Fd_Select, Font_Data{fds})
		if err != nil {
			strings.write_string(&d.text, "  err ")
			read_error_format(&d.text, err)
			strings.write_byte(&d.text, '\n')
		} else {
			strings.write_string(&d.text, "  map")
			for gid in 0 ..< u32(48) {
				if fd, ok := fd_select_font_index(&sel, font_types.Glyph_Id(gid)); ok {
					fmt.sbprintf(&d.text, " %d", fd)
				} else {
					strings.write_string(&d.text, " -")
				}
			}
			strings.write_byte(&d.text, '\n')
		}
	}
	Cut_Table :: struct {
		label, rel: string,
		tag:        font_types.Tag,
	}
	cut_tables := [?]Cut_Table {
		{"noto", "cff-01/noto-serif-display-trimmed.ttf", CFF_TAG},
		{"material-matrix", "cff-02/material_icons_subset_matrix.ttf", CFF_TAG},
		{"cantarell", "cff-02/cantarell_vf_trimmed.ttf", CFF2_TAG},
	}
	for ct in cut_tables {
		data, table, ok := table_of(t, ct.rel, ct.tag)
		defer delete(data)
		if !ok {
			return
		}
		write_cuts(&d.text, ct.label, table)
	}
	write_cuts(&d.text, "example", example[:])
	for line in bytes_lines {
		// bytes <label> axes=<a> <hex>
		fields := strings.split(line, " ", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 4, "%s: bad line", line) {
			return
		}
		axes, axes_ok := strconv.parse_int(strings.trim_prefix(fields[2], "axes="))
		bytes, bytes_ok := parse_hex(fields[3])
		if !testing.expectf(t, axes_ok && bytes_ok, "%s: bad line", line) {
			return
		}
		defer delete(bytes)
		fmt.sbprintf(&d.text, "bytes %s axes=%d ", fields[1], axes)
		write_hex(&d.text, bytes)
		strings.write_byte(&d.text, '\n')
		is_cff2 := len(bytes) > 0 && bytes[0] == 2
		dump_table(&d.text, bytes, is_cff2)
		dump_font(&d.text, bytes, is_cff2, axes, nil)
	}
	golden_expect(t, "cff-02/cases.txt", strings.to_string(d.text))
}

// `cut <label> <n> <result>` for every prefix of `table`.
write_cuts :: proc(d: ^strings.Builder, label: string, table: []u8) {
	for n in 0 ..= len(table) {
		cut := table[:n]
		fmt.sbprintf(d, "cut %s %d ", label, n)
		f, e := cff_font_make(cut, 0, nil)
		if e != .None {
			fmt.sbprintf(d, "err %s\n", error_debug_name(e))
			continue
		}
		fmt.sbprintf(d, "ok glyphs=%d subfonts=%d charset=", cff_font_num_glyphs(&f), cff_font_num_subfonts(&f))
		if charset, ok := cff_font_charset(&f); ok {
			fmt.sbprintf(d, "%d", charset.num_glyphs)
		} else {
			strings.write_byte(d, '-')
		}
		strings.write_string(d, " sub0 ")
		if s, s_err := cff_font_subfont(&f, 0, nil); s_err == .None {
			write_subfont(d, &s)
		} else {
			fmt.sbprintf(d, "err %s", error_debug_name(s_err))
		}
		strings.write_byte(d, '\n')
	}
}
