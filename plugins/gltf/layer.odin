package mln_plugins_gltf

import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import glam "mln:third_party/glam"

// The style layer type name for `Gltf_Plugin`.
LAYER_TYPE :: "org.maplibre.mlnrs.plugin.gltf"

// Depth offset for the translucent depth pre-pass fallback (`16` steps of a
// 24-bit depth buffer, matching `fill-extrusion`).
@(private = "file")
DEPTH_PASS_SETBACK :: f32(1.0) / f32(1 << 20)

@(private = "file")
LAYOUT_MODEL_URL :: u32(0)

@(private = "file")
SLOT_HEADING :: u32(0)
@(private = "file")
SLOT_PITCH :: u32(1)
@(private = "file")
SLOT_ROLL :: u32(2)
@(private = "file")
SLOT_SCALE :: u32(3)
@(private = "file")
SLOT_SCALE_MODE :: u32(4)
@(private = "file")
SLOT_ALTITUDE :: u32(5)
@(private = "file")
SLOT_COLOR :: u32(6)
@(private = "file")
SLOT_OPACITY :: u32(7)
@(private = "file")
SLOT_OCCLUSION :: u32(8)
@(private = "file")
SLOT_MATERIAL_COLORS :: u32(9)

@(private = "file")
SCALE_MODES :: []string{"meters", "viewport"}

// The value type and per-entry fallback of `model-material-colors`, which
// its descriptor points at.
@(private = "file", rodata)
material_color_default: mln_plugin.Property_Default = mln_plugin.COLOR_NONE

