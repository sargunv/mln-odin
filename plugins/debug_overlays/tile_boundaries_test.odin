#+test
#+private file
package mln_plugins_debug_overlays

// The `port__*` tests replay `testdata/*.txt`, what the oracle's plugins did
// against a recording host (testdata/README.md): every frame, buffer, mesh,
// draw, drop, color and error must be the same.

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
tile_boundaries__tests__label_names_the_tile_its_zoom_and_its_world_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, label(mln_plugin.tile_id_from_canonical(3, 2, 1)), "3/2/1")
	overscaled := mln_plugin.tile_id_from_canonical(14, 8802, 5374)
	overscaled.overscaled_z = 16
	testing.expect_value(t, label(overscaled), "14/8802/5374 z16")
	testing.expect_value(
		t,
		label(
			mln_plugin.tile_id_with_wrap(-1, mln_plugin.tile_id_canonical(mln_plugin.tile_id_from_canonical(0, 0, 0))),
		),
		"0/0/0 w-1",
	)
}

@(test)
port__collision_boxes__draws_what_rust_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "collision.txt", &collision_boxes_plugin_type)
}

@(test)
port__tile_boundaries__draws_what_rust_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_layer(t, "tiles.txt", &tile_boundaries_plugin_type)
}

@(test)
port__tile_debug_color__evaluates_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	r: Replay
	if !replay_open(t, &r, "expression.txt") {
		return
	}
	defer replay_close(&r)
	table := &tile_debug_color_plugin_type
	plugin := Tile_Debug_Color_Plugin{}
	for fields in replay_next(&r) {
		switch fields[0] {
		case "expression":
			put(&r, "name %s", table.name)
			overloads := table.overloads(&plugin, context.allocator)
			defer delete(overloads, context.allocator)
			for &overload in overloads {
				defer mln_plugin.expr_overload_desc_destroy(&overload)
				params := "varargs"
				if fixed, ok := overload.params.([dynamic]mln_plugin.Expr_Type); ok {
					params = "Fixed([])" if len(fixed) == 0 else "?"
					if len(fixed) == 1 && fixed[0] == mln_plugin.Expr_Type(mln_plugin.Expr_Type_Number{}) {
						params = "Fixed([Number])"
					}
				}
				_, is_color := overload.result.(mln_plugin.Expr_Type_Color)
				put(&r, "overload %s %s %d", params, "Color" if is_color else "?", transmute(u32)overload.capabilities)
			}
		case "evaluate":
			args: [2]mln_plugin.Expr_Arg
			for text, i in fields[3:] {
				kind, _, value := strings.partition(text, ":")
				switch kind {
				case "number":
					args[i] = parse_f64(value)
				case "boolean":
					args[i] = value == "1"
				case "string":
					args[i] = mln_plugin.Expr_Arg_String(value)
				}
			}
			cx: mln_plugin.Expr_Eval_Cx
			if fields[2] != "none" {
				zxy := strings.split(fields[2], "/", context.temp_allocator)
				cx.tile = mln_plugin.Canonical_Tile_Id{parse_u32(zxy[0]), parse_u32(zxy[1]), parse_u32(zxy[2])}
			}
			value, err := table.evaluate(&plugin, parse_int(fields[1]), args[:len(fields) - 3], &cx, context.allocator)
			if message, failed := err.?; failed {
				put(&r, "error %s", message)
			} else {
				put(&r, "color %s", color_bits(value.(mln_plugin.Color)))
			}
		case "sweep":
			hash_ := FNV_OFFSET
			for z in 0 ..< parse_u32(fields[1]) {
				for x in 0 ..< u32(1) << z {
					for y in 0 ..< u32(1) << z {
						cx := mln_plugin.Expr_Eval_Cx {
							tile = mln_plugin.Canonical_Tile_Id{z, x, y},
						}
						value, _ := table.evaluate(&plugin, 0, nil, &cx, context.allocator)
						color := value.(mln_plugin.Color)
						hash_ = fnv_floats(hash_, {color.r, color.g, color.b, color.a})
					}
				}
			}
			put(&r, "hash %016x", hash_)
		}
		replay_check(t, &r) or_break
	}
}

