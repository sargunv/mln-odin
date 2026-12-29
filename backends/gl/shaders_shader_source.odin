package mln_backends_gl

// Each shader's GLSL reads what the program's GL ES declarations name
// (shaders_declarations.odin). A uniform block binds at the id of the
// program's buffer of its block, or of the engine's (`uniform_block`). Every
// block a stage declares binds there, the projection block too: WebGL2
// rejects a draw whose program has a block without a buffer, whether or not
// the shader reads it. A program without a projection declares no projection
// block.

import "core:fmt"
import "core:math"
import "core:strings"
import mln_gfx "mln:gfx"

// The most bytes of a uniform block that holds a window of a storage
// buffer's elements.
//
// Kept this small as a workaround for a driver bug on Adreno 3xx phones,
// seen on an Adreno 308 in Chrome, where maps came out blank. The driver
// skips a draw, without a GL error, when the arrays its vertex shader
// indexes in uniform blocks total more than 7,680 bytes. A vertex shader
// reads at most three windows, so 2 KiB each stays under that. Every
// WebGL2 context gets the small windows rather than a list of GPUs: which
// drivers have the bug isn't known, and smaller windows cost little.
@(private)
WINDOW_SIZE :: 2048

// How a uniform block holds a window of a storage buffer's elements, which
// the GL buffer holds `stride` bytes apart: `len` of them, from an element
// whose offset GL binds at.
//
// A draw binds the window from the last multiple of `step` elements at or
// before its element, whose offset is a multiple of the alignment GL binds
// at, so a window binds for every `step` elements.
@(private)
Element_Array :: struct {
	// The bytes between elements, a multiple of 16, at least the element's
	// size: the element's size, unless no window of elements that close
	// starts at a multiple of the alignment, and then a multiple of it.
	stride: int,
	// The elements a window holds.
	len:    int,
	// The elements between the windows that draws bind, at most `len`.
	step:   int,
}

// The windows of elements of `element_size` bytes, a multiple of 16, that
// GL binds at multiples of `alignment` bytes. Fails for an element of
// another size, or one larger than a window. The error lives in temp memory.
@(private = "file")
element_array_windowed :: proc(element_size, alignment: int) -> (array: Element_Array, err: Maybe(string)) {
	if element_size <= 0 || element_size % 16 != 0 {
		return {}, unaligned_element_error(element_size)
	}
	aligned := max(alignment, 1)
	spaced, fits := next_multiple_of(element_size, aligned / math.gcd(aligned, 16) * 16)
	for stride in ([2]int{element_size, spaced if fits else max(int)}) {
		len_ := WINDOW_SIZE / stride
		// The elements between offsets that are multiples of both the
		// stride and the alignment.
		period := aligned / math.gcd(aligned, stride)
		step := len_ / period * period
		if step > 0 {
			return {stride, len_, step}, nil
		}
	}
	return {}, fmt.tprintf("a storage buffer of elements of %d bytes, larger than a uniform block", element_size)
}

// A single-element uniform block layout: each element starts at a multiple
// of `alignment`, and draws bind one element at a time without array
// indexing or index uniforms. The error lives in temp memory.
@(private = "file")
element_array_single :: proc(element_size, alignment: int) -> (array: Element_Array, err: Maybe(string)) {
	if element_size <= 0 || element_size % 16 != 0 {
		return {}, unaligned_element_error(element_size)
	}
	stride, fits := next_multiple_of(element_size, max(alignment, 1))
	if !fits {
		return {}, fmt.tprintf("a storage buffer of elements of %d bytes overflows alignment", element_size)
	}
	return {stride, 1, 1}, nil
}

// Packed windows when `packed` (WebGL2), or one element per uniform block
// otherwise (native OpenGL and OpenGL ES, where per-draw `glBindBufferRange`
// is cheap and dynamic UBO array indexing inhibits shader constant-register
// promotion). The error lives in temp memory.
@(private)
element_array_make :: proc(element_size, alignment: int, packed: bool) -> (array: Element_Array, err: Maybe(string)) {
	if packed {
		return element_array_windowed(element_size, alignment)
	}
	return element_array_single(element_size, alignment)
}

@(private = "file")
unaligned_element_error :: proc(element_size: int) -> string {
	return fmt.tprintf("a storage buffer of elements of %d bytes, which std140 doesn't lay out", element_size)
}

