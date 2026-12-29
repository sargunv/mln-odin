#+test
#+private file
package mln_third_party_read_fonts

// The fonts are under testdata/ (testdata/model-font-01/README.md says where
// each comes from).

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

AHEM :: "model-font-01/fonts/ahem.ttf"
TINOS_SUBSET :: "model-font-01/fonts/tinos_subset.ttf"
TTC :: "model-font-01/fonts/TTC.ttc"
VAZIRMATN_VAR :: "model-font-01/fonts/vazirmatn_var_trimmed.ttf"
CANTARELL_VF_TRIMMED :: "cff-02/cantarell_vf_trimmed.ttf"
MATERIAL_ICONS_SUBSET :: "cff-02/material_icons_subset.ttf"
NOTO_SERIF_REGULAR_SUBSET_PFA :: "type1-01/notoserif-regular.subset.pfa"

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

// A blob that owns a copy of `data`.
blob_copy :: proc(data: []u8) -> Blob {
	bytes_ := make([dynamic]u8, len(data))
	copy(bytes_[:], data)
	return blob_from_dynamic(bytes_)
}

same_bytes :: proc(a: []u8, a_ok: bool, b: []u8, b_ok: bool) -> bool {
	if a_ok != b_ok {
		return false
	}
	return !a_ok || string(a) == string(b)
}

// ---------------------------------------------------------------------------
// format.rs
// ---------------------------------------------------------------------------

@(test)
port__model__font__format__tests__check_formats :: proc(t: ^testing.T) {
	testkit.begin(t)
	material, material_ok := read_testdata(t, MATERIAL_ICONS_SUBSET)
	if !material_ok {
		return
	}
	defer delete(material)
	material_font, font_err := font_ref_make(material)
	testing.expect_value(t, font_err, nil)
	cff, cff_err := table_provider_cff(&material_font)
	testing.expect_value(t, cff_err, nil)
	pure_cff := cff_offset_data(&cff).bytes

	Pair :: struct {
		rel:      string,
		expected: Format,
	}
	pairs := [?]Pair {
		{CANTARELL_VF_TRIMMED, Format_Sfnt(1)},
		{TINOS_SUBSET, Format_Sfnt(1)},
		{"", Format_Cff(1)}, // pure_cff
		{TTC, Format_Sfnt(2)},
		{NOTO_SERIF_REGULAR_SUBSET_PFA, Format_Type1{}},
	}
	for pair in pairs {
		data := pure_cff
		owned: []u8
		if pair.rel != "" {
			ok: bool
			owned, ok = read_testdata(t, pair.rel)
			if !ok {
				continue
			}
			data = owned
		}
		format, ok := format_make(data)
		testing.expectf(t, ok, "%s: no format", pair.rel)
		testing.expect_value(t, format, pair.expected)
		delete(owned)
	}
	_, not_a_font := format_make(transmute([]u8)string("I'm not a font"))
	testing.expect(t, !not_a_font)
}

// ---------------------------------------------------------------------------
// Shaping and scaling data (model_font_interop.odin)
// ---------------------------------------------------------------------------

@(test)
port__model__font__interop__tests__recover_shaping_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	Shaping_Data :: struct {
		arg: i32,
	}
	data, data_ok := read_testdata(t, AHEM)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_make(source_from_blob(Blob(data)), 0)
	testing.expect(t, ok)
	defer font_destroy(&font)
	shaping := _get_or_init_shaping_data(&font, proc(arg: i32) -> support.Erased {
			return support.erased_make(Shaping_Data{arg = arg})
		}, -42)
	actual, is_shaping_data := support.erased_get(shaping, Shaping_Data)
	testing.expect(t, is_shaping_data)
	if is_shaping_data {
		testing.expect_value(t, actual.arg, -42)
	}
}