// Each entry is what `mln_plugin.property_desc_resource`,
// `property_desc_paint_data_driven` or `property_desc_paint` returns for it,
// written out (`transitions` is what
// `mln_plugin.property_default_default_transitions` answers: true for floats,
// colors, rotations and a map of them, false for enums and booleans). Not
// written after start.
@(private = "file")
gltf_properties := [?]mln_plugin.Property_Desc {
	{
		name = "model-url",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Resource{usage = {.Draw}, kind = 0},
	},
	{
		name = "model-heading",
		scope = .Paint,
		data_driven = true,
		attribute_name = "heading",
		default = mln_plugin.Property_Default_Rotation_Degrees(0.0),
		transitions = true,
	},
	{
		name = "model-pitch",
		scope = .Paint,
		data_driven = true,
		attribute_name = "pitch",
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{
		name = "model-roll",
		scope = .Paint,
		data_driven = true,
		attribute_name = "roll",
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{
		name = "model-scale",
		scope = .Paint,
		data_driven = true,
		attribute_name = "scale",
		default = mln_plugin.Property_Default_Float(1.0),
		transitions = true,
	},
	{name = "model-scale-mode", scope = .Paint, default = mln_plugin.Property_Default_Enum{variants = SCALE_MODES}},
	{
		name = "model-altitude",
		scope = .Paint,
		data_driven = true,
		attribute_name = "altitude",
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{
		name = "model-color",
		scope = .Paint,
		data_driven = true,
		attribute_name = "color",
		default = mln_plugin.COLOR_WHITE,
		transitions = true,
	},
	{name = "model-opacity", scope = .Paint, default = mln_plugin.Property_Default_Float(1.0), transitions = true},
	{name = "model-occlusion", scope = .Paint, default = true},
	{
		name = "model-material-colors",
		scope = .Paint,
		data_driven = true,
		attribute_name = "material_color",
		default = &material_color_default,
		transitions = true,
	},
}

// Layer plugin for `org.maplibre.mlnrs.plugin.gltf`, which `register` adds. The
// zero value is ready to add.
Gltf_Plugin :: struct {
	programs: Maybe(Gltf_Programs), // Owned; nil until `init`.
}

// Destroys the programs.
gltf_plugin_destroy :: proc(plugin: ^Gltf_Plugin) {
	if programs, ok := &plugin.programs.?; ok {
		gltf_programs_destroy(programs)
	}
	plugin^ = {}
}

// Render-mode key capturing state baked into each tile `mln_plugin.Mesh`.
@(private = "file")
Render_Mode :: struct {
	occlusion:         bool,
	use_composite:     bool,
	use_depth_prepass: bool,
}

@(private = "file")
render_mode_of :: proc(evaluated: ^mln_plugin.Evaluated_Layer, composites_with_frame_depth: bool) -> Render_Mode {
	opacity := support.clamp_nan(mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_OPACITY) or_else 1.0, 0.0, 1.0)
	occlusion := mln_plugin.evaluated_layer_paint_bool(evaluated, SLOT_OCCLUSION) or_else true
	translucent := opacity < 1.0
	use_composite := occlusion && translucent && composites_with_frame_depth
	use_depth_prepass := occlusion && translucent && !use_composite
	return {occlusion = occlusion, use_composite = use_composite, use_depth_prepass = use_depth_prepass}
}

// Uploaded GPU buffers and textures shared by every tile and feature
// referencing a loaded `.glb` `mln_plugin.Resource_Id`.
@(private = "file")
Cached_Model :: struct {
	weak:           mln_plugin.Weak_Resource, // Owned.
	vertices:       ^mln_plugin.Vertex_Buffer, // Owned.
	vertex_count:   int,
	indices:        ^mln_plugin.Index_Buffer, // Owned.
	textures:       [dynamic]^mln_plugin.Texture, // Owned.
	primitives:     [dynamic]Decoded_Primitive, // Owned.
	material_names: [dynamic]string, // Owned: the array and, from its allocator, each name.
}

@(private = "file")
model_textures_destroy :: proc(textures: ^[dynamic]^mln_plugin.Texture) {
	for &texture in textures {
		mln_plugin.texture_destroy(texture)
	}
	delete(textures^)
	textures^ = {}
}

@(private = "file")
cached_model_destroy :: proc(self: ^Cached_Model) {
	mln_plugin.weak_resource_destroy(&self.weak)
	mln_plugin.vertex_buffer_destroy(self.vertices)
	mln_plugin.index_buffer_destroy(self.indices)
	model_textures_destroy(&self.textures)
	delete(self.primitives)
	for name in self.material_names {
		delete(name, self.material_names.allocator)
	}
	delete(self.material_names)
	self^ = {}
}

// Removes and destroys the cache's models, or with `dead_only` those whose
// resource no tile or layer holds anymore, in the order of their ids.
@(private = "file")
model_cache_drop :: proc(cache: ^map[mln_plugin.Resource_Id]Cached_Model, dead_only: bool) {
	if len(cache) == 0 {
		return
	}
	ids := make([dynamic]mln_plugin.Resource_Id, 0, len(cache), context.temp_allocator)
	for id in cache {
		append(&ids, id)
	}
	slice.sort(ids[:])
	for id in ids {
		entry := (&cache[id]) or_continue
		if dead_only && mln_plugin.weak_resource_is_alive(&entry.weak) {
			continue
		}
		cached_model_destroy(entry)
		delete_key(cache, id)
	}
}

// One instanced draw (and optional depth pre-pass and shadow-caster draws)
// for a primitive of a model placed in a tile.
@(private = "file")
Tile_Draw :: struct {
	mesh:                  ^mln_plugin.Mesh, // Owned.
	ground_heights:        ^mln_plugin.Ground_Heights, // Owned.
	depth_mesh:            ^mln_plugin.Mesh, // Owned.
	depth_ground_heights:  ^mln_plugin.Ground_Heights, // Owned.
	shadow_mesh:           ^mln_plugin.Mesh, // Owned.
	shadow_ground_heights: ^mln_plugin.Ground_Heights, // Owned.
	primitive:             Decoded_Primitive,
	material_name:         Maybe(string), // Owned: from `allocator`.
	allocator:             runtime.Allocator,
}

@(private = "file")
tile_draw_destroy :: proc(self: ^Tile_Draw) {
	mln_plugin.mesh_destroy(self.mesh)
	mln_plugin.ground_heights_destroy(self.ground_heights)
	mln_plugin.mesh_destroy(self.depth_mesh)
	mln_plugin.ground_heights_destroy(self.depth_ground_heights)
	mln_plugin.mesh_destroy(self.shadow_mesh)
	mln_plugin.ground_heights_destroy(self.shadow_ground_heights)
	if name, ok := self.material_name.?; ok {
		delete(name, self.allocator)
	}
	self^ = {}
}

@(private = "file")
tile_draws_destroy :: proc(draws: ^[dynamic]Tile_Draw) {
	support.destroy_all(draws[:], tile_draw_destroy)
	delete(draws^)
	draws^ = {}
}

// Resolves and caches per-material `mln_plugin.Paint_Attributes` for a single
// tile pass, sharing `base` for constant/unnamed materials and lazily fetching
// one keyed `mln_plugin.Paint_Attributes` per distinct data-driven material
// name. Stack-built; never stored.
@(private = "file")
Tile_Paint_Cache :: struct {
	tile:             ^mln_plugin.Tile, // Borrowed: valid until the callback that built the cache returns.
	evaluated:        ^mln_plugin.Evaluated_Layer, // Borrowed: valid until the callback that built the cache returns.
	mat_map_has_data: bool,
	base:             ^mln_plugin.Paint_Attributes, // Owned.
	keyed:            map[string]^mln_plugin.Paint_Attributes, // Owned: keys (from `allocator`) and values.
	allocator:        runtime.Allocator,
}

// The names and the cache come from `allocator`; free it with
// `tile_paint_cache_destroy`.
@(private = "file", require_results)
tile_paint_cache_make :: proc(
	tile: ^mln_plugin.Tile,
	res: ^mln_plugin.Resources,
	evaluated: ^mln_plugin.Evaluated_Layer,
	allocator := context.allocator,
) -> Tile_Paint_Cache {
	mat_map_has_data := !mln_plugin.evaluated_layer_paint_is_constant(evaluated, SLOT_MATERIAL_COLORS)
	return {
		tile = tile,
		evaluated = evaluated,
		mat_map_has_data = mat_map_has_data,
		base = mln_plugin.tile_paint_attributes(tile, res, evaluated),
		keyed = make(map[string]^mln_plugin.Paint_Attributes, allocator),
		allocator = allocator,
	}
}

// Destroys the base paint, then the keyed ones in the order of their names.
@(private = "file")
tile_paint_cache_destroy :: proc(self: ^Tile_Paint_Cache) {
	mln_plugin.paint_attributes_destroy(self.base)
	if len(self.keyed) != 0 {
		names := make([dynamic]string, 0, len(self.keyed), context.temp_allocator)
		for name in self.keyed {
			append(&names, name)
		}
		slice.sort(names[:])
		for name in names {
			mln_plugin.paint_attributes_destroy(self.keyed[name])
			delete(name, self.allocator)
		}
	}
	delete(self.keyed)
	self^ = {}
}

// Resolves `(color_paint, depth_paint)` for a primitive, each nil for none.
// Borrowed: valid until the cache's next call.
@(private = "file")
tile_paint_cache_paint_for :: proc(
	self: ^Tile_Paint_Cache,
	res: ^mln_plugin.Resources,
	material_name: Maybe(string),
	is_mask: bool,
) -> (
	paint: ^mln_plugin.Paint_Attributes,
	depth_paint: ^mln_plugin.Paint_Attributes,
) {
	base := self.base
	name, ok := material_name.?
	if !ok ||
	   !self.mat_map_has_data ||
	   mln_plugin.paint_map_is_constant(
		   mln_plugin.evaluated_layer_paint_map(self.evaluated, SLOT_MATERIAL_COLORS),
		   name,
	   ) {
		return base, base
	}
	if name not_in self.keyed {
		if p := mln_plugin.tile_paint_attributes_with_keys(
			self.tile,
			res,
			self.evaluated,
			{{paint_slot = SLOT_MATERIAL_COLORS, key = name}},
		); p != nil {
			self.keyed[strings.clone(name, self.allocator)] = p
		}
	}
	paint = self.keyed[name] or_else base
	return paint, paint if is_mask else base
}

// Per-layer render-thread instance for `Gltf_Plugin`.
Gltf_Instance :: struct {
	programs:      Gltf_Programs, // Owned.
	white_texture: ^mln_plugin.Texture, // Strong.
	model_cache:   map[mln_plugin.Resource_Id]Cached_Model, // Owned.
	allocator:     runtime.Allocator, // Of the cache and what its models hold.
}

// Destroys the programs, the white texture and the cached models.
gltf_instance_destroy :: proc(instance: ^Gltf_Instance) {
	gltf_programs_destroy(&instance.programs)
	mln_plugin.texture_destroy(instance.white_texture)
	model_cache_drop(&instance.model_cache, dead_only = false)
	delete(instance.model_cache)
	instance^ = {}
}

// Per-tile GPU resources for `Gltf_Instance`.
Gltf_Tile_Resources :: struct {
	variant:       mln_plugin.Projection_Variant,
	render_mode:   Render_Mode,
	has_shadows:   bool,
	casts_shadow:  bool,
	shadow_map_id: Maybe(u64),
	groups:        [dynamic]Resource_Group, // Owned.
	anchors:       [dynamic][2]i16, // Owned.
	draws:         [dynamic]Tile_Draw, // Owned.
}

// Destroys the draws and frees the groups and anchors.
gltf_tile_resources_destroy :: proc(resources: ^Gltf_Tile_Resources) {
	delete(resources.groups)
	delete(resources.anchors)
	tile_draws_destroy(&resources.draws)
	resources^ = {}
}

// The frame's shadow map, to free with `mln_plugin.texture_destroy`; nil
// without one.
@(private = "file")
shadow_map_of :: proc(shadow: ^mln_plugin.Frame_Shadow) -> ^mln_plugin.Texture {
	if shadow == nil {
		return nil
	}
	texture, err := mln_plugin.frame_shadow_map(shadow)
	return texture if err == nil else nil
}

// The 1×1 white texture of untextured draws, created on first use: a new
// strong reference, to free with `mln_plugin.texture_destroy`.
@(private = "file")
gltf_instance_ensure_white_texture :: proc(
	instance: ^Gltf_Instance,
	res: ^mln_plugin.Resources,
) -> (
	texture: ^mln_plugin.Texture,
	err: mln_plugin.Error,
) {
	if instance.white_texture != nil {
		return mln_plugin.texture_clone(instance.white_texture), nil
	}
	tex := mln_plugin.resources_create_texture(res, .Rgba8_Unorm, mln_plugin.SAMPLER_STATE_DEFAULT) or_return
	defer if err != nil {
		mln_plugin.texture_destroy(tex)
	}
	mln_plugin.resources_write_texture(res, tex, {255, 255, 255, 255}, 1, 1) or_return
	instance.white_texture = mln_plugin.texture_clone(tex)
	return tex, nil
}

// The cached model of `loaded`, uploaded first if the cache has none.
// Borrowed: valid until `model_cache` changes.
@(private = "file")
gltf_instance_get_or_upload_model :: proc(
	instance: ^Gltf_Instance,
	res: ^mln_plugin.Resources,
	loaded: ^mln_plugin.Loaded_Resource,
) -> (
	model: ^Cached_Model,
	err: mln_plugin.Error,
) {
	id := mln_plugin.loaded_resource_id(loaded)
	if id in instance.model_cache {
		return &instance.model_cache[id], nil
	}
	prim_bytes := mln_plugin.loaded_resource_buffer(loaded, BUFFER_PRIMITIVES)
	if prim_bytes == nil {
		return nil, mln_plugin.error_invalid_state("decoded glTF missing primitive metadata buffer")
	}
	vert_bytes := mln_plugin.loaded_resource_buffer(loaded, BUFFER_VERTICES)
	if vert_bytes == nil {
		return nil, mln_plugin.error_invalid_state("decoded glTF missing vertex buffer")
	}
	idx_bytes := mln_plugin.loaded_resource_buffer(loaded, BUFFER_INDICES)
	if idx_bytes == nil {
		return nil, mln_plugin.error_invalid_state("decoded glTF missing index buffer")
	}

	built: Cached_Model
	built.primitives = decode_primitives(prim_bytes, instance.allocator)
	defer if err != nil {
		delete(built.primitives)
	}
	// nil, for a resource without the buffer, decodes to no names.
	built.material_names = decode_material_names(
		mln_plugin.loaded_resource_buffer(loaded, BUFFER_MATERIAL_NAMES),
		instance.allocator,
	)
	defer if err != nil {
		for name in built.material_names {
			delete(name, instance.allocator)
		}
		delete(built.material_names)
	}
	built.vertex_count = len(vert_bytes) / size_of(Model_Vertex)
	indices_vec := decode_indices(idx_bytes)
	defer delete(indices_vec, context.allocator)

	if len(built.primitives) == 0 || built.vertex_count == 0 || len(indices_vec) == 0 {
		return nil, mln_plugin.error_invalid_state("decoded glTF has empty geometry")
	}

	built.vertices = mln_plugin.resources_create_vertices(
		res,
		vert_bytes,
		built.vertex_count,
		size_of(Model_Vertex),
	) or_return
	defer if err != nil {
		mln_plugin.vertex_buffer_destroy(built.vertices)
	}
	built.indices = mln_plugin.resources_create_indexes(res, indices_vec) or_return
	defer if err != nil {
		mln_plugin.index_buffer_destroy(built.indices)
	}

	built.textures = make(
		[dynamic]^mln_plugin.Texture,
		0,
		mln_plugin.loaded_resource_image_count(loaded),
		instance.allocator,
	)
	defer if err != nil {
		model_textures_destroy(&built.textures)
	}
	image_count := mln_plugin.loaded_resource_image_count(loaded)
	for i in 0 ..< image_count {
		img, ok := mln_plugin.loaded_resource_image(loaded, i)
		if !ok || img.width == 0 || img.height == 0 {
			append(&built.textures, nil)
			continue
		}
		tex := mln_plugin.resources_create_texture(res, .Rgba8_Unorm, mln_plugin.SAMPLER_STATE_DEFAULT) or_return
		defer if err != nil {
			mln_plugin.texture_destroy(tex)
		}
		mln_plugin.resources_write_texture(res, tex, img.pixels, img.width, img.height) or_return
		append(&built.textures, tex)
	}

	built.weak = mln_plugin.loaded_resource_downgrade(loaded) or_return
	instance.model_cache[id] = built
	return &instance.model_cache[id], nil
}

// The draws of the tile's `groups`. `shadow_map` is borrowed; nil for none.
// Returns memory from `allocator`: free each draw with `tile_draw_destroy`,
// then the array.
@(private = "file")
gltf_instance_build_tile_draws :: proc(
	instance: ^Gltf_Instance,
	res: ^mln_plugin.Resources,
	tile: ^mln_plugin.Tile,
	evaluated: ^mln_plugin.Evaluated_Layer,
	variant: mln_plugin.Projection_Variant,
	render_mode: Render_Mode,
	shadow_map: ^mln_plugin.Texture,
	casts_shadow: bool,
	groups: []Resource_Group,
	allocator := context.allocator,
) -> (
	draws: [dynamic]Tile_Draw,
	err: mln_plugin.Error,
) {
	tile_anchors := mln_plugin.tile_geometry_vertices(tile, mln_plugin.Vertex_Stream_Id(0))
	if tile_anchors == nil {
		return make([dynamic]Tile_Draw, allocator), nil
	}
	defer mln_plugin.vertex_buffer_destroy(tile_anchors)
	paint_cache := tile_paint_cache_make(tile, res, evaluated)
	defer tile_paint_cache_destroy(&paint_cache)
	white := gltf_instance_ensure_white_texture(instance, res) or_return
	defer mln_plugin.texture_destroy(white)

	vertex_attrs := [?]mln_plugin.Vertex_Attribute {
		{"pos_u", .Float4, u32(offset_of(Model_Vertex, pos_u))},
		{"normal_v", .Float4, u32(offset_of(Model_Vertex, normal_v))},
		{"vertex_color", .U_Byte4_Normalized, u32(offset_of(Model_Vertex, color))},
	}
	instance_attrs := [?]mln_plugin.Vertex_Attribute {
		{"anchor", .Short2, u32(offset_of(Model_Instance, anchor))},
		{"ground_frame", .Float4, u32(offset_of(Model_Instance, ground_frame))},
	}
	instance_bindings := [?]mln_plugin.Vertex_Binding {
		{buffer = tile_anchors, stride = size_of(Model_Instance), attributes = instance_attrs[:]},
	}

	built := make([dynamic]Tile_Draw, allocator)
	defer if err != nil {
		tile_draws_destroy(&built)
	}
	for group in groups {
		if group.instance_count == 0 {
			continue
		}
		loaded := mln_plugin.tile_resource(tile, group.resource_idx)
		if loaded == nil {
			continue
		}
		defer mln_plugin.loaded_resource_destroy(loaded)
		model := gltf_instance_get_or_upload_model(instance, res, loaded) or_continue

		vertex_bindings := [?]mln_plugin.Vertex_Binding {
			{buffer = model.vertices, stride = size_of(Model_Vertex), attributes = vertex_attrs[:]},
		}

		for &prim in model.primitives {
			if prim.index_count == 0 {
				continue
			}
			// Borrowed from the model.
			material_name: Maybe(string)
			if prim.material_name_index != NO_MATERIAL_NAME &&
			   int(prim.material_name_index) < len(model.material_names) {
				material_name = model.material_names[prim.material_name_index]
			}
			is_blend := prim.alpha_mode == ALPHA_MODE_BLEND
			is_mask := prim.alpha_mode == ALPHA_MODE_MASK
			paint, depth_paint := tile_paint_cache_paint_for(&paint_cache, res, material_name, is_mask)
			cull_face_mode := mln_plugin.CULL_FACE_MODE_DISABLED
			if prim.double_sided == 0 {
				cull_face_mode = {
					enabled = true,
					side    = .Back,
					winding = .Ccw,
				}
			}
			tex := white
			if decoded_primitive_has_texture(&prim) &&
			   int(prim.image_index) < len(model.textures) &&
			   model.textures[prim.image_index] != nil {
				tex = model.textures[prim.image_index]
			}
			range := [?]mln_plugin.Draw_Range {
				{
					first_index = prim.first_index,
					index_count = prim.index_count,
					base_vertex = i32(prim.first_vertex),
					first_instance = group.first_instance,
					instance_count = group.instance_count,
				},
			}

			color_mode := mln_plugin.Color_Mode.Unblended
			if is_blend || !render_mode.occlusion || render_mode.use_depth_prepass {
				color_mode = .Alpha_Blended
			}

			shadow_defines := [?]string{mln_plugin.SHADOWS_DEFINE}
			// The shadow map only while there is one.
			color_textures := [2]mln_plugin.Mesh_Desc_Texture {
				{slot = instance.programs.base_color_slot, texture = tex},
				{slot = instance.programs.shadow_map_slot, texture = shadow_map},
			}

			desc := mln_plugin.Mesh_Desc {
				program            = instance.programs.program,
				projection_variant = variant,
				extra_defines      = shadow_defines[:] if shadow_map != nil else nil,
				paint_attributes   = paint,
				color_mode         = color_mode,
				cull_face_mode     = cull_face_mode,
				draw_mode          = mln_plugin.Draw_Mode_Triangles{},
				vertex_bindings    = vertex_bindings[:],
				vertex_count       = model.vertex_count,
				instance_bindings  = instance_bindings[:],
				indexes            = model.indices,
				ranges             = range[:],
				textures           = color_textures[:] if shadow_map != nil else color_textures[:1],
			}
			draw := Tile_Draw {
				primitive = prim,
				allocator = allocator,
			}
			draw.mesh = mln_plugin.resources_create_mesh(res, &desc) or_return
			defer if err != nil {
				mln_plugin.mesh_destroy(draw.mesh)
			}
			if decoded_primitive_has_texture(&prim) {
				_ = mln_plugin.mesh_set_sampler(
					draw.mesh,
					res,
					instance.programs.base_color_slot,
					decoded_primitive_sampler_state(&prim),
				)
			}
			draw.ground_heights = mln_plugin.resources_create_ground_heights(res) or_return
			defer if err != nil {
				mln_plugin.ground_heights_destroy(draw.ground_heights)
			}

			depth_only_defines := [?]string{DEPTH_ONLY_DEFINE}
			depth_textures := [?]mln_plugin.Mesh_Desc_Texture {
				{slot = instance.programs.base_color_slot, texture = tex if is_mask else white},
			}
			depth_desc := desc
			depth_desc.extra_defines = nil if is_mask else depth_only_defines[:]
			depth_desc.paint_attributes = depth_paint
			depth_desc.color_mode = .Disabled
			depth_desc.textures = depth_textures[:]
			// The slot of the depth meshes' sampler, for `prim`'s own; nil keeps
			// the texture's.
			depth_sampler_slot: Maybe(mln_plugin.Texture_Slot)
			if is_mask && decoded_primitive_has_texture(&prim) {
				depth_sampler_slot = instance.programs.base_color_slot
			}
			make_depth_mesh :: proc(
				res: ^mln_plugin.Resources,
				desc: ^mln_plugin.Mesh_Desc,
				prim: ^Decoded_Primitive,
				sampler_slot: Maybe(mln_plugin.Texture_Slot),
			) -> (
				mesh: ^mln_plugin.Mesh,
				heights: ^mln_plugin.Ground_Heights,
				err: mln_plugin.Error,
			) {
				dm := mln_plugin.resources_create_mesh(res, desc) or_return
				defer if err != nil {
					mln_plugin.mesh_destroy(dm)
				}
				if slot, ok := sampler_slot.?; ok {
					_ = mln_plugin.mesh_set_sampler(dm, res, slot, decoded_primitive_sampler_state(prim))
				}
				gh := mln_plugin.resources_create_ground_heights(res) or_return
				return dm, gh, nil
			}

			if render_mode.use_depth_prepass && !is_blend {
				draw.depth_mesh, draw.depth_ground_heights = make_depth_mesh(
					res,
					&depth_desc,
					&prim,
					depth_sampler_slot,
				) or_return
			}
			defer if err != nil {
				mln_plugin.ground_heights_destroy(draw.depth_ground_heights)
				mln_plugin.mesh_destroy(draw.depth_mesh)
			}

			if casts_shadow && !is_blend {
				draw.shadow_mesh, draw.shadow_ground_heights = make_depth_mesh(
					res,
					&depth_desc,
					&prim,
					depth_sampler_slot,
				) or_return
			}

			if name, ok := material_name.?; ok {
				draw.material_name = strings.clone(name, allocator)
			}
			append(&built, draw)
		}
	}
	return built, nil
}

// The type of `Gltf_Plugin`, which `register` adds. Not written after start.
gltf_plugin_type := mln_plugin.Layer_Plugin_Type(Gltf_Plugin, Gltf_Instance, Gltf_Tile_Resources) {
	instance_type       = &gltf_instance_type,
	desc                = gltf_plugin_desc,
	init                = gltf_plugin_init,
	create_instance     = gltf_plugin_create_instance,
	decode_resource     = gltf_plugin_decode_resource,
	build_tile_geometry = gltf_plugin_build_tile_geometry,
	query_radius        = gltf_plugin_query_radius,
	destroy             = gltf_plugin_destroy,
}

@(private = "file", rodata)
gltf_instance_type := mln_plugin.Layer_Instance_Type(Gltf_Instance, Gltf_Tile_Resources) {
	evaluate               = gltf_instance_evaluate,
	update                 = gltf_instance_update,
	create_tile_resources  = gltf_instance_create_tile_resources,
	prepare                = gltf_instance_prepare,
	hit                    = gltf_instance_hit,
	destroy                = gltf_instance_destroy,
	destroy_tile_resources = gltf_tile_resources_destroy,
}

@(private = "file")
gltf_plugin_desc :: proc(plugin: ^Gltf_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = LAYER_TYPE,
		input = .Geometry_Tiles,
		tile_order = .By_Id,
		terrain_mode = .Stands,
		is_volume = true,
		properties = gltf_properties[:],
		reports_content_elevation = true,
	}
}

@(private = "file")
gltf_plugin_init :: proc(plugin: ^Gltf_Plugin, host: ^mln_plugin.Host) -> (err: mln_plugin.Error) {
	programs := create_programs(host) or_return
	gltf_plugin_destroy(plugin)
	plugin.programs = programs
	return nil
}

@(private = "file")
gltf_plugin_create_instance :: proc(
	plugin: ^Gltf_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Gltf_Instance,
	err: mln_plugin.Error,
) {
	programs, ok := &plugin.programs.?
	if !ok {
		return {}, mln_plugin.error_invalid_state("GltfPlugin::init must run before create_instance")
	}
	return {
			programs = gltf_programs_clone(programs),
			model_cache = make(map[mln_plugin.Resource_Id]Cached_Model),
			allocator = context.allocator,
		},
		nil
}

@(private = "file")
gltf_plugin_decode_resource :: proc(
	plugin: ^Gltf_Plugin,
	cx: ^mln_plugin.Resource_Decode_Cx,
	out: ^mln_plugin.Resource_Builder,
) -> (
	err: mln_plugin.Error,
) {
	model := parse_glb(mln_plugin.resource_decode_cx_bytes(cx)) or_return
	defer decoded_model_destroy(&model)
	bounds := model_bounds_from_vertices(model.vertices[:])
	for img_bytes in model.images {
		_ = mln_plugin.resource_builder_add_encoded_image(out, img_bytes, .Premultiplied) or_return
	}
	_ = mln_plugin.resource_builder_add_buffer(out, slice.to_bytes(model.primitives[:])) or_return
	_ = mln_plugin.resource_builder_add_buffer(out, slice.to_bytes(model.vertices[:])) or_return
	_ = mln_plugin.resource_builder_add_buffer(out, slice.to_bytes(model.indices[:])) or_return
	_ = mln_plugin.resource_builder_add_buffer(out, mem.ptr_to_bytes(&bounds)) or_return
	material_names := encode_material_names(model.material_names[:])
	defer delete(material_names, context.allocator)
	_ = mln_plugin.resource_builder_add_buffer(out, material_names) or_return
	return nil
}

@(private = "file")
gltf_plugin_build_tile_geometry :: proc(
	plugin: ^Gltf_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	// The feature at `feature_idx` and its run of `count` points from
	// `first`, then of the instances placed at them.
	Entry :: struct {
		resource_idx: u32,
		feature_idx:  int,
		first:        int,
		count:        int,
	}
	in_tile :: proc(p: [2]i16) -> bool {
		return 0 <= p.x && i32(p.x) < mln_plugin.TILE_EXTENT && 0 <= p.y && i32(p.y) < mln_plugin.TILE_EXTENT
	}

	all := mln_plugin.tile_build_cx_mode(cx) == .Tile

	// Pass 1: collect the resource, the feature and its points so features
	// sharing a `.glb` URL can be grouped contiguously for GPU instancing.
	entries := make([dynamic]Entry)
	defer delete(entries)
	all_points := make([dynamic][2]i16)
	defer delete(all_points)
	feature_count := mln_plugin.tile_build_cx_feature_count(cx)
	for feature_idx in 0 ..< feature_count {
		info := mln_plugin.tile_build_cx_load_feature(cx, feature_idx) or_return
		defer mln_plugin.loaded_feature_info_destroy(&info)
		if info.feature_type != .Point {
			continue
		}
		resource := mln_plugin.tile_build_cx_eval_draw_resource(cx, 0, LAYOUT_MODEL_URL, true) or_return
		resource_idx := resource.? or_continue
		first := len(all_points)
		for ring_idx in 0 ..< info.ring_count {
			for p in mln_plugin.tile_build_cx_feature_ring(cx, ring_idx) {
				if all || in_tile(p) {
					append(&all_points, p)
				}
			}
		}
		if count := len(all_points) - first; count != 0 {
			append(
				&entries,
				Entry{resource_idx = resource_idx, feature_idx = feature_idx, first = first, count = count},
			)
		}
	}

	if len(entries) == 0 {
		return nil
	}

	// The ground frame at every point, in one call: a point where the
	// projection has none draws nothing, as its model has no size there.
	frames := mln_plugin.tile_build_cx_ground_frames(cx, all_points[:]) or_return
	defer delete(frames, context.allocator)
	placed := make([dynamic]Model_Instance, 0, len(all_points))
	defer delete(placed)
	retained := 0
	for entry in entries {
		first := len(placed)
		for point, i in all_points[entry.first:][:entry.count] {
			at := entry.first + i
			if at >= len(frames) {
				break
			}
			frame := frames[at].? or_continue
			append(&placed, model_instance(point, frame) or_continue)
		}
		if count := len(placed) - first; count != 0 {
			entries[retained] = {
				resource_idx = entry.resource_idx,
				feature_idx  = entry.feature_idx,
				first        = first,
				count        = count,
			}
			retained += 1
		}
	}
	resize(&entries, retained)
	if len(entries) == 0 {
		return nil
	}

	slice.sort_by(entries[:], proc(a, b: Entry) -> bool {
		if a.resource_idx != b.resource_idx {
			return a.resource_idx < b.resource_idx
		}
		return a.feature_idx < b.feature_idx
	})

	// Pass 2: emit contiguous instances and populate paint binders in the
	// exact same order so each resource group draws in one instanced range.
	instances := make([dynamic]Model_Instance, 0, len(placed))
	defer delete(instances)
	groups := make([dynamic]Resource_Group)
	defer delete(groups)
	for entry in entries {
		info := mln_plugin.tile_build_cx_load_feature(cx, entry.feature_idx) or_return
		mln_plugin.loaded_feature_info_destroy(&info)
		first_instance := u32(len(instances))
		count := u32(entry.count)
		append(&instances, ..placed[entry.first:][:entry.count])
		mln_plugin.tile_build_cx_populate_binders(cx, len(instances)) or_return
		mln_plugin.tile_build_cx_index_current_feature(cx) or_return
		if len(groups) != 0 && groups[len(groups) - 1].resource_idx == entry.resource_idx {
			groups[len(groups) - 1].instance_count += count
		} else {
			append(
				&groups,
				Resource_Group {
					resource_idx = entry.resource_idx,
					first_instance = first_instance,
					instance_count = count,
				},
			)
		}
	}

	_ = mln_plugin.tile_geometry_builder_add_vertices(
		out,
		slice.to_bytes(instances[:]),
		len(instances),
		size_of(Model_Instance),
	) or_return
	anchors := make([dynamic][2]i16, 0, len(instances))
	defer delete(anchors)
	for i in instances {
		append(&anchors, i.anchor)
	}
	metadata := encode_tile_metadata(groups[:], anchors[:])
	defer delete(metadata, context.allocator)
	mln_plugin.tile_geometry_builder_set_metadata(out, metadata) or_return

	// Conservative upper bound on content elevation for high-pitch tile cover.
	max_elev := f32(0.0)
	layer_count := mln_plugin.tile_build_cx_layer_count(cx)
	for layer_idx in 0 ..< layer_count {
		layer := mln_plugin.tile_build_cx_layer(cx, layer_idx)
		if layer == nil {
			continue
		}
		alt := support.max_num(
			mln_plugin.evaluated_layer_paint_f32_constant_or(layer, SLOT_ALTITUDE, 0.0) or_else 0.0,
			0.0,
		)
		meters_mode := (mln_plugin.evaluated_layer_paint_enum(layer, SLOT_SCALE_MODE) or_else 0) == 0
		scale := f32(0.0)
		if meters_mode {
			scale = support.max_num(
				mln_plugin.evaluated_layer_paint_f32_constant_or(layer, SLOT_SCALE, 1.0) or_else 1.0,
				0.0,
			)
		}
		max_elev = support.max_num(max_elev, alt + scale * 10.0)
	}
	if max_elev > 0.0 {
		mln_plugin.tile_geometry_builder_set_max_elevation(out, max_elev) or_return
	}

	return nil
}

@(private = "file")
gltf_plugin_query_radius :: proc(
	plugin: ^Gltf_Plugin,
	geometry: ^mln_plugin.Tile_Geometry,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> f32 {
	layer_id := mln_plugin.evaluated_layer_id(evaluated)
	scale := f32(1.0)
	if value, ok := mln_plugin.tile_geometry_binder_statistics_max_f32(geometry, layer_id, SLOT_SCALE); ok {
		scale = value
	} else if mln_plugin.evaluated_layer_paint_is_constant(evaluated, SLOT_SCALE) {
		scale = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_SCALE) or_else 1.0
	}
	if (mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_SCALE_MODE) or_else 0) == 1 {
		return support.clamp_nan(scale, 4.0, 256.0)
	}
	return 16.0
}

