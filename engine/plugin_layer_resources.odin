package mln_engine

// Plugin resource decode, paint resource, and GPU resource builder adapters.
//
// Each adapter embeds the SDK backend interface it implements, which its
// constructor sets, and is lent as a pointer to it. The vtables are private to
// this file, so other files make the adapters with the `engine_<x>_make` and,
// for a boxed handle, `engine_<x>_create` procs.
//
// The handles that these adapters return to a plugin are boxes from
// `context.allocator`, which those of a loaded resource need thread-safe. Every
// `mln_plugin.Error` lives in temp memory.

import "base:runtime"
import "core:strings"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// A layer resource that a plugin remembers without keeping it. Counted by
// reference. Crosses threads.
@(private)
Engine_Weak_Resource :: struct {
	using arc:            support.Arc,
	weak_resource_handle: mln_plugin.Weak_Resource_Handle,
	resource:             support.Weak(Layer_Resource), // Weak.
}

// A new block from `allocator`, which must be thread-safe, with one strong
// reference, which the `mln_plugin.Weak_Resource` around it takes over. Takes
// ownership of `weak`.
@(private, require_results)
engine_weak_resource_create :: proc(
	weak: support.Weak(Layer_Resource),
	allocator := context.allocator,
) -> ^mln_plugin.Weak_Resource_Handle {
	self := support.arc_create(Engine_Weak_Resource{resource = weak}, engine_weak_resource_destroy, allocator)
	self.weak_resource_handle = {
		owner  = &self.arc,
		vtable = &engine_weak_resource_vtable,
	}
	return &self.weak_resource_handle
}

// Gives up the weak reference.
@(private = "file")
engine_weak_resource_destroy :: proc(self: ^Engine_Weak_Resource) {
	support.weak_release(&self.resource)
}

@(private = "file", rodata)
engine_weak_resource_vtable := mln_plugin.Weak_Resource_Handle_VTable {
	is_alive = engine_weak_resource_is_alive,
}

// Whether the layer resource has a strong reference left.
@(private = "file")
engine_weak_resource_is_alive :: proc(handle: ^mln_plugin.Weak_Resource_Handle) -> bool {
	header := container_of(handle, Engine_Weak_Resource, "weak_resource_handle").resource.header
	return header != nil && support.arc_strong_count(header) > 0
}

// A loaded, decoded layer resource lent to a plugin, released with this box.
// Crosses threads.
@(private)
Engine_Loaded_Resource :: struct {
	loaded_resource_handle: mln_plugin.Loaded_Resource,
	id:                     mln_plugin.Resource_Id,
	inner:                  ^Decoded_Resource, // Strong.
	resource:               support.Weak(Layer_Resource), // Weak.
	allocator:              runtime.Allocator, // the box's
}

// A new block from `allocator`, which must be thread-safe; takes ownership of
// both references. Free it with `mln_plugin.loaded_resource_destroy`.
@(private, require_results)
engine_loaded_resource_create :: proc(
	id: mln_plugin.Resource_Id,
	inner: ^Decoded_Resource,
	resource: support.Weak(Layer_Resource),
	allocator := context.allocator,
) -> ^mln_plugin.Loaded_Resource {
	self := new(Engine_Loaded_Resource, allocator)
	self^ = {
		loaded_resource_handle = {vtable = &engine_loaded_resource_vtable},
		id = id,
		inner = inner,
		resource = resource,
		allocator = allocator,
	}
	return &self.loaded_resource_handle
}

@(private = "file", rodata)
engine_loaded_resource_vtable := mln_plugin.Loaded_Resource_VTable {
	id           = engine_loaded_resource_id,
	buffer_count = engine_loaded_resource_buffer_count,
	buffer       = engine_loaded_resource_buffer,
	image_count  = engine_loaded_resource_image_count,
	image        = engine_loaded_resource_image,
	downgrade    = engine_loaded_resource_downgrade,
	destroy      = engine_loaded_resource_destroy,
}

// Gives up the decoded resource, then the weak reference, and frees the box.
@(private = "file")
engine_loaded_resource_destroy :: proc(handle: ^mln_plugin.Loaded_Resource) {
	self := container_of(handle, Engine_Loaded_Resource, "loaded_resource_handle")
	support.arc_release(self.inner)
	support.weak_release(&self.resource)
	free(self, self.allocator)
}

