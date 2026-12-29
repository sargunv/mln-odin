#+test
#+private file
package mln_third_party_skrifa

// The golden test sends the command sequences of
// `testdata/cff-hint-05/hint-cases.txt` through the hinter and compares the
// hint state and the hinted commands with skrifa's
// (testdata/cff-hint-05/README.md).

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

Fixed :: font_types.Fixed

make_blues :: proc(values: []f64) -> read_fonts.Blues {
	fixed := make([]Fixed, len(values), context.temp_allocator)
	for value, i in values {
		fixed[i] = font_types.fixed_from_f64(value)
	}
	return read_fonts.blues_make(fixed)
}

make_hint_state :: proc() -> Hint_State {
	// <BlueValues value="-15 0 536 547 571 582 714 726 760 772"/>
	// <OtherBlues value="-255 -240"/>
	// <BlueScale value="0.05"/>
	// <BlueShift value="7"/>
	// <BlueFuzz value="0"/>
	params := hint_params_default()
	params.blues = make_blues({-15.0, 0.0, 536.0, 547.0, 571.0, 582.0, 714.0, 726.0, 760.0, 772.0})
	params.other_blues = make_blues({-255.0, -240.0})
	params.blue_scale = font_types.fixed_from_f64(0.05)
	params.blue_shift = font_types.fixed_from_i32(7)
	params.blue_fuzz = font_types.FIXED_ZERO
	return hint_state_make(&params, font_types.fixed_div(font_types.FIXED_ONE, font_types.fixed_from_i32(64)))
}

@(test)
port__outline__cff__hint__tests__scaled_blue_zones :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := make_hint_state()
	testing.expect(t, !state.do_em_box_hints)
	testing.expect_value(t, state.zone_count, 6)
	testing.expect_value(t, state.boost, font_types.Fixed(27035))
	testing.expect(t, state.suppress_overshoot)
	// FreeType generates the following zones:
	expected_zones := [?]Blue_Zone {
		// csBottomEdge	-983040	int
		// csTopEdge	0	int
		// csFlatEdge	0	int
		// dsFlatEdge	0	int
		// bottomZone	1 '\x1'	unsigned char
		{cs_bottom_edge = font_types.Fixed(-983040), is_bottom = true},
		// csBottomEdge	35127296	int
		// csTopEdge	35848192	int
		// csFlatEdge	35127296	int
		// dsFlatEdge	589824	int
		// bottomZone	0 '\0'	unsigned char
		{
			cs_bottom_edge = font_types.Fixed(35127296),
			cs_top_edge = font_types.Fixed(35848192),
			cs_flat_edge = font_types.Fixed(35127296),
			ds_flat_edge = font_types.Fixed(589824),
			is_bottom = false,
		},
		// csBottomEdge	37421056	int
		// csTopEdge	38141952	int
		// csFlatEdge	37421056	int
		// dsFlatEdge	589824	int
		// bottomZone	0 '\0'	unsigned char
		{
			cs_bottom_edge = font_types.Fixed(37421056),
			cs_top_edge = font_types.Fixed(38141952),
			cs_flat_edge = font_types.Fixed(37421056),
			ds_flat_edge = font_types.Fixed(589824),
			is_bottom = false,
		},
		// csBottomEdge	46792704	int
		// csTopEdge	47579136	int
		// csFlatEdge	46792704	int
		// dsFlatEdge	786432	int
		// bottomZone	0 '\0'	unsigned char
		{
			cs_bottom_edge = font_types.Fixed(46792704),
			cs_top_edge = font_types.Fixed(47579136),
			cs_flat_edge = font_types.Fixed(46792704),
			ds_flat_edge = font_types.Fixed(786432),
			is_bottom = false,
		},
		// csBottomEdge	49807360	int
		// csTopEdge	50593792	int
		// csFlatEdge	49807360	int
		// dsFlatEdge	786432	int
		// bottomZone	0 '\0'	unsigned char
		{
			cs_bottom_edge = font_types.Fixed(49807360),
			cs_top_edge = font_types.Fixed(50593792),
			cs_flat_edge = font_types.Fixed(49807360),
			ds_flat_edge = font_types.Fixed(786432),
			is_bottom = false,
		},
		// csBottomEdge	-16711680	int
		// csTopEdge	-15728640	int
		// csFlatEdge	-15728640	int
		// dsFlatEdge	-262144	int
		// bottomZone	1 '\x1'	unsigned char
		{
			cs_bottom_edge = font_types.Fixed(-16711680),
			cs_top_edge = font_types.Fixed(-15728640),
			cs_flat_edge = font_types.Fixed(-15728640),
			ds_flat_edge = font_types.Fixed(-262144),
			is_bottom = true,
		},
	}
	zones := hint_state_zones(&state)
	testing.expectf(t, slice.equal(zones, expected_zones[:]), "zones: %v, want %v", zones, expected_zones)
}

