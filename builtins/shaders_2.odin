package mln_builtins

// The lists of programs: those the enabled built-in layer types draw with
// (`programs`), those of them that stand on terrain (`standing_programs`), and
// every program a map of the built-ins draws with (`map_programs`).
//
// A list whose entries are each behind a feature is built, with the enabled
// entries, on the first call that asks for it.

import "core:slice"
import "core:sync"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// The storage of a list whose entries are each behind a feature: the first
// `count` items, once `once` is done. `N` counts the entries of every feature.
@(private = "file")
Program_List :: struct($N: int) {
	once:  sync.Once,
	items: [N]^mln_gfx.Program, // Borrowed: static.
	count: int,
}

// Appends an entry to a list that is being built.
@(private = "file")
program_list_push :: proc "contextless" (list: ^Program_List($N), program: ^mln_gfx.Program) {
	list.items[list.count] = program
	list.count += 1
}

@(private = "file")
program_list: Program_List(63)

// The programs the enabled built-in layer types draw with.
//
// None samples more than `mln_gfx.MAX_TEXTURES` textures, which the test
// `port__shaders__const_asserts` checks.
programs :: proc "contextless" () -> []^mln_gfx.Program {
	sync.once_do(&program_list.once, proc "contextless" () {
		when FEATURE_LAYER_BACKGROUND {
			program_list_push(&program_list, &programs_background)
			program_list_push(&program_list, &programs_background_pattern)
		}
		when FEATURE_LAYER_CIRCLE {
			program_list_push(&program_list, &programs_circle)
			program_list_push(&program_list, &programs_circle_buffer)
		}
		when FEATURE_LAYER_FILL {
			program_list_push(&program_list, &programs_fill)
			program_list_push(&program_list, &programs_fill_buffer)
			program_list_push(&program_list, &programs_fill_outline)
			program_list_push(&program_list, &programs_fill_outline_buffer)
			program_list_push(&program_list, &programs_fill_pattern)
			program_list_push(&program_list, &programs_fill_pattern_buffer)
			program_list_push(&program_list, &programs_fill_outline_pattern)
			program_list_push(&program_list, &programs_fill_outline_pattern_buffer)
			program_list_push(&program_list, &programs_fill_outline_instanced)
			program_list_push(&program_list, &programs_fill_outline_instanced_buffer)
			program_list_push(&program_list, &programs_fill_outline_pulled)
			program_list_push(&program_list, &programs_fill_outline_pattern_instanced)
			program_list_push(&program_list, &programs_fill_outline_pattern_instanced_buffer)
		}
		when FEATURE_LAYER_LINE {
			program_list_push(&program_list, &programs_line)
			program_list_push(&program_list, &programs_line_buffer)
			program_list_push(&program_list, &programs_line_viewport)
			program_list_push(&program_list, &programs_line_viewport_buffer)
			program_list_push(&program_list, &programs_line_pattern)
			program_list_push(&program_list, &programs_line_pattern_buffer)
			program_list_push(&program_list, &programs_line_pattern_viewport)
			program_list_push(&program_list, &programs_line_pattern_viewport_buffer)
			program_list_push(&program_list, &programs_line_sdf)
			program_list_push(&program_list, &programs_line_sdf_buffer)
			program_list_push(&program_list, &programs_line_sdf_viewport)
			program_list_push(&program_list, &programs_line_sdf_viewport_buffer)
		}
		when FEATURE_LAYER_RASTER {
			program_list_push(&program_list, &programs_raster)
		}
		when FEATURE_LAYER_FILL_EXTRUSION {
			program_list_push(&program_list, &programs_fill_extrusion)
			program_list_push(&program_list, &programs_fill_extrusion_buffer)
			program_list_push(&program_list, &programs_fill_extrusion_instanced)
			program_list_push(&program_list, &programs_fill_extrusion_instanced_buffer)
			program_list_push(&program_list, &programs_fill_extrusion_wall)
			program_list_push(&program_list, &programs_fill_extrusion_wall_buffer)
			program_list_push(&program_list, &programs_fill_extrusion_pulled)
			program_list_push(&program_list, &programs_fill_extrusion_unified)
			program_list_push(&program_list, &programs_fill_extrusion_pattern)
			program_list_push(&program_list, &programs_fill_extrusion_pattern_buffer)
			program_list_push(&program_list, &programs_fill_extrusion_pattern_instanced)
			program_list_push(&program_list, &programs_fill_extrusion_pattern_instanced_buffer)
			program_list_push(&program_list, &programs_fill_extrusion_pattern_wall)
			program_list_push(&program_list, &programs_fill_extrusion_pattern_wall_buffer)
			program_list_push(&program_list, &programs_fill_extrusion_ground_occlusion)
			program_list_push(&program_list, &programs_fill_extrusion_ground_occlusion_buffer)
		}
		when FEATURE_LAYER_HEATMAP {
			program_list_push(&program_list, &programs_heatmap)
			program_list_push(&program_list, &programs_heatmap_buffer)
			program_list_push(&program_list, &programs_heatmap_grid)
			program_list_push(&program_list, &programs_heatmap_grid_buffer)
			program_list_push(&program_list, &programs_heatmap_shape)
			program_list_push(&program_list, &programs_heatmap_shape_buffer)
			program_list_push(&program_list, &programs_heatmap_texture)
		}
		when FEATURE_LAYER_HILLSHADE {
			program_list_push(&program_list, &programs_hillshade)
			program_list_push(&program_list, &programs_hillshade_prepare)
			program_list_push(&program_list, &programs_terrain_hillshade)
		}
		when FEATURE_LAYER_COLOR_RELIEF {
			program_list_push(&program_list, &programs_color_relief)
		}
		when FEATURE_LAYER_SYMBOL {
			program_list_push(&program_list, &programs_symbol_icon)
			program_list_push(&program_list, &programs_symbol_icon_buffer)
			program_list_push(&program_list, &programs_symbol_sdf)
			program_list_push(&program_list, &programs_symbol_sdf_buffer)
			program_list_push(&program_list, &programs_symbol_text_and_icon)
			program_list_push(&program_list, &programs_symbol_text_and_icon_buffer)
		}
	})
	return program_list.items[:program_list.count]
}