@(private = "file")
engine_loaded_resource_id :: proc(handle: ^mln_plugin.Loaded_Resource) -> mln_plugin.Resource_Id {
	return container_of(handle, Engine_Loaded_Resource, "loaded_resource_handle").id
}

@(private = "file")
engine_loaded_resource_buffer_count :: proc(handle: ^mln_plugin.Loaded_Resource) -> int {
	return len(container_of(handle, Engine_Loaded_Resource, "loaded_resource_handle").inner.buffers)
}

// Borrows `handle`; nil out of range, never for an empty buffer.
@(private = "file")
engine_loaded_resource_buffer :: proc(handle: ^mln_plugin.Loaded_Resource, index: int) -> []u8 {
	buffers := container_of(handle, Engine_Loaded_Resource, "loaded_resource_handle").inner.buffers[:]
	if index < 0 || index >= len(buffers) {
		return nil
	}
	return some_bytes(buffers[index].bytes[:])
}

@(private = "file")
engine_loaded_resource_image_count :: proc(handle: ^mln_plugin.Loaded_Resource) -> int {
	return len(container_of(handle, Engine_Loaded_Resource, "loaded_resource_handle").inner.images)
}

// The result borrows `handle`.
@(private = "file")
engine_loaded_resource_image :: proc(
	handle: ^mln_plugin.Loaded_Resource,
	index: int,
) -> (
	image: mln_plugin.Decoded_Image,
	ok: bool,
) {
	images := container_of(handle, Engine_Loaded_Resource, "loaded_resource_handle").inner.images[:]
	if index < 0 || index >= len(images) {
		return {}, false
	}
	img := &images[index]
	return {
			width = img.width,
			height = img.height,
			alpha = .Premultiplied if img.premultiplied else .Straight,
			pixels = img.pixels[:],
		},
		true
}

// The weak resource is from `context.allocator`, which must be thread-safe; free
// it with `mln_plugin.weak_resource_destroy`.
@(private = "file")
engine_loaded_resource_downgrade :: proc(
	handle: ^mln_plugin.Loaded_Resource,
) -> (
	weak: mln_plugin.Weak_Resource,
	err: mln_plugin.Error,
) {
	self := container_of(handle, Engine_Loaded_Resource, "loaded_resource_handle")
	return {id = self.id, handle = engine_weak_resource_create(support.weak_clone(self.resource))}, nil
}

// Stack-built; its string and slice are borrowed: valid until the plugin's
// `decode_resource` returns.
@(private)
Engine_Resource_Decode_Cx :: struct {
	resource_decode_cx_backend: mln_plugin.Resource_Decode_Cx,
	kind:                       u32,
	url:                        string,
	bytes:                      []u8,
}

// Lend it as `&cx.resource_decode_cx_backend`.
@(private, require_results)
engine_resource_decode_cx_make :: proc(kind: u32, url: string, bytes_: []u8) -> Engine_Resource_Decode_Cx {
	return {
		resource_decode_cx_backend = {vtable = &engine_resource_decode_cx_vtable},
		kind = kind,
		url = url,
		bytes = bytes_,
	}
}

@(private = "file", rodata)
engine_resource_decode_cx_vtable := mln_plugin.Resource_Decode_Cx_VTable {
	kind  = engine_resource_decode_cx_kind,
	url   = engine_resource_decode_cx_url,
	bytes = engine_resource_decode_cx_bytes,
}

@(private = "file")
engine_resource_decode_cx_kind :: proc(backend: ^mln_plugin.Resource_Decode_Cx) -> u32 {
	return container_of(backend, Engine_Resource_Decode_Cx, "resource_decode_cx_backend").kind
}

@(private = "file")
engine_resource_decode_cx_url :: proc(backend: ^mln_plugin.Resource_Decode_Cx) -> string {
	return container_of(backend, Engine_Resource_Decode_Cx, "resource_decode_cx_backend").url
}

@(private = "file")
engine_resource_decode_cx_bytes :: proc(backend: ^mln_plugin.Resource_Decode_Cx) -> []u8 {
	return container_of(backend, Engine_Resource_Decode_Cx, "resource_decode_cx_backend").bytes
}

@(private)
Engine_Resource_Builder :: struct {
	resource_builder_backend: mln_plugin.Resource_Builder,
	out:                      ^Resource_Decode_Builder, // Borrowed: valid until the plugin's `decode_resource` returns.
}

