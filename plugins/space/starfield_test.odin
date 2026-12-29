#+test
#+private file
package mln_plugins_space

// The `port__*` tests replay `testdata/*.txt`, what the oracle's layers did on
// a recording host (testdata/README.md): every call on the host with its
// arguments, evaluation, error and drop must be the same, in the same order.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
@(require) import "core:log"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

@(test)
starfield__tests__a_rate_change_preserves_phase_and_a_fixed_time_ignores_the_frame_clock :: proc(t: ^testing.T) {
	testkit.begin(t)
	origin: Origin
	clock: Clock
	clock_advance(&clock, &origin, i64(0), -1.0, 1.0)
	testing.expect_value(t, clock_phase(&clock), 0.0)
	clock_advance(&clock, &origin, i64(250_000_000), -1.0, 2.0)
	testing.expect_value(t, clock_phase(&clock), 0.25)
	clock_advance(&clock, &origin, i64(500_000_000), -1.0, 2.0)
	testing.expect_value(t, clock_phase(&clock), 0.75)
	clock_advance(&clock, &origin, i64(600_000_000), 0.25, 2.0)
	testing.expect_value(t, clock_phase(&clock), 0.5)
	clock_advance(&clock, &origin, nil, 0.25, 2.0)
	testing.expect_value(t, clock_phase(&clock), 0.5)
}

@(test)
port__starfield__draws_what_rust_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "starfield.txt", &starfield_plugin_type)
}

@(test)
port__backdrop__draws_what_rust_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "backdrop.txt", &backdrop_plugin_type)
}

// Numbers past the ends of their ranges, empty images, inits that fail at each
// call, and matrices whose determinant or inverse overflows.
@(test)
port__starfield__draws_what_rust_draws_at_edges :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "starfield-edges.txt", &starfield_plugin_type)
}

@(test)
port__backdrop__draws_what_rust_draws_at_edges :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "backdrop-edges.txt", &backdrop_plugin_type)
}

@(test)
port__lib__registers_both_layers_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	Fake_Registrar :: struct {
		plugin_registrar: mln_plugin.Plugin_Registrar,
		replay:           ^Replay,
		left:             int,
	}
	@(static, rodata)
	vtable := mln_plugin.Plugin_Registrar_VTable {
		add_layer_plugin = proc(
			self: ^mln_plugin.Plugin_Registrar,
			plugin: support.Erased,
			table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
		) -> mln_plugin.Error {
			registrar := container_of(self, Fake_Registrar, "plugin_registrar")
			name := table.desc((^struct{})(plugin.ptr)).name
			plugin := plugin
			support.erased_destroy(&plugin)
			if registrar.left == 0 {
				said(registrar.replay, "refused %s", name)
				return mln_plugin.error_already_exists(name)
			}
			registrar.left -= 1
			said(registrar.replay, "added %s", name)
			return nil
		},
	}
	r: Replay
	if !replay_open(t, &r, "register.txt") {
		return
	}
	defer replay_close(&r)
	for fields in replay_next(&r) {
		registrar := Fake_Registrar {
			plugin_registrar = {vtable = &vtable},
			replay = &r,
			left = parse_int(fields[1]),
		}
		if err := register(&registrar.plugin_registrar); err != nil {
			said(&r, "error %s", error_text(err))
		} else {
			said(&r, "ok")
		}
	}
}

// A golden file being replayed: a `<` line is what to do, and the lines after
// it what the oracle's plugin did on the host then, with the host's answers.
Replay :: struct {
	t:       ^testing.T,
	name:    string,
	text:    []byte, // Owned.
	lines:   []string, // Owned; its strings borrow `text`.
	next:    int,
	// Set by the first difference, which is reported; the host fails every
	// later call, and the replay stops.
	failed:  bool,
	// The allocator of the host's handles.
	handles: runtime.Allocator,
}

replay_open :: proc(t: ^testing.T, r: ^Replay, name: string) -> (ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	text, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return false
	}
	r^ = {
		t       = t,
		name    = name,
		text    = text,
		lines   = strings.split_lines(strings.trim_suffix(string(text), "\n")),
		handles = context.allocator,
	}
	return true
}

replay_close :: proc(r: ^Replay) {
	delete(r.text)
	delete(r.lines)
}

