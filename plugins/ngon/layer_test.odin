#+test
#+private file
package mln_plugins_ngon

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

PI :: f32(math.PI)

@(test)
layer__tests__a_stroke_is_as_wide_along_each_edge :: proc(t: ^testing.T) {
	testkit.begin(t)
	square := Shape {
		corners      = 4,
		radius       = 10.0,
		stroke_width = 2.0,
		rotate       = 0.0,
	}
	// The outer edge's apothem is the fill's plus the stroke's width.
	apothem := shape_outer_radius(&square) * math.cos(PI / 4.0)
	testkit.expect_abs_diff_eq(t, apothem, 10.0 * math.cos(PI / 4.0) + 2.0, epsilon = 1e-4)
}

@(test)
layer__tests__the_first_corner_is_on_top_and_corners_turn_clockwise :: proc(t: ^testing.T) {
	testkit.begin(t)
	center := [2]f32{100.0, 100.0}
	triangle := Shape {
		corners      = 3,
		radius       = 0.0,
		stroke_width = 0.0,
		rotate       = 0.0,
	}
	down := shape_outline(&triangle, center, 20.0, false)
	defer delete(down, context.allocator)
	testkit.expect_abs_diff_eq(t, down[0], [2]f32{100.0, 80.0}, epsilon = 1e-4)
	testing.expect(t, down[1].x > 100.0 && down[1].y > 100.0)
	up := shape_outline(&triangle, center, 20.0, true)
	defer delete(up, context.allocator)
	testkit.expect_abs_diff_eq(t, up[0], [2]f32{100.0, 120.0}, epsilon = 1e-4)
	testing.expect(t, up[1].x > 100.0 && up[1].y < 100.0)
	turned := triangle
	turned.rotate = PI / 2.0
	turned_outline := shape_outline(&turned, center, 20.0, false)
	defer delete(turned_outline, context.allocator)
	testkit.expect_abs_diff_eq(t, turned_outline[0], [2]f32{120.0, 100.0}, epsilon = 1e-4)
}

@(test)
layer__tests__an_outline_is_not_rounded_to_whole_units :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A point a quarter unit outside a corner misses the polygon, and
	// one a quarter unit inside hits it.
	square := Shape {
		corners      = 4,
		radius       = 2.0,
		stroke_width = 0.0,
		rotate       = PI / 4.0,
	}
	outline := shape_outline(&square, [2]f32{}, 2.0, false)
	defer delete(outline, context.allocator)
	corner := 2.0 * math.sin(PI / 4.0)
	testing.expect(t, !polygons_intersect([][2]f32{{corner + 0.25, corner + 0.25}}, outline))
	testing.expect(t, polygons_intersect([][2]f32{{corner - 0.25, corner - 0.25}}, outline))
}

// ---- Golden tests (testdata/README.md): the layer's callbacks, run on a
// recording host whose answers come from random numbers, make the calls the
// oracle's make, in their order and with their arguments.

@(test)
port__layer__the_plugin_and_its_program_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "plugin")
}

@(test)
port__layer__build_tile_geometry_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "build")
}

@(test)
port__layer__query_radius_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "query_radius")
}

@(test)
port__layer__evaluate_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "evaluate")
}

@(test)
port__layer__create_tile_resources_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "tile")
}

@(test)
port__layer__prepare_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "prepare")
}

@(test)
port__layer__hit_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "hit")
}

@(test)
port__layer__shapes_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "shape")
}

@(test)
port__lib__register_adds_the_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	Registrar :: struct {
		plugin_registrar: mln_plugin.Plugin_Registrar,
		added:            int,
		refuses:          bool,
	}
	@(static, rodata)
	vtable := mln_plugin.Plugin_Registrar_VTable {
		add_layer_plugin = proc(
			registrar: ^mln_plugin.Plugin_Registrar,
			plugin: support.Erased,
			table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
		) -> (
			err: mln_plugin.Error,
		) {
			plugin := plugin
			defer support.erased_destroy(&plugin)
			self := container_of(registrar, Registrar, "plugin_registrar")
			if table.desc((^struct{})(plugin.ptr)).name == LAYER_TYPE {
				self.added += 1
			}
			return mln_plugin.error_already_exists(LAYER_TYPE) if self.refuses else nil
		},
	}
	registrar := Registrar {
		plugin_registrar = {vtable = &vtable},
	}
	testing.expect(t, register(&registrar.plugin_registrar) == nil)
	testing.expect_value(t, registrar.added, 1)
	registrar.refuses = true
	testing.expect_value(
		t,
		error_text(register(&registrar.plugin_registrar)),
		"AlreadyExists: org.maplibre.mlnrs.plugin.ngon",
	)
	testing.expect_value(t, registrar.added, 2)
}

// The recording host: every call a callback makes on it is a line of the trace,
// and its answers come from the scene's random numbers, drawn in call order.
// The oracle's host does the same, call for call.
Fake :: struct {
	host_backend:    mln_plugin.Host,
	evaluated:       mln_plugin.Evaluated_Layer,
	evaluate:        mln_plugin.Evaluate_Cx,
	view:            mln_plugin.View,
	frame:           mln_plugin.Frame,
	read:            mln_plugin.Prepare_Cx_Read_Backend,
	write:           mln_plugin.Prepare_Cx_Backend,
	resources:       mln_plugin.Resources,
	paint_resources: mln_plugin.Paint_Resources_Backend,
	draws:           mln_plugin.Draws,
	group:           mln_plugin.Draw_Group,
	build:           mln_plugin.Tile_Build_Cx,
	builder:         mln_plugin.Tile_Geometry_Builder,
	hit:             mln_plugin.Hit_Cx,
	trace:           strings.Builder, // In temp memory, as every string and ring here.
	rng:             u64,
	fail:            u64, // How many of 100 calls fail.
	force:           bool, // No call fails and nothing is absent.
	next_id:         u32,
	handles:         runtime.Allocator, // The host's handles.
	tiles:           []Maybe(Fake_Tile),
	kept:            Maybe(Ngon_Tile_Resources),
	other:           u32,
	big:             bool,
	query:           [][2]i16,
	screen:          []mln_plugin.Screen_Point,
}

Fake_Tile :: struct {
	tile_backend: mln_plugin.Tile,
	fake:         ^Fake,
	id:           mln_plugin.Tile_Id,
	draw_id:      mln_plugin.Tile_Id,
	geometry:     Maybe(Fake_Geometry),
}

Fake_Geometry :: struct {
	geometry_backend: mln_plugin.Tile_Geometry,
	fake:             ^Fake,
	metadata:         []u8,
}

FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)

// FNV-1a.
fnv_hash :: proc(bytes_: []u8, seed := FNV_OFFSET) -> u64 {
	hash_ := seed
	for byte_ in bytes_ {
		hash_ = (hash_ ~ u64(byte_)) * 0x0000_0100_0000_01b3
	}
	return hash_
}