@(test)
port__outline__cff__hint__tests__blue_zone_capture :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := make_hint_state()
	bottom_edge := Hint {
		flags    = {.Pair_Bottom},
		ds_coord = font_types.fixed_from_f64(2.3),
	}
	top_edge := Hint {
		flags    = {.Pair_Top},
		// This value chosen to fit within the first "top" blue zone
		cs_coord = font_types.Fixed(35127297),
		ds_coord = font_types.fixed_from_f64(2.3),
	}
	// Capture both
	{
		bottom, top := bottom_edge, top_edge
		testing.expect(t, hint_state_capture(&state, &bottom, &top))
		testing.expect(t, hint_is_locked(&bottom))
		testing.expect(t, hint_is_locked(&top))
	}
	// Capture none
	{
		// Used to guarantee the edges are below all blue zones and will
		// not be captured
		min_cs_coord := font_types.FIXED_MIN
		bottom, top := bottom_edge, top_edge
		bottom.cs_coord = min_cs_coord
		top.cs_coord = min_cs_coord
		testing.expect(t, !hint_state_capture(&state, &bottom, &top))
		testing.expect(t, !hint_is_locked(&bottom))
		testing.expect(t, !hint_is_locked(&top))
	}
	// Capture bottom, ignore invalid top
	{
		bottom, top := bottom_edge, top_edge
		// Empty flags == invalid hint
		top.flags = {}
		testing.expect(t, hint_state_capture(&state, &bottom, &top))
		testing.expect(t, hint_is_locked(&bottom))
		testing.expect(t, !hint_is_locked(&top))
	}
	// Capture top, ignore invalid bottom
	{
		bottom, top := bottom_edge, top_edge
		// Empty flags == invalid hint
		bottom.flags = {}
		testing.expect(t, hint_state_capture(&state, &bottom, &top))
		testing.expect(t, !hint_is_locked(&bottom))
		testing.expect(t, hint_is_locked(&top))
	}
}

@(test)
port__outline__cff__hint__tests__hint_mask_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	MAX_BITS :: HINT_MASK_SIZE * 8
	all_bits := HINT_MASK_ALL
	for i in 0 ..< MAX_BITS {
		testing.expect(t, hint_mask_get(&all_bits, i))
	}
	odd_bytes: [HINT_MASK_SIZE]u8 = 0b01010101
	odd_bits, ok := hint_mask_make(odd_bytes[:])
	testing.expect(t, ok)
	for i in 0 ..< MAX_BITS {
		testing.expect_value(t, hint_mask_get(&odd_bits, i), i & 1 != 0)
	}
	cleared_bits := odd_bits
	for i in 0 ..< MAX_BITS {
		if i & 1 != 0 {
			hint_mask_clear(&cleared_bits, i)
		}
	}
	testing.expect_value(t, cleared_bits.mask, Hint_Mask{}.mask)
}

