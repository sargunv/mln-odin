#+test
#+private file
package mln_builtins

// A set of defines is a sorted `[dynamic]string` in temp memory, whose strings
// alias the text they came from.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

// Defines that are internal to one shading language or graphics API rather than
// shared program variant defines across all backends. `TILE_CLIP` is
// for devices with `mln_gfx.Caps.shader_tile_clip`, those of browsers.
BACKEND_INTERNAL_DEFINES :: [4]string{"GL_ES", "MLN_GL", "TILE_CLIP", "MLN_PER_VERTEX"}

// Extracts every preprocessor symbol tested by `#ifdef`, `#ifndef`,
// `#if defined(...)`, or `#elif defined(...)` in `source`, ignoring line
// comments and backend-internal defines.
tested_defines :: proc(source: string) -> []string {
	defines := make([dynamic]string, context.temp_allocator)
	rest_of_source := source
	for raw_line in support.lines_next(&rest_of_source) {
		line, _, _ := support.split_once(raw_line, "//")
		line = support.trim_start(line)
		if !strings.has_prefix(line, "#") {
			continue
		}
		rest := support.trim_start(line[1:])
		arg, is_ifdef := support.strip_prefix(rest, "ifdef")
		if !is_ifdef {
			arg, is_ifdef = support.strip_prefix(rest, "ifndef")
		}
		if is_ifdef {
			if support.is_whitespace(first_char(arg)) {
				if ident, ok := take_ident(support.trim_start(arg)); ok {
					insert_define(&defines, ident)
				}
			}
			continue
		}
		expr, is_if := support.strip_prefix(rest, "if")
		if !is_if {
			expr, is_if = support.strip_prefix(rest, "elif")
		}
		if is_if {
			c_ := first_char(expr)
			if !(support.is_whitespace(c_) || c_ == '(' || c_ == '!') {
				continue
			}
			for {
				pos := strings.index(expr, "defined")
				if pos < 0 {
					break
				}
				before_ok := pos == 0 || !is_ident_char(expr[pos - 1])
				after := expr[pos + len("defined"):]
				after_char := first_char(after)
				after_ok := support.is_whitespace(after_char) || after_char == '('
				if before_ok && after_ok {
					ident_start := support.trim_start(after)
					if inner, parenthesized := support.strip_prefix(ident_start, "("); parenthesized {
						ident_start = support.trim_start(inner)
					}
					if ident, ok := take_ident(ident_start); ok {
						insert_define(&defines, ident)
					}
				}
				expr = after
			}
		}
	}
	return defines[:]
}

insert_define :: proc(defines: ^[dynamic]string, ident: string) {
	internal := BACKEND_INTERNAL_DEFINES
	if !slice.contains(internal[:], ident) {
		set_insert(defines, ident)
	}
}

is_ident_char :: proc(byte_: u8) -> bool {
	switch byte_ {
	case '0' ..= '9', 'a' ..= 'z', 'A' ..= 'Z', '_':
		return true
	case:
		return false
	}
}

take_ident :: proc(text: string) -> (ident: string, ok: bool) {
	end := 0
	for end < len(text) && is_ident_char(text[end]) {
		end += 1
	}
	return text[:end], end > 0
}

// A shading language, and the defines a program's text in it tests.
Target_Defines_Result :: struct {
	backend: string,
	defines: []string,
}

// The defines that `texts` test, in temp memory.
texts_defines :: proc(backend: string, texts: ..string) -> Target_Defines_Result {
	defines := make([dynamic]string, context.temp_allocator)
	for text in texts {
		for define in tested_defines(text) {
			set_insert(&defines, define)
		}
	}
	return {backend, defines[:]}
}

// The defines that the program's text tests, for each language it has.
target_defines :: proc(program: ^mln_gfx.Program) -> []Target_Defines_Result {
	targets := make([dynamic]Target_Defines_Result, context.temp_allocator)
	helpers := program.sources.vertex_prelude
	if wgsl := program.sources.wgsl; wgsl != nil {
		append(
			&targets,
			texts_defines(
				"wgsl",
				wgsl.prelude.? or_else "",
				wgsl.vertex.? or_else "",
				wgsl.fragment.? or_else "",
				helpers.wgsl,
			),
		)
	}
	if msl := program.sources.msl; msl != nil {
		append(&targets, texts_defines("msl", helpers.msl, msl.source))
	}
	if hlsl := program.sources.hlsl; hlsl != nil {
		sections := make([dynamic]string, context.temp_allocator)
		append(&sections, hlsl.shared)
		append(&sections, ..hlsl.vertex)
		append(&sections, ..hlsl.fragment)
		text := strings.concatenate(sections[:], context.temp_allocator)
		append(&targets, texts_defines("hlsl", text, helpers.hlsl))
	}
	if glsl := program.sources.glsl; glsl != nil {
		append(&targets, texts_defines("glsl", glsl.vertex, glsl.fragment, helpers.glsl))
	}
	if glsl_es := program.sources.glsl_es; glsl_es != nil {
		append(&targets, texts_defines("glsl_es", glsl_es.vertex, glsl_es.fragment, helpers.glsl))
	}
	return targets[:]
}