@(test)
port__model__font__interop__tests__scaling_data_is_per_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	Data :: struct {
		value: i32,
	}
	read :: proc(data: support.Erased) -> i32 {
		value, ok := support.erased_get(data, Data)
		return value.value if ok else min(i32)
	}
	make_data :: proc(n: i32) -> support.Erased {
		return support.erased_make(Data{n})
	}
	wght := [1]Variation{{tag = font_types.Tag{'w', 'g', 'h', 't'}, value = 700}}

	vazirmatn, vazirmatn_ok := read_testdata(t, VAZIRMATN_VAR)
	if !vazirmatn_ok {
		return
	}
	defer delete(vazirmatn)
	font, font_ok := font_make(source_from_blob(Blob(vazirmatn)), 0)
	testing.expect(t, font_ok)
	defer font_destroy(&font)
	bold := instance_builder_build(instance_builder_variations(font_instance_builder(&font), wght[:]))
	defer font_destroy(&bold)
	_ = _get_or_init_scaling_data(&font, make_data, i32(1))
	// A varied instance has its own, which its clones share.
	testing.expect_value(t, read(_get_or_init_scaling_data(&bold, make_data, i32(2))), 2)
	{
		bold_clone := font_clone(&bold)
		defer font_destroy(&bold_clone)
		testing.expect_value(t, read(_get_or_init_scaling_data(&bold_clone, make_data, i32(3))), 2)
	}
	// The default location's is the font's, reached from any instance.
	{
		default_instance := font_default_instance(&bold)
		defer font_destroy(&default_instance)
		testing.expect_value(t, read(_get_or_init_scaling_data(&default_instance, make_data, i32(4))), 1)
	}
	// A font without variations is always at its default location.
	ahem, ahem_ok := read_testdata(t, AHEM)
	if !ahem_ok {
		return
	}
	defer delete(ahem)
	plain, plain_ok := font_make(source_from_blob(Blob(ahem)), 0)
	testing.expect(t, plain_ok)
	defer font_destroy(&plain)
	_ = _get_or_init_scaling_data(&plain, make_data, i32(5))
	asked := instance_builder_build(instance_builder_variations(font_instance_builder(&plain), wght[:]))
	defer font_destroy(&asked)
	testing.expect_value(t, read(_get_or_init_scaling_data(&asked, make_data, i32(6))), 5)
}

@(test)
port__model__font__interop__tests__table_cache_host_shares_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, AHEM)
	if !data_ok {
		return
	}
	defer delete(data)
	font, ok := font_make(source_from_blob(Blob(data)), 0)
	testing.expect(t, ok)
	defer font_destroy(&font)
	host := _table_cache_host(&font)
	testing.expect(t, host != nil)
	defer support.arc_release(host)
	testing.expect(t, host != nil && host == font_tables(&font))
}

// ---------------------------------------------------------------------------
// tables.rs
// ---------------------------------------------------------------------------

// A font whose directory is out of order still finds its tables.
@(test)
port__model__font__tables__tests__unsorted_directory_finds_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, TINOS_SUBSET)
	if !data_ok {
		return
	}
	defer delete(data)
	count := int(u16(data[4]) << 8 | u16(data[5]))
	unsorted := make([dynamic]u8, 0, len(data))
	defer delete(unsorted)
	append(&unsorted, ..data[:12])
	for i := count - 1; i >= 0; i -= 1 {
		append(&unsorted, ..data[12 + 16 * i:][:16])
	}
	append(&unsorted, ..data[12 + 16 * count:])
	font, font_err := font_ref_make(unsorted[:])
	testing.expect_value(t, font_err, nil)
	testing.expect(t, !table_directory_is_sorted(&font.table_directory))
	tables, ok := tables_make(source_from_blob(blob_copy(unsorted[:])), 0)
	testing.expect(t, ok)
	defer tables_destroy(&tables)
	{
		head, head_err := table_provider_head(&tables)
		font_head, font_head_err := table_provider_head(&font)
		testing.expect(t, same_bytes(head.data.data, head_err == nil, font_head.data.data, font_head_err == nil))
	}
	_, cmap_err := table_provider_cmap(&tables)
	testing.expect_value(t, cmap_err, nil)
	_, hmtx_err := table_provider_hmtx(&tables)
	testing.expect_value(t, hmtx_err, nil)
	_, name_err := table_provider_name(&tables)
	testing.expect_value(t, name_err, nil)
	_, glyf_err := table_provider_glyf(&tables)
	testing.expect_value(t, glyf_err, nil)
	_, loca_err := table_provider_loca(&tables, nil)
	testing.expect_value(t, loca_err, nil)
}

@(test)
port__model__font__tables__tests__missing_tables_are_missing :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, AHEM)
	if !data_ok {
		return
	}
	defer delete(data)
	tables, ok := tables_make(source_from_blob(Blob(data)), 0)
	testing.expect(t, ok)
	defer tables_destroy(&tables)
	_, cbdt_err := table_provider_cbdt(&tables)
	_, cbdt_missing := cbdt_err.(Read_Error_Table_Is_Missing)
	testing.expect(t, cbdt_missing)
	_, cff_err := table_provider_cff(&tables)
	_, cff_missing := cff_err.(Read_Error_Table_Is_Missing)
	testing.expect(t, cff_missing)
	// No proc reads the `DSIG` table, so it is missing exactly when its slot
	// holds no data.
	_, dsig_ok := tables_dsig_data(&tables)
	testing.expect(t, !dsig_ok)
}

// The captures of the table functions over a face.
Face_Fn_Env :: struct {
	data:  []u8, // Owned: freed by `face_fn_drop`.
	index: u32,
	calls: ^Calls, // Borrowed: valid while the table function lives; nil when not counted.
}

// How often a table function was called for each tag, in first-call order.
Calls :: struct {
	mutex:   sync.Mutex,
	entries: [dynamic]Call,
}