// Lend it as `&b.resource_builder_backend`.
@(private, require_results)
engine_resource_builder_make :: proc(out: ^Resource_Decode_Builder) -> Engine_Resource_Builder {
	return {resource_builder_backend = {vtable = &engine_resource_builder_vtable}, out = out}
}

@(private = "file", rodata)
engine_resource_builder_vtable := mln_plugin.Resource_Builder_VTable {
	set_layout        = engine_resource_builder_set_layout,
	add_buffer        = engine_resource_builder_add_buffer,
	add_encoded_image = engine_resource_builder_add_encoded_image,
}

@(private = "file")
engine_resource_builder_set_layout :: proc(backend: ^mln_plugin.Resource_Builder, bytes_: []u8) -> mln_plugin.Error {
	self := container_of(backend, Engine_Resource_Builder, "resource_builder_backend")
	resource_decode_builder_set_layout(self.out, bytes_)
	return nil
}

@(private = "file")
engine_resource_builder_add_buffer :: proc(
	backend: ^mln_plugin.Resource_Builder,
	bytes_: []u8,
) -> (
	index: int,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Resource_Builder, "resource_builder_backend")
	return resource_decode_builder_add_buffer(self.out, bytes_), nil
}

@(private = "file")
engine_resource_builder_add_encoded_image :: proc(
	backend: ^mln_plugin.Resource_Builder,
	bytes_: []u8,
	alpha: mln_plugin.Image_Alpha,
) -> (
	index: int,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Resource_Builder, "resource_builder_backend")
	return resource_decode_builder_add_encoded_image(self.out, bytes_, alpha == .Premultiplied), nil
}

@(private)
Engine_Resources :: struct {
	resources_backend: mln_plugin.Resources,
	inner:             ^Resources, // Borrowed: valid until the plugin's hook returns.
}

// Lend it as `&res.resources_backend`.
@(private, require_results)
engine_resources_make :: proc(inner: ^Resources) -> Engine_Resources {
	return {resources_backend = {vtable = &engine_resources_vtable}, inner = inner}
}

@(private = "file", rodata)
engine_resources_vtable := mln_plugin.Resources_VTable {
	create_program          = engine_resources_create_program,
	create_ground_heights   = engine_resources_create_ground_heights,
	create_vertices         = engine_resources_create_vertices,
	create_dynamic_vertices = engine_resources_create_dynamic_vertices,
	update_vertices         = engine_resources_update_vertices,
	create_indexes          = engine_resources_create_indexes,
	quad_indexes            = engine_resources_quad_indexes,
	create_texture          = engine_resources_create_texture,
	write_texture           = engine_resources_write_texture,
	write_texture_region    = engine_resources_write_texture_region,
	create_target           = engine_resources_create_target,
	target_set_size         = engine_resources_target_set_size,
	target_holds            = engine_resources_target_holds,
	create_mesh             = engine_resources_create_mesh,
	mesh_set_texture        = engine_resources_mesh_set_texture,
	mesh_set_sampler        = engine_resources_mesh_set_sampler,
	mesh_set_paint          = engine_resources_mesh_set_paint,
	mesh_bind_vertices      = engine_resources_mesh_bind_vertices,
	apply_ground_heights    = engine_resources_apply_ground_heights,
}

@(private = "file")
engine_resources_create_program :: proc(
	backend: ^mln_plugin.Resources,
	desc: ^mln_plugin.Program_Desc,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	return create_program(desc)
}

@(private = "file")
engine_resources_create_ground_heights :: proc(
	backend: ^mln_plugin.Resources,
) -> (
	heights: ^mln_plugin.Ground_Heights,
	err: mln_plugin.Error,
) {
	return engine_ground_heights_create({}), nil
}

@(private = "file")
engine_resources_create_vertices :: proc(
	backend: ^mln_plugin.Resources,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	buffer: ^mln_plugin.Vertex_Buffer,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Resources, "resources_backend")
	validate_vertex_bytes(bytes_, vertex_count, stride) or_return
	return engine_vertex_buffer_create(resources_vertices(self.inner, bytes_)), nil
}