@(private = "file")
gltf_instance_evaluate :: proc(instance: ^Gltf_Instance, cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	evaluated := mln_plugin.evaluate_cx_evaluated(cx)
	opacity := mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_OPACITY) or_else 1.0
	scale := mln_plugin.evaluated_layer_paint_f32_constant_or(evaluated, SLOT_SCALE, 1.0) or_else 1.0
	if opacity > 0.0 && scale > 0.0 {
		meters_mode := (mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_SCALE_MODE) or_else 0) == 0
		return {passes = {.Translucent}, casts_shadow = meters_mode}
	}
	return {}
}

@(private = "file")
gltf_instance_update :: proc(instance: ^Gltf_Instance, cx: ^mln_plugin.Update_Cx) {
	evaluated := mln_plugin.update_cx_evaluated(cx)
	opacity := mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_OPACITY) or_else 1.0
	meters_mode := (mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_SCALE_MODE) or_else 0) == 0
	if opacity <= 0.0 || !meters_mode {
		return
	}

	tile_count := mln_plugin.update_cx_tile_count(cx)
	if tile_count == 0 {
		return
	}

	layer_id := mln_plugin.evaluated_layer_id(evaluated)
	unpitched :=
		mln_plugin.evaluated_layer_paint_is_constant(evaluated, SLOT_PITCH) &&
		abs(mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_PITCH) or_else 0.0) <= 1e-6 &&
		mln_plugin.evaluated_layer_paint_is_constant(evaluated, SLOT_ROLL) &&
		abs(mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_ROLL) or_else 0.0) <= 1e-6
	const_scale: Maybe(f32)
	if mln_plugin.evaluated_layer_paint_is_constant(evaluated, SLOT_SCALE) {
		const_scale = support.max_num(mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_SCALE) or_else 1.0, 0.0)
	}
	const_alt: Maybe(f32)
	if mln_plugin.evaluated_layer_paint_is_constant(evaluated, SLOT_ALTITUDE) {
		const_alt = mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_ALTITUDE) or_else 0.0
	}

	min_elev := f32(0.0)
	max_elev := f32(0.0)
	for idx in 0 ..< tile_count {
		tile := mln_plugin.update_cx_tile(cx, idx)
		if tile == nil {
			continue
		}
		if !mln_plugin.tile_has_data_for_pass(tile, .Translucent) {
			continue
		}
		geometry := mln_plugin.tile_geometry(tile)
		if geometry == nil {
			continue
		}
		scale, has_scale := const_scale.?
		if !has_scale {
			scale = mln_plugin.tile_geometry_binder_statistics_max_f32(geometry, layer_id, SLOT_SCALE) or_else 1.0
		}
		scale = support.max_num(scale, 0.0)
		if scale <= 0.0 {
			continue
		}
		alt_min, alt_max: f32
		if alt, ok := const_alt.?; ok {
			alt_min, alt_max = alt, alt
		} else {
			alt_max = mln_plugin.tile_geometry_binder_statistics_max_f32(geometry, layer_id, SLOT_ALTITUDE) or_else 0.0
		}
		groups := decode_tile_groups(mln_plugin.tile_geometry_metadata(geometry))
		for group in decode_tile_groups_next(&groups) {
			loaded := mln_plugin.tile_resource(tile, group.resource_idx)
			if loaded == nil {
				continue
			}
			defer mln_plugin.loaded_resource_destroy(loaded)
			// nil, for a resource without the buffer, is no bounds.
			bounds := decode_bounds(mln_plugin.loaded_resource_buffer(loaded, BUFFER_BOUNDS)) or_continue
			lo, hi: f32
			if unpitched {
				lo = alt_min + scale * support.min_num(bounds.min_y, 0.0)
				hi = alt_max + scale * support.max_num(bounds.max_y, 0.0)
			} else {
				reach := scale * bounds.max_radius
				lo = alt_min - reach
				hi = alt_max + reach
			}
			min_elev = support.min_num(min_elev, lo)
			max_elev = support.max_num(max_elev, hi)
		}
	}

	if min_elev < 0.0 || max_elev > 0.0 {
		_ = mln_plugin.update_cx_set_elevation_bounds(cx, min_elev, max_elev)
	}
}

