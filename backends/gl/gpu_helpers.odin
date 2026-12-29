#+build !js
package mln_backends_gl

// Conversions, errors, deletions and the reading of pixels that the backend's `Gl_Gpu`
// shares.

import "core:fmt"
import "core:slice"
import "core:strings"

import mln_gfx "mln:gfx"
import "mln:support"

// The internal format, format and type of `format`, or false for one OpenGL ES 3.0 lacks.
@(private)
@(require_results)
texture_format :: proc(format: mln_gfx.Texture_Format) -> (internal: u32, layout: u32, kind: u32, ok: bool) {
	switch format {
	case .R8_Unorm:
		return GL_R8, GL_RED, GL_UNSIGNED_BYTE, true
	case .Rg8_Unorm:
		return GL_RG8, GL_RG, GL_UNSIGNED_BYTE, true
	case .R16_Float:
		return GL_R16F, GL_RED, GL_HALF_FLOAT, true
	case .R32_Float:
		return GL_R32F, GL_RED, GL_FLOAT, true
	case .Rgba8_Unorm:
		return GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, true
	case .Rgba8_Unorm_Srgb:
		return GL_SRGB8_ALPHA8, GL_RGBA, GL_UNSIGNED_BYTE, true
	case .Rgb10a2_Unorm:
		return GL_RGB10_A2, GL_RGBA, GL_UNSIGNED_INT_2_10_10_10_REV, true
	case .Rgba16_Float:
		return GL_RGBA16F, GL_RGBA, GL_HALF_FLOAT, true
	case .Rgba32_Float:
		return GL_RGBA32F, GL_RGBA, GL_FLOAT, true
	case .Depth16_Unorm:
		return GL_DEPTH_COMPONENT16, GL_DEPTH_COMPONENT, GL_UNSIGNED_SHORT, true
	case .Depth32_Float:
		return GL_DEPTH_COMPONENT32F, GL_DEPTH_COMPONENT, GL_FLOAT, true
	case .Depth24_Plus_Stencil8:
		return GL_DEPTH24_STENCIL8, GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, true
	case .Depth32_Float_Stencil8:
		return GL_DEPTH32F_STENCIL8, GL_DEPTH_STENCIL, GL_FLOAT_32_UNSIGNED_INT_24_8_REV, true
	case .Bgra8_Unorm, .Bgra8_Unorm_Srgb:
	}
	return 0, 0, 0, false
}

// The GL buffer target a buffer of `usage` binds to.
@(private)
@(require_results)
buffer_target :: proc(usage: mln_gfx.Buffer_Usage) -> u32 {
	switch usage {
	case .Vertex:
		return GL_ARRAY_BUFFER
	case .Index:
		return GL_ELEMENT_ARRAY_BUFFER
	case .Uniform, .Storage:
	}
	return GL_UNIFORM_BUFFER
}

// The major and minor version of the Mesa that a `GL_VERSION` names, as in
// `4.6 (Core Profile) Mesa 25.1.0`.
@(private)
@(require_results)
mesa_version :: proc(text: string) -> (version: [2]int, ok: bool) {
	at := strings.index(text, "Mesa ")
	if at < 0 {
		return {}, false
	}
	rest := text[at + len("Mesa "):]
	major, after_major := leading_number(rest)
	if len(after_major) == len(rest) || after_major == "" {
		return {}, false
	}
	minor, after_minor := leading_number(after_major[1:])
	if len(after_minor) == len(after_major) - 1 {
		return {}, false
	}
	return {major, minor}, true
}

// The attachments of `framebuffer`, the default framebuffer where 0, that `attachment`, of a
// format with stencil where `has_stencil`, discards when its pass ends: those it doesn't
// store, but where `keeps_loaded` only those of them it clears.
@(private)
@(require_results)
discarded_attachments :: proc(
	framebuffer: u32,
	attachment: mln_gfx.Depth_Stencil_Attachment,
	has_stencil: bool,
	keeps_loaded: bool,
) -> (
	discards: Discards,
) {
	add :: proc(discards: ^Discards, attachment: u32) {
		discards.attachments[discards.count] = attachment
		discards.count += 1
	}
	_, loads_depth := attachment.depth.(mln_gfx.Load_Op_Load)
	if attachment.depth_store == .Discard && !(keeps_loaded && loads_depth) {
		add(&discards, GL_DEPTH if framebuffer == 0 else GL_DEPTH_ATTACHMENT)
	}
	_, loads_stencil := attachment.stencil.(mln_gfx.Load_Op_Load)
	if has_stencil && attachment.stencil_store == .Discard && !(keeps_loaded && loads_stencil) {
		add(&discards, GL_STENCIL if framebuffer == 0 else GL_STENCIL_ATTACHMENT)
	}
	return discards
}

