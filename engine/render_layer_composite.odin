package mln_engine

import "base:runtime"
import "core:mem"
import "core:slice"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// Layers drawn as a whole: a layer with `fill-layer-opacity` or
// `line-layer-opacity` below 1, or with a `*-layer-blend` other than
// `normal`, draws into a texture of the frame's size, which is then
// composited onto the frame with that opacity and blend. Its features
// overlap within the texture as they would on the frame, so the opacity and
// blend apply once to the layer rather than to each feature.
//
// A translucent fill extrusion layer draws the same way, opaque, where the
// texture's pass can test and write the frame's depth: the nearest of its
// surfaces then covers each pixel once, behind and in front of the other
// layers' 3D geometry as on the frame.
//
// `screen` and `plus-lighter` are blend functions. The other blends are
// computed in the shader against the backdrop, which a pass can't sample
// while it draws into it: a frame with such a layer draws into a texture of
// its own, copied into a second texture before each such layer and onto the
// frame's target at the end. Where the frame's depth and stencil draw only
// with its target's color, as a window's or a canvas's do, that frame draws
// with a depth and stencil of the composite's own.

// The binding of the `Layer_Composite_UBO` that the draws bind.
//
// It, the texture slots and the attribute's location below are precomputed;
// `port__render__layer_composite__const_asserts` looks them up in
// `programs_layer_composite`.
@(private = "file")
PROPS_ID :: mln_gfx.FIRST_UNIFORM_ID

// The key of the pipeline of the quad of `shader`, which composites a
// texture onto a pass into `targets` with `blend`, testing `depth`. Returns
// memory from `allocator`; free with `mln_gfx.pipeline_key_destroy`.
@(private = "file", require_results)
quad_pipeline_key :: proc(
	shader: mln_gfx.Shader_Id,
	blend: mln_gfx.Blend_Function,
	depth: mln_gfx.Depth_Mode,
	targets: mln_gfx.Target_Formats,
	allocator := context.allocator,
) -> mln_gfx.Pipeline_Key {
	depth_ := depth
	stencil := mln_gfx.STENCIL_MODE_DISABLED
	return {
		shader = shader,
		vertex_buffers = slice.clone_to_dynamic([]mln_gfx.Vertex_Buffer_Layout{layout(allocator)}, allocator),
		state = {
			primitive = .Triangles,
			cull = mln_gfx.CULL_FACE_MODE_DISABLED,
			blend = blend,
			color_mask = mln_gfx.COLOR_MODE_ALPHA_BLENDED.mask,
			depth = mln_gfx.depth_state_from_depth_mode(&depth_),
			stencil = mln_gfx.stencil_state_from_stencil_mode(&stencil),
		},
		targets = targets,
	}
}

// The format of the texture a composited layer draws into: its colors are
// premultiplied, as the frame's are.
@(private = "file")
COLOR :: mln_gfx.Texture_Format.Rgba8_Unorm
// The format of its depth and stencil, which the layer's tile clipping and
// depth tests read as they would the frame's.
@(private = "file")
DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth24_Plus_Stencil8

// The slots of the layer's texture and of the frame's behind it.
@(private = "file")
IMAGE_SLOT :: mln_gfx.Texture_Slot(0)
@(private = "file")
BACKDROP_SLOT :: mln_gfx.Texture_Slot(1)

// The program's location of the vertices' attribute.
@(private = "file")
POS_LOCATION :: u32(0)

when ODIN_TEST {
	// The file's precomputed lookups, some of whose names other files' share,
	// for the test that looks them up again.
	@(private)
	LAYER_COMPOSITE_PROPS_ID :: PROPS_ID
	@(private)
	LAYER_COMPOSITE_IMAGE_SLOT :: IMAGE_SLOT
	@(private)
	LAYER_COMPOSITE_BACKDROP_SLOT :: BACKDROP_SLOT
	@(private)
	LAYER_COMPOSITE_POS_LOCATION :: POS_LOCATION
}

// The vertex layout of the quad that covers the frame: a corner of the unit
// square in two shorts. Returns memory from `allocator`; free with
// `mln_gfx.vertex_buffer_layout_destroy`.
@(private = "file", require_results)
layout :: proc(allocator := context.allocator) -> mln_gfx.Vertex_Buffer_Layout {
	return {
		stride = 4,
		step = .Vertex,
		attributes = slice.clone_to_dynamic(
			[]mln_gfx.Vertex_Attribute{{location = POS_LOCATION, format = .Short2, offset = 0}},
			allocator,
		),
	}
}

// How a draw group's draws composite onto the frame, after they draw
// into a texture of their own.
Composite :: struct {
	opacity:     f32,
	blend:       mln_style.Layer_Blend_Type,
	// Whether the draws test and write the frame's depth and stencil rather
	// than the texture's own, as a 3D layer's do: they and the other
	// layers' 3D draws then hide each other as they would on the frame.
	frame_depth: bool,
}

// Source-over without an additional opacity change.
@(private)
COMPOSITE_NORMAL :: Composite {
	opacity = 1.0,
	blend   = .Normal,
}

