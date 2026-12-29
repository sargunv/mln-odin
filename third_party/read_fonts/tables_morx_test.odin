#+test
#+private file
package mln_third_party_read_fonts

// The oracle writes the fonts of these tests,
// testdata/aat-02/standin-morx-*.ttf, and checks them against the asserts below
// (testdata/aat-02/README.md).
//
// The golden tests build the text that the oracle writes, through this package,
// and compare it with `testdata/aat-02/` (`golden_expect`).

import "base:runtime"
import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// A stand-in font of `testdata/aat-02/`; free the bytes with `delete`.
read_standin :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/aat-02/", name}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// The font's first chain; fails the test when it does not read.
first_chain :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (chain: Morx_Chain, ok: bool) {
	font, font_err := font_ref_make(data)
	if !testing.expect_value(t, font_err, nil, loc = loc) {
		return
	}
	morx, morx_err := table_provider_expect_table(&font, Morx)
	if !testing.expect_value(t, morx_err, nil, loc = loc) {
		return
	}
	chains := morx_chains(&morx)
	it := var_len_array_iter(&chains)
	chain_err: Read_Error
	chain, chain_err, ok = var_len_array_iter_next(&it)
	if !testing.expect(t, ok, "no chain", loc = loc) {
		return
	}
	if !testing.expect_value(t, chain_err, nil, loc = loc) {
		return chain, false
	}
	return chain, true
}

first_subtable :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (subtable: Morx_Subtable, ok: bool) {
	chain := first_chain(t, data, loc) or_return
	subtables := morx_chain_subtables(&chain)
	it := var_len_array_iter(&subtables)
	subtable_err: Read_Error
	subtable, subtable_err, ok = var_len_array_iter_next(&it)
	if !testing.expect(t, ok, "no subtable", loc = loc) {
		return
	}
	if !testing.expect_value(t, subtable_err, nil, loc = loc) {
		return subtable, false
	}
	return subtable, true
}

// The lookup's value for each glyph of `0..n`, `-1` where it has none.
lookup_values :: proc(lookup: ^Lookup_U16, n: u16) -> []int {
	values := make([dynamic]int, 0, int(n), context.temp_allocator)
	for gid in 0 ..< n {
		value, err := typed_lookup_value(lookup, gid)
		append(&values, int(value) if err == nil else -1)
	}
	return values[:]
}

// ---- morx ----

@(test)
port__tables__morx__tests__parse_chain_flags_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_standin(t, "standin-morx-four.ttf")
	if !ok {
		return
	}
	defer delete(data)
	chain, chain_ok := first_chain(t, data)
	if !chain_ok {
		return
	}
	testing.expect_value(t, morx_chain_default_flags(&chain), 1)
	features := morx_chain_features(&chain)
	if !testing.expect(t, len(features) > 0) {
		return
	}
	feature := features[0]
	testing.expect_value(t, morx_feature_feature_type(feature), 4)
	testing.expect_value(t, morx_feature_feature_settings(feature), 0)
	testing.expect_value(t, morx_feature_enable_flags(feature), 1)
	testing.expect_value(t, morx_feature_disable_flags(feature), 0xFFFFFFFF)
}

@(test)
port__tables__morx__tests__parse_rearrangement :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_standin(t, "standin-morx-four.ttf")
	if !ok {
		return
	}
	defer delete(data)
	subtable, subtable_ok := first_subtable(t, data)
	if !subtable_ok {
		return
	}
	testing.expect_value(t, morx_subtable_coverage(&subtable), 0x20_0000_00)
	// Rearrangement is just a state table
	kind, err := morx_subtable_kind(&subtable)
	if !testing.expect_value(t, err, nil) {
		return
	}
	_, is_rearrangement := kind.(Extended_State_Table(No_Payload))
	testing.expect(t, is_rearrangement, "expected rearrangement subtable!")
}

@(test)
port__tables__morx__tests__parse_contextual :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_standin(t, "standin-morx-eighteen.ttf")
	if !ok {
		return
	}
	defer delete(data)
	subtable, subtable_ok := first_subtable(t, data)
	if !subtable_ok {
		return
	}
	testing.expect_value(t, morx_subtable_coverage(&subtable), 0x20_0000_01)
	kind_union, err := morx_subtable_kind(&subtable)
	if !testing.expect_value(t, err, nil) {
		return
	}
	kind, is_contextual := kind_union.(Morx_Contextual_Subtable)
	if !testing.expect(t, is_contextual, "expected contextual subtable!") {
		return
	}
	lookup, lookup_ok := morx_contextual_subtable_lookup(&kind, 0)
	if !testing.expect(t, lookup_ok) {
		return
	}
	expected := []int{-1, -1, 7, 8, 9, 10, 11}
	values := lookup_values(&lookup, 7)
	testing.expect(t, slice.equal(values, expected), fmt.tprint(values))
}

@(test)
port__tables__morx__tests__parse_ligature :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_standin(t, "standin-morx-forty-one.ttf")
	if !ok {
		return
	}
	defer delete(data)
	subtable, subtable_ok := first_subtable(t, data)
	if !subtable_ok {
		return
	}
	testing.expect_value(t, morx_subtable_coverage(&subtable), 0x20_0000_02)
	kind_union, err := morx_subtable_kind(&subtable)
	if !testing.expect_value(t, err, nil) {
		return
	}
	kind, is_ligature := kind_union.(Morx_Ligature_Subtable)
	if !testing.expect(t, is_ligature, "expected ligature subtable!") {
		return
	}
	expected_actions := []u32{0x3FFFFFFE, 0xBFFFFFFE}
	// Note, we limit the number of elements because the arrays do not
	// have specified lengths in the table
	actions: [dynamic]u32
	defer delete(actions)
	for action in kind.ligature_actions[:min(2, len(kind.ligature_actions))] {
		append(&actions, font_types.big_endian_get(action))
	}
	testing.expect(t, slice.equal(actions[:], expected_actions), fmt.tprint(actions[:]))
	expected_components := []u16{0, 1, 0, 0}
	// See above explanation for the limit
	components: [dynamic]u16
	defer delete(components)
	for comp in kind.components[:min(4, len(kind.components))] {
		append(&components, font_types.big_endian_get(comp))
	}
	testing.expect(t, slice.equal(components[:], expected_components), fmt.tprint(components[:]))
	expected_ligatures := []font_types.Glyph_Id16{font_types.Glyph_Id16(5), font_types.Glyph_Id16(6)}
	ligatures: [dynamic]font_types.Glyph_Id16
	defer delete(ligatures)
	for gid in kind.ligatures {
		append(&ligatures, font_types.big_endian_get(gid))
	}
	testing.expect(t, slice.equal(ligatures[:], expected_ligatures), fmt.tprint(ligatures[:]))
}

