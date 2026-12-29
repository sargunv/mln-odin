#+test
#+private file
package mln_plugins_particles

// Golden tests of layer.odin, lib.odin, program.odin and sprite.odin, which
// compare the whole layer with the oracle's (testdata/layer/README.md).

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

@(test)
port__layer__the_plugin_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "plugin")
}

@(test)
port__layer__evaluate_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "evaluate")
}

@(test)
port__layer__prepare_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "prepare")
}

@(test)
port__layer__prepare_finds_the_sprites_rust_finds :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "sprites")
}

@(test)
port__layer__the_clock_origin_lives_as_long_as_a_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	f := fake_create(1)
	plugin, instances := made(f)
	origin := instances[0].clock_origin_ns
	testing.expect(t, origin == instances[1].clock_origin_ns)
	testing.expect_value(t, support.arc_strong_count(origin), 3)
	particle_overlay_plugin_destroy(&plugin)
	testing.expect_value(t, support.arc_strong_count(origin), 2)
	particle_overlay_instance_destroy(&instances[0])
	testing.expect_value(t, support.arc_strong_count(origin), 1)
	particle_overlay_instance_destroy(&instances[1])
}

// The recording host: every call a callback makes on it is a line of the trace.
// What it answers is the frame's (`Values`), or drawn from the scene's random
// numbers, in call order. The oracle's host does the same, call for call.
Fake :: struct {
	host_backend: mln_plugin.Host,
	evaluated:    mln_plugin.Evaluated_Layer,
	evaluate:     mln_plugin.Evaluate_Cx,
	view:         mln_plugin.View,
	frame:        mln_plugin.Frame,
	read:         mln_plugin.Prepare_Cx_Read_Backend,
	write:        mln_plugin.Prepare_Cx_Backend,
	resources:    mln_plugin.Resources,
	draws:        mln_plugin.Draws,
	group:        mln_plugin.Draw_Group,
	trace:        strings.Builder, // In temp memory.
	rng:          u64,
	fail:         u64, // How many of 100 calls fail.
	force:        bool, // No call fails and nothing is absent.
	next_id:      u32,
	values:       Values,
	handles:      runtime.Allocator, // The host's handles.
}

// A style image.
Image :: struct {
	present: bool,
	loaded:  bool,
	width:   u32,
	height:  u32,
	sdf:     bool,
}