// How a layer with the layer opacity `opacity` and the layer blend
// `blend` composites, with a depth and stencil of its own: nil for
// an opaque layer of the `normal` blend, which draws straight onto the
// frame.
@(require_results)
composite_of :: proc(opacity: f32, blend: mln_style.Layer_Blend_Type) -> Maybe(Composite) {
	if opacity < 1.0 || blend != .Normal {
		return Composite{opacity = opacity, blend = blend}
	}
	return nil
}

// The blend the shader computes: none for the blends a blend function
// expresses.
@(private = "file", require_results)
composite_shader_blend :: proc(self: Composite) -> Layer_Composite_Blend_Mode {
	switch self.blend {
	case .Normal, .Screen, .Plus_Lighter:
		return .None
	case .Multiply:
		return .Multiply
	case .Overlay:
		return .Overlay
	case .Color:
		return .Color
	case .Luminosity:
		return .Luminosity
	case .Hard_Light:
		return .Hard_Light
	case .Difference:
		return .Difference
	case .Exclusion:
		return .Exclusion
	case .Darken:
		return .Darken
	case .Lighten:
		return .Lighten
	case .Soft_Light:
		return .Soft_Light
	case .Color_Dodge:
		return .Color_Dodge
	case .Color_Burn:
		return .Color_Burn
	case .Hue:
		return .Hue
	case .Saturation:
		return .Saturation
	}
	return {} // `blend` came from outside the enum
}

// The blend function that composites the shader's color: on premultiplied
// colors, and a replacement where the shader blends with the backdrop.
@(private = "file", require_results)
composite_blend_function :: proc(self: Composite) -> mln_gfx.Blend_Function {
	#partial switch self.blend {
	case .Normal:
		return mln_gfx.COLOR_MODE_ALPHA_BLENDED.blend_function
	case .Screen:
		return mln_gfx.COLOR_MODE_SCREEN.blend_function
	case .Plus_Lighter:
		return mln_gfx.COLOR_MODE_ADDITIVE.blend_function
	}
	return mln_gfx.Blend_Function_Replace{}
}

// Whether a layer that composites with `blend` blends with the backdrop,
// a copy of the frame beneath it, in the shader.
@(private, require_results)
reads_backdrop :: proc(blend: mln_style.Layer_Blend_Type) -> bool {
	return composite_shader_blend({opacity = 1.0, blend = blend}) != .None
}

// A texture that passes draw into and draws sample, with the sampler
// they sample it with. Free it with `texture_destroy`.
@(private = "file")
Texture :: struct {
	texture: Gpu_Texture, // Owned.
	sampler: mln_gfx.Sampler_Id,
}

// Free the texture with `texture_destroy`.
@(private = "file")
texture_make :: proc(
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	size: mln_gfx.Size,
	format: mln_gfx.Texture_Format,
) -> (
	texture: Texture,
	err: mln_gfx.Gpu_Error,
) {
	desc := mln_gfx.Texture_Desc {
		label = "render target",
		size = size,
		format = format,
		usage = {sampled = true, render_target = true, copy_src = true},
		sample_count = 1,
	}
	bytes := int(size.width) * int(size.height) * int(mln_gfx.texture_format_bytes_per_texel(format) or_else 4)
	made := resources_device_texture(&context_.device, gpu, &desc, bytes) or_return
	sampler, sampler_err := draw_context_sampler(context_, gpu, mln_gfx.SAMPLER_STATE_DEFAULT)
	if sampler_err != nil {
		gpu_texture_destroy(&made)
		return {}, sampler_err
	}
	return {texture = made, sampler = sampler}, nil
}

@(private = "file")
texture_destroy :: proc(self: ^Texture) {
	gpu_texture_destroy(&self.texture)
	self^ = {}
}

// The textures a composited layer draws into, of one size. Free it with
// `target_destroy`.
@(private = "file")
Target :: struct {
	size:          mln_gfx.Size,
	color:         Texture, // Owned.
	// What the layers that draw with a multisampled frame's depth and stencil
	// draw into, which resolves into `color`.
	msaa_color:    Maybe(Multisampled_Color), // Owned.
	// The depth and stencil of the layers that don't draw with the frame's,
	// from the first frame that composites one.
	depth_stencil: Maybe(Gpu_Texture), // Owned.
}

@(private = "file")
Multisampled_Color :: struct {
	texture:      Gpu_Texture, // Owned.
	sample_count: u8,
	transient:    bool,
}

@(private = "file")
target_destroy :: proc(self: ^Target) {
	texture_destroy(&self.color)
	target_destroy_msaa_color(self)
	if depth_stencil, ok := &self.depth_stencil.?; ok {
		gpu_texture_destroy(depth_stencil)
	}
	self^ = {}
}

@(private = "file")
target_destroy_msaa_color :: proc(self: ^Target) {
	if color, ok := &self.msaa_color.?; ok {
		gpu_texture_destroy(&color.texture)
	}
	self.msaa_color = nil
}