// `previous` is unused (nil: none).
@(private = "file")
gltf_instance_create_tile_resources :: proc(
	instance: ^Gltf_Instance,
	cx: ^mln_plugin.Tile_Cx,
	previous: ^Gltf_Tile_Resources,
) -> (
	resources: Maybe(Gltf_Tile_Resources),
	err: mln_plugin.Error,
) {
	tile := cx.tile
	if !mln_plugin.tile_has_data_for_pass(tile, .Translucent) {
		return nil, nil
	}
	geometry := mln_plugin.tile_geometry(tile)
	if geometry == nil {
		return nil, nil
	}
	groups, anchors := decode_tile_metadata(mln_plugin.tile_geometry_metadata(geometry))
	kept := false
	defer if !kept {
		delete(groups)
		delete(anchors)
	}
	if len(groups) == 0 || len(anchors) == 0 {
		return nil, nil
	}
	evaluated := cx.evaluated
	variant := cx.projection_variant
	render_mode := render_mode_of(evaluated, mln_plugin.frame_info(cx.frame).composites_with_frame_depth)
	meters_mode := (mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_SCALE_MODE) or_else 0) == 0
	shadow, has_shadow := mln_plugin.frame_shadow(cx.frame)
	shadow_map := shadow_map_of(&shadow if has_shadow else nil)
	defer mln_plugin.texture_destroy(shadow_map)
	casts_shadow := shadow_map != nil && meters_mode
	shadow_map_id: Maybe(u64)
	if shadow_map != nil {
		shadow_map_id = mln_plugin.texture_id(shadow_map)
	}
	res := cx.resources
	draws := gltf_instance_build_tile_draws(
		instance,
		res,
		tile,
		evaluated,
		variant,
		render_mode,
		shadow_map,
		casts_shadow,
		groups[:],
	) or_return
	kept = true
	return Gltf_Tile_Resources {
			variant = variant,
			render_mode = render_mode,
			has_shadows = shadow_map != nil,
			casts_shadow = casts_shadow,
			shadow_map_id = shadow_map_id,
			groups = groups,
			anchors = anchors,
			draws = draws,
		},
		nil
}