// Adds `item` to the sorted `set`, if it isn't in it.
set_insert :: proc(set: ^[dynamic]string, item: string) {
	index, found := slice.binary_search(set[:], item)
	if !found {
		inject_at(set, index, item)
	}
}

set_contains :: proc(set: []string, item: string) -> bool {
	_, found := slice.binary_search(set, item)
	return found
}

// The first character of `s`, or NUL when `s` is empty.
first_char :: proc(s: string) -> rune {
	if len(s) == 0 {
		return 0
	}
	c_, _ := utf8.decode_rune_in_string(s)
	return c_
}

@(test)
shaders__tests__preprocessor_define_extractor_parses_all_forms :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := `
            #ifdef PROJECTION_GLOBE // defined(IGNORED)
            #  ifndef HAS_UNIFORM_u_color
            #if defined(ELEVATION_COLOR) && !defined(HAS_UNIFORM_u_opacity)
            #elif defined TERRAIN
            #ifdef GL_ES
            #ifndef MLN_GL
            // #ifdef COMMENTED_OUT
            int not_defined = 1;
        `
	expected := []string {
		"ELEVATION_COLOR",
		"HAS_UNIFORM_u_color",
		"HAS_UNIFORM_u_opacity",
		"PROJECTION_GLOBE",
		"TERRAIN",
	}
	got := tested_defines(source)
	testing.expectf(t, slice.equal(got, expected), "%v != %v", got, expected)
}

@(test)
shaders__tests__gl_es_reads_packed_feature_rows_at_high_precision :: proc(t: ^testing.T) {
	testkit.begin(t)
	every := every_program()
	for program in every_program_next(&every) {
		source := program.sources.glsl_es
		if source == nil {
			continue
		}
		reads_rows := false
		for texture in program.textures {
			reads_rows ||= texture.name == "feature_rows"
		}
		if reads_rows {
			testing.expect(t, slice.contains(source.declarations.highp_samplers, "feature_rows"), program.name)
		}
	}
}

@(test)
shaders__tests__every_program_honors_the_same_defines_across_all_shader_targets :: proc(t: ^testing.T) {
	testkit.begin(t)
	every := every_program()
	for program in every_program_next(&every) {

		variant_defines := mln_gfx.program_variant_defines(program, context.temp_allocator)
		for define in variant_defines {
			testing.expectf(
				t,
				slice.contains(program.defines, define),
				"%s: %s is not one of its defines",
				program.name,
				define,
			)
		}

		when mln_gfx.FEATURE_HLSL {
			testing.expectf(t, program.sources.hlsl != nil, "%s is missing HLSL", program.name)
		}
		when mln_gfx.FEATURE_GLSL_ES {
			pulls_vertices := false
			for buffer in program.buffers {
				_, vertices := buffer.kind.(mln_gfx.Vertex_Word)
				pulls_vertices ||= vertices
			}
			testing.expectf(
				t,
				(program.sources.glsl_es != nil) != pulls_vertices,
				"%s: GLSL ES should be omitted iff the program pulls vertices from storage buffers",
				program.name,
			)
		}
		targets := target_defines(program)
		// The Metal backend draws with the instanced or pulled forms of these,
		// which have no MSL.
		if len(targets) == 0 {
			without_msl := [?]^mln_gfx.Program {
				&programs_fill_outline,
				&programs_fill_outline_buffer,
				&programs_fill_outline_pattern,
				&programs_fill_outline_pattern_buffer,
				&programs_fill_extrusion_wall,
				&programs_fill_extrusion_wall_buffer,
				&programs_fill_extrusion_pattern_wall,
				&programs_fill_extrusion_pattern_wall_buffer,
			}
			testing.expectf(t, slice.contains(without_msl[:], program), "%s has no shader target", program.name)
			continue
		}
		first_backend, first_defines := targets[0].backend, targets[0].defines

		declared_properties := make([dynamic]string, context.temp_allocator)
		for p in program.properties {
			set_insert(&declared_properties, fmt.tprintf("HAS_UNIFORM_u_%s", string(p)))
		}

		for target in targets {
			backend, defines := target.backend, target.defines
			testing.expectf(
				t,
				slice.equal(defines[:], first_defines[:]),
				"%s: defines tested in %s differ from %s: %v != %v",
				program.name,
				backend,
				first_backend,
				defines,
				first_defines,
			)

			uniform_defines := make([dynamic]string, context.temp_allocator)
			for d in defines {
				if strings.has_prefix(d, mln_gfx.UNIFORM_DEFINE_PREFIX) {
					set_insert(&uniform_defines, d)
				}
			}
			testing.expectf(
				t,
				slice.equal(uniform_defines[:], declared_properties[:]),
				"%s (%s): HAS_UNIFORM_u_* defines do not match declared properties: %v != %v",
				program.name,
				backend,
				uniform_defines,
				declared_properties,
			)

			engine_defines := mln_gfx.ENGINE_DEFINES
			for define in defines {
				if strings.has_prefix(define, mln_gfx.UNIFORM_DEFINE_PREFIX) ||
				   slice.contains(engine_defines[:], define) {
					continue
				}
				testing.expectf(
					t,
					slice.contains(program.defines, define),
					"%s (%s): shader tests undeclared define %s",
					program.name,
					backend,
					define,
				)
			}

			for variant_define in variant_defines {
				testing.expectf(
					t,
					set_contains(defines[:], variant_define),
					"%s (%s): missing declared variant define %s",
					program.name,
					backend,
					variant_define,
				)
			}

			testing.expectf(
				t,
				set_contains(defines[:], mln_gfx.TERRAIN_DEFINE) == stands(program),
				"%s (%s): TERRAIN define disagrees with STANDING",
				program.name,
				backend,
			)
		}
	}
}

