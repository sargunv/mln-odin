package mln_plugins_location_puck

import "core:math/linalg"
import "core:mem"
import "core:slice"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The style layer type name for `Location_Puck_Plugin`.
LAYER_TYPE :: "org.maplibre.mlnrs.plugin.location-puck"

@(private)
SLOT_POSITION :: u32(0)
@(private)
SLOT_BEARING :: u32(1)
@(private)
SLOT_BEARING_VISIBLE :: u32(2)
@(private)
SLOT_BEARING_RADIUS :: u32(3)
@(private)
SLOT_BEARING_COLOR :: u32(4)
@(private)
SLOT_BEARING_IMAGE :: u32(5)
@(private)
SLOT_BEARING_IMAGE_SIZE :: u32(6)
@(private)
SLOT_BEARING_ACCURACY :: u32(7)
@(private)
SLOT_BEARING_ACCURACY_RADIUS :: u32(8)
@(private)
SLOT_BEARING_ACCURACY_COLOR :: u32(9)
@(private)
SLOT_ACCURACY_RADIUS :: u32(10)
@(private)
SLOT_ACCURACY_COLOR :: u32(11)
@(private)
SLOT_ACCURACY_BORDER_WIDTH :: u32(12)
@(private)
SLOT_ACCURACY_BORDER_COLOR :: u32(13)
@(private)
SLOT_RADIUS :: u32(14)
@(private)
SLOT_COLOR :: u32(15)
@(private)
SLOT_BORDER_WIDTH :: u32(16)
@(private)
SLOT_BORDER_COLOR :: u32(17)
@(private)
SLOT_IMAGE :: u32(18)
@(private)
SLOT_IMAGE_SIZE :: u32(19)
@(private)
SLOT_IMAGE_PITCH_ALIGNMENT :: u32(20)
@(private)
SLOT_SHADOW_RADIUS :: u32(21)
@(private)
SLOT_SHADOW_COLOR :: u32(22)
@(private)
SLOT_PERSPECTIVE_COMPENSATION :: u32(23)
@(private)
SLOT_TILT_DISPLACEMENT :: u32(24)

@(private = "file", require_results)
blue :: proc "contextless" (alpha: f32) -> mln_plugin.Color {
	return {f32(43.0) / f32(255.0), f32(138.0) / f32(255.0), f32(240.0) / f32(255.0), alpha}
}

