#+build windows
#+test
#+private file
package mln_backends_d3d12_tests_unit

// Compiles the built-in programs' HLSL to DXIL, with the `dxcompiler.dll` that
// the DLL search path has.

import "base:runtime"
import "core:bytes"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import win32 "core:sys/windows"
import "core:testing"
import "core:thread"

import mln_d3d12 "mln:backends/d3d12"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

// The first bytes of a DXIL container.
DXIL_MAGIC :: "DXBC"

is_dxil :: proc(dxil: []u8) -> bool {
	return strings.has_prefix(string(dxil), DXIL_MAGIC)
}

// The error's text, in temp memory.
error_text :: proc(err: mln_gfx.Gpu_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&b, err)
	return strings.to_string(b)
}

// A compiler with `cache`, or without the disk cache for nil, so that every
// program compiles. It owns `cache`. Ends the test without a DXC; free it with
// `mln_d3d12.shader_compiler_destroy`.
compiler_make :: proc(
	t: ^testing.T,
	cache: Maybe(mln_gfx.Disk_Cache) = nil,
	loc := #caller_location,
) -> mln_d3d12.Shader_Compiler {
	compiler, err := mln_d3d12.shader_compiler_make()
	if err != nil {
		testing.fail_now(t, fmt.tprintf("%s: put DXC's dxcompiler.dll on the DLL search path", error_text(err)), loc)
	}
	if opened, on := &compiler.cache.?; on {
		mln_gfx.disk_cache_destroy(opened)
	}
	compiler.cache = cache
	return compiler
}

// Compiles every variant of `program` in `projections`, and stops at the first of
// a projection that fails.
expect_compiles :: proc(
	t: ^testing.T,
	compiler: ^mln_d3d12.Shader_Compiler,
	program: ^mln_gfx.Program,
	projections: []mln_gfx.Projection_Variant,
	loc := #caller_location,
) {
	for projection in projections {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		for &key in variant_keys(t, program, projection) {
			compiled, err := mln_d3d12.shader_compiler_compile(compiler, &key)
			if err != nil {
				defines := mln_gfx.shader_key_define_values(&key, context.temp_allocator)
				testing.expectf(
					t,
					false,
					"%s %v %v: %s",
					program.name,
					projection,
					defines,
					error_text(err),
					loc = loc,
				)
				break
			}
			defer support.arc_release(compiled)
			testing.expectf(t, is_dxil(compiled.vertex), "%s's vertex stage", program.name, loc = loc)
			testing.expectf(t, is_dxil(compiled.fragment), "%s's fragment stage", program.name, loc = loc)
		}
	}
}

@(test)
tests__dxil_test__every_program_compiles_to_dxil :: proc(t: ^testing.T) {
	testkit.begin(t)
	compiler := compiler_make(t)
	defer mln_d3d12.shader_compiler_destroy(&compiler)
	every := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&every) {
		expect_compiles(t, &compiler, program, mln_builtins.projection_variants(program))
	}
}

@(test)
port__tests__dxil_test__every_plugins_program_compiles_to_dxil :: proc(t: ^testing.T) {
	testkit.begin(t)
	compiler := compiler_make(t)
	defer mln_d3d12.shader_compiler_destroy(&compiler)
	for program in plugins(t) {
		expect_compiles(t, &compiler, program, plugin_projections())
	}
}

// Only the pulled programs, and the symbols' SDF programs, which tell a
// halo from a fill by its instance, read the draw offsets.
@(test)
tests__dxil_test__only_the_pulled_and_sdf_symbol_programs_read_the_draw_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	compiler := compiler_make(t)
	defer mln_d3d12.shader_compiler_destroy(&compiler)
	every := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&every) {
		reads :=
			strings.contains(program.name, "Pulled") ||
			program.name == "SymbolSDFShader" ||
			program.name == "SymbolTextAndIconShader" ||
			program.name == "SymbolSDFBufferShader" ||
			program.name == "SymbolTextAndIconBufferShader"
		for projection in mln_builtins.projection_variants(program) {
			for uniforms in ([2][]mln_gfx.Property{nil, program.properties}) {
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				key := mln_gfx.program_variant_key(program, uniforms, projection)
				compiled, err := mln_d3d12.shader_compiler_compile(&compiler, &key)
				if !testing.expectf(t, err == nil, "%s: %s", program.name, error_text(err)) {
					continue
				}
				defer support.arc_release(compiled)
				testing.expectf(t, compiled.reads_draw_offsets == reads, "%s %v", program.name, projection)
			}
		}
	}
}

