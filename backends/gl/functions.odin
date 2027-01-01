package mln_backends_gl

// OpenGL's functions, looked up at run time for each context outside a browser: those of OpenGL ES
// 3.0 that desktop OpenGL 3.3 has too, and the few that differ between them.
//
// A process can have contexts of both, and of several libraries, whose functions
// differ, so each keeps a table of its own rather than the one table of
// vendor:OpenGL. A field is the function `gl<field>`.

import "base:runtime"
import "core:fmt"
import "core:strings"

// A fence of a share group, a `GLsync`; nil is none.
Gl_Sync :: distinct rawptr

// The functions that every context has. An object is named by a number that isn't
// 0, and 0 is none.
Gl_Functions :: struct {
	ActiveTexture:                  proc "c" (unit: u32),
	AttachShader:                   proc "c" (program, shader: u32),
	BindBuffer:                     proc "c" (target, buffer: u32),
	BindBufferRange:                proc "c" (target, index, buffer: u32, offset, size: int),
	BindFramebuffer:                proc "c" (target, framebuffer: u32),
	BindRenderbuffer:               proc "c" (target, renderbuffer: u32),
	BindSampler:                    proc "c" (unit, sampler: u32),
	BindTexture:                    proc "c" (target, texture: u32),
	BindVertexArray:                proc "c" (vertex_array: u32),
	BeginQuery:                     proc "c" (target, query: u32),
	BlitFramebuffer:                proc "c" (
		from_x0, from_y0, from_x1, from_y1, to_x0, to_y0, to_x1, to_y1: i32,
		mask, filter: u32,
	),
	BlendColor:                     proc "c" (r, g, b, a: f32),
	BlendEquation:                  proc "c" (mode: u32),
	BlendFunc:                      proc "c" (source, destination: u32),
	BufferData:                     proc "c" (target: u32, size: int, data: rawptr, usage: u32),
	BufferSubData:                  proc "c" (target: u32, offset, size: int, data: rawptr),
	CheckFramebufferStatus:         proc "c" (target: u32) -> u32,
	Clear:                          proc "c" (mask: u32),
	ClearColor:                     proc "c" (r, g, b, a: f32),
	ClearStencil:                   proc "c" (value: i32),
	ClientWaitSync:                 proc "c" (sync: Gl_Sync, flags: u32, nanoseconds: u64) -> u32,
	ColorMask:                      proc "c" (r, g, b, a: bool),
	CompileShader:                  proc "c" (shader: u32),
	CopyTexSubImage2D:              proc "c" (target: u32, level, to_x, to_y, x, y, width, height: i32),
	CreateProgram:                  proc "c" () -> u32,
	CreateShader:                   proc "c" (stage: u32) -> u32,
	CullFace:                       proc "c" (side: u32),
	DeleteBuffers:                  proc "c" (count: i32, buffers: [^]u32),
	DeleteFramebuffers:             proc "c" (count: i32, framebuffers: [^]u32),
	DeleteProgram:                  proc "c" (program: u32),
	DeleteQueries:                  proc "c" (count: i32, queries: [^]u32),
	DeleteRenderbuffers:            proc "c" (count: i32, renderbuffers: [^]u32),
	DeleteSamplers:                 proc "c" (count: i32, samplers: [^]u32),
	DeleteShader:                   proc "c" (shader: u32),
	DeleteSync:                     proc "c" (sync: Gl_Sync),
	DeleteTextures:                 proc "c" (count: i32, textures: [^]u32),
	DeleteVertexArrays:             proc "c" (count: i32, vertex_arrays: [^]u32),
	DepthFunc:                      proc "c" (function: u32),
	DepthMask:                      proc "c" (write: bool),
	Disable:                        proc "c" (capability: u32),
	DrawBuffers:                    proc "c" (count: i32, buffers: [^]u32),
	DrawElements:                   proc "c" (mode: u32, count: i32, type: u32, offset: rawptr),
	DrawElementsInstanced:          proc "c" (mode: u32, count: i32, type: u32, offset: rawptr, instances: i32),
	Enable:                         proc "c" (capability: u32),
	EnableVertexAttribArray:        proc "c" (location: u32),
	EndQuery:                       proc "c" (target: u32),
	FenceSync:                      proc "c" (condition, flags: u32) -> Gl_Sync,
	Finish:                         proc "c" (),
	Flush:                          proc "c" (),
	FramebufferRenderbuffer:        proc "c" (target, attachment, renderbuffer_target, renderbuffer: u32),
	FramebufferTexture2D:           proc "c" (target, attachment, texture_target, texture: u32, level: i32),
	FrontFace:                      proc "c" (winding: u32),
	GenBuffers:                     proc "c" (count: i32, buffers: [^]u32),
	GenFramebuffers:                proc "c" (count: i32, framebuffers: [^]u32),
	GenQueries:                     proc "c" (count: i32, queries: [^]u32),
	GenRenderbuffers:               proc "c" (count: i32, renderbuffers: [^]u32),
	GenSamplers:                    proc "c" (count: i32, samplers: [^]u32),
	GenTextures:                    proc "c" (count: i32, textures: [^]u32),
	GenVertexArrays:                proc "c" (count: i32, vertex_arrays: [^]u32),
	GenerateMipmap:                 proc "c" (target: u32),
	GetActiveUniformBlockName:      proc "c" (program, index: u32, size: i32, length: ^i32, name: [^]u8),
	GetActiveUniformBlockiv:        proc "c" (program, index, parameter: u32, value: [^]i32),
	GetAttribLocation:              proc "c" (program: u32, name: cstring) -> i32,
	GetError:                       proc "c" () -> u32,
	GetFloatv:                      proc "c" (parameter: u32, value: [^]f32),
	GetIntegerv:                    proc "c" (parameter: u32, value: [^]i32),
	GetProgramInfoLog:              proc "c" (program: u32, size: i32, length: ^i32, text: [^]u8),
	GetProgramiv:                   proc "c" (program, parameter: u32, value: [^]i32),
	GetQueryObjectuiv:              proc "c" (query, parameter: u32, value: [^]u32),
	GetShaderInfoLog:               proc "c" (shader: u32, size: i32, length: ^i32, text: [^]u8),
	GetShaderiv:                    proc "c" (shader, parameter: u32, value: [^]i32),
	GetString:                      proc "c" (name: u32) -> cstring,
	GetStringi:                     proc "c" (name, index: u32) -> cstring,
	GetUniformLocation:             proc "c" (program: u32, name: cstring) -> i32,
	IsFramebuffer:                  proc "c" (framebuffer: u32) -> bool,
	IsTexture:                      proc "c" (texture: u32) -> bool,
	LineWidth:                      proc "c" (width: f32),
	LinkProgram:                    proc "c" (program: u32),
	PixelStorei:                    proc "c" (parameter: u32, value: i32),
	ReadBuffer:                     proc "c" (source: u32),
	ReadPixels:                     proc "c" (x, y, width, height: i32, format, type: u32, pixels: rawptr),
	RenderbufferStorage:            proc "c" (target, format: u32, width, height: i32),
	RenderbufferStorageMultisample: proc "c" (target: u32, samples: i32, format: u32, width, height: i32),
	SamplerParameterf:              proc "c" (sampler, parameter: u32, value: f32),
	SamplerParameteri:              proc "c" (sampler, parameter: u32, value: i32),
	Scissor:                        proc "c" (x, y, width, height: i32),
	ShaderSource:                   proc "c" (shader: u32, count: i32, texts: [^]cstring, lengths: [^]i32),
	StencilFunc:                    proc "c" (function: u32, reference: i32, mask: u32),
	StencilMask:                    proc "c" (mask: u32),
	StencilOp:                      proc "c" (fail, depth_fail, pass: u32),
	TexImage2D:                     proc "c" (
		target: u32,
		level, internal_format, width, height, border: i32,
		format, type: u32,
		pixels: rawptr,
	),
	TexParameteri:                  proc "c" (target, parameter: u32, value: i32),
	TexSubImage2D:                  proc "c" (
		target: u32,
		level, x, y, width, height: i32,
		format, type: u32,
		pixels: rawptr,
	),
	Uniform1f:                      proc "c" (location: i32, value: f32),
	Uniform1i:                      proc "c" (location, value: i32),
	Uniform1ui:                     proc "c" (location: i32, value: u32),
	Uniform2f:                      proc "c" (location: i32, x, y: f32),
	Uniform3f:                      proc "c" (location: i32, x, y, z: f32),
	Uniform4f:                      proc "c" (location: i32, x, y, z, w: f32),
	Uniform4fv:                     proc "c" (location, count: i32, values: [^]f32),
	Uniform4ui:                     proc "c" (location: i32, x, y, z, w: u32),
	UniformMatrix4fv:               proc "c" (location, count: i32, transpose: bool, values: [^]f32),
	UniformBlockBinding:            proc "c" (program, index, binding: u32),
	UseProgram:                     proc "c" (program: u32),
	VertexAttribDivisor:            proc "c" (location, divisor: u32),
	VertexAttribPointer:            proc "c" (
		location: u32,
		components: i32,
		type: u32,
		normalized: bool,
		stride: i32,
		offset: uintptr,
	),
	Viewport:                       proc "c" (x, y, width, height: i32),
	WaitSync:                       proc "c" (sync: Gl_Sync, flags: u32, nanoseconds: u64),
}

