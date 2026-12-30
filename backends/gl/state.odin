package mln_backends_gl

// The GL state that the backend sets, each piece with the value it last set, so
// that a call that sets it again reaches GL only when the value changes.

import mln_gfx "mln:gfx"

// `GL_TEXTURE_EXTERNAL_OES` (`GL_OES_EGL_image_external`).
@(private)
GL_TEXTURE_EXTERNAL_OES :: 0x8D65

@(private = "file")
UNITS :: int(mln_gfx.MAX_ACTIVE_TEXTURE_UNITS)

// A scissor box or a viewport, from the bottom left.
@(private)
Rect :: struct {
	x, y, width, height: i32,
}

// What GL was last told about one piece of state. The zero value isn't known, so
// the next set always reaches GL.
@(private = "file")
Cached :: struct($T: typeid) {
	known: bool,
	value: T,
}

// Sets `cached` to `value`; true if GL has to be told.
@(private = "file")
changed :: proc(cached: ^Cached($T), value: T) -> bool {
	if cached.known && cached.value == value {
		return false
	}
	cached^ = {true, value}
	return true
}

// Forgets `cached` where it holds `object`.
@(private = "file")
forget :: proc(cached: ^Cached(u32), object: u32) {
	if cached.known && cached.value == object {
		cached^ = {}
	}
}

@(private = "file")
Uniform_Buffer :: struct {
	buffer: u32,
	offset: int,
	size:   int,
}

@(private = "file")
Stencil_Function :: struct {
	function:  mln_gfx.Compare_Function,
	reference: u8,
	mask:      u32,
}

@(private = "file")
Stencil_Operations :: struct {
	fail, depth_fail, pass: mln_gfx.Stencil_Op_Type,
}

@(private = "file")
Blend_Factors :: struct {
	source, destination: mln_gfx.Color_Blend_Factor_Type,
}

// The state last set on a context. Each procedure takes the functions of the
// context, which is current. The zero value knows nothing, as after code outside
// the backend has used the context.
@(private)
State :: struct {
	program:                      Cached(u32),
	vertex_array:                 Cached(u32),
	framebuffer:                  Cached(u32),
	active_texture_unit:          Cached(u32),
	textures:                     [UNITS]Cached(u32),
	external_textures:            [UNITS]Cached(u32),
	samplers:                     [UNITS]Cached(u32),
	// The buffer range bound to each uniform buffer binding point.
	uniform_buffers:              [mln_gfx.BUFFER_IDS]Cached(Uniform_Buffer),
	depth_test:                   Cached(bool),
	depth_func:                   Cached(mln_gfx.Compare_Function),
	depth_mask:                   Cached(bool),
	depth_range:                  Cached(mln_gfx.Depth_Range),
	stencil_test:                 Cached(bool),
	stencil_func:                 Cached(Stencil_Function),
	stencil_mask:                 Cached(u32),
	stencil_op:                   Cached(Stencil_Operations),
	blend:                        Cached(bool),
	blend_equation:               Cached(mln_gfx.Color_Blend_Equation_Type),
	blend_func:                   Cached(Blend_Factors),
	blend_color:                  Cached(mln_gfx.Rgba),
	color_mask:                   Cached(mln_gfx.Mask),
	cull_face:                    Cached(bool),
	cull_face_side:               Cached(mln_gfx.Cull_Face_Side_Type),
	cull_face_winding:            Cached(mln_gfx.Cull_Face_Winding_Type),
	// Known to be nil: the scissor test is off.
	scissor:                      Cached(Maybe(Rect)),
	viewport:                     Cached(Rect),
	clear_color:                  Cached(mln_gfx.Rgba),
	clear_depth:                  Cached(f32),
	clear_stencil:                Cached(i32),
	line_width:                   Cached(f32),
	pixel_store_pack_alignment:   Cached(i32),
	pixel_store_unpack_alignment: Cached(i32),
}

@(private = "file")
set_capability :: proc(gl: ^Gl, cached: ^Cached(bool), capability: u32, enabled: bool) {
	if !changed(cached, enabled) {
		return
	}
	if enabled {
		gl.Enable(capability)
	} else {
		gl.Disable(capability)
	}
}