// The words of the next `<` line, in temp memory; the memory of the last one
// is freed, as a host does after each frame.
replay_next :: proc(r: ^Replay) -> (fields: []string, ok: bool) {
	free_all(context.temp_allocator)
	if r.failed || r.next == len(r.lines) {
		return nil, false
	}
	line := r.lines[r.next]
	if !strings.has_prefix(line, "< ") {
		differ(r, "<nothing>")
		return nil, false
	}
	r.next += 1
	return strings.fields(line[2:], context.temp_allocator), true
}

differ :: proc(r: ^Replay, line: string) {
	r.failed = true
	testing.expectf(
		r.t,
		false,
		"%s:%d:\n  Rust: %s\n  Odin: %s",
		r.name,
		r.next + 1,
		r.lines[r.next] if r.next < len(r.lines) else "<nothing>",
		line,
	)
}

// Whether the line is the recorded one. Off macOS the first 15 floats of a
// block, which hold a matrix's inverse, can be others: where the matrix is close
// to singular, the last bit of a sine changes them all.
line_matches :: proc(line, recorded: string) -> bool {
	if testkit.golden_text(line, recorded) {
		return true
	}
	when testkit.GOLDEN_BITS {
		return false
	} else {
		PREFIX :: 3 // `set_block <n> props`
		got, want := strings.fields(line, context.temp_allocator), strings.fields(recorded, context.temp_allocator)
		if len(got) != len(want) || len(got) < PREFIX + 15 || got[0] != "set_block" {
			return false
		}
		for word, i in got {
			if (i < PREFIX || i >= PREFIX + 15) && !testkit.golden_text(word, want[i]) {
				return false
			}
		}
		log.info("skipping the comparison of the inverse of a nearly singular matrix")
		return true
	}
}

// The plugin did what this line says; the oracle's must have done so too.
said :: proc(r: ^Replay, format: string, args: ..any) {
	if r.failed {
		return
	}
	line := fmt.tprintf(format, ..args)
	if r.next == len(r.lines) || !line_matches(line, r.lines[r.next]) {
		differ(r, line)
		return
	}
	r.next += 1
}

// Whether the host fails the call just made.
fails :: proc(r: ^Replay) -> bool {
	if r.failed {
		return true
	}
	if r.next < len(r.lines) && r.lines[r.next] == "fails" {
		r.next += 1
		return true
	}
	return false
}

error_failed :: proc() -> mln_plugin.Error {
	return mln_plugin.error_native("failed")
}

// What the host answers the call just made; `ok` is false after a difference.
answer :: proc(r: ^Replay) -> (text: string, ok: bool) {
	if r.failed {
		return "", false
	}
	if r.next == len(r.lines) || !strings.has_prefix(r.lines[r.next], "= ") {
		differ(r, "= an answer")
		return "", false
	}
	r.next += 1
	return r.lines[r.next - 1][2:], true
}

// The words of an answer, in temp memory. After a difference, `count` words
// that each read as zero.
answer_words :: proc(r: ^Replay, count: int) -> []string {
	text, ok := answer(r)
	words := strings.fields(text, context.temp_allocator)
	if ok && len(words) == count {
		return words
	}
	assert(!ok, text)
	words = make([]string, count, context.temp_allocator)
	for &word in words {
		word = "0"
	}
	return words
}

answer_floats :: proc(r: ^Replay, $N: int) -> (values: [N]f32) {
	for word, i in answer_words(r, N) {
		values[i] = parse_f32(word)
	}
	return values
}

error_text :: proc(err: mln_plugin.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return strings.to_string(b)
}

parse_int :: proc(s: string) -> int {
	value, ok := strconv.parse_int(s, 10)
	assert(ok, s)
	return value
}

parse_time :: proc(s: string) -> Maybe(i64) {
	if s == "none" {
		return nil
	}
	value, ok := strconv.parse_i64_of_base(s, 10)
	assert(ok, s)
	return value
}

// Floats are their bits in hex, and every NaN `nan`.
parse_f64 :: proc(s: string) -> f64 {
	bits_, ok := strconv.parse_u64_of_base(s, 16)
	assert(ok || s == "nan", s)
	return transmute(f64)(bits_ if ok else 0x7ff8_0000_0000_0000)
}

parse_f32 :: proc(s: string) -> f32 {
	bits_, ok := strconv.parse_u64_of_base(s, 16)
	assert(ok || s == "nan", s)
	return transmute(f32)(u32(bits_) if ok else 0x7fc0_0000)
}