// A frame's values.
Values :: struct {
	floats:                    [16]f32,
	color:                     mln_plugin.Color,
	blend:                     u32,
	image:                     int,
	version:                   u64,
	images:                    [3]Image,
	width:                     u32,
	height:                    u32,
	pixel_ratio:               f32,
	has_ground:                bool,
	time:                      i64,
	has_time:                  bool,
	zoom:                      f64,
	camera_to_center_distance: f64,
	variant:                   mln_plugin.Projection_Variant,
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
	path := testkit.package_file("testdata/layer/scenes.txt")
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
				"%s %d %d: %d %016x, Rust %s (testdata/layer/README.md says how to see Rust's lines)",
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

// A host at the start of the scene `seed`, which also decides how often its
// calls fail. In temp memory.
fake_create :: proc(seed: u64) -> ^Fake {
	f := new(Fake, context.temp_allocator)
	f^ = {
		host_backend = {&fake_host_vtable},
		evaluated    = {&fake_evaluated_vtable},
		evaluate     = {&fake_evaluate_vtable},
		view         = {&fake_view_vtable},
		frame        = {&fake_frame_vtable},
		read         = {&fake_read_vtable},
		write        = {&fake_write_vtable},
		resources    = {&fake_resources_vtable},
		draws        = {&fake_draws_vtable},
		group        = {&fake_group_vtable},
		trace        = strings.builder_make(context.temp_allocator),
		rng          = seed,
		handles      = context.allocator,
	}
	fail := [4]u64{0, 0, 3, 20}
	f.fail = fail[next(f) % 4]
	return f
}

// The trace of a scene, in temp memory.
scene :: proc(kind: string, seed: u64) -> string {
	f := fake_create(seed)
	table := &particle_overlay_plugin_type
	evaluated := &f.evaluated
	host := &f.host_backend

	switch kind {
	case "plugin":
		plugin := Particle_Overlay_Plugin{}
		desc := table.desc(&plugin)
		line(
			f,
			"layer %s %d %d %d %d %d %d %d %d",
			desc.name,
			int(desc.input),
			int(desc.tile_order),
			int(desc.terrain_mode),
			int(desc.is_volume),
			len(desc.properties),
			int(desc.reports_content_elevation),
			int(desc.reads_style_images),
			int(desc.participates_in_placement),
		)
		last, err := table.create_instance(&plugin, evaluated)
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
		// A second drop does nothing.
		table.destroy(&plugin)
		table.destroy(&plugin)
		line(f, "drop instance")
		table.instance_type.destroy(&last)
		table.instance_type.destroy(&last)
	case "evaluate":
		plugin, instances := made(f)
		for frame in 0 ..< 4 {
			step(f, frame == 0)
			e := table.instance_type.evaluate(&instances[0], &f.evaluate)
			assert(e == mln_plugin.Evaluation{passes = e.passes, needs_repaint = e.needs_repaint, blend = e.blend})
			line(
				f,
				"evaluation %d %d %d %d",
				transmute(u32)e.passes,
				int(e.needs_repaint),
				// Whether the blend reads what is drawn below, and whether it isn't `.Normal`.
				int(e.blend != .Normal && e.blend != .Screen && e.blend != .Plus_Lighter),
				int(e.blend != .Normal),
			)
		}
		drop_instances(f, &instances)
		particle_overlay_plugin_destroy(&plugin)
	case "prepare":
		plugin, instances := made(f)
		particle_overlay_plugin_destroy(&plugin)
		frames := 1 + int(next(f) % 12)
		for frame in 0 ..< frames {
			step(f, frame == 0)
			at := int(chance(f, 30))
			line(f, "prepare %d", at)
			prepare(f, &instances[at])
		}
		drop_instances(f, &instances)
	case "sprites":
		plugin, instances := made(f)
		for frame in 0 ..< 24 {
			step_sprites(f, frame == 0)
			line(f, "prepare %d", frame)
			prepare(f, &instances[0])
		}
		drop_instances(f, &instances)
		particle_overlay_plugin_destroy(&plugin)
	}
	return strings.to_string(f.trace)
}

prepare :: proc(f: ^Fake, instance: ^Particle_Overlay_Instance) {
	cx := mln_plugin.Prepare_Cx(struct {}) {
		evaluated          = &f.evaluated,
		frame              = &f.frame,
		projection_variant = f.values.variant,
		ro                 = &f.read,
		rw                 = &f.write,
	}
	draws := &f.draws
	particle_overlay_plugin_type.instance_type.prepare(instance, &cx, draws)
}

// A plugin and two of its instances, whose making isn't recorded.
made :: proc(f: ^Fake) -> (plugin: Particle_Overlay_Plugin, instances: [2]Particle_Overlay_Instance) {
	f.force = true
	table := &particle_overlay_plugin_type
	host := &f.host_backend
	plugin = Particle_Overlay_Plugin{}
	err := table.init(&plugin, host)
	assert(err == nil)
	for &instance in instances {
		instance, err = table.create_instance(&plugin, &f.evaluated)
		assert(err == nil)
	}
	strings.builder_reset(&f.trace)
	f.force = false
	return plugin, instances
}

drop_instances :: proc(f: ^Fake, instances: ^[2]Particle_Overlay_Instance) {
	for &instance, at in instances {
		line(f, "drop instance %d", at)
		particle_overlay_instance_destroy(&instance)
		particle_overlay_instance_destroy(&instance)
	}
}

line :: proc(f: ^Fake, format: string, args: ..any) {
	fmt.sbprintfln(&f.trace, format, ..args)
}

report :: proc(f: ^Fake, err: mln_plugin.Error) {
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&b, err)
		line(f, "error %s", strings.to_string(b))
	}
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
odd := [?]f32{NAN, -1.0, NEGATIVE_ZERO, 0.0, INFINITY, 1e9}
// Each slot's upper bound.
@(rodata)
top := [16]f64{0.0, 0.0, 1.2, 0.0, 40.0, 1.0, 0.0, 360.0, 90.0, 180.0, 200.0, 2.0, 50.0, 90.0, 9.0, 0.0}
@(rodata)
densities := [?]f32{0.01, 0.5, 2.0, 2.0, 4.0, 20.0, 500.0}
@(rodata)
times := [?]f32{-1.0, -1.0, -1.0, -1.0, -1.0, -1.0, 0.0, 3.5}
@(rodata)
ratios := [?]f32{1.0, 1.5, 2.0, 2.0, 0.0, NAN}
@(rodata)
odd_times := [?]i64{min(i64), max(i64), 0}
@(rodata)
names := [?]string{"", "", "rain", "snow", "gone"}