@(test)
port__shaders__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, mln_gfx.program_assert_textures_fit(programs()))
	testing.expect(t, mln_gfx.program_assert_textures_fit(conformance_programs[:]))
}

when FEATURE_LAYER_RASTER {
	// The raster layer's slots are those of its program's textures, and its
	// defines the program's.
	@(test)
	port__layers__raster__layer__const_asserts :: proc(t: ^testing.T) {
		testkit.begin(t)
		image0_slot, image0_ok := mln_gfx.program_texture_slot(&programs_raster, "image0")
		testing.expect(t, image0_ok)
		testing.expect_value(t, RASTER_LAYER_IMAGE0_SLOT, image0_slot)
		image1_slot, image1_ok := mln_gfx.program_texture_slot(&programs_raster, "image1")
		testing.expect(t, image1_ok)
		testing.expect_value(t, RASTER_LAYER_IMAGE1_SLOT, image1_slot)
		fade, fade_ok := mln_gfx.program_define(&programs_raster, "RASTER_FADE")
		testing.expect(t, fade_ok)
		testing.expect_value(t, RASTER_FADE, fade)
		adjust, adjust_ok := mln_gfx.program_define(&programs_raster, "RASTER_COLOR_ADJUST")
		testing.expect(t, adjust_ok)
		testing.expect_value(t, RASTER_COLOR_ADJUST, adjust)
	}
}

// The fill-extrusion layer's defines are those of its programs.
@(test)
port__layers__fill_extrusion__programs__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_define :: proc(
		t: ^testing.T,
		program: ^mln_gfx.Program,
		name: string,
		expected: mln_gfx.Define,
		loc := #caller_location,
	) {
		define, ok := mln_gfx.program_define(program, name)
		testing.expectf(t, ok, "%s has no %s", program.name, name, loc = loc)
		testing.expect_value(t, expected, define, loc)
	}
	expect_define(t, &programs_fill_extrusion, ELEVATION_COLOR_DEFINE, ELEVATION_COLOR)
	expect_define(t, &programs_fill_extrusion, PITCHED_ROOFS_DEFINE, PITCHED_ROOFS)
	expect_define(t, &programs_fill_extrusion, WALL_OCCLUSION_DEFINE, WALL_OCCLUSION)
	expect_define(t, &programs_fill_extrusion, mln_engine.SHADOWS_DEFINE, SHADOWS)
	expect_define(t, &programs_fill_extrusion_ground_occlusion, OCCLUSION_RESOLVE_DEFINE, OCCLUSION_RESOLVE)
}

// `TEXTURE_POS` and `IMAGE` in static tables, as the layer types' programs list
// them.
@(rodata)
shared_attributes := [?]mln_gfx.Attribute{TEXTURE_POS}
@(rodata)
shared_textures := [?]mln_gfx.Program_Texture{IMAGE}

