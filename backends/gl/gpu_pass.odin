package mln_backends_gl

// The passes of a `Gl_Gpu` and their draws.

import "core:fmt"

import mln_gfx "mln:gfx"
import "mln:support"

// The geometry that a pass's draws have bound, and the vertex and instance they start at.
@(private)
Bound_Geometry :: struct {
	geometry: mln_gfx.Geometry_Id,
	bases:    mln_gfx.Draw_Offsets,
}

// An attachment destroyed while a pass draws into it, and its GL object if the backend made
// it.
@(private)
Destroyed_Texture :: struct {
	texture: mln_gfx.Texture_Id,
	owned:   Owned_Object, // Owned.
}

// The open pass, and what the draws in it set so far. The context is current while it is
// open, for its draws.
@(private)
Open_Pass :: struct {
	state:               mln_gfx.Pass_State(Bound_Geometry),
	framebuffer:         u32, // Borrowed: valid while the pass is open.
	// The attachments, a zero id for one that the pass doesn't name.
	color:               mln_gfx.Texture_Id,
	depth_stencil:       mln_gfx.Texture_Id,
	// What the pass resolves its color into when it ends, a zero id for nothing.
	resolve_target:      mln_gfx.Texture_Id,
	resolve_framebuffer: u32, // Borrowed: valid while the pass is open.
	// The framebuffer that it resolves into on the way to there, or 0.
	resolve_scratch:     u32, // Borrowed: valid while the pass is open.
	// Whether the pass discards its color when it ends.
	discards_color:      bool,
	// The depth and stencil attachments of `framebuffer` that the pass discards when it ends.
	discards:            Discards,
	// The attachments destroyed while the pass draws into them, whose framebuffers, and GL
	// objects if the backend made them, go when it ends: deleting an attachment of the bound
	// framebuffer detaches it.
	destroyed:           [dynamic]Destroyed_Texture, // Owned.
}

@(private)
open_pass_destroy :: proc(self: ^Open_Pass) {
	delete(self.destroyed)
	self^ = {}
}

// Binds the open pass's framebuffer, with the viewport over it.
@(private = "file")
gl_gpu_bind_pass :: proc(self: ^Gl_Gpu, pass: ^Open_Pass) {
	gl, state := &self.gl_context.gl, &self.gl_context.state
	size := pass.state.target.size
	state_bind_framebuffer(state, gl, pass.framebuffer)
	state_set_viewport(state, gl, {0, 0, i32(size.width), i32(size.height)})
}

@(private)
gl_gpu_begin_pass :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pass_Desc) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	gl_gpu_log_renderer(self)
	if self.pass != nil {
		return mln_gfx.open_pass("a pass")
	}
	target := mln_gfx.check_pass(desc, gl_gpu_texture_info, rawptr(self)) or_return
	color, has_color := desc.color.?
	depth_stencil, has_depth := desc.depth_stencil.?
	gl_gpu_current(self)
	framebuffer := gl_gpu_framebuffer_of(self, color.texture, depth_stencil.texture, desc.label) or_return
	pass := Open_Pass {
		state = {target = target},
		framebuffer = framebuffer,
		color = color.texture,
		depth_stencil = depth_stencil.texture,
		discards_color = has_color && color.store == .Discard && self.invalidates,
	}
	if resolve_target, resolves := color.resolve_target.?; resolves {
		pass.resolve_target = resolve_target
		pass.resolve_framebuffer = gl_gpu_framebuffer_of(self, resolve_target, {}, desc.label) or_return
		// Only the default framebuffer lacks alpha.
		if !gl_gpu_preserves_alpha(gpu, resolve_target) {
			texture := mln_gfx.slot_map_require(&self.textures, color.texture) or_return
			pass.resolve_scratch = gl_gpu_resolve_scratch_of(self, target.size, texture.format) or_return
		}
	}
	clear_color: Maybe(mln_gfx.Rgba)
	clear_depth: Maybe(f32)
	clear_stencil: Maybe(i32)
	if has_color {
		if value, clears := color.load.(mln_gfx.Rgba); clears {
			clear_color = value
		}
	}
	if has_depth {
		texture := mln_gfx.slot_map_require(&self.textures, depth_stencil.texture) or_return
		has_stencil := mln_gfx.texture_format_has_stencil(texture.format)
		if self.invalidates {
			keeps_loaded := .Keeps_Loaded_Depth_Stencil in self.quirks
			pass.discards = discarded_attachments(framebuffer, depth_stencil, has_stencil, keeps_loaded)
		}
		if value, clears := depth_stencil.depth.(f32); clears {
			clear_depth = value
		}
		if value, clears := depth_stencil.stencil.(u32); clears && has_stencil {
			clear_stencil = i32(value)
		}
	}
	// Ended by `gl_gpu_end_pass`.
	gl_context_make_current(&self.gl_context)
	gl := &self.gl_context.gl
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_begin(timer, gl)
		}
	}
	pass.destroyed = make([dynamic]Destroyed_Texture, self.allocator)
	gl_gpu_bind_pass(self, &pass)
	state_clear(&self.gl_context.state, gl, clear_color, clear_depth, clear_stencil)
	self.pass = pass
	return nil
}