@(test)
port__lib__registers_every_plugin_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	Fake_Registrar :: struct {
		plugin_registrar: mln_plugin.Plugin_Registrar,
		replay:           ^Replay,
		left:             int,
	}
	add :: proc(self: ^mln_plugin.Plugin_Registrar, plugin: support.Erased, kind, name: string) -> mln_plugin.Error {
		registrar := container_of(self, Fake_Registrar, "plugin_registrar")
		what := fmt.tprintf("%s %s", kind, name)
		plugin := plugin
		support.erased_destroy(&plugin)
		if registrar.left == 0 {
			put(registrar.replay, "refused %s", what)
			return mln_plugin.error_already_exists(what)
		}
		registrar.left -= 1
		put(registrar.replay, "added %s", what)
		return nil
	}
	@(static, rodata)
	vtable := mln_plugin.Plugin_Registrar_VTable {
		add_layer_plugin = proc(
			self: ^mln_plugin.Plugin_Registrar,
			plugin: support.Erased,
			table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
		) -> mln_plugin.Error {
			return add(self, plugin, "layer", table.desc((^struct{})(plugin.ptr)).name)
		},
		add_expression_plugin = proc(
			self: ^mln_plugin.Plugin_Registrar,
			plugin: support.Erased,
			table: ^mln_plugin.Expression_Plugin_Type(struct {}),
		) -> mln_plugin.Error {
			return add(self, plugin, "expression", table.name)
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
		err := register(&registrar.plugin_registrar)
		put(&r, "ok" if err == nil else fmt.tprintf("error %s", error_text(err)))
		replay_check(t, &r) or_break
	}
}

// A golden file being replayed: `<` lines are what to do, and the `>` lines
// after one what the oracle's plugin did then.
Replay :: struct {
	name:    string,
	text:    []byte, // Owned.
	lines:   []string, // Owned; its strings borrow `text`.
	next:    int,
	// What the plugin did since the last `<` line. Its strings are in temp
	// memory, which `replay_check` frees, as a host does after each frame.
	done:    [dynamic]string,
	next_id: u32,
	state:   State,
	// The allocator of the host's handles.
	handles: runtime.Allocator,
}

// What a frame gives the layer.
State :: struct {
	colors:  [4]Maybe(mln_plugin.Color),
	numbers: [4]Maybe(f32),
	variant: mln_plugin.Projection_Variant,
	view:    mln_plugin.View_Info,
	ground:  bool,
	camera:  [14]f64, // the numbers of `fake_view_vtable`'s projection
	shapes:  [dynamic]Maybe(mln_plugin.Collision_Shape),
	tiles:   [dynamic]Maybe(Fake_Tile),
	fail:    string, // the call that fails, borrowed from the golden text
	fail_at: int, // which one of the frame's
}

replay_open :: proc(t: ^testing.T, r: ^Replay, name: string) -> (ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	text, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return false
	}
	r^ = {
		name = name,
		text = text,
		lines = strings.split_lines(strings.trim_suffix(string(text), "\n")),
		done = make([dynamic]string),
		state = {shapes = make([dynamic]Maybe(mln_plugin.Collision_Shape)), tiles = make([dynamic]Maybe(Fake_Tile))},
		handles = context.allocator,
	}
	return true
}

replay_close :: proc(r: ^Replay) {
	delete(r.text)
	delete(r.lines)
	delete(r.done)
	delete(r.state.shapes)
	delete(r.state.tiles)
}

// The words of the next `<` line, in temp memory.
replay_next :: proc(r: ^Replay) -> (fields: []string, ok: bool) {
	if r.next == len(r.lines) {
		return nil, false
	}
	line := r.lines[r.next]
	r.next += 1
	return strings.fields(strings.trim_prefix(line, "< "), context.temp_allocator), true
}