// The functions that some contexts lack: call one only where the context's version
// or extensions have it.
Gl_Optional_Functions :: struct {
	// Desktop OpenGL's, which has the `f32` ones from 4.1.
	ClearDepth:                  proc "c" (depth: f64),
	DepthRange:                  proc "c" (near, far: f64),
	// OpenGL ES's.
	ClearDepthf:                 proc "c" (depth: f32),
	DepthRangef:                 proc "c" (near, far: f32),
	// OpenGL ES 3.0, desktop OpenGL 4.3 and `ARB_invalidate_subdata`.
	InvalidateFramebuffer:       proc "c" (target: u32, count: i32, attachments: [^]u32),
	// OpenGL ES 3.0, desktop OpenGL 4.2 and `ARB_internalformat_query`.
	GetInternalformativ:         proc "c" (target, format, parameter: u32, size: i32, values: [^]i32),
	// `ARB_timer_query`, and `EXT_disjoint_timer_query`.
	GetQueryObjectui64v:         proc "c" (query, parameter: u32, value: [^]u64),
	GetQueryObjectui64vEXT:      proc "c" (query, parameter: u32, value: [^]u64),
	// `KHR_parallel_shader_compile` and `ARB_parallel_shader_compile`.
	MaxShaderCompilerThreadsKHR: proc "c" (count: u32),
	MaxShaderCompilerThreadsARB: proc "c" (count: u32),
}