float_bits :: proc(x: f32) -> string {
	return "nan" if x != x else fmt.tprintf("%08x", transmute(u32)x)
}

double_bits :: proc(x: f64) -> string {
	return "nan" if x != x else fmt.tprintf("%016x", transmute(u64)x)
}

floats :: proc(values: ..f32) -> string {
	words := make([]string, len(values), context.temp_allocator)
	for value, i in values {
		words[i] = float_bits(value)
	}
	return strings.join(words, " ", context.temp_allocator)
}

// FNV-1a.
fnv_hash :: proc(bytes_: []u8) -> u64 {
	h := u64(0xcbf2_9ce4_8422_2325)
	for byte_ in bytes_ {
		h = (h ~ u64(byte_)) * 0x0000_0100_0000_01b3
	}
	return h
}

sampler_text :: proc(s: mln_plugin.Sampler_State) -> string {
	return fmt.tprintf(
		"%d %d %d %d %d",
		int(s.filter),
		int(s.wrap_u),
		int(s.wrap_v),
		s.max_anisotropy,
		int(s.mipmapped),
	)
}

variants_text :: proc(v: mln_plugin.Variants) -> string {
	_, all := v.(mln_plugin.Variants_All)
	return "all" if all else "some"
}

// Replays the scenes of a layer: a plugin, its inits, and the frames of two
// instances, which outlive the plugin.
replay_layer :: proc(t: ^testing.T, name: string, table: ^mln_plugin.Layer_Plugin_Type($P, $I, struct {})) {
	r: Replay
	if !replay_open(t, &r, name) {
		return
	}
	defer replay_close(&r)
	plugin: P
	instances: [2]I
	made := 0
	defer {
		// Nothing is left of a scene that ran to its end.
		table.destroy(&plugin)
		for &instance in instances {
			table.instance_type.destroy(&instance)
		}
	}
	for fields in replay_next(&r) {
		switch fields[0] {
		case "scene":
			made = 0
		case "describe":
			replay_describe(&r, table.desc(&plugin))
		case "create":
			instance, err := table.create_instance(&plugin, {})
			if err != nil {
				said(&r, "error %s", error_text(err))
			} else {
				instances[made] = instance
				made += 1
			}
		case "init":
			backend := Fake_Host {
				host_backend = {vtable = &fake_host_vtable},
				replay = &r,
			}
			host := &backend.host_backend
			if err := table.init(&plugin, host); err != nil {
				said(&r, "error %s", error_text(err))
			}
		case "evaluate":
			replay_evaluate(&r, &instances[parse_int(fields[1])], table.instance_type, parse_time(fields[2]))
		case "prepare":
			variant := mln_plugin.Projection_Variant(parse_int(fields[2]))
			replay_prepare(&r, &instances[parse_int(fields[1])], table.instance_type, variant)
		case "drop":
			// A second destroy does nothing.
			for _ in 0 ..< 2 {
				if fields[1] == "plugin" {
					table.destroy(&plugin)
				} else {
					table.instance_type.destroy(&instances[parse_int(fields[1])])
				}
			}
		case:
			fmt.panicf("unknown line: %v", fields)
		}
	}
}

replay_describe :: proc(r: ^Replay, desc: mln_plugin.Layer_Desc) {
	said(
		r,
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
	for property in desc.properties {
		default := "?"
		#partial switch value in property.default {
		case mln_plugin.Color:
			default = fmt.tprintf("color %s", floats(value.r, value.g, value.b, value.a))
		case mln_plugin.Property_Default_Float:
			default = fmt.tprintf("float %s", float_bits(f32(value)))
		case [2]f32:
			default = fmt.tprintf("vec2 %s", floats(value.x, value.y))
		case mln_plugin.Lat_Lng:
			default = fmt.tprintf("lat-lng %s %s", double_bits(value.latitude), double_bits(value.longitude))
		case mln_plugin.Property_Default_Rotation_Degrees:
			default = fmt.tprintf("rotation %s", float_bits(f32(value)))
		case string:
			default = fmt.tprintf("string '%s'", value)
		case mln_plugin.Property_Default_Enum:
			variants := strings.join(value.variants, ",", context.temp_allocator)
			default = fmt.tprintf("enum %s %d", variants, value.default_index)
		}
		said(
			r,
			"property %s %d %d %d '%s' %d %s",
			property.name,
			int(property.scope),
			int(property.data_driven),
			int(property.paint_lays_out),
			property.attribute_name,
			int(property.transitions),
			default,
		)
	}
}

