package mln_examples_desktop

// The controls' overlay on OpenGL: their meshes drawn over the map's frame, in
// the map's context, blending premultiplied colors in gamma space. It leaves
// its GL state behind, which the backend's context forgets after each overlay.
// It names the context's GPU for the controls' status line too.

import "base:runtime"
import "core:fmt"
import "core:strings"

import mln_gl "mln:backends/gl"
import "mln:support"
import gl "vendor:OpenGL"

@(private = "file")
LOG_TARGET :: "mln_desktop::gl_overlay"

// GLSL ES 3.00 and GLSL 3.30 both have what the shaders use.
@(private = "file")
HEADER_ES :: "#version 300 es\nprecision highp float;\n"
@(private = "file")
HEADER_DESKTOP :: "#version 330 core\n"

// `screen_size` is in points, as the vertices are, whose y goes down where clip
// space's goes up.
@(private = "file")
VERTEX_SHADER :: `
layout(location = 0) in vec2 a_pos;
layout(location = 1) in vec2 a_uv;
layout(location = 2) in vec4 a_color;
layout(std140) uniform Screen { vec4 screen_size; };
out vec2 v_uv;
out vec4 v_color;
void main() {
	vec2 at = 2.0 * a_pos / screen_size.xy;
	gl_Position = vec4(at.x - 1.0, 1.0 - at.y, 0.0, 1.0);
	v_uv = a_uv;
	v_color = a_color;
}
`

@(private = "file")
FRAGMENT_SHADER :: `
uniform sampler2D u_texture;
in vec2 v_uv;
in vec4 v_color;
out vec4 color;
void main() {
	color = v_color * texture(u_texture, v_uv);
}
`

// The binding of the uniform block `Screen`.
@(private = "file")
SCREEN_BINDING :: 0

// The objects that draw the controls' meshes. They are made, used and deleted
// with the map's context current.
@(private = "file")
Painter :: struct {
	gl:            mln_gl.Gl,
	program:       u32,
	vertex_array:  u32,
	vertex_buffer: u32,
	index_buffer:  u32,
	screen_buffer: u32,
	textures:      map[Texture_Id]u32,
}

@(private = "file")
Gl_Overlay :: struct {
	painter:   Maybe(Painter), // Owned.
	failed:    bool,
	paint:     Shared_Paint, // Strong.
	allocator: runtime.Allocator,
}

// The overlay that paints the controls on OpenGL, made with the first frame.
//
// Takes ownership of `paint` (one strong reference). Returns memory from
// `allocator`, which the painter's comes from too; free it with
// `support.closure_destroy`, with the context current, unless a target took it.
@(private, require_results)
gl_overlay :: proc(paint: Shared_Paint, allocator := context.allocator) -> mln_gl.Overlay {
	return support.closure_create(
		Gl_Overlay{paint = paint, allocator = allocator},
		gl_overlay_draw,
		gl_overlay_destroy,
		allocator,
	)
}

// Applies the texture updates, then paints.
@(private = "file")
gl_overlay_draw :: proc(env: rawptr, target: ^mln_gl.Overlay_Target) {
	self := (^Gl_Overlay)(env)
	Make :: struct {
		overlay: ^Gl_Overlay,
		target:  ^mln_gl.Overlay_Target,
	}
	captures := Make{self, target}
	painter := init_painter(
		&self.painter,
		&self.failed,
		proc(captures: ^Make) -> (painter: Painter, err: Maybe(string)) {
			paint := captures.overlay.paint
			if renderer, named := paint.renderer.?; named {
				delete(renderer, paint.contents_allocator)
			}
			renderer := string(captures.target.gl.GetString(gl.RENDERER))
			paint.renderer = strings.clone(renderer, paint.contents_allocator)
			return painter_make(captures.target.gl, captures.overlay.allocator)
		},
		&captures,
	)
	if painter == nil {
		return
	}
	paint := self.paint
	textures := paint.textures
	paint.textures = textures_delta_default(paint.contents_allocator)
	defer textures_delta_destroy(&textures)
	for &entry in textures.set {
		painter_update_texture(painter, entry.id, &entry.delta)
	}
	painter_paint(painter, target, paint.primitives[:], paint.pixels_per_point)
	for id in textures.free {
		painter_remove_texture(painter, id)
	}
	if code := painter.gl.GetError(); code != gl.NO_ERROR {
		error := fmt.tprintf("glGetError: 0x%04x", code)
		support.log_event(.Error, LOG_TARGET, "The controls can't be drawn", {"error", error})
		self.failed = true
	}
}