@(private = "file")
engine_resources_create_dynamic_vertices :: proc(
	backend: ^mln_plugin.Resources,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	buffer: ^mln_plugin.Vertex_Buffer,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Resources, "resources_backend")
	validate_vertex_bytes(bytes_, vertex_count, stride) or_return
	return engine_vertex_buffer_create(resources_dynamic_vertices(self.inner, bytes_)), nil
}

// False for a buffer that another host made.
@(private = "file")
engine_resources_update_vertices :: proc(
	backend: ^mln_plugin.Resources,
	buffer: ^mln_plugin.Vertex_Buffer,
	bytes_: []u8,
) -> bool {
	self := container_of(backend, Engine_Resources, "resources_backend")
	vb, err := downcast_vertex_buffer(buffer)
	if err != nil {
		return false
	}
	return resources_update_vertices(self.inner, vb, bytes_)
}

@(private = "file")
engine_resources_create_indexes :: proc(
	backend: ^mln_plugin.Resources,
	indexes: []u16,
) -> (
	buffer: ^mln_plugin.Index_Buffer,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Resources, "resources_backend")
	return engine_index_buffer_create(resources_indexes(self.inner, indexes)), nil
}

@(private = "file")
engine_resources_quad_indexes :: proc(
	backend: ^mln_plugin.Resources,
) -> (
	buffer: ^mln_plugin.Index_Buffer,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Resources, "resources_backend")
	return engine_index_buffer_create(resources_quad_indexes(self.inner)), nil
}

@(private = "file")
engine_resources_create_texture :: proc(
	backend: ^mln_plugin.Resources,
	format: mln_plugin.Texture_Format,
	sampler: mln_plugin.Sampler_State,
) -> (
	texture: ^mln_plugin.Texture,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Resources, "resources_backend")
	tex := resources_texture(self.inner, to_texture_format(format), to_sampler(sampler))
	return engine_texture_create(tex), nil
}

@(private = "file")
engine_resources_write_texture :: proc(
	backend: ^mln_plugin.Resources,
	texture: ^mln_plugin.Texture,
	data: []u8,
	width: u32,
	height: u32,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Resources, "resources_backend")
	tex := downcast_texture(texture) or_return
	if err := resources_write_texture(self.inner, tex, data, {width, height}); err != nil {
		return mln_plugin.error_native(draw_error_message("write_texture failed", err))
	}
	return nil
}

@(private = "file")
engine_resources_write_texture_region :: proc(
	backend: ^mln_plugin.Resources,
	texture: ^mln_plugin.Texture,
	data: []u8,
	x: u32,
	y: u32,
	width: u32,
	height: u32,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Resources, "resources_backend")
	tex := downcast_texture(texture) or_return
	size := mln_gfx.Size{width, height}
	if err := resources_write_texture_region(self.inner, tex, data, x, y, size); err != nil {
		return mln_plugin.error_native(draw_error_message("write_texture_region failed", err))
	}
	return nil
}

@(private = "file")
engine_resources_create_target :: proc(
	backend: ^mln_plugin.Resources,
	width: u32,
	height: u32,
	channel_type: mln_plugin.Texture_Channel_Type,
	clear_color: mln_plugin.Color,
) -> (
	target: ^mln_plugin.Target,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Resources, "resources_backend")
	clear_ := mln_gfx.Rgba{clear_color.r, clear_color.g, clear_color.b, clear_color.a}
	inner := resources_target(self.inner, {width, height}, to_channel_type(channel_type), clear_)
	return engine_target_create(inner), nil
}

@(private = "file")
engine_resources_target_set_size :: proc(
	backend: ^mln_plugin.Resources,
	target: ^mln_plugin.Target,
	width: u32,
	height: u32,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Resources, "resources_backend")
	inner := downcast_target(target) or_return
	target_set_size(inner, self.inner, {width, height})
	return nil
}

// False for a target that another host made.
@(private = "file")
engine_resources_target_holds :: proc(backend: ^mln_plugin.Resources, target: ^mln_plugin.Target) -> bool {
	self := container_of(backend, Engine_Resources, "resources_backend")
	inner, err := downcast_target(target)
	if err != nil {
		return false
	}
	return target_holds(inner, self.inner)
}