// Compares what the plugin did since the last `<` line with what the oracle's
// did.
replay_check :: proc(t: ^testing.T, r: ^Replay, loc := #caller_location) -> (ok: bool) {
	command := r.next
	for line, i in r.done {
		wanted := r.lines[r.next] if r.next < len(r.lines) else "<nothing>"
		if !testing.expectf(
			t,
			testkit.golden_text(line, strings.trim_prefix(wanted, "> "), hashes = true) &&
			strings.has_prefix(wanted, "> "),
			"%s:%d (step %d after line %d):\n  Rust: %s\n  Odin: > %s",
			r.name,
			r.next + 1,
			i,
			command,
			wanted,
			line,
			loc = loc,
		) {
			return false
		}
		r.next += 1
	}
	if r.next < len(r.lines) && strings.has_prefix(r.lines[r.next], "> ") {
		testing.expectf(t, false, "%s:%d: Odin did not do: %s", r.name, r.next + 1, r.lines[r.next], loc = loc)
		return false
	}
	clear(&r.done)
	free_all(context.temp_allocator)
	return true
}

put :: proc(r: ^Replay, format: string, args: ..any) {
	append(&r.done, fmt.tprintf(format, ..args))
}

new_id :: proc(r: ^Replay) -> u32 {
	r.next_id += 1
	return r.next_id - 1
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

parse_u32 :: proc(s: string) -> u32 {
	return u32(parse_int(s))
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

color_bits :: proc(color: mln_plugin.Color) -> string {
	return fmt.tprintf(
		"%s %s %s %s",
		float_bits(color.r),
		float_bits(color.g),
		float_bits(color.b),
		float_bits(color.a),
	)
}

FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)

fnv_u32 :: proc(hash_: u64, bits_: u32) -> u64 {
	hash_ := hash_
	for shift := uint(0); shift < 32; shift += 8 {
		hash_ = (hash_ ~ u64(u8(bits_ >> shift))) * 0x0000_0100_0000_01b3
	}
	return hash_
}

fnv_floats :: proc(hash_: u64, floats: []f32) -> u64 {
	hash_ := hash_
	for x in floats {
		hash_ = fnv_u32(hash_, 0x7fc0_0000 if x != x else transmute(u32)x)
	}
	return hash_
}

// Replays the scenes of a layer: a plugin, its inits, and the frames of one
// instance, which outlives the plugin.
replay_layer :: proc(t: ^testing.T, name: string, table: ^mln_plugin.Layer_Plugin_Type($P, $I, struct {})) {
	r: Replay
	if !replay_open(t, &r, name) {
		return
	}
	defer replay_close(&r)
	instance: I
	defer table.instance_type.destroy(&instance)
	for fields in replay_next(&r) {
		switch fields[0] {
		case "scene":
			r.next_id = 0
			plugin: P
			instance = replay_plugin(&r, &plugin, table)
		case "frame":
			replay_frame(&r, &instance, table.instance_type)
		case "end":
			// A second destroy does nothing.
			table.instance_type.destroy(&instance)
			table.instance_type.destroy(&instance)
		case:
			state_set(&r.state, fields)
		}
		replay_check(t, &r) or_break
	}
}

// Describes `plugin`, makes instances of it before its init, after one that
// fails and after two that don't, and destroys it. Returns the last instance.
replay_plugin :: proc(
	r: ^Replay,
	plugin: ^$P,
	table: ^mln_plugin.Layer_Plugin_Type(P, $I, struct {}),
) -> (
	instance: I,
) {
	desc := table.desc(plugin)
	put(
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
			default = fmt.tprintf("color %s", color_bits(value))
		case mln_plugin.Property_Default_Float:
			default = fmt.tprintf("float %s", float_bits(f32(value)))
		}
		put(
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
	create :: proc(r: ^Replay, plugin: ^$P, table: ^mln_plugin.Layer_Plugin_Type(P, $I, struct {})) -> (instance: I) {
		err: mln_plugin.Error
		instance, err = table.create_instance(plugin, {})
		if err != nil {
			put(r, "error %s", error_text(err))
		}
		return instance
	}
	init :: proc(r: ^Replay, plugin: ^$P, table: ^mln_plugin.Layer_Plugin_Type(P, $I, struct {}), fails: bool) {
		backend := Fake_Host {
			host_backend = {vtable = &fake_host_vtable},
			replay = r,
			fails = fails,
		}
		host := &backend.host_backend
		if err := table.init(plugin, host); err != nil {
			put(r, "error %s", error_text(err))
		}
	}
	_ = create(r, plugin, table)
	init(r, plugin, table, true)
	_ = create(r, plugin, table)
	init(r, plugin, table, false)
	init(r, plugin, table, false)
	init(r, plugin, table, true)
	instance = create(r, plugin, table)
	table.destroy(plugin)
	table.destroy(plugin)
	return instance
}

replay_frame :: proc(r: ^Replay, instance: ^$I, table: ^mln_plugin.Layer_Instance_Type(I, struct {})) {
	e := table.evaluate(instance, {})
	put(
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
	f := Fake_Frame {
		evaluated = {vtable = &fake_evaluated_vtable},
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
		evaluated          = &f.evaluated,
		frame              = &f.frame,
		projection_variant = r.state.variant,
		ro                 = &f.read,
		rw                 = &f.write,
	}
	draws := &f.draws
	// What an instance keeps comes from the allocator it was made with.
	context.allocator = runtime.panic_allocator()
	table.prepare(instance, &cx, draws)
}

state_set :: proc(state: ^State, fields: []string) {
	bits_ := fields[1:]
	switch fields[0] {
	case "clear":
		clear(&state.shapes)
		clear(&state.tiles)
		state.colors = {}
		state.numbers = {}
	case "color":
		state.colors[parse_int(bits_[0])] = mln_plugin.Color {
			parse_f32(bits_[1]),
			parse_f32(bits_[2]),
			parse_f32(bits_[3]),
			parse_f32(bits_[4]),
		}
	case "number":
		state.numbers[parse_int(bits_[0])] = parse_f32(bits_[1])
	case "variant":
		state.variant = mln_plugin.Projection_Variant(parse_int(bits_[0]))
	case "view":
		state.view = {
			width     = parse_u32(bits_[0]),
			height    = parse_u32(bits_[1]),
			angle_rad = parse_f64(bits_[2]),
			pitch_rad = parse_f64(bits_[3]),
			is_globe  = bits_[4] == "1",
		}
		state.ground = bits_[5] == "1"
	case "camera":
		for &x, i in state.camera {
			x = parse_f64(bits_[i])
		}
	case "shape":
		switch bits_[0] {
		case "box":
			append(
				&state.shapes,
				mln_plugin.Collision_Shape {
					kind = mln_plugin.Collision_Shape_Kind_Box {
						min = {parse_f32(bits_[2]), parse_f32(bits_[3])},
						max = {parse_f32(bits_[4]), parse_f32(bits_[5])},
					},
					placed = bits_[1] == "1",
				},
			)
		case "circle":
			append(
				&state.shapes,
				mln_plugin.Collision_Shape {
					kind = mln_plugin.Collision_Shape_Kind_Circle {
						center = {parse_f32(bits_[2]), parse_f32(bits_[3])},
						radius = parse_f32(bits_[4]),
					},
					placed = bits_[1] == "1",
				},
			)
		case:
			append(&state.shapes, nil)
		}
	case "tile":
		if bits_[0] == "none" {
			append(&state.tiles, nil)
			return
		}
		append(
			&state.tiles,
			Fake_Tile {
				tile_backend = {vtable = &fake_tile_vtable},
				id = {
					overscaled_z = parse_u32(bits_[0]),
					wrap = i32(parse_int(bits_[1])),
					canonical_z = parse_u32(bits_[2]),
					canonical_x = parse_u32(bits_[3]),
					canonical_y = parse_u32(bits_[4]),
				},
			},
		)
	case "fail":
		state.fail = bits_[0]
		state.fail_at = parse_int(bits_[1])
	case:
		fmt.panicf("unknown line: %v", fields)
	}
}

// The recording host. The slots no overlay calls are nil.

Fake_Host :: struct {
	host_backend: mln_plugin.Host,
	replay:       ^Replay,
	fails:        bool,
}

Fake_Tile :: struct {
	tile_backend: mln_plugin.Tile,
	id:           mln_plugin.Tile_Id,
}

Fake_Frame :: struct {
	evaluated: mln_plugin.Evaluated_Layer,
	frame:     mln_plugin.Frame,
	view:      mln_plugin.View,
	read:      mln_plugin.Prepare_Cx_Read_Backend,
	write:     mln_plugin.Prepare_Cx_Backend,
	resources: mln_plugin.Resources,
	draws:     mln_plugin.Draws,
	group:     mln_plugin.Draw_Group,
	replay:    ^Replay,
	calls:     int, // of the call that fails
}

// The implementation of every handle the host makes, whose drop is recorded.
Fake_Handle :: struct($H: typeid) {
	handle: H,
	replay: ^Replay,
	id:     u32,
}

Fake_Program :: struct {
	using arc: support.Arc,
	handle:    mln_plugin.Program,
	replay:    ^Replay,
	id:        u32,
}

@(rodata)
fake_program_vtable: mln_plugin.Program_VTable

fake_program_id :: proc(program: ^mln_plugin.Program) -> u32 {
	return container_of(program, Fake_Program, "handle").id
}

handle_create :: proc(r: ^Replay, vtable: ^$V, $H: typeid) -> (handle: ^H, id: u32) {
	fake := new(Fake_Handle(H), r.handles)
	fake^ = {
		handle = {vtable = vtable},
		replay = r,
		id = new_id(r),
	}
	return &fake.handle, fake.id
}

handle_id :: proc(handle: ^$H) -> u32 {
	return container_of(handle, Fake_Handle(H), "handle").id
}

handle_destroy :: proc(kind: string, handle: ^$H) {
	fake := container_of(handle, Fake_Handle(H), "handle")
	put(fake.replay, "drop %s %d", kind, fake.id)
	free(fake, fake.replay.handles)
}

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
	host := container_of(self, Fake_Host, "host_backend")
	if host.fails {
		put(host.replay, "program fails")
		return {}, mln_plugin.error_native("no program")
	}
	msl := desc.msl.? or_else {}
	hash_ := FNV_OFFSET
	for byte_ in transmute([]byte)msl.source {
		hash_ = fnv_u32(hash_, u32(byte_))
	}
	attributes := strings.builder_make(context.temp_allocator)
	for attribute in desc.attributes {
		fmt.sbprintf(&attributes, " %s:%d", attribute.name, int(attribute.format))
		_, all := attribute.variants.(mln_plugin.Variants_All)
		assert(all)
	}
	assert(desc.wgsl == nil && desc.hlsl == nil && desc.spirv == nil)
	stages := -1
	if paint_params, ok := desc.paint_params.?; ok {
		stages = int(paint_params)
	}
	fake := support.arc_create(
		Fake_Program{handle = {vtable = &fake_program_vtable}, replay = host.replay, id = new_id(host.replay)},
		proc(fake: ^Fake_Program) {
			put(fake.replay, "drop program %d", fake.id)
		},
		host.replay.handles,
	)
	fake.handle.owner = &fake.arc
	put(
		host.replay,
		"program %d %s buffers %d paint %d projection %d attributes%s instance %d textures %d properties %d msl %s %s %d %d %016x",
		fake.id,
		desc.name,
		len(desc.buffers),
		stages,
		int(desc.projection),
		strings.to_string(attributes),
		len(desc.instance_attributes),
		len(desc.textures),
		len(desc.properties),
		msl.vertex_main_function,
		msl.fragment_main_function,
		int(msl.fast_math),
		len(msl.source),
		hash_,
	)
	return &fake.handle, nil
}

@(rodata)
fake_tile_vtable := mln_plugin.Tile_VTable {
	shadow_only = proc(_: ^mln_plugin.Tile) -> bool {return false},
	draw_id = proc(self: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
		return container_of(self, Fake_Tile, "tile_backend").id
	},
}

@(rodata)
fake_evaluated_vtable := mln_plugin.Evaluated_Layer_VTable {
	paint_f32 = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: f32, err: mln_plugin.Error) {
		ok: bool
		value, ok = container_of(self, Fake_Frame, "evaluated").replay.state.numbers[slot].?
		return value, nil if ok else mln_plugin.error_invalid_argument("slot")
	},
	paint_color = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: mln_plugin.Color,
		err: mln_plugin.Error,
	) {
		ok: bool
		value, ok = container_of(self, Fake_Frame, "evaluated").replay.state.colors[slot].?
		return value, nil if ok else mln_plugin.error_invalid_argument("slot")
	},
}