// An intermediate frame that preserves destination alpha or supplies the
// backdrop for a shader blend. Only shader blends need the second texture. Free
// it with `frame_copy_destroy`.
@(private = "file")
Frame_Copy :: struct {
	formats:       Frame_Copy_Formats,
	frame:         Texture, // Owned.
	size:          mln_gfx.Size,
	backdrop:      Maybe(Texture), // Owned.
	depth_stencil: Maybe(Gpu_Texture), // Owned.
}

@(private = "file")
frame_copy_destroy :: proc(self: ^Frame_Copy) {
	texture_destroy(&self.frame)
	if backdrop, ok := &self.backdrop.?; ok {
		texture_destroy(backdrop)
	}
	if depth_stencil, ok := &self.depth_stencil.?; ok {
		gpu_texture_destroy(depth_stencil)
	}
	self^ = {}
}

// The frame's texture of `size`, its backdrop where a shader blend needs one,
// and a depth and stencil of its own where `formats` has their format.
@(private = "file")
frame_copy_make :: proc(
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	size: mln_gfx.Size,
	formats: Frame_Copy_Formats,
	needs_backdrop: bool,
) -> (
	frame: Frame_Copy,
	err: mln_gfx.Gpu_Error,
) {
	made := Frame_Copy {
		formats = formats,
		size    = size,
	}
	defer if err != nil {
		frame_copy_destroy(&made)
	}
	made.frame = texture_make(gpu, context_, size, formats.color) or_return
	if needs_backdrop {
		made.backdrop = texture_make(gpu, context_, size, formats.color) or_return
	}
	if format, ok := formats.depth_stencil.?; ok {
		made.depth_stencil = resources_device_attachment(
			&context_.device,
			gpu,
			"frame depth and stencil",
			size,
			format,
		) or_return
	}
	return made, nil
}

// The formats of the intermediate frame attachments.
@(private)
Frame_Copy_Formats :: struct {
	// The frame's color, which the copy takes.
	color:         mln_gfx.Texture_Format,
	// A depth and stencil of the copy's own, where the frame's draw only
	// with its target's color; nil to draw with the frame's.
	depth_stencil: Maybe(mln_gfx.Texture_Format),
}

// The quad that covers the frame. Free it with `quad_destroy`.
@(private = "file")
Quad :: struct {
	vertices: Buffer, // Owned.
	indices:  Buffer, // Owned.
	geometry: Maybe(Owned(mln_gfx.Geometry_Id)), // Owned.
}

@(private = "file")
quad_destroy :: proc(self: ^Quad) {
	buffer_destroy(&self.vertices)
	buffer_destroy(&self.indices)
	if geometry, ok := &self.geometry.?; ok {
		owned_destroy(geometry)
	}
	self^ = {}
}

// The texture that the frame's composited layers draw into, one after
// another, and the draw that composites one onto the frame.
//
// Make it with `layer_composite_default`; free it with
// `layer_composite_destroy`. It is a movable value.
@(private)
Layer_Composite :: struct {
	shader:        Maybe(mln_gfx.Shader_Key), // Owned.
	shader_id:     Maybe(mln_gfx.Shader_Id),
	target:        Maybe(Target), // Owned.
	frame:         Maybe(Frame_Copy), // Owned.
	quad:          Maybe(Quad), // Owned.
	// The draw groups composited in the frame, by id, in the order of their
	// slots of `uniforms`.
	groups:        [dynamic]Draw_Groups_Composited, // Owned.
	// Each group's `Layer_Composite_UBO`, at an offset the GPU can bind, and
	// then the copy's: one write a frame.
	uniforms:      Maybe(Buffer), // Owned.
	// The bytes of `uniforms`, kept between frames.
	bytes:         [dynamic]u8, // Owned.
	// A projection the shader doesn't read, for the block that OpenGL's
	// prelude declares, which WebGL2 rejects a draw without a buffer for.
	projection:    Maybe(Buffer), // Owned.
	// The bindings of each slot of `uniforms`, and what they were made of:
	// the epoch of the frame's buffers, the textures and the number of
	// slots, the last of which is the copy's. The composite drops them
	// when it replaces a buffer or texture they bind.
	bindings:      [dynamic]Owned(mln_gfx.Bindings_Id), // Owned.
	bindings_made: Maybe(Layer_Composite_Bindings_Made),
	allocator:     runtime.Allocator, // the lists'
}

// What `Layer_Composite.bindings` were made of, which is the epoch of the
// frame's buffers, the layer's texture, the frame's, and the number of slots.
// Compared with `==`.
@(private = "file")
Layer_Composite_Bindings_Made :: struct {
	epoch:         u64,
	layer_texture: mln_gfx.Texture_Id,
	frame_texture: Maybe(mln_gfx.Texture_Id),
	slot_count:    int,
}

// No textures and no groups, whose lists grow in memory from `allocator`. Free
// it with `layer_composite_destroy`.
@(private, require_results)
layer_composite_default :: proc(allocator := context.allocator) -> Layer_Composite {
	return {
		groups = make([dynamic]Draw_Groups_Composited, allocator),
		bytes = make([dynamic]u8, allocator),
		bindings = make([dynamic]Owned(mln_gfx.Bindings_Id), allocator),
		allocator = allocator,
	}
}

