#+test
#+private file
package mln_third_party_earcut

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// One case of testdata/cases.tsv: a polygon, and the oracle's triangle indices
// for it; `panics` when the oracle refuses it.
Golden_Case :: struct {
	name:   string,
	data:   [dynamic][2]f64,
	holes:  [dynamic]u32,
	out:    [dynamic]u32,
	panics: bool,
}

// A coordinate of testdata/cases.tsv: a decimal integer, or `x` and the
// f64's bits in hex.
parse_coordinate :: proc(field: string) -> (value: f64, ok: bool) {
	if strings.has_prefix(field, "x") {
		bits := strconv.parse_u64_of_base(field[1:], 16) or_return
		return transmute(f64)bits, true
	}
	integer := strconv.parse_i64_of_base(field, 10) or_return
	return f64(integer), true
}

// The space-separated `u32`s of `field`, appended to `values`.
parse_indices :: proc(field: string, values: ^[dynamic]u32) -> bool {
	for word in strings.split(field, " ", context.temp_allocator) {
		if word == "" {
			continue
		}
		value := strconv.parse_u64_of_base(word, 10) or_return
		if value > u64(max(u32)) {
			return false
		}
		append(values, u32(value))
	}
	return true
}

// The cases of testdata/cases.tsv whose names start with `prefix`, in file
// order, in temp memory; nil after failing the test.
read_cases :: proc(t: ^testing.T, prefix: string) -> []Golden_Case {
	path := testkit.package_file("testdata/cases.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	cases := make([dynamic]Golden_Case, context.temp_allocator)
	current: ^Golden_Case
	text := string(data)
	line_no := 0
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		tab := strings.index_byte(row, '\t')
		if tab < 0 {
			testing.expectf(t, false, "%s:%d: malformed row", path, line_no)
			return nil
		}
		label, rest := row[:tab], row[tab + 1:]
		ok := true
		switch label {
		case "case":
			current = nil
			if strings.has_prefix(rest, prefix) {
				append(
					&cases,
					Golden_Case {
						name = rest,
						data = make([dynamic][2]f64, context.temp_allocator),
						holes = make([dynamic]u32, context.temp_allocator),
						out = make([dynamic]u32, context.temp_allocator),
					},
				)
				current = &cases[len(cases) - 1]
			}
		case "data":
			if current == nil {
				continue
			}
			words := make([dynamic]string, context.temp_allocator)
			for word in strings.split(rest, " ", context.temp_allocator) {
				if word != "" {
					append(&words, word)
				}
			}
			if len(words) % 2 != 0 {
				ok = false
				break
			}
			for k := 0; k < len(words); k += 2 {
				x, x_ok := parse_coordinate(words[k])
				y, y_ok := parse_coordinate(words[k + 1])
				if !x_ok || !y_ok {
					ok = false
					break
				}
				append(&current.data, [2]f64{x, y})
			}
		case "holes":
			if current == nil {
				continue
			}
			ok = parse_indices(rest, &current.holes)
		case "out":
			if current == nil {
				continue
			}
			if rest == "panic" {
				current.panics = true
			} else {
				ok = parse_indices(rest, &current.out)
			}
		case:
			ok = false
		}
		if !ok {
			testing.expectf(t, false, "%s:%d: malformed %q row", path, line_no, label)
			return nil
		}
	}
	if len(cases) == 0 {
		testing.expectf(t, false, "%s has no %q cases", path, prefix)
		return nil
	}
	return cases[:]
}

// Triangulates every case of `prefix` with one shared instance and output, as
// the tessellator reuses them, and compares the indices with the oracle's.
expect_cases_triangulate_as_earcut :: proc(t: ^testing.T, prefix: string) {
	cases := read_cases(t, prefix)
	if cases == nil {
		return
	}
	e := earcut_make()
	defer earcut_destroy(&e)
	out := make([dynamic]u32)
	defer delete(out)
	append(&out, 7, 7, 7) // `earcut_earcut` clears what the output holds.
	for c in cases {
		earcut_earcut(&e, c.data[:], c.holes[:], &out)
		// Where the oracle refuses the input, no triangles are left.
		want := c.out[:]
		if c.panics {
			want = nil
		}
		if len(out) != len(want) {
			testing.expectf(t, false, "%s: %d indices, the crate's %d", c.name, len(out), len(want))
			continue
		}
		for index, k in out {
			if index != want[k] {
				testing.expectf(t, false, "%s: index %d is %d, the crate's %d", c.name, k, index, want[k])
				break
			}
		}
	}
}

@(test)
port__lib__edge_cases_triangulate_as_earcut :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cases_triangulate_as_earcut(t, "edge/")
}

@(test)
port__lib__random_polygons_triangulate_as_earcut :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_cases_triangulate_as_earcut(t, "random/")
}

FNV_OFFSET :: u64(0xcbf29ce484222325)
FNV_PRIME :: u64(0x00000100000001b3)

fnv :: proc(hash_: ^u64, bytes_: []byte) {
	for b in bytes_ {
		hash_^ ~= u64(b)
		hash_^ *= FNV_PRIME
	}
}