@(rodata)
fake_view_vtable := mln_plugin.View_VTable {
	info = proc(self: ^mln_plugin.View) -> mln_plugin.View_Info {
		return container_of(self, Fake_Frame, "view").replay.state.view
	},
	project_tile_point = proc(
		self: ^mln_plugin.View,
		tile: mln_plugin.Tile_Id,
		x, y, elevation: f64,
	) -> (
		point: mln_plugin.Projected_Point,
		err: mln_plugin.Error,
	) {
		m := &container_of(self, Fake_Frame, "view").replay.state.camera
		if f64(tile.canonical_y) == m[11] {
			return {}, mln_plugin.error_invalid_argument("no such tile")
		}
		scale := f64(u32(1) << tile.canonical_z)
		sx := (f64(tile.canonical_x) + x / 8192.0) / scale + f64(tile.wrap)
		sy := (f64(tile.canonical_y) + y / 8192.0) / scale
		w := 1.0 + m[10] * sy
		point.clip_x = (m[0] * sx + m[1] * sy + m[2]) / w
		point.clip_y = (m[3] * sx + m[4] * sy + m[5] + m[6] * elevation) / w
		point.signed_distance_from_camera = m[7] + m[8] * sy
		point.occluded = point.clip_x > m[9] && point.clip_x < m[13]
		return point, nil
	},
}