@(test)
port__outline__cff__hint__tests__hint_mapping :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("../read_fonts/testdata/cff-02/cantarell_vf_trimmed.ttf")
	data, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s", path) {
		return
	}
	defer delete(data)
	font, font_err := read_fonts.font_ref_make(data)
	testing.expect(t, font_err == nil)
	table, table_ok := read_fonts.font_ref_table_data(&font, font_types.Tag{'C', 'F', 'F', '2'})
	testing.expect(t, table_ok)
	head, head_err := read_fonts.table_provider_head(&font)
	testing.expect(t, head_err == nil)
	cff, cff_err := read_fonts.cff_font_make(table.bytes, 0, i32(read_fonts.head_units_per_em(&head)))
	testing.expect_value(t, cff_err, read_fonts.Error.None)
	coords: [2]font_types.F2_Dot14 = font_types.f2_dot14_from_f32(-1.0)
	hinted, hinted_err := hinted_subfont_make(&cff, 0, coords[:], 8.0)
	testing.expect_value(t, hinted_err, read_fonts.Error.None)
	state := hinted.hint_state
	initial_map := Hint_Map {
		scale = state.scale,
	}
	map_ := Hint_Map {
		scale = state.scale,
	}
	// Stem hints from Cantarell-VF.otf glyph id 2
	stems := [?]Stem_Hint {
		{min = font_types.Fixed(1376256), max = font_types.FIXED_ZERO},
		{min = font_types.Fixed(16318464), max = font_types.Fixed(17563648)},
		{min = font_types.Fixed(45481984), max = font_types.Fixed(44171264)},
	}
	hint_map_build(&map_, &state, HINT_MASK_ALL, &initial_map, stems[:], font_types.FIXED_ZERO, false)
	// FT generates the following hint map:
	//
	// index  csCoord  dsCoord  scale  flags
	//   0       0.00     0.00    526  gbL
	//   1     249.00   250.14    524  pb
	//   1     268.00   238.22    592  pt
	//   2     694.00   750.41    524  gtL
	expected_edges := [?]Hint {
		{
			index = 0,
			cs_coord = font_types.fixed_from_f64(0.0),
			ds_coord = font_types.fixed_from_f64(0.0),
			scale = font_types.Fixed(526),
			flags = {.Ghost_Bottom, .Locked},
		},
		{
			index = 1,
			cs_coord = font_types.Fixed(16318464),
			ds_coord = font_types.Fixed(131072),
			scale = font_types.Fixed(524),
			flags = {.Pair_Bottom},
		},
		{
			index = 1,
			cs_coord = font_types.Fixed(17563648),
			ds_coord = font_types.Fixed(141028),
			scale = font_types.Fixed(592),
			flags = {.Pair_Top},
		},
		{
			index = 2,
			cs_coord = font_types.Fixed(45481984),
			ds_coord = font_types.Fixed(393216),
			scale = font_types.Fixed(524),
			flags = {.Ghost_Top, .Locked},
		},
	}
	edges := map_.edges[:map_.len]
	testing.expectf(t, slice.equal(expected_edges[:], edges), "edges: %v, want %v", edges, expected_edges)
	// And FT generates the following mappings
	mappings := [?][2]i32 {
		// (coord in font units, expected hinted coord in device space) in 16.16
		{0, 0}, // 0 -> 0
		{44302336, 382564}, // 676 -> 5.828125
		{45481984, 393216}, // 694 -> 6
		{16318464, 131072}, // 249 -> 2
		{17563648, 141028}, // 268 -> 2.140625
		{49676288, 426752}, // 758 -> 6.5
		{56754176, 483344}, // 866 -> 7.375
		{57868288, 492252}, // 883 -> 7.5
		{50069504, 429896}, // 764 -> 6.546875
	}
	for mapping in mappings {
		testing.expect_value(t, hint_map_transform(&map_, font_types.Fixed(mapping[0])), font_types.Fixed(mapping[1]))
	}
}

