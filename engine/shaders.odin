package mln_engine

// The engine's programs: its own (shaders_programs.odin), the blocks they
// read (shaders_ubo.odin) and their text in MSL (shaders_msl.odin), and every
// program it draws with (`programs`): those and the terrain's
// (render_terrain_programs.odin). A layer type's programs are in its own
// package.
//
// Every built-in program reads the vertex layouts and the blocks that the
// renderer makes. Only the MSL is here: the package has no other backend's.
// Clip space is y-up: no stage flips Y.

import mln_gfx "mln:gfx"

// The programs the engine draws with: its own and the terrain's. Each package
// of layer types lists its own (in `mln_builtins`, `mln_builtins.programs`).
// None samples more than `mln_gfx.MAX_TEXTURES` textures, which
// `port__shaders__const_asserts` (source_video_texture_test.odin) checks.
//
// Not written after start.
programs := [9]^mln_gfx.Program {
	&programs_clipping_mask,
	&programs_globe_depth,
	&programs_sky,
	&programs_atmosphere,
	&programs_layer_composite,
	&programs_video_frame,
	&programs_terrain,
	&programs_terrain_depth,
	&programs_ground_shadow,
}

// The projection variants of a program: those that stand on terrain too, for
// one that `stands`, a program of a layer type that stands on terrain (a
// `Render_Layer_Ground_Depth` in `On_Terrain`). The slice is static: read it,
// never write it.
@(require_results)
projection_variants :: proc(stands: bool) -> []mln_gfx.Projection_Variant {
	@(static, rodata)
	all := [4]mln_gfx.Projection_Variant{.Mercator, .Globe, .Terrain, .Globe_Terrain}
	return all[:] if stands else all[:2]
}