@(private)
layer_composite_destroy :: proc(self: ^Layer_Composite) {
	if shader, ok := &self.shader.?; ok {
		mln_gfx.shader_key_destroy(shader)
	}
	layer_composite_destroy_target(self)
	layer_composite_destroy_frame(self)
	layer_composite_destroy_quad(self)
	delete(self.groups)
	if uniforms, ok := &self.uniforms.?; ok {
		buffer_destroy(uniforms)
	}
	delete(self.bytes)
	if projection, ok := &self.projection.?; ok {
		buffer_destroy(projection)
	}
	layer_composite_destroy_bindings(self)
	delete(self.bindings)
	self^ = {}
}

// Gives up the target, if there is one.
@(private = "file")
layer_composite_destroy_target :: proc(self: ^Layer_Composite) {
	if target, ok := &self.target.?; ok {
		target_destroy(target)
	}
	self.target = nil
}

// Gives up the intermediate frame, if there is one.
@(private = "file")
layer_composite_destroy_frame :: proc(self: ^Layer_Composite) {
	if frame, ok := &self.frame.?; ok {
		frame_copy_destroy(frame)
	}
	self.frame = nil
}

// Gives up the quad, if there is one.
@(private = "file")
layer_composite_destroy_quad :: proc(self: ^Layer_Composite) {
	if quad, ok := &self.quad.?; ok {
		quad_destroy(quad)
	}
	self.quad = nil
}

// How the draw group `group` composites in this frame; `ok` false where it
// doesn't.
@(private = "file", require_results)
layer_composite_composite_of :: proc(
	self: ^Layer_Composite,
	group: Simple_Identity,
) -> (
	composite: Composite,
	ok: bool,
) {
	for composited in self.groups {
		if composited.id == group {
			return composited.composite, true
		}
	}
	return {}, false
}

// The bytes from a slot of `Layer_Composite.uniforms` to the next: a
// `Layer_Composite_UBO` at an offset the GPU can bind.
@(private = "file", require_results)
layer_composite_stride :: proc(context_: ^Draw_Context) -> int {
	return support.next_multiple_of(size_of(Layer_Composite_UBO), int(context_.caps.buffer_offset_alignment))
}

// The frame's pass that a `Layer_Composite` composites onto.
@(private)
Composite_Frame :: struct {
	size:              mln_gfx.Size,
	formats:           Maybe(Frame_Copy_Formats),
	copy_for_alpha:    bool,
	sample_count:      u8,
	// Whether a multisampled color of the composite's can be transient: no
	// group's pass restarts.
	transient_msaa:    bool,
	// Whether the frame's depth and stencil draw with the composite's color.
	allow_frame_depth: bool,
}

// Prepare the layer targets and any intermediate frame needed for shader
// blends or for destination alpha on an opaque surface. Without `formats`,
// groups that need a shader blend fall back to `normal`.
@(private)
layer_composite_update :: proc(
	self: ^Layer_Composite,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	frame: Composite_Frame,
	groups: []Draw_Groups_Composited,
) {
	clear(&self.groups)
	if (len(groups) == 0 && !frame.copy_for_alpha) || mln_gfx.size_is_empty(frame.size) {
		layer_composite_destroy_textures(self)
		layer_composite_destroy_quad(self)
		return
	}
	if self.shader == nil {
		self.shader = draw_context_shader_key(context_, &programs_layer_composite, {}, .Mercator)
	}
	for group in groups {
		composite := group.composite
		if !frame.allow_frame_depth {
			composite.frame_depth = false
		}
		if frame.formats == nil && reads_backdrop(composite.blend) {
			composite.blend = .Normal
		}
		append(&self.groups, Draw_Groups_Composited{group.id, composite})
	}
	needs_backdrop := false
	for group in self.groups {
		if reads_backdrop(group.composite.blend) {
			needs_backdrop = true
			break
		}
	}
	frame := frame
	if !frame.copy_for_alpha && !needs_backdrop {
		frame.formats = nil
	}
	if err := layer_composite_make(self, gpu, context_, frame, needs_backdrop); err != nil {
		draw_context_fail(context_, draw_error_message("Making the layer composite's textures failed", err))
		clear(&self.groups)
		layer_composite_destroy_textures(self)
		return
	}

	stride := layer_composite_stride(context_)
	clear(&self.bytes)
	resize(&self.bytes, (len(self.groups) + 1) * stride)
	for slot in 0 ..= len(self.groups) {
		// The copy's, after the groups'.
		composite := COMPOSITE_NORMAL
		if slot < len(self.groups) {
			composite = self.groups[slot].composite
		}
		ubo := Layer_Composite_UBO {
			opacity = composite.opacity,
			blend   = i32(composite_shader_blend(composite)),
		}
		copy(self.bytes[slot * stride:], mem.ptr_to_bytes(&ubo))
	}
	if resources_device_write_uniforms(&context_.device, gpu, &self.uniforms, self.bytes[:], false) {
		layer_composite_destroy_bindings(self)
	}
	if self.projection == nil {
		projection: mln_gfx.Projection_UBO
		resources_device_write_uniforms(&context_.device, gpu, &self.projection, mem.ptr_to_bytes(&projection), false)
	}
}