@(test)
tests__dxil_test__host_shaders_accept_hlsl_2018_vector_conditionals :: proc(t: ^testing.T) {
	testkit.begin(t)
	compiler := compiler_make(t)
	defer mln_d3d12.shader_compiler_destroy(&compiler)
	source := `
        float4 overlay(float4 color : COLOR) : SV_Target {
            return color > 0.5 ? color : 0.0;
        }
    `
	dxil, err := mln_d3d12.shader_compiler_compile_hlsl(
		&compiler,
		.Fragment,
		source,
		"overlay",
		context.temp_allocator,
	)
	testing.expectf(t, err == nil, "HLSL 2018 overlay: %s", error_text(err))
	testing.expect(t, is_dxil(dxil))
}

// What a compiler compiles is in the disk cache, which the compilers of the
// next process load the same DXIL from, and a damaged entry compiles again.
@(test)
tests__dxil_test__dxil_is_kept_in_the_disk_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	compile :: proc(t: ^testing.T, dir: string, loc := #caller_location) -> []u8 {
		SOURCE :: "float4 main(uint id : SV_VertexID) : SV_Position { return float4(id, 0, 0, 1); }"
		// No other test of the package chooses a directory.
		mln_gfx.set_directory(dir)
		defer mln_gfx.set_directory(nil)
		compiler, err := mln_d3d12.shader_compiler_make()
		if !testing.expectf(t, err == nil, "%s", error_text(err), loc = loc) {
			return nil
		}
		defer mln_d3d12.shader_compiler_destroy(&compiler)
		dxil, compile_err := mln_d3d12.shader_compiler_compile_hlsl(
			&compiler,
			.Vertex,
			SOURCE,
			"main",
			context.temp_allocator,
		)
		testing.expectf(t, compile_err == nil, "the DXIL: %s", error_text(compile_err), loc = loc)
		return dxil
	}
	compiled := compile(t, dir)
	testing.expect(t, is_dxil(compiled))
	entries, list_err := os.read_all_directory_by_path(
		support.path_join(dir, "d3d12", context.temp_allocator),
		context.temp_allocator,
	)
	if !testing.expectf(t, list_err == nil && len(entries) == 1, "one entry: %v, %v", entries, list_err) {
		return
	}
	testing.expect(t, bytes.equal(compile(t, dir), compiled), "loaded")

	entry := entries[0].fullpath
	write_err := os.write_entire_file(entry, "damaged")
	testing.expectf(t, write_err == nil, "the damaged entry: %v", write_err)
	testing.expect(t, bytes.equal(compile(t, dir), compiled), "compiled again")
	stored, read_err := os.read_entire_file(entry, context.temp_allocator)
	testing.expectf(t, read_err == nil && string(stored) != "damaged", "the entry: %v", read_err)
}

@(test)
tests__dxil_test__compiled_dxil_strips_reflection_metadata :: proc(t: ^testing.T) {
	testkit.begin(t)
	compiler := compiler_make(t)
	defer mln_d3d12.shader_compiler_destroy(&compiler)
	source := "cbuffer B : register(b0) { float4 c; }; float4 main() : SV_Position { return c; }"
	dxil, err := mln_d3d12.shader_compiler_compile_hlsl(&compiler, .Vertex, source, "main", context.temp_allocator)
	if !testing.expectf(t, err == nil && is_dxil(dxil), "the DXIL: %s", error_text(err)) {
		return
	}
	parts := dxbc_part_fourccs(dxil)
	testing.expectf(t, slice.contains(parts, "DXIL"), "missing DXIL chunk: %v", parts)
	testing.expectf(t, !slice.contains(parts, "STAT"), "unexpected STAT reflection chunk: %v", parts)
}

// The names of the container's parts, which alias it. The list is in temp
// memory.
dxbc_part_fourccs :: proc(dxbc: []u8) -> []string {
	word :: proc(bytes_: []u8, offset: int) -> int {
		return int((^u32le)(raw_data(bytes_[offset:][:4]))^)
	}
	parts := make([]string, word(dxbc, 28), context.temp_allocator)
	for &part, i in parts {
		part = string(dxbc[word(dxbc, 32 + i * 4):][:4])
	}
	return parts
}