@(test)
port__tables__morx__tests__parse_non_contextual :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_standin(t, "standin-morx-one.ttf")
	if !ok {
		return
	}
	defer delete(data)
	subtable, subtable_ok := first_subtable(t, data)
	if !subtable_ok {
		return
	}
	testing.expect_value(t, morx_subtable_coverage(&subtable), 0x20_0000_04)
	kind_union, err := morx_subtable_kind(&subtable)
	if !testing.expect_value(t, err, nil) {
		return
	}
	kind, is_non_contextual := kind_union.(Lookup_U16)
	if !testing.expect(t, is_non_contextual, "expected non-contextual subtable!") {
		return
	}
	expected_values := []int{-1, -1, 5, -1, 7}
	values := lookup_values(&kind, 5)
	testing.expect(t, slice.equal(values, expected_values), fmt.tprint(values))
}

@(test)
port__tables__morx__tests__parse_insertion :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_standin(t, "standin-morx-thirty-four.ttf")
	if !ok {
		return
	}
	defer delete(data)
	subtable, subtable_ok := first_subtable(t, data)
	if !subtable_ok {
		return
	}
	testing.expect_value(t, morx_subtable_coverage(&subtable), 0x20_0000_05)
	kind_union, err := morx_subtable_kind(&subtable)
	if !testing.expect_value(t, err, nil) {
		return
	}
	kind, is_insertion := kind_union.(Morx_Insertion_Subtable)
	if !testing.expect(t, is_insertion, "expected insertion subtable!") {
		return
	}
	expected_glyphs: [dynamic]font_types.Glyph_Id16
	defer delete(expected_glyphs)
	for _ in 0 ..< 9 {
		for gid in ([2]u16{3, 2}) {
			append(&expected_glyphs, font_types.Glyph_Id16(gid))
		}
	}
	glyphs: [dynamic]font_types.Glyph_Id16
	defer delete(glyphs)
	for gid in kind.glyphs {
		append(&glyphs, font_types.big_endian_get(gid))
	}
	testing.expect(t, slice.equal(glyphs[:], expected_glyphs[:]), fmt.tprint(glyphs[:]))
}

// ---- goldens ----

// The macOS AAT fonts, beside the shared corpus; used only when their SHA-256
// matches.
@(rodata)
morx_fonts := [?]Golden_Entry {
	{
		name = "system-geezapro.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/GeezaPro.ttc",
		sha256 = "42e4302bb33db1869a17f1af1e7e9bd6d1b594c0292c683b51d4db0ea5d1206a",
	},
	{
		name = "system-hoefler-text.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Hoefler Text.ttc",
		sha256 = "5060530623e8d6e7fa4f163a37a36ab479871678a04b74941980737b0f12545a",
	},
	{
		name = "system-kailasa.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Kailasa.ttc",
		sha256 = "82117708dc723729581ead21ef1557ea8b33a8ef6e17c844422fa749d4293152",
	},
	{
		name = "system-skia.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Skia.ttf",
		sha256 = "2b7486d3a830ce4b1e352717074383c686a5fe42c8721207b68fb3fdfe92b0db",
	},
	{
		name = "system-myanmar-mn.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Myanmar MN.ttc",
		sha256 = "21ede5e945023da6c6e411781fe20945011ac62dc1e0c1ec25cf3f515d6ebb83",
	},
}

// The stand-ins, in dump order.
STANDINS :: [5]string {
	"standin-morx-one.ttf",
	"standin-morx-four.ttf",
	"standin-morx-eighteen.ttf",
	"standin-morx-thirty-four.ttf",
	"standin-morx-forty-one.ttf",
}

@(test)
port__tables__morx__corpus_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		golden_morx_check_file(t, entry.name, data)
		delete(data)
	}
}

@(test)
port__tables__morx__aat_fonts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in morx_fonts {
		data := golden_read(t, entry) or_continue
		golden_morx_check_file(t, entry.name, data)
		delete(data)
	}
}

@(test)
port__tables__morx__standins_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for name in STANDINS {
		data := read_standin(t, name) or_continue
		golden_morx_check_file(t, name, data)
		delete(data)
	}
}

@(test)
port__tables__morx__synth_cases_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/aat-02/synth-cases.bin")
	bin, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %s", path, os.error_string(read_err)) {
		return
	}
	defer delete(bin)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	rest := bin
	for len(rest) > 0 {
		name_len := int(rest[0])
		name := string(rest[1:1 + name_len])
		rest = rest[1 + name_len:]
		kind_len := int(rest[0])
		kind := string(rest[1:1 + kind_len])
		rest = rest[1 + kind_len:]
		data_len, _ := endian.get_u32(rest[:4], .Big)
		data := rest[4:4 + int(data_len)]
		rest = rest[4 + int(data_len):]
		golden_line(&d, "case %s %s %d", name, kind, len(data))
		golden_morx_dump_case(&d.text, kind, data)
	}
	golden_expect(t, "aat-02/synth-cases.morx.txt", strings.to_string(d.text))
}