@(private)
state_use_program :: proc(self: ^State, gl: ^Gl, program: u32) {
	if changed(&self.program, program) {
		gl.UseProgram(program)
	}
}

@(private)
state_bind_vertex_array :: proc(self: ^State, gl: ^Gl, vertex_array: u32) {
	if changed(&self.vertex_array, vertex_array) {
		gl.BindVertexArray(vertex_array)
	}
}

@(private)
state_bind_framebuffer :: proc(self: ^State, gl: ^Gl, framebuffer: u32) {
	if changed(&self.framebuffer, framebuffer) {
		gl.BindFramebuffer(GL_FRAMEBUFFER, framebuffer)
	}
}

// Binds `texture` to `unit`, which becomes the active one if GL has to be told.
@(private)
state_bind_texture :: proc(self: ^State, gl: ^Gl, unit: u32, texture: u32) {
	if changed(&self.textures[unit], texture) {
		active_texture(self, gl, unit)
		gl.BindTexture(GL_TEXTURE_2D, texture)
	}
}

// Binds `texture`, a `GL_TEXTURE_EXTERNAL_OES` texture, to `unit`'s external
// target, which only `samplerExternalOES` samples, so the unit's cached 2D texture
// stays bound.
@(private)
state_bind_external_texture :: proc(self: ^State, gl: ^Gl, unit: u32, texture: u32) {
	if changed(&self.external_textures[unit], texture) {
		active_texture(self, gl, unit)
		gl.BindTexture(GL_TEXTURE_EXTERNAL_OES, texture)
	}
}

// Makes `unit` the active texture unit, with `texture` bound to it, for calls that
// change the texture.
@(private)
state_activate_texture :: proc(self: ^State, gl: ^Gl, unit: u32, texture: u32) {
	active_texture(self, gl, unit)
	if changed(&self.textures[unit], texture) {
		gl.BindTexture(GL_TEXTURE_2D, texture)
	}
}

@(private = "file")
active_texture :: proc(self: ^State, gl: ^Gl, unit: u32) {
	if changed(&self.active_texture_unit, unit) {
		gl.ActiveTexture(GL_TEXTURE0 + unit)
	}
}

// Binds `sampler` to `unit`, where it overrides the sampling parameters of the
// texture bound there.
@(private)
state_bind_sampler :: proc(self: ^State, gl: ^Gl, unit: u32, sampler: u32) {
	if changed(&self.samplers[unit], sampler) {
		gl.BindSampler(unit, sampler)
	}
}

// Unbinds the samplers from every texture unit, for code outside the backend that
// samples with its textures' own parameters.
@(private)
state_unbind_samplers :: proc(self: ^State, gl: ^Gl) {
	for unit in 0 ..< UNITS {
		state_bind_sampler(self, gl, u32(unit), 0)
	}
}

// Binds `size` bytes at `offset` of `buffer` to the uniform buffer binding point of
// `id`.
@(private)
state_bind_uniform_buffer_range :: proc(
	self: ^State,
	gl: ^Gl,
	id: mln_gfx.Block_Binding,
	buffer: u32,
	offset, size: int,
) {
	if changed(&self.uniform_buffers[id], Uniform_Buffer{buffer, offset, size}) {
		gl.BindBufferRange(GL_UNIFORM_BUFFER, u32(id), buffer, offset, size)
	}
}

// Forgets `buffer`, which is being deleted or has new storage.
@(private)
state_forget_uniform_buffer :: proc(self: ^State, buffer: u32) {
	for &cached in self.uniform_buffers {
		if cached.known && cached.value.buffer == buffer {
			cached = {}
		}
	}
}

@(private)
state_set_depth_mode :: proc(self: ^State, gl: ^Gl, depth: mln_gfx.Depth_Mode) {
	// Depth-related state shouldn't matter while the depth test is off, but on Adreno
	// 2xx GPUs it does (mapbox-gl-native#9164), so it is set all the same.
	enabled := depth.func != .Always || depth.mask == .Read_Write
	set_capability(gl, &self.depth_test, GL_DEPTH_TEST, enabled)
	if changed(&self.depth_func, depth.func) {
		gl.DepthFunc(compare_function(depth.func))
	}
	set_depth_mask(self, gl, depth.mask == .Read_Write)
	set_depth_range(self, gl, depth.range)
}