@(private = "file")
gltf_instance_prepare :: proc(
	instance: ^Gltf_Instance,
	cx: ^mln_plugin.Prepare_Cx(Gltf_Tile_Resources),
	draws: ^mln_plugin.Draws,
) {
	// Evict GPU buffers and textures whose `.glb` resource is no longer held by any tile.
	model_cache_drop(&instance.model_cache, dead_only = true)

	evaluated := cx.evaluated
	frame := cx.frame
	frame_info := mln_plugin.frame_info(frame)
	view := mln_plugin.frame_view(frame)
	view_info := mln_plugin.view_info(view)
	height_meters_per_world_unit := support.max_num(mln_plugin.view_height_meters_per_world_unit(view), 1e-6)
	zoom := f32(view_info.zoom)
	variant := cx.projection_variant
	render_mode := render_mode_of(evaluated, frame_info.composites_with_frame_depth)
	opacity := support.clamp_nan(mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_OPACITY) or_else 1.0, 0.0, 1.0)
	meters_mode := (mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_SCALE_MODE) or_else 0) == 0
	shadow, has_shadow := mln_plugin.frame_shadow(frame)
	// nil without shadows.
	shadow_ref := &shadow if has_shadow else nil
	shadow_map := shadow_map_of(shadow_ref)
	defer mln_plugin.texture_destroy(shadow_map)
	casts_shadow := shadow_map != nil && meters_mode
	shadow_map_id: Maybe(u64)
	if shadow_map != nil {
		shadow_map_id = mln_plugin.texture_id(shadow_map)
	}
	layer_id := mln_plugin.evaluated_layer_id(evaluated)
	mat_map_has_data := !mln_plugin.evaluated_layer_paint_is_constant(evaluated, SLOT_MATERIAL_COLORS)
	tile_count := mln_plugin.prepare_cx_tile_count(cx)

	if render_mode.use_composite {
		main_group := mln_plugin.draws_main(draws)
		_ = mln_plugin.draw_group_set_composite(main_group, {opacity = opacity, blend = .Normal, frame_depth = true})
	}

	effective_opacity := f32(1.0) if render_mode.use_composite else opacity
	props_ubo, props_err := build_props_ubo(
		evaluated,
		mln_plugin.frame_light(frame),
		view_info,
		effective_opacity,
		shadow_ref,
	)
	has_props := props_err == nil
	if has_props {
		main_group := mln_plugin.draws_main(draws)
		_ = mln_plugin.draw_group_set_block(
			main_group,
			instance.programs.program,
			"props",
			mem.ptr_to_bytes(&props_ubo),
		)
	}

	cast_shadow := false
	for idx in 0 ..< tile_count {
		tile := mln_plugin.prepare_cx_tile(cx, idx)
		if tile == nil {
			continue
		}
		if !mln_plugin.tile_has_data_for_pass(tile, .Translucent) {
			continue
		}
		geometry := mln_plugin.tile_geometry(tile)
		if geometry == nil {
			continue
		}
		tile_id := mln_plugin.tile_id(tile)
		draw_id := mln_plugin.tile_draw_id(tile)
		changes := mln_plugin.prepare_cx_take_tile_changes(cx, tile_id)

		tile_res, res, res_err := mln_plugin.prepare_cx_tile_resources_and_allocator(cx, tile_id)
		if res_err != nil || tile_res == nil {
			continue
		}

		if tile_res.variant != variant ||
		   tile_res.render_mode != render_mode ||
		   tile_res.has_shadows != (shadow_map != nil) ||
		   tile_res.casts_shadow != casts_shadow {
			rebuilt, rebuilt_err := gltf_instance_build_tile_draws(
				instance,
				res,
				tile,
				evaluated,
				variant,
				render_mode,
				shadow_map,
				casts_shadow,
				tile_res.groups[:],
				tile_res.draws.allocator,
			)
			if rebuilt_err == nil {
				tile_draws_destroy(&tile_res.draws)
				tile_res.draws = rebuilt
				tile_res.variant = variant
				tile_res.render_mode = render_mode
				tile_res.has_shadows = shadow_map != nil
				tile_res.casts_shadow = casts_shadow
				tile_res.shadow_map_id = shadow_map_id
			}
		} else if changes & {.Paint, .Dynamic} != {} {
			paint_cache := tile_paint_cache_make(tile, res, evaluated)
			defer tile_paint_cache_destroy(&paint_cache)
			for &d in tile_res.draws {
				is_mask := d.primitive.alpha_mode == ALPHA_MODE_MASK
				paint, depth_paint := tile_paint_cache_paint_for(&paint_cache, res, d.material_name, is_mask)
				if paint != nil {
					_ = mln_plugin.mesh_set_paint(d.mesh, res, paint)
				}
				if depth_paint != nil {
					if d.depth_mesh != nil {
						_ = mln_plugin.mesh_set_paint(d.depth_mesh, res, depth_paint)
					}
					if d.shadow_mesh != nil {
						_ = mln_plugin.mesh_set_paint(d.shadow_mesh, res, depth_paint)
					}
				}
			}
		}

		if len(tile_res.draws) == 0 {
			continue
		}

		if tile_res.shadow_map_id != shadow_map_id {
			if shadow_map != nil {
				for &d in tile_res.draws {
					_ = mln_plugin.mesh_set_texture(d.mesh, res, instance.programs.shadow_map_slot, shadow_map)
				}
			}
			tile_res.shadow_map_id = shadow_map_id
		}

		if frame_info.has_ground {
			anchors := tile_res.anchors[:]
			for &d in tile_res.draws {
				_ = mln_plugin.ground_heights_apply(
					d.ground_heights,
					d.mesh,
					res,
					frame,
					draw_id,
					"ground_height",
					anchors,
				)
				if d.depth_mesh != nil && d.depth_ground_heights != nil {
					_ = mln_plugin.ground_heights_apply(
						d.depth_ground_heights,
						d.depth_mesh,
						res,
						frame,
						draw_id,
						"ground_height",
						anchors,
					)
				}
				if d.shadow_mesh != nil && d.shadow_ground_heights != nil {
					_ = mln_plugin.ground_heights_apply(
						d.shadow_ground_heights,
						d.shadow_mesh,
						res,
						frame,
						draw_id,
						"ground_height",
						anchors,
					)
				}
			}
		}

		color_transform := mln_plugin.Tile_Transform {
			matrix_      = .Main if frame_info.terrain else .Near_Clipped,
			volume_depth = true,
		}
		color_proj := mln_plugin.frame_tile_projection(frame, draw_id, color_transform) or_continue

		depth_proj: mln_plugin.Projection_Ubo
		has_depth_proj := false
		if render_mode.use_depth_prepass {
			depth_transform := color_transform
			depth_transform.depth_setback = DEPTH_PASS_SETBACK
			depth_err: mln_plugin.Error
			depth_proj, depth_err = mln_plugin.frame_tile_projection(frame, draw_id, depth_transform)
			has_depth_proj = depth_err == nil
		}

		shadow_tile: mln_plugin.Shadow_Tile_Receiver
		if shadow_map != nil {
			shadow_tile = mln_plugin.frame_shadow_tile_receiver(shadow_ref, draw_id, {}) or_else {}
		}
		caster_proj: mln_plugin.Projection_Ubo
		has_caster_proj := false
		if casts_shadow {
			caster_err: mln_plugin.Error
			caster_proj, caster_err = mln_plugin.frame_shadow_caster_projection(shadow_ref, draw_id, {})
			has_caster_proj = caster_err == nil
		}

		pixels_to_tile_units := mln_plugin.tile_id_pixels_to_tile_units(draw_id, 1.0, zoom)
		globe_extrude_scale := mln_plugin.view_globe_extrude_scale(view, draw_id)
		height_tile_units_per_meter := f32(
			f64(mln_plugin.TILE_EXTENT) *
			support.powi(f64(2.0), i32(draw_id.canonical_z)) /
			height_meters_per_world_unit,
		)

		interp_a := [4]f32 {
			mln_plugin.tile_geometry_binder_interpolation_factor(geometry, layer_id, SLOT_HEADING, zoom),
			mln_plugin.tile_geometry_binder_interpolation_factor(geometry, layer_id, SLOT_PITCH, zoom),
			mln_plugin.tile_geometry_binder_interpolation_factor(geometry, layer_id, SLOT_ROLL, zoom),
			mln_plugin.tile_geometry_binder_interpolation_factor(geometry, layer_id, SLOT_SCALE, zoom),
		}
		interp_b := [4]f32 {
			mln_plugin.tile_geometry_binder_interpolation_factor(geometry, layer_id, SLOT_ALTITUDE, zoom),
			mln_plugin.tile_geometry_binder_interpolation_factor(geometry, layer_id, SLOT_COLOR, zoom),
			globe_extrude_scale,
			height_tile_units_per_meter,
		}

		material_colors := mln_plugin.evaluated_layer_paint_map(evaluated, SLOT_MATERIAL_COLORS)
		for &d in tile_res.draws {
			p := &d.primitive
			base_color_factor := p.base_color_factor
			material_color_t := f32(0.0)
			if name, named := d.material_name.?; named {
				color, color_map_err := mln_plugin.paint_map_color(material_colors, name)
				if c_, ok := color.?; ok && color_map_err == nil {
					if c_.a > 0.0 {
						base_color_factor = {
							srgb_to_linear_channel(c_.r),
							srgb_to_linear_channel(c_.g),
							srgb_to_linear_channel(c_.b),
							support.clamp_nan(c_.a, 0.0, 1.0),
						}
					} else {
						base_color_factor = {}
					}
				}
				if mat_map_has_data && !mln_plugin.paint_map_is_constant(material_colors, name) {
					material_color_t = mln_plugin.tile_geometry_binder_map_interpolation_factor(
						geometry,
						layer_id,
						SLOT_MATERIAL_COLORS,
						name,
						zoom,
					)
				}
			}
			ubo := Gltf_Drawable_Ubo {
				base_color_factor    = base_color_factor,
				emissive_and_cutoff  = {
					p.emissive_factor[0],
					p.emissive_factor[1],
					p.emissive_factor[2],
					p.alpha_cutoff,
				},
				interp_a             = interp_a,
				interp_b             = interp_b,
				alpha_mode           = i32(p.alpha_mode),
				unlit                = i32(p.unlit),
				has_texture          = i32(decoded_primitive_has_texture(p)),
				pixels_to_tile_units = pixels_to_tile_units,
				shadow_flat          = shadow_tile.flat,
				shadow_globe         = {
					shadow_tile.globe[0],
					shadow_tile.globe[1],
					shadow_tile.globe[2],
					material_color_t,
				},
			}
			blocks := [?][]u8{mem.ptr_to_bytes(&ubo)}

			if d.depth_mesh != nil && has_depth_proj {
				opts := mln_plugin.Draw_Options {
					order = mln_plugin.mesh_seq(d.depth_mesh),
					depth = mln_plugin.Depth_Mode_Volume{write = true},
					clip = false,
				}
				main_group := mln_plugin.draws_main(draws)
				_ = mln_plugin.draw_group_push_at(main_group, d.depth_mesh, tile_id, &depth_proj, opts, blocks[:])
			}

			is_blend := p.alpha_mode == ALPHA_MODE_BLEND
			priority := i64(2) if is_blend else i64(1)
			depth: mln_plugin.Depth_Mode = mln_plugin.Depth_Mode_Off{}
			if render_mode.occlusion {
				depth = mln_plugin.Depth_Mode_Volume {
					write = !is_blend,
				}
			}
			opts := mln_plugin.Draw_Options {
				order = (priority << 56) + mln_plugin.mesh_seq(d.mesh),
				depth = depth,
				clip  = render_mode.use_depth_prepass && !is_blend,
			}
			main_group := mln_plugin.draws_main(draws)
			_ = mln_plugin.draw_group_push_at(main_group, d.mesh, tile_id, &color_proj, opts, blocks[:])

			if d.shadow_mesh != nil && has_caster_proj {
				caster_opts := mln_plugin.Draw_Options {
					order = mln_plugin.mesh_seq(d.shadow_mesh),
					opaque = true,
					depth = mln_plugin.Depth_Mode_Volume{write = true},
					clip = false,
				}
				shadow_group := mln_plugin.draws_shadow(draws)
				_ = mln_plugin.draw_group_push_at(
					shadow_group,
					d.shadow_mesh,
					tile_id,
					&caster_proj,
					caster_opts,
					blocks[:],
				)
				cast_shadow = true
			}
		}
	}

	if cast_shadow && has_props {
		shadow_group := mln_plugin.draws_shadow(draws)
		_ = mln_plugin.draw_group_set_block(
			shadow_group,
			instance.programs.program,
			"props",
			mem.ptr_to_bytes(&props_ubo),
		)
	}
}

