#+test
#+private file
package mln_plugins_location_puck

// The tests replay `testdata/*.txt`, what the oracle's layer did on a recording
// host (testdata/README.md): every call on the host with its arguments,
// evaluation, error and drop must be the same, in the same order.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

@(test)
port__layer__draws_and_hits_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "scenes.txt")
}

// A puck and a bearing that show images, with many queries near them.
@(test)
port__layer__draws_and_hits_images_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "images.txt")
}

// Numbers past the ends of their ranges, infinities and NaNs, and empty images.
@(test)
port__layer__draws_and_hits_what_rust_does_at_edges :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "edges.txt")
}

// Answers at the limits the layer compares with: directions on nearly one
// line, scales of nothing and infinity, discs of less than a pixel, frames
// that show only images, and frames after one whose calls failed halfway.
@(test)
port__layer__draws_and_hits_what_rust_does_at_corners :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "corners.txt")
}

// Destroying nothing does nothing.
@(test)
port__layer__destroys_are_nil_safe :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin: Location_Puck_Plugin
	location_puck_plugin_destroy(&plugin)
	instance: Location_Puck_Instance
	location_puck_instance_destroy(&instance)
	cache: Sprite_Cache
	sprite_cache_destroy(&cache)
	image: Resolved_Image
	resolved_image_destroy(&image)
}

@(test)
port__layer__shapes_meet_and_show_as_in_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r: Replay
	if !replay_open(t, &r, "shapes.txt") {
		return
	}
	defer replay_close(&r)
	for fields in replay_next(&r) {
		bar, _ := slice.linear_search(fields, "|")
		first, second := fields[1:bar], fields[bar + 1:]
		switch fields[0] {
		case "intersect":
			said(&r, "%d", int(polygons_intersect(parse_points(first), parse_points(second))))
		case "visible":
			ring := make([][2]f64, len(first) / 2, context.temp_allocator)
			for &p, i in ring {
				p = {parse_f64(first[2 * i]), parse_f64(first[2 * i + 1])}
			}
			// A point shows left of a line, or outside a strip.
			Line :: struct {
				nx, ny, d: f64,
				strip:     bool,
			}
			line := Line{parse_f64(second[0]), parse_f64(second[1]), parse_f64(second[2]), second[3] == "1"}
			outline := visible_outline(ring, proc(point: [2]f64, line: Line) -> (at: [2]f32, ok: bool) {
					x, y := point[0], point[1]
					side := x * line.nx + y * line.ny - line.d
					shows := abs(side) > 0.2 if line.strip else side <= 0.0
					return {f32(x * 100.0), f32(y * 100.0)}, shows
				}, line, context.temp_allocator)
			said(&r, "= %s", floats(..slice.reinterpret([]f32, outline)))
		case:
			fmt.panicf("unknown line: %v", fields)
		}
	}
}

parse_points :: proc(words: []string) -> [][2]f32 {
	points := make([][2]f32, len(words) / 2, context.temp_allocator)
	for &p, i in points {
		p = {parse_f32(words[2 * i]), parse_f32(words[2 * i + 1])}
	}
	return points
}