// Runs the golden's scenes of `kind`: one scene's trace in full, or the line
// count and hash of a block of scenes'.
replay :: proc(t: ^testing.T, kind: string) {
	path := testkit.package_file("testdata/scenes.txt")
	golden, err := os.read_entire_file(path, context.allocator)
	defer delete(golden)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return
	}
	lines := strings.split_lines(strings.trim_suffix(string(golden), "\n"))
	defer delete(lines)
	ran := 0
	for i := 0; i < len(lines); {
		fields := strings.fields(strings.trim_prefix(lines[i], "< "), context.temp_allocator)
		start := i + 1
		i = start
		for i < len(lines) && strings.has_prefix(lines[i], "> ") {
			i += 1
		}
		if fields[0] != kind {
			continue
		}
		ran += 1
		seed, _ := strconv.parse_u64(fields[1])
		if len(fields) == 2 {
			done := strings.split_lines(strings.trim_suffix(scene(kind, seed), "\n"), context.temp_allocator)
			for line_, j in done {
				rust := strings.trim_prefix(lines[start + j], "> ") if start + j < i else "<nothing>"
				if !testing.expectf(
					t,
					testkit.golden_text(line_, rust),
					"%s %d, line %d:\n  Rust: %s\n  Odin: %s",
					kind,
					seed,
					j + 1,
					rust,
					line_,
				) {
					return
				}
			}
			testing.expectf(
				t,
				len(done) == i - start,
				"%s %d: %d of Rust's %d lines",
				kind,
				seed,
				len(done),
				i - start,
			)
		} else {
			count, _ := strconv.parse_u64(fields[2])
			total, hash_ := 0, FNV_OFFSET
			for n in seed ..< seed + count {
				trace := scene(kind, n)
				total += strings.count(trace, "\n")
				hash_ = fnv_hash(transmute([]u8)trace, hash_)
				free_all(context.temp_allocator)
			}
			testing.expectf(
				t,
				testkit.golden_text(fmt.tprintf("> %d %016x", total, hash_), lines[start], hashes = true),
				"%s %d %d: %d %016x, Rust %s (testdata/README.md says how to see Rust's lines)",
				kind,
				seed,
				count,
				total,
				hash_,
				lines[start],
			)
		}
		free_all(context.temp_allocator)
	}
	testing.expect(t, ran > 1)
}

// The trace of a scene, in temp memory.
scene :: proc(kind: string, seed: u64) -> string {
	f := &Fake {
		host_backend = {&fake_host_vtable},
		evaluated = {&fake_evaluated_vtable},
		evaluate = {&fake_evaluate_vtable},
		view = {&fake_view_vtable},
		frame = {&fake_frame_vtable},
		read = {&fake_read_vtable},
		write = {&fake_write_vtable},
		resources = {&fake_resources_vtable},
		paint_resources = {&fake_paint_resources_vtable},
		draws = {&fake_draws_vtable},
		group = {&fake_group_vtable},
		build = {&fake_build_vtable},
		builder = {&fake_builder_vtable},
		hit = {&fake_hit_vtable},
		trace = strings.builder_make(context.temp_allocator),
		rng = seed,
		handles = context.allocator,
	}
	fail := [4]u64{0, 0, 3, 20}
	f.fail = fail[next(f) % 4]
	table := &ngon_plugin_type
	evaluated := &f.evaluated
	frame := &f.frame
	host := &f.host_backend

	switch kind {
	case "plugin":
		plugin := Ngon_Plugin{}
		describe(f, table.desc(&plugin))
		last: Ngon_Instance
		err: mln_plugin.Error
		last, err = table.create_instance(&plugin, evaluated)
		report(f, err)
		for _ in 0 ..< 4 {
			line(f, "init")
			report(f, table.init(&plugin, host))
			line(f, "create")
			created, create_err := table.create_instance(&plugin, evaluated)
			report(f, create_err)
			table.instance_type.destroy(&last)
			last = created
		}
		line(f, "drop plugin")
		// A second destroy does nothing.
		table.destroy(&plugin)
		table.destroy(&plugin)
		line(f, "drop instance")
		table.instance_type.destroy(&last)
		table.instance_type.destroy(&last)
	case "build":
		plugin := Ngon_Plugin{}
		f.big = seed % 100 == 0
		cx := &f.build
		out := &f.builder
		err := table.build_tile_geometry(&plugin, cx, out)
		report(f, err)
		line(f, "ok" if err == nil else "failed")
	case "query_radius":
		plugin := Ngon_Plugin{}
		geometry := geometry_make(f)
		line(f, "radius %s", b32(table.query_radius(&plugin, &geometry.geometry_backend, evaluated)))
	case "evaluate":
		plugin, instance := made(f)
		f.force = false
		e := table.instance_type.evaluate(&instance, &f.evaluate)
		assert(e == mln_plugin.Evaluation{passes = e.passes})
		line(f, "passes %d", transmute(u32)e.passes)
		table.instance_type.destroy(&instance)
		table.destroy(&plugin)
	case "tile":
		plugin, instance := made(f)
		f.force = false
		table.destroy(&plugin)
		resources, err := tile_resources(f, &instance)
		report(f, err)
		if value, ok := &resources.?; ok {
			line(f, "made")
			table.instance_type.destroy_tile_resources(value)
			table.instance_type.destroy_tile_resources(value)
		} else if err == nil {
			line(f, "nothing")
		}
		table.instance_type.destroy(&instance)
	case "prepare":
		plugin, instance := made(f)
		err: mln_plugin.Error
		f.kept, err = tile_resources(f, &instance)
		assert(err == nil)
		strings.builder_reset(&f.trace)
		f.force = false
		f.tiles = make([]Maybe(Fake_Tile), int(next(f) % 5), context.temp_allocator)
		for &tile in f.tiles {
			if !chance(f, 8) {
				tile = tile_make(f)
			}
		}
		cx := mln_plugin.Prepare_Cx(Ngon_Tile_Resources) {
			evaluated          = evaluated,
			frame              = frame,
			projection_variant = mln_plugin.Projection_Variant.Mercator,
			ro                 = &f.read,
			rw                 = &f.write,
		}
		draws := &f.draws
		table.instance_type.prepare(&instance, &cx, draws)
		line(f, "prepared")
		table.instance_type.destroy_tile_resources(&f.kept.?)
		table.instance_type.destroy(&instance)
		table.destroy(&plugin)
	case "hit":
		plugin, instance := made(f)
		f.force = false
		f.query = near_ring(f, next(f) % 6)
		f.screen = make([]mln_plugin.Screen_Point, int(next(f) % 6), context.temp_allocator)
		for &p in f.screen {
			p.x = double(f, 0.0, 60.0)
			p.y = double(f, 0.0, 60.0)
		}
		switch _ in table.instance_type.hit(&instance, &f.hit) {
		case mln_plugin.Hit_Miss:
			line(f, "miss")
		case mln_plugin.Hit_In_Place:
			line(f, "in place")
		case f64:
			line(f, "at a distance")
		}
		table.instance_type.destroy(&instance)
		table.destroy(&plugin)
	case "shape":
		shape_scene(f, seed < 1000)
	}
	return strings.to_string(f.trace)
}