// The version that `GL_VERSION` says.
Gl_Version :: struct {
	major:    int,
	minor:    int,
	// Whether it is OpenGL ES.
	embedded: bool,
}

// The functions of a context, which are called while it is current.
Gl :: struct {
	using functions: Gl_Functions,
	using optional:  Gl_Optional_Functions,
	version:         Gl_Version,
}

// The functions of the context that is current, of those that `lookup` finds.
// Returns the first name that it finds none for, or "", in temp memory.
@(private)
@(require_results)
gl_load :: proc(source: ^$S, lookup: proc(source: ^S, name: cstring) -> rawptr) -> (gl: Gl, missing: string) {
	lookup_erased := (proc(source: rawptr, name: cstring) -> rawptr)(lookup)
	missing = functions_fill(&gl.functions, type_info_of(Gl_Functions), "gl", source, lookup_erased)
	if missing != "" {
		return {}, missing
	}
	functions_fill(&gl.optional, type_info_of(Gl_Optional_Functions), "gl", source, lookup_erased)
	gl.version = gl_version_parse(gl_string(&gl, GL_VERSION))
	return gl, ""
}

// Sets each field of `table`, a struct of procedures, to what `lookup` finds under
// `prefix` and the field's name. Returns the first name that it finds nothing for,
// or "", in temp memory.
@(private)
functions_fill :: proc(
	table: rawptr,
	type: ^runtime.Type_Info,
	prefix: string,
	source: rawptr,
	lookup: proc(source: rawptr, name: cstring) -> rawptr,
) -> (
	missing: string,
) {
	fields, is_struct := runtime.type_info_base(type).variant.(^runtime.Type_Info_Struct)
	if !is_struct {
		return ""
	}
	for i in 0 ..< int(fields.field_count) {
		name := fmt.ctprintf("%s%s", prefix, fields.names[i])
		address := lookup(source, name)
		if address == nil && missing == "" {
			missing = string(name)
		}
		(^rawptr)(uintptr(table) + fields.offsets[i])^ = address
	}
	return missing
}