// Drops the textures and the bindings that read them.
@(private = "file")
layer_composite_destroy_textures :: proc(self: ^Layer_Composite) {
	layer_composite_destroy_target(self)
	layer_composite_destroy_frame(self)
	layer_composite_destroy_bindings(self)
}

@(private = "file")
layer_composite_destroy_bindings :: proc(self: ^Layer_Composite) {
	for &bindings_ in self.bindings {
		owned_destroy(&bindings_)
	}
	clear(&self.bindings)
	self.bindings_made = nil
}

// Makes the target of the frame's size, unless it is made, with a depth and
// stencil of its own where a group draws with them and a multisampled color
// where one draws with those of a multisampled frame, the frame copy of
// `frame.formats` where there is one, and the quad.
@(private = "file")
layer_composite_make :: proc(
	self: ^Layer_Composite,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	frame: Composite_Frame,
	needs_backdrop: bool,
) -> mln_gfx.Gpu_Error {
	size := frame.size
	if len(self.groups) == 0 {
		layer_composite_destroy_target(self)
	} else if target, ok := &self.target.?; !ok || target.size != size {
		layer_composite_destroy_bindings(self)
		color := texture_make(gpu, context_, size, COLOR) or_return
		layer_composite_destroy_target(self)
		self.target = Target {
			size  = size,
			color = color,
		}
	}
	if target, ok := &self.target.?; ok {
		with_frame_depth, with_own_depth: bool
		for group in self.groups {
			if group.composite.frame_depth {
				with_frame_depth = true
			} else {
				with_own_depth = true
			}
		}
		if with_own_depth && target.depth_stencil == nil {
			target.depth_stencil = resources_device_attachment(
				&context_.device,
				gpu,
				"layer composite depth and stencil",
				size,
				DEPTH_STENCIL,
			) or_return
		}
		if frame.sample_count <= 1 || !with_frame_depth {
			target_destroy_msaa_color(target)
		} else if made, has_color := target.msaa_color.?;
		   !has_color || made.sample_count != frame.sample_count || made.transient != frame.transient_msaa {
			color := resources_device_multisampled_attachment(
				&context_.device,
				gpu,
				"layer composite msaa color",
				size,
				COLOR,
				frame.sample_count,
				frame.transient_msaa,
			) or_return
			target_destroy_msaa_color(target)
			target.msaa_color = Multisampled_Color {
				texture      = color,
				sample_count = frame.sample_count,
				transient    = frame.transient_msaa,
			}
		}
	}
	if formats, ok := frame.formats.?; !ok {
		if self.frame != nil {
			layer_composite_destroy_frame(self)
			layer_composite_destroy_bindings(self)
		}
	} else if made, has_frame := &self.frame.?;
	   !has_frame || made.formats != formats || made.size != size || (made.backdrop != nil) != needs_backdrop {
		layer_composite_destroy_frame(self)
		layer_composite_destroy_bindings(self)
		self.frame = frame_copy_make(gpu, context_, size, formats, needs_backdrop) or_return
	}
	if self.quad == nil {
		vertices := [4][2]i16{{0, 0}, {1, 0}, {0, 1}, {1, 1}}
		indices := render_static_data_quad_triangle_indices(context.temp_allocator)
		device := &context_.device
		vertex_buffer := resources_device_buffer(device, gpu, .Vertex, slice.reinterpret([]u8, vertices[:])) or_return
		index_buffer, index_err := resources_device_buffer(device, gpu, .Index, slice.reinterpret([]u8, indices[:]))
		if index_err != nil {
			buffer_destroy(&vertex_buffer)
			return index_err
		}
		self.quad = Quad {
			vertices = vertex_buffer,
			indices  = index_buffer,
		}
	}
	return nil
}

// The bytes of its textures: its target's color, depth and stencil,
// and the intermediate frame and its optional attachments.
@(private)
layer_composite_bytes :: proc(self: ^Layer_Composite) -> u64 {
	layer, frame_bytes: u64
	if target, ok := &self.target.?; ok {
		layer = attachment_bytes(target.size, COLOR)
		if color, multisampled := target.msaa_color.?; multisampled {
			layer += u64(color.sample_count) * attachment_bytes(target.size, COLOR)
		}
		if target.depth_stencil != nil {
			layer += attachment_bytes(target.size, DEPTH_STENCIL)
		}
	}
	if frame, ok := &self.frame.?; ok {
		frame_bytes = attachment_bytes(frame.size, frame.formats.color)
		if frame.backdrop != nil {
			frame_bytes *= 2
		}
		if format, has_depth := frame.formats.depth_stencil.?; has_depth {
			frame_bytes += attachment_bytes(frame.size, format)
		}
	}
	return layer + frame_bytes
}