@(test)
port__lib__registers_the_layer_and_returns_the_hosts_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	Fake_Registrar :: struct {
		plugin_registrar: mln_plugin.Plugin_Registrar,
		err:              mln_plugin.Error,
		name:             string,
	}
	@(static, rodata)
	vtable := mln_plugin.Plugin_Registrar_VTable {
		add_layer_plugin = proc(
			self: ^mln_plugin.Plugin_Registrar,
			plugin: support.Erased,
			table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
		) -> mln_plugin.Error {
			registrar := container_of(self, Fake_Registrar, "plugin_registrar")
			registrar.name = table.desc((^struct{})(plugin.ptr)).name
			plugin := plugin
			support.erased_destroy(&plugin)
			return registrar.err
		},
	}
	for err in ([?]mln_plugin.Error{nil, mln_plugin.error_already_exists("taken")}) {
		registrar := Fake_Registrar {
			plugin_registrar = {vtable = &vtable},
			err = err,
		}
		testing.expect(t, register(&registrar.plugin_registrar) == err)
		testing.expect_value(t, registrar.name, LAYER_TYPE)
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
	// The view the host answered with last.
	view:    mln_plugin.View_Info,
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

// The plugin did what this line says; the oracle's must have done so too.
said :: proc(r: ^Replay, format: string, args: ..any) {
	if r.failed {
		return
	}
	line := fmt.tprintf(format, ..args)
	// The host answers with f64s that it has rounded to an f32's bits.
	if r.next == len(r.lines) || !testkit.golden_text(line, r.lines[r.next], 2e-6) {
		differ(r, line)
		return
	}
	r.next += 1
}

// The x of the point that the next line projects, where the point is a pole
// (`ground_part_point` clamps its latitude) and the bits are not macOS's: a pole is on
// no meridian, and its x is what rounding left of the arctangent of two zeros.
recorded_pole_x :: proc(r: ^Replay, tile: mln_plugin.Tile_Id, y: f64) -> (x: string, ok: bool) {
	when testkit.GOLDEN_BITS {
		return "", false
	} else {
		POLE :: 2.254 // worlds from the equator
		world_y := (f64(tile.canonical_y) + y / EXTENT) / f64(u32(1) << tile.canonical_z)
		if abs(abs(world_y - 0.5) - POLE) > 1e-3 || r.next == len(r.lines) {
			return "", false
		}
		words := strings.fields(r.lines[r.next], context.temp_allocator)
		return words[2] if len(words) == 5 else "", len(words) == 5
	}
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
	text := "some"
	#partial switch _ in v {
	case mln_plugin.Variants_All:
		text = "all"
	case mln_plugin.Variants_Standing:
		text = "standing"
	}
	return text
}

tile_text :: proc(tile: mln_plugin.Tile_Id) -> string {
	assert(tile.overscaled_z == tile.canonical_z)
	return fmt.tprintf("%d/%d/%d/%d", tile.wrap, tile.canonical_z, tile.canonical_x, tile.canonical_y)
}

flag :: proc(word: string) -> bool {
	return word == "1"
}