// Fails for a texture slot that `desc.textures` binds twice.
@(private = "file")
engine_resources_create_mesh :: proc(
	backend: ^mln_plugin.Resources,
	desc: ^mln_plugin.Mesh_Desc,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Resources, "resources_backend")
	made: Mesh_Desc
	// `resources_mesh` takes it over, which leaves nothing here to destroy.
	defer mesh_desc_destroy(&made)
	program := downcast_program(desc.program) or_return
	variant := to_projection_variant(desc.projection_variant)
	made.color_mode = to_color_mode(desc.color_mode)
	made.cull_face_mode = to_cull_face_mode(desc.cull_face_mode)
	made.mode = to_draw_mode(desc.draw_mode)
	made.indexes = store_shared_clone(downcast_index_buffer(desc.indexes) or_return)

	made.vertices = make([dynamic]Vertex_Binding, 0, len(desc.vertex_bindings) + 1)
	for &binding in desc.vertex_bindings {
		append(&made.vertices, convert_vertex_binding(program, &binding) or_return)
	}

	if len(desc.instance_bindings) != 0 {
		made.instances = make([dynamic]Vertex_Binding, 0, len(desc.instance_bindings) + 1)
	}
	instances, instanced := &made.instances.?
	for &binding in desc.instance_bindings {
		append(instances, convert_vertex_binding(program, &binding) or_return)
	}

	uniforms: Uniforms
	if desc.paint_attributes != nil {
		paint := downcast_paint_attributes(desc.paint_attributes) or_return
		uniforms = paint.uniforms
		it := paint_attributes_bindings(paint)
		for paint_binding in paint_attributes_bindings_next(&it) {
			append(instances if instanced else &made.vertices, vertex_binding_clone(paint_binding))
		}
	}

	made.shader = resources_shader_key(self.inner, program, uniforms, variant)
	for define in desc.extra_defines {
		if define == "" {
			continue
		}
		name, value, _ := support.split_once(define, "=")
		key, invalid := mln_gfx.shader_key_with_named_define(made.shader, name, value)
		made.shader = key
		if invalid != nil {
			message := strings.builder_make(context.temp_allocator)
			strings.write_string(&message, "mesh_desc.extra_defines: ")
			mln_gfx.invalid_define_format(&message, invalid)
			return {}, mln_plugin.error_invalid_argument(strings.to_string(message))
		}
	}

	made.ranges = make([dynamic]Draw_Range, 0, len(desc.ranges))
	for range in desc.ranges {
		append(&made.ranges, to_draw_range(range))
	}

	for binding in desc.textures {
		slot := &made.textures[to_texture_slot(binding.slot) or_return]
		texture := downcast_texture(binding.texture) or_return
		if slot^ != nil {
			return {}, mln_plugin.error_invalid_argumentf("mesh_desc.textures binds slot %d twice", u32(binding.slot))
		}
		slot^ = store_shared_clone(texture)
	}

	made.vertex_count = desc.vertex_count
	mesh = engine_mesh_create(resources_mesh(self.inner, made))
	made = {}
	return mesh, nil
}

// A nil `texture` leaves the slot without one.
@(private = "file")
engine_resources_mesh_set_texture :: proc(
	backend: ^mln_plugin.Resources,
	mesh: ^mln_plugin.Mesh,
	slot: mln_plugin.Texture_Slot,
	texture: ^mln_plugin.Texture,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Resources, "resources_backend")
	texture_slot := to_texture_slot(slot) or_return
	inner := downcast_mesh(mesh) or_return
	tex: ^Texture
	if texture != nil {
		tex = downcast_texture(texture) or_return
	}
	objects_mesh_set_texture(inner, self.inner, texture_slot, tex)
	return nil
}

@(private = "file")
engine_resources_mesh_set_sampler :: proc(
	backend: ^mln_plugin.Resources,
	mesh: ^mln_plugin.Mesh,
	slot: mln_plugin.Texture_Slot,
	sampler: mln_plugin.Sampler_State,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Resources, "resources_backend")
	texture_slot := to_texture_slot(slot) or_return
	inner := downcast_mesh(mesh) or_return
	objects_mesh_set_sampler(inner, self.inner, texture_slot, to_sampler(sampler))
	return nil
}

@(private = "file")
engine_resources_mesh_set_paint :: proc(
	backend: ^mln_plugin.Resources,
	mesh: ^mln_plugin.Mesh,
	paint: ^mln_plugin.Paint_Attributes,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Resources, "resources_backend")
	inner := downcast_mesh(mesh) or_return
	attributes := downcast_paint_attributes(paint) or_return
	it := paint_attributes_bindings(attributes)
	for binding in paint_attributes_bindings_next(&it) {
		objects_mesh_set_paint(inner, self.inner, binding)
	}
	return nil
}

