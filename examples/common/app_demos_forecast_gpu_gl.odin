#+build !js
package mln_examples_common

// The OpenGL program and draw of the forecast's icon sheet.

import mln_gl "mln:backends/gl"
import mln_gfx "mln:gfx"
import "mln:support"
import gl "vendor:OpenGL"

@(private = "file")
HEADER_ES :: "#version 300 es\n"
@(private = "file")
HEADER_DESKTOP :: "#version 330 core\n"

// A triangle that covers the sheet.
@(private = "file")
VERTEX_SHADER :: `
void main() {
	float x = float((gl_VertexID << 1) & 2) * 2.0 - 1.0;
	float y = float(gl_VertexID & 2) * 2.0 - 1.0;
	gl_Position = vec4(x, y, 0.0, 1.0);
}
`

// naga's translation of the sheet's WGSL shader; the file's head has the source.
@(private = "file")
FRAGMENT_SHADER :: #load("forecast_sheet_es300.frag", string)

// The binding of the fragment shader's uniform block.
@(private = "file")
IMMEDIATES_BINDING :: 0

// Free it with `gl_painter_destroy`. It draws in a context of its own in the device's
// share group.
@(private)
Gl_Painter :: struct {
	shared:       mln_gl.Shared_Context, // Owned, as each object below is.
	program:      u32,
	immediates:   u32,
	indices:      u32,
	vertex_array: u32,
	framebuffer:  u32,
}

@(private)
gl_painter_destroy :: proc(self: ^Gl_Painter) {
	// The context is let go of before it goes.
	gl_painter_delete_objects(self)
	mln_gl.shared_context_destroy(&self.shared)
	self^ = {}
}

@(private = "file")
gl_painter_delete_objects :: proc(self: ^Gl_Painter) {
	functions := mln_gl.shared_context_gl(&self.shared)
	buffers := [?]u32{self.immediates, self.indices}
	functions.DeleteFramebuffers(1, &self.framebuffer)
	functions.DeleteVertexArrays(1, &self.vertex_array)
	functions.DeleteBuffers(len(buffers), &buffers[0])
	functions.DeleteProgram(self.program)
}

// A painter on `device`, which it takes a handle of; `ok` is false when OpenGL
// refuses to make its objects. Returns memory from `allocator`; free it with
// `gl_painter_destroy`.
@(private, require_results)
gl_painter_make :: proc(device: ^mln_gl.Device, allocator := context.allocator) -> (painter: Gl_Painter, ok: bool) {
	shared, err := mln_gl.shared_context_make(device, allocator)
	if err != nil {
		return {}, false
	}
	painter.shared = shared
	if !gl_painter_create_objects(&painter) {
		gl_painter_destroy(&painter)
		return {}, false
	}
	return painter, true
}

@(private = "file")
gl_painter_create_objects :: proc(self: ^Gl_Painter) -> (ok: bool) {
	functions := mln_gl.shared_context_gl(&self.shared)
	self.program = gl_program(functions) or_return
	// The program has the one block.
	functions.UniformBlockBinding(self.program, 0, IMMEDIATES_BINDING)
	functions.GenBuffers(1, &self.immediates)
	functions.GenBuffers(1, &self.indices)
	functions.GenVertexArrays(1, &self.vertex_array)
	functions.GenFramebuffers(1, &self.framebuffer)
	indices := [3]u32{0, 1, 2}
	functions.BindVertexArray(self.vertex_array)
	functions.BindBuffer(gl.ELEMENT_ARRAY_BUFFER, self.indices)
	functions.BufferData(gl.ELEMENT_ARRAY_BUFFER, size_of(indices), &indices, gl.STATIC_DRAW)
	functions.BindVertexArray(0)
	return true
}