@(private = "file")
gltf_instance_hit :: proc(instance: ^Gltf_Instance, cx: ^mln_plugin.Hit_Cx) -> mln_plugin.Hit {
	evaluated := mln_plugin.hit_cx_evaluated(cx)
	if (mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_OPACITY) or_else 1.0) <= 0.0 {
		return mln_plugin.Hit_Miss{}
	}
	scale := mln_plugin.hit_cx_eval_paint_f32(cx, SLOT_SCALE) or_else 1.0
	if scale <= 0.0 {
		return mln_plugin.Hit_Miss{}
	}
	altitude := f64(mln_plugin.hit_cx_eval_paint_f32(cx, SLOT_ALTITUDE) or_else 0.0)
	scale_mode_viewport := (mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_SCALE_MODE) or_else 0) == 1
	info := mln_plugin.hit_cx_info(cx)
	view := mln_plugin.hit_cx_view(cx)
	view_h := f64(mln_plugin.view_info(view).height)
	screen_query := make([dynamic][2]f32, 0, len(info.screen_geometry))
	defer delete(screen_query)
	for p in info.screen_geometry {
		append(&screen_query, [2]f32{f32(p.x), f32(view_h - p.y)})
	}
	if len(screen_query) == 0 {
		return mln_plugin.Hit_Miss{}
	}

	radius_px := support.max_num(scale, 4.0) if scale_mode_viewport else 12.0
	for ring_idx in 0 ..< info.feature_ring_count {
		for point in mln_plugin.hit_cx_feature_ring(cx, ring_idx) {
			elev := (mln_plugin.hit_cx_ground_height(cx, point) if info.has_ground else 0.0) + altitude
			center := mln_plugin.hit_cx_viewport_point(cx, f64(point.x), f64(point.y), elev) or_continue
			hit := false
			for q in screen_query {
				if linalg.length2(q - center) <= radius_px * radius_px {
					hit = true
					break
				}
			}
			hit = hit || point_in_screen_box(screen_query[:], center, radius_px)
			if hit && mln_plugin.hit_cx_shows(cx, f64(point.x), f64(point.y), elev) {
				return mln_plugin.Hit_In_Place{}
			}
		}
	}
	return mln_plugin.Hit_Miss{}
}