replay_evaluate :: proc(
	r: ^Replay,
	instance: ^$I,
	table: ^mln_plugin.Layer_Instance_Type(I, struct {}),
	time_point_ns: Maybe(i64),
) {
	evaluate := Fake_Evaluate {
		evaluate_cx = {vtable = &fake_evaluate_vtable},
		evaluated = {evaluated_layer = {vtable = &fake_evaluated_vtable}, replay = r},
		time_point_ns = time_point_ns,
	}
	e := table.evaluate(instance, &evaluate.evaluate_cx)
	said(
		r,
		"evaluation %d %d %d %d %d %d %d %d %d %d %d",
		transmute(u32)e.passes,
		int(e.solid_color != nil),
		int(e.drapes_by_bearing),
		int(e.drapes_by_zoom),
		int(e.needs_repaint),
		int(e.repaint_after_ns != nil),
		int(e.reads_collision_shapes),
		// Whether the blend reads what is drawn below, and whether it isn't `.Normal`.
		int(e.blend != .Normal && e.blend != .Screen && e.blend != .Plus_Lighter),
		int(e.blend != .Normal),
		int(e.casts_shadow),
		int(e.placement != nil),
	)
}

replay_prepare :: proc(
	r: ^Replay,
	instance: ^$I,
	table: ^mln_plugin.Layer_Instance_Type(I, struct {}),
	variant: mln_plugin.Projection_Variant,
) {
	evaluated := Fake_Evaluated {
		evaluated_layer = {vtable = &fake_evaluated_vtable},
		replay = r,
	}
	f := Fake_Frame {
		frame = {vtable = &fake_frame_vtable},
		view = {vtable = &fake_view_vtable},
		read = {vtable = &fake_read_vtable},
		write = {vtable = &fake_write_vtable},
		resources = {vtable = &fake_resources_vtable},
		draws = {vtable = &fake_draws_vtable},
		group = {vtable = &fake_group_vtable},
		replay = r,
	}
	cx := mln_plugin.Prepare_Cx(struct {}) {
		evaluated          = &evaluated.evaluated_layer,
		frame              = &f.frame,
		projection_variant = variant,
		ro                 = &f.read,
		rw                 = &f.write,
	}
	draws := &f.draws
	// What an instance keeps comes from the allocator it was made with.
	context.allocator = runtime.panic_allocator()
	table.prepare(instance, &cx, draws)
}

// The recording host. The slots no space layer calls are nil.

Fake_Host :: struct {
	host_backend: mln_plugin.Host,
	replay:       ^Replay,
}

Fake_Evaluated :: struct {
	evaluated_layer: mln_plugin.Evaluated_Layer,
	replay:          ^Replay,
}

Fake_Evaluate :: struct {
	evaluate_cx:   mln_plugin.Evaluate_Cx,
	evaluated:     Fake_Evaluated,
	time_point_ns: Maybe(i64),
}

Fake_Frame :: struct {
	frame:     mln_plugin.Frame,
	view:      mln_plugin.View,
	read:      mln_plugin.Prepare_Cx_Read_Backend,
	write:     mln_plugin.Prepare_Cx_Backend,
	resources: mln_plugin.Resources,
	draws:     mln_plugin.Draws,
	group:     mln_plugin.Draw_Group,
	replay:    ^Replay,
}

// The implementation of every handle the host makes, whose drop is recorded.
Fake_Handle :: struct($H: typeid) {
	using arc: support.Arc, // for a handle that clones share
	handle:    H,
	replay:    ^Replay,
	kind:      string,
	id:        int,
}

// The host answers the call just made with a new handle of `kind`. nil after
// a difference.
handle_create :: proc(r: ^Replay, kind: string, vtable: ^$V, $H: typeid) -> ^H {
	words := answer_words(r, 2)
	if !r.failed && words[0] != kind {
		differ(r, kind)
	}
	fake := support.arc_create(
		Fake_Handle(H){handle = {vtable = vtable}, replay = r, kind = kind, id = parse_int(words[1])},
		proc(fake: ^Fake_Handle(H)) {
			said(fake.replay, "drop %s %d", fake.kind, fake.id)
		},
		r.handles,
	)
	when intrinsics.type_has_field(H, "owner") {
		fake.handle.owner = &fake.arc
	}
	return &fake.handle
}