@(rodata)
fake_frame_vtable := mln_plugin.Frame_VTable {
	info = proc(self: ^mln_plugin.Frame) -> mln_plugin.Frame_Info {
		state := &container_of(self, Fake_Frame, "frame").replay.state
		return {width = state.view.width * 2, height = state.view.height * 2, has_ground = state.ground}
	},
	view = proc(self: ^mln_plugin.Frame) -> ^mln_plugin.View {
		return &container_of(self, Fake_Frame, "frame").view
	},
	ground_height = proc(self: ^mln_plugin.Frame, tile: mln_plugin.Tile_Id, x, y: f32) -> f32 {
		state := &container_of(self, Fake_Frame, "frame").replay.state
		assert(state.ground)
		return x * 0.25 + y * f32(state.camera[12]) + f32(tile.canonical_x)
	},
	collision_shape_count = proc(self: ^mln_plugin.Frame) -> int {
		return len(container_of(self, Fake_Frame, "frame").replay.state.shapes)
	},
	collision_shape = proc(self: ^mln_plugin.Frame, index: int) -> (shape: mln_plugin.Collision_Shape, ok: bool) {
		return container_of(self, Fake_Frame, "frame").replay.state.shapes[index].?
	},
}

@(rodata)
fake_read_vtable := mln_plugin.Prepare_Cx_Read_Backend_VTable {
	tile_count = proc(self: ^mln_plugin.Prepare_Cx_Read_Backend) -> int {
		return len(container_of(self, Fake_Frame, "read").replay.state.tiles)
	},
	tile = proc(self: ^mln_plugin.Prepare_Cx_Read_Backend, index: int) -> ^mln_plugin.Tile {
		tile, ok := &container_of(self, Fake_Frame, "read").replay.state.tiles[index].?
		if !ok {
			return nil
		}
		return &tile.tile_backend
	},
}