// The version of a `GL_VERSION`, such as `OpenGL ES 3.2 Mesa 26.0.8` or
// `4.6 (Core Profile) Mesa 26.0.8`. A number that isn't there is 0.
@(private)
@(require_results)
gl_version_parse :: proc(text: string) -> (version: Gl_Version) {
	rest := text
	version.embedded = strings.has_prefix(text, "OpenGL ES")
	if version.embedded {
		at := strings.index_any(text, "0123456789")
		rest = text[at:] if at >= 0 else ""
	}
	version.major, rest = leading_number(rest)
	if strings.has_prefix(rest, ".") {
		version.minor, _ = leading_number(rest[1:])
	}
	return version
}

// The number that `text` starts with, 0 for none, and what follows it.
@(private)
@(require_results)
leading_number :: proc(text: string) -> (number: int, rest: string) {
	end := 0
	for end < len(text) && text[end] >= '0' && text[end] <= '9' {
		number = number * 10 + int(text[end] - '0')
		end += 1
	}
	return number, text[end:]
}

// Whether the version is `major`.`minor` or later.
@(private)
@(require_results)
gl_version_at_least :: proc(version: Gl_Version, major, minor: int) -> bool {
	return version.major > major || version.major == major && version.minor >= minor
}

// GL's string `name`. Borrowed: valid while the context lives.
@(private)
@(require_results)
gl_string :: proc(gl: ^Gl, name: u32) -> string {
	return string(gl.GetString(name))
}

// Whether the current context has the extension `name`, which is without its
// `GL_`.
@(private)
@(require_results)
gl_has_extension :: proc(gl: ^Gl, name: string) -> bool {
	for index in 0 ..< gl_integer(gl, GL_NUM_EXTENSIONS) {
		extension := string(gl.GetStringi(GL_EXTENSIONS, u32(index)))
		if strings.trim_prefix(extension, "GL_") == name {
			return true
		}
	}
	return false
}

// The value of a parameter of one integer.
@(private)
@(require_results)
gl_integer :: proc(gl: ^Gl, parameter: u32) -> (value: i32) {
	gl.GetIntegerv(parameter, &value)
	return value
}

// A new object that `generate` makes, or 0.
@(private)
@(require_results)
gl_generate :: proc(generate: proc "c" (count: i32, objects: [^]u32)) -> (object: u32) {
	generate(1, &object)
	return object
}

// Deletes `object` with `destroy`.
@(private)
gl_delete :: proc(destroy: proc "c" (count: i32, objects: [^]u32), object: u32) {
	object := object
	destroy(1, &object)
}