handle_id :: proc(handle: ^$H) -> int {
	return container_of(handle, Fake_Handle(H), "handle").id
}

handle_destroy :: proc(handle: ^$H) {
	support.arc_release(container_of(handle, Fake_Handle(H), "handle"))
}

@(rodata)
fake_program_vtable := mln_plugin.Program_VTable {
	texture_slot = proc(handle: ^mln_plugin.Program, name: string) -> (slot: u32, err: mln_plugin.Error) {
		r := container_of(handle, Fake_Handle(mln_plugin.Program), "handle").replay
		said(r, "texture_slot %d %s", handle_id(handle), name)
		if fails(r) {
			return 0, error_failed()
		}
		return u32(parse_int(answer_words(r, 1)[0])), nil
	},
}

@(rodata)
fake_texture_vtable: mln_plugin.Texture_VTable

@(rodata)
fake_vertices_vtable := mln_plugin.Vertex_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Vertex_Buffer) {handle_destroy(handle)},
}

@(rodata)
fake_indexes_vtable := mln_plugin.Index_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Index_Buffer) {handle_destroy(handle)},
}

@(rodata)
fake_mesh_vtable := mln_plugin.Mesh_VTable {
	destroy = proc(handle: ^mln_plugin.Mesh) {handle_destroy(handle)},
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
	r := container_of(self, Fake_Host, "host_backend").replay
	said(r, "create_program %s", desc.name)
	for buffer in desc.buffers {
		said(
			r,
			"buffer %s %d %d %d %s %d",
			buffer.name,
			int(buffer.kind),
			buffer.slot,
			int(buffer.stages),
			variants_text(buffer.variants),
			buffer.storage_stride,
		)
		block := buffer.block.? or_else {}
		said(r, "block %s %d", block.name, block.byte_size)
		for member in block.members {
			ty := "other"
			#partial switch _ in member.ty {
			case mln_plugin.Block_Member_Type_Vec4:
				ty = "vec4"
			case mln_plugin.Block_Member_Type_Mat4:
				ty = "mat4"
			}
			said(r, "member %s %s %d", member.name, ty, member.offset)
		}
	}
	stages := -1
	if paint_params, ok := desc.paint_params.?; ok {
		stages = int(paint_params)
	}
	said(r, "paint_params %d projection %d", stages, int(desc.projection))
	for attribute in desc.attributes {
		said(r, "attribute %s %d %s", attribute.name, int(attribute.format), variants_text(attribute.variants))
	}
	for attribute in desc.instance_attributes {
		said(
			r,
			"instance_attribute %s %d %s",
			attribute.name,
			int(attribute.format),
			variants_text(attribute.variants),
		)
	}
	for texture in desc.textures {
		said(
			r,
			"texture %s %d %d %s",
			texture.name,
			int(texture.read),
			int(texture.stages),
			variants_text(texture.variants),
		)
	}
	said(r, "properties %d", len(desc.properties))
	msl := desc.msl.? or_else {}
	said(
		r,
		"msl %s %s %d %d %016x",
		msl.vertex_main_function,
		msl.fragment_main_function,
		int(msl.fast_math),
		len(msl.source),
		fnv_hash(transmute([]u8)msl.source),
	)
	assert(desc.wgsl == nil && desc.hlsl == nil && desc.spirv == nil && desc.glsl_es == nil)
	if fails(r) {
		return {}, error_failed()
	}
	return handle_create(r, "program", &fake_program_vtable, mln_plugin.Program), nil
}

// The number the host answers a read of the paint property at `slot` with.
paint_f32 :: proc(self: ^mln_plugin.Evaluated_Layer, call: string, slot: u32) -> (value: f32, err: mln_plugin.Error) {
	r := container_of(self, Fake_Evaluated, "evaluated_layer").replay
	said(r, "%s %d", call, slot)
	if fails(r) {
		return 0, error_failed()
	}
	return answer_floats(r, 1)[0], nil
}

