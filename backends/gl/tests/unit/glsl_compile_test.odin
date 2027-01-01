#+test
#+private file
package mln_backends_gl_tests_unit

// Composes every built-in program's GLSL ES with the keys of the renderer's
// variants: in each projection variant, with every property the program
// declares read per vertex and with every one read from its uniform. Compiles
// and links each on an OpenGL ES 3.0 context and on a desktop OpenGL one, and
// checks each program against its tables: every uniform block is as large as the
// UBO the renderer writes for it, and every attribute and sampler the program has
// is in them.

import "core:fmt"
import "core:log"
import "core:slice"
import "core:strings"
import "core:testing"
import gl "vendor:OpenGL"

import mln_gl "mln:backends/gl"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support/testkit"

is_ident :: proc(character: u8) -> bool {
	switch character {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
		return true
	}
	return false
}

// The identifiers after each `prefix` in `text`. In temp memory, of slices of
// `text`.
identifiers_after :: proc(text, prefix: string) -> []string {
	names := make([dynamic]string, context.temp_allocator)
	rest := text
	for start := strings.index(rest, prefix); start >= 0; start = strings.index(rest, prefix) {
		rest = rest[start + len(prefix):]
		end := 0
		for end < len(rest) && is_ident(rest[end]) {
			end += 1
		}
		append(&names, rest[:end])
	}
	return names[:]
}

// `names`, sorted and each once.
set_of :: proc(names: []string) -> []string {
	slice.sort(names)
	return slice.unique(names)
}

// A variant's defines read a property from its uniform only where the
// program declares it.
@(test)
tests__glsl_compile_test__every_program_declares_the_properties_its_glsl_reads_from_uniforms :: proc(t: ^testing.T) {
	testkit.begin(t)
	for program in glsl_es_programs() {
		source := program.sources.glsl_es
		text := strings.concatenate({source.vertex, source.fragment}, context.temp_allocator)
		tested := set_of(identifiers_after(text, "HAS_UNIFORM_u_"))
		declared := make([dynamic]string, context.temp_allocator)
		for property in program.properties {
			append(&declared, string(property))
		}
		properties := set_of(declared[:])
		testing.expectf(t, slice.equal(tested, properties), "%s: %v, not %v", program.name, tested, properties)
	}
}

// A variant of a program that the tests compile.
Variant :: struct {
	// The program and variant, for messages.
	what:     string,
	key:      mln_gfx.Shader_Key,
	// Whether it reads every property from its uniform, rather than every
	// one per vertex.
	uniforms: bool,
	// Whether it is a variant of a program that stands on terrain that
	// doesn't.
	flat:     bool,
}

// The variants of `program` that the tests compile: in each of `projections`,
// with every property read per vertex and with every one read from its uniform,
// each of them also with its tiles clipped in the shader where its GLSL can, and
// with every property per vertex and each of its variant defines. In temp memory.
variants :: proc(
	t: ^testing.T,
	program: ^mln_gfx.Program,
	projections: []mln_gfx.Projection_Variant,
	loc := #caller_location,
) -> []Variant {
	context.allocator = context.temp_allocator
	made := make([dynamic]Variant)
	source := program.sources.glsl_es
	tile_clips := strings.contains(source.vertex, "TILE_CLIP") || strings.contains(source.fragment, "TILE_CLIP")
	for projection in projections {
		name := mln_gfx.projection_variant_debug_names[projection]
		flat := !mln_gfx.projection_variant_stands(projection) && mln_builtins.stands(program)
		per_vertex := mln_gfx.program_variant_key(program, nil, projection)
		append(&made, Variant{fmt.aprintf("%s (%s, attributes)", program.name, name), per_vertex, false, flat})
		if len(program.properties) > 0 {
			key := mln_gfx.program_variant_key(program, program.properties, projection)
			append(&made, Variant{fmt.aprintf("%s (%s, uniforms)", program.name, name), key, true, flat})
		}
		if tile_clips && !mln_gfx.projection_variant_is_globe(projection) {
			#reverse for variant in made {
				if variant.key.projection != projection do break
				key, invalid := mln_gfx.shader_key_with_named_define(variant.key, "TILE_CLIP", "")
				if !testing.expectf(t, invalid == nil, "%s: TILE_CLIP", program.name, loc = loc) do continue
				append(&made, Variant{fmt.aprintf("%s, TILE_CLIP", variant.what), key, variant.uniforms, flat})
			}
		}
		for define in mln_gfx.program_variant_defines(program) {
			key, invalid := mln_gfx.shader_key_with_named_define(per_vertex, define, "")
			if !testing.expectf(t, invalid == nil, "%s: %s", program.name, define, loc = loc) do continue
			append(&made, Variant{fmt.aprintf("%s (%s, %s)", program.name, name, define), key, false, flat})
		}
	}
	return made[:]
}