// Its outline's points are written in a full scene only.
shape_scene :: proc(f: ^Fake, full: bool) {
	shape: Shape
	shape.corners = 3 + u32(next(f) % 6) if chance(f, 80) else u32(next(f) % 361)
	shape.rotate = 0.0 if chance(f, 30) else float(f, -7.0, 7.0)
	center: [2]f32
	center.x = float(f, -50.0, 50.0)
	center.y = float(f, -50.0, 50.0)
	size := float(f, 0.0, 40.0)
	y_up := chance(f, 50)
	line(f, "outline %d %s %d", shape.corners, floats({shape.rotate, center.x, center.y, size}), int(y_up))
	outline := shape_outline(&shape, center, size, y_up)
	defer delete(outline, context.allocator)
	if full {
		for p in outline {
			line(f, "point %s", floats({p.x, p.y}))
		}
	}
	whole_number :: proc(f: ^Fake) -> f32 {
		return f32(next(f) % 5) - 2.0
	}
	for _ in 0 ..< 8 {
		whole := chance(f, 50)
		ring := make([][2]f32, int(next(f) % 6), context.temp_allocator)
		for &p in ring {
			if whole {
				p.x = whole_number(f)
				p.y = whole_number(f)
			} else {
				p.x = center.x + float(f, -45.0, 45.0)
				p.y = center.y + float(f, -45.0, 45.0)
			}
		}
		square := make([][2]f32, int(next(f) % 5), context.temp_allocator)
		for &p in square {
			p.x = whole_number(f)
			p.y = whole_number(f)
		}
		line(
			f,
			"intersect %d %d %d",
			int(polygons_intersect(ring, outline)),
			int(polygons_intersect(outline, ring)),
			int(polygons_intersect(ring, square)),
		)
	}
}

// A plugin and its instance, whose making isn't recorded.
made :: proc(f: ^Fake) -> (plugin: Ngon_Plugin, instance: Ngon_Instance) {
	f.force = true
	table := &ngon_plugin_type
	host := &f.host_backend
	plugin = Ngon_Plugin{}
	err := table.init(&plugin, host)
	assert(err == nil)
	instance, err = table.create_instance(&plugin, &f.evaluated)
	assert(err == nil)
	strings.builder_reset(&f.trace)
	return plugin, instance
}

tile_resources :: proc(
	f: ^Fake,
	instance: ^Ngon_Instance,
) -> (
	resources: Maybe(Ngon_Tile_Resources),
	err: mln_plugin.Error,
) {
	tile := tile_make(f)
	variant := mln_plugin.Projection_Variant(next(f) % 4)
	cx := mln_plugin.Tile_Cx {
		evaluated          = &f.evaluated,
		projection_variant = variant,
		frame              = &f.frame,
		tile               = &tile.tile_backend,
		resources          = &f.resources,
		paint_resources    = &f.paint_resources,
	}
	return ngon_plugin_type.instance_type.create_tile_resources(instance, &cx, nil)
}

describe :: proc(f: ^Fake, desc: mln_plugin.Layer_Desc) {
	line(
		f,
		"layer %s %d %d %d %d %d %d %d",
		desc.name,
		int(desc.input),
		int(desc.tile_order),
		int(desc.terrain_mode),
		int(desc.is_volume),
		int(desc.reports_content_elevation),
		int(desc.reads_style_images),
		int(desc.participates_in_placement),
	)
	for p in desc.properties {
		default := "?"
		#partial switch value in p.default {
		case mln_plugin.Property_Default_Float:
			default = fmt.tprintf("float %s", b32(f32(value)))
		case mln_plugin.Color:
			default = fmt.tprintf("color %s", color_text(value))
		case [2]f32:
			default = fmt.tprintf("vec2 %s", floats({value.x, value.y}))
		case mln_plugin.Property_Default_Enum:
			default = fmt.tprintf(
				"enum %s %d",
				strings.join(value.variants, ",", context.temp_allocator),
				value.default_index,
			)
		}
		line(
			f,
			"property %s %d %d %d '%s' %d %s",
			p.name,
			int(p.scope),
			int(p.data_driven),
			int(p.paint_lays_out),
			p.attribute_name,
			int(p.transitions),
			default,
		)
	}
}

line :: proc(f: ^Fake, format: string, args: ..any) {
	fmt.sbprintfln(&f.trace, format, ..args)
}

report :: proc(f: ^Fake, err: mln_plugin.Error) {
	if err != nil {
		line(f, "error %s", error_text(err))
	}
}

error_text :: proc(err: mln_plugin.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return strings.to_string(b)
}