golden_morx_check_file :: proc(t: ^testing.T, name: string, data: []u8) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	golden_morx_dump_file(&d.text, data)
	golden_expect(t, fmt.tprintf("aat-02/%s.morx.txt", name), strings.to_string(d.text))
	runtime.free_all(context.temp_allocator)
}

// ---- limits (the oracle's) ----

// The most chains, subtables and features a dump visits.
MAX_CHAINS :: 64
MAX_SUBTABLES :: 256
MAX_FEATURES :: 256
// The most states whose entries a dump writes, and classes per state.
MAX_STATES :: 8
MAX_CLASSES :: 32
// The most states and classes scanned for lookup indices and offsets.
SCAN_STATES :: 1024
SCAN_CLASSES :: 1024
// The most contextual lookups and legacy substitutions a dump writes.
MAX_LOOKUPS :: 64
MAX_SUBSTITUTIONS :: 8
// The most array items a dump writes.
MAX_ITEMS :: 32
// The glyph range a synthesized table's dump covers.
SYNTH_GLYPHS :: u32(24)

// ---- text helpers ----

// `error <Display>`, in temp memory.
err_text :: proc(e: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "error ")
	read_error_format(&b, e)
	return strings.to_string(b)
}

// `!<Display>`, in temp memory.
bang :: proc(e: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '!')
	read_error_format(&b, e)
	return strings.to_string(b)
}

line :: proc(b: ^strings.Builder, format: string, args: ..any) {
	fmt.sbprintf(b, format, ..args)
	strings.write_byte(b, '\n')
}

// Run-length lines: consecutive keys with equal text share one line.
Runs :: struct {
	out:    ^strings.Builder,
	indent: string,
	start:  u32,
	last:   u32,
	have:   bool,
	text:   string, // temp memory
}

runs_push :: proc(r: ^Runs, key: u32, text: string) {
	if r.have {
		if r.text == text && key == r.last + 1 {
			r.last = key
			return
		}
		runs_flush(r)
	}
	r.start = key
	r.last = key
	r.have = true
	r.text = text
}

runs_flush :: proc(r: ^Runs) {
	if !r.have {
		return
	}
	r.have = false
	if r.start == r.last {
		line(r.out, "%s%d: %s", r.indent, r.start, r.text)
	} else {
		line(r.out, "%s%d..=%d: %s", r.indent, r.start, r.last, r.text)
	}
}

// The glyphs a dump probes: `0..limit`, then 0xFFFF.
glyph_keys :: proc(limit: u32) -> []u32 {
	keys := make([dynamic]u32, 0, int(min(limit, 0xFFFF)) + 1, context.temp_allocator)
	for gid in 0 ..< min(limit, 0xFFFF) {
		append(&keys, gid)
	}
	append(&keys, 0xFFFF)
	return keys[:]
}

// ---- lookups ----

lookup_text :: proc(b: ^strings.Builder, indent: string, lookup: ^Lookup_U16, limit: u32) {
	line(b, "%slookup format=%d", indent, aat_lookup_format(&lookup.lookup))
	runs := Runs {
		out    = b,
		indent = "    ",
	}
	for gid in glyph_keys(limit) {
		value, err := typed_lookup_value(lookup, u16(gid))
		runs_push(&runs, gid, fmt.tprintf("%d", value) if err == nil else err_text(err))
	}
	runs_flush(&runs)
}

// ---- payloads ----

payload_text :: proc(b: ^strings.Builder, payload: $P) {
	when P == No_Payload {
		strings.write_string(b, "-")
	} else when P == font_types.Big_Endian(u16) {
		fmt.sbprintf(b, "%d", font_types.big_endian_get(payload))
	} else when P == Morx_Contextual_Entry_Data {
		fmt.sbprintf(
			b,
			"%d,%d",
			morx_contextual_entry_data_mark_index(payload),
			morx_contextual_entry_data_current_index(payload),
		)
	} else when P == Morx_Insertion_Entry_Data {
		fmt.sbprintf(
			b,
			"%d,%d",
			morx_insertion_entry_data_current_insert_index(payload),
			morx_insertion_entry_data_marked_insert_index(payload),
		)
	} else when P == Mort_Contextual_Entry_Data {
		fmt.sbprintf(
			b,
			"%d,%d",
			mort_contextual_entry_data_mark_offset(payload),
			mort_contextual_entry_data_current_offset(payload),
		)
	} else when P == Mort_Insertion_Entry_Data {
		fmt.sbprintf(
			b,
			"%d,%d",
			mort_insertion_entry_data_current_insert_index(payload),
			mort_insertion_entry_data_marked_insert_index(payload),
		)
	} else {
		strings.write_string(b, "?")
	}
}

// The values a contextual scan collects from a payload.
payload_values :: proc(values: ^[dynamic]i32, payload: $P) {
	when P == Morx_Contextual_Entry_Data {
		append(
			values,
			i32(morx_contextual_entry_data_mark_index(payload)),
			i32(morx_contextual_entry_data_current_index(payload)),
		)
	} else when P == Mort_Contextual_Entry_Data {
		append(
			values,
			i32(mort_contextual_entry_data_mark_offset(payload)),
			i32(mort_contextual_entry_data_current_offset(payload)),
		)
	}
}

entry_text :: proc(b: ^strings.Builder, entry: State_Entry($P), err: Read_Error) {
	if err != nil {
		strings.write_string(b, bang(err))
		return
	}
	fmt.sbprintf(b, "%d/%x/", entry.new_state, entry.flags)
	payload_text(b, entry.payload)
}

// ---- extended state tables (morx) ----