// The variants of a built-in program that the tests compile, in temp memory.
builtin_variants :: proc(t: ^testing.T, program: ^mln_gfx.Program, loc := #caller_location) -> []Variant {
	return variants(t, program, mln_builtins.projection_variants(program), loc)
}

// The `GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT` that the tests without a context
// lay out elements for: the largest that contexts have.
ALIGNMENT :: 256

// The vertex and fragment stages of `key`'s program, as GL ES. In temp memory;
// ends the test if one can't be written.
stages :: proc(
	t: ^testing.T,
	key: ^mln_gfx.Shader_Key,
	plain_uniforms: bool,
	loc := #caller_location,
) -> (
	texts: [mln_gfx.Stage]string,
) {
	for &text, stage in texts {
		text = stage_text(t, key, stage, "#version 300 es\n", "", plain_uniforms, loc)
	}
	return
}

// The text of a stage of `key`'s program, after `version` and `defines`. In temp
// memory; ends the test if it can't be written.
stage_text :: proc(
	t: ^testing.T,
	key: ^mln_gfx.Shader_Key,
	stage: mln_gfx.Stage,
	version, defines: string,
	plain_uniforms: bool,
	loc := #caller_location,
) -> string {
	text, err := mln_gl.testing_compose(
		key.program.sources.glsl_es,
		key,
		stage,
		stage_header(key, version, defines),
		plain_uniforms,
		context.temp_allocator,
	)
	if message, failed := err.?; failed {
		testing.fail_now(t, fmt.tprintf("%s: %s", key.program.name, message), loc)
	}
	return text
}

// The names of the uniform blocks `glsl` declares, in declaration order. In temp
// memory, of slices of `glsl`.
declared_blocks :: proc(glsl: string) -> []string {
	names := make([dynamic]string, context.temp_allocator)
	rest := glsl
	for line in strings.split_lines_iterator(&rest) {
		_, uniform, declared := strings.partition(line, "uniform ")
		if uniform != "" && strings.has_suffix(declared, " {") {
			append(&names, declared[:len(declared) - len(" {")])
		}
	}
	return names[:]
}

// GL ES leaves a draw undefined whose program has a uniform block without a
// buffer, and whether a block the shader doesn't read counts differs between
// compilers. So every block a shader declares needs an id to bind at.
@(test)
tests__glsl_compile_test__every_declared_uniform_block_has_a_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	for program in glsl_es_programs() {
		for &variant in builtin_variants(t, program) {
			for text in stages(t, &variant.key, false) {
				for block in declared_blocks(text) {
					_, found := mln_gl.testing_uniform_block(program, block, ALIGNMENT)
					testing.expectf(t, found, "%s: uniform block %s has no buffer", variant.what, block)
				}
			}
		}
	}
}

// SwiftShader, which Chrome's WebGL falls back to without a GPU, misreads a
// fragment shader whose blocks shared with the vertex shader don't come
// first, in the vertex shader's order (maplibre/maplibre-native#4625).
@(test)
tests__glsl_compile_test__fragment_shaders_declare_shared_uniform_blocks_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	for program in glsl_es_programs() {
		for &variant in builtin_variants(t, program) {
			texts := stages(t, &variant.key, false)
			fragment := declared_blocks(texts[.Fragment])
			shared := make([dynamic]string, context.temp_allocator)
			for block in declared_blocks(texts[.Vertex]) {
				if slice.contains(fragment, block) {
					append(&shared, block)
				}
			}
			leading := fragment[:min(len(shared), len(fragment))]
			testing.expectf(
				t,
				slice.equal(leading, shared[:]),
				"%s: fragment shader's leading uniform blocks %v, not %v",
				variant.what,
				leading,
				shared,
			)
		}
	}
}