@(test)
port__outline__cff__hint__tests__midpoint_avoids_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// We encountered an overflow in the hint_map_insert midpoint
	// calculation for glyph id 950 at size 74 in
	// KawkabMono-Bold v0.501 <https://github.com/aiaf/kawkab-mono/tree/v0.501>.
	// Test that our midpoint function doesn't overflow when the sum of
	// the high 16 bits of the two values exceeds max(i16).
	a := i32(max(i16))
	b := a - 1
	testing.expect(t, a + b > i32(max(i16)))
	mid := midpoint(font_types.fixed_from_i32(a), font_types.fixed_from_i32(b))
	testing.expect_value(t, i32(mid) >> 16, (a + b) / 2)
}

// Hinting_Sink is mostly pass-through. This test captures the logic
// around omission of pending lines that match subpath start.
// See hinting_sink_maybe_close_subpath for details.
@(test)
port__outline__cff__hint__tests__hinting_sink_omits_closing_line_that_matches_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := Hint_State {
		scale = font_types.FIXED_ONE,
	}
	path := path_default()
	defer delete(path.commands)
	sink := hinting_sink_make(&state, &path.command_sink)
	out := &sink.command_sink
	move1_2 := Move_To{font_types.fixed_from_f64(1.0), font_types.fixed_from_f64(2.0)}
	line2_3 := Line_To{font_types.fixed_from_f64(2.0), font_types.fixed_from_f64(3.0)}
	line1_2 := Line_To{font_types.fixed_from_f64(1.0), font_types.fixed_from_f64(2.0)}
	line3_4 := Line_To{font_types.fixed_from_f64(3.0), font_types.fixed_from_f64(4.0)}
	curve := Curve_To {
		font_types.fixed_from_f64(3.0),
		font_types.fixed_from_f64(4.0),
		font_types.fixed_from_f64(5.0),
		font_types.fixed_from_f64(6.0),
		font_types.fixed_from_f64(1.0),
		font_types.fixed_from_f64(2.0),
	}
	// First subpath, closing line matches start
	read_fonts.command_sink_move_to(out, move1_2[0], move1_2[1])
	read_fonts.command_sink_line_to(out, line2_3[0], line2_3[1])
	read_fonts.command_sink_line_to(out, line1_2[0], line1_2[1])
	// Second subpath, closing line does not match start
	read_fonts.command_sink_move_to(out, move1_2[0], move1_2[1])
	read_fonts.command_sink_line_to(out, line2_3[0], line2_3[1])
	read_fonts.command_sink_line_to(out, line3_4[0], line3_4[1])
	// Third subpath, ends with cubic. Still emits a close command
	// even though end point matches start.
	read_fonts.command_sink_move_to(out, move1_2[0], move1_2[1])
	read_fonts.command_sink_line_to(out, line2_3[0], line2_3[1])
	read_fonts.command_sink_curve_to(out, curve[0], curve[1], curve[2], curve[3], curve[4], curve[5])
	read_fonts.command_sink_finish(out)
	// Subpaths always end with a close command. If a final line coincides
	// with the start of a subpath, it is omitted.
	expected := [?]Command {
		// First subpath
		move1_2,
		line2_3,
		// line1_2 is omitted
		Close{},
		// Second subpath
		move1_2,
		line2_3,
		line3_4,
		Close{},
		// Third subpath
		move1_2,
		line2_3,
		curve,
		Close{},
	}
	testing.expectf(t, slice.equal(path.commands[:], expected[:]), "path: %v, want %v", path.commands, expected)
}

Command :: union #no_nil {
	Move_To,
	Line_To,
	Curve_To,
	Close,
}
Move_To :: distinct [2]Fixed
Line_To :: distinct [2]Fixed
Curve_To :: distinct [6]Fixed
Close :: struct {}

Path :: struct {
	command_sink: read_fonts.Command_Sink,
	commands:     [dynamic]Command, // Owned.
}

path_default :: proc() -> Path {
	return {command_sink = {vtable = &path_vtable}, commands = make([dynamic]Command)}
}