@(private = "file")
gl_overlay_destroy :: proc(self: ^Gl_Overlay) {
	if painter, ok := &self.painter.?; ok {
		painter_destroy(painter)
	}
	support.arc_release(self.paint)
}

// Returns memory from `allocator`; free it with `painter_destroy`. The error
// lives in temp memory.
@(private = "file", require_results)
painter_make :: proc(functions: ^mln_gl.Gl, allocator := context.allocator) -> (painter: Painter, err: Maybe(string)) {
	painter.gl = functions^
	painter.program = program_make(functions) or_return
	// `Screen` is the program's one block.
	functions.UniformBlockBinding(painter.program, 0, SCREEN_BINDING)
	functions.GenVertexArrays(1, &painter.vertex_array)
	functions.GenBuffers(1, &painter.vertex_buffer)
	functions.GenBuffers(1, &painter.index_buffer)
	functions.GenBuffers(1, &painter.screen_buffer)
	painter.textures = make(map[Texture_Id]u32, allocator)
	return painter, nil
}

@(private = "file")
painter_destroy :: proc(self: ^Painter) {
	for _, &texture in self.textures {
		self.gl.DeleteTextures(1, &texture)
	}
	delete(self.textures)
	buffers := [?]u32{self.vertex_buffer, self.index_buffer, self.screen_buffer}
	self.gl.DeleteBuffers(len(buffers), &buffers[0])
	self.gl.DeleteVertexArrays(1, &self.vertex_array)
	self.gl.DeleteProgram(self.program)
	self^ = {}
}

// The error is the log of the stage that doesn't compile or of the link, in temp
// memory.
@(private = "file", require_results)
program_make :: proc(functions: ^mln_gl.Gl) -> (program: u32, err: Maybe(string)) {
	info_log :: proc(object: u32, get: proc "c" (object: u32, size: i32, length: ^i32, text: [^]u8)) -> string {
		text := make([]u8, 4096, context.temp_allocator)
		length: i32
		get(object, i32(len(text)), &length, raw_data(text))
		return string(text[:length])
	}
	program = functions.CreateProgram()
	defer if err != nil {
		functions.DeleteProgram(program)
		program = 0
	}
	header := cstring(HEADER_ES if functions.version.embedded else HEADER_DESKTOP)
	Stage :: struct {
		kind: u32,
		text: cstring,
	}
	for stage in ([?]Stage{{gl.VERTEX_SHADER, VERTEX_SHADER}, {gl.FRAGMENT_SHADER, FRAGMENT_SHADER}}) {
		shader := functions.CreateShader(stage.kind)
		// The program keeps the shader while it is attached.
		defer functions.DeleteShader(shader)
		texts := [2]cstring{header, stage.text}
		functions.ShaderSource(shader, len(texts), &texts[0], nil)
		functions.CompileShader(shader)
		compiled: i32
		functions.GetShaderiv(shader, gl.COMPILE_STATUS, &compiled)
		if compiled == 0 {
			return program, info_log(shader, functions.GetShaderInfoLog)
		}
		functions.AttachShader(program, shader)
	}
	functions.LinkProgram(program)
	linked: i32
	functions.GetProgramiv(program, gl.LINK_STATUS, &linked)
	if linked == 0 {
		return program, info_log(program, functions.GetProgramInfoLog)
	}
	return program, nil
}

// Deletes the texture `id`, if the painter has it.
@(private = "file")
painter_remove_texture :: proc(self: ^Painter, id: Texture_Id) {
	if id not_in self.textures {
		return
	}
	_, texture := delete_key(&self.textures, id)
	self.gl.DeleteTextures(1, &texture)
}

// Applies one of the controls' texture updates: a whole new texture, or a
// region of an existing one.
@(private = "file")
painter_update_texture :: proc(self: ^Painter, id: Texture_Id, delta: ^Image_Delta) {
	size, pixels, ok := mesh_texture_pixels(delta, context.temp_allocator)
	if !ok {
		return
	}
	width, height := i32(size[0]), i32(size[1])
	self.gl.ActiveTexture(gl.TEXTURE0)
	if pos, partial := delta.pos.?; partial {
		if texture, known := self.textures[id]; known {
			self.gl.BindTexture(gl.TEXTURE_2D, texture)
			self.gl.TexSubImage2D(
				gl.TEXTURE_2D,
				0,
				i32(pos[0]),
				i32(pos[1]),
				width,
				height,
				gl.RGBA,
				gl.UNSIGNED_BYTE,
				raw_data(pixels),
			)
		}
		return
	}
	painter_remove_texture(self, id)
	texture: u32
	self.gl.GenTextures(1, &texture)
	self.textures[id] = texture
	self.gl.BindTexture(gl.TEXTURE_2D, texture)
	wrap := wrap_mode(delta.options.wrap_mode)
	self.gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, texture_filter(delta.options.magnification))
	self.gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, texture_filter(delta.options.minification))
	self.gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, wrap)
	self.gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, wrap)
	self.gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, width, height, 0, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(pixels))
}