// A variant that samples a texture as a GL ES external texture declares
// its sampler as one, after the extension, which comes before anything but
// the preprocessor's lines; the program's other variants and textures, and
// the stages that don't sample it, have neither.
@(test)
tests__glsl_compile_test__an_external_texture_is_declared_external_in_its_variant_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	program: ^mln_gfx.Program
	for candidate in glsl_es_programs() {
		if candidate.name == "VideoFrameShader" {
			program = candidate
		}
	}
	if !testing.expect(t, program != nil, "no VideoFrameShader") do return
	key := mln_gfx.Shader_Key {
		program = program,
	}
	external_key, invalid := mln_gfx.shader_key_with_named_define(key, "EXTERNAL_u_plane0", "", context.temp_allocator)
	if !testing.expect(t, invalid == nil) do return
	plain := stages(t, &key, false)
	external := stages(t, &external_key, false)
	for text in ([?]string{plain[.Vertex], plain[.Fragment], external[.Vertex]}) {
		testing.expect(t, !strings.contains(text, "samplerExternalOES") && !strings.contains(text, "#extension"), text)
	}
	testing.expect(t, strings.contains(plain[.Fragment], "uniform sampler2D u_plane0;"), plain[.Fragment])
	fragment := external[.Fragment]
	testing.expect(t, strings.contains(fragment, "uniform samplerExternalOES u_plane0;"), fragment)
	testing.expect(t, strings.contains(fragment, "uniform sampler2D u_plane1;"), fragment)
	before, extension, _ := strings.partition(fragment, "#extension GL_OES_EGL_image_external_essl3 : require")
	testing.expect(t, extension != "", fragment)
	for line in strings.split_lines_iterator(&before) {
		testing.expect(t, line[0] == '#', line)
	}
}

@(test)
tests__glsl_compile_test__every_program_links_and_matches_its_tables_on_open_gl_es :: proc(t: ^testing.T) {
	testkit.begin(t)
	every_program_links_and_matches_its_tables(t, .Gles)
}

// The programs compile as GLSL 3.30 there.
@(test)
tests__glsl_compile_test__every_program_links_and_matches_its_tables_on_desktop_open_gl :: proc(t: ^testing.T) {
	testkit.begin(t)
	every_program_links_and_matches_its_tables(t, .Gl)
}

// Every variant links with plain uniforms, and has no uniform block then.
@(test)
tests__glsl_compile_test__every_program_links_with_default_uniforms_on_open_gl_es :: proc(t: ^testing.T) {
	testkit.begin(t)
	every_program_links_with_plain_uniforms(t, .Gles)
}

@(test)
tests__glsl_compile_test__every_program_links_with_default_uniforms_on_desktop_open_gl :: proc(t: ^testing.T) {
	testkit.begin(t)
	every_program_links_with_plain_uniforms(t, .Gl)
}

every_program_links_with_plain_uniforms :: proc(t: ^testing.T, api: mln_gl.Api) {
	gl_context, ok := headless_context(t, api)
	if !ok do return
	defer headless_context_destroy(&gl_context)
	gl_context.gl = mln_gl.shared_context_gl(&gl_context.shared)
	for program in glsl_es_programs() {
		for &variant in builtin_variants(t, program) {
			for text in stages(t, &variant.key, true) {
				blocks := declared_blocks(text)
				testing.expectf(t, len(blocks) == 0, "%s: uniform blocks %v", variant.what, blocks)
			}
			_ = expect_links_and_matches(t, &gl_context, &variant, true)
		}
	}
}

@(test)
port__tests__glsl_compile_test__every_plugins_program_links_and_matches_its_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	programs := plugins(t)
	for api in mln_gl.Api {
		gl_context, ok := headless_context(t, api)
		if !ok do continue
		defer headless_context_destroy(&gl_context)
		gl_context.gl = mln_gl.shared_context_gl(&gl_context.shared)
		linked := 0
		for program in programs {
			for &variant in variants(t, program, plugin_projections()) {
				for plain_uniforms in ([2]bool{false, true}) {
					linked += expect_links_and_matches(t, &gl_context, &variant, plain_uniforms)
				}
			}
		}
		log.infof("%v: %d programs, %d links", api, len(programs), linked)
	}
}