number :: proc(f: ^Fake, slot: int) -> f32 {
	if chance(f, 6) {
		return pick(f, odd[:])
	}
	switch slot {
	case 0:
		return pick(f, densities[:])
	case 15:
		return pick(f, times[:])
	}
	return float(f, 0.0, top[slot])
}

// The next frame's values: some of the last one's change.
step :: proc(f: ^Fake, first: bool) {
	v := &f.values
	if first || chance(f, 30) {
		for &value, slot in v.floats {
			if first || chance(f, 20) {
				value = number(f, slot)
			}
		}
		if first || chance(f, 30) {
			for x in ([4]^f32{&v.color.r, &v.color.g, &v.color.b, &v.color.a}) {
				x^ = pick(f, odd[:]) if chance(f, 5) else float(f, 0.0, 1.0)
			}
		}
		if first || chance(f, 30) {
			v.blend = 0 if chance(f, 40) else u32(next(f) % 19)
		}
		if first || chance(f, 50) {
			v.image = int(next(f) % len(names))
		}
	}
	if first || chance(f, 25) {
		v.version += 1
		for &image in v.images {
			image.present = chance(f, 80)
			image.loaded = chance(f, 80)
			image.width = u32(next(f) % 40)
			image.height = u32(next(f) % 40)
			image.sdf = chance(f, 50)
		}
	}
	if first || chance(f, 15) {
		v.width = u32(next(f) % 3000)
		v.height = u32(next(f) % 3000)
		v.pixel_ratio = pick(f, ratios[:])
		v.camera_to_center_distance = double(f, 0.0, 2000.0)
	}
	if first || chance(f, 50) {
		v.zoom = double(f, 0.0, 22.0)
	}
	v.has_ground = chance(f, 25)
	v.has_time = !chance(f, 10)
	if first {
		v.time = i64(next(f)) >> 20
	} else if chance(f, 2) {
		v.time = pick(f, odd_times[:])
	} else {
		forward := i64(next(f) % 3_000_000_000)
		v.time += -forward if chance(f, 5) else forward
	}
	if first || chance(f, 20) {
		v.variant = mln_plugin.Projection_Variant(next(f) % 4)
	}
}

// The next frame of a layer that always draws, a few particles over a surface
// without a pixel ratio, while its image's name and the images change.
step_sprites :: proc(f: ^Fake, first: bool) {
	v := &f.values
	v.floats = 1.0
	v.floats[0] = 1e-14
	v.color = {1.0, 1.0, 1.0, 1.0}
	v.width = 1500
	v.height = 1000
	v.camera_to_center_distance = 1000.0
	v.image = int(next(f) % len(names))
	if first || chance(f, 10) {
		v.version += 1
		for &image in v.images {
			image.present = chance(f, 70)
			image.loaded = chance(f, 50)
			image.width = 1 + u32(next(f) % 40)
			image.height = 1 + u32(next(f) % 40)
			image.sdf = chance(f, 50)
		}
	}
}

image_named :: proc(f: ^Fake, name: string) -> Image {
	switch name {
	case "rain":
		return f.values.images[0]
	case "snow":
		return f.values.images[1]
	}
	return f.values.images[2]
}