@(rodata)
path_vtable := read_fonts.Command_Sink_VTable {
	move_to = proc(sink: ^read_fonts.Command_Sink, x, y: Fixed) {
		self := container_of(sink, Path, "command_sink")
		append(&self.commands, Move_To{x, y})
	},
	line_to = proc(sink: ^read_fonts.Command_Sink, x, y: Fixed) {
		self := container_of(sink, Path, "command_sink")
		append(&self.commands, Line_To{x, y})
	},
	curve_to = proc(sink: ^read_fonts.Command_Sink, cx0, cy0, cx1, cy1, x, y: Fixed) {
		self := container_of(sink, Path, "command_sink")
		append(&self.commands, Curve_To{cx0, cy0, cx1, cy1, x, y})
	},
	close = proc(sink: ^read_fonts.Command_Sink) {
		self := container_of(sink, Path, "command_sink")
		append(&self.commands, Close{})
	},
}

// --- The hinter's golden test ---

// Records commands as the oracle writes them: ` M x y`, ` L x y`,
// ` C cx0 cy0 cx1 cy1 x y`, ` Z` and ` E` (`finish`), with the coordinates'
// 16.16 bits in decimal.
Golden_Recorder :: struct {
	command_sink: read_fonts.Command_Sink,
	text:         ^strings.Builder,
}

golden_command :: proc(sink: ^read_fonts.Command_Sink, op: string, values: []Fixed) {
	self := container_of(sink, Golden_Recorder, "command_sink")
	strings.write_byte(self.text, ' ')
	strings.write_string(self.text, op)
	for value in values {
		strings.write_byte(self.text, ' ')
		strings.write_int(self.text, int(i32(value)))
	}
}

@(rodata)
golden_recorder_vtable := read_fonts.Command_Sink_VTable {
	move_to = proc(sink: ^read_fonts.Command_Sink, x, y: Fixed) {
		golden_command(sink, "M", {x, y})
	},
	line_to = proc(sink: ^read_fonts.Command_Sink, x, y: Fixed) {
		golden_command(sink, "L", {x, y})
	},
	curve_to = proc(sink: ^read_fonts.Command_Sink, cx0, cy0, cx1, cy1, x, y: Fixed) {
		golden_command(sink, "C", {cx0, cy0, cx1, cy1, x, y})
	},
	close = proc(sink: ^read_fonts.Command_Sink) {
		golden_command(sink, "Z", {})
	},
	finish = proc(sink: ^read_fonts.Command_Sink) {
		golden_command(sink, "E", {})
	},
}

golden_state_text :: proc(b: ^strings.Builder, state: ^Hint_State) {
	fmt.sbprintf(
		b,
		"state scale=%d blue_scale=%d suppress=%d em_box=%d boost=%d zones=%d",
		i32(state.scale),
		i32(state.blue_scale),
		int(state.suppress_overshoot),
		int(state.do_em_box_hints),
		i32(state.boost),
		state.zone_count,
	)
	for zone in hint_state_zones(state) {
		fmt.sbprintf(
			b,
			" %d:%d:%d:%d:%d",
			int(zone.is_bottom),
			i32(zone.cs_bottom_edge),
			i32(zone.cs_top_edge),
			i32(zone.cs_flat_edge),
			i32(zone.ds_flat_edge),
		)
	}
}

golden_fixed :: proc(t: ^testing.T, text: string) -> Fixed {
	value, ok := strconv.parse_i64_of_base(text, 10)
	testing.expectf(t, ok, "bad number %q in hint-cases.txt", text)
	return font_types.Fixed(i32(value))
}

golden_blues :: proc(t: ^testing.T, text: string) -> read_fonts.Blues {
	values := make([dynamic]Fixed, context.temp_allocator)
	if text != "-" {
		for part in strings.split(text, ",", context.temp_allocator) {
			append(&values, golden_fixed(t, part))
		}
	}
	return read_fonts.blues_make(values[:])
}