@(rodata)
fake_evaluated_vtable := mln_plugin.Evaluated_Layer_VTable {
	paint_f32 = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: f32, err: mln_plugin.Error) {
		return paint_f32(self, "paint_f32", slot)
	},
	paint_rotation_degrees = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: f32,
		err: mln_plugin.Error,
	) {
		return paint_f32(self, "paint_rotation_degrees", slot)
	},
	paint_color = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: mln_plugin.Color,
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Evaluated, "evaluated_layer").replay
		said(r, "paint_color %d", slot)
		if fails(r) {
			return {}, error_failed()
		}
		c := answer_floats(r, 4)
		return {c[0], c[1], c[2], c[3]}, nil
	},
	paint_vec2 = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: [2]f32, err: mln_plugin.Error) {
		r := container_of(self, Fake_Evaluated, "evaluated_layer").replay
		said(r, "paint_vec2 %d", slot)
		if fails(r) {
			return {}, error_failed()
		}
		v := answer_floats(r, 2)
		return v, nil
	},
	paint_lat_lng = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: mln_plugin.Lat_Lng,
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Evaluated, "evaluated_layer").replay
		said(r, "paint_lat_lng %d", slot)
		if fails(r) {
			return {}, error_failed()
		}
		words := answer_words(r, 2)
		return {latitude = parse_f64(words[0]), longitude = parse_f64(words[1])}, nil
	},
	paint_enum = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: u32, err: mln_plugin.Error) {
		r := container_of(self, Fake_Evaluated, "evaluated_layer").replay
		said(r, "paint_enum %d", slot)
		if fails(r) {
			return 0, error_failed()
		}
		return u32(parse_int(answer_words(r, 1)[0])), nil
	},
	paint_str = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: string, err: mln_plugin.Error) {
		r := container_of(self, Fake_Evaluated, "evaluated_layer").replay
		said(r, "paint_str %d", slot)
		if fails(r) {
			return "", error_failed()
		}
		text, _ := answer(r)
		return strings.trim(text, "'"), nil
	},
}

@(rodata)
fake_evaluate_vtable := mln_plugin.Evaluate_Cx_VTable {
	evaluated = proc(self: ^mln_plugin.Evaluate_Cx) -> ^mln_plugin.Evaluated_Layer {
		cx := container_of(self, Fake_Evaluate, "evaluate_cx")
		said(cx.evaluated.replay, "evaluated")
		return &cx.evaluated.evaluated_layer
	},
	time_point_ns = proc(self: ^mln_plugin.Evaluate_Cx) -> (time_ns: i64, ok: bool) {
		r := container_of(self, Fake_Evaluate, "evaluate_cx").evaluated.replay
		said(r, "time_point_ns")
		return parse_time(answer_words(r, 1)[0]).?
	},
}

@(rodata)
fake_view_vtable := mln_plugin.View_VTable {
	info = proc(self: ^mln_plugin.View) -> mln_plugin.View_Info {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "view_info")
		words := answer_words(r, 3)
		return {is_globe = words[0] == "1", center = {latitude = parse_f64(words[1]), longitude = parse_f64(words[2])}}
	},
	height_meters_per_world_unit = proc(self: ^mln_plugin.View) -> f64 {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "height_meters_per_world_unit")
		return parse_f64(answer_words(r, 1)[0])
	},
}

@(rodata)
fake_frame_vtable := mln_plugin.Frame_VTable {
	info = proc(self: ^mln_plugin.Frame) -> mln_plugin.Frame_Info {
		r := container_of(self, Fake_Frame, "frame").replay
		said(r, "frame_info")
		words := answer_words(r, 3)
		return {width = u32(parse_int(words[0])), height = u32(parse_int(words[1])), pixel_ratio = parse_f32(words[2])}
	},
	view = proc(self: ^mln_plugin.Frame) -> ^mln_plugin.View {
		f := container_of(self, Fake_Frame, "frame")
		said(f.replay, "frame_view")
		return &f.view
	},
	tile_projection = proc(
		self: ^mln_plugin.Frame,
		tile: mln_plugin.Tile_Id,
		transform: mln_plugin.Tile_Transform,
	) -> (
		projection: mln_plugin.Projection_Ubo,
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Frame, "frame").replay
		said(
			r,
			"tile_projection %d/%d/%d/%d/%d %s %d %d %d %s",
			tile.overscaled_z,
			tile.wrap,
			tile.canonical_z,
			tile.canonical_x,
			tile.canonical_y,
			floats(transform.translate[0], transform.translate[1]),
			int(transform.translate_anchor),
			int(transform.matrix_),
			int(transform.volume_depth),
			float_bits(transform.depth_setback),
		)
		if fails(r) {
			return {}, error_failed()
		}
		projection.matrix_ = answer_floats(r, 16)
		return projection, nil
	},
	camera_relative_projection = proc(self: ^mln_plugin.Frame, origin_world: [3]f64, volume_depth: bool) -> [16]f32 {
		r := container_of(self, Fake_Frame, "frame").replay
		said(
			r,
			"camera_relative_projection %s %s %s %d",
			double_bits(origin_world[0]),
			double_bits(origin_world[1]),
			double_bits(origin_world[2]),
			int(volume_depth),
		)
		return answer_floats(r, 16)
	},
}