time_point :: proc(f: ^Fake) -> Maybe(i64) {
	if !f.values.has_time {
		return nil
	}
	return f.values.time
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

doubles :: proc(values: []f64) -> string {
	texts := make([]string, len(values), context.temp_allocator)
	for x, i in values {
		texts[i] = b64(x)
	}
	return strings.join(texts, " ", context.temp_allocator)
}

tile_text :: proc(id: mln_plugin.Tile_Id) -> string {
	return fmt.tprintf("%d/%d/%d/%d/%d", id.overscaled_z, id.wrap, id.canonical_z, id.canonical_x, id.canonical_y)
}

// A uniform block's words.
words :: proc(bytes_: []u8) -> string {
	return floats(slice.reinterpret([]f32, bytes_))
}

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

// Handles: each has a number, and its making and its drop are lines.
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

new_id :: proc(f: ^Fake, kind: string) -> u32 {
	f.next_id += 1
	line(f, "%s %d", kind, f.next_id - 1)
	return f.next_id - 1
}

handle_create :: proc(f: ^Fake, kind: string, vtable: ^$V, $H: typeid) -> ^H {
	fake := new(Fake_Handle(H), f.handles)
	fake^ = {
		handle = {vtable = vtable},
		fake = f,
		id = new_id(f, kind),
	}
	return &fake.handle
}

handle_destroy :: proc(kind: string, handle: ^$H) {
	fake := container_of(handle, Fake_Handle(H), "handle")
	line(fake.fake, "drop %s %d", kind, fake.id)
	free(fake, fake.fake.handles)
}

handle_id :: proc(handle: ^$H) -> u32 {
	return container_of(handle, Fake_Handle(H), "handle").id
}

shared_create :: proc(f: ^Fake, kind: string, vtable: ^$V, $H: typeid, $destroy: proc(self: ^Fake_Shared(H))) -> ^H {
	fake := support.arc_create(
		Fake_Shared(H){handle = {vtable = vtable}, fake = f, id = new_id(f, kind)},
		destroy,
		f.handles,
	)
	fake.handle.owner = &fake.arc
	return &fake.handle
}

program_id :: proc(program: ^mln_plugin.Program) -> u32 {
	return container_of(program, Fake_Shared(mln_plugin.Program), "handle").id
}

texture_id_text :: proc(texture: ^mln_plugin.Texture) -> string {
	if texture == nil {
		return "none"
	}
	handle := texture
	return fmt.tprint(container_of(handle, Fake_Shared(mln_plugin.Texture), "handle").id)
}

texture_create :: proc(f: ^Fake) -> ^mln_plugin.Texture {
	handle := shared_create(
		f,
		"texture",
		&fake_texture_vtable,
		mln_plugin.Texture,
		proc(texture: ^Fake_Shared(mln_plugin.Texture)) {
			line(texture.fake, "drop texture %d", texture.id)
		},
	)
	return handle
}

@(rodata)
fake_program_vtable := mln_plugin.Program_VTable {
	texture_slot = proc(self: ^mln_plugin.Program, name: string) -> (slot: u32, err: mln_plugin.Error) {
		program := container_of(self, Fake_Shared(mln_plugin.Program), "handle")
		line(program.fake, "texture_slot %d %s", program.id, name)
		fails(program.fake, "texture_slot") or_return
		return u32(name == "ground_depth"), nil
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
fake_mesh_vtable := mln_plugin.Mesh_VTable {
	destroy = proc(handle: ^mln_plugin.Mesh) {handle_destroy("mesh", handle)},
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
	f := container_of(self, Fake, "host_backend")
	line(f, "create_program %s", desc.name)
	fails(f, "create_program") or_return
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
			_, is_vec4 := m.ty.(mln_plugin.Block_Member_Type_Vec4)
			line(f, "member %s %d %d", m.name, int(is_vec4), m.offset)
		}
	}
	stages, has_stages := desc.paint_params.?
	line(f, "paint_params %d projection %d", int(stages) if has_stages else -1, int(desc.projection))
	for a in desc.attributes {
		line(f, "attribute %s %d %s", a.name, int(a.format), variants_text(a.variants))
	}
	for a in desc.instance_attributes {
		line(f, "instance attribute %s %d %s", a.name, int(a.format), variants_text(a.variants))
	}
	for t in desc.textures {
		line(f, "texture %s %d %d %s", t.name, int(t.read), int(t.stages), variants_text(t.variants))
	}
	line(f, "properties %d", len(desc.properties))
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
	handle := shared_create(
		f,
		"program",
		&fake_program_vtable,
		mln_plugin.Program,
		proc(dropped: ^Fake_Shared(mln_plugin.Program)) {
			line(dropped.fake, "drop program %d", dropped.id)
		},
	)
	return handle, nil
}

@(rodata)
fake_evaluated_vtable := mln_plugin.Evaluated_Layer_VTable {
	paint_f32 = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: f32, err: mln_plugin.Error) {
		f := container_of(self, Fake, "evaluated")
		fails(f, fmt.tprintf("paint_f32 %d", slot)) or_return
		value = f.values.floats[slot]
		line(f, "paint_f32 %d = %s", slot, b32(value))
		return value, nil
	},
	paint_rotation_degrees = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: f32,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "evaluated")
		fails(f, fmt.tprintf("paint_rotation_degrees %d", slot)) or_return
		value = f.values.floats[slot]
		line(f, "paint_rotation_degrees %d = %s", slot, b32(value))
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
		fails(f, fmt.tprintf("paint_color %d", slot)) or_return
		value = f.values.color
		line(f, "paint_color %d = %s", slot, floats({value.r, value.g, value.b, value.a}))
		return value, nil
	},
	paint_str = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: string, err: mln_plugin.Error) {
		f := container_of(self, Fake, "evaluated")
		fails(f, fmt.tprintf("paint_str %d", slot)) or_return
		value = names[f.values.image]
		line(f, "paint_str %d = '%s'", slot, value)
		return value, nil
	},
	paint_enum = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: u32, err: mln_plugin.Error) {
		f := container_of(self, Fake, "evaluated")
		fails(f, fmt.tprintf("paint_enum %d", slot)) or_return
		line(f, "paint_enum %d = %d", slot, f.values.blend)
		return f.values.blend, nil
	},
}