// The number of states of an extended state table in `data`: the words
// from its header's state array offset to its entry table offset (or to
// the end of the data, when the entry table does not follow the states).
stx_states :: proc(data: Font_Data, n_classes: int) -> int {
	state_offset, state_err := font_data_read_at(data, u32, 8)
	entry_offset, entry_err := font_data_read_at(data, u32, 12)
	if state_err != nil || entry_err != nil {
		return 0
	}
	end := min(int(entry_offset), len(data.bytes)) if entry_offset > state_offset else len(data.bytes)
	return usize_saturating_sub(end, int(state_offset)) / 2 / max(n_classes, 1)
}

// Writes an extended state table; returns the payload values its entries
// carry (scanned over up to SCAN_STATES states and SCAN_CLASSES classes),
// in temp memory.
stx_text :: proc(b: ^strings.Builder, table: ^Extended_State_Table($P), data: Font_Data, limit: u32) -> []i32 {
	states := stx_states(data, table.n_classes)
	line(b, "   stx n_classes=%d states=%d", table.n_classes, states)
	runs := Runs {
		out    = b,
		indent = "    ",
	}
	for gid in glyph_keys(limit) {
		class, err := extended_state_table_class(table, font_types.Glyph_Id(gid))
		runs_push(&runs, gid, fmt.tprintf("%d", class) if err == nil else bang(err))
	}
	runs_flush(&runs)
	n_classes := min(table.n_classes, MAX_CLASSES)
	for state in 0 ..= min(states, MAX_STATES) {
		fmt.sbprintf(b, "   state %d: ", state)
		for class in 0 ..= n_classes {
			if class > 0 {
				strings.write_byte(b, ' ')
			}
			entry, err := extended_state_table_entry(table, u16(state), u16(class))
			entry_text(b, entry, err)
		}
		strings.write_byte(b, '\n')
	}
	values := make([dynamic]i32, context.temp_allocator)
	for state in 0 ..< min(states, SCAN_STATES) {
		for class in 0 ..< min(table.n_classes, SCAN_CLASSES) {
			if entry, err := extended_state_table_entry(table, u16(state), u16(class)); err == nil {
				payload_values(&values, entry.payload)
			}
		}
	}
	return values[:]
}

list_text :: proc(b: ^strings.Builder, values: []$E, hex_: bool) {
	for v, i in values[:min(len(values), MAX_ITEMS)] {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		x := u32(font_types.big_endian_get(v))
		if hex_ {
			fmt.sbprintf(b, "%x", x)
		} else {
			fmt.sbprintf(b, "%d", x)
		}
	}
}

morx_kind_text :: proc(kind: ^Morx_Subtable_Kind, kind_err: Read_Error, data: Font_Data, limit: u32) -> string {
	sb := strings.builder_make(context.temp_allocator)
	b := &sb
	if kind_err != nil {
		line(b, "   kind %s", err_text(kind_err))
		return strings.to_string(sb)
	}
	switch &k in kind {
	case Extended_State_Table(No_Payload):
		line(b, "   rearrangement")
		stx_text(b, &k, data, limit)
	case Morx_Contextual_Subtable:
		line(b, "   contextual")
		values := stx_text(b, &k.state_table, data, limit)
		max_index, has_max := i32(0), false
		for v in values {
			if v != 0xFFFF && (!has_max || v > max_index) {
				max_index = v
				has_max = true
			}
		}
		if has_max {
			for index in 0 ..= min(int(max_index) + 1, MAX_LOOKUPS) {
				lookup, ok := morx_contextual_subtable_lookup(&k, index)
				if !ok {
					line(b, "   lookup %d none", index)
				} else {
					line(b, "   lookup %d", index)
					lookup_text(b, "   ", &lookup, limit)
				}
			}
		}
	case Morx_Ligature_Subtable:
		line(
			b,
			"   ligature actions=%d components=%d ligatures=%d",
			len(k.ligature_actions),
			len(k.components),
			len(k.ligatures),
		)
		strings.write_string(b, "   actions ")
		list_text(b, k.ligature_actions, true)
		strings.write_string(b, "\n   components ")
		list_text(b, k.components, false)
		strings.write_string(b, "\n   ligatures ")
		list_text(b, k.ligatures, false)
		strings.write_byte(b, '\n')
		stx_text(b, &k.state_table, data, limit)
	case Lookup_U16:
		line(b, "   noncontextual")
		lookup_text(b, "   ", &k, limit)
	case Morx_Insertion_Subtable:
		line(b, "   insertion glyphs=%d", len(k.glyphs))
		strings.write_string(b, "   glyphs ")
		list_text(b, k.glyphs, false)
		strings.write_byte(b, '\n')
		stx_text(b, &k.state_table, data, limit)
	}
	return strings.to_string(sb)
}

// A morx subtable kind read from `data` with `coverage`, then its parts
// and the kind rebuilt from them.
morx_kind_and_parts :: proc(b: ^strings.Builder, data: Font_Data, coverage: u32, limit: u32) {
	kind, kind_err := font_read_read_with_args(Morx_Subtable_Kind, data, coverage)
	text := morx_kind_text(&kind, kind_err, data, limit)
	strings.write_string(b, text)
	parts, parts_err := morx_subtable_kind_parts(data, coverage)
	if parts_err != nil {
		line(b, "   parts %s", err_text(parts_err))
		return
	}
	line(
		b,
		"   parts format=%d n_classes=%d class_table_offset=%d state_array_offset=%d entry_table_offset=%d extra=%d,%d,%d",
		parts.format,
		parts.state.n_classes,
		parts.state.class_table_offset,
		parts.state.state_array_offset,
		parts.state.entry_table_offset,
		parts.extra[0],
		parts.extra[1],
		parts.extra[2],
	)
	rebuilt, rebuilt_err := morx_subtable_kind_from_parts(data, &parts)
	if rebuilt_err != nil {
		line(b, "   from_parts %s", err_text(rebuilt_err))
		return
	}
	same := morx_kind_text(&rebuilt, nil, data, limit) == text
	line(b, "   from_parts same=%v", same)
}