// The intermediate color attachment, if the frame uses one.
@(private, require_results)
layer_composite_frame_texture :: proc(self: ^Layer_Composite) -> Maybe(mln_gfx.Texture_Id) {
	if frame, ok := &self.frame.?; ok {
		return frame.frame.texture.id
	}
	return nil
}

// The depth and stencil the frame draws with rather than its target's,
// where it draws into `layer_composite_frame_texture` and its
// target's draw only with the target's color.
@(private, require_results)
layer_composite_frame_depth_stencil :: proc(self: ^Layer_Composite) -> Maybe(mln_gfx.Texture_Id) {
	if frame, ok := &self.frame.?; ok {
		if depth_stencil, has_depth := &frame.depth_stencil.?; has_depth {
			return depth_stencil.id
		}
	}
	return nil
}

// The texture a pass whose draw groups are `groups` draws into rather
// than its own target: the frame copy's, where one of them blends in the
// shader in this frame; `ok` is false otherwise.
@(private, require_results)
layer_composite_frame_texture_for :: proc(
	self: ^Layer_Composite,
	groups: []Draw_Groups_Composited,
) -> (
	texture: mln_gfx.Texture_Id,
	ok: bool,
) {
	for group in groups {
		for composited in self.groups {
			if composited.id == group.id && reads_backdrop(composited.composite.blend) {
				return layer_composite_frame_texture(self).?
			}
		}
	}
	return
}

// The pass that copies the frame's texture into the backdrop before the
// draw group `group` composites; `ok` is false where it doesn't blend
// in the shader.
@(private, require_results)
layer_composite_backdrop_pass :: proc(self: ^Layer_Composite, group: Simple_Identity) -> (pass: Open_Pass, ok: bool) {
	frame := (&self.frame.?) or_return
	target := (&self.target.?) or_return
	composite := layer_composite_composite_of(self, group) or_return
	if !reads_backdrop(composite.blend) {
		return
	}
	backdrop := (&frame.backdrop.?) or_return
	pass = {
		label = "layer composite backdrop",
		color = mln_gfx.Color_Attachment{texture = backdrop.texture.id, load = {0.0, 0.0, 0.0, 0.0}},
		size = target.size,
		targets = {color = frame.formats.color, sample_count = 1},
	}
	return pass, true
}

// Whether the draw group `group` draws into the texture in this frame.
@(private, require_results)
layer_composite_composites :: proc(self: ^Layer_Composite, group: Simple_Identity) -> bool {
	_, found := layer_composite_composite_of(self, group)
	return self.target != nil && found
}

// Whether the draw group `group` reads a backdrop copy of the frame.
@(private, require_results)
layer_composite_reads_backdrop :: proc(self: ^Layer_Composite, group: Simple_Identity) -> bool {
	frame := (&self.frame.?) or_return
	composite := layer_composite_composite_of(self, group) or_return
	return frame.backdrop != nil && reads_backdrop(composite.blend)
}

// Whether the draw group `group` draws into the texture with the
// frame's depth and stencil rather than the texture's own.
@(private, require_results)
layer_composite_draws_with_frame_depth :: proc(self: ^Layer_Composite, group: Simple_Identity) -> bool {
	composite, found := layer_composite_composite_of(self, group)
	return found && composite.frame_depth
}

// The formats of the pass that draws the draw group `group` into the
// texture (`layer_composite_pass`), for a frame's pass of `frame`.
@(private)
layer_composite_group_targets :: proc(
	self: ^Layer_Composite,
	group: Simple_Identity,
	frame: mln_gfx.Target_Formats,
) -> mln_gfx.Target_Formats {
	if layer_composite_draws_with_frame_depth(self, group) {
		return {color = COLOR, depth_stencil = frame.depth_stencil, sample_count = frame.sample_count}
	}
	return {color = COLOR, depth_stencil = DEPTH_STENCIL, sample_count = 1}
}

// Starts compiling, through `gpu`, the pipeline that composites the
// draw group `group` onto a frame's pass of `frame`, as
// `paint_parameters_end_composited` composites it, where the layers
// test depth if `layer_depth_test`, as `draw_context_prepare_pipeline`
// does: the composite takes what the compile made. Makes the shader. The
// caller owns the job that this may append to `jobs`.
@(private)
layer_composite_prepare_pipeline :: proc(
	self: ^Layer_Composite,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	group: Simple_Identity,
	frame: mln_gfx.Target_Formats,
	layer_depth_test: bool,
	jobs: ^[dynamic]mln_gfx.Compile_Job,
) {
	shader, ok := &self.shader.?
	if !ok {
		return
	}
	composite, found := layer_composite_composite_of(self, group)
	if !found {
		return
	}
	blend := composite_blend_function(composite)
	// What drew with the frame's depth composites without testing it,
	// the others at the layer's depth.
	depth := mln_gfx.DEPTH_MODE_DISABLED
	if !composite.frame_depth && layer_depth_test {
		depth = {
			func  = .Less_Equal,
			mask  = .Read_Only,
			range = {0.0, 1.0},
		}
	}
	shader_id, known := self.shader_id.?
	if !known {
		err: mln_gfx.Gpu_Error
		shader_id, err = draw_context_shader(context_, gpu, shader)
		if err != nil {
			// A shader that fails here fails again in the composite.
			return
		}
		self.shader_id = shader_id
	}
	key := quad_pipeline_key(shader_id, blend, depth, frame, context_.allocator)
	draw_context_prepare_pipeline(context_, gpu, key, jobs)
}