// SplitMix64.
next :: proc(f: ^Fake) -> u64 {
	f.rng += 0x9e37_79b9_7f4a_7c15
	z := (f.rng ~ (f.rng >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	return z ~ (z >> 31)
}

chance :: proc(f: ^Fake, percent: u64) -> bool {
	return (next(f) >> 32) % 100 < percent
}

// Whether something the host may not have is absent.
absent :: proc(f: ^Fake, percent: u64) -> bool {
	return chance(f, percent) && !f.force
}

fails :: proc(f: ^Fake, call: string) -> mln_plugin.Error {
	if !absent(f, f.fail) {
		return nil
	}
	line(f, "%s fails", call)
	return mln_plugin.error_native("failed")
}

double :: proc(f: ^Fake, lo, hi: f64) -> f64 {
	return lo + (hi - lo) * (f64(next(f) >> 11) / 9_007_199_254_740_992.0)
}

float :: proc(f: ^Fake, lo, hi: f64) -> f32 {
	return f32(double(f, lo, hi))
}

pick :: proc(f: ^Fake, from: []$T) -> T {
	return from[next(f) % u64(len(from))]
}

NAN :: f32(0h7fc0_0000)
INFINITY :: f32(0h7f80_0000)
NEGATIVE_ZERO :: f32(0h8000_0000)

@(rodata)
radii := [?]f32{NAN, -5.0, NEGATIVE_ZERO, 0.0, 5.0, INFINITY}
@(rodata)
corner_counts := [?]f32{NAN, -INFINITY, -1.0, 0.0, 2.4, 2.5, 3.49, 3.5, 4.0, 5.0, 6.0, 7.5, 8.5, 359.5, 360.4, 1000.0}
@(rodata)
angles := [?]f32{NAN, 0.0, 90.0, -45.0, 720.0, 1e6}
@(rodata)
units := [?]f32{NAN, -1.0, NEGATIVE_ZERO, 0.0, 0.5, 1.0, 1.5}
@(rodata)
edges := [?]i16{-32768, -32767, -16385, -16384, -16383, -1, 0, 1, 8191, 8192, 16382, 16383, 16384, 32766, 32767}

paint_number :: proc(f: ^Fake, slot: u32) -> f32 {
	switch slot {
	case 0, 6:
		return pick(f, radii[:]) if chance(f, 25) else float(f, 0.0, 20.0)
	case 1:
		return pick(f, corner_counts[:]) if chance(f, 50) else float(f, 3.0, 12.0)
	case 2:
		return pick(f, angles[:]) if chance(f, 30) else float(f, -180.0, 360.0)
	}
	return pick(f, units[:]) if chance(f, 30) else float(f, 0.0, 1.0)
}

paint_color :: proc(f: ^Fake) -> (color: mln_plugin.Color) {
	channel :: proc(f: ^Fake) -> f32 {
		return pick(f, units[:]) if chance(f, 50) else float(f, 0.0, 1.0)
	}
	color.r = channel(f)
	color.g = channel(f)
	color.b = channel(f)
	color.a = channel(f)
	return color
}

paint_tile_id :: proc(f: ^Fake) -> (id: mln_plugin.Tile_Id) {
	id.canonical_z = u32(next(f) % 6)
	id.overscaled_z = id.canonical_z + u32(next(f) % 3)
	id.wrap = i32(next(f) % 3) - 1
	id.canonical_x = u32(next(f) % (1 << id.canonical_z))
	id.canonical_y = u32(next(f) % (1 << id.canonical_z))
	return id
}

// Points around a tile's edges and an `i16`'s.
tile_ring :: proc(f: ^Fake, len_: u64) -> [][2]i16 {
	coordinate :: proc(f: ^Fake) -> i16 {
		return pick(f, edges[:]) if chance(f, 30) else i16(i32(next(f) % 9000) - 400)
	}
	ring := make([][2]i16, int(len_), context.temp_allocator)
	for &p in ring {
		p.x = coordinate(f)
		p.y = coordinate(f)
	}
	return ring
}

// Points in a small square, where the shapes of a hit test often meet.
near_ring :: proc(f: ^Fake, len_: u64, allocator := context.temp_allocator) -> [][2]i16 {
	coordinate :: proc(f: ^Fake) -> i16 {
		return pick(f, edges[:]) if chance(f, 4) else i16(next(f) % 60)
	}
	ring := make([][2]i16, int(len_), allocator)
	for &p in ring {
		p.x = coordinate(f)
		p.y = coordinate(f)
	}
	return ring
}

// Floats are their bits in hex, and every NaN `nan`.
b32 :: proc(x: f32) -> string {
	return "nan" if x != x else fmt.tprintf("%08x", transmute(u32)x)
}

b64 :: proc(x: f64) -> string {
	return "nan" if x != x else fmt.tprintf("%016x", transmute(u64)x)
}

floats :: proc(values: []f32) -> string {
	texts := make([]string, len(values), context.temp_allocator)
	for x, i in values {
		texts[i] = b32(x)
	}
	return strings.join(texts, " ", context.temp_allocator)
}

color_text :: proc(color: mln_plugin.Color) -> string {
	return floats({color.r, color.g, color.b, color.a})
}

tile_text :: proc(id: mln_plugin.Tile_Id) -> string {
	return fmt.tprintf("%d/%d/%d/%d/%d", id.overscaled_z, id.wrap, id.canonical_z, id.canonical_x, id.canonical_y)
}

points :: proc(ring: [][2]i16) -> string {
	b := strings.builder_make(context.temp_allocator)
	for p in ring {
		fmt.sbprintf(&b, " %d,%d", p.x, p.y)
	}
	return strings.to_string(b)
}

range_text :: proc(range: mln_plugin.Draw_Range) -> string {
	return fmt.tprintf(
		"%d %d %d %d %d",
		range.first_index,
		range.index_count,
		range.base_vertex,
		range.first_instance,
		range.instance_count,
	)
}

// A uniform block's words.
words :: proc(bytes_: []u8) -> string {
	return floats(slice.reinterpret([]f32, bytes_))
}

// Handles: each has a number, and its drop is a line.
Fake_Handle :: struct($H: typeid) {
	handle: H,
	fake:   ^Fake,
	id:     u32,
}

// A handle the plugin shares (`Program`, `Texture`).
Fake_Shared :: struct($H: typeid) {
	using arc: support.Arc,
	handle:    H,
	fake:      ^Fake,
	id:        u32,
}

new_id :: proc(f: ^Fake) -> u32 {
	f.next_id += 1
	return f.next_id - 1
}

handle_create :: proc(f: ^Fake, vtable: ^$V, $H: typeid) -> (handle: ^H, id: u32) {
	fake := new(Fake_Handle(H), f.handles)
	fake^ = {
		handle = {vtable = vtable},
		fake = f,
		id = new_id(f),
	}
	return &fake.handle, fake.id
}

handle_destroy :: proc(kind: string, handle: ^$H) {
	fake := container_of(handle, Fake_Handle(H), "handle")
	line(fake.fake, "drop %s %d", kind, fake.id)
	free(fake, fake.fake.handles)
}

handle_id :: proc(handle: ^$H) -> u32 {
	return container_of(handle, Fake_Handle(H), "handle").id
}

shared_create :: proc(
	f: ^Fake,
	vtable: ^$V,
	$H: typeid,
	$destroy: proc(self: ^Fake_Shared(H)),
) -> (
	handle: ^H,
	id: u32,
) {
	fake := support.arc_create(
		Fake_Shared(H){handle = {vtable = vtable}, fake = f, id = new_id(f)},
		destroy,
		f.handles,
	)
	fake.handle.owner = &fake.arc
	return &fake.handle, fake.id
}

program_id :: proc(program: ^mln_plugin.Program) -> u32 {
	return container_of(program, Fake_Shared(mln_plugin.Program), "handle").id
}

// Whether the host has an optional handle, saying so when it doesn't.
has :: proc(f: ^Fake, kind: string, percent: u64) -> bool {
	if absent(f, percent) {
		line(f, "no %s", kind)
		return false
	}
	return true
}

@(rodata)
fake_program_vtable := mln_plugin.Program_VTable {
	texture_slot = proc(self: ^mln_plugin.Program, name: string) -> (slot: u32, err: mln_plugin.Error) {
		program := container_of(self, Fake_Shared(mln_plugin.Program), "handle")
		line(program.fake, "texture_slot %d %s", program.id, name)
		fails(program.fake, "texture_slot") or_return
		return 1, nil
	},
}

@(rodata)
fake_texture_vtable: mln_plugin.Texture_VTable

@(rodata)
fake_vertices_vtable := mln_plugin.Vertex_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Vertex_Buffer) {handle_destroy("vertices", handle)},
}

@(rodata)
fake_indexes_vtable := mln_plugin.Index_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Index_Buffer) {handle_destroy("indexes", handle)},
}

@(rodata)
fake_paint_vtable := mln_plugin.Paint_Attributes_VTable {
	destroy = proc(handle: ^mln_plugin.Paint_Attributes) {handle_destroy("paint", handle)},
}

@(rodata)
fake_mesh_vtable := mln_plugin.Mesh_VTable {
	destroy = proc(handle: ^mln_plugin.Mesh) {handle_destroy("mesh", handle)},
}

@(rodata)
fake_heights_vtable := mln_plugin.Ground_Heights_VTable {
	destroy = proc(handle: ^mln_plugin.Ground_Heights) {handle_destroy("heights", handle)},
}

@(rodata)
fake_host_vtable := mln_plugin.Host_VTable {
	create_program = fake_create_program,
}