// Draws the controls' meshes into the framebuffer that is bound, clipped to
// their rectangles.
@(private = "file")
painter_paint :: proc(
	self: ^Painter,
	target: ^mln_gl.Overlay_Target,
	primitives: []Clipped_Shape,
	pixels_per_point: f32,
) {
	frame, ok := mesh_prepare_frame(
		primitives,
		{target.size.width, target.size.height},
		pixels_per_point,
		Texture_Id(0) in self.textures,
		context.temp_allocator,
	)
	if !ok {
		return
	}
	functions := &self.gl
	functions.Disable(gl.DEPTH_TEST)
	functions.Disable(gl.CULL_FACE)
	functions.ColorMask(true, true, true, true)
	functions.Enable(gl.SCISSOR_TEST)
	// Blend premultiplied colors.
	functions.Enable(gl.BLEND)
	functions.BlendEquation(gl.FUNC_ADD)
	functions.BlendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA)

	functions.UseProgram(self.program)
	screen := [4]f32{frame.screen_size[0], frame.screen_size[1], 0, 0}
	functions.BindBuffer(gl.UNIFORM_BUFFER, self.screen_buffer)
	functions.BufferData(gl.UNIFORM_BUFFER, size_of(screen), &screen, gl.DYNAMIC_DRAW)
	functions.BindBufferRange(gl.UNIFORM_BUFFER, SCREEN_BINDING, self.screen_buffer, 0, size_of(screen))
	functions.BindVertexArray(self.vertex_array)
	functions.BindBuffer(gl.ARRAY_BUFFER, self.vertex_buffer)
	functions.BufferData(gl.ARRAY_BUFFER, len(frame.vertices), raw_data(frame.vertices), gl.DYNAMIC_DRAW)
	functions.BindBuffer(gl.ELEMENT_ARRAY_BUFFER, self.index_buffer)
	functions.BufferData(gl.ELEMENT_ARRAY_BUFFER, len(frame.indices), raw_data(frame.indices), gl.DYNAMIC_DRAW)
	for location in 0 ..< u32(3) {
		functions.EnableVertexAttribArray(location)
	}
	functions.ActiveTexture(gl.TEXTURE0)

	for draw in frame.draws {
		texture := self.textures[draw.texture_id] or_continue
		x0, y0, x1, y1 := i32(draw.clip[0]), i32(draw.clip[1]), i32(draw.clip[2]), i32(draw.clip[3])
		// GL counts rows from the bottom.
		functions.Scissor(x0, i32(target.size.height) - y1, x1 - x0, y1 - y0)
		functions.BindTexture(gl.TEXTURE_2D, texture)
		// The draw's indices count from its first vertex.
		first := uintptr(draw.first_vertex) * MESH_VERTEX_STRIDE
		functions.VertexAttribPointer(0, 2, gl.FLOAT, false, MESH_VERTEX_STRIDE, first)
		functions.VertexAttribPointer(1, 2, gl.FLOAT, false, MESH_VERTEX_STRIDE, first + 8)
		functions.VertexAttribPointer(2, 4, gl.UNSIGNED_BYTE, true, MESH_VERTEX_STRIDE, first + 16)
		functions.DrawElements(
			gl.TRIANGLES,
			i32(draw.index_count),
			gl.UNSIGNED_INT,
			rawptr(uintptr(draw.first_index) * size_of(u32)),
		)
	}
}

@(private = "file", require_results)
texture_filter :: proc(filter: Texture_Filter) -> i32 {
	switch filter {
	case .Nearest:
		return gl.NEAREST
	case .Linear:
		return gl.LINEAR
	}
	return gl.LINEAR
}

@(private = "file", require_results)
wrap_mode :: proc(mode: Texture_Wrap_Mode) -> i32 {
	switch mode {
	case .Clamp_To_Edge:
		return gl.CLAMP_TO_EDGE
	case .Repeat:
		return gl.REPEAT
	case .Mirrored_Repeat:
		return gl.MIRRORED_REPEAT
	}
	return gl.CLAMP_TO_EDGE
}