// Replays the scenes of the layer: a plugin, its inits, and the frames of two
// instances, which outlive the plugin.
replay_layer :: proc(t: ^testing.T, name: string) {
	table := &location_puck_plugin_type
	r: Replay
	if !replay_open(t, &r, name) {
		return
	}
	defer replay_close(&r)
	plugin := Location_Puck_Plugin{}
	instances: [2]Location_Puck_Instance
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
			replay_evaluate(&r, &instances[parse_int(fields[1])], table.instance_type)
		case "prepare":
			variant := mln_plugin.Projection_Variant(parse_int(fields[2]))
			replay_prepare(&r, &instances[parse_int(fields[1])], table.instance_type, variant)
		case "hit":
			replay_hit(&r, &instances[parse_int(fields[1])], table.instance_type)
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
		case bool:
			default = fmt.tprintf("bool %d", int(value))
		case mln_plugin.Color:
			default = fmt.tprintf("color %s", floats(value.r, value.g, value.b, value.a))
		case mln_plugin.Property_Default_Float:
			default = fmt.tprintf("float %s", float_bits(f32(value)))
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
	instance: ^Location_Puck_Instance,
	table: ^mln_plugin.Layer_Instance_Type(Location_Puck_Instance, struct {}),
) {
	evaluate := Fake_Evaluate {
		evaluate_cx = {vtable = &fake_evaluate_vtable},
		evaluated = {evaluated_layer = {vtable = &fake_evaluated_vtable}, replay = r},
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
	instance: ^Location_Puck_Instance,
	table: ^mln_plugin.Layer_Instance_Type(Location_Puck_Instance, struct {}),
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

replay_hit :: proc(
	r: ^Replay,
	instance: ^Location_Puck_Instance,
	table: ^mln_plugin.Layer_Instance_Type(Location_Puck_Instance, struct {}),
) {
	q := Fake_Query {
		read = {vtable = &fake_query_read_vtable},
		write = {vtable = &fake_query_write_vtable},
		evaluated = {evaluated_layer = {vtable = &fake_evaluated_vtable}, replay = r},
		frame = {view = {vtable = &fake_view_vtable}, replay = r},
	}
	cx := mln_plugin.Frame_Query_Cx {
		ro = &q.read,
		rw = &q.write,
	}
	context.allocator = runtime.panic_allocator()
	table.hit_frame(instance, &cx)
}

// The recording host. The slots the layer does not call are nil.

Fake_Host :: struct {
	host_backend: mln_plugin.Host,
	replay:       ^Replay,
}

Fake_Evaluated :: struct {
	evaluated_layer: mln_plugin.Evaluated_Layer,
	replay:          ^Replay,
}

Fake_Evaluate :: struct {
	evaluate_cx: mln_plugin.Evaluate_Cx,
	evaluated:   Fake_Evaluated,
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

Fake_Query :: struct {
	read:      mln_plugin.Frame_Query_Cx_Read_Backend,
	write:     mln_plugin.Frame_Query_Cx_Backend,
	evaluated: Fake_Evaluated,
	frame:     Fake_Frame, // For its view.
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
			case mln_plugin.Block_Member_Type_Vec2:
				ty = "vec2"
			case mln_plugin.Block_Member_Type_Float:
				ty = "float"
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
	paint_bool = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: bool, err: mln_plugin.Error) {
		r := container_of(self, Fake_Evaluated, "evaluated_layer").replay
		said(r, "paint_bool %d", slot)
		if fails(r) {
			return false, error_failed()
		}
		return flag(answer_words(r, 1)[0]), nil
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
}

@(rodata)
fake_view_vtable := mln_plugin.View_VTable {
	info = proc(self: ^mln_plugin.View) -> mln_plugin.View_Info {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "view_info")
		if r.next < len(r.lines) && r.lines[r.next] == "= the same" {
			r.next += 1
			return r.view
		}
		words := answer_words(r, 9)
		r.view = {
			width                     = u32(parse_int(words[0])),
			height                    = u32(parse_int(words[1])),
			zoom                      = parse_f64(words[2]),
			integer_zoom              = u8(parse_int(words[3])),
			angle_rad                 = parse_f64(words[4]),
			pitch_rad                 = parse_f64(words[5]),
			camera_to_center_distance = parse_f64(words[6]),
			is_globe                  = flag(words[7]),
			world_wraps               = flag(words[8]),
		}
		return r.view
	},
	world_from_lat_lng = proc(
		self: ^mln_plugin.View,
		at: mln_plugin.Lat_Lng,
	) -> (
		x: f64,
		y: f64,
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "world_from_lat_lng %s %s", double_bits(at.latitude), double_bits(at.longitude))
		if fails(r) {
			return 0, 0, error_failed()
		}
		words := answer_words(r, 2)
		return parse_f64(words[0]), parse_f64(words[1]), nil
	},
	lat_lng_near_center = proc(
		self: ^mln_plugin.View,
		at: mln_plugin.Lat_Lng,
	) -> (
		value: mln_plugin.Lat_Lng,
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "lat_lng_near_center %s %s", double_bits(at.latitude), double_bits(at.longitude))
		if fails(r) {
			return {}, error_failed()
		}
		words := answer_words(r, 2)
		return {latitude = parse_f64(words[0]), longitude = parse_f64(words[1])}, nil
	},
	ground_meters_per_world_unit_at = proc(self: ^mln_plugin.View, at: mln_plugin.Lat_Lng) -> f64 {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "ground_meters_per_world_unit_at %s %s", double_bits(at.latitude), double_bits(at.longitude))
		return parse_f64(answer_words(r, 1)[0])
	},
	world_copies = proc(
		self: ^mln_plugin.View,
		allocator: runtime.Allocator,
	) -> (
		copies: []i16,
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "world_copies")
		if fails(r) {
			return nil, error_failed()
		}
		found := make([dynamic]i16, allocator)
		text, _ := answer(r)
		for word in strings.split(strings.trim(text, "[]"), ", ", context.temp_allocator) {
			if word != "" {
				append(&found, i16(parse_int(word)))
			}
		}
		return found[:], nil
	},
	project_tile_point = proc(
		self: ^mln_plugin.View,
		tile: mln_plugin.Tile_Id,
		x: f64,
		y: f64,
		elevation_m: f64,
	) -> (
		point: mln_plugin.Projected_Point,
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Frame, "view").replay
		said(
			r,
			"project_tile_point %s %s %s %s",
			tile_text(tile),
			recorded_pole_x(r, tile, y) or_else double_bits(x),
			double_bits(y),
			double_bits(elevation_m),
		)
		if fails(r) {
			return {}, error_failed()
		}
		words := answer_words(r, 4)
		return {
				clip_x = parse_f64(words[0]),
				clip_y = parse_f64(words[1]),
				signed_distance_from_camera = parse_f64(words[2]),
				occluded = flag(words[3]),
			},
			nil
	},
	map_aligned_scale_at = proc(self: ^mln_plugin.View, tile: mln_plugin.Tile_Id, x: f64, y: f64) -> f64 {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "map_aligned_scale_at %s %s %s", tile_text(tile), double_bits(x), double_bits(y))
		return parse_f64(answer_words(r, 1)[0])
	},
	globe_extrude_scale = proc(self: ^mln_plugin.View, tile: mln_plugin.Tile_Id) -> f32 {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "globe_extrude_scale %s", tile_text(tile))
		return answer_floats(r, 1)[0]
	},
	tile_ground_frame = proc(
		self: ^mln_plugin.View,
		tile: mln_plugin.Tile_Id,
		x: f64,
		y: f64,
	) -> (
		frame: Maybe(mln_plugin.Ground_Frame),
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Frame, "view").replay
		said(r, "tile_ground_frame %s %s %s", tile_text(tile), double_bits(x), double_bits(y))
		if fails(r) {
			return nil, error_failed()
		}
		if absent(r) {
			return nil, nil
		}
		v := answer_floats(r, 4)
		return mln_plugin.Ground_Frame{east = {v[0], v[1]}, north = {v[2], v[3]}}, nil
	},
}