morx_subtable_text :: proc(b: ^strings.Builder, k: int, s: ^Morx_Subtable, limit: u32) {
	r := morx_subtable_min_byte_range(s)
	line(
		b,
		"  subtable %d length=%d coverage=%x sub_feature_flags=%x logical=%v all_directions=%v backwards=%v vertical=%v data=%d min_byte_range=%d..%d",
		k,
		morx_subtable_length(s),
		morx_subtable_coverage(s),
		morx_subtable_sub_feature_flags(s),
		morx_subtable_is_logical(s),
		morx_subtable_is_all_directions(s),
		morx_subtable_is_backwards(s),
		morx_subtable_is_vertical(s),
		len(morx_subtable_data(s)),
		r.start,
		r.end,
	)
	// `kind` is `read_with_args` over `data` and `coverage`: check that it
	// reads the same kind.
	data := Font_Data{morx_subtable_data(s)}
	kind, kind_err := morx_subtable_kind(s)
	direct, direct_err := font_read_read_with_args(Morx_Subtable_Kind, data, morx_subtable_coverage(s))
	same := morx_kind_text(&kind, kind_err, data, limit) == morx_kind_text(&direct, direct_err, data, limit)
	line(b, "   kind same=%v", same)
	morx_kind_and_parts(b, data, morx_subtable_coverage(s), limit)
}

morx_chain_text :: proc(b: ^strings.Builder, i: int, c_: ^Morx_Chain, limit: u32) {
	fr := morx_chain_features_byte_range(c_)
	sr := morx_chain_subtables_byte_range(c_)
	r := morx_chain_min_byte_range(c_)
	line(
		b,
		" chain %d default_flags=%x chain_length=%d n_feature_entries=%d n_subtables=%d features=%d features_byte_range=%d..%d subtables_byte_range=%d..%d min_byte_range=%d..%d min_table_bytes=%d",
		i,
		morx_chain_default_flags(c_),
		morx_chain_chain_length(c_),
		morx_chain_n_feature_entries(c_),
		morx_chain_n_subtables(c_),
		len(morx_chain_features(c_)),
		fr.start,
		fr.end,
		sr.start,
		sr.end,
		r.start,
		r.end,
		len(morx_chain_min_table_bytes(c_)),
	)
	features := morx_chain_features(c_)
	for f, j in features[:min(len(features), MAX_FEATURES)] {
		line(
			b,
			"  feature %d type=%d setting=%d enable=%x disable=%x",
			j,
			morx_feature_feature_type(f),
			morx_feature_feature_settings(f),
			morx_feature_enable_flags(f),
			morx_feature_disable_flags(f),
		)
	}
	subtables := morx_chain_subtables(c_)
	it := var_len_array_iter(&subtables)
	count := 0
	for k in 0 ..< MAX_SUBTABLES {
		s, err := var_len_array_iter_next(&it) or_break
		count = k + 1
		if err != nil {
			line(b, "  subtable %d %s", k, err_text(err))
		} else {
			morx_subtable_text(b, k, &s, limit)
		}
	}
	strings.write_string(b, "  get")
	for k in 0 ..= count {
		s, err, ok := var_len_array_get(&subtables, k)
		switch {
		case !ok:
			fmt.sbprintf(b, " %d:none", k)
		case err != nil:
			fmt.sbprintf(b, " %d:%s", k, bang(err))
		case:
			fmt.sbprintf(b, " %d:%d", k, morx_subtable_length(&s))
		}
	}
	strings.write_byte(b, '\n')
}

morx_text :: proc(b: ^strings.Builder, bytes_: []u8, limit: u32) {
	m, err := font_read_read(Morx, Font_Data{bytes_})
	if err != nil {
		line(b, "morx %s", err_text(err))
		return
	}
	r := morx_min_byte_range(&m)
	cr := morx_chains_byte_range(&m)
	line(
		b,
		"morx version=%d n_chains=%d min_byte_range=%d..%d min_table_bytes=%d chains_byte_range=%d..%d",
		morx_version(&m),
		morx_n_chains(&m),
		r.start,
		r.end,
		len(morx_min_table_bytes(&m)),
		cr.start,
		cr.end,
	)
	chains := morx_chains(&m)
	it := var_len_array_iter(&chains)
	count := 0
	for i in 0 ..< MAX_CHAINS {
		c, c_err := var_len_array_iter_next(&it) or_break
		count = i + 1
		if c_err != nil {
			line(b, " chain %d %s", i, err_text(c_err))
		} else {
			morx_chain_text(b, i, &c, limit)
		}
	}
	strings.write_string(b, " get")
	for i in 0 ..= count {
		c, c_err, ok := var_len_array_get(&chains, i)
		switch {
		case !ok:
			fmt.sbprintf(b, " %d:none", i)
		case c_err != nil:
			fmt.sbprintf(b, " %d:%s", i, bang(c_err))
		case:
			fmt.sbprintf(b, " %d:%d", i, morx_chain_chain_length(&c))
		}
	}
	strings.write_byte(b, '\n')
}

// ---- legacy state tables (mort) ----

// The number of states of a legacy state table in `data`: the bytes from
// its header's state array offset to its entry table offset (or to the end
// of the data, when the entry table does not follow the states).
legacy_states :: proc(data: Font_Data, n_classes: int) -> int {
	parts, err := legacy_state_table_parts_read(data)
	if err != nil {
		return 0
	}
	state_offset, entry_offset := int(parts.state_array_offset), int(parts.entry_table_offset)
	end := min(entry_offset, len(data.bytes)) if entry_offset > state_offset else len(data.bytes)
	return usize_saturating_sub(end, state_offset) / max(n_classes, 1)
}