@(private = "file")
engine_resources_mesh_bind_vertices :: proc(
	backend: ^mln_plugin.Resources,
	mesh: ^mln_plugin.Mesh,
	binding: ^mln_plugin.Vertex_Binding,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Resources, "resources_backend")
	inner := downcast_mesh(mesh) or_return
	converted := convert_vertex_binding(inner.program, binding) or_return
	defer vertex_binding_destroy(&converted)
	objects_mesh_bind_vertices(inner, self.inner, &converted)
	return nil
}

// Does nothing in a frame without a ground.
@(private = "file")
engine_resources_apply_ground_heights :: proc(
	backend: ^mln_plugin.Resources,
	heights: ^mln_plugin.Ground_Heights,
	mesh: ^mln_plugin.Mesh,
	frame: ^mln_plugin.Frame,
	tile_id: mln_plugin.Tile_Id,
	attribute_name: string,
	centers: [][2]i16,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Resources, "resources_backend")
	inner_heights := downcast_ground_heights(heights) or_return
	inner_mesh := downcast_mesh(mesh) or_return
	static_attr := resolve_attribute_name(inner_mesh.program, attribute_name) or_return
	tile := unwrapped_tile_id(tile_id) or_return
	token := mln_plugin.frame_ground_token(frame)
	if token.ptr == nil {
		return nil
	}
	defer support.erased_destroy(&token)
	ground, ok := support.erased_get(token, ^Frame_Ground)
	if !ok {
		return mln_plugin.error_invalid_argument("frame does not belong to the mln_engine host")
	}
	vb, stands := ground_heights_stand(inner_heights, self.inner, ground^, tile, centers)
	if !stands {
		return nil
	}
	defer vertex_buffer_destroy(&vb)
	binding := height_binding(&vb, static_attr)
	defer vertex_binding_destroy(&binding)
	// `objects_mesh_set_paint` binds into `instance_attributes` on instanced
	// meshes and `vertex_attributes` otherwise.
	objects_mesh_set_paint(inner_mesh, self.inner, &binding)
	return nil
}

@(private)
Engine_Paint_Resources :: struct {
	paint_resources_backend: mln_plugin.Paint_Resources_Backend,
	resources:               ^Paint_Resources, // Borrowed: valid until the plugin's hook returns.
}

// Lend it as `&paint_resources.paint_resources_backend`.
@(private, require_results)
engine_paint_resources_make :: proc(resources: ^Paint_Resources) -> Engine_Paint_Resources {
	return {paint_resources_backend = {vtable = &engine_paint_resources_vtable}, resources = resources}
}

@(private = "file", rodata)
engine_paint_resources_vtable := mln_plugin.Paint_Resources_Backend_VTable {
	paint_resource = engine_paint_resources_paint_resource,
}

// Free the result with `mln_plugin.loaded_resource_destroy`.
@(private = "file")
engine_paint_resources_paint_resource :: proc(
	backend: ^mln_plugin.Paint_Resources_Backend,
	paint_slot: u32,
) -> ^mln_plugin.Loaded_Resource {
	self := container_of(backend, Engine_Paint_Resources, "paint_resources_backend")
	return loaded_resource_of(paint_resources_get(self.resources, paint_slot))
}

// `resource` lent to a plugin, once its file has loaded; nil for no resource,
// or for one that hasn't. Free the result with
// `mln_plugin.loaded_resource_destroy`.
@(private, require_results)
loaded_resource_of :: proc(resource: ^Layer_Resource) -> ^mln_plugin.Loaded_Resource {
	if resource == nil {
		return nil
	}
	id, inner, ok := layer_resource_loaded(resource)
	if !ok {
		return nil
	}
	return engine_loaded_resource_create(mln_plugin.Resource_Id(id), inner, support.arc_downgrade(resource))
}

// `bytes_`, not nil where it is empty: nil says that there are none.
@(private, require_results)
some_bytes :: proc(bytes_: []u8) -> []u8 {
	if raw_data(bytes_) == nil {
		@(static, rodata)
		empty_storage: [1]u8
		return empty_storage[:0]
	}
	return bytes_
}