@(test)
shaders__tests__primed_hlsl_disk_cache_hits_without_dxc :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := mln_gfx.disk_cache_at(strings.clone(testkit.temp_dir(t)))
	defer mln_gfx.disk_cache_destroy(&cache)
	compiler := compiler_make(t)
	defer mln_d3d12.shader_compiler_destroy(&compiler)
	Case :: struct {
		program: ^mln_gfx.Program,
		offsets: bool,
	}
	for c in ([?]Case{{&mln_builtins.programs_background, false}, {&mln_builtins.programs_fill_outline_pulled, true}}) {
		name := c.program.name
		key := mln_gfx.program_variant_key(c.program, nil, .Mercator)
		source := c.program.sources.hlsl
		versions := compiler.dxc.versions
		loaded := mln_d3d12.TESTING_Dxc_Provider(&compiler.dxc)
		compiled, err := mln_d3d12.testing_compile_program(&key, source, versions, &cache, &loaded)
		if !testing.expectf(t, err == nil, "%s: %v", name, err) {
			continue
		}
		defer mln_d3d12.testing_compiled_program_destroy(&compiled)
		testing.expect_value(t, compiled.reads_draw_offsets, c.offsets)

		unavailable := mln_d3d12.TESTING_Dxc_Provider(mln_d3d12.TESTING_Dxc_Provider_Unavailable{})
		cached, miss := mln_d3d12.testing_compile_program(&key, source, versions, &cache, &unavailable)
		if !testing.expectf(t, miss == nil, "%s: disk cache hit: %v", name, miss) {
			continue
		}
		defer mln_d3d12.testing_compiled_program_destroy(&cached)
		testing.expectf(t, bytes.equal(cached.vertex, compiled.vertex), "%s vertex DXIL", name)
		testing.expectf(t, bytes.equal(cached.fragment, compiled.fragment), "%s fragment DXIL", name)
		testing.expect_value(t, cached.reads_draw_offsets, c.offsets)
	}
}

// The job loads a DXC of its own, on the thread that runs it, and what it
// compiles is what the compiler then has.
@(test)
port__shaders__a_program_is_prepared_on_another_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	compiler := compiler_make(t, mln_gfx.disk_cache_at(strings.clone(testkit.temp_dir(t))))
	defer mln_d3d12.shader_compiler_destroy(&compiler)
	per_vertex := mln_gfx.program_variant_key(&mln_builtins.programs_background, nil, .Mercator)
	// A variant that no other test compiles.
	key, invalid := mln_gfx.shader_key_with_named_define(per_vertex, "PREPARED", "1")
	testing.expectf(t, invalid == nil, "the define: %v", invalid)
	defer mln_gfx.shader_key_destroy(&key)

	job := mln_d3d12.testing_shader_compiler_prepare(&compiler, &key)
	testing.expect(t, job.run != nil, "the program isn't compiled yet")
	worker := thread.create_and_start_with_data(&job, proc(data: rawptr) {
		support.job_run((^mln_gfx.Compile_Job)(data))
	})
	thread.destroy(worker) // joins

	again := mln_d3d12.testing_shader_compiler_prepare(&compiler, &key)
	testing.expect(t, again.run == nil, "the program is compiled")
	support.job_discard(&again)
	compiled, err := mln_d3d12.shader_compiler_compile(&compiler, &key)
	if !testing.expectf(t, err == nil, "%s", error_text(err)) {
		return
	}
	defer support.arc_release(compiled)
	testing.expect(t, is_dxil(compiled.vertex) && is_dxil(compiled.fragment))
}

@(test)
shaders__dxc__tests__the_module_directory_is_the_one_that_holds_this_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A test executable links the package statically.
	executable, exe_err := os.get_executable_path(context.temp_allocator)
	testing.expectf(t, exe_err == nil, "the executable's path: %v", exe_err)
	directory, ok := mln_d3d12.testing_module_directory(context.temp_allocator)
	if !testing.expect(t, ok) {
		return
	}
	text, _ := win32.utf16_to_utf8(directory, context.temp_allocator)
	expected, _ := os.replace_path_separators(os.dir(executable), '\\', context.temp_allocator)
	testing.expect_value(t, text, expected)
}