@(rodata)
fake_evaluate_vtable := mln_plugin.Evaluate_Cx_VTable {
	evaluated = proc(self: ^mln_plugin.Evaluate_Cx) -> ^mln_plugin.Evaluated_Layer {
		return &container_of(self, Fake, "evaluate").evaluated
	},
	time_point_ns = proc(self: ^mln_plugin.Evaluate_Cx) -> (time_ns: i64, ok: bool) {
		f := container_of(self, Fake, "evaluate")
		line(f, "time_point_ns %d", int(f.values.has_time))
		return time_point(f).?
	},
}

@(rodata)
fake_view_vtable := mln_plugin.View_VTable {
	info = proc(self: ^mln_plugin.View) -> (info: mln_plugin.View_Info) {
		f := container_of(self, Fake, "view")
		line(f, "view info")
		info.angle_rad = double(f, -3.2, 3.2)
		info.pitch_rad = double(f, 0.0, 1.3)
		info.world_wraps = chance(f, 70)
		info.zoom = f.values.zoom
		info.integer_zoom = u8(f.values.zoom)
		info.camera_to_center_distance = f.values.camera_to_center_distance
		info.center = {
			latitude  = 12.0,
			longitude = 34.0,
		}
		return info
	},
	eye_world = proc(self: ^mln_plugin.View) -> (eye: [3]f64) {
		f := container_of(self, Fake, "view")
		eye.x = double(f, -2.0, 3.0)
		eye.y = double(f, -0.5, 1.5)
		eye.z = double(f, -100.0, 1e6)
		line(f, "eye_world %s", doubles(eye[:]))
		return eye
	},
	world_from_lat_lng = proc(
		self: ^mln_plugin.View,
		at: mln_plugin.Lat_Lng,
	) -> (
		x: f64,
		y: f64,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "view")
		line(f, "world_from_lat_lng %s", doubles({at.latitude, at.longitude}))
		fails(f, "world_from_lat_lng") or_return
		x = double(f, -1.5, 2.5)
		y = double(f, 0.0, 1.0)
		line(f, "= %s", doubles({x, y}))
		return x, y, nil
	},
	height_meters_per_world_unit = proc(self: ^mln_plugin.View) -> f64 {
		f := container_of(self, Fake, "view")
		meters := double(f, 1e6, 4e7)
		line(f, "height_meters_per_world_unit %s", b64(meters))
		return meters
	},
}