// Starts compiling, through `gpu`, the pipeline of the copies of the
// frame's texture, where the frame draws into one, as
// `draw_context_prepare_pipeline` does. Makes the shader. The caller owns the
// job that this may append to `jobs`.
@(private)
layer_composite_prepare_copy_pipeline :: proc(
	self: ^Layer_Composite,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	jobs: ^[dynamic]mln_gfx.Compile_Job,
) {
	shader, has_shader := &self.shader.?
	frame, has_frame := &self.frame.?
	if !has_shader || !has_frame {
		return
	}
	// The backdrop's pass and the frame's target's take its format,
	// without depth.
	targets := mln_gfx.Target_Formats {
		color        = frame.formats.color,
		sample_count = 1,
	}
	shader_id, known := self.shader_id.?
	if !known {
		err: mln_gfx.Gpu_Error
		shader_id, err = draw_context_shader(context_, gpu, shader)
		if err != nil {
			// A shader that fails here fails again in the copy.
			return
		}
		self.shader_id = shader_id
	}
	key := quad_pipeline_key(
		shader_id,
		mln_gfx.Blend_Function_Replace{},
		mln_gfx.DEPTH_MODE_DISABLED,
		targets,
		context_.allocator,
	)
	draw_context_prepare_pipeline(context_, gpu, key, jobs)
}

// The pass that draws the draw group `group` into the texture, cleared
// to transparent: with the texture's depth cleared to 1 and its stencil
// to 0, which nothing reads after it, or with the depth and stencil of
// `frame`, the frame's pass, as they are, where the group draws with
// those, which it stores for the frame's pass to resume with. `ok` is
// false without a target.
@(private)
layer_composite_pass :: proc(
	self: ^Layer_Composite,
	group: Simple_Identity,
	frame: ^Open_Pass,
) -> (
	pass: Open_Pass,
	ok: bool,
) {
	target := (&self.target.?) or_return
	color := mln_gfx.Color_Attachment {
		texture = target.color.texture.id,
		load    = {0.0, 0.0, 0.0, 0.0},
	}
	depth_stencil: Maybe(mln_gfx.Depth_Stencil_Attachment)
	targets := mln_gfx.Target_Formats {
		color        = COLOR,
		sample_count = 1,
	}
	if layer_composite_draws_with_frame_depth(self, group) {
		if attachment, has_depth := frame.depth_stencil.?; has_depth {
			depth_stencil = mln_gfx.depth_stencil_attachment_loaded(attachment.texture)
		}
		targets.depth_stencil = frame.targets.depth_stencil
		if msaa_color, multisampled := &target.msaa_color.?;
		   multisampled && msaa_color.sample_count == frame.targets.sample_count {
			color.texture = msaa_color.texture.id
			color.store = .Discard
			color.resolve_target = target.color.texture.id
			targets.sample_count = msaa_color.sample_count
		}
	} else {
		own := (&target.depth_stencil.?) or_return
		depth_stencil = mln_gfx.depth_stencil_attachment_cleared(own.id, .Discard)
		targets.depth_stencil = DEPTH_STENCIL
	}
	pass = {
		label         = "layer composite",
		color         = color,
		depth_stencil = depth_stencil,
		size          = target.size,
		targets       = targets,
	}
	return pass, true
}

// Composites the texture onto the open pass, as the draw group `group`
// does, testing `depth`.
@(private)
layer_composite_draw :: proc(
	self: ^Layer_Composite,
	gpu: ^mln_gfx.Gpu,
	target: Draw_Target,
	depth: mln_gfx.Depth_Mode,
	context_: ^Draw_Context,
	group: Simple_Identity,
) {
	for composited, slot in self.groups {
		if composited.id != group {
			continue
		}
		blend := composite_blend_function(composited.composite)
		if err := layer_composite_draw_quad(self, gpu, target, context_, slot, blend, depth); err != nil {
			draw_context_fail(context_, draw_error_message("Compositing a layer failed", err))
		}
		return
	}
}

// Copies the frame's texture onto the open pass, over what it holds.
@(private)
layer_composite_copy_frame :: proc(
	self: ^Layer_Composite,
	gpu: ^mln_gfx.Gpu,
	target: Draw_Target,
	context_: ^Draw_Context,
) -> mln_gfx.Gpu_Error {
	if self.frame == nil {
		return nil
	}
	slot := len(self.groups)
	return layer_composite_draw_quad(
		self,
		gpu,
		target,
		context_,
		slot,
		mln_gfx.Blend_Function_Replace{},
		mln_gfx.DEPTH_MODE_DISABLED,
	)
}