fake_create_program :: proc(
	self: ^mln_plugin.Host,
	desc: ^mln_plugin.Program_Desc,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	variants_text :: proc(variants: mln_plugin.Variants) -> string {
		switch _ in variants {
		case mln_plugin.Variants_All:
			return "all"
		case mln_plugin.Variants_Standing:
			return "standing"
		case mln_plugin.Variants_Per_Vertex:
			return "per-vertex"
		case string:
			return "defined"
		}
		return "?"
	}
	f := container_of(self, Fake, "host_backend")
	line(f, "create_program")
	fails(f, "create_program") or_return
	handle, id := shared_create(
		f,
		&fake_program_vtable,
		mln_plugin.Program,
		proc(program: ^Fake_Shared(mln_plugin.Program)) {
			line(program.fake, "drop program %d", program.id)
		},
	)
	line(f, "program %d %s", id, desc.name)
	for b in desc.buffers {
		line(
			f,
			"buffer %s %d %d %d %s %d",
			b.name,
			int(b.kind),
			b.slot,
			int(b.stages),
			variants_text(b.variants),
			b.storage_stride,
		)
		block, has_block := b.block.?
		assert(has_block)
		line(f, "block %s %d", block.name, block.byte_size)
		for m in block.members {
			type := "?"
			switch _ in m.ty {
			case mln_plugin.Block_Member_Type_Float:
				type = "float"
			case mln_plugin.Block_Member_Type_Int:
				type = "int"
			case mln_plugin.Block_Member_Type_Uint:
				type = "uint"
			case mln_plugin.Block_Member_Type_Vec2:
				type = "vec2"
			case mln_plugin.Block_Member_Type_Vec3:
				type = "vec3"
			case mln_plugin.Block_Member_Type_Vec4:
				type = "vec4"
			case mln_plugin.Block_Member_Type_Mat4:
				type = "mat4"
			case u32:
				type = "vec4 array"
			}
			line(f, "member %s %s %d", m.name, type, m.offset)
		}
	}
	stages, has_stages := desc.paint_params.?
	line(f, "paint_params %d projection %d", int(stages) if has_stages else -1, int(desc.projection))
	for a in desc.attributes {
		line(f, "attribute %s %d %s", a.name, int(a.format), variants_text(a.variants))
	}
	line(f, "instance_attributes %d", len(desc.instance_attributes))
	for t in desc.textures {
		line(f, "texture '%s' %d %d %s", t.name, int(t.read), int(t.stages), variants_text(t.variants))
	}
	line(f, "properties %s", strings.join(desc.properties, " ", context.temp_allocator))
	msl := desc.msl.? or_else {}
	line(
		f,
		"msl %s %s %d %d %016x",
		msl.vertex_main_function,
		msl.fragment_main_function,
		int(msl.fast_math),
		len(msl.source),
		fnv_hash(transmute([]u8)msl.source),
	)
	// The package has no other dialect.
	assert(desc.wgsl == nil && desc.hlsl == nil && desc.spirv == nil && desc.glsl_es == nil)
	return handle, nil
}

@(rodata)
fake_evaluated_vtable := mln_plugin.Evaluated_Layer_VTable {
	id = proc(self: ^mln_plugin.Evaluated_Layer) -> string {
		line(container_of(self, Fake, "evaluated"), "id")
		return "layer-7"
	},
	paint_is_constant = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> bool {
		f := container_of(self, Fake, "evaluated")
		constant := chance(f, 60)
		line(f, "paint_is_constant %d %d", slot, int(constant))
		return constant
	},
	paint_f32 = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: f32, err: mln_plugin.Error) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_f32 %d", slot)
		fails(f, "paint_f32") or_return
		value = paint_number(f, slot)
		line(f, "= %s", b32(value))
		return value, nil
	},
	paint_f32_constant_or = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
		fallback: f32,
	) -> (
		value: f32,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_f32_constant_or %d %s", slot, b32(fallback))
		fails(f, "paint_f32_constant_or") or_return
		value = fallback if chance(f, 15) else pick(f, units[:])
		line(f, "= %s", b32(value))
		return value, nil
	},
	paint_color = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: mln_plugin.Color,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_color %d", slot)
		fails(f, "paint_color") or_return
		value = paint_color(f)
		line(f, "= %s", color_text(value))
		return value, nil
	},
	paint_color_constant_or = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
		fallback: mln_plugin.Color,
	) -> (
		value: mln_plugin.Color,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_color_constant_or %d %s", slot, color_text(fallback))
		fails(f, "paint_color_constant_or") or_return
		value = fallback if chance(f, 15) else paint_color(f)
		line(f, "= %s", color_text(value))
		return value, nil
	},
	paint_vec2 = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: [2]f32, err: mln_plugin.Error) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_vec2 %d", slot)
		fails(f, "paint_vec2") or_return
		value.x = float(f, -20.0, 20.0)
		value.y = float(f, -20.0, 20.0)
		line(f, "= %s", floats({value.x, value.y}))
		return value, nil
	},
	paint_enum = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: u32, err: mln_plugin.Error) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_enum %d", slot)
		fails(f, "paint_enum") or_return
		value = u32(next(f) % 3)
		line(f, "= %d", value)
		return value, nil
	},
}

@(rodata)
fake_evaluate_vtable := mln_plugin.Evaluate_Cx_VTable {
	evaluated = proc(self: ^mln_plugin.Evaluate_Cx) -> ^mln_plugin.Evaluated_Layer {
		return &container_of(self, Fake, "evaluate").evaluated
	},
}

@(rodata)
fake_view_vtable := mln_plugin.View_VTable {
	info = proc(self: ^mln_plugin.View) -> (info: mln_plugin.View_Info) {
		f := container_of(self, Fake, "view")
		info.zoom = double(f, 0.0, 20.0)
		info.height = u32(next(f) % 100)
		line(f, "view info %s %d", b64(info.zoom), info.height)
		return info
	},
	globe_extrude_scale = proc(self: ^mln_plugin.View, tile_id: mln_plugin.Tile_Id) -> f32 {
		f := container_of(self, Fake, "view")
		scale := float(f, 0.0, 2.0)
		line(f, "globe_extrude_scale %s = %s", tile_text(tile_id), b32(scale))
		return scale
	},
	tile_unit_translation = proc(
		self: ^mln_plugin.View,
		tile_id: mln_plugin.Tile_Id,
		translate: [2]f32,
		anchor: mln_plugin.Alignment,
	) -> (
		translation: [2]f32,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "view")
		line(f, "tile_unit_translation %s %s %d", tile_text(tile_id), floats({translate.x, translate.y}), int(anchor))
		fails(f, "tile_unit_translation") or_return
		translation.x = float(f, -9.0, 9.0)
		translation.y = float(f, -9.0, 9.0)
		line(f, "= %s", floats({translation.x, translation.y}))
		return translation, nil
	},
}

@(rodata)
fake_frame_vtable := mln_plugin.Frame_VTable {
	info = proc(self: ^mln_plugin.Frame) -> (info: mln_plugin.Frame_Info) {
		f := container_of(self, Fake, "frame")
		info.pixels_to_gl_units.x = float(f, 0.0, 1.0)
		info.pixels_to_gl_units.y = float(f, -1.0, 0.0)
		line(f, "frame info %s", floats(info.pixels_to_gl_units[:]))
		return info
	},
	view = proc(self: ^mln_plugin.Frame) -> ^mln_plugin.View {
		f := container_of(self, Fake, "frame")
		line(f, "frame view")
		return &f.view
	},
	tile_projection = proc(
		self: ^mln_plugin.Frame,
		tile_id: mln_plugin.Tile_Id,
		transform: mln_plugin.Tile_Transform,
	) -> (
		projection: mln_plugin.Projection_Ubo,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "frame")
		transform := transform
		line(
			f,
			"tile_projection %s %s %d %d %d %s",
			tile_text(tile_id),
			floats(transform.translate[:]),
			int(transform.translate_anchor),
			int(transform.matrix_),
			int(transform.volume_depth),
			b32(transform.depth_setback),
		)
		fails(f, "tile_projection") or_return
		for &x in projection.matrix_ {
			x = float(f, -1.0, 1.0)
		}
		for &x in projection.fallback_matrix {
			x = float(f, -1.0, 1.0)
		}
		projection.projection_transition = float(f, 0.0, 1.0)
		return projection, nil
	},
	ground_depth_texture = proc(self: ^mln_plugin.Frame) -> ^mln_plugin.Texture {
		f := container_of(self, Fake, "frame")
		line(f, "ground_depth_texture")
		if !has(f, "texture", 40) {
			return nil
		}
		handle, id := shared_create(
			f,
			&fake_texture_vtable,
			mln_plugin.Texture,
			proc(texture: ^Fake_Shared(mln_plugin.Texture)) {
				line(texture.fake, "drop texture %d", texture.id)
			},
		)
		line(f, "texture %d", id)
		return handle
	},
}