@(private)
gl_gpu_draw :: proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	pass, is_open := &self.pass.?
	if !is_open {
		return mln_gfx.no_pass("a draw")
	}
	pipeline := mln_gfx.slot_map_require(&self.pipelines, draw.pipeline) or_return
	bindings := mln_gfx.slot_map_require(&self.bindings, draw.bindings) or_return
	geometry := mln_gfx.slot_map_require(&self.geometries, draw.geometry) or_return
	bound := &pass.state
	mln_gfx.check_draw(draw, bound.target.targets, &pipeline.tags, &bindings.tags, &geometry.tags) or_return
	gl_gpu_set_state(self, pass, pipeline, bound.pipeline != draw.pipeline, draw.dynamic_)
	rebinds := bound.bindings != draw.bindings
	if rebinds || bindings.elements && bound.global_index != draw.global_index {
		program := mln_gfx.slot_map_require(&self.shaders, pipeline.tags.shader) or_return
		gl_gpu_bind(self, bindings, program, draw.global_index, rebinds) or_return
	}
	bases := mln_gfx.draw_offsets(draw)
	if bound.geometry != (Bound_Geometry{draw.geometry, bases}) {
		gl_gpu_bind_vertex_array(self, geometry, bases) or_return
	}
	bound.pipeline = draw.pipeline
	bound.bindings = draw.bindings
	bound.global_index = draw.global_index
	bound.geometry = Bound_Geometry{draw.geometry, bases}
	mln_gfx.pass_state_record_dynamic(bound, draw.dynamic_)
	gl := &self.gl_context.gl
	mode := draw_mode(pipeline.state.primitive)
	count, offset := i32(draw.index_count), rawptr(uintptr(draw.first_index) * 2)
	switch {
	case draw.instance_count == 0:
	case draw.instance_count > 1 || geometry.instanced:
		gl.DrawElementsInstanced(mode, count, GL_UNSIGNED_SHORT, offset, i32(draw.instance_count))
	case:
		gl.DrawElements(mode, count, GL_UNSIGNED_SHORT, offset)
	}
	return nil
}