Call :: struct {
	tag: font_types.Tag,
	n:   u32,
}

// A table function over face `index` of a copy of `data`. Counts its calls in
// `calls` when that is set.
face_table_function :: proc(data: []u8, index: u32, calls: ^Calls) -> Table_Function {
	owned := make([]u8, len(data))
	copy(owned, data)
	table_fn := support.arc_closure_create(
		Face_Fn_Env{data = owned, index = index, calls = calls},
		Table_Fn(proc(env: rawptr, tag: font_types.Tag) -> (blob: Blob, ok: bool) {
				e := (^Face_Fn_Env)(env)
				if e.calls != nil {
					sync.mutex_lock(&e.calls.mutex)
					found := false
					for &call in e.calls.entries {
						if call.tag == tag {
							call.n += 1
							found = true
							break
						}
					}
					if !found {
						append(&e.calls.entries, Call{tag, 1})
					}
					sync.mutex_unlock(&e.calls.mutex)
				}
				font, font_err := font_ref_from_index(e.data, e.index)
				if font_err != nil {
					return {}, false
				}
				table, found := font_ref_data_for_tag(&font, tag)
				if !found {
					return {}, false
				}
				return blob_copy(table.bytes), true
			}),
		proc(env: ^Face_Fn_Env) {
			delete(env.data)
		},
	)
	return table_function_make(table_fn)
}

@(test)
port__model__font__tables__tests__table_function_matches_font_ref :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, AHEM)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	testing.expect_value(t, font_err, nil)
	table_fn := face_table_function(data, 0, nil)
	tables, ok := tables_make(Source(table_fn), 0)
	testing.expect(t, ok)
	defer tables_destroy(&tables)
	Case :: struct {
		data: proc(self: ^Tables) -> (data: []u8, ok: bool),
		tag:  font_types.Tag,
	}
	cases := [?]Case {
		{tables_gasp_data, font_types.Tag{'g', 'a', 's', 'p'}},
		{tables_glyf_data, font_types.Tag{'g', 'l', 'y', 'f'}},
		{tables_hmtx_data, font_types.Tag{'h', 'm', 't', 'x'}},
	}
	for c in cases {
		table_data, table_ok := c.data(&tables)
		font_ref_data, font_ref_ok := font_ref_data_for_tag(&font, c.tag)
		testing.expect(t, same_bytes(table_data, table_ok, font_ref_data.bytes, font_ref_ok))
	}
}

// ---------------------------------------------------------------------------
// Ownership
// ---------------------------------------------------------------------------

// A cloned blob shares the bytes and outlives the original.
@(test)
port__model__font__blob__clones_share_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_ := make([dynamic]u8, 0, 3)
	append(&bytes_, 1, 2, 3)
	blob := blob_from_dynamic(bytes_)
	clone := blob_clone(blob)
	testing.expect(t, raw_data(blob_bytes(blob)) == raw_data(blob_bytes(clone)))
	blob_destroy(&blob)
	testing.expect_value(t, string(blob_bytes(clone)), "\x01\x02\x03")
	blob_destroy(&clone)
	static_bytes := [2]u8{4, 5}
	borrowed := Blob(static_bytes[:])
	borrowed_clone := blob_clone(borrowed)
	testing.expect(t, raw_data(blob_bytes(borrowed_clone)) == raw_data(static_bytes[:]))
	blob_destroy(&borrowed_clone)
	blob_destroy(&borrowed)
}

// Clones of a table function share the tables its callback provided, so it
// runs once per tag.
@(test)
port__model__font__tables__table_function_clones_share_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, AHEM)
	if !data_ok {
		return
	}
	defer delete(data)
	calls: Calls
	defer delete(calls.entries)
	table_fn := face_table_function(data, 0, &calls)
	defer table_function_destroy(&table_fn)
	a, a_ok := tables_make(Source(table_function_clone(table_fn)), 0)
	testing.expect(t, a_ok)
	defer tables_destroy(&a)
	b, b_ok := tables_make(source_clone(Source(table_fn)), 3)
	testing.expect(t, b_ok)
	defer tables_destroy(&b)
	head_a, head_a_err := table_provider_head(&a)
	head_b, head_b_err := table_provider_head(&b)
	testing.expect_value(t, head_a_err, nil)
	testing.expect_value(t, head_b_err, nil)
	testing.expect(t, raw_data(head_a.data.data) == raw_data(head_b.data.data))
	testing.expect_value(t, len(calls.entries), 1)
	if len(calls.entries) == 1 {
		testing.expect_value(t, calls.entries[0], Call{font_types.Tag{'h', 'e', 'a', 'd'}, 1})
	}
}