@(test)
port__shaders__the_shared_attribute_and_texture_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, shared_attributes[0], {name = "texture_pos", format = .Short2})
	testing.expect_value(t, shared_textures[0], {name = "image", stages = .Fragment})
}

// Whatever the build's defines are, a feature turns on those it needs.
@(test)
port__config__a_feature_turns_on_those_it_lists :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !FEATURE_GPU_CONFORMANCE || FEATURE_LAYERS, "gpu-conformance turns on layers")
	layers := [?]bool {
		FEATURE_LAYER_BACKGROUND,
		FEATURE_LAYER_CIRCLE,
		FEATURE_LAYER_COLOR_RELIEF,
		FEATURE_LAYER_FILL,
		FEATURE_LAYER_FILL_EXTRUSION,
		FEATURE_LAYER_HEATMAP,
		FEATURE_LAYER_HILLSHADE,
		FEATURE_LAYER_LINE,
		FEATURE_LAYER_RASTER,
		FEATURE_LAYER_SYMBOL,
	}
	for layer, i in layers {
		testing.expectf(t, !FEATURE_LAYERS || layer, "layers turns on layer type %d", i)
	}
	testing.expect(t, !FEATURE_BENCH || FEATURE_LAYER_SYMBOL, "bench turns on layer-symbol")
	testing.expect(t, !FEATURE_BENCH || mln_engine.FEATURE_BENCH, "bench turns on the engine's bench")
}

// A program of a list, by its name, and whether the build has it.
Listed :: struct {
	enabled: bool,
	name:    string,
}