@(private = "file")
set_depth_mask :: proc(self: ^State, gl: ^Gl, write: bool) {
	if changed(&self.depth_mask, write) {
		gl.DepthMask(write)
	}
}

@(private = "file")
set_depth_range :: proc(self: ^State, gl: ^Gl, range: mln_gfx.Depth_Range) {
	if !changed(&self.depth_range, range) {
		return
	}
	if gl.version.embedded {
		gl.DepthRangef(range.near, range.far)
	} else {
		gl.DepthRange(f64(range.near), f64(range.far))
	}
}

@(private)
state_set_stencil_mode :: proc(self: ^State, gl: ^Gl, stencil: mln_gfx.Stencil_Mode) {
	if _, always := stencil.test.(mln_gfx.Test_Always); always && stencil.mask == 0 {
		set_capability(gl, &self.stencil_test, GL_STENCIL_TEST, false)
		return
	}
	set_capability(gl, &self.stencil_test, GL_STENCIL_TEST, true)
	set_stencil_mask(self, gl, stencil.mask)
	if changed(&self.stencil_op, Stencil_Operations{stencil.fail, stencil.depth_fail, stencil.pass}) {
		gl.StencilOp(stencil_op(stencil.fail), stencil_op(stencil.depth_fail), stencil_op(stencil.pass))
	}
	function := mln_gfx.test_func(stencil.test)
	mask, _ := mln_gfx.test_masked(stencil.test)
	if changed(&self.stencil_func, Stencil_Function{function, stencil.ref, mask}) {
		gl.StencilFunc(compare_function(function), i32(stencil.ref), mask)
	}
}

@(private = "file")
set_stencil_mask :: proc(self: ^State, gl: ^Gl, mask: u32) {
	if changed(&self.stencil_mask, mask) {
		gl.StencilMask(mask)
	}
}

@(private)
state_set_color_mode :: proc(self: ^State, gl: ^Gl, color: mln_gfx.Color_Mode) {
	set_color_mask(self, gl, color.mask)
	function := color.blend_function
	if _, replaces := function.(mln_gfx.Blend_Function_Replace); replaces {
		set_capability(gl, &self.blend, GL_BLEND, false)
		return
	}
	set_capability(gl, &self.blend, GL_BLEND, true)
	if c := color.blend_color; changed(&self.blend_color, c) {
		gl.BlendColor(c.r, c.g, c.b, c.a)
	}
	equation := mln_gfx.blend_function_equation(function)
	if changed(&self.blend_equation, equation) {
		gl.BlendEquation(color_blend_equation(equation))
	}
	source := mln_gfx.blend_function_src_factor(function)
	destination := mln_gfx.blend_function_dst_factor(function)
	if changed(&self.blend_func, Blend_Factors{source, destination}) {
		gl.BlendFunc(color_blend_factor(source), color_blend_factor(destination))
	}
}

@(private = "file")
set_color_mask :: proc(self: ^State, gl: ^Gl, mask: mln_gfx.Mask) {
	if changed(&self.color_mask, mask) {
		gl.ColorMask(mask.r, mask.g, mask.b, mask.a)
	}
}

@(private)
state_set_cull_face_mode :: proc(self: ^State, gl: ^Gl, mode: mln_gfx.Cull_Face_Mode) {
	set_capability(gl, &self.cull_face, GL_CULL_FACE, mode.enabled)
	// These shouldn't matter while face culling is off, but Adreno 2xx GPUs may read
	// them as they do the depth state (`state_set_depth_mode`).
	if changed(&self.cull_face_side, mode.side) {
		gl.CullFace(cull_face_side(mode.side))
	}
	if changed(&self.cull_face_winding, mode.winding) {
		gl.FrontFace(cull_face_winding(mode.winding))
	}
}