@(rodata)
fake_read_vtable := mln_plugin.Prepare_Cx_Read_Backend_VTable {
	style_image_version = proc(self: ^mln_plugin.Prepare_Cx_Read_Backend) -> u64 {
		r := container_of(self, Fake_Frame, "read").replay
		said(r, "style_image_version")
		return u64(parse_int(answer_words(r, 1)[0]))
	},
	style_image_info = proc(
		self: ^mln_plugin.Prepare_Cx_Read_Backend,
		name: string,
	) -> (
		info: mln_plugin.Style_Image_Info,
		ok: bool,
	) {
		r := container_of(self, Fake_Frame, "read").replay
		said(r, "style_image_info '%s'", name)
		if absent(r) {
			return {}, false
		}
		words := answer_words(r, 3)
		return mln_plugin.Style_Image_Info {
				width = u32(parse_int(words[0])),
				height = u32(parse_int(words[1])),
				pixel_ratio = 2.0,
				sdf = words[2] == "1",
			},
			true
	},
}

// Whether the host has nothing to answer the call just made with.
absent :: proc(r: ^Replay) -> bool {
	if r.failed {
		return true
	}
	if r.next < len(r.lines) && r.lines[r.next] == "= none" {
		r.next += 1
		return true
	}
	return false
}

@(rodata)
fake_write_vtable := mln_plugin.Prepare_Cx_Backend_VTable {
	resources = proc(self: ^mln_plugin.Prepare_Cx_Backend) -> ^mln_plugin.Resources {
		f := container_of(self, Fake_Frame, "write")
		said(f.replay, "resources")
		return &f.resources
	},
	style_image_texture = proc(self: ^mln_plugin.Prepare_Cx_Backend, name: string) -> ^mln_plugin.Texture {
		r := container_of(self, Fake_Frame, "write").replay
		said(r, "style_image_texture '%s'", name)
		if absent(r) {
			return nil
		}
		return handle_create(r, "texture", &fake_texture_vtable, mln_plugin.Texture)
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
		r := container_of(self, Fake_Frame, "resources").replay
		said(r, "create_vertices %d %d %d %016x", vertex_count, stride, len(bytes_), fnv_hash(bytes_))
		if fails(r) {
			return {}, error_failed()
		}
		handle := handle_create(r, "vertices", &fake_vertices_vtable, mln_plugin.Vertex_Buffer)
		return handle, nil
	},
	quad_indexes = proc(self: ^mln_plugin.Resources) -> (buffer: ^mln_plugin.Index_Buffer, err: mln_plugin.Error) {
		r := container_of(self, Fake_Frame, "resources").replay
		said(r, "quad_indexes")
		if fails(r) {
			return {}, error_failed()
		}
		handle := handle_create(r, "indexes", &fake_indexes_vtable, mln_plugin.Index_Buffer)
		return handle, nil
	},
	create_texture = proc(
		self: ^mln_plugin.Resources,
		format: mln_plugin.Texture_Format,
		sampler: mln_plugin.Sampler_State,
	) -> (
		texture: ^mln_plugin.Texture,
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Frame, "resources").replay
		said(r, "create_texture %d %s", int(format), sampler_text(sampler))
		if fails(r) {
			return {}, error_failed()
		}
		handle := handle_create(r, "texture", &fake_texture_vtable, mln_plugin.Texture)
		return handle, nil
	},
	write_texture = proc(
		self: ^mln_plugin.Resources,
		texture: ^mln_plugin.Texture,
		data: []u8,
		width: u32,
		height: u32,
	) -> mln_plugin.Error {
		r := container_of(self, Fake_Frame, "resources").replay
		texels := make([]string, len(data), context.temp_allocator)
		for texel, i in data {
			texels[i] = fmt.tprintf("%02x", texel)
		}
		said(
			r,
			"write_texture %d [%s] %d %d",
			handle_id(texture),
			strings.join(texels, ", ", context.temp_allocator),
			width,
			height,
		)
		return error_failed() if fails(r) else nil
	},
	create_mesh = fake_create_mesh,
	mesh_set_texture = proc(
		self: ^mln_plugin.Resources,
		mesh: ^mln_plugin.Mesh,
		slot: mln_plugin.Texture_Slot,
		texture: ^mln_plugin.Texture,
	) -> mln_plugin.Error {
		r := container_of(self, Fake_Frame, "resources").replay
		said(r, "mesh_set_texture %d %d %d", handle_id(mesh), u32(slot), handle_id(texture))
		return error_failed() if fails(r) else nil
	},
	mesh_set_sampler = proc(
		self: ^mln_plugin.Resources,
		mesh: ^mln_plugin.Mesh,
		slot: mln_plugin.Texture_Slot,
		sampler: mln_plugin.Sampler_State,
	) -> mln_plugin.Error {
		r := container_of(self, Fake_Frame, "resources").replay
		said(r, "mesh_set_sampler %d %d %s", handle_id(mesh), u32(slot), sampler_text(sampler))
		return error_failed() if fails(r) else nil
	},
}