@(rodata)
fake_frame_vtable := mln_plugin.Frame_VTable {
	info = proc(self: ^mln_plugin.Frame) -> (info: mln_plugin.Frame_Info) {
		f := container_of(self, Fake, "frame")
		v := &f.values
		info.pixels_to_gl_units.x = float(f, 0.0, 1.0)
		info.pixels_to_gl_units.y = float(f, -1.0, 0.0)
		info.width = v.width
		info.height = v.height
		info.pixel_ratio = v.pixel_ratio
		info.has_ground = v.has_ground
		info.time_point_ns = time_point(f)
		line(
			f,
			"frame info %d %d %s %d %s",
			v.width,
			v.height,
			floats({v.pixel_ratio, info.pixels_to_gl_units.x, info.pixels_to_gl_units.y}),
			int(v.has_ground),
			fmt.tprintf("%d", v.time) if v.has_time else "none",
		)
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
		line(
			f,
			"tile_projection %s %s %d %d %d %s",
			tile_text(tile_id),
			floats({transform.translate.x, transform.translate.y}),
			int(transform.translate_anchor),
			int(transform.matrix_),
			int(transform.volume_depth),
			b32(transform.depth_setback),
		)
		fails(f, "tile_projection") or_return
		for &x in projection.matrix_ {
			x = float(f, -1.0, 1.0)
		}
		projection.projection_transition = float(f, 0.0, 1.0)
		return projection, nil
	},
	camera_relative_projection = proc(
		self: ^mln_plugin.Frame,
		origin: [3]f64,
		volume_depth: bool,
	) -> (
		projection: [16]f32,
	) {
		f := container_of(self, Fake, "frame")
		line(f, "camera_relative_projection %s %d", doubles({origin.x, origin.y, origin.z}), int(volume_depth))
		for &x in projection {
			x = float(f, -1.0, 1.0)
		}
		return projection
	},
	ground_depth_texture = proc(self: ^mln_plugin.Frame) -> ^mln_plugin.Texture {
		f := container_of(self, Fake, "frame")
		line(f, "ground_depth_texture")
		if absent(f, 50) {
			return nil
		}
		return texture_create(f)
	},
}

@(rodata)
fake_read_vtable := mln_plugin.Prepare_Cx_Read_Backend_VTable {
	style_image_version = proc(self: ^mln_plugin.Prepare_Cx_Read_Backend) -> u64 {
		f := container_of(self, Fake, "read")
		line(f, "style_image_version %d", f.values.version)
		return f.values.version
	},
	style_image_info = proc(
		self: ^mln_plugin.Prepare_Cx_Read_Backend,
		name: string,
	) -> (
		info: mln_plugin.Style_Image_Info,
		ok: bool,
	) {
		f := container_of(self, Fake, "read")
		i := image_named(f, name)
		line(f, "style_image_info %s %d %d %d %d", name, int(i.present), i.width, i.height, int(i.sdf))
		if !i.present {
			return {}, false
		}
		return mln_plugin.Style_Image_Info{width = i.width, height = i.height, pixel_ratio = 1.0, sdf = i.sdf}, true
	},
}

@(rodata)
fake_write_vtable := mln_plugin.Prepare_Cx_Backend_VTable {
	resources = proc(self: ^mln_plugin.Prepare_Cx_Backend) -> ^mln_plugin.Resources {
		f := container_of(self, Fake, "write")
		line(f, "resources")
		return &f.resources
	},
	style_image_texture = proc(self: ^mln_plugin.Prepare_Cx_Backend, name: string) -> ^mln_plugin.Texture {
		f := container_of(self, Fake, "write")
		line(f, "style_image_texture %s", name)
		if !image_named(f, name).loaded {
			return nil
		}
		return texture_create(f)
	},
}