every_program_links_and_matches_its_tables :: proc(t: ^testing.T, api: mln_gl.Api) {
	gl_context, ok := headless_context(t, api)
	if !ok do return
	defer headless_context_destroy(&gl_context)
	gl_context.gl = mln_gl.shared_context_gl(&gl_context.shared)
	version := string(gl_context.GetString(gl.VERSION))
	testing.expect_value(t, strings.contains(version, "OpenGL ES"), api == .Gles)
	programs := glsl_es_programs()
	compiled, linked := 0, 0
	for program in programs {
		for &variant in builtin_variants(t, program) {
			linked += expect_links_and_matches(t, &gl_context, &variant, false)
			compiled += 1
		}
	}
	testing.expect(t, compiled >= 2 * len(programs))
	log.infof("%v: %d programs, %d variants, %d links", api, len(programs), compiled, linked)
}

// Links `variant` as each fragment precision, with plain uniforms or uniform
// blocks, checks what the linked programs read, and returns how many linked.
expect_links_and_matches :: proc(
	t: ^testing.T,
	gl_context: ^Gl_Context,
	variant: ^Variant,
	plain_uniforms: bool,
) -> (
	linked: int,
) {
	// Fragment shaders default to mediump on a GPU and to highp on a
	// CPU rasterizer, so both must link wherever this runs.
	for highp_fragment in ([2]bool{true, false}) {
		version := "#version 330 core\n" if gl_context.api == .Gl else "#version 300 es\n"
		fragment_defines := "#define HIGHP_FRAGMENT\n" if highp_fragment else ""
		vertex := stage_text(t, &variant.key, .Vertex, version, "", plain_uniforms)
		fragment := stage_text(t, &variant.key, .Fragment, version, fragment_defines, plain_uniforms)
		program, failure := gl_context_link(gl_context, vertex, fragment)
		if !testing.expectf(
			t,
			failure == "",
			"%s failed to compile or link with highp_fragment %v, plain_uniforms %v: %s",
			variant.what,
			highp_fragment,
			plain_uniforms,
			failure,
		) {
			continue
		}
		defer gl_context.DeleteProgram(program)
		linked += 1
		expect_matches_its_tables(t, gl_context, variant, program)
	}
	return
}

// Checks what the linked `object` of `variant` reads.
expect_matches_its_tables :: proc(t: ^testing.T, gl_context: ^Gl_Context, variant: ^Variant, object: u32) {
	program := variant.key.program
	count: i32
	gl_context.GetProgramiv(object, gl.ACTIVE_UNIFORM_BLOCKS, &count)
	for index in 0 ..< u32(count) {
		buffer: [256]u8
		length, size: i32
		gl_context.GetActiveUniformBlockName(object, index, len(buffer), &length, raw_data(buffer[:]))
		name := string(buffer[:length])
		info, found := mln_gl.testing_uniform_block(program, name, gl_context.buffer_offset_alignment)
		if !testing.expectf(t, found, "%s: uniform block %s has no buffer", variant.what, name) do continue
		gl_context.GetActiveUniformBlockiv(object, index, gl.UNIFORM_BLOCK_DATA_SIZE, &size)
		testing.expectf(
			t,
			(int(size) + 15) / 16 * 16 == info.size,
			"%s: the size of %s, %d, differs from its UBO's, %d",
			variant.what,
			name,
			size,
			info.size,
		)
	}
	// With every property an attribute, the program has every attribute it
	// declares but the ones its GLSL leaves unused.
	taken := make([dynamic]i32, context.temp_allocator)
	locations := mln_gfx.program_locations(program)
	for declared, _, attribute in mln_gfx.program_locations_next(&locations) {
		location := gl_context.GetAttribLocation(object, fmt.ctprintf("a_%s", attribute.name))
		if location < 0 {
			continue
		}
		testing.expectf(t, int(location) == declared, "%s: a_%s at %d", variant.what, attribute.name, location)
		testing.expectf(
			t,
			!slice.contains(taken[:], location),
			"%s: two attributes at location %d",
			variant.what,
			location,
		)
		append(&taken, location)
	}
	testing.expectf(t, variant.uniforms || len(taken) > 0, "%s: no vertex attributes", variant.what)
	// A variant that doesn't stand on terrain doesn't read the ground's depth,
	// whatever slot its program keeps for it, nor does one read a texture outside
	// the texture's variants.
	for &texture in program.textures {
		if variant.flat && texture.name == "ground_depth" ||
		   mln_gfx.program_texture_is_unused(&texture) ||
		   !mln_gfx.shader_key_includes(&variant.key, texture.variants) {
			continue
		}
		location := gl_context.GetUniformLocation(object, fmt.ctprintf("u_%s", texture.name))
		testing.expectf(t, location >= 0, "%s: no sampler u_%s", variant.what, texture.name)
	}
}
