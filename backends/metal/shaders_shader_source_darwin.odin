package mln_backends_metal

// A program's MSL reads the program's attribute at location `l` as
// `[[attribute(l)]]`, and its texture at slot `s` and the texture's sampler
// as `[[texture(s)]]` and `[[sampler(s)]]`, and its buffers at their ids
// (shaders_declarations_darwin.odin). Its vertex buffers bind after those
// (`first_vertex_buffer`), one at each index.

import "core:fmt"
import "core:strings"
import mln_gfx "mln:gfx"

// The MSL that `program`'s library compiles from, whose MSL `source` is:
// `HEADER`, the structs of the blocks `program` reads, `PRELUDE`, its
// vertex stage's input, the program's vertex helpers, and the source with the parameters of what each
// stage reads in place of the stage's placeholder. Fails where the source
// doesn't name the placeholder of each of its main functions once, or where
// the program declares what MSL can't read.
//
// Returns memory from `allocator`; the error's text lives in temp memory.
@(private)
compose :: proc(
	source: ^mln_gfx.Msl_Source,
	program: ^mln_gfx.Program,
	allocator := context.allocator,
) -> (
	text: string,
	err: mln_gfx.Gpu_Error,
) {
	text_ := strings.clone(source.source, context.temp_allocator)
	Stage_Placeholder :: struct {
		function:    string,
		placeholder: string,
		stage:       mln_gfx.Stage,
	}
	stages := [2]Stage_Placeholder {
		{source.vertex_main_function, VERTEX_BINDINGS, .Vertex},
		{source.fragment_main_function, FRAGMENT_BINDINGS, .Fragment},
	}
	for entry in stages {
		if len(entry.function) == 0 {
			continue
		}
		if strings.count(text_, entry.placeholder) != 1 {
			return "", mln_gfx.Gpu_Error_Invalid(
				fmt.tprintf("%s's MSL names %s other than once", program.name, entry.placeholder),
			)
		}
		parameters_ := parameters(program, entry.stage, context.temp_allocator)
		if len(parameters_) != 0 {
			parameters_ = strings.concatenate({"\n", parameters_}, context.temp_allocator)
		}
		text_, _ = strings.replace(text_, entry.placeholder, parameters_, 1, context.temp_allocator)
	}
	fog := mln_gfx.program_fragment_reads_paint_params(program) ? FOG : ""
	declared := blocks(program, context.temp_allocator) or_return
	input := vertex_input(program, context.temp_allocator)
	helpers := program.sources.vertex_prelude.msl
	return strings.concatenate({HEADER, declared, PRELUDE, fog, input, helpers, text_}, allocator), nil
}

// The buffer index of `program`'s first vertex buffer, past the indexes of
// the buffers its MSL reads: the draw's index, the paint parameters, its
// projection and its own buffers. Not `ok` for a program without attributes.
@(private)
first_vertex_buffer :: proc(program: ^mln_gfx.Program) -> (index: int, ok: bool) {
	if len(program.attributes) == 0 && len(program.instance_attributes) == 0 {
		return {}, false
	}
	last := mln_gfx.Buffer_Binding(mln_gfx.GLOBAL_INDEX_ID)
	for buffer in program.buffers {
		if mln_gfx.buffer_binding_cmp(buffer.id, last) != .Less {
			last = buffer.id
		}
	}
	if projection := mln_gfx.program_projection_buffer(program); projection != nil {
		if mln_gfx.buffer_binding_cmp(projection.id, last) != .Less {
			last = projection.id
		}
	}
	return mln_gfx.buffer_binding_index(last) + 1, true
}