// The bytes of a `mask` or `counter` line: hex, or `-` for none.
golden_mask :: proc(t: ^testing.T, text: string) -> []u8 {
	if text == "-" {
		return {}
	}
	bytes_ := make([]u8, len(text) / 2, context.temp_allocator)
	for &byte_, i in bytes_ {
		value, ok := strconv.parse_u64_of_base(text[i * 2:i * 2 + 2], 16)
		testing.expectf(t, ok, "bad mask %q in hint-cases.txt", text)
		byte_ = u8(value)
	}
	return bytes_
}

// The hint state and the hinted commands of every case, bit for bit.
@(test)
port__outline__cff__hint__golden__hinter_matches_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/cff-hint-05/hint-cases.txt")
	data, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s", path) {
		return
	}
	defer delete(data)
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	recorder := Golden_Recorder {
		command_sink = {vtable = &golden_recorder_vtable},
		text = &text,
	}
	name: string
	state: Hint_State
	sink: Hinting_Sink
	cases, failures := 0, 0
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		free_all(context.temp_allocator)
		if strings.has_prefix(line, "=") {
			if strings.has_prefix(line, "= state ") {
				b := strings.builder_make(context.temp_allocator)
				strings.write_string(&b, "= ")
				golden_state_text(&b, &state)
				if !testing.expectf(
					t,
					strings.to_string(b) == line,
					"%s:\n  want: %s\n  got:  %s",
					name,
					line,
					strings.to_string(b),
				) {
					failures += 1
				}
			} else if !testing.expectf(
				t,
				strings.to_string(text) == line[1:],
				"%s:\n  want: %s\n  got:  =%s",
				name,
				line,
				strings.to_string(text),
			) {
				failures += 1
			}
			// The first cases that differ say enough.
			if failures >= 5 {
				return
			}
			continue
		}
		f := strings.split(line, " ", context.temp_allocator)
		out := &sink.command_sink
		switch f[0] {
		case "case":
			name = f[1]
			cases += 1
			strings.builder_reset(&text)
		case "params":
			value :: proc(field: string) -> string {
				return field[strings.index_byte(field, '=') + 1:]
			}
			params := Hint_Params {
				language_group     = i32(golden_fixed(t, value(f[2]))),
				blue_scale         = golden_fixed(t, value(f[3])),
				blue_shift         = golden_fixed(t, value(f[4])),
				blue_fuzz          = golden_fixed(t, value(f[5])),
				blues              = golden_blues(t, value(f[6])),
				other_blues        = golden_blues(t, value(f[7])),
				family_blues       = golden_blues(t, value(f[8])),
				family_other_blues = golden_blues(t, value(f[9])),
			}
			state = hint_state_make(&params, golden_fixed(t, value(f[1])))
			sink = hinting_sink_make(&state, &recorder.command_sink)
		case "hstem":
			read_fonts.command_sink_hstem(out, golden_fixed(t, f[1]), golden_fixed(t, f[2]))
		case "vstem":
			read_fonts.command_sink_vstem(out, golden_fixed(t, f[1]), golden_fixed(t, f[2]))
		case "mask":
			read_fonts.command_sink_hint_mask(out, golden_mask(t, f[1]))
		case "counter":
			read_fonts.command_sink_counter_mask(out, golden_mask(t, f[1]))
		case "clear":
			read_fonts.command_sink_clear_hints(out)
		case "move":
			read_fonts.command_sink_move_to(out, golden_fixed(t, f[1]), golden_fixed(t, f[2]))
		case "line":
			read_fonts.command_sink_line_to(out, golden_fixed(t, f[1]), golden_fixed(t, f[2]))
		case "curve":
			read_fonts.command_sink_curve_to(
				out,
				golden_fixed(t, f[1]),
				golden_fixed(t, f[2]),
				golden_fixed(t, f[3]),
				golden_fixed(t, f[4]),
				golden_fixed(t, f[5]),
				golden_fixed(t, f[6]),
			)
		case "close":
			read_fonts.command_sink_close(out)
		case "finish":
			read_fonts.command_sink_finish(out)
		case:
			testing.expectf(t, false, "unknown line %q in hint-cases.txt", line)
			return
		}
	}
	testing.expect_value(t, cases, 455)
}