// Sets the state of a draw in `pass` with `pipeline`, which is another than the last draw's
// where `changed`, and `dynamic_`, where it differs from the last draw's. Leaves alone the
// attachments that the pass doesn't name: an imported framebuffer keeps the attachment that
// a pass leaves out bound.
@(private = "file")
gl_gpu_set_state :: proc(
	self: ^Gl_Gpu,
	pass: ^Open_Pass,
	pipeline: ^Pipeline,
	changed: bool,
	dynamic_: mln_gfx.Dynamic_State,
) {
	gl, state := &self.gl_context.gl, &self.gl_context.state
	changes := mln_gfx.pass_state_diff_dynamic(&pass.state, dynamic_, changed)
	fixed := &pipeline.state
	draws_color, draws_depth := pass.color != {}, pass.depth_stencil != {}
	if range, ok := changes.depth_range.?; ok {
		depth := mln_gfx.DEPTH_MODE_DISABLED
		if draws_depth {
			depth.func, depth.mask = fixed.depth.compare, .Read_Write if fixed.depth.write else .Read_Only
		}
		depth.range = range
		state_set_depth_mode(state, gl, depth)
	}
	if reference, ok := changes.stencil_reference.?; ok {
		stencil := mln_gfx.STENCIL_MODE_DISABLED
		if draws_depth {
			from := &fixed.stencil
			stencil = {
				test       = from.test,
				mask       = from.write_mask,
				fail       = from.fail,
				depth_fail = from.depth_fail,
				pass       = from.pass,
			}
		}
		stencil.ref = reference
		state_set_stencil_mode(state, gl, stencil)
	}
	if constant, ok := changes.blend_constant.?; ok {
		state_set_color_mode(
			state,
			gl,
			{blend_function = fixed.blend, blend_color = constant, mask = fixed.color_mask if draws_color else {}},
		)
	}
	if width, ok := changes.line_width.?; ok {
		state_set_line_width(state, gl, clamp(width, self.line_widths[0], self.line_widths[1]))
	}
	if scissor, ok := changes.scissor.?; ok {
		// A rectangle counted from the top, from the bottom as GL counts it.
		bottom := i32(pass.state.target.size.height) - i32(scissor.y) - i32(scissor.height)
		state_set_scissor(state, gl, Rect{i32(scissor.x), bottom, i32(scissor.width), i32(scissor.height)})
	}
	if changed {
		state_set_cull_face_mode(state, gl, fixed.cull)
		state_use_program(state, gl, pipeline.program)
	}
}

// Binds the uniform blocks of `program` for a draw at `global_index`, uploading the storage
// buffers' elements they read, or sets its plain uniforms to them, and binds the textures of
// `bindings`. Without `rebinds`, the last draw had the same bindings, and only the elements
// change.
@(private = "file")
gl_gpu_bind :: proc(
	self: ^Gl_Gpu,
	bindings: ^Bindings,
	program: ^Program,
	global_index: u32,
	rebinds: bool,
) -> mln_gfx.Gpu_Error {
	gl, state := &self.gl_context.gl, &self.gl_context.state
	state_use_program(state, gl, program.object)
	for bound, i in bindings.blocks {
		// The bindings were made of the program's blocks.
		block := &program.blocks[i]
		switch range in bound.range {
		case Block_Range_Uniform:
			if !rebinds {
				continue
			}
			if !self.plain_uniforms {
				if buffer := mln_gfx.slot_map_get(&self.buffers, range.buffer); buffer != nil {
					buffer_allocate(buffer, gl, state)
				}
				state_bind_uniform_buffer_range(state, gl, bound.id, range.object, range.offset, range.size)
				continue
			}
			buffer := mln_gfx.slot_map_require(&self.buffers, range.buffer) or_return
			block_set(block, gl, {range.buffer, range.offset, buffer.version}, buffer.contents[:])
		case Block_Range_Element:
			elements := mln_gfx.slot_map_get(&self.elements, range.elements)
			if elements == nil {
				return mln_gfx.Gpu_Error_Unknown_Id("buffer")
			}
			index := int(range.first + u64(global_index))
			if self.plain_uniforms {
				source := Block_Source{mln_gfx.Buffer_Id(range.elements), index * block.element_size, elements.version}
				block_set(block, gl, source, elements.data[:])
				continue
			}
			object := elements_upload(elements, gl, state, &self.spaced, block.element_size, block.stride) or_return
			state_bind_uniform_buffer_range(state, gl, bound.id, object, index * block.stride, bound.size)
		}
	}
	if rebinds {
		for binding in bindings.textures {
			if binding.external {
				state_bind_external_texture(state, gl, binding.unit, binding.texture)
			} else {
				state_bind_texture(state, gl, binding.unit, binding.texture)
			}
			state_bind_sampler(state, gl, binding.unit, binding.sampler)
		}
	}
	return nil
}