// A table cache keeps the shared tables alive after the font lets go of
// them, and reads through the tables' validation flags.
@(test)
port__model__font__cache__table_cache_holds_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAZIRMATN_VAR)
	if !data_ok {
		return
	}
	defer delete(data)
	tables, ok := tables_make(source_from_blob(blob_copy(data)), 0)
	testing.expect(t, ok)
	shared := support.arc_create(tables, tables_destroy)
	gvar_table, has_gvar := gvar_table_read(shared)
	gvar := Table_Cache(Selected_Gvar) {
		yokeable = gvar_table,
		cart     = support.arc_clone(shared),
	}
	glyf_loca_tables, has_glyf_loca := glyf_loca_read(shared)
	glyf_loca := Table_Cache(Glyf_Loca) {
		yokeable = glyf_loca_tables,
		cart     = support.arc_clone(shared),
	}
	support.arc_release(shared)
	defer table_cache_destroy(&gvar)
	defer table_cache_destroy(&glyf_loca)
	testing.expect(t, has_gvar)
	pair := table_cache_get(&glyf_loca)
	testing.expect(t, has_glyf_loca)
	if has_glyf_loca {
		glyf_data, glyf_ok := tables_glyf_data(glyf_loca.cart)
		testing.expect(t, glyf_ok && raw_data(pair.glyf.data.data) == raw_data(glyf_data))
	}
}

// Every cache's read finds its tables in a font that has them, and leaves a
// font without them empty.
@(test)
port__model__font__cache__reads_find_their_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	Font_Case :: struct {
		rel:                                          string,
		glyf_loca, hvar, vvar, gvar, cff2, cff, vorg: bool,
		colr, cpal, sbix, cbdt, ebdt:                 bool,
	}
	cases := [?]Font_Case {
		{rel = VAZIRMATN_VAR, glyf_loca = true, hvar = true, gvar = true},
		{rel = AHEM, glyf_loca = true},
		{rel = CANTARELL_VF_TRIMMED, hvar = true, cff2 = true},
		{rel = MATERIAL_ICONS_SUBSET, cff = true},
		{rel = "colr-01/colr_1.ttf", glyf_loca = true, colr = true, cpal = true},
		{rel = "cff-02/NotoSansJP-Regular.subset.otf", cff = true, vorg = true},
		{rel = "axis-tables-01/standin-cff2-vvar.ttf", vvar = true},
		{rel = "bitmap-01/fonts/standin-cbdt.ttf", cbdt = true},
		{rel = "bitmap-01/fonts/synth-bitmaps.ttf", sbix = true, cbdt = true, ebdt = true},
	}
	for c in cases {
		data := read_testdata(t, c.rel) or_continue
		defer delete(data)
		tables, ok := tables_make(source_from_blob(Blob(data)), 0)
		testing.expectf(t, ok, "%s: no tables", c.rel)
		defer tables_destroy(&tables)
		_, glyf_loca := glyf_loca_read(&tables)
		testing.expectf(t, glyf_loca == c.glyf_loca, "%s: glyf_loca %v", c.rel, glyf_loca)
		_, hvar := hvar_table_read(&tables)
		testing.expectf(t, hvar == c.hvar, "%s: hvar %v", c.rel, hvar)
		_, vvar := vvar_table_read(&tables)
		testing.expectf(t, vvar == c.vvar, "%s: vvar %v", c.rel, vvar)
		_, gvar := gvar_table_read(&tables)
		testing.expectf(t, gvar == c.gvar, "%s: gvar %v", c.rel, gvar)
		_, cff2 := cff2_font_read(&tables)
		testing.expectf(t, cff2 == c.cff2, "%s: cff2 %v", c.rel, cff2)
		_, cff := cff_font_read(&tables)
		testing.expectf(t, cff == c.cff, "%s: cff %v", c.rel, cff)
		_, vorg := vorg_table_read(&tables)
		testing.expectf(t, vorg == c.vorg, "%s: vorg %v", c.rel, vorg)
		_, colr := colr_tables_read(&tables)
		testing.expectf(t, colr == c.colr, "%s: colr %v", c.rel, colr)
		_, cpal := cpal_table_read(&tables)
		testing.expectf(t, cpal == c.cpal, "%s: cpal %v", c.rel, cpal)
		_, sbix := sbix_table_read(&tables)
		testing.expectf(t, sbix == c.sbix, "%s: sbix %v", c.rel, sbix)
		_, cbdt := cbdt_tables_read(&tables)
		testing.expectf(t, cbdt == c.cbdt, "%s: cbdt %v", c.rel, cbdt)
		_, ebdt := ebdt_tables_read(&tables)
		testing.expectf(t, ebdt == c.ebdt, "%s: ebdt %v", c.rel, ebdt)
	}
}

// ---------------------------------------------------------------------------
// The golden test (testdata/model-font-01/README.md)
// ---------------------------------------------------------------------------