@(rodata)
fake_write_vtable := mln_plugin.Prepare_Cx_Backend_VTable {
	resources = proc(self: ^mln_plugin.Prepare_Cx_Backend) -> ^mln_plugin.Resources {
		return &container_of(self, Fake_Frame, "write").resources
	},
}

@(rodata)
fake_resources_vtable := mln_plugin.Resources_VTable {
	create_vertices = fake_create_vertices,
	quad_indexes    = fake_quad_indexes,
	create_mesh     = fake_create_mesh,
}

@(rodata)
fake_draws_vtable := mln_plugin.Draws_VTable {
	main = proc(self: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
		frame := container_of(self, Fake_Frame, "draws")
		put(frame.replay, "main")
		return &frame.group
	},
}

@(rodata)
fake_group_vtable := mln_plugin.Draw_Group_VTable {
	push = fake_push,
}

// Whether the frame's `call` fails, as the scene says.
fake_fails :: proc(frame: ^Fake_Frame, call: string) -> mln_plugin.Error {
	if frame.replay.state.fail != call {
		return nil
	}
	defer frame.calls += 1
	if frame.calls != frame.replay.state.fail_at {
		return nil
	}
	put(frame.replay, "%s fails", call)
	return mln_plugin.error_native("failed")
}

fake_create_vertices :: proc(
	self: ^mln_plugin.Resources,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	buffer: ^mln_plugin.Vertex_Buffer,
	err: mln_plugin.Error,
) {
	frame := container_of(self, Fake_Frame, "resources")
	fake_fails(frame, "vertices") or_return
	handle, id := handle_create(frame.replay, &fake_vertices_vtable, mln_plugin.Vertex_Buffer)
	floats := slice.reinterpret([]f32, bytes_)
	put(
		frame.replay,
		"vertices %d %d %d %d %016x",
		id,
		vertex_count,
		stride,
		len(bytes_),
		fnv_floats(FNV_OFFSET, floats),
	)
	// The first vertices in full, to tell what differs.
	for i := 0; i < min(len(floats), 4 * 6); i += 6 {
		words: [6]string
		for &word, j in words {
			word = float_bits(floats[i + j])
		}
		put(frame.replay, "vertex %s", strings.join(words[:], " ", context.temp_allocator))
	}
	return handle, nil
}