// A vertex attribute as `glVertexAttribPointer` takes it.
@(private = "file")
Attribute_Pointer :: struct {
	location: u32,
	buffer:   u32,
	format:   Attribute_Format,
	stride:   i32,
	offset:   uintptr,
	divisor:  u32,
}

// The vertex attributes of `geometry` that `program` reads, from `bases`, in temp memory.
@(private = "file")
attribute_pointers :: proc(
	geometry: ^Geometry,
	program: ^Program,
	bases: mln_gfx.Draw_Offsets,
) -> (
	pointers: [dynamic]Attribute_Pointer,
	err: mln_gfx.Gpu_Error,
) {
	pointers.allocator = context.temp_allocator
	for layout, i in geometry.layouts {
		buffer := geometry.vertex_buffers[i]
		first, divisor := i64(bases.base_vertex), u32(0)
		if layout.step == .Instance {
			first, divisor = i64(bases.first_instance), 1
		}
		for attribute in layout.attributes {
			location := program_attribute_location(program, layout.step, attribute.location) or_continue
			start := i64(buffer.offset) + i64(attribute.offset) + i64(layout.stride) * first
			if start > i64(max(i32)) {
				return pointers, mln_gfx.Gpu_Error_Invalid(
					fmt.tprintf("vertex attribute %d at offset %d", attribute.location, start),
				)
			}
			append(
				&pointers,
				Attribute_Pointer {
					location = location,
					buffer = buffer.object,
					format = attribute_format(attribute.format),
					stride = i32(layout.stride),
					offset = uintptr(start),
					divisor = divisor,
				},
			)
		}
	}
	return pointers, nil
}

// Binds the vertex array of `geometry` that draws from `bases`, made at its first draw.
@(private = "file")
gl_gpu_bind_vertex_array :: proc(
	self: ^Gl_Gpu,
	geometry: ^Geometry,
	bases: mln_gfx.Draw_Offsets,
) -> mln_gfx.Gpu_Error {
	gl, state := &self.gl_context.gl, &self.gl_context.state
	for made in geometry.vertex_arrays {
		if made.bases == bases {
			state_bind_vertex_array(state, gl, made.object)
			return nil
		}
	}
	program := mln_gfx.slot_map_require(&self.shaders, geometry.shader) or_return
	pointers := attribute_pointers(geometry, program, bases) or_return
	object := gl_generate(gl.GenVertexArrays)
	if object == 0 {
		return mln_gfx.Gpu_Error_Invalid("OpenGL made no vertex array")
	}
	state_bind_vertex_array(state, gl, object)
	if buffer := mln_gfx.slot_map_get(&self.buffers, geometry.index_buffer.buffer); buffer != nil {
		buffer_allocate(buffer, gl, state)
	}
	for read in geometry.vertex_buffers {
		if buffer := mln_gfx.slot_map_get(&self.buffers, read.buffer); buffer != nil {
			buffer_allocate(buffer, gl, state)
		}
	}
	gl.BindBuffer(GL_ELEMENT_ARRAY_BUFFER, geometry.index_buffer.object)
	for pointer in pointers {
		gl.EnableVertexAttribArray(pointer.location)
		gl.BindBuffer(GL_ARRAY_BUFFER, pointer.buffer)
		gl.VertexAttribPointer(
			pointer.location,
			pointer.format.components,
			pointer.format.kind,
			pointer.format.normalized,
			pointer.stride,
			pointer.offset,
		)
		gl.VertexAttribDivisor(pointer.location, pointer.divisor)
	}
	append(&geometry.vertex_arrays, Vertex_Array{bases, object})
	return nil
}

// What `gl_gpu_lend` calls with a `Custom_Layer_Encoder` or a `Custom_Layer_Pass`.
@(private)
Lend :: support.Closure(proc(env: rawptr, value: any))