// The synthesized fonts of the other sets of goldens, then this set's own.
@(rodata)
other_fonts := [?]string {
	"metrics-tables-01/synth-metrics-a.ttf",
	"metrics-tables-01/synth-metrics-b.ttf",
	"glyf-outline-01/standin-glyf-components.ttf",
	"glyf-outline-01/standin-outlines-extended.ttf",
	"glyf-outline-01/standin-outlines-extended-metrics.ttf",
	"axis-tables-01/synth-axes-a.ttf",
	"axis-tables-01/standin-cff2-vvar.ttf",
	"axis-tables-01/standin-cvar.ttf",
	"bitmap-01/fonts/standin-cbdt.ttf",
	"bitmap-01/fonts/standin-embedded-bitmaps.ttf",
	"bitmap-01/fonts/synth-bitmaps.ttf",
	"cff-02/NotoSansJP-Regular.subset.otf",
	"cff-02/NotoSansJP-VF.subset.otf",
	"cff-02/cantarell_vf_trimmed.ttf",
	"cff-02/material_icons_subset.ttf",
	"cmap-01/synth-cmap-dmap.ttf",
	"cmap-01/standin-vorg.ttf",
	"colr-01/colr_1.ttf",
	"varc-01/synth-varc-cjk.ttf",
	"aat-02/standin-morx-one.ttf",
	"type1-01/notoserif-regular.subset.pfa",
	"model-font-01/fonts/ahem.ttf",
	"model-font-01/fonts/tinos_subset.ttf",
	"model-font-01/fonts/TTC.ttc",
	"model-font-01/fonts/vazirmatn_var_trimmed.ttf",
	"model-font-01/fonts/synth-model-tables.ttf",
	"model-font-01/fonts/synth-model-tables-unsorted.ttf",
	"model-font-01/fonts/synth-model-tables.ttc",
}

fnv1a64 :: proc(bytes_: []u8) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

// A tag's bytes, with `\xNN` for any outside printable ASCII.
tag_text :: proc(tag: font_types.Tag) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in tag {
		if c >= 0x20 && c < 0x7f {
			strings.write_byte(&b, c)
		} else {
			fmt.sbprintf(&b, "\\x%02x", c)
		}
	}
	return strings.to_string(b)
}

// Each kept slot's tag and data proc, in `Per_Table_Data`'s order.
Slot :: struct {
	tag:  font_types.Tag,
	data: proc(self: ^Tables) -> (data: []u8, ok: bool),
}

@(rodata)
slots := [?]Slot {
	{{'a', 'n', 'k', 'r'}, tables_ankr_data},
	{{'a', 'v', 'a', 'r'}, tables_avar_data},
	{{'C', 'F', 'F', ' '}, tables_cff_data},
	{{'C', 'F', 'F', '2'}, tables_cff2_data},
	{{'C', 'B', 'D', 'T'}, tables_cbdt_data},
	{{'C', 'B', 'L', 'C'}, tables_cblc_data},
	{{'C', 'O', 'L', 'R'}, tables_colr_data},
	{{'c', 'm', 'a', 'p'}, tables_cmap_data},
	{{'c', 'v', 'a', 'r'}, tables_cvar_data},
	{{'c', 'v', 't', ' '}, tables_cvt_data},
	{{'D', 'M', 'A', 'P'}, tables_dmap_data},
	{{'D', 'S', 'I', 'G'}, tables_dsig_data},
	{{'E', 'B', 'D', 'T'}, tables_ebdt_data},
	{{'E', 'B', 'L', 'C'}, tables_eblc_data},
	{{'f', 'e', 'a', 't'}, tables_feat_data},
	{{'f', 'p', 'g', 'm'}, tables_fpgm_data},
	{{'f', 'v', 'a', 'r'}, tables_fvar_data},
	{{'g', 'a', 's', 'p'}, tables_gasp_data},
	{{'G', 'D', 'E', 'F'}, tables_gdef_data},
	{{'g', 'l', 'y', 'f'}, tables_glyf_data},
	{{'G', 'L', 'Y', 'F'}, tables_glyf_extended_data},
	{{'G', 'P', 'O', 'S'}, tables_gpos_data},
	{{'G', 'S', 'U', 'B'}, tables_gsub_data},
	{{'g', 'v', 'a', 'r'}, tables_gvar_data},
	{{'G', 'V', 'A', 'R'}, tables_gvar_extended_data},
	{{'h', 'd', 'm', 'x'}, tables_hdmx_data},
	{{'h', 'e', 'a', 'd'}, tables_head_data},
	{{'h', 'h', 'e', 'a'}, tables_hhea_data},
	{{'H', 'H', 'E', 'A'}, tables_hhea_extended_data},
	{{'h', 'm', 't', 'x'}, tables_hmtx_data},
	{{'H', 'M', 'T', 'X'}, tables_hmtx_extended_data},
	{{'H', 'V', 'A', 'R'}, tables_hvar_data},
	{{'k', 'e', 'r', 'n'}, tables_kern_data},
	{{'k', 'e', 'r', 'x'}, tables_kerx_data},
	{{'l', 'o', 'c', 'a'}, tables_loca_data},
	{{'L', 'O', 'C', 'A'}, tables_loca_extended_data},
	{{'l', 't', 'a', 'g'}, tables_ltag_data},
	{{'m', 'a', 'x', 'p'}, tables_maxp_data},
	{{'M', 'A', 'X', 'P'}, tables_maxp_extended_data},
	{{'m', 'o', 'r', 't'}, tables_mort_data},
	{{'m', 'o', 'r', 'x'}, tables_morx_data},
	{{'M', 'V', 'A', 'R'}, tables_mvar_data},
	{{'n', 'a', 'm', 'e'}, tables_name_data},
	{{'O', 'S', '/', '2'}, tables_os2_data},
	{{'p', 'o', 's', 't'}, tables_post_data},
	{{'p', 'r', 'e', 'p'}, tables_prep_data},
	{{'s', 'b', 'i', 'x'}, tables_sbix_data},
	{{'S', 'T', 'A', 'T'}, tables_stat_data},
	{{'t', 'r', 'a', 'k'}, tables_trak_data},
	{{'V', 'A', 'R', 'C'}, tables_varc_data},
	{{'v', 'h', 'e', 'a'}, tables_vhea_data},
	{{'V', 'H', 'E', 'A'}, tables_vhea_extended_data},
	{{'v', 'm', 't', 'x'}, tables_vmtx_data},
	{{'V', 'M', 'T', 'X'}, tables_vmtx_extended_data},
	{{'V', 'O', 'R', 'G'}, tables_vorg_data},
	{{'V', 'V', 'A', 'R'}, tables_vvar_data},
}