// The instance of a model at `anchor`, standing in `frame`. `ok` is false where east
// and north are parallel, which leaves the model no footprint to stand on.
@(private = "file")
model_instance :: proc(anchor: [2]i16, frame: mln_plugin.Ground_Frame) -> (instance: Model_Instance, ok: bool) {
	east, north := frame.east, frame.north
	footprint := linalg.cross(east, north)
	lengths := libc.hypotf(east.x, east.y) * libc.hypotf(north.x, north.y)
	if abs(footprint) > lengths * 1e-6 {
		return {anchor = anchor, ground_frame = {east.x, east.y, north.x, north.y}}, true
	}
	return {}, false
}

@(private = "file")
point_in_screen_box :: proc(query: [][2]f32, center: [2]f32, pad: f32) -> bool {
	min_x := math.INF_F32
	min_y := math.INF_F32
	max_x := math.NEG_INF_F32
	max_y := math.NEG_INF_F32
	for p in query {
		min_x = support.min_num(min_x, p.x)
		min_y = support.min_num(min_y, p.y)
		max_x = support.max_num(max_x, p.x)
		max_y = support.max_num(max_y, p.y)
	}
	return center.x >= min_x - pad && center.x <= max_x + pad && center.y >= min_y - pad && center.y <= max_y + pad
}