// The programs that only the conformance cases draw with: none without
// `FEATURE_GPU_CONFORMANCE`. Not written after start.
when FEATURE_GPU_CONFORMANCE {
	// Not written after start.
	@(private)
	conformance_programs := [?]^mln_gfx.Program{&programs_vertex_texel, &programs_terrain_probe}
} else {
	@(private, rodata)
	conformance_programs := [?]^mln_gfx.Program{}
}

@(private = "file")
standing_program_list: Program_List(29)

// Those of `programs` with variants that stand on terrain: the programs of the
// enabled built-in layer types that stand on it.
standing_programs :: proc "contextless" () -> []^mln_gfx.Program {
	sync.once_do(&standing_program_list.once, proc "contextless" () {
		when FEATURE_LAYER_CIRCLE {
			program_list_push(&standing_program_list, &programs_circle)
			program_list_push(&standing_program_list, &programs_circle_buffer)
		}
		when FEATURE_LAYER_HEATMAP {
			program_list_push(&standing_program_list, &programs_heatmap)
			program_list_push(&standing_program_list, &programs_heatmap_buffer)
			program_list_push(&standing_program_list, &programs_heatmap_grid)
			program_list_push(&standing_program_list, &programs_heatmap_grid_buffer)
			program_list_push(&standing_program_list, &programs_heatmap_shape)
			program_list_push(&standing_program_list, &programs_heatmap_shape_buffer)
			program_list_push(&standing_program_list, &programs_heatmap_texture)
		}
		when FEATURE_LAYER_FILL_EXTRUSION {
			program_list_push(&standing_program_list, &programs_fill_extrusion)
			program_list_push(&standing_program_list, &programs_fill_extrusion_buffer)
			program_list_push(&standing_program_list, &programs_fill_extrusion_instanced)
			program_list_push(&standing_program_list, &programs_fill_extrusion_instanced_buffer)
			program_list_push(&standing_program_list, &programs_fill_extrusion_wall)
			program_list_push(&standing_program_list, &programs_fill_extrusion_wall_buffer)
			program_list_push(&standing_program_list, &programs_fill_extrusion_pulled)
			program_list_push(&standing_program_list, &programs_fill_extrusion_unified)
			program_list_push(&standing_program_list, &programs_fill_extrusion_pattern)
			program_list_push(&standing_program_list, &programs_fill_extrusion_pattern_buffer)
			program_list_push(&standing_program_list, &programs_fill_extrusion_pattern_instanced)
			program_list_push(&standing_program_list, &programs_fill_extrusion_pattern_instanced_buffer)
			program_list_push(&standing_program_list, &programs_fill_extrusion_pattern_wall)
			program_list_push(&standing_program_list, &programs_fill_extrusion_pattern_wall_buffer)
		}
		when FEATURE_LAYER_SYMBOL {
			program_list_push(&standing_program_list, &programs_symbol_icon)
			program_list_push(&standing_program_list, &programs_symbol_icon_buffer)
			program_list_push(&standing_program_list, &programs_symbol_sdf)
			program_list_push(&standing_program_list, &programs_symbol_sdf_buffer)
			program_list_push(&standing_program_list, &programs_symbol_text_and_icon)
			program_list_push(&standing_program_list, &programs_symbol_text_and_icon_buffer)
		}
	})
	return standing_program_list.items[:standing_program_list.count]
}