// Each entry is what `mln_plugin.property_desc_paint` returns for it, written
// out: `transitions` is true for floats, colors, locations and rotations, and
// false for bools, strings and enums. Not written after start.
@(private = "file")
puck_properties := [?]mln_plugin.Property_Desc {
	{name = "puck-position", scope = .Paint, default = mln_plugin.Lat_Lng{0.0, 0.0}, transitions = true},
	{
		name = "puck-bearing",
		scope = .Paint,
		default = mln_plugin.Property_Default_Rotation_Degrees(0.0),
		transitions = true,
	},
	{name = "puck-bearing-visible", scope = .Paint, default = false},
	{
		name = "puck-bearing-radius",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(18.0),
		transitions = true,
	},
	{name = "puck-bearing-color", scope = .Paint, default = mln_plugin.COLOR_WHITE, transitions = true},
	{name = "puck-bearing-image", scope = .Paint, default = ""},
	{
		name = "puck-bearing-image-size",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(1.0),
		transitions = true,
	},
	{
		name = "puck-bearing-accuracy",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{
		name = "puck-bearing-accuracy-radius",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(64.0),
		transitions = true,
	},
	{name = "puck-bearing-accuracy-color", scope = .Paint, default = blue(0.3), transitions = true},
	{
		name = "puck-accuracy-radius",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{name = "puck-accuracy-color", scope = .Paint, default = blue(0.15), transitions = true},
	{
		name = "puck-accuracy-border-width",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{name = "puck-accuracy-border-color", scope = .Paint, default = blue(0.4), transitions = true},
	{name = "puck-radius", scope = .Paint, default = mln_plugin.Property_Default_Float(8.0), transitions = true},
	{name = "puck-color", scope = .Paint, default = blue(1.0), transitions = true},
	{name = "puck-border-width", scope = .Paint, default = mln_plugin.Property_Default_Float(2.0), transitions = true},
	{name = "puck-border-color", scope = .Paint, default = mln_plugin.COLOR_WHITE, transitions = true},
	{name = "puck-image", scope = .Paint, default = ""},
	{name = "puck-image-size", scope = .Paint, default = mln_plugin.Property_Default_Float(1.0), transitions = true},
	{
		name = "puck-image-pitch-alignment",
		scope = .Paint,
		default = mln_plugin.Property_Default_Enum{variants = []string{"viewport", "map"}},
	},
	{
		name = "puck-shadow-radius",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{name = "puck-shadow-color", scope = .Paint, default = mln_plugin.Color{0.0, 0.0, 0.0, 0.25}, transitions = true},
	{
		name = "puck-perspective-compensation",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(0.85),
		transitions = true,
	},
	{
		name = "puck-tilt-displacement",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
}

// What every layer of one registration shares. Free with `shared_destroy`.
@(private = "file")
Shared :: struct {
	program:           ^mln_plugin.Program, // Strong.
	sprite_slot:       mln_plugin.Texture_Slot,
	ground_depth_slot: mln_plugin.Texture_Slot,
}

// Shares the program. Free with `shared_destroy`.
@(private = "file", require_results)
shared_clone :: proc(shared: ^Shared) -> Shared {
	return {
		program = mln_plugin.program_clone(shared.program),
		sprite_slot = shared.sprite_slot,
		ground_depth_slot = shared.ground_depth_slot,
	}
}

@(private = "file")
shared_destroy :: proc(shared: ^Shared) {
	mln_plugin.program_destroy(shared.program)
	shared^ = {}
}

// Layer plugin for `org.maplibre.mlnrs.plugin.location-puck`, which `register`
// adds. The zero value is ready to add. Free with
// `location_puck_plugin_destroy`.
Location_Puck_Plugin :: struct {
	// Set by `Layer_Plugin_Type.init`.
	shared: Maybe(Shared), // Owned.
}

location_puck_plugin_destroy :: proc(plugin: ^Location_Puck_Plugin) {
	if shared, ok := &plugin.shared.?; ok {
		shared_destroy(shared)
	}
	plugin^ = {}
}

// Half the cell count along each axis of the subdivided globe grid. An even
// total cell count (`2 * GLOBE_GRID_HALF`) places `(0, 0)` on an exact surface
// vertex shared by every part. Matches `PUCK_GRID_HALF` in the shaders.
@(private = "file")
GLOBE_GRID_HALF :: i16(8)

@(private = "file", require_results)
is_globe_variant :: proc(variant: mln_plugin.Projection_Variant) -> bool {
	return variant == .Globe || variant == .Globe_Standing
}

// The caller frees both lists with `delete`; they come from `allocator`.
@(private = "file", require_results)
grid_geometry :: proc(
	globe: bool,
	allocator := context.allocator,
) -> (
	vertices: [dynamic][2]i16,
	indexes: [dynamic]u16,
) {
	if !globe {
		vertices = make([dynamic][2]i16, 0, 4, allocator)
		append(&vertices, [2]i16{-1, -1}, [2]i16{1, -1}, [2]i16{-1, 1}, [2]i16{1, 1})
		indexes = make([dynamic]u16, 0, 6, allocator)
		append(&indexes, 0, 1, 2, 1, 2, 3)
		return vertices, indexes
	}
	cells := int(GLOBE_GRID_HALF) * 2
	stride := cells + 1
	vertices = make([dynamic][2]i16, 0, stride * stride, allocator)
	for iy in -GLOBE_GRID_HALF ..= GLOBE_GRID_HALF {
		for ix in -GLOBE_GRID_HALF ..= GLOBE_GRID_HALF {
			append(&vertices, [2]i16{ix, iy})
		}
	}
	indexes = make([dynamic]u16, 0, cells * cells * 6, allocator)
	for row in 0 ..< cells {
		for col in 0 ..< cells {
			tl := u16(row * stride + col)
			tr := tl + 1
			bl := u16((row + 1) * stride + col)
			br := bl + 1
			append(&indexes, tl, tr, bl, tr, bl, br)
		}
	}
	return vertices, indexes
}

// The meshes a layer draws its parts with, one for each texture, and the quad's
// vertices and indexes, which they share. Empty is the zero value. Free with
// `quad_meshes_destroy`.
@(private = "file")
Quad_Meshes :: struct {
	variant:      Maybe(mln_plugin.Projection_Variant),
	vertices:     ^mln_plugin.Vertex_Buffer, // Owned.
	indexes:      ^mln_plugin.Index_Buffer, // Owned.
	vertex_count: int,
	index_count:  u32,
	meshes:       [Mesh_Slot]^mln_plugin.Mesh, // Owned.
}

@(private = "file")
quad_meshes_destroy :: proc(quads: ^Quad_Meshes) {
	quad_meshes_drop_buffers(quads)
	for slot in Mesh_Slot {
		quad_meshes_drop_slot(quads, slot)
	}
	quads^ = {}
}

@(private = "file")
quad_meshes_drop_buffers :: proc(self: ^Quad_Meshes) {
	mln_plugin.vertex_buffer_destroy(self.vertices)
	self.vertices = nil
	mln_plugin.index_buffer_destroy(self.indexes)
	self.indexes = nil
}

@(private = "file")
quad_meshes_prepare_variant :: proc(self: ^Quad_Meshes, variant: mln_plugin.Projection_Variant) {
	if self.variant == variant {
		return
	}
	if prev, ok := self.variant.?; ok && is_globe_variant(prev) != is_globe_variant(variant) {
		quad_meshes_drop_buffers(self)
	}
	self.variant = variant
	for slot in Mesh_Slot {
		quad_meshes_drop_slot(self, slot)
	}
}

// `ground_depth` is nil for a frame without ground.
@(private = "file")
quad_meshes_ensure_slot :: proc(
	self: ^Quad_Meshes,
	res: ^mln_plugin.Resources,
	shared: ^Shared,
	variant: mln_plugin.Projection_Variant,
	slot: Mesh_Slot,
	sprite: ^mln_plugin.Texture,
	ground_depth: ^mln_plugin.Texture,
) -> (
	err: mln_plugin.Error,
) {
	if self.meshes[slot] == nil {
		if self.vertices == nil || self.indexes == nil {
			verts, idxs := grid_geometry(is_globe_variant(variant), context.temp_allocator)
			self.vertex_count = len(verts)
			index_count, ok := support.try_int_cast(u32, len(idxs))
			if !ok {
				return mln_plugin.error_invalid_state("location-puck index count overflow")
			}
			self.index_count = index_count
			new_vertices := mln_plugin.resources_create_vertices(
				res,
				slice.to_bytes(verts[:]),
				len(verts),
				size_of([2]i16),
			) or_return
			mln_plugin.vertex_buffer_destroy(self.vertices)
			self.vertices = new_vertices
			new_indexes := mln_plugin.resources_create_indexes(res, idxs[:]) or_return
			mln_plugin.index_buffer_destroy(self.indexes)
			self.indexes = new_indexes
		}
		attrs := [?]mln_plugin.Vertex_Attribute{{"pos", .Short2, 0}}
		bindings := [?]mln_plugin.Vertex_Binding {
			{buffer = self.vertices, stride = size_of([2]i16), attributes = attrs[:]},
		}
		ranges := [?]mln_plugin.Draw_Range{mln_plugin.draw_range_indexes(self.index_count)}
		desc := mln_plugin.Mesh_Desc {
			program            = shared.program,
			projection_variant = variant,
			color_mode         = .Alpha_Blended,
			cull_face_mode     = mln_plugin.CULL_FACE_MODE_DISABLED,
			draw_mode          = mln_plugin.Draw_Mode_Triangles{},
			vertex_bindings    = bindings[:],
			vertex_count       = self.vertex_count,
			indexes            = self.indexes,
			ranges             = ranges[:],
		}
		self.meshes[slot] = mln_plugin.resources_create_mesh(res, &desc) or_return
	}
	if mesh := self.meshes[slot]; mesh != nil {
		mln_plugin.mesh_set_texture(mesh, res, shared.sprite_slot, sprite) or_return
		mln_plugin.mesh_set_texture(mesh, res, shared.ground_depth_slot, ground_depth) or_return
	}
	return nil
}

@(private = "file")
quad_meshes_drop_slot :: proc(self: ^Quad_Meshes, slot: Mesh_Slot) {
	mln_plugin.mesh_destroy(self.meshes[slot])
	self.meshes[slot] = nil
}

@(private = "file")
quad_meshes_drop_image_slots :: proc(self: ^Quad_Meshes) {
	quad_meshes_drop_slot(self, .Bearing_Image)
	quad_meshes_drop_slot(self, .Puck_Image)
}

// Per-layer render-thread instance for `Location_Puck_Plugin`. Free with
// `location_puck_instance_destroy`.
Location_Puck_Instance :: struct {
	shared:  Shared, // Owned.
	quads:   Quad_Meshes, // Owned.
	sprites: Sprite_Cache, // Owned.
}

location_puck_instance_destroy :: proc(instance: ^Location_Puck_Instance) {
	shared_destroy(&instance.shared)
	quad_meshes_destroy(&instance.quads)
	sprite_cache_destroy(&instance.sprites)
	instance^ = {}
}

// The type of `Location_Puck_Plugin`, which `register` adds. Not written after
// start.
location_puck_plugin_type := mln_plugin.Layer_Plugin_Type(Location_Puck_Plugin, Location_Puck_Instance, struct {}) {
	instance_type   = &location_puck_instance_type,
	desc            = location_puck_plugin_desc,
	init            = location_puck_plugin_init,
	create_instance = location_puck_plugin_create_instance,
	destroy         = location_puck_plugin_destroy,
}

@(private = "file")
location_puck_plugin_desc :: proc(plugin: ^Location_Puck_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = LAYER_TYPE,
		input = .Frame,
		tile_order = .By_Id,
		terrain_mode = .Stands_Hiding_Behind_Ground,
		properties = puck_properties[:],
		reads_style_images = true,
	}
}

@(private = "file")
location_puck_plugin_init :: proc(plugin: ^Location_Puck_Plugin, host: ^mln_plugin.Host) -> (err: mln_plugin.Error) {
	program := create_program(host) or_return
	defer if err != nil {
		mln_plugin.program_destroy(program)
	}
	sprite_slot := mln_plugin.program_texture_slot(program, "sprite_tex") or_return
	ground_depth_slot := mln_plugin.program_texture_slot(program, "ground_depth") or_return
	if old, ok := &plugin.shared.?; ok {
		shared_destroy(old)
	}
	plugin.shared = Shared{program, sprite_slot, ground_depth_slot}
	return nil
}

@(private = "file")
location_puck_plugin_create_instance :: proc(
	plugin: ^Location_Puck_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Location_Puck_Instance,
	err: mln_plugin.Error,
) {
	shared, ok := &plugin.shared.?
	if !ok {
		return {}, mln_plugin.error_invalid_state("LocationPuckPlugin::init must run before create_instance")
	}
	return {shared = shared_clone(shared), sprites = sprite_cache_default()}, nil
}

@(private = "file", rodata)
location_puck_instance_type := mln_plugin.Layer_Instance_Type(Location_Puck_Instance, struct {}) {
	evaluate  = location_puck_instance_evaluate,
	prepare   = location_puck_instance_prepare,
	hit_frame = location_puck_instance_hit_frame,
	destroy   = location_puck_instance_destroy,
}

@(private = "file")
location_puck_instance_evaluate :: proc(
	instance: ^Location_Puck_Instance,
	cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	if has_visible_parts(mln_plugin.evaluate_cx_evaluated(cx)) {
		return {passes = {.Translucent}}
	}
	sprite_cache_clear_images(&instance.sprites)
	quad_meshes_drop_image_slots(&instance.quads)
	return {}
}

// A part whose mesh or draw fails is not drawn.
@(private = "file")
location_puck_instance_prepare :: proc(
	instance: ^Location_Puck_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	draws: ^mln_plugin.Draws,
) {
	evaluated := cx.evaluated
	puck_name := mln_plugin.evaluated_layer_paint_str(evaluated, SLOT_IMAGE) or_else ""
	bearing_visible := mln_plugin.evaluated_layer_paint_bool(evaluated, SLOT_BEARING_VISIBLE) or_else false
	bearing_name := ""
	if bearing_visible {
		bearing_name = mln_plugin.evaluated_layer_paint_str(evaluated, SLOT_BEARING_IMAGE) or_else ""
	}

	puck_image, has_puck_image := sprite_cache_resolve(&instance.sprites, cx, .Puck, puck_name)
	defer resolved_image_destroy(&puck_image)
	bearing_image, has_bearing_image := sprite_cache_resolve(&instance.sprites, cx, .Bearing, bearing_name)
	defer resolved_image_destroy(&bearing_image)
	images: Image_Inputs
	if has_puck_image {
		images.puck = puck_image.meta
	}
	if has_bearing_image {
		images.bearing = bearing_image.meta
	}
	part_list := parts(evaluated, images, context.temp_allocator)
	uses: bit_set[Mesh_Slot]
	for &part in part_list {
		uses += {part.mesh}
	}
	if .Bearing_Image not_in uses {
		quad_meshes_drop_slot(&instance.quads, .Bearing_Image)
	}
	if .Puck_Image not_in uses {
		quad_meshes_drop_slot(&instance.quads, .Puck_Image)
	}
	if len(part_list) == 0 {
		return
	}

	frame := cx.frame
	frame_info := mln_plugin.frame_info(frame)
	view := mln_plugin.frame_view(frame)
	variant := cx.projection_variant
	depth := mln_plugin.frame_ground_depth_texture(frame)
	defer mln_plugin.texture_destroy(depth)

	fallback: ^mln_plugin.Texture
	defer mln_plugin.texture_destroy(fallback)
	if .Procedural in uses {
		tex, err := sprite_cache_fallback(&instance.sprites, cx)
		if err != nil {
			return
		}
		fallback = tex
	}

	quad_meshes_prepare_variant(&instance.quads, variant)
	res := mln_plugin.prepare_cx_resources(cx)
	if .Procedural in uses {
		_ = quad_meshes_ensure_slot(&instance.quads, res, &instance.shared, variant, .Procedural, fallback, depth)
	}
	if .Bearing_Image in uses && has_bearing_image {
		_ = quad_meshes_ensure_slot(
			&instance.quads,
			res,
			&instance.shared,
			variant,
			.Bearing_Image,
			bearing_image.texture,
			depth,
		)
	}
	if .Puck_Image in uses && has_puck_image {
		_ = quad_meshes_ensure_slot(
			&instance.quads,
			res,
			&instance.shared,
			variant,
			.Puck_Image,
			puck_image.texture,
			depth,
		)
	}

	position := mln_plugin.evaluated_layer_paint_lat_lng(evaluated, SLOT_POSITION) or_else {}
	Ground_Source :: struct {
		frame:      ^mln_plugin.Frame,
		has_ground: bool,
	}
	main := mln_plugin.draws_main(draws)
	anchor_list := anchors(
		view,
		position,
		proc(tile: mln_plugin.Draw_Tile_Id, point: [2]f64, ground: Ground_Source) -> f64 {
			if !ground.has_ground {
				return 0.0
			}
			return f64(mln_plugin.frame_ground_height(ground.frame, tile, f32(point[0]), f32(point[1])))
		},
		Ground_Source{frame, frame_info.has_ground},
		context.temp_allocator,
	)
	for &anchor in anchor_list {
		projection := mln_plugin.frame_tile_projection(frame, anchor.tile, {translate_anchor = .Map}) or_continue
		at := ground_make(evaluated, view, &anchor)
		for &part, order in part_list {
			quad := instance.quads.meshes[part.mesh]
			if quad == nil {
				continue
			}
			draw_ubo := ground_draw(&at, &part, frame_info.pixel_ratio, frame_info.pixels_to_gl_units)
			_ = mln_plugin.draw_group_push_at(
				main,
				quad,
				anchor.tile,
				&projection,
				{order = i64(order)},
				{mem.ptr_to_bytes(&draw_ubo)},
			)
		}
	}
}

@(private = "file")
location_puck_instance_hit_frame :: proc(instance: ^Location_Puck_Instance, cx: ^mln_plugin.Frame_Query_Cx) {
	evaluated := mln_plugin.frame_query_cx_evaluated(cx)
	view := mln_plugin.frame_query_cx_view(cx)
	position := mln_plugin.evaluated_layer_paint_lat_lng(evaluated, SLOT_POSITION) or_else {}
	query := mln_plugin.frame_query_cx_geometry(cx)
	geometry := make([][2]f32, len(query), context.temp_allocator)
	for p, i in query {
		geometry[i] = ([2]f32)(p)
	}
	has_ground := mln_plugin.frame_query_cx_has_ground(cx)
	Ground_Source :: struct {
		cx:         ^mln_plugin.Frame_Query_Cx,
		has_ground: bool,
	}
	images := Image_Inputs {
		puck    = sprite_cache_cached_meta(
			&instance.sprites,
			.Puck,
			mln_plugin.evaluated_layer_paint_str(evaluated, SLOT_IMAGE) or_else "",
		),
		bearing = sprite_cache_cached_meta(
			&instance.sprites,
			.Bearing,
			mln_plugin.evaluated_layer_paint_str(evaluated, SLOT_BEARING_IMAGE) or_else "",
		),
	}
	part_list := parts(evaluated, images, context.temp_allocator)
	anchor_list := anchors(
		view,
		position,
		proc(tile: mln_plugin.Draw_Tile_Id, point: [2]f64, ground: Ground_Source) -> f64 {
			if !ground.has_ground {
				return 0.0
			}
			return f64(mln_plugin.frame_query_cx_ground_height(ground.cx, tile, f32(point[0]), f32(point[1])))
		},
		Ground_Source{cx, has_ground},
		context.temp_allocator,
	)
	for &anchor in anchor_list {
		ground := ground_make(evaluated, view, &anchor)
		meets := false
		for &part in part_list {
			if part.hit && part_meets(&ground, &part, view, &anchor, geometry) {
				meets = true
				break
			}
		}
		if !meets {
			continue
		}
		if !has_ground ||
		   mln_plugin.frame_query_cx_ground_visibility(
			   cx,
			   anchor.tile,
			   anchor.point[0],
			   anchor.point[1],
			   anchor.height,
		   ) >=
			   0.5 {
			_ = mln_plugin.frame_query_cx_push_point_feature(cx, position)
			return
		}
	}
}

// Whether `part`, as it draws around `anchor` on `view`'s screen, meets the
// query's `geometry`.
@(private = "file", require_results)
part_meets :: proc(ground: ^Ground, part: ^Part, view: ^mln_plugin.View, anchor: ^Anchor, geometry: [][2]f32) -> bool {
	if part.orientation == .Billboard {
		c := to_screen(view, anchor.tile, ground_center(ground, part.place), anchor.height) or_return
		half := ground_billboard_half_px(ground, part)
		screen_outline := [?][2]f32 {
			{f32(c.x - half.x), f32(c.y - half.y)},
			{f32(c.x + half.x), f32(c.y - half.y)},
			{f32(c.x + half.x), f32(c.y + half.y)},
			{f32(c.x - half.x), f32(c.y + half.y)},
		}
		return polygons_intersect(geometry, screen_outline[:])
	}
	Drawn :: struct {
		ground: ^Ground,
		part:   ^Part,
		view:   ^mln_plugin.View,
		anchor: ^Anchor,
	}
	outline := part_outline(part, context.temp_allocator)
	if mln_plugin.view_info(view).is_globe {
		outline = subdivide_ring(outline, 4, context.temp_allocator)
	}
	visible := visible_outline(outline, proc(unit_pt: [2]f64, drawn: Drawn) -> (at: [2]f32, ok: bool) {
			tile_pt := ground_part_point(drawn.ground, drawn.part, mln_plugin.Tile_Id(drawn.anchor.tile), unit_pt)
			s := to_screen(drawn.view, drawn.anchor.tile, tile_pt, drawn.anchor.height) or_return
			return ([2]f32)(s), true
		}, Drawn{ground, part, view, anchor}, context.temp_allocator)
	return polygons_intersect(geometry, visible)
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
subdivide_ring :: proc(ring: [][2]f64, steps: int, allocator := context.allocator) -> [][2]f64 {
	out := make([dynamic][2]f64, 0, len(ring) * steps, allocator)
	for a, i in ring {
		b := ring[(i + 1) % len(ring)]
		for step in 0 ..< steps {
			t := f64(step) / f64(steps)
			append(&out, a + (b - a) * t)
		}
	}
	return out[:]
}

// `screen(point, data)` is false where a point is hidden.
@(private = "file", require_results)
bisect_horizon :: proc(
	from: [2]f64,
	from_screen: [2]f32,
	to: [2]f64,
	screen: proc(point: [2]f64, data: $D) -> (at: [2]f32, ok: bool),
	data: D,
) -> [2]f32 {
	last, shown, hidden := from_screen, f64(0.0), f64(1.0)
	for _ in 0 ..< 16 {
		mid := support.midpoint(shown, hidden)
		if point, ok := screen(from + (to - from) * mid, data); ok {
			last, shown = point, mid
		} else {
			hidden = mid
		}
	}
	return last
}

// The part of `ring` that shows on the screen; `screen(point, data)` is false where
// a point is hidden.
//
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
visible_outline :: proc(
	ring: [][2]f64,
	screen: proc(point: [2]f64, data: $D) -> (at: [2]f32, ok: bool),
	data: D,
	allocator := context.allocator,
) -> [][2]f32 {
	outline := make([dynamic][2]f32, allocator)
	if len(ring) == 0 {
		return outline[:]
	}
	shown := make([]Maybe([2]f32), len(ring), context.temp_allocator)
	for p, i in ring {
		if at, ok := screen(p, data); ok {
			shown[i] = at
		}
	}
	sum: [2]f64
	for p in ring {
		sum += p
	}
	// Where the hidden edges are looked for from, and where that shows.
	origin := sum / f64(len(ring))
	po, has_seed := screen(origin, data)
	if !has_seed {
		vis_sum: [2]f64
		count := 0
		for p, i in ring {
			if shown[i] != nil {
				vis_sum += p
				count += 1
			}
		}
		if count > 0 {
			origin = vis_sum / f64(count)
			po, has_seed = screen(origin, data)
		}
	}

	reserve(&outline, len(ring))
	for i in 0 ..< len(ring) {
		j := (i + 1) % len(ring)
		a, b := ring[i], ring[j]
		pa, a_shown := shown[i].?
		pb, b_shown := shown[j].?
		if a_shown {
			append(&outline, pa)
		} else if has_seed {
			append(&outline, bisect_horizon(origin, po, a, screen, data))
		}
		if a_shown && !b_shown {
			append(&outline, bisect_horizon(a, pa, b, screen, data))
		} else if !a_shown && b_shown {
			append(&outline, bisect_horizon(b, pb, a, screen, data))
		}
	}
	return outline[:]
}

@(private, require_results)
polygons_intersect :: proc(a, b: [][2]f32) -> bool {
	if len(a) == 0 || len(b) == 0 {
		return false
	}
	for p in a {
		if ring_contains(b, p) {
			return true
		}
	}
	for p in b {
		if ring_contains(a, p) {
			return true
		}
	}
	return rings_cross(a, b)
}

@(private = "file", require_results)
ring_contains :: proc(ring: [][2]f32, p: [2]f32) -> bool {
	inside := false
	j := max(len(ring) - 1, 0)
	for pi, i in ring {
		pj := ring[j]
		if ((pi.y > p.y) != (pj.y > p.y)) && (p.x < (pj.x - pi.x) * (p.y - pi.y) / (pj.y - pi.y) + pi.x) {
			inside = !inside
		}
		j = i
	}
	return inside
}

@(private = "file", require_results)
rings_cross :: proc(a, b: [][2]f32) -> bool {
	for i in 0 ..< len(a) {
		a0, a1 := a[i], a[(i + 1) % len(a)]
		for j in 0 ..< len(b) {
			b0, b1 := b[j], b[(j + 1) % len(b)]
			if segments_intersect(a0, a1, b0, b1) {
				return true
			}
		}
	}
	return false
}

@(private = "file", require_results)
segments_intersect :: proc(a0, a1, b0, b1: [2]f32) -> bool {
	r := a1 - a0
	s := b1 - b0
	denom := linalg.cross(r, s)
	if denom == 0.0 {
		return false
	}
	qp := b0 - a0
	t := linalg.cross(qp, s) / denom
	u := linalg.cross(qp, r) / denom
	return 0.0 <= t && t <= 1.0 && 0.0 <= u && u <= 1.0
}