fake_create_mesh :: proc(
	self: ^mln_plugin.Resources,
	desc: ^mln_plugin.Mesh_Desc,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	r := container_of(self, Fake_Frame, "resources").replay
	said(
		r,
		"create_mesh program %d variant %d defines %d paint %d color %d cull %d %d %d",
		handle_id(desc.program),
		int(desc.projection_variant),
		len(desc.extra_defines),
		int(desc.paint_attributes != nil),
		int(desc.color_mode),
		int(desc.cull_face_mode.enabled),
		int(desc.cull_face_mode.side),
		int(desc.cull_face_mode.winding),
	)
	say_bindings(r, "vertex", desc.vertex_bindings)
	say_bindings(r, "instance", desc.instance_bindings)
	for range in desc.ranges {
		said(
			r,
			"range %d %d %d %d %d",
			range.first_index,
			range.index_count,
			range.base_vertex,
			range.first_instance,
			range.instance_count,
		)
	}
	_, triangles := desc.draw_mode.(mln_plugin.Draw_Mode_Triangles)
	said(
		r,
		"triangles %d vertices %d indexes %d textures %d",
		int(triangles),
		desc.vertex_count,
		handle_id(desc.indexes),
		len(desc.textures),
	)
	if fails(r) {
		return {}, error_failed()
	}
	return handle_create(r, "mesh", &fake_mesh_vtable, mln_plugin.Mesh), nil
}

say_bindings :: proc(r: ^Replay, kind: string, bindings: []mln_plugin.Vertex_Binding) {
	for binding in bindings {
		buffer := handle_id(binding.buffer)
		said(r, "%s_binding %d %d %d", kind, buffer, binding.stride, binding.first_vertex)
		for attribute in binding.attributes {
			said(r, "attribute %s %d %d", attribute.name, int(attribute.format), attribute.offset)
		}
	}
}

@(rodata)
fake_draws_vtable := mln_plugin.Draws_VTable {
	main = proc(self: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
		f := container_of(self, Fake_Frame, "draws")
		said(f.replay, "main")
		return &f.group
	},
}

@(rodata)
fake_group_vtable := mln_plugin.Draw_Group_VTable {
	push = proc(
		self: ^mln_plugin.Draw_Group,
		mesh: ^mln_plugin.Mesh,
		options: mln_plugin.Draw_Options,
		blocks: [][]u8,
	) -> mln_plugin.Error {
		r := container_of(self, Fake_Frame, "group").replay
		_, off := options.depth.(mln_plugin.Depth_Mode_Off)
		said(
			r,
			"push %d order %d opaque %d depth %s clip %d blocks %d",
			handle_id(mesh),
			options.order,
			int(options.opaque),
			"off" if off else "other",
			int(options.clip),
			len(blocks),
		)
		return error_failed() if fails(r) else nil
	},
	set_block = proc(
		self: ^mln_plugin.Draw_Group,
		program: ^mln_plugin.Program,
		buffer_name: string,
		bytes_: []u8,
	) -> mln_plugin.Error {
		r := container_of(self, Fake_Frame, "group").replay
		words := make([]f32, len(bytes_) / size_of(f32), context.temp_allocator)
		mem.copy(raw_data(words), raw_data(bytes_), len(words) * size_of(f32))
		said(r, "set_block %d %s %s", handle_id(program), buffer_name, floats(..words))
		return error_failed() if fails(r) else nil
	},
}