state_text :: proc(b: ^strings.Builder, table: ^State_Table($P), data: Font_Data, limit: u32) -> []i32 {
	states := legacy_states(data, table.n_classes)
	first, classes := table.class_first_glyph, table.class_array
	line(b, "   state n_classes=%d first_glyph=%d classes=%d states=%d", table.n_classes, first, len(classes), states)
	runs := Runs {
		out    = b,
		indent = "    ",
	}
	for gid in glyph_keys(limit) {
		class, err := state_table_class(table, font_types.Glyph_Id16(u16(gid)))
		runs_push(&runs, gid, fmt.tprintf("%d", class) if err == nil else bang(err))
	}
	runs_flush(&runs)
	n_classes := min(table.n_classes, MAX_CLASSES)
	for state in 0 ..= min(states, MAX_STATES) {
		fmt.sbprintf(b, "   state %d: ", state)
		for class in 0 ..= n_classes {
			if class > 0 {
				strings.write_byte(b, ' ')
			}
			entry, err := state_table_entry(table, u16(state), u8(class))
			entry_text(b, entry, err)
		}
		strings.write_byte(b, '\n')
	}
	values := make([dynamic]i32, context.temp_allocator)
	for state in 0 ..< min(states, SCAN_STATES) {
		for class in 0 ..< min(table.n_classes, 255) {
			if entry, err := state_table_entry(table, u16(state), u8(class)); err == nil {
				payload_values(&values, entry.payload)
			}
		}
	}
	return values[:]
}

mort_kind_text :: proc(kind: ^Mort_Subtable_Kind, kind_err: Read_Error, data: Font_Data, limit: u32) -> string {
	sb := strings.builder_make(context.temp_allocator)
	b := &sb
	if kind_err != nil {
		line(b, "   kind %s", err_text(kind_err))
		return strings.to_string(sb)
	}
	switch &k in kind {
	case State_Table(No_Payload):
		line(b, "   rearrangement")
		state_text(b, &k, data, limit)
	case Mort_Contextual_Subtable:
		line(b, "   contextual")
		values := state_text(b, &k.state_table, data, limit)
		offsets := make([dynamic]i32, context.temp_allocator)
		for v in values {
			if v != 0 {
				append(&offsets, v)
			}
		}
		slice.sort(offsets[:])
		unique := slice.unique(offsets[:])
		for offset in unique[:min(len(unique), MAX_SUBSTITUTIONS)] {
			line(b, "   substitution %d", offset)
			runs := Runs {
				out    = b,
				indent = "    ",
			}
			for gid in glyph_keys(limit) {
				g, err := mort_contextual_subtable_substitution(&k, i16(offset), font_types.Glyph_Id16(u16(gid)))
				runs_push(&runs, gid, fmt.tprintf("%d", u16(g)) if err == nil else err_text(err))
			}
			runs_flush(&runs)
		}
		// Offsets past either end of an i16 word offset and the glyph.
		Edge :: struct {
			offset: i16,
			gid:    u16,
		}
		strings.write_string(b, "   substitution edges")
		for e in ([4]Edge{{min(i16), 0}, {-1, 0}, {-1, 1}, {max(i16), 0xFFFF}}) {
			g, err := mort_contextual_subtable_substitution(&k, e.offset, font_types.Glyph_Id16(e.gid))
			if err == nil {
				fmt.sbprintf(b, " %d+%d:%d", e.offset, e.gid, u16(g))
			} else {
				fmt.sbprintf(b, " %d+%d:%s", e.offset, e.gid, bang(err))
			}
		}
		strings.write_byte(b, '\n')
	case Mort_Ligature_Subtable:
		line(b, "   ligature")
		state_text(b, &k.state_table, data, limit)
		word :: proc(data: Font_Data, at: int) -> int {
			v, err := font_data_read_at(data, u16, at)
			return int(v) if err == nil else 0
		}
		action_offset, component_offset, ligature_offset := word(data, 8), word(data, 10), word(data, 12)
		len_ := len(data.bytes)
		strings.write_string(b, "   ligature_action")
		{
			offsets := make([dynamic]int, context.temp_allocator)
			for k_ in 0 ..< 8 {
				append(&offsets, action_offset + 4 * k_)
			}
			append(&offsets, usize_saturating_sub(len_, 4), usize_saturating_sub(len_, 3), len_, len_ + 1000)
			for offset in offsets {
				v, err := mort_ligature_subtable_ligature_action(&k, offset)
				if err == nil {
					fmt.sbprintf(b, " %d:%x", offset, v)
				} else {
					fmt.sbprintf(b, " %d:%s", offset, bang(err))
				}
			}
		}
		strings.write_string(b, "\n   component")
		{
			offsets := make([dynamic]i32, context.temp_allocator)
			for k_ in 0 ..< i32(8) {
				append(&offsets, i32(component_offset / 2) + k_)
			}
			append(&offsets, -1, min(i32), max(i32), i32(len_ / 2))
			for offset in offsets {
				v, err := mort_ligature_subtable_component(&k, offset)
				if err == nil {
					fmt.sbprintf(b, " %d:%d", offset, v)
				} else {
					fmt.sbprintf(b, " %d:%s", offset, bang(err))
				}
			}
		}
		strings.write_string(b, "\n   ligature")
		{
			offsets := make([dynamic]int, context.temp_allocator)
			for k_ in 0 ..< 8 {
				append(&offsets, ligature_offset + 2 * k_)
			}
			append(&offsets, usize_saturating_sub(len_, 2), usize_saturating_sub(len_, 1), len_, len_ + 1000)
			for offset in offsets {
				v, err := mort_ligature_subtable_ligature(&k, offset)
				if err == nil {
					fmt.sbprintf(b, " %d:%d", offset, u16(v))
				} else {
					fmt.sbprintf(b, " %d:%s", offset, bang(err))
				}
			}
		}
		strings.write_byte(b, '\n')
	case Lookup_U16:
		line(b, "   noncontextual")
		lookup_text(b, "   ", &k, limit)
	case Mort_Insertion_Subtable:
		line(b, "   insertion glyphs=%d", len(k.glyphs))
		strings.write_string(b, "   glyphs ")
		list_text(b, k.glyphs, false)
		strings.write_byte(b, '\n')
		state_text(b, &k.state_table, data, limit)
	}
	return strings.to_string(sb)
}