fake_quad_indexes :: proc(self: ^mln_plugin.Resources) -> (buffer: ^mln_plugin.Index_Buffer, err: mln_plugin.Error) {
	frame := container_of(self, Fake_Frame, "resources")
	fake_fails(frame, "indexes") or_return
	handle, id := handle_create(frame.replay, &fake_indexes_vtable, mln_plugin.Index_Buffer)
	put(frame.replay, "indexes %d", id)
	return handle, nil
}

fake_create_mesh :: proc(
	self: ^mln_plugin.Resources,
	desc: ^mln_plugin.Mesh_Desc,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	frame := container_of(self, Fake_Frame, "resources")
	fake_fails(frame, "mesh") or_return
	handle, id := handle_create(frame.replay, &fake_mesh_vtable, mln_plugin.Mesh)
	assert(desc.paint_attributes == nil)
	bindings := strings.builder_make(context.temp_allocator)
	for binding in desc.vertex_bindings {
		buffer := handle_id(binding.buffer)
		fmt.sbprintf(&bindings, " buffer %d %d %d", buffer, binding.stride, binding.first_vertex)
		for attribute in binding.attributes {
			fmt.sbprintf(&bindings, " %s:%d:%d", attribute.name, int(attribute.format), attribute.offset)
		}
	}
	ranges := strings.builder_make(context.temp_allocator)
	for range in desc.ranges {
		fmt.sbprintf(
			&ranges,
			" range %d %d %d %d %d",
			range.first_index,
			range.index_count,
			range.base_vertex,
			range.first_instance,
			range.instance_count,
		)
	}
	_, triangles := desc.draw_mode.(mln_plugin.Draw_Mode_Triangles)
	put(
		frame.replay,
		"mesh %d program %d variant %d defines %d color %d cull %d %d %d triangles %d%s vertices %d instances %d indexes %d%s textures %d",
		id,
		fake_program_id(desc.program),
		int(desc.projection_variant),
		len(desc.extra_defines),
		0 if desc.color_mode == .Alpha_Blended else -1,
		int(desc.cull_face_mode.enabled),
		int(desc.cull_face_mode.side),
		int(desc.cull_face_mode.winding),
		int(triangles),
		strings.to_string(bindings),
		desc.vertex_count,
		len(desc.instance_bindings),
		handle_id(desc.indexes),
		strings.to_string(ranges),
		len(desc.textures),
	)
	return handle, nil
}

fake_push :: proc(
	self: ^mln_plugin.Draw_Group,
	mesh: ^mln_plugin.Mesh,
	options: mln_plugin.Draw_Options,
	blocks: [][]u8,
) -> mln_plugin.Error {
	frame := container_of(self, Fake_Frame, "group")
	fake_fails(frame, "push") or_return
	depth := "other"
	if layer, ok := options.depth.(mln_plugin.Depth_Mode_Layer); ok {
		depth = fmt.tprintf("layer %d %d", int(layer.sub_layer), int(layer.write))
	}
	put(
		frame.replay,
		"push %d order %d opaque %d depth %s clip %d blocks %d",
		handle_id(mesh),
		options.order,
		int(options.opaque),
		depth,
		int(options.clip),
		len(blocks),
	)
	return nil
}