// The attachments that a pass discards, for `glInvalidateFramebuffer`: the first `count`.
@(private)
Discards :: struct {
	attachments: [2]u32,
	count:       int,
}

@(private)
delete_buffer :: proc(gl: ^Gl, state: ^State, buffer: u32) {
	state_forget_uniform_buffer(state, buffer)
	gl_delete(gl.DeleteBuffers, buffer)
}

@(private)
delete_program :: proc(gl: ^Gl, state: ^State, program: u32) {
	state_forget_program(state, program)
	gl.DeleteProgram(program)
}

@(private)
delete_vertex_arrays :: proc(gl: ^Gl, state: ^State, geometry: ^Geometry) {
	for made in geometry.vertex_arrays {
		state_forget_vertex_array(state, made.object)
		gl_delete(gl.DeleteVertexArrays, made.object)
	}
}

@(private)
delete_sampler :: proc(gl: ^Gl, state: ^State, sampler: Sampler) {
	for object in ([2]u32{sampler.object, sampler.unmipmapped}) {
		if object != 0 {
			state_forget_sampler(state, object)
			gl_delete(gl.DeleteSamplers, object)
		}
	}
}

// GL keeps one flag for each kind of error, so there are only a few; a lost context can
// report one on every call, so `take_errors` stops after this many.
@(private = "file")
MAX_ERRORS :: 8

// Takes the errors GL recorded, which waits for GL to run every call so far. In temp
// memory.
@(private)
take_errors :: proc(gl: ^Gl) -> []u32 {
	errors: [dynamic]u32
	errors.allocator = context.temp_allocator
	for len(errors) < MAX_ERRORS {
		error := gl.GetError()
		if error == GL_NO_ERROR {
			break
		}
		append(&errors, error)
	}
	return errors[:]
}

@(private)
log_gl_error :: proc(message: string, error: u32) {
	support.log_event(.Error, LOG_TARGET_GRAPHICS_BACKEND, message, {"error", fmt.tprintf("%#x", error)})
}

// Takes the errors GL recorded and logs each with `message`.
@(private)
log_gl_errors :: proc(gl: ^Gl, message: string) {
	for error in take_errors(gl) {
		log_gl_error(message, error)
	}
}

// The error of a shader that failed to compile or link, as `message` says:
// `mln_gfx.Gpu_Error_Out_Of_Memory` where GL recorded that it ran out of memory.
@(private)
@(require_results)
build_error :: proc(gl: ^Gl, message: string) -> mln_gfx.Gpu_Error {
	if slice.contains(take_errors(gl), GL_OUT_OF_MEMORY) {
		return mln_gfx.Gpu_Error_Out_Of_Memory(message)
	}
	return mln_gfx.Gpu_Error_Invalid(message)
}

// Reads `region` of the bound framebuffer, `height` pixels tall, as RGBA texels in rows
// from the top: GL's rows start at the bottom. Returns memory from `allocator`; free it with
// `delete`.
@(private)
@(require_results)
read_pixels :: proc(
	gl: ^Gl,
	state: ^State,
	height: u32,
	region: mln_gfx.Texture_Region,
	allocator := context.allocator,
) -> [dynamic]u8 {
	row := int(region.size.width) * 4
	rows := int(region.size.height)
	pixels := make([dynamic]u8, row * rows, allocator)
	if len(pixels) == 0 {
		return pixels
	}
	// Packed tightly into `pixels`.
	state_set_pixel_store_pack_alignment(state, gl, 1)
	gl.ReadPixels(
		i32(region.x),
		i32(height - region.y - region.size.height),
		i32(region.size.width),
		i32(region.size.height),
		GL_RGBA,
		GL_UNSIGNED_BYTE,
		raw_data(pixels),
	)
	for top in 0 ..< rows / 2 {
		bottom := rows - 1 - top
		slice.ptr_swap_non_overlapping(&pixels[top * row], &pixels[bottom * row], row)
	}
	return pixels
}

// The error of a video texture that GL refused, from the errors it recorded, which it
// reports in arbitrary order; nil for none. Failing to allocate can be retried even when GL
// recorded another error too.
@(private)
@(require_results)
texture_error :: proc(errors: []u32) -> mln_gfx.Gpu_Error {
	if len(errors) == 0 {
		return nil
	}
	exhausted := slice.contains(errors, GL_OUT_OF_MEMORY)
	error := u32(GL_OUT_OF_MEMORY) if exhausted else errors[len(errors) - 1]
	message := fmt.tprintf("importing a video texture: OpenGL error %#x", error)
	if exhausted {
		return mln_gfx.Gpu_Error_Out_Of_Memory(message)
	}
	return mln_gfx.Gpu_Error_Unsupported(message)
}