@(rodata)
fake_frame_vtable := mln_plugin.Frame_VTable {
	info = proc(self: ^mln_plugin.Frame) -> mln_plugin.Frame_Info {
		r := container_of(self, Fake_Frame, "frame").replay
		said(r, "frame_info")
		words := answer_words(r, 4)
		return {
			pixel_ratio = parse_f32(words[0]),
			pixels_to_gl_units = {parse_f32(words[1]), parse_f32(words[2])},
			has_ground = flag(words[3]),
		}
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
			"tile_projection %s %s %d %d %d %s",
			tile_text(tile),
			floats(transform.translate[0], transform.translate[1]),
			int(transform.translate_anchor),
			int(transform.matrix_),
			int(transform.volume_depth),
			float_bits(transform.depth_setback),
		)
		if fails(r) {
			return {}, error_failed()
		}
		projection.matrix_[0] = answer_floats(r, 1)[0]
		return projection, nil
	},
	ground_height = proc(self: ^mln_plugin.Frame, tile: mln_plugin.Tile_Id, x: f32, y: f32) -> f32 {
		return ground_height(container_of(self, Fake_Frame, "frame").replay, tile, x, y)
	},
	ground_depth_texture = proc(self: ^mln_plugin.Frame) -> ^mln_plugin.Texture {
		r := container_of(self, Fake_Frame, "frame").replay
		said(r, "ground_depth_texture")
		if absent(r) {
			return nil
		}
		return handle_create(r, "texture", &fake_texture_vtable, mln_plugin.Texture)
	},
}

ground_height :: proc(r: ^Replay, tile: mln_plugin.Tile_Id, x, y: f32) -> f32 {
	said(r, "ground_height %s %s", tile_text(tile), floats(x, y))
	return answer_floats(r, 1)[0]
}