// The sheet's program, whose build errors are logged.
@(private = "file")
gl_program :: proc(functions: ^mln_gl.Gl) -> (program: u32, ok: bool) {
	Stage :: struct {
		kind: u32,
		text: string,
	}
	info_log: [4096]u8
	length: i32
	program = functions.CreateProgram()
	defer if !ok {
		functions.DeleteProgram(program)
		program = 0
	}
	header := string(HEADER_ES if functions.version.embedded else HEADER_DESKTOP)
	for stage in ([?]Stage{{gl.VERTEX_SHADER, VERTEX_SHADER}, {gl.FRAGMENT_SHADER, FRAGMENT_SHADER}}) {
		shader := functions.CreateShader(stage.kind)
		// The program keeps the shader while it is attached.
		defer functions.DeleteShader(shader)
		texts := [2]cstring{cstring(raw_data(header)), cstring(raw_data(stage.text))}
		lengths := [2]i32{i32(len(header)), i32(len(stage.text))}
		functions.ShaderSource(shader, len(texts), &texts[0], &lengths[0])
		functions.CompileShader(shader)
		compiled: i32
		functions.GetShaderiv(shader, gl.COMPILE_STATUS, &compiled)
		if compiled == 0 {
			functions.GetShaderInfoLog(shader, len(info_log), &length, &info_log[0])
			log := string(info_log[:length])
			support.log_event(.Warn, "mln_example::lab", "Cannot compile GL forecast shader", {"log", log})
			return program, false
		}
		functions.AttachShader(program, shader)
	}
	functions.LinkProgram(program)
	linked: i32
	functions.GetProgramiv(program, gl.LINK_STATUS, &linked)
	if linked == 0 {
		functions.GetProgramInfoLog(program, len(info_log), &length, &info_log[0])
		log := string(info_log[:length])
		support.log_event(.Warn, "mln_example::lab", "Cannot link GL forecast shader", {"log", log})
		return program, false
	}
	return program, true
}

@(private, require_results)
gl_painter_matches :: proc(self: ^Gl_Painter, device: ^mln_gl.Device) -> bool {
	return self.shared.device.shared == device.shared
}

// The sheet drawn for `seconds` into a texture of its own: a new strong reference,
// from `allocator`, which must be thread-safe, as the renderer lets go of the image on
// its own thread; freed with `mln_gfx.gpu_image_destroy`.
@(private)
gl_painter_render :: proc(
	self: ^Gl_Painter,
	seconds: f32,
	allocator := context.allocator,
) -> (
	image: ^mln_gfx.Gpu_Image,
	ok: bool,
) {
	texture := gl_painter_draw(self, seconds) or_return
	// The texture is complete, in the device's share group, and finished.
	source := mln_gl.gl_image_owned(&self.shared.device, texture, {SHEET_WIDTH, SHEET_HEIGHT}, allocator)
	return mln_gfx.gpu_image_create(source, mln_gl.gl_image_destroy, allocator), true
}

// A new texture with the sheet, whose draw the GPU has finished.
@(private = "file")
gl_painter_draw :: proc(self: ^Gl_Painter, seconds: f32) -> (texture: u32, ok: bool) {
	functions := mln_gl.shared_context_gl(&self.shared)
	functions.GenTextures(1, &texture)
	functions.BindTexture(gl.TEXTURE_2D, texture)
	functions.TexImage2D(
		gl.TEXTURE_2D,
		0,
		gl.RGBA8,
		i32(SHEET_WIDTH),
		i32(SHEET_HEIGHT),
		0,
		gl.RGBA,
		gl.UNSIGNED_BYTE,
		nil,
	)
	functions.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAX_LEVEL, 0)
	functions.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
	functions.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	functions.BindTexture(gl.TEXTURE_2D, 0)

	functions.BindFramebuffer(gl.FRAMEBUFFER, self.framebuffer)
	functions.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0)
	complete := functions.CheckFramebufferStatus(gl.FRAMEBUFFER) == gl.FRAMEBUFFER_COMPLETE
	if complete {
		immediates := [4]f32{seconds, 0, 0, 0}
		functions.Viewport(0, 0, i32(SHEET_WIDTH), i32(SHEET_HEIGHT))
		functions.UseProgram(self.program)
		functions.BindBuffer(gl.UNIFORM_BUFFER, self.immediates)
		functions.BufferData(gl.UNIFORM_BUFFER, size_of(immediates), &immediates, gl.DYNAMIC_DRAW)
		functions.BindBufferRange(gl.UNIFORM_BUFFER, IMMEDIATES_BINDING, self.immediates, 0, size_of(immediates))
		functions.BindVertexArray(self.vertex_array)
		functions.DrawElements(gl.TRIANGLES, 3, gl.UNSIGNED_INT, nil)
		functions.BindVertexArray(0)
	}
	functions.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, 0, 0)
	functions.BindFramebuffer(gl.FRAMEBUFFER, 0)
	if !complete {
		functions.DeleteTextures(1, &texture)
		return 0, false
	}
	// The contexts of the share group see what is finished.
	functions.Finish()
	return texture, true
}