geometry_make :: proc(f: ^Fake) -> Fake_Geometry {
	metadata := make([]u8, int(next(f) % 23), context.temp_allocator)
	for &byte_ in metadata {
		byte_ = u8(next(f))
	}
	return {geometry_backend = {&fake_geometry_vtable}, fake = f, metadata = metadata}
}

@(rodata)
fake_geometry_vtable := mln_plugin.Tile_Geometry_VTable {
	vertex_count = proc(self: ^mln_plugin.Tile_Geometry, stream: mln_plugin.Vertex_Stream_Id) -> int {
		f := container_of(self, Fake_Geometry, "geometry_backend").fake
		count := 0 if absent(f, 15) else int(next(f) % 1000) + 1
		line(f, "vertex_count %d = %d", u32(stream), count)
		return count
	},
	index_count = proc(self: ^mln_plugin.Tile_Geometry, stream: mln_plugin.Index_Stream_Id) -> int {
		f := container_of(self, Fake_Geometry, "geometry_backend").fake
		count := 0 if absent(f, 15) else int(next(f) % 1000) + 1
		line(f, "index_count %d = %d", u32(stream), count)
		return count
	},
	draw_ranges = proc(self: ^mln_plugin.Tile_Geometry) -> []mln_plugin.Draw_Range {
		f := container_of(self, Fake_Geometry, "geometry_backend").fake
		line(f, "draw_ranges")
		ranges := make([]mln_plugin.Draw_Range, int(next(f) % 4), context.temp_allocator)
		for &range in ranges {
			range.first_index = u32(next(f))
			range.index_count = u32(next(f))
			range.base_vertex = i32(next(f))
			range.instance_count = 1
		}
		return ranges
	},
	metadata = proc(self: ^mln_plugin.Tile_Geometry) -> []u8 {
		geometry := container_of(self, Fake_Geometry, "geometry_backend")
		line(geometry.fake, "metadata %d", len(geometry.metadata))
		return geometry.metadata
	},
	binder_interpolation_factor = proc(
		self: ^mln_plugin.Tile_Geometry,
		layer_id: string,
		paint_slot: u32,
		zoom: f32,
	) -> f32 {
		f := container_of(self, Fake_Geometry, "geometry_backend").fake
		factor := float(f, 0.0, 1.0)
		line(f, "binder_interpolation_factor %s %d %s = %s", layer_id, paint_slot, b32(zoom), b32(factor))
		return factor
	},
	binder_statistics_max_f32 = proc(
		self: ^mln_plugin.Tile_Geometry,
		layer_id: string,
		paint_slot: u32,
	) -> (
		value: f32,
		ok: bool,
	) {
		f := container_of(self, Fake_Geometry, "geometry_backend").fake
		line(f, "binder_statistics_max_f32 %s %d", layer_id, paint_slot)
		if absent(f, 40) {
			return {}, false
		}
		x := paint_number(f, paint_slot)
		line(f, "= %s", b32(x))
		return x, true
	},
}

tile_make :: proc(f: ^Fake) -> (tile: Fake_Tile) {
	tile.tile_backend = {&fake_tile_vtable}
	tile.fake = f
	tile.id = paint_tile_id(f)
	tile.draw_id = paint_tile_id(f)
	if !absent(f, 10) {
		tile.geometry = geometry_make(f)
	}
	return tile
}

@(rodata)
fake_tile_vtable := mln_plugin.Tile_VTable {
	id = proc(self: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
		tile := container_of(self, Fake_Tile, "tile_backend")
		line(tile.fake, "tile id %s", tile_text(tile.id))
		return tile.id
	},
	shadow_only = proc(_: ^mln_plugin.Tile) -> bool {return false},
	draw_id = proc(self: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
		tile := container_of(self, Fake_Tile, "tile_backend")
		line(tile.fake, "tile draw_id %s", tile_text(tile.draw_id))
		return tile.draw_id
	},
	has_data_for_pass = proc(self: ^mln_plugin.Tile, pass: mln_plugin.Render_Pass) -> bool {
		f := container_of(self, Fake_Tile, "tile_backend").fake
		has_data := !absent(f, 10)
		line(f, "has_data_for_pass %d %d", int(pass), int(has_data))
		return has_data
	},
	geometry = proc(self: ^mln_plugin.Tile) -> ^mln_plugin.Tile_Geometry {
		tile := container_of(self, Fake_Tile, "tile_backend")
		line(tile.fake, "tile geometry")
		geometry, ok := &tile.geometry.?
		if !ok {
			return nil
		}
		return &geometry.geometry_backend
	},
	geometry_vertices = proc(
		self: ^mln_plugin.Tile,
		stream: mln_plugin.Vertex_Stream_Id,
	) -> ^mln_plugin.Vertex_Buffer {
		f := container_of(self, Fake_Tile, "tile_backend").fake
		line(f, "geometry_vertices %d", u32(stream))
		if !has(f, "vertices", 10) {
			return nil
		}
		handle, id := handle_create(f, &fake_vertices_vtable, mln_plugin.Vertex_Buffer)
		line(f, "vertices %d", id)
		return handle
	},
	geometry_indexes = proc(self: ^mln_plugin.Tile, stream: mln_plugin.Index_Stream_Id) -> ^mln_plugin.Index_Buffer {
		f := container_of(self, Fake_Tile, "tile_backend").fake
		line(f, "geometry_indexes %d", u32(stream))
		if !has(f, "indexes", 10) {
			return nil
		}
		handle, id := handle_create(f, &fake_indexes_vtable, mln_plugin.Index_Buffer)
		line(f, "indexes %d", id)
		return handle
	},
	paint_attributes = proc(
		self: ^mln_plugin.Tile,
		res: ^mln_plugin.Resources,
		evaluated: ^mln_plugin.Evaluated_Layer,
	) -> ^mln_plugin.Paint_Attributes {
		f := container_of(self, Fake_Tile, "tile_backend").fake
		line(f, "paint_attributes %s", mln_plugin.evaluated_layer_id(evaluated))
		if !has(f, "paint", 30) {
			return nil
		}
		handle, id := handle_create(f, &fake_paint_vtable, mln_plugin.Paint_Attributes)
		line(f, "paint %d", id)
		return handle
	},
}

@(rodata)
fake_paint_resources_vtable: mln_plugin.Paint_Resources_Backend_VTable

@(rodata)
fake_resources_vtable := mln_plugin.Resources_VTable {
	create_ground_heights = proc(
		self: ^mln_plugin.Resources,
	) -> (
		heights: ^mln_plugin.Ground_Heights,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(f, "create_ground_heights")
		fails(f, "create_ground_heights") or_return
		handle, id := handle_create(f, &fake_heights_vtable, mln_plugin.Ground_Heights)
		line(f, "heights %d", id)
		return handle, nil
	},
	create_mesh = fake_create_mesh,
	mesh_set_texture = proc(
		self: ^mln_plugin.Resources,
		mesh: ^mln_plugin.Mesh,
		slot: mln_plugin.Texture_Slot,
		texture: ^mln_plugin.Texture,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		id := "none"
		if texture != nil {
			handle := texture
			id = fmt.tprint(container_of(handle, Fake_Shared(mln_plugin.Texture), "handle").id)
		}
		line(f, "mesh_set_texture %d %d %s", handle_id(mesh), u32(slot), id)
		return fails(f, "mesh_set_texture")
	},
	mesh_set_paint = proc(
		self: ^mln_plugin.Resources,
		mesh: ^mln_plugin.Mesh,
		paint: ^mln_plugin.Paint_Attributes,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		line(f, "mesh_set_paint %d %d", handle_id(mesh), handle_id(paint))
		return fails(f, "mesh_set_paint")
	},
	apply_ground_heights = proc(
		self: ^mln_plugin.Resources,
		heights: ^mln_plugin.Ground_Heights,
		mesh: ^mln_plugin.Mesh,
		frame: ^mln_plugin.Frame,
		tile_id: mln_plugin.Tile_Id,
		attribute_name: string,
		centers: [][2]i16,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		line(
			f,
			"apply_ground_heights %d %d %s %s%s",
			handle_id(heights),
			handle_id(mesh),
			tile_text(tile_id),
			attribute_name,
			points(centers),
		)
		return fails(f, "apply_ground_heights")
	},
}