fnv_u64 :: proc(hash_: ^u64, value: u64) {
	bytes := transmute([8]byte)u64le(value)
	fnv(hash_, bytes[:])
}

fnv_u32 :: proc(hash_: ^u64, value: u32) {
	bytes := transmute([4]byte)u32le(value)
	fnv(hash_, bytes[:])
}

// A protobuf reader over a vector tile, as the oracle's.
Pbf_Reader :: struct {
	buf: []byte,
	pos: int,
}

Pbf_Field :: struct {
	number: u64,
	wire:   u64,
	value:  u64, // a varint field's value
	bytes:  []byte, // a length-delimited field's bytes
}

pbf_varint :: proc(r: ^Pbf_Reader) -> (value: u64, ok: bool) {
	shift: uint = 0
	for {
		if r.pos >= len(r.buf) {
			return 0, false
		}
		b := r.buf[r.pos]
		r.pos += 1
		if shift < 64 {
			value |= u64(b & 0x7f) << shift
		}
		shift += 7
		if b & 0x80 == 0 {
			return value, true
		}
	}
}

pbf_field :: proc(r: ^Pbf_Reader) -> (field: Pbf_Field, ok: bool) {
	if r.pos >= len(r.buf) {
		return {}, false
	}
	key := pbf_varint(r) or_return
	field.number, field.wire = key >> 3, key & 7
	switch field.wire {
	case 0:
		field.value = pbf_varint(r) or_return
	case 1:
		r.pos += 8
	case 2:
		n := pbf_varint(r) or_return
		if n > u64(len(r.buf) - r.pos) {
			return {}, false
		}
		field.bytes = r.buf[r.pos:r.pos + int(n)]
		r.pos += int(n)
	case 5:
		r.pos += 4
	case:
		return {}, false
	}
	return field, true
}

Tile_Point :: [2]i16

// The rings of an MVT geometry, as the engine decodes them, in temp memory.
decode_geometry :: proc(commands: []u32, scale: f32) -> (rings: [][dynamic]Tile_Point, ok: bool) {
	min_, max_ := f32(min(i16)), f32(max(i16))
	list := make([dynamic][dynamic]Tile_Point, context.temp_allocator)
	ring := make([dynamic]Tile_Point, context.temp_allocator)
	x, y: i64
	k := 0
	for k < len(commands) {
		command := commands[k]
		k += 1
		count := int(command >> 3)
		switch id := command & 7; id {
		case 1, 2:
			for _ in 0 ..< count {
				if k + 1 >= len(commands) {
					return nil, false
				}
				dx, dy := commands[k], commands[k + 1]
				k += 2
				if id == 1 && len(ring) != 0 {
					append(&list, ring)
					ring = make([dynamic]Tile_Point, context.temp_allocator)
				}
				x += i64(zigzag(dx))
				y += i64(zigzag(dy))
				px := math.round(f32(x) * scale)
				py := math.round(f32(y) * scale)
				if px > max_ || px < min_ || py > max_ || py < min_ {
					return nil, false
				}
				append(&ring, Tile_Point{support.saturating_cast(i16, px), support.saturating_cast(i16, py)})
			}
		case 7:
			if len(ring) != 0 {
				append(&ring, ring[0])
			}
		case:
			return nil, false
		}
	}
	append(&list, ring)
	return list[:], true
}

zigzag :: proc(value: u32) -> i32 {
	return i32(value >> 1) ~ -i32(value & 1)
}

tile_signed_area :: proc(ring: []Tile_Point) -> f64 {
	if len(ring) == 0 {
		return 0
	}
	prev := ring[len(ring) - 1]
	sum: i64 = 0
	for p in ring {
		sum += (i64(prev.x) - i64(p.x)) * (i64(p.y) + i64(prev.y))
		prev = p
	}
	return f64(sum)
}

// The polygons of `rings`, each its outer ring followed by its holes, in temp
// memory.
classify_rings :: proc(rings: [][dynamic]Tile_Point) -> [][dynamic][dynamic]Tile_Point {
	polygons := make([dynamic][dynamic][dynamic]Tile_Point, context.temp_allocator)
	if len(rings) <= 1 {
		polygon := make([dynamic][dynamic]Tile_Point, context.temp_allocator)
		append(&polygon, ..rings)
		append(&polygons, polygon)
		return polygons[:]
	}
	polygon := make([dynamic][dynamic]Tile_Point, context.temp_allocator)
	exterior: Maybe(bool)
	for ring in rings {
		area := tile_signed_area(ring[:])
		if area == 0 {
			continue
		}
		clockwise := area > 0
		if exterior == nil {
			exterior = clockwise
		}
		if exterior.? == clockwise && len(polygon) != 0 {
			append(&polygons, polygon)
			polygon = make([dynamic][dynamic]Tile_Point, context.temp_allocator)
		}
		append(&polygon, ring)
	}
	if len(polygon) != 0 {
		append(&polygons, polygon)
	}
	return polygons[:]
}