@(private = "file")
srgb_to_linear_channel :: proc(c_: f32) -> f32 {
	x := support.clamp_nan(c_, 0.0, 1.0)
	return x / 12.92 if x <= 0.04045 else math.pow((x + 0.055) / 1.055, 2.4)
}

// `shadow` is nil for none.
@(private = "file")
build_props_ubo :: proc(
	evaluated: ^mln_plugin.Evaluated_Layer,
	light: mln_plugin.Light_Info,
	view: mln_plugin.View_Info,
	opacity: f32,
	shadow: ^mln_plugin.Frame_Shadow,
) -> (
	props: Gltf_Props_Ubo,
	err: mln_plugin.Error,
) {
	raw_light := light.position
	rotated_light := raw_light
	if light.anchor == .Viewport {
		rotated_light = glam.mat3_mul_vec3(glam.mat3_from_rotation_z(-f32(view.angle_rad)), raw_light)
	}
	light_esu := glam.vec3_try_normalize(rotated_light) or_else {0, 0, 1}

	sin_lng, cos_lng := support.sin_cos(math.to_radians(view.center.longitude))
	sin_lat, cos_lat := support.sin_cos(math.to_radians(view.center.latitude))
	east := [3]f64{cos_lng, 0.0, -sin_lng}
	south := [3]f64{sin_lng * sin_lat, -cos_lat, cos_lng * sin_lat}
	up := [3]f64{sin_lng * cos_lat, sin_lat, cos_lng * cos_lat}
	globe_light_sum := east * f64(light_esu.x) + south * f64(light_esu.y) + up * f64(light_esu.z)
	globe_dir := glam.d_vec3_try_normalize(globe_light_sum) or_else {0, 1, 0}
	globe_light := ([3]f32)(globe_dir)

	light_lin := [4]f32 {
		srgb_to_linear_channel(light.color.r),
		srgb_to_linear_channel(light.color.g),
		srgb_to_linear_channel(light.color.b),
		0.0,
	}
	// Models use neutral hemispheric fill and a brighter sun unless the
	// style specifies ambient lighting. Explicit intensities can reach zero.
	intensity := support.clamp_nan(light.intensity, 0.0, 1.0)
	direct := 0.35 + 0.95 * intensity
	ambient_light := [4]f32{0.0, 0.0, 0.0, 1.0 - 0.5 * intensity}
	if ambient, ok := light.ambient.?; ok {
		rgba := mln_plugin.color_to_premultiplied(ambient.color)
		direct = intensity
		ambient_light = {
			srgb_to_linear_channel(rgba.r) * ambient.intensity,
			srgb_to_linear_channel(rgba.g) * ambient.intensity,
			srgb_to_linear_channel(rgba.b) * ambient.intensity,
			0.0,
		}
	}
	shadow_params: [4]f32
	shadow_frame: mln_plugin.Shadow_Frame_Receiver
	if shadow != nil {
		params := shadow.params
		shadow_params = mln_plugin.shadow_params_packed(&params)
		shadow_frame = shadow.frame_receiver
	}

	return {
			color = mln_plugin.color_to_premultiplied(
				mln_plugin.evaluated_layer_paint_color_constant_or(
					evaluated,
					SLOT_COLOR,
					mln_plugin.COLOR_WHITE,
				) or_return,
			),
			light_dir = {light_esu.x, light_esu.y, light_esu.z, direct},
			globe_light_dir = {globe_light.x, globe_light.y, globe_light.z, opacity},
			light_color = light_lin,
			ambient_light = ambient_light,
			heading = mln_plugin.evaluated_layer_paint_rotation_degrees(evaluated, SLOT_HEADING) or_else 0.0,
			pitch = mln_plugin.evaluated_layer_paint_f32_constant_or(evaluated, SLOT_PITCH, 0.0) or_return,
			roll = mln_plugin.evaluated_layer_paint_f32_constant_or(evaluated, SLOT_ROLL, 0.0) or_return,
			scale = mln_plugin.evaluated_layer_paint_f32_constant_or(evaluated, SLOT_SCALE, 1.0) or_return,
			altitude = mln_plugin.evaluated_layer_paint_f32_constant_or(evaluated, SLOT_ALTITUDE, 0.0) or_return,
			scale_mode = i32(mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_SCALE_MODE) or_return),
			shadow_params = shadow_params,
			shadow_flat_z = shadow_frame.flat_z,
			shadow_globe_row0 = shadow_frame.globe_rows[0],
			shadow_globe_row1 = shadow_frame.globe_rows[1],
			shadow_globe_row2 = shadow_frame.globe_rows[2],
		},
		nil
}