fake_create_mesh :: proc(
	self: ^mln_plugin.Resources,
	desc: ^mln_plugin.Mesh_Desc,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	f := container_of(self, Fake, "resources")
	line(
		f,
		"create_mesh program %d variant %d defines %d paint %s color %d cull %d %d %d",
		program_id(desc.program),
		int(desc.projection_variant),
		len(desc.extra_defines),
		fmt.tprint(handle_id(desc.paint_attributes)) if desc.paint_attributes != nil else "none",
		int(desc.color_mode != .Alpha_Blended),
		int(desc.cull_face_mode.enabled),
		int(desc.cull_face_mode.side),
		int(desc.cull_face_mode.winding),
	)
	for b in desc.vertex_bindings {
		line(f, "binding %d %d %d", handle_id(b.buffer), b.stride, b.first_vertex)
		for a in b.attributes {
			line(f, "attribute %s %d %d", a.name, int(a.format), a.offset)
		}
	}
	for range in desc.ranges {
		line(f, "range %s", range_text(range))
	}
	_, triangles := desc.draw_mode.(mln_plugin.Draw_Mode_Triangles)
	line(
		f,
		"triangles %d vertices %d instances %d indexes %d textures %d",
		int(triangles),
		desc.vertex_count,
		len(desc.instance_bindings),
		handle_id(desc.indexes),
		len(desc.textures),
	)
	fails(f, "create_mesh") or_return
	handle, id := handle_create(f, &fake_mesh_vtable, mln_plugin.Mesh)
	line(f, "mesh %d", id)
	return handle, nil
}

@(rodata)
fake_read_vtable := mln_plugin.Prepare_Cx_Read_Backend_VTable {
	tile_count = proc(self: ^mln_plugin.Prepare_Cx_Read_Backend) -> int {
		f := container_of(self, Fake, "read")
		line(f, "tile_count %d", len(f.tiles))
		return len(f.tiles)
	},
	tile = proc(self: ^mln_plugin.Prepare_Cx_Read_Backend, index: int) -> ^mln_plugin.Tile {
		f := container_of(self, Fake, "read")
		line(f, "tile %d", index)
		tile, ok := &f.tiles[index].?
		if !ok {
			return nil
		}
		return &tile.tile_backend
	},
}

@(rodata)
fake_write_vtable := mln_plugin.Prepare_Cx_Backend_VTable {
	tile_resources_and_allocator = proc(
		self: ^mln_plugin.Prepare_Cx_Backend,
		tile_id: mln_plugin.Tile_Id,
	) -> (
		tile_resources: any,
		resources: ^mln_plugin.Resources,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "write")
		line(f, "tile_resources_and_allocator %s", tile_text(tile_id))
		fails(f, "tile_resources_and_allocator") or_return
		resources = &f.resources
		// Now and then none, or another layer's.
		switch next(f) % 12 {
		case 0:
		case 1:
			tile_resources = any{&f.other, typeid_of(u32)}
		case:
			tile_resources = any{&f.kept.?, typeid_of(Ngon_Tile_Resources)}
		}
		return tile_resources, resources, nil
	},
	take_tile_changes = proc(
		self: ^mln_plugin.Prepare_Cx_Backend,
		tile_id: mln_plugin.Tile_Id,
	) -> mln_plugin.Tile_Changes {
		f := container_of(self, Fake, "write")
		changes := u32(next(f) % 16)
		line(f, "take_tile_changes %s %d", tile_text(tile_id), changes)
		return transmute(mln_plugin.Tile_Changes)changes
	},
}

@(rodata)
fake_draws_vtable := mln_plugin.Draws_VTable {
	main = proc(self: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
		f := container_of(self, Fake, "draws")
		line(f, "main")
		return &f.group
	},
}

@(rodata)
fake_group_vtable := mln_plugin.Draw_Group_VTable {
	push_at = proc(
		self: ^mln_plugin.Draw_Group,
		mesh: ^mln_plugin.Mesh,
		tile_id: mln_plugin.Tile_Id,
		projection: ^mln_plugin.Projection_Ubo,
		options: mln_plugin.Draw_Options,
		blocks: [][]u8,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "group")
		depth := "other"
		if layer, ok := options.depth.(mln_plugin.Depth_Mode_Layer); ok {
			depth = fmt.tprintf("layer %d %d", int(layer.sub_layer), int(layer.write))
		}
		line(
			f,
			"push_at %d %s %s %s order %d opaque %d depth %s clip %d",
			handle_id(mesh),
			tile_text(tile_id),
			floats(projection.matrix_[:]),
			b32(projection.projection_transition),
			options.order,
			int(options.opaque),
			depth,
			int(options.clip),
		)
		for block in blocks {
			line(f, "block %s", words(block))
		}
		return fails(f, "push_at")
	},
	set_block = proc(
		self: ^mln_plugin.Draw_Group,
		program: ^mln_plugin.Program,
		buffer_name: string,
		bytes_: []u8,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "group")
		line(f, "set_block %d %s %s", program_id(program), buffer_name, words(bytes_))
		return fails(f, "set_block")
	},
}