// Draws the quad with the uniforms of `slot`: a group's, which reads the
// layer's texture, or the copy's after them, which reads the frame's.
@(private = "file")
layer_composite_draw_quad :: proc(
	self: ^Layer_Composite,
	gpu: ^mln_gfx.Gpu,
	draw_target: Draw_Target,
	context_: ^Draw_Context,
	slot: int,
	blend: mln_gfx.Blend_Function,
	depth: mln_gfx.Depth_Mode,
) -> mln_gfx.Gpu_Error {
	frame, has_frame := &self.frame.?
	layer: ^Texture
	if target, ok := &self.target.?; ok {
		layer = &target.color
	} else if has_frame {
		layer = &frame.frame
	}
	shader, has_shader := &self.shader.?
	quad, has_quad := &self.quad.?
	uniforms, has_uniforms := &self.uniforms.?
	projection, has_projection := &self.projection.?
	if !has_shader || layer == nil || !has_quad || !has_uniforms || !has_projection {
		return nil
	}
	targets, scissor := draw_target.targets, draw_target.scissor
	shader_id, known := self.shader_id.?
	if !known {
		shader_id = draw_context_shader(context_, gpu, shader) or_return
		self.shader_id = shader_id
	}

	// The pipeline before the bindings, which can cost less after it
	// (`mln_gfx.gpu_create_bindings`).
	key := quad_pipeline_key(shader_id, blend, depth, targets, context.temp_allocator)
	pipeline := draw_context_pipeline(context_, gpu, &key) or_return

	slots := len(self.groups) + 1
	made := Layer_Composite_Bindings_Made {
		context_.global_uniform_buffers.epoch,
		layer.texture.id,
		layer_composite_frame_texture(self),
		slots,
	}
	if self.bindings_made != made {
		layer_composite_destroy_bindings(self)
		global := &context_.global_uniform_buffers
		stride := layer_composite_stride(context_)
		for uniforms_slot in 0 ..< slots {
			// A group's image is the layer's texture and its backdrop the
			// frame's copy; the copy's image is the frame's texture.
			image, backdrop := layer, layer
			if has_frame {
				if uniforms_slot + 1 == slots {
					image, backdrop = &frame.frame, &frame.frame
				} else if of_frame, ok := &frame.backdrop.?; ok {
					backdrop = of_frame
				}
			}
			entries := entries_make()
			for id in mln_gfx.Block_Binding(0) ..< mln_gfx.Block_Binding(mln_gfx.BUFFER_IDS) {
				entry := mln_gfx.Bind_Group_Entry_Buffer {
					id = id,
				}
				switch id {
				case PROPS_ID:
					entry.buffer = uniforms.id
					entry.offset = u64(uniforms_slot * stride)
					entry.size = size_of(Layer_Composite_UBO)
				case mln_gfx.PROJECTION_ID:
					entry.buffer = projection.id
					entry.size = u64(projection.size)
				case:
					buffer := uniform_buffer_array_get(global, id)
					if buffer == nil {
						continue
					}
					entry.buffer = buffer.id
					entry.size = u64(buffer.size)
				}
				entries_push(&entries, entry)
			}
			entries_push(
				&entries,
				mln_gfx.Bind_Group_Entry_Texture {
					slot = IMAGE_SLOT,
					texture = image.texture.id,
					sampler = image.sampler,
				},
			)
			entries_push(
				&entries,
				mln_gfx.Bind_Group_Entry_Texture {
					slot = BACKDROP_SLOT,
					texture = backdrop.texture.id,
					sampler = backdrop.sampler,
				},
			)
			id := mln_gfx.gpu_create_bindings(
				gpu,
				&{label = "layer composite", shader = shader_id, entries = entries_as_slice(&entries)},
			) or_return
			append(&self.bindings, draw_context_own(context_, id, nil))
		}
		self.bindings_made = made
	}
	if slot >= len(self.bindings) {
		return nil
	}
	bindings_ := self.bindings[slot].id

	geometry: mln_gfx.Geometry_Id
	if of_quad, ok := &quad.geometry.?; ok {
		geometry = of_quad.id
	} else {
		layout_ := layout(context.temp_allocator)
		geometry = mln_gfx.gpu_create_geometry(
			gpu,
			&{
				shader = shader_id,
				vertex_buffers = {{layout = &layout_, slice = {buffer = quad.vertices.id, offset = 0}}},
				index_buffer = quad.indices.id,
			},
		) or_return
		quad.geometry = draw_context_own(context_, geometry, nil)
	}

	mln_gfx.gpu_draw(
		gpu,
		&{
			pipeline = pipeline,
			bindings = bindings_,
			geometry = geometry,
			index_count = 6,
			instance_count = 1,
			global_index = 0,
			dynamic_ = {
				depth_range = depth.range,
				scissor = scissor,
				stencil_reference = 0,
				blend_constant = {},
				line_width = 1.0,
			},
		},
	) or_return
	mln_gfx.rendering_stats_count_draws(&context_.device.stats, 1)
	return nil
}