@(rodata)
fake_resources_vtable := mln_plugin.Resources_VTable {
	create_vertices = proc(
		self: ^mln_plugin.Resources,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		buffer: ^mln_plugin.Vertex_Buffer,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(f, "create_vertices %d %d %d %016x", vertex_count, stride, len(bytes_), fnv_hash(bytes_))
		fails(f, "create_vertices") or_return
		handle := handle_create(f, "vertices", &fake_vertices_vtable, mln_plugin.Vertex_Buffer)
		return handle, nil
	},
	quad_indexes = proc(self: ^mln_plugin.Resources) -> (buffer: ^mln_plugin.Index_Buffer, err: mln_plugin.Error) {
		f := container_of(self, Fake, "resources")
		line(f, "quad_indexes")
		fails(f, "quad_indexes") or_return
		handle := handle_create(f, "indexes", &fake_indexes_vtable, mln_plugin.Index_Buffer)
		return handle, nil
	},
	create_texture = proc(
		self: ^mln_plugin.Resources,
		format: mln_plugin.Texture_Format,
		s: mln_plugin.Sampler_State,
	) -> (
		texture: ^mln_plugin.Texture,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(
			f,
			"create_texture %d %d %d %d %d %d",
			int(format),
			int(s.filter),
			int(s.wrap_u),
			int(s.wrap_v),
			s.max_anisotropy,
			int(s.mipmapped),
		)
		fails(f, "create_texture") or_return
		return texture_create(f), nil
	},
	write_texture = proc(
		self: ^mln_plugin.Resources,
		texture: ^mln_plugin.Texture,
		data: []u8,
		width: u32,
		height: u32,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		line(f, "write_texture %s %d %016x %d %d", texture_id_text(texture), len(data), fnv_hash(data), width, height)
		return fails(f, "write_texture")
	},
	create_mesh = fake_create_mesh,
	mesh_set_texture = proc(
		self: ^mln_plugin.Resources,
		mesh: ^mln_plugin.Mesh,
		slot: mln_plugin.Texture_Slot,
		texture: ^mln_plugin.Texture,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		line(f, "mesh_set_texture %d %d %s", handle_id(mesh), u32(slot), texture_id_text(texture))
		return fails(f, "mesh_set_texture")
	},
}

fake_create_mesh :: proc(
	self: ^mln_plugin.Resources,
	desc: ^mln_plugin.Mesh_Desc,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	bindings :: proc(f: ^Fake, kind: string, bindings: []mln_plugin.Vertex_Binding) {
		for b in bindings {
			line(f, "%s binding %d %d %d", kind, handle_id(b.buffer), b.stride, b.first_vertex)
			for a in b.attributes {
				line(f, "attribute %s %d %d", a.name, int(a.format), a.offset)
			}
		}
	}
	f := container_of(self, Fake, "resources")
	line(
		f,
		"create_mesh program %d variant %d defines %d paint %d color %d cull %d %d %d",
		program_id(desc.program),
		int(desc.projection_variant),
		len(desc.extra_defines),
		int(desc.paint_attributes != nil),
		int(desc.color_mode != .Alpha_Blended),
		int(desc.cull_face_mode.enabled),
		int(desc.cull_face_mode.side),
		int(desc.cull_face_mode.winding),
	)
	bindings(f, "vertex", desc.vertex_bindings)
	bindings(f, "instance", desc.instance_bindings)
	for r in desc.ranges {
		line(
			f,
			"range %d %d %d %d %d",
			r.first_index,
			r.index_count,
			r.base_vertex,
			r.first_instance,
			r.instance_count,
		)
	}
	_, triangles := desc.draw_mode.(mln_plugin.Draw_Mode_Triangles)
	line(
		f,
		"triangles %d vertices %d indexes %d textures %d",
		int(triangles),
		desc.vertex_count,
		handle_id(desc.indexes),
		len(desc.textures),
	)
	fails(f, "create_mesh") or_return
	return handle_create(f, "mesh", &fake_mesh_vtable, mln_plugin.Mesh), nil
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
			"push_at %d %s %s %s order %d opaque %d depth %s clip %d blocks %d",
			handle_id(mesh),
			tile_text(tile_id),
			floats(projection.matrix_[:]),
			b32(projection.projection_transition),
			options.order,
			int(options.opaque),
			depth,
			int(options.clip),
			len(blocks),
		)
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
	set_composite = proc(self: ^mln_plugin.Draw_Group, composite: mln_plugin.Composite) -> mln_plugin.Error {
		f := container_of(self, Fake, "group")
		line(f, "set_composite %s %d %d", b32(composite.opacity), int(composite.blend), int(composite.frame_depth))
		return fails(f, "set_composite")
	},
}
