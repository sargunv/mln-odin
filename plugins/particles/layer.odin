package mln_plugins_particles

import "base:intrinsics"
import "core:mem"
import "core:slice"
import "core:sync"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The style layer type name for `Particle_Overlay_Plugin`.
LAYER_TYPE :: "org.maplibre.mlnrs.plugin.particle-overlay"

// Layer plugin for `org.maplibre.mlnrs.plugin.particle-overlay`, which
// `register` adds. The zero value is ready to add. Free with
// `particle_overlay_plugin_destroy`.
Particle_Overlay_Plugin :: struct {
	// Set by `Layer_Plugin_Type.init`.
	shared: Maybe(Shared), // Owned.
}

// What every layer of one registration shares. Free with `shared_destroy`.
@(private = "file")
Shared :: struct {
	program:         ^mln_plugin.Program, // Strong.
	slots:           Texture_Slots,
	// The frame clock reading every live layer measures its simulation time
	// from, set on the first live frame of any of them. Sharing it keeps
	// layers with the same seed and motion in step whenever each was added,
	// and it keeps the `f32` time the shaders read small.
	clock_origin_ns: ^Shared_Clock_Origin_Ns, // Strong.
}

// A clock reading set at most once, by whichever layer reads the frame clock
// first. Crosses threads.
@(private = "file")
Shared_Clock_Origin_Ns :: struct {
	using arc:       support.Arc,
	once:            sync.Once,
	clock_origin_ns: i64, // Written once, inside `once`.
}

// The clock origin, which is `now` if none is set yet.
@(private = "file")
clock_origin_ns_get_or_init :: proc(origin: ^Shared_Clock_Origin_Ns, now: i64) -> i64 {
	Set :: struct {
		origin: ^Shared_Clock_Origin_Ns,
		now:    i64,
	}
	set := Set{origin, now}
	sync.once_do(&origin.once, proc(data: rawptr) {
			set := (^Set)(data)
			set.origin.clock_origin_ns = set.now
		}, &set)
	return origin.clock_origin_ns
}

// Shares the program and the clock origin. Free with `shared_destroy`.
@(private = "file")
shared_clone :: proc(shared: ^Shared) -> Shared {
	return {
		program = mln_plugin.program_clone(shared.program),
		slots = shared.slots,
		clock_origin_ns = support.arc_clone(shared.clock_origin_ns),
	}
}

@(private = "file")
shared_destroy :: proc(shared: ^Shared) {
	mln_plugin.program_destroy(shared.program)
	support.arc_release(shared.clock_origin_ns)
	shared^ = {}
}

// The slots of the overlay program's textures.
@(private = "file")
Texture_Slots :: struct {
	sprite:       mln_plugin.Texture_Slot,
	ground_depth: mln_plugin.Texture_Slot,
}

particle_overlay_plugin_destroy :: proc(plugin: ^Particle_Overlay_Plugin) {
	if shared, ok := &plugin.shared.?; ok {
		shared_destroy(shared)
	}
	plugin^ = {}
}

// Per-layer render-thread instance for `Particle_Overlay_Plugin`. Free with
// `particle_overlay_instance_destroy`.
Particle_Overlay_Instance :: struct {
	program:         ^mln_plugin.Program, // Strong.
	slots:           Texture_Slots,
	quad:            Unit_Quad, // Owned.
	slots_buffer:    Maybe(Particle_Overlay_Instance_Slots_Buffer), // Owned.
	mesh:            Maybe(Particle_Overlay_Instance_Mesh), // Owned.
	sprites:         Sprite_Cache, // Owned.
	clock_origin_ns: ^Shared_Clock_Origin_Ns, // Strong.
	travel:          Travel,
}

// How many slots the buffer holds, and the buffer.
@(private = "file")
Particle_Overlay_Instance_Slots_Buffer :: struct {
	slot_count: u32,
	buffer:     ^mln_plugin.Vertex_Buffer, // Owned.
}

// The projection variant and the instance count the mesh was made for, and the
// mesh.
@(private = "file")
Particle_Overlay_Instance_Mesh :: struct {
	variant:        mln_plugin.Projection_Variant,
	instance_count: u32,
	mesh:           ^mln_plugin.Mesh, // Owned.
}

particle_overlay_instance_destroy :: proc(instance: ^Particle_Overlay_Instance) {
	mln_plugin.program_destroy(instance.program)
	unit_quad_destroy(&instance.quad)
	if slots_buffer, ok := &instance.slots_buffer.?; ok {
		mln_plugin.vertex_buffer_destroy(slots_buffer.buffer)
	}
	if mesh, ok := &instance.mesh.?; ok {
		mln_plugin.mesh_destroy(mesh.mesh)
	}
	sprite_cache_destroy(&instance.sprites)
	support.arc_release(instance.clock_origin_ns)
	instance^ = {}
}