@(rodata)
fake_build_vtable := mln_plugin.Tile_Build_Cx_VTable {
	mode = proc(self: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Map_Mode {
		f := container_of(self, Fake, "build")
		mode := mln_plugin.Map_Mode(next(f) % 3)
		line(f, "mode %d", int(mode))
		return mode
	},
	feature_count = proc(self: ^mln_plugin.Tile_Build_Cx) -> int {
		f := container_of(self, Fake, "build")
		count := 3 if f.big else int(next(f) % 5)
		line(f, "feature_count %d", count)
		return count
	},
	load_feature = proc(
		self: ^mln_plugin.Tile_Build_Cx,
		selected_index: int,
		allocator: runtime.Allocator,
	) -> (
		info: mln_plugin.Loaded_Feature_Info,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "build")
		line(f, "load_feature %d", selected_index)
		fails(f, "load_feature") or_return
		ring_count := int(next(f) % 4)
		line(f, "rings %d", ring_count)
		return {
				feature_index = selected_index,
				feature_type = .Point,
				ring_count = ring_count,
				id = mln_plugin.Feature_Id(strings.clone("a feature", allocator)),
			},
			nil
	},
	feature_ring = proc(self: ^mln_plugin.Tile_Build_Cx, ring_index: int) -> [][2]i16 {
		f := container_of(self, Fake, "build")
		line(f, "feature_ring %d", ring_index)
		if absent(f, 15) {
			return nil
		}
		ring := tile_ring(f, 5000 + next(f) % 9000 if f.big else next(f) % 5)
		line(f, "points %d", len(ring))
		return ring
	},
	populate_binders = proc(self: ^mln_plugin.Tile_Build_Cx, vertex_count: int) -> mln_plugin.Error {
		f := container_of(self, Fake, "build")
		line(f, "populate_binders %d", vertex_count)
		return fails(f, "populate_binders")
	},
	index_current_feature = proc(self: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Error {
		f := container_of(self, Fake, "build")
		line(f, "index_current_feature")
		return fails(f, "index_current_feature")
	},
}

@(rodata)
fake_builder_vtable := mln_plugin.Tile_Geometry_Builder_VTable {
	add_vertices = proc(
		self: ^mln_plugin.Tile_Geometry_Builder,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		stream: mln_plugin.Vertex_Stream_Id,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "builder")
		line(f, "add_vertices %d %d %d %016x", vertex_count, stride, len(bytes_), fnv_hash(bytes_))
		return stream, fails(f, "add_vertices")
	},
	add_indexes = proc(
		self: ^mln_plugin.Tile_Geometry_Builder,
		indexes: []u16,
	) -> (
		stream: mln_plugin.Index_Stream_Id,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "builder")
		line(f, "add_indexes %d %016x", len(indexes), fnv_hash(slice.to_bytes(indexes)))
		return stream, fails(f, "add_indexes")
	},
	add_draw_range = proc(self: ^mln_plugin.Tile_Geometry_Builder, range: mln_plugin.Draw_Range) -> mln_plugin.Error {
		f := container_of(self, Fake, "builder")
		line(f, "add_draw_range %s", range_text(range))
		return fails(f, "add_draw_range")
	},
	set_metadata = proc(self: ^mln_plugin.Tile_Geometry_Builder, bytes_: []u8) -> mln_plugin.Error {
		f := container_of(self, Fake, "builder")
		line(f, "set_metadata %d %016x", len(bytes_), fnv_hash(bytes_))
		return fails(f, "set_metadata")
	},
}

// A geometry a hit test asks for. Returns memory from `allocator`.
hit_geometry :: proc(f: ^Fake, allocator: runtime.Allocator) -> [][2]i16 {
	geometry := near_ring(f, next(f) % 6)
	line(f, "=%s", points(geometry))
	return slice.clone(geometry, allocator)
}

@(rodata)
fake_hit_vtable := mln_plugin.Hit_Cx_VTable {
	info = proc(self: ^mln_plugin.Hit_Cx) -> (info: mln_plugin.Hit_Info) {
		f := container_of(self, Fake, "hit")
		info.tile_id = paint_tile_id(f)
		info.pixels_to_tile_units = 1.0 if chance(f, 50) else float(f, 0.1, 4.0)
		info.has_ground = chance(f, 50)
		info.feature_ring_count = int(next(f) % 4)
		info.query_geometry = f.query
		info.screen_geometry = f.screen
		line(
			f,
			"hit info %s %s %d %d",
			tile_text(info.tile_id),
			b32(info.pixels_to_tile_units),
			int(info.has_ground),
			info.feature_ring_count,
		)
		return info
	},
	evaluated = proc(self: ^mln_plugin.Hit_Cx) -> ^mln_plugin.Evaluated_Layer {
		return &container_of(self, Fake, "hit").evaluated
	},
	view = proc(self: ^mln_plugin.Hit_Cx) -> ^mln_plugin.View {
		return &container_of(self, Fake, "hit").view
	},
	feature_ring = proc(self: ^mln_plugin.Hit_Cx, index: int) -> [][2]i16 {
		f := container_of(self, Fake, "hit")
		line(f, "feature_ring %d", index)
		if absent(f, 15) {
			return nil
		}
		ring := near_ring(f, next(f) % 4)
		line(f, "=%s", points(ring))
		return ring
	},
	eval_paint_f32 = proc(self: ^mln_plugin.Hit_Cx, slot: u32) -> (value: f32, err: mln_plugin.Error) {
		f := container_of(self, Fake, "hit")
		line(f, "eval_paint_f32 %d", slot)
		fails(f, "eval_paint_f32") or_return
		value = paint_number(f, slot)
		line(f, "= %s", b32(value))
		return value, nil
	},
	ground_height = proc(self: ^mln_plugin.Hit_Cx, point: [2]i16) -> f64 {
		f := container_of(self, Fake, "hit")
		height := double(f, -10.0, 100.0)
		line(f, "ground_height %d,%d = %s", point.x, point.y, b64(height))
		return height
	},
	translated_query_geometry = proc(
		self: ^mln_plugin.Hit_Cx,
		translate: [2]f32,
		anchor: mln_plugin.Alignment,
		allocator: runtime.Allocator,
	) -> (
		geometry: [][2]i16,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "hit")
		line(f, "translated_query_geometry %s %d", floats({translate.x, translate.y}), int(anchor))
		fails(f, "translated_query_geometry") or_return
		return hit_geometry(f, allocator), nil
	},
	plane_geometry = proc(
		self: ^mln_plugin.Hit_Cx,
		elevation_m: f64,
		translate: [2]f32,
		anchor: mln_plugin.Alignment,
		allocator: runtime.Allocator,
	) -> (
		geometry: [][2]i16,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "hit")
		line(f, "plane_geometry %s %s %d", b64(elevation_m), floats({translate.x, translate.y}), int(anchor))
		fails(f, "plane_geometry") or_return
		return hit_geometry(f, allocator), nil
	},
	viewport_point = proc(self: ^mln_plugin.Hit_Cx, x, y, elevation_m: f64) -> (point: [2]f32, ok: bool) {
		f := container_of(self, Fake, "hit")
		line(f, "viewport_point %s %s %s", b64(x), b64(y), b64(elevation_m))
		if absent(f, 10) {
			line(f, "none")
			return {}, false
		}
		point.x = float(f, 0.0, 60.0)
		point.y = float(f, 0.0, 60.0)
		line(f, "= %s", floats({point.x, point.y}))
		return point, true
	},
	map_aligned_scale_at = proc(self: ^mln_plugin.Hit_Cx, x, y: f64) -> f64 {
		f := container_of(self, Fake, "hit")
		scale := double(f, 0.2, 2.0)
		line(f, "map_aligned_scale_at %s %s = %s", b64(x), b64(y), b64(scale))
		return scale
	},
	pitch_scaled_size = proc(
		self: ^mln_plugin.Hit_Cx,
		size: f32,
		point: [2]i16,
		elevation_m: f64,
		pitch_scale: mln_plugin.Alignment,
		pitch_alignment: mln_plugin.Alignment,
	) -> f32 {
		f := container_of(self, Fake, "hit")
		scaled := size if chance(f, 60) else float(f, 0.0, 40.0)
		line(
			f,
			"pitch_scaled_size %s %d,%d %s %d %d = %s",
			b32(size),
			point.x,
			point.y,
			b64(elevation_m),
			int(pitch_scale),
			int(pitch_alignment),
			b32(scaled),
		)
		return scaled
	},
	shows = proc(self: ^mln_plugin.Hit_Cx, x, y, elevation_m: f64) -> bool {
		f := container_of(self, Fake, "hit")
		shows := chance(f, 40)
		line(f, "shows %s %s %s = %d", b64(x), b64(y), b64(elevation_m), int(shows))
		return shows
	},
}