Layer_Stats :: struct {
	polygons: u64,
	vertices: u64,
	indices:  u64,
	input:    u64,
	output:   u64,
}

// The rows of testdata/tiles.tsv for the tile at `path`: each layer with
// polygons, triangulated as the oracle does. Nil after failing the test.
tile_rows :: proc(t: ^testing.T, path: string) -> []string {
	bytes, ok := testkit.read_crate_file(t, "", path, context.temp_allocator)
	if !ok {
		return nil
	}
	rows := make([dynamic]string, context.temp_allocator)
	// One instance per tile, as a thread's shared tessellator is reused.
	e := earcut_make()
	defer earcut_destroy(&e)
	out := make([dynamic]u32)
	defer delete(out)
	data := make([dynamic][2]f64)
	defer delete(data)
	holes := make([dynamic]u32)
	defer delete(holes)
	tile := Pbf_Reader{bytes, 0}
	for {
		layer_field := pbf_field(&tile) or_break
		if layer_field.number != 3 || layer_field.wire != 2 {
			continue
		}
		name := ""
		extent: u64 = 4096
		features := make([dynamic][]byte, context.temp_allocator)
		layer := Pbf_Reader{layer_field.bytes, 0}
		for {
			f := pbf_field(&layer) or_break
			switch {
			case f.number == 1 && f.wire == 2:
				name = string(f.bytes)
			case f.number == 2 && f.wire == 2:
				append(&features, f.bytes)
			case f.number == 5 && f.wire == 0:
				extent = f.value
			}
		}
		scale := f32(8192) / f32(extent)
		stats := Layer_Stats {
			input  = FNV_OFFSET,
			output = FNV_OFFSET,
		}
		for feature_bytes in features {
			feature := Pbf_Reader{feature_bytes, 0}
			kind: u64 = 0
			commands := make([dynamic]u32, context.temp_allocator)
			for {
				f := pbf_field(&feature) or_break
				switch {
				case f.number == 3 && f.wire == 0:
					kind = f.value
				case f.number == 4 && f.wire == 2:
					packed := Pbf_Reader{f.bytes, 0}
					for packed.pos < len(f.bytes) {
						v := pbf_varint(&packed) or_break
						append(&commands, u32(v)) // truncates
					}
				}
			}
			if kind != 3 {
				continue
			}
			rings := decode_geometry(commands[:], scale) or_continue
			for polygon in classify_rings(rings[:]) {
				// The tessellator returns before earcut on an empty outer ring.
				if len(polygon) == 0 || len(polygon[0]) == 0 {
					continue
				}
				clear(&data)
				clear(&holes)
				for ring, i in polygon {
					if i > 0 {
						append(&holes, u32(len(data)))
					}
					for p in ring {
						append(&data, [2]f64{f64(p.x), f64(p.y)})
					}
				}
				earcut_earcut(&e, data[:], holes[:], &out)
				stats.polygons += 1
				stats.vertices += u64(len(data))
				stats.indices += u64(len(out))
				fnv_u64(&stats.input, u64(len(data)))
				for p in data {
					fnv_u64(&stats.input, transmute(u64)p[0])
					fnv_u64(&stats.input, transmute(u64)p[1])
				}
				fnv_u64(&stats.input, u64(len(holes)))
				for h in holes {
					fnv_u32(&stats.input, h)
				}
				fnv_u64(&stats.output, u64(len(out)))
				for index in out {
					fnv_u32(&stats.output, index)
				}
			}
		}
		if stats.polygons > 0 {
			append(
				&rows,
				fmt.tprintf(
					"%s\t%s\t%d\t%d\t%d\t%016x\t%016x",
					path,
					name,
					stats.polygons,
					stats.vertices,
					stats.indices,
					stats.input,
					stats.output,
				),
			)
		}
	}
	return rows[:]
}

@(test)
port__lib__tile_polygons_triangulate_as_earcut :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/tiles.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	// The golden rows grouped by tile, in file order.
	tiles := make([dynamic]string, context.temp_allocator)
	rows := make(map[string][dynamic]string, context.temp_allocator)
	text := string(data)
	for row in strings.split_lines_iterator(&text) {
		if row == "" || row[0] == '#' {
			continue
		}
		tab := strings.index_byte(row, '\t')
		if tab < 0 {
			testing.expectf(t, false, "%s: malformed row %q", path, row)
			return
		}
		tile := row[:tab]
		if tile not_in rows {
			append(&tiles, tile)
			rows[tile] = make([dynamic]string, context.temp_allocator)
		}
		append(&rows[tile], row)
	}
	testing.expect(t, len(tiles) > 0, "tiles.tsv lists no tiles")
	for tile in tiles {
		got := tile_rows(t, tile)
		if got == nil {
			continue
		}
		want := rows[tile][:]
		if len(got) != len(want) {
			testing.expectf(t, false, "%s: %d layers with polygons, the oracle's %d", tile, len(got), len(want))
			continue
		}
		for row, k in got {
			testing.expectf(t, row == want[k], "got  %s\nwant %s", row, want[k])
		}
	}
}