@(rodata)
fake_query_read_vtable := mln_plugin.Frame_Query_Cx_Read_Backend_VTable {
	evaluated = proc(self: ^mln_plugin.Frame_Query_Cx_Read_Backend) -> ^mln_plugin.Evaluated_Layer {
		q := container_of(self, Fake_Query, "read")
		said(q.evaluated.replay, "query_evaluated")
		return &q.evaluated.evaluated_layer
	},
	view = proc(self: ^mln_plugin.Frame_Query_Cx_Read_Backend) -> ^mln_plugin.View {
		q := container_of(self, Fake_Query, "read")
		said(q.frame.replay, "query_view")
		return &q.frame.view
	},
	geometry = proc(self: ^mln_plugin.Frame_Query_Cx_Read_Backend) -> []mln_plugin.Screen_Point {
		r := container_of(self, Fake_Query, "read").frame.replay
		said(r, "geometry")
		text, _ := answer(r)
		words := strings.fields(text, context.temp_allocator)
		points := make([]mln_plugin.Screen_Point, len(words) / 2, context.temp_allocator)
		for &p, i in points {
			p = {parse_f64(words[2 * i]), parse_f64(words[2 * i + 1])}
		}
		return points
	},
	has_ground = proc(self: ^mln_plugin.Frame_Query_Cx_Read_Backend) -> bool {
		r := container_of(self, Fake_Query, "read").frame.replay
		said(r, "has_ground")
		return flag(answer_words(r, 1)[0])
	},
	ground_height = proc(
		self: ^mln_plugin.Frame_Query_Cx_Read_Backend,
		tile: mln_plugin.Tile_Id,
		x: f32,
		y: f32,
	) -> f32 {
		return ground_height(container_of(self, Fake_Query, "read").frame.replay, tile, x, y)
	},
	ground_visibility = proc(
		self: ^mln_plugin.Frame_Query_Cx_Read_Backend,
		tile: mln_plugin.Tile_Id,
		x: f64,
		y: f64,
		elevation_m: f64,
	) -> f64 {
		r := container_of(self, Fake_Query, "read").frame.replay
		said(
			r,
			"ground_visibility %s %s %s %s",
			tile_text(tile),
			double_bits(x),
			double_bits(y),
			double_bits(elevation_m),
		)
		return parse_f64(answer_words(r, 1)[0])
	},
}

@(rodata)
fake_query_write_vtable := mln_plugin.Frame_Query_Cx_Backend_VTable {
	push_point_feature = proc(self: ^mln_plugin.Frame_Query_Cx_Backend, at: mln_plugin.Lat_Lng) -> mln_plugin.Error {
		r := container_of(self, Fake_Query, "write").frame.replay
		said(r, "push_point_feature %s %s", double_bits(at.latitude), double_bits(at.longitude))
		return error_failed() if fails(r) else nil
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
		words := answer_words(r, 4)
		return mln_plugin.Style_Image_Info {
				width = u32(parse_int(words[0])),
				height = u32(parse_int(words[1])),
				pixel_ratio = parse_f32(words[2]),
				sdf = flag(words[3]),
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
	create_indexes = proc(
		self: ^mln_plugin.Resources,
		indexes: []u16,
	) -> (
		buffer: ^mln_plugin.Index_Buffer,
		err: mln_plugin.Error,
	) {
		r := container_of(self, Fake_Frame, "resources").replay
		said(r, "create_indexes %d %016x", len(indexes), fnv_hash(slice.to_bytes(indexes)))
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
		bound := "none"
		if texture != nil {
			bound = fmt.tprintf("%d", handle_id(texture))
		}
		said(r, "mesh_set_texture %d %d %s", handle_id(mesh), u32(slot), bound)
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
	push_at = proc(
		self: ^mln_plugin.Draw_Group,
		mesh: ^mln_plugin.Mesh,
		tile: mln_plugin.Tile_Id,
		projection: ^mln_plugin.Projection_Ubo,
		options: mln_plugin.Draw_Options,
		blocks: [][]u8,
	) -> mln_plugin.Error {
		r := container_of(self, Fake_Frame, "group").replay
		said(
			r,
			"push_at %d %s %s order %d opaque %d depth %s clip %d",
			handle_id(mesh),
			tile_text(tile),
			float_bits(projection.matrix_[0]),
			options.order,
			int(options.opaque),
			"default" if options.depth == mln_plugin.Draw_Options{}.depth else "other",
			int(options.clip),
		)
		for block in blocks {
			words := make([]f32, len(block) / size_of(f32), context.temp_allocator)
			mem.copy(raw_data(words), raw_data(block), len(words) * size_of(f32))
			said(r, "block %s", floats(..words))
		}
		return error_failed() if fails(r) else nil
	},
}
