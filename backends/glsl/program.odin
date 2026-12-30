package mln_backends_glsl

import "core:strings"
import mln_gfx "mln:gfx"

// The source of `stage` of `program`, whose GLSL `source` is, with `defines`
// (`#define` lines): the version, the defines, the engine's declarations, the
// program's declarations, the stage's prelude and the stage itself.
//
// Fails for a buffer whose id has no binding of its kind in the descriptor sets
// (`mln_gfx.buffer_binding`), which the constructors of `Program_Buffer` give
// none. Returns memory from `allocator`; the error lives in temp memory.
compose :: proc(
	source: ^mln_gfx.Glsl_Source,
	program: ^mln_gfx.Program,
	stage: mln_gfx.Stage,
	defines: string,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	engine := declare_engine(program, stage, context.temp_allocator) or_return
	declarations := declare_program(program, stage, context.temp_allocator) or_return
	stage_text, prefix, helpers, extra, vertex: string
	switch stage {
	case .Vertex:
		stage_text = source.vertex
		prefix, helpers, extra = VERTEX_PRELUDE, mln_gfx.GLSL_VERTEX, UNPACK
		vertex = program.sources.vertex_prelude.glsl
	case .Fragment:
		stage_text = source.fragment
		prefix, helpers = FRAGMENT_PRELUDE, mln_gfx.GLSL_FRAGMENT
		extra = mln_gfx.GLSL_FOG if mln_gfx.program_fragment_reads_paint_params(program) else ""
	}
	return strings.concatenate(
			{"#version 450\n", defines, "\n", engine, declarations, prefix, helpers, extra, "\n", vertex, stage_text},
			allocator,
		),
		nil
}
