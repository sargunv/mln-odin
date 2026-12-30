package mln_backends_vulkan

// Retain only the stage pairs a map uses. Paint specializations share
// both the compressed modules and the cache entry.

import "core:fmt"
import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"
import "mln:support"
import brotli_decompressor "mln:third_party/brotli_decompressor"

// The modules of a variant, as SPIR-V words. Crosses threads.
@(private)
Stages :: struct {
	using arc: support.Arc,
	vertex:    []u32, // Owned.
	fragment:  []u32, // Owned.
}

// A variant by its program and its id in the program's pack.
@(private = "file")
Stages_Key :: struct {
	program: ^mln_gfx.Program, // Borrowed: static.
	variant: [16]u8,
}

// Guarded by its own mutex. It keeps what it loads for the process.
@(private = "file")
stages_cache := mln_gfx.Once_Cache(Stages_Key, Stages) {
	allocator = support.heap_allocator(),
}

// The modules of `key`, whose uniforms select others only where it reads all its
// paint from them (`mln_gfx.spirv_specializes_paint`): a strong reference that the caller releases with `support.arc_release`. The error lives in temp memory.
@(private)
stages_load :: proc(key: ^mln_gfx.Shader_Key) -> (stages: ^Stages, err: Maybe(string)) {
	context.allocator = support.heap_allocator()
	shared := key^
	if mln_gfx.spirv_specializes_paint(key) {
		shared.uniforms = {}
	}
	return mln_gfx.once_cache_get_or_create(
		&stages_cache,
		Stages_Key{shared.program, mln_gfx.spirv_variant(&shared)},
		proc(key: ^mln_gfx.Shader_Key) -> (stages: ^Stages, err: Maybe(string)) {
			pack := key.program.sources.spirv
			if pack == nil {
				return nil, "missing Vulkan shader pack"
			}
			return stages_unpack(key, pack)
		},
		&shared,
	)
}

// The modules of `key`, whose uniforms are none where it specializes its paint, from `pack`: a strong reference
// that the caller releases with `support.arc_release`. The error lives in temp
// memory.
@(private)
stages_unpack :: proc(key: ^mln_gfx.Shader_Key, pack: []u8) -> (stages: ^Stages, err: Maybe(string)) {
	compressed := mln_gfx.spirv_payload(key.program, pack) or_return
	decoded := pack_decompress(compressed) or_return
	defer delete(decoded)
	failed: Maybe(string)
	stages, failed = stages_decode(decoded, mln_gfx.spirv_variant(key))
	if text, has_error := failed.?; has_error {
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "%s for ", text)
		mln_gfx.shader_key_debug_format(&b, key)
		return nil, strings.to_string(b)
	}
	return stages, nil
}

// The content of a pack's Brotli stream, whose length the stream doesn't say.
// Returns memory from `allocator`; the error is static.
@(private = "file")
pack_decompress :: proc(compressed: []u8, allocator := context.allocator) -> (decoded: []u8, err: Maybe(string)) {
	LIMIT :: 64 * 1024 * 1024
	// Modules compress to about a tenth.
	for size := max(16 * len(compressed), 64 * 1024); size <= LIMIT; size *= 2 {
		output := make([]u8, size, allocator)
		result, written := brotli_decompressor.brotli_decompress_stream(compressed, output, allocator)
		if result == .Result_Success {
			return output[:written], nil
		}
		delete(output, allocator)
		if result != .Needs_More_Output {
			return nil, "corrupt Brotli stream in a Vulkan shader pack"
		}
	}
	return nil, "Vulkan shader pack exceeds 64 MiB"
}