// Whether draws bind a multi-element array window indexed by uniforms,
// rather than a single element per uniform block.
@(private)
@(require_results)
element_array_is_window :: proc(self: Element_Array) -> bool {
	return self.len > 1
}

// The window of the element `element`: its first element.
@(private)
@(require_results)
element_array_window :: proc(self: Element_Array, element: u64) -> u64 {
	return element / u64(self.step) * u64(self.step)
}

// The bytes of a GL buffer that holds `count` elements, which the window of
// each of them fits in. False where they overflow an `int`.
@(private)
@(require_results)
element_array_buffer_size :: proc(self: Element_Array, count: int) -> (size: int, ok: bool) {
	last := u64(max(count - 1, 0))
	elements := int(element_array_window(self, last))
	if elements > max(int) - self.len || elements + self.len > max(int) / self.stride {
		return 0, false
	}
	return (elements + self.len) * self.stride, true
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
// reads of the program, and the stage. GL binds windows of storage buffers
// at multiples of `alignment` bytes. Fails where the program has what GL ES
// can't declare (`declare_program`).
//
// Returns memory from `allocator`; the error lives in temp memory.
@(private)
compose :: proc(
	source: ^mln_gfx.Glsl_Es_Source,
	key: ^mln_gfx.Shader_Key,
	stage: mln_gfx.Stage,
	header: string,
	alignment: int,
	packed: bool,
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
	engine := declare_engine(program, stage, alignment, packed) or_return
	declarations := declare_program(program, source.declarations, stage, alignment, packed, external) or_return
	// An extension goes before anything but the preprocessor's lines.
	extension := ""
	for &texture, slot in program.textures {
		if external[slot] &&
		   !mln_gfx.program_texture_is_unused(&texture) &&
		   mln_gfx.stage_reads(stage, texture.stages) {
			extension = EXTERNAL_EXTENSION
		}
	}
	fog := stage == .Fragment && mln_gfx.program_fragment_reads_paint_params(program) ? mln_gfx.GLSL_FOG : ""
	return strings.concatenate({header, extension, engine, prefix, helpers, declarations, fog, main_}, allocator), nil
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
	// The name of the buffer the block reads. Borrowed: static.
	buffer:       string,
	// The size of the block.
	size:         int,
	// Where the block holds a window of a storage buffer's elements, the
	// size of an element of the buffer; else 0.
	element_size: int,
	// The windows of a storage buffer's elements.
	elements:     Element_Array,
}

// Where `program`'s uniform block `name` binds, where GL binds windows of
// storage buffers at multiples of `alignment` bytes: at its buffer's id, of
// the program's buffers or the paint parameters, or, for the projection
// block, at the projection's id, where a draw binds a window of a storage
// buffer of them or, for a projection of the draw's own, a uniform buffer
// of one. False for a block of no buffer, or of elements that no window
// holds.
@(private)
@(require_results)
uniform_block :: proc(
	program: ^mln_gfx.Program,
	name: string,
	alignment: int,
	packed: bool,
) -> (
	info: Uniform_Block_Info,
	ok: bool,
) {
	buffer: ^mln_gfx.Program_Buffer
	element_size := 0
	if name == mln_gfx.projection_ubo_block.name {
		buffer = &mln_gfx.projection_buffer
		if program.projection == .Per_Draw {
			element_size = mln_gfx.projection_ubo_block.size
		}
	} else {
		for read in program_blocks(program) {
			block := mln_gfx.program_buffer_block(read.buffer)
			if block != nil && block.name == name {
				buffer = read.buffer
				break
			}
		}
		if buffer == nil {
			return {}, false
		}
		if storage, is_storage := buffer.kind.(mln_gfx.Buffer_Kind_Storage); is_storage {
			element_size = storage.stride
		}
	}
	id := buffer.id.(mln_gfx.Block_Binding) or_return
	block := mln_gfx.program_buffer_block(buffer)
	info = {
		id     = id,
		buffer = buffer.name,
		size   = block.size,
	}
	if element_size == 0 {
		return info, true
	}
	elements, err := element_array_make(element_size, alignment, packed)
	if err != nil {
		return {}, false
	}
	if element_array_is_window(elements) {
		info.size = elements.len * elements.stride
	}
	info.element_size, info.elements = element_size, elements
	return info, true
}