// Readies the current context for a custom layer's host, which expects vertex array 0 and no
// sampler objects. Forget `state` once the host is done with it.
@(private)
lend_begin :: proc(gl: ^Gl, state: ^State) {
	state_bind_vertex_array(state, gl, 0)
	state_unbind_samplers(state, gl)
}

// Lends the current context: inside a pass, with its framebuffer bound and the viewport
// covering it.
@(private)
gl_gpu_lend :: proc(gpu: ^mln_gfx.Gpu, f: Lend) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	gl, state := &self.gl_context.gl, &self.gl_context.state
	pass, is_open := &self.pass.?
	if !is_open {
		gl_gpu_current(self)
		lend_begin(gl, state)
		lend_encoder(&self.gl_context, f)
		state^ = {}
		return nil
	}
	gl_gpu_enter(self)
	gl_gpu_bind_pass(self, pass)
	state_set_scissor(state, gl, nil)
	lend_begin(gl, state)
	lend_pass(&self.gl_context, pass.framebuffer, pass.state.target.size, f)
	state^ = {}
	gl_gpu_bind_pass(self, pass)
	mln_gfx.pass_state_forget(&pass.state)
	return nil
}

// Resolves the samples of `pass`'s color, first into the scratch framebuffer where it has
// one.
@(private = "file")
gl_gpu_resolve :: proc(self: ^Gl_Gpu, pass: ^Open_Pass) {
	gl, state := &self.gl_context.gl, &self.gl_context.state
	blit :: proc(gl: ^Gl, from, to: u32, size: mln_gfx.Size) {
		width, height := i32(size.width), i32(size.height)
		gl.BindFramebuffer(GL_READ_FRAMEBUFFER, from)
		gl.BindFramebuffer(GL_DRAW_FRAMEBUFFER, to)
		gl.BlitFramebuffer(0, 0, width, height, 0, 0, width, height, GL_COLOR_BUFFER_BIT, GL_NEAREST)
	}
	// The scissor clips a blit.
	state_set_scissor(state, gl, nil)
	size := pass.state.target.size
	if pass.resolve_scratch != 0 {
		blit(gl, pass.framebuffer, pass.resolve_scratch, size)
		blit(gl, pass.resolve_scratch, pass.resolve_framebuffer, size)
		if self.invalidates {
			color := u32(GL_COLOR_ATTACHMENT0)
			gl.InvalidateFramebuffer(GL_READ_FRAMEBUFFER, 1, &color)
		}
	} else {
		blit(gl, pass.framebuffer, pass.resolve_framebuffer, size)
	}
	state_dirty_framebuffer(state)
}

@(private)
gl_gpu_end_pass :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Gl_Gpu, "gpu")
	pass, is_open := self.pass.?
	if !is_open {
		return mln_gfx.no_pass("the end of a pass")
	}
	self.pass = nil
	gl, state := &self.gl_context.gl, &self.gl_context.state
	discards: [dynamic; 3]u32
	append(&discards, ..pass.discards.attachments[:pass.discards.count])
	if pass.discards_color {
		append(&discards, u32(GL_COLOR if pass.framebuffer == 0 else GL_COLOR_ATTACHMENT0))
	}
	if pass.resolve_target != {} {
		gl_gpu_resolve(self, &pass)
		if len(discards) == 0 {
			state_bind_framebuffer(state, gl, pass.resolve_framebuffer)
		}
	}
	if len(discards) > 0 {
		state_bind_framebuffer(state, gl, pass.framebuffer)
		gl.InvalidateFramebuffer(GL_FRAMEBUFFER, i32(len(discards)), raw_data(discards[:]))
	}
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_end(timer, gl)
		}
	}
	for destroyed in pass.destroyed {
		gl_gpu_delete_texture(self, destroyed.texture, destroyed.owned)
	}
	open_pass_destroy(&pass)
	// Ends `gl_gpu_begin_pass`'s.
	gl_context_done_current(&self.gl_context)
	return nil
}