// The iterator that `map_programs` returns: iterate with
// `map_programs_next`.
Map_Programs_Iter :: struct {
	// The engine's programs not yielded yet. Borrowed: static.
	engine:   []^mln_gfx.Program,
	// The built-in layer types' not yielded yet, which follow the engine's.
	// Borrowed: static.
	builtins: []^mln_gfx.Program,
}

// Every program a map of the built-ins draws with: the engine's
// (`mln_engine.programs`), then the built-in layer types'.
@(require_results)
map_programs :: proc() -> Map_Programs_Iter {
	return {engine = mln_engine.programs[:], builtins = programs()}
}

// The next program. `program` is Borrowed: static.
map_programs_next :: proc(it: ^Map_Programs_Iter) -> (program: ^mln_gfx.Program, ok: bool) {
	if len(it.engine) > 0 {
		program, it.engine = it.engine[0], it.engine[1:]
		return program, true
	}
	if len(it.builtins) > 0 {
		program, it.builtins = it.builtins[0], it.builtins[1:]
		return program, true
	}
	return nil, false
}

// The iterator that `every_program` returns: iterate with
// `every_program_next`.
Every_Program_Iter :: struct {
	map_programs: Map_Programs_Iter,
	// The test programs not yielded yet, which follow the map's. Borrowed:
	// static.
	conformance:  []^mln_gfx.Program,
}

// All the map programs and, with `gpu-conformance`, the test programs.
@(require_results)
every_program :: proc() -> Every_Program_Iter {
	return {map_programs = map_programs(), conformance = conformance_programs[:]}
}

// The next program. `program` is Borrowed: static.
every_program_next :: proc(it: ^Every_Program_Iter) -> (program: ^mln_gfx.Program, ok: bool) {
	if program, ok = map_programs_next(&it.map_programs); ok {
		return program, true
	}
	if len(it.conformance) > 0 {
		program, it.conformance = it.conformance[0], it.conformance[1:]
		return program, true
	}
	return nil, false
}

// Whether `program`, one of `every_program`, has variants that stand on
// terrain: the engine's programs have none.
@(require_results)
stands :: proc(program: ^mln_gfx.Program) -> bool {
	return slice.contains(standing_programs(), program)
}

// The projection variants of `program`, one of `every_program`. The slice is
// static: read it, never write it.
@(require_results)
projection_variants :: proc(program: ^mln_gfx.Program) -> []mln_gfx.Projection_Variant {
	return mln_engine.projection_variants(stands(program))
}