mort_kind_and_parts :: proc(b: ^strings.Builder, data: Font_Data, coverage: u16, limit: u32) {
	kind, kind_err := font_read_read_with_args(Mort_Subtable_Kind, data, coverage)
	text := mort_kind_text(&kind, kind_err, data, limit)
	strings.write_string(b, text)
	parts, parts_err := mort_subtable_kind_parts(data, coverage)
	if parts_err != nil {
		line(b, "   parts %s", err_text(parts_err))
		return
	}
	line(
		b,
		"   parts format=%d n_classes=%d class_table_offset=%d state_array_offset=%d entry_table_offset=%d extra=%d,%d,%d",
		parts.format,
		parts.state.n_classes,
		parts.state.class_table_offset,
		parts.state.state_array_offset,
		parts.state.entry_table_offset,
		parts.extra[0],
		parts.extra[1],
		parts.extra[2],
	)
	rebuilt, rebuilt_err := mort_subtable_kind_from_parts(data, &parts)
	if rebuilt_err != nil {
		line(b, "   from_parts %s", err_text(rebuilt_err))
		return
	}
	same := mort_kind_text(&rebuilt, nil, data, limit) == text
	line(b, "   from_parts same=%v", same)
}

mort_subtable_text :: proc(b: ^strings.Builder, k: int, s: ^Mort_Subtable, limit: u32) {
	r := mort_subtable_min_byte_range(s)
	line(
		b,
		"  subtable %d length=%d coverage=%x sub_feature_flags=%x logical=%v all_directions=%v backwards=%v vertical=%v data=%d min_byte_range=%d..%d",
		k,
		mort_subtable_length(s),
		mort_subtable_coverage(s),
		mort_subtable_sub_feature_flags(s),
		mort_subtable_is_logical(s),
		mort_subtable_is_all_directions(s),
		mort_subtable_is_backwards(s),
		mort_subtable_is_vertical(s),
		len(mort_subtable_data(s)),
		r.start,
		r.end,
	)
	data := Font_Data{mort_subtable_data(s)}
	kind, kind_err := mort_subtable_kind(s)
	direct, direct_err := font_read_read_with_args(Mort_Subtable_Kind, data, mort_subtable_coverage(s))
	same := mort_kind_text(&kind, kind_err, data, limit) == mort_kind_text(&direct, direct_err, data, limit)
	line(b, "   kind same=%v", same)
	mort_kind_and_parts(b, data, mort_subtable_coverage(s), limit)
}

mort_chain_text :: proc(b: ^strings.Builder, i: int, c_: ^Mort_Chain, limit: u32) {
	fr := mort_chain_features_byte_range(c_)
	sr := mort_chain_subtables_byte_range(c_)
	r := mort_chain_min_byte_range(c_)
	line(
		b,
		" chain %d default_flags=%x chain_length=%d n_feature_entries=%d n_subtables=%d features=%d features_byte_range=%d..%d subtables_byte_range=%d..%d min_byte_range=%d..%d min_table_bytes=%d",
		i,
		mort_chain_default_flags(c_),
		mort_chain_chain_length(c_),
		mort_chain_n_feature_entries(c_),
		mort_chain_n_subtables(c_),
		len(mort_chain_features(c_)),
		fr.start,
		fr.end,
		sr.start,
		sr.end,
		r.start,
		r.end,
		len(mort_chain_min_table_bytes(c_)),
	)
	features := mort_chain_features(c_)
	for f, j in features[:min(len(features), MAX_FEATURES)] {
		line(
			b,
			"  feature %d type=%d setting=%d enable=%x disable=%x",
			j,
			mort_feature_feature_type(f),
			mort_feature_feature_settings(f),
			mort_feature_enable_flags(f),
			mort_feature_disable_flags(f),
		)
	}
	subtables := mort_chain_subtables(c_)
	it := var_len_array_iter(&subtables)
	count := 0
	for k in 0 ..< MAX_SUBTABLES {
		s, err := var_len_array_iter_next(&it) or_break
		count = k + 1
		if err != nil {
			line(b, "  subtable %d %s", k, err_text(err))
		} else {
			mort_subtable_text(b, k, &s, limit)
		}
	}
	strings.write_string(b, "  get")
	for k in 0 ..= count {
		s, err, ok := var_len_array_get(&subtables, k)
		switch {
		case !ok:
			fmt.sbprintf(b, " %d:none", k)
		case err != nil:
			fmt.sbprintf(b, " %d:%s", k, bang(err))
		case:
			fmt.sbprintf(b, " %d:%d", k, mort_subtable_length(&s))
		}
	}
	strings.write_byte(b, '\n')
}