err_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "err ")
	read_error_format(&b, err)
	return strings.to_string(b)
}

// A table summarized by its offset data's length.
len_of :: proc(value: $T, err: Read_Error) -> string {
	if err != nil {
		return err_text(err)
	}
	value := value
	when T == Cff {
		return fmt.tprintf("ok len=%d", len(cff_offset_data(&value).bytes))
	} else when T == Cff2 {
		return fmt.tprintf("ok len=%d", len(cff2_offset_data(&value).bytes))
	} else {
		return fmt.tprintf("ok len=%d", len(value.data.data))
	}
}

loca_text :: proc(value: Loca, err: Read_Error) -> string {
	if err != nil {
		return err_text(err)
	}
	value := value
	return fmt.tprintf("ok len=%d", loca_len(&value))
}

// `Original` or `Extended` and the selected table's length.
selected_text :: proc(original: $O, extended: $E, is_extended: bool, err: Read_Error) -> string {
	if err != nil {
		return err_text(err)
	}
	if is_extended {
		return fmt.tprintf("ok extended len=%d", len(extended.data.data))
	}
	return fmt.tprintf("ok original len=%d", len(original.data.data))
}

records_text :: proc(value: Glyph_Metric_Records, err: Read_Error) -> string {
	if err != nil {
		return err_text(err)
	}
	value := value
	return fmt.tprintf("ok long=%d bearings=%d", len(value.metrics), len(value.bearings))
}

Accessor :: struct {
	name: string,
	text: string,
}