// Restricts drawing to `rect`, or without one to nothing less than the framebuffer.
@(private)
state_set_scissor :: proc(self: ^State, gl: ^Gl, rect: Maybe(Rect)) {
	if !changed(&self.scissor, rect) {
		return
	}
	if r, restricts := rect.?; restricts {
		gl.Enable(GL_SCISSOR_TEST)
		gl.Scissor(r.x, r.y, r.width, r.height)
	} else {
		gl.Disable(GL_SCISSOR_TEST)
	}
}

@(private)
state_set_viewport :: proc(self: ^State, gl: ^Gl, rect: Rect) {
	if changed(&self.viewport, rect) {
		gl.Viewport(rect.x, rect.y, rect.width, rect.height)
	}
}

@(private)
state_set_line_width :: proc(self: ^State, gl: ^Gl, width: f32) {
	if changed(&self.line_width, width) {
		gl.LineWidth(width)
	}
}

@(private)
state_set_pixel_store_pack_alignment :: proc(self: ^State, gl: ^Gl, alignment: i32) {
	if changed(&self.pixel_store_pack_alignment, alignment) {
		gl.PixelStorei(GL_PACK_ALIGNMENT, alignment)
	}
}

@(private)
state_set_pixel_store_unpack_alignment :: proc(self: ^State, gl: ^Gl, alignment: i32) {
	if changed(&self.pixel_store_unpack_alignment, alignment) {
		gl.PixelStorei(GL_UNPACK_ALIGNMENT, alignment)
	}
}

// Clears the buffers given a value, all of each: the scissor test and the buffers'
// write masks would restrict it.
@(private)
state_clear :: proc(self: ^State, gl: ^Gl, color: Maybe(mln_gfx.Rgba), depth: Maybe(f32), stencil: Maybe(i32)) {
	mask: u32
	if c, clears := color.?; clears {
		mask |= GL_COLOR_BUFFER_BIT
		if changed(&self.clear_color, c) {
			gl.ClearColor(c.r, c.g, c.b, c.a)
		}
		set_color_mask(self, gl, {r = true, g = true, b = true, a = true})
	}
	if value, clears := depth.?; clears {
		mask |= GL_DEPTH_BUFFER_BIT
		if changed(&self.clear_depth, value) {
			if gl.version.embedded {
				gl.ClearDepthf(value)
			} else {
				gl.ClearDepth(f64(value))
			}
		}
		set_depth_mask(self, gl, true)
		// The full depth range: some Mali drivers (T720/T760) apply the active one to
		// `glClear(GL_DEPTH_BUFFER_BIT)`.
		set_depth_range(self, gl, {near = 0, far = 1})
	}
	if value, clears := stencil.?; clears {
		mask |= GL_STENCIL_BUFFER_BIT
		if changed(&self.clear_stencil, value) {
			gl.ClearStencil(value)
		}
		set_stencil_mask(self, gl, 0xFF)
	}
	if mask != 0 {
		state_set_scissor(self, gl, nil)
		gl.Clear(mask)
	}
}

// Forgets a program, which is being deleted.
@(private)
state_forget_program :: proc(self: ^State, program: u32) {
	forget(&self.program, program)
}

// Forgets a vertex array, which is being deleted.
@(private)
state_forget_vertex_array :: proc(self: ^State, vertex_array: u32) {
	forget(&self.vertex_array, vertex_array)
}

// Forgets a framebuffer, which is being deleted.
@(private)
state_forget_framebuffer :: proc(self: ^State, framebuffer: u32) {
	forget(&self.framebuffer, framebuffer)
}

// Forgets what is bound as `GL_FRAMEBUFFER`, after calls that bind `GL_READ_FRAMEBUFFER` and
// `GL_DRAW_FRAMEBUFFER` apart.
@(private)
state_dirty_framebuffer :: proc(self: ^State) {
	self.framebuffer = {}
}

// Forgets a sampler, which is being deleted.
@(private)
state_forget_sampler :: proc(self: ^State, sampler: u32) {
	for &cached in self.samplers {
		forget(&cached, sampler)
	}
}

// Forgets a texture, which is being deleted.
@(private)
state_forget_texture :: proc(self: ^State, texture: u32) {
	for unit in 0 ..< UNITS {
		forget(&self.textures[unit], texture)
		forget(&self.external_textures[unit], texture)
	}
}