mort_text :: proc(b: ^strings.Builder, bytes_: []u8, limit: u32) {
	m, err := font_read_read(Mort, Font_Data{bytes_})
	if err != nil {
		line(b, "mort %s", err_text(err))
		return
	}
	r := mort_min_byte_range(&m)
	cr := mort_chains_byte_range(&m)
	line(
		b,
		"mort version=%d n_chains=%d min_byte_range=%d..%d min_table_bytes=%d chains_byte_range=%d..%d",
		mort_version(&m),
		mort_n_chains(&m),
		r.start,
		r.end,
		len(mort_min_table_bytes(&m)),
		cr.start,
		cr.end,
	)
	chains := mort_chains(&m)
	it := var_len_array_iter(&chains)
	count := 0
	for i in 0 ..< MAX_CHAINS {
		c, c_err := var_len_array_iter_next(&it) or_break
		count = i + 1
		if c_err != nil {
			line(b, " chain %d %s", i, err_text(c_err))
		} else {
			mort_chain_text(b, i, &c, limit)
		}
	}
	strings.write_string(b, " get")
	for i in 0 ..= count {
		c, c_err, ok := var_len_array_get(&chains, i)
		switch {
		case !ok:
			fmt.sbprintf(b, " %d:none", i)
		case c_err != nil:
			fmt.sbprintf(b, " %d:%s", i, bang(c_err))
		case:
			fmt.sbprintf(b, " %d:%d", i, mort_chain_chain_length(&c))
		}
	}
	strings.write_byte(b, '\n')
}

// ---- files ----

golden_morx_dump_file :: proc(b: ^strings.Builder, data: []u8) {
	Seen :: struct {
		font:   int,
		start:  int,
		length: int,
	}
	seen: [dynamic]Seen
	defer delete(seen)
	it := font_ref_fonts(data)
	i := -1
	for {
		font, font_err := font_ref_fonts_next(&it) or_break
		i += 1
		if font_err != nil {
			line(b, "font %d %s", i, err_text(font_err))
			continue
		}
		num_glyphs := u16(0)
		if maxp, maxp_ok := font_ref_data_for_tag(&font, font_types.Tag{'m', 'a', 'x', 'p'}); maxp_ok {
			if n, n_err := font_data_read_at(maxp, u16, 4); n_err == nil {
				num_glyphs = n
			}
		}
		line(b, "font %d num_glyphs=%d", i, num_glyphs)
		limit := u32(num_glyphs) + 2
		tags := [2]font_types.Tag{MORX_TAG, MORT_TAG}
		for &tag in tags {
			tag_text := string(tag[:])
			table, table_ok := font_ref_table_data(&font, tag)
			if !table_ok {
				line(b, "%s missing", tag_text)
				continue
			}
			bytes := table.bytes
			start := int(uintptr(raw_data(bytes)) - uintptr(raw_data(data)))
			found := -1
			for s in seen {
				if s.start == start && s.length == len(bytes) {
					found = s.font
					break
				}
			}
			if found >= 0 {
				line(b, "%s same as font %d", tag_text, found)
				continue
			}
			append(&seen, Seen{i, start, len(bytes)})
			line(b, "%s length=%d", tag_text, len(bytes))
			if tag == MORX_TAG {
				a, a_err := table_provider_expect_table(&font, Morx)
				c, c_err := font_read_read(Morx, table)
				same := false
				if a_err == nil && c_err == nil {
					same = slice.equal(morx_offset_data(&a).bytes, morx_offset_data(&c).bytes)
				} else if a_err != nil && c_err != nil {
					same = a_err == c_err
				}
				line(b, "provider same=%v", same)
				morx_text(b, bytes, limit)
			} else {
				a, a_err := table_provider_expect_table(&font, Mort)
				c, c_err := font_read_read(Mort, table)
				same := false
				if a_err == nil && c_err == nil {
					same = slice.equal(mort_offset_data(&a).bytes, mort_offset_data(&c).bytes)
				} else if a_err != nil && c_err != nil {
					same = a_err == c_err
				}
				line(b, "provider same=%v", same)
				mort_text(b, bytes, limit)
			}
		}
	}
}

dump_defaults :: proc(b: ^strings.Builder) {
	{
		m := morx_default()
		r := morx_min_byte_range(&m)
		chains := morx_chains(&m)
		it := var_len_array_iter(&chains)
		count := 0
		for _, _ in var_len_array_iter_next(&it) {
			count += 1
		}
		line(
			b,
			"morx default version=%d n_chains=%d min_byte_range=%d..%d offset_data=%d chains=%d",
			morx_version(&m),
			morx_n_chains(&m),
			r.start,
			r.end,
			len(morx_offset_data(&m).bytes),
			count,
		)
		c := morx_chain_default()
		morx_chain_text(b, 0, &c, SYNTH_GLYPHS)
		s := morx_subtable_default()
		morx_subtable_text(b, 0, &s, SYNTH_GLYPHS)
	}
	{
		m := mort_default()
		r := mort_min_byte_range(&m)
		chains := mort_chains(&m)
		it := var_len_array_iter(&chains)
		count := 0
		for _, _ in var_len_array_iter_next(&it) {
			count += 1
		}
		line(
			b,
			"mort default version=%d n_chains=%d min_byte_range=%d..%d offset_data=%d chains=%d",
			mort_version(&m),
			mort_n_chains(&m),
			r.start,
			r.end,
			len(mort_offset_data(&m).bytes),
			count,
		)
		c := mort_chain_default()
		mort_chain_text(b, 0, &c, SYNTH_GLYPHS)
		s := mort_subtable_default()
		mort_subtable_text(b, 0, &s, SYNTH_GLYPHS)
	}
}

golden_morx_dump_case :: proc(b: ^strings.Builder, kind: string, data: []u8) {
	switch kind {
	case "morx":
		morx_text(b, data, SYNTH_GLYPHS)
	case "mort":
		mort_text(b, data, SYNTH_GLYPHS)
	case "morx-kind":
		coverage, _ := endian.get_u32(data[:4], .Big)
		morx_kind_and_parts(b, Font_Data{data[4:]}, coverage, SYNTH_GLYPHS)
	case "mort-kind":
		coverage, _ := endian.get_u16(data[:2], .Big)
		mort_kind_and_parts(b, Font_Data{data[2:]}, coverage, SYNTH_GLYPHS)
	case "default":
		dump_defaults(b)
	case:
		line(b, "unknown kind %s", kind)
	}
}