// Every `TableProvider` accessor `Tables` overrides, in tables.rs's order,
// then the default procs that compose them. The texts are temporary.
accessors :: proc(p: ^Tables) -> []Accessor {
	out := make([dynamic]Accessor, context.temp_allocator)
	add :: proc(out: ^[dynamic]Accessor, name: string, text: string) {
		append(out, Accessor{name, text})
	}
	{v, e := table_provider_head(p); add(&out, "head", len_of(v, e))}
	{v, e := table_provider_name(p); add(&out, "name", len_of(v, e))}
	{v, e := table_provider_hhea(p); add(&out, "hhea", len_of(v, e))}
	{v, e := table_provider_vhea(p); add(&out, "vhea", len_of(v, e))}
	{v, e := table_provider_hhea_extended(p); add(&out, "hhea_extended", len_of(v, e))}
	{v, e := table_provider_vhea_extended(p); add(&out, "vhea_extended", len_of(v, e))}
	{v, e := table_provider_hmtx(p); add(&out, "hmtx", len_of(v, e))}
	{v, e := table_provider_hmtx_extended(p); add(&out, "hmtx_extended", len_of(v, e))}
	{v, e := table_provider_hdmx(p); add(&out, "hdmx", len_of(v, e))}
	{v, e := table_provider_vmtx(p); add(&out, "vmtx", len_of(v, e))}
	{v, e := table_provider_vmtx_extended(p); add(&out, "vmtx_extended", len_of(v, e))}
	{v, e := table_provider_vorg(p); add(&out, "vorg", len_of(v, e))}
	{v, e := table_provider_fvar(p); add(&out, "fvar", len_of(v, e))}
	{v, e := table_provider_avar(p); add(&out, "avar", len_of(v, e))}
	{v, e := table_provider_hvar(p); add(&out, "hvar", len_of(v, e))}
	{v, e := table_provider_vvar(p); add(&out, "vvar", len_of(v, e))}
	{v, e := table_provider_mvar(p); add(&out, "mvar", len_of(v, e))}
	{v, e := table_provider_maxp(p); add(&out, "maxp", len_of(v, e))}
	{v, e := table_provider_maxp_extended(p); add(&out, "maxp_extended", len_of(v, e))}
	{v, e := table_provider_os2(p); add(&out, "os2", len_of(v, e))}
	{v, e := table_provider_post(p); add(&out, "post", len_of(v, e))}
	{v, e := table_provider_gasp(p); add(&out, "gasp", len_of(v, e))}
	{v, e := table_provider_loca(p, nil); add(&out, "loca", loca_text(v, e))}
	{v, e := table_provider_loca(p, false); add(&out, "loca_short", loca_text(v, e))}
	{v, e := table_provider_loca(p, true); add(&out, "loca_long", loca_text(v, e))}
	{v, e := table_provider_glyf(p); add(&out, "glyf", len_of(v, e))}
	{v, e := table_provider_glyf_extended(p); add(&out, "glyf_extended", len_of(v, e))}
	{v, e := table_provider_loca_extended(p, nil); add(&out, "loca_extended", loca_text(v, e))}
	{v, e := table_provider_gvar(p); add(&out, "gvar", len_of(v, e))}
	{v, e := table_provider_gvar_extended(p); add(&out, "gvar_extended", len_of(v, e))}
	{
		v, e := table_provider_cvt(p)
		add(&out, "cvt", err_text(e) if e != nil else fmt.tprintf("ok len=%d", len(v)))
	}
	{
		v, e := table_provider_fpgm(p)
		add(&out, "fpgm", err_text(e) if e != nil else fmt.tprintf("ok len=%d", len(v)))
	}
	{
		v, e := table_provider_prep(p)
		add(&out, "prep", err_text(e) if e != nil else fmt.tprintf("ok len=%d", len(v)))
	}
	{v, e := table_provider_cvar(p); add(&out, "cvar", len_of(v, e))}
	{v, e := table_provider_cff(p); add(&out, "cff", len_of(v, e))}
	{v, e := table_provider_cff2(p); add(&out, "cff2", len_of(v, e))}
	{v, e := table_provider_cmap(p); add(&out, "cmap", len_of(v, e))}
	{v, e := table_provider_dmap(p); add(&out, "dmap", len_of(v, e))}
	{v, e := table_provider_gdef(p); add(&out, "gdef", len_of(v, e))}
	{v, e := table_provider_gpos(p); add(&out, "gpos", len_of(v, e))}
	{v, e := table_provider_gsub(p); add(&out, "gsub", len_of(v, e))}
	{v, e := table_provider_feat(p); add(&out, "feat", len_of(v, e))}
	{v, e := table_provider_ltag(p); add(&out, "ltag", len_of(v, e))}
	{v, e := table_provider_ankr(p); add(&out, "ankr", len_of(v, e))}
	{v, e := table_provider_trak(p); add(&out, "trak", len_of(v, e))}
	{v, e := table_provider_morx(p); add(&out, "morx", len_of(v, e))}
	{v, e := table_provider_mort(p); add(&out, "mort", len_of(v, e))}
	{v, e := table_provider_kerx(p); add(&out, "kerx", len_of(v, e))}
	{_, e := table_provider_kern(p); add(&out, "kern", err_text(e) if e != nil else "ok ")}
	{v, e := table_provider_colr(p); add(&out, "colr", len_of(v, e))}
	{v, e := table_provider_cblc(p); add(&out, "cblc", len_of(v, e))}
	{v, e := table_provider_cbdt(p); add(&out, "cbdt", len_of(v, e))}
	{v, e := table_provider_eblc(p); add(&out, "eblc", len_of(v, e))}
	{v, e := table_provider_ebdt(p); add(&out, "ebdt", len_of(v, e))}
	{v, e := table_provider_sbix(p); add(&out, "sbix", len_of(v, e))}
	{v, e := table_provider_varc(p); add(&out, "varc", len_of(v, e))}
	{
		v, e := table_provider_selected_hhea(p)
		original, _ := v.(Hhea)
		extended, is_extended := v.(Hhea_Extended)
		add(&out, "selected_hhea", selected_text(original, extended, is_extended, e))
	}
	{
		v, e := table_provider_selected_vhea(p)
		original, _ := v.(Vhea)
		extended, is_extended := v.(Vhea_Extended)
		add(&out, "selected_vhea", selected_text(original, extended, is_extended, e))
	}
	{v, e := table_provider_h_glyph_metric_records(p); add(&out, "h_glyph_metric_records", records_text(v, e))}
	{v, e := table_provider_v_glyph_metric_records(p); add(&out, "v_glyph_metric_records", records_text(v, e))}
	{
		v, e := table_provider_selected_maxp(p)
		original, _ := v.(Maxp)
		extended, is_extended := v.(Maxp_Extended)
		add(&out, "selected_maxp", selected_text(original, extended, is_extended, e))
	}
	{
		g, l, e := table_provider_selected_glyf_loca(p, nil)
		add(
			&out,
			"selected_glyf_loca",
			err_text(e) if e != nil else fmt.tprintf("ok glyf=%d loca=%d", len(g.data.data), loca_len(&l)),
		)
	}
	{
		v, e := table_provider_selected_gvar(p)
		original, _ := v.(Gvar)
		extended, is_extended := v.(Gvar_Extended)
		add(&out, "selected_gvar", selected_text(original, extended, is_extended, e))
	}
	return out[:]
}