// The programs that maps draw with, those that stand on terrain, and the test
// programs are these, in this order, each list after the engine's.
@(test)
port__shaders__the_lists_have_rusts_programs_in_its_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_list :: proc(t: ^testing.T, programs: []^mln_gfx.Program, listed: []Listed, loc := #caller_location) {
		names := make([dynamic]string, context.temp_allocator)
		for program in listed {
			if program.enabled {
				append(&names, program.name)
			}
		}
		if !testing.expect_value(t, len(programs), len(names), loc) {
			return
		}
		for program, i in programs {
			testing.expect_value(t, program.name, names[i], loc)
		}
	}
	listed := []Listed {
		{FEATURE_LAYER_BACKGROUND, "BackgroundShader"},
		{FEATURE_LAYER_BACKGROUND, "BackgroundPatternShader"},
		{FEATURE_LAYER_CIRCLE, "CircleShader"},
		{FEATURE_LAYER_CIRCLE, "CircleBufferShader"},
		{FEATURE_LAYER_FILL, "FillShader"},
		{FEATURE_LAYER_FILL, "FillBufferShader"},
		{FEATURE_LAYER_FILL, "FillOutlineShader"},
		{FEATURE_LAYER_FILL, "FillOutlineBufferShader"},
		{FEATURE_LAYER_FILL, "FillPatternShader"},
		{FEATURE_LAYER_FILL, "FillPatternBufferShader"},
		{FEATURE_LAYER_FILL, "FillOutlinePatternShader"},
		{FEATURE_LAYER_FILL, "FillOutlinePatternBufferShader"},
		{FEATURE_LAYER_FILL, "FillOutlineInstancedShader"},
		{FEATURE_LAYER_FILL, "FillOutlineInstancedBufferShader"},
		{FEATURE_LAYER_FILL, "FillOutlinePulledShader"},
		{FEATURE_LAYER_FILL, "FillOutlinePatternInstancedShader"},
		{FEATURE_LAYER_FILL, "FillOutlinePatternInstancedBufferShader"},
		{FEATURE_LAYER_LINE, "LineShader"},
		{FEATURE_LAYER_LINE, "LineBufferShader"},
		{FEATURE_LAYER_LINE, "LineViewportShader"},
		{FEATURE_LAYER_LINE, "LineViewportBufferShader"},
		{FEATURE_LAYER_LINE, "LinePatternShader"},
		{FEATURE_LAYER_LINE, "LinePatternBufferShader"},
		{FEATURE_LAYER_LINE, "LinePatternViewportShader"},
		{FEATURE_LAYER_LINE, "LinePatternViewportBufferShader"},
		{FEATURE_LAYER_LINE, "LineSDFShader"},
		{FEATURE_LAYER_LINE, "LineSDFBufferShader"},
		{FEATURE_LAYER_LINE, "LineSDFViewportShader"},
		{FEATURE_LAYER_LINE, "LineSDFViewportBufferShader"},
		{FEATURE_LAYER_RASTER, "RasterShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionBufferShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionInstancedShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionInstancedBufferShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionWallShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionWallBufferShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPulledShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionUnifiedShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternBufferShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternInstancedShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternInstancedBufferShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternWallShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternWallBufferShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionGroundOcclusionShader"},
		{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionGroundOcclusionBufferShader"},
		{FEATURE_LAYER_HEATMAP, "HeatmapShader"},
		{FEATURE_LAYER_HEATMAP, "HeatmapBufferShader"},
		{FEATURE_LAYER_HEATMAP, "HeatmapGridShader"},
		{FEATURE_LAYER_HEATMAP, "HeatmapGridBufferShader"},
		{FEATURE_LAYER_HEATMAP, "HeatmapShapeShader"},
		{FEATURE_LAYER_HEATMAP, "HeatmapShapeBufferShader"},
		{FEATURE_LAYER_HEATMAP, "HeatmapTextureShader"},
		{FEATURE_LAYER_HILLSHADE, "HillshadeShader"},
		{FEATURE_LAYER_HILLSHADE, "HillshadePrepareShader"},
		{FEATURE_LAYER_HILLSHADE, "TerrainHillshadeShader"},
		{FEATURE_LAYER_COLOR_RELIEF, "ColorReliefShader"},
		{FEATURE_LAYER_SYMBOL, "SymbolIconShader"},
		{FEATURE_LAYER_SYMBOL, "SymbolIconBufferShader"},
		{FEATURE_LAYER_SYMBOL, "SymbolSDFShader"},
		{FEATURE_LAYER_SYMBOL, "SymbolSDFBufferShader"},
		{FEATURE_LAYER_SYMBOL, "SymbolTextAndIconShader"},
		{FEATURE_LAYER_SYMBOL, "SymbolTextAndIconBufferShader"},
	}
	expect_list(t, programs(), listed)
	expect_list(
		t,
		standing_programs(),
		{
			{FEATURE_LAYER_CIRCLE, "CircleShader"},
			{FEATURE_LAYER_CIRCLE, "CircleBufferShader"},
			{FEATURE_LAYER_HEATMAP, "HeatmapShader"},
			{FEATURE_LAYER_HEATMAP, "HeatmapBufferShader"},
			{FEATURE_LAYER_HEATMAP, "HeatmapGridShader"},
			{FEATURE_LAYER_HEATMAP, "HeatmapGridBufferShader"},
			{FEATURE_LAYER_HEATMAP, "HeatmapShapeShader"},
			{FEATURE_LAYER_HEATMAP, "HeatmapShapeBufferShader"},
			{FEATURE_LAYER_HEATMAP, "HeatmapTextureShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionBufferShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionInstancedShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionInstancedBufferShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionWallShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionWallBufferShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPulledShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionUnifiedShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternBufferShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternInstancedShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternInstancedBufferShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternWallShader"},
			{FEATURE_LAYER_FILL_EXTRUSION, "FillExtrusionPatternWallBufferShader"},
			{FEATURE_LAYER_SYMBOL, "SymbolIconShader"},
			{FEATURE_LAYER_SYMBOL, "SymbolIconBufferShader"},
			{FEATURE_LAYER_SYMBOL, "SymbolSDFShader"},
			{FEATURE_LAYER_SYMBOL, "SymbolSDFBufferShader"},
			{FEATURE_LAYER_SYMBOL, "SymbolTextAndIconShader"},
			{FEATURE_LAYER_SYMBOL, "SymbolTextAndIconBufferShader"},
		},
	)

	map_ := make([dynamic]^mln_gfx.Program, context.temp_allocator)
	append(&map_, ..mln_engine.programs[:])
	testing.expect(t, len(map_) > 0, "the engine has programs")
	append(&map_, ..programs())
	iter := map_programs()
	for program, i in map_ {
		next, ok := map_programs_next(&iter)
		testing.expectf(t, ok && next == program, "a map's program %d is %s", i, program.name)
	}
	_, more := map_programs_next(&iter)
	testing.expect(t, !more, "a map has no more programs")

	append(&map_, ..conformance_programs[:])
	testing.expect_value(t, len(conformance_programs), 2 when FEATURE_GPU_CONFORMANCE else 0)
	every := every_program()
	for program, i in map_ {
		next, ok := every_program_next(&every)
		testing.expectf(t, ok && next == program, "program %d is %s", i, program.name)
	}
	_, more = every_program_next(&every)
	testing.expect(t, !more, "there are no more programs")

	for program in map_ {
		variants := projection_variants(program)
		expected := mln_engine.projection_variants(slice.contains(standing_programs(), program))
		testing.expectf(t, raw_data(variants) == raw_data(expected), "%s has other variants", program.name)
	}
}