// A 128-bit variant key and two word ranges relative to the end of the
// table. Several rows can share a stage. Returns a strong reference; the error is
// static.
@(private = "file")
stages_decode :: proc(
	content: []u8,
	id: [16]u8,
	allocator := context.allocator,
) -> (
	stages: ^Stages,
	err: Maybe(string),
) {
	Row :: struct {
		variant:                           [16]u8,
		vertex, vertex_len, fragment, len: u32le,
	}
	if len(content) % size_of(u32) != 0 {
		return nil, "incomplete SPIR-V word"
	}
	if len(content) == 0 {
		return nil, "empty SPIR-V pack"
	}
	words := slice.reinterpret([]u32le, content)
	size, rest := int(words[0]), words[1:]
	if size > len(rest) {
		return nil, "invalid SPIR-V table"
	}
	table, code := rest[:size], rest[size:]
	if len(table) % (size_of(Row) / size_of(u32)) != 0 {
		return nil, "incomplete SPIR-V table"
	}
	stage :: proc(code: []u32le, start, len_: u32le, model: u32) -> (words: []u32le, err: Maybe(string)) {
		if int(start) > len(code) || int(len_) > len(code) - int(start) {
			return nil, "invalid SPIR-V range"
		}
		words = code[int(start):][:int(len_)]
		check_stage(words, model) or_return
		return words, nil
	}
	copy_words :: proc(words: []u32le, allocator := context.allocator) -> []u32 {
		copied := make([]u32, len(words), allocator)
		for word, i in words {
			copied[i] = u32(word)
		}
		return copied
	}
	destroy :: proc(stages: ^Stages) {
		delete(stages.vertex, stages.allocator)
		delete(stages.fragment, stages.allocator)
	}
	for row in slice.reinterpret([]Row, table) {
		if row.variant != id {
			continue
		}
		vertex := stage(code, row.vertex, row.vertex_len, EXECUTION_MODEL_VERTEX) or_return
		fragment := stage(code, row.fragment, row.len, EXECUTION_MODEL_FRAGMENT) or_return
		return support.arc_create(
				Stages{vertex = copy_words(vertex, allocator), fragment = copy_words(fragment, allocator)},
				destroy,
				allocator,
			),
			nil
	}
	return nil, "missing SPIR-V variant"
}

@(private)
EXECUTION_MODEL_VERTEX :: 0
@(private)
EXECUTION_MODEL_FRAGMENT :: 4

// The generator runs spirv-val. Check the module framing and target at
// the boundary as well, including packs received through the plugin ABI. The
// error is static.
@(private)
check_stage :: proc(words: []u32le, model: u32) -> (err: Maybe(string)) {
	MAGIC :: 0x0723_0203
	VERSION_1_0 :: 0x0001_0000
	HEADER :: 5
	OP_EXTENSION :: 10
	OP_ENTRY_POINT :: 15
	OP_CAPABILITY :: 17
	CAPABILITY_SHADER :: 1
	CAPABILITY_IMAGE_QUERY :: 50
	MAIN :: 0x6e69_616d // "main", as a word.
	if len(words) < HEADER || words[0] != MAGIC || words[1] != VERSION_1_0 || words[4] != 0 {
		return "expected SPIR-V 1.0"
	}
	if words[3] == 0 {
		return "invalid SPIR-V id bound"
	}
	main := false
	for body := words[HEADER:]; len(body) > 0; {
		length := int(body[0] >> 16)
		if length == 0 || length > len(body) {
			return "invalid SPIR-V instruction length"
		}
		op := body[:length]
		body = body[length:]
		switch op[0] & 0xffff {
		case OP_EXTENSION:
			return "unexpected SPIR-V extension"
		case OP_CAPABILITY:
			if length != 2 || op[1] != CAPABILITY_SHADER && op[1] != CAPABILITY_IMAGE_QUERY {
				return "unsupported SPIR-V capability"
			}
		case OP_ENTRY_POINT:
			if main || length < 5 || u32(op[1]) != model || op[3] != MAIN || op[4] != 0 {
				return "unexpected SPIR-V entry point"
			}
			main = true
		}
	}
	return nil if main else "missing SPIR-V entry point"
}