dump_tables :: proc(d: ^Golden_Dump, tables: ^Tables) {
	for slot in slots {
		name := tag_text(slot.tag)
		if data, ok := slot.data(tables); ok {
			golden_line(d, "  slot %s len=%d fnv=%016x", name, len(data), fnv1a64(data))
		} else {
			golden_line(d, "  slot %s -", name)
		}
	}
	first := accessors(tables)
	for a in first {
		golden_line(d, "  %s %s", a.name, a.text)
	}
	second := accessors(tables)
	same := true
	for a, i in first {
		if a.text != second[i].text {
			same = false
			golden_line(d, "  again %s %s", a.name, second[i].text)
		}
	}
	if same {
		golden_line(d, "  again same")
	}
}

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file len=%d fnv=%016x", len(data), fnv1a64(data))
	format, has_format := format_make(data)
	if has_format {
		b := strings.builder_make(context.temp_allocator)
		format_debug_format(&b, format)
		golden_line(
			d,
			"format %s is_sfnt=%v num_fonts=%d",
			strings.to_string(b),
			format_is_sfnt(format),
			format_num_fonts(format),
		)
	} else {
		golden_line(d, "format none")
	}
	faces := min(format_num_fonts(format) if has_format else 1, 64)
	for index in 0 ..= faces {
		// A blob source: shared bytes.
		golden_line(d, "blob index=%d", index)
		if tables, ok := tables_make(source_from_blob(blob_copy(data)), index); ok {
			dump_tables(d, &tables)
			tables_destroy(&tables)
		} else {
			golden_line(d, "  none")
		}
		// A static blob builds the same tables; say only whether it does.
		{
			tables, ok := tables_make(source_from_blob(Blob(data)), index)
			golden_line(d, "static index=%d %s", index, "some" if ok else "none")
			tables_destroy(&tables)
		}
		// A table function over the face.
		golden_line(d, "function index=%d", index)
		if _, face_err := font_ref_from_index(data, index); face_err != nil {
			golden_line(d, "  no face")
			continue
		}
		calls: Calls
		table_fn := face_table_function(data, index, &calls)
		// A table function always builds tables.
		tables, _ := tables_make(Source(table_function_clone(table_fn)), index + 7)
		dump_tables(d, &tables)
		tables_destroy(&tables)
		table_function_destroy(&table_fn)
		for call in calls.entries {
			golden_line(d, "  calls %s %d", tag_text(call.tag), call.n)
		}
		delete(calls.entries)
	}
}

check_dump :: proc(t: ^testing.T, name: string, data: []u8) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_file(&d, data)
	golden_expect(t, fmt.tprintf("model-font-01/%s.model-font.txt", name), strings.to_string(d.text))
	free_all(context.temp_allocator)
}

@(test)
port__model__font__tables__corpus_matches_read_fonts :: proc(t: ^testing.T) {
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

// Fonts whose mutants (`golden_expect_mutants`) are dumped.
@(rodata)
mutant_fonts := [?]string {
	"model-font-01/fonts/synth-model-tables.ttf",
	"model-font-01/fonts/TTC.ttc",
	"model-font-01/fonts/vazirmatn_var_trimmed.ttf",
	"model-charmap-01/fonts/synth-charmap-uvs-dmap.ttf",
	"model-bitmap-01/fonts/synth-model-bitmaps.ttf",
	"model-varc-01/fonts/varc-ac01-conditional.ttf",
	"metrics-tables-01/synth-metrics-a.ttf",
	"cff-02/NotoSansJP-VF.subset.otf",
	"cmap-01/standin-vorg.ttf",
	"crates/core/engine/tests/fixtures/bare.cff",
}

// Fonts with a few bytes overwritten, or cut short, read the same way.
@(test)
port__model__font__tables__mutants_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_expect_mutants(t, "model-font-01", mutant_fonts[:], 48, proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
		dump_file(d, data)
	})
}
