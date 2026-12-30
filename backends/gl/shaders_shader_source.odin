package mln_backends_gl

// Each shader's GLSL reads what the program's GL ES declarations name
// (shaders_declarations.odin). A uniform block binds at the id of the
// program's buffer of its block, or of the engine's (`uniform_block`). Every
// block a stage declares binds there, the projection block too: GL ES leaves
// a draw undefined whose program has a block without a buffer, whether or
// not the shader reads it. A program without a projection declares no
// projection block.
//
// A program with plain uniforms has no uniform blocks: each draw sets the
// uniforms that differ from the program's last draw's. WebGL2's programs do,
// as browsers convert the uniform blocks of a draw, and binding a buffer
// range for each costs them more than setting uniforms. Elsewhere a range
// is cheap to bind.

import "core:fmt"
import "core:strings"
import mln_gfx "mln:gfx"

// The bytes between the elements, of `element_size` bytes, of the GL buffer
// of a storage buffer, each of which starts at a multiple of `alignment`,
// where GL binds a uniform block of it. Fails for a size that std140 doesn't
// lay out. The error lives in temp memory.
@(private)
element_stride :: proc(element_size, alignment: int) -> (stride: int, err: Maybe(string)) {
	if element_size <= 0 || element_size % 16 != 0 {
		return 0, fmt.tprintf("a storage buffer of elements of %d bytes, which std140 doesn't lay out", element_size)
	}
	fits: bool
	stride, fits = next_multiple_of(element_size, max(alignment, 1))
	if !fits {
		return 0, fmt.tprintf("a storage buffer of elements of %d bytes overflows alignment", element_size)
	}
	return stride, nil
}

// The least multiple of `factor`, above 0, that is at least `value`, which is
// not negative. False where it overflows an `int`.
@(private = "file")
next_multiple_of :: proc(value, factor: int) -> (multiple: int, ok: bool) {
	past := value % factor
	if past == 0 {
		return value, true
	}
	if value > max(int) - (factor - past) {
		return 0, false
	}
	return value + factor - past, true
}

// The extension that GLSL ES 3.00 has `samplerExternalOES` with.
@(private = "file")
EXTERNAL_EXTENSION :: "#extension GL_OES_EGL_image_external_essl3 : require\n"

// The prefix of the define of a variant that samples a texture as a GL ES
// external texture, before the texture's name.
@(private)
EXTERNAL_DEFINE_PREFIX :: "EXTERNAL_u_"

// The source of `stage` of `key`'s program, whose GLSL ES `source` is,
// after `header`, the `#version` and the defines: the extension of the
// external textures that the stage samples, if any, the engine's
// declarations, the stage's prelude, the declarations of what the stage
// reads of the program, and the stage. Fails where the program has what GL
// ES can't declare (`declare_program`).
//
// Returns memory from `allocator`; the error lives in temp memory.
@(private)
compose :: proc(
	source: ^mln_gfx.Glsl_Es_Source,
	key: ^mln_gfx.Shader_Key,
	stage: mln_gfx.Stage,
	header: string,
	plain_uniforms: bool,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	program := key.program
	prefix, helpers, main_ := PRELUDE_VERTEX, mln_gfx.GLSL_VERTEX, source.vertex
	if stage == .Fragment {
		prefix, helpers, main_ = PRELUDE_FRAGMENT, mln_gfx.GLSL_FRAGMENT, source.fragment
	}
	external := external_textures(key)
	engine := declare_engine(program, stage, plain_uniforms)
	declarations := declare_program(program, source.declarations, stage, plain_uniforms, external) or_return
	// An extension goes before anything but the preprocessor's lines.
	extension := ""
	for &texture, slot in program.textures {
		if external[slot] &&
		   !mln_gfx.program_texture_is_unused(&texture) &&
		   mln_gfx.stage_reads(stage, texture.stages) {
			extension = EXTERNAL_EXTENSION
		}
	}
	vertex := stage == .Vertex ? program.sources.vertex_prelude.glsl : ""
	fog := stage == .Fragment && mln_gfx.program_fragment_reads_paint_params(program) ? mln_gfx.GLSL_FOG : ""
	return strings.concatenate(
			{header, extension, engine, prefix, helpers, declarations, vertex, fog, main_},
			allocator,
		),
		nil
}

// For each texture of the program of `key`, whether the variant samples it as
// an external texture. In temp memory.
@(private = "file")
external_textures :: proc(key: ^mln_gfx.Shader_Key) -> []bool {
	external := make([]bool, len(key.program.textures), context.temp_allocator)
	for define in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
		if !strings.has_prefix(define.name, EXTERNAL_DEFINE_PREFIX) {
			continue
		}
		for texture, slot in key.program.textures {
			external[slot] ||= texture.name == define.name[len(EXTERNAL_DEFINE_PREFIX):]
		}
	}
	return external
}

// Where a uniform block of a program's GLSL binds.
@(private)
Uniform_Block_Info :: struct {
	// The id of the buffer the block reads, which is its binding point.
	id:           mln_gfx.Block_Binding,
	// The size of the block.
	size:         int,
	// Where the block holds an element of a storage buffer, the element's
	// size, and the bytes between the elements of the GL buffer; else 0.
	element_size: int,
	stride:       int,
}

// Where `program`'s uniform block `name` binds, where GL binds ranges of
// buffers at multiples of `alignment` bytes: at its buffer's id, of the
// program's buffers or the paint parameters, or, for the projection block,
// at the projection's id, where a draw binds an element of a storage buffer
// of them or, for a projection of the draw's own, a uniform buffer of one.
// False for a block of no buffer, or of elements that std140 doesn't lay
// out.
@(private)
@(require_results)
uniform_block :: proc(
	program: ^mln_gfx.Program,
	name: string,
	alignment: int,
) -> (
	info: Uniform_Block_Info,
	ok: bool,
) {
	for buffer in program_block_buffers(program) {
		block := mln_gfx.program_buffer_block(buffer)
		if block == nil || block.name != name {
			continue
		}
		info.id = buffer.id.(mln_gfx.Block_Binding) or_return
		info.size = block.size
		if storage, is_storage := buffer.kind.(mln_gfx.Buffer_Kind_Storage); is_storage {
			stride, err := element_stride(storage.stride, alignment)
			if err != nil {
				return {}, false
			}
			info.element_size, info.stride = storage.stride, stride
		}
		return info, true
	}
	return {}, false
}