@(private = "file")
particle_overlay_instance_ensure_mesh :: proc(
	instance: ^Particle_Overlay_Instance,
	res: ^mln_plugin.Resources,
	variant: mln_plugin.Projection_Variant,
	instance_count: u32,
) -> (
	err: mln_plugin.Error,
) {
	made, has_made := &instance.mesh.?
	if has_made && made.variant == variant && made.instance_count == instance_count {
		return nil
	}

	slots_buffer, has_slots_buffer := &instance.slots_buffer.?
	if !has_slots_buffer || slots_buffer.slot_count < instance_count {
		slots := make([]f32, int(instance_count))
		defer delete(slots)
		for &slot, i in slots {
			slot = f32(i)
		}
		vb := mln_plugin.resources_create_vertices(res, slice.to_bytes(slots), len(slots), size_of(f32)) or_return
		if has_slots_buffer {
			mln_plugin.vertex_buffer_destroy(slots_buffer.buffer)
		}
		instance.slots_buffer = Particle_Overlay_Instance_Slots_Buffer{instance_count, vb}
	}
	slots_vb, has_slots_vb := &instance.slots_buffer.?
	if !has_slots_vb {
		return mln_plugin.error_invalid_state("particle slot buffer was not initialized")
	}
	quad_vb := unit_quad_get_or_init(&instance.quad, res) or_return
	quad_ib := mln_plugin.resources_quad_indexes(res) or_return
	defer mln_plugin.index_buffer_destroy(quad_ib)

	vertex_attrs := [?]mln_plugin.Vertex_Attribute{{"corner", .Short2, 0}}
	vertex_bindings := [?]mln_plugin.Vertex_Binding {
		{buffer = quad_vb, stride = size_of([2]i16), attributes = vertex_attrs[:]},
	}
	instance_attrs := [?]mln_plugin.Vertex_Attribute{{"slot", .Float, 0}}
	instance_bindings := [?]mln_plugin.Vertex_Binding {
		{buffer = slots_vb.buffer, stride = size_of(f32), attributes = instance_attrs[:]},
	}
	ranges := [?]mln_plugin.Draw_Range{{index_count = 6, instance_count = instance_count}}

	desc := mln_plugin.Mesh_Desc {
		program            = instance.program,
		projection_variant = variant,
		color_mode         = .Alpha_Blended,
		cull_face_mode     = mln_plugin.CULL_FACE_MODE_DISABLED,
		draw_mode          = mln_plugin.Draw_Mode_Triangles{},
		vertex_bindings    = vertex_bindings[:],
		vertex_count       = len(QUAD_CORNERS),
		instance_bindings  = instance_bindings[:],
		indexes            = quad_ib,
		ranges             = ranges[:],
	}
	mesh := mln_plugin.resources_create_mesh(res, &desc) or_return
	if has_made {
		mln_plugin.mesh_destroy(made.mesh)
	}
	instance.mesh = Particle_Overlay_Instance_Mesh{variant, instance_count, mesh}
	return nil
}

// The type of `Particle_Overlay_Plugin`, which `register` adds. Not written
// after start.
particle_overlay_plugin_type := mln_plugin.Layer_Plugin_Type(
	Particle_Overlay_Plugin,
	Particle_Overlay_Instance,
	struct {},
) {
	instance_type   = &particle_overlay_instance_type,
	desc            = particle_overlay_plugin_desc,
	init            = particle_overlay_plugin_init,
	create_instance = particle_overlay_plugin_create_instance,
	destroy         = particle_overlay_plugin_destroy,
}

@(private = "file")
particle_overlay_plugin_desc :: proc(plugin: ^Particle_Overlay_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = LAYER_TYPE,
		input = .Frame,
		tile_order = .By_Id,
		terrain_mode = .Stands_Hiding_Behind_Ground,
		properties = overlay_properties[:],
		reads_style_images = true,
	}
}

@(private = "file")
particle_overlay_plugin_init :: proc(
	plugin: ^Particle_Overlay_Plugin,
	host: ^mln_plugin.Host,
) -> (
	err: mln_plugin.Error,
) {
	program := create_program(host) or_return
	defer if err != nil {
		mln_plugin.program_destroy(program)
	}
	sprite := mln_plugin.program_texture_slot(program, "sprite_tex") or_return
	ground_depth := mln_plugin.program_texture_slot(program, "ground_depth") or_return
	particle_overlay_plugin_destroy(plugin)
	plugin.shared = Shared {
		program = program,
		slots = {sprite = sprite, ground_depth = ground_depth},
		clock_origin_ns = support.arc_create(Shared_Clock_Origin_Ns{}),
	}
	return nil
}

@(private = "file")
particle_overlay_plugin_create_instance :: proc(
	plugin: ^Particle_Overlay_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Particle_Overlay_Instance,
	err: mln_plugin.Error,
) {
	shared, ok := &plugin.shared.?
	if !ok {
		return {}, mln_plugin.error_invalid_state("ParticleOverlayPlugin::init must run before create_instance")
	}
	cloned := shared_clone(shared)
	return {
			program = cloned.program,
			slots = cloned.slots,
			sprites = sprite_cache_default(),
			clock_origin_ns = cloned.clock_origin_ns,
		},
		nil
}

@(private = "file", rodata)
particle_overlay_instance_type := mln_plugin.Layer_Instance_Type(Particle_Overlay_Instance, struct {}) {
	evaluate = particle_overlay_instance_evaluate,
	prepare  = particle_overlay_instance_prepare,
	destroy  = particle_overlay_instance_destroy,
}

@(private = "file")
particle_overlay_instance_evaluate :: proc(
	instance: ^Particle_Overlay_Instance,
	cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	evaluated := mln_plugin.evaluate_cx_evaluated(cx)
	if !overlay_is_visible(evaluated) {
		return {}
	}
	particle_time := mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_TIME) or_else -1.0
	animated := overlay_has_motion(evaluated) && (!support.is_finite(particle_time) || particle_time < 0.0)
	if animated {
		_, animated = mln_plugin.evaluate_cx_time_point_ns(cx)
	}
	layer_blend := layer_blend_from_index(mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_LAYER_BLEND) or_else 0)
	blends := layer_blend != .Normal
	reads_backdrop := blends && layer_blend != .Screen && layer_blend != .Plus_Lighter
	return {passes = {.Translucent}, needs_repaint = animated, reads_backdrop = reads_backdrop, blends = blends}
}

// The layer is not drawn in a frame in which making its resources fails.
@(private = "file")
particle_overlay_instance_prepare :: proc(
	instance: ^Particle_Overlay_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	draws: ^mln_plugin.Draws,
) {
	evaluated := cx.evaluated
	if !overlay_is_visible(evaluated) {
		return
	}

	frame := cx.frame
	finfo := mln_plugin.frame_info(frame)
	vinfo := mln_plugin.view_info(mln_plugin.frame_view(frame))
	elapsed_ns: Maybe(i64)
	if ns, ok := finfo.time_point_ns.?; ok {
		origin := clock_origin_ns_get_or_init(instance.clock_origin_ns, ns)
		elapsed_ns = intrinsics.saturating_sub(ns, origin)
	}
	props := overlay_props_read(evaluated)
	rates := rates_make(&props)

	ratio := f64(support.max_num(finfo.pixel_ratio, 1e-6))
	viewport_w := f64(finfo.width) / ratio
	viewport_h := f64(finfo.height) / ratio
	target_count := target_count_for_viewport(props.density, viewport_w, viewport_h, vinfo.camera_to_center_distance)
	instance_count := quantized_instance_count(target_count)
	if instance_count == 0 {
		return
	}

	image_name := mln_plugin.evaluated_layer_paint_str(evaluated, SLOT_IMAGE) or_else ""
	sprite, has_sprite, sprite_err := sprite_cache_resolve(&instance.sprites, cx, image_name)
	if sprite_err != nil || !has_sprite {
		return
	}
	defer sprite_binding_destroy(&sprite)

	variant := cx.projection_variant
	ground_depth := mln_plugin.frame_ground_depth_texture(frame)
	defer mln_plugin.texture_destroy(ground_depth)
	res := mln_plugin.prepare_cx_resources(cx)
	if particle_overlay_instance_ensure_mesh(instance, res, variant, instance_count) != nil {
		return
	}
	made, has_made := &instance.mesh.?
	if !has_made {
		return
	}
	mesh := made.mesh
	_ = mln_plugin.mesh_set_texture(mesh, res, instance.slots.sprite, sprite.texture)
	_ = mln_plugin.mesh_set_texture(mesh, res, instance.slots.ground_depth, ground_depth)

	basis, lattice := overlay_camera_state(frame)
	totals := travel_advance(
		&instance.travel,
		rates,
		sim_time_make(props.fixed_time_s, elapsed_ns),
		f64(lattice.eye[3]),
	)
	projection, projection_err := mln_plugin.frame_tile_projection(frame, basis.center_tile, {translate_anchor = .Map})
	if projection_err != nil {
		return
	}
	screen := [4]f32 {
		finfo.pixels_to_gl_units[0],
		finfo.pixels_to_gl_units[1],
		f32(vinfo.camera_to_center_distance),
		finfo.pixel_ratio,
	}
	ubo := particle_overlay_ubo_build(&basis, &lattice, screen, target_count, &props, &totals, &sprite)

	main_group := mln_plugin.draws_main(draws)
	if props.layer_blend != .Normal {
		_ = mln_plugin.draw_group_set_composite(main_group, {opacity = 1.0, blend = props.layer_blend})
	}
	_ = mln_plugin.draw_group_set_block(main_group, instance.program, "props", mem.ptr_to_bytes(&ubo))
	_ = mln_plugin.draw_group_push_at(main_group, mesh, basis.center_tile, &projection, {}, nil)
}
