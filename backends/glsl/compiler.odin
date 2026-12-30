package mln_backends_glsl

// Generate versioned Vulkan shader packs with the Vulkan SDK tools.

import "core:bytes"
import "core:fmt"
import "core:mem/virtual"
import "core:os" // lint: system-import (runs the SDK's programs, which only the tools do)
import "core:path/filepath"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import brotli_decompressor "mln:third_party/brotli_decompressor"

// Compile a plugin's Vulkan GLSL for the exact sets of `variants`' defines
// its meshes use. Pass `{{}}` for a program without defines. Run in a build
// tool, where program layouts live until process exit: `vertex` and `fragment`
// are kept. Returns memory from `allocator`; the error lives in temp memory.
compile_plugin :: proc(
	desc: ^mln_plugin.Program_Desc,
	vertex, fragment: string,
	variants: [][]string,
	allocator := context.allocator,
) -> (
	compiled: []u8,
	err: Maybe(string),
) {
	program, made := plugin_program(desc, vertex, fragment)
	if made != nil {
		return nil, plugin_error_text(made)
	}
	keys := plugin_keys(program, variants, context.temp_allocator) or_return
	return pack(program, keys, allocator)
}

// The keys of a plugin's pack: each of `variants`' sets of defines in every
// projection. A define is `NAME` or `NAME=VALUE`. Returns memory from
// `allocator`; the error lives in temp memory.
plugin_keys :: proc(
	program: ^mln_gfx.Program,
	variants: [][]string,
	allocator := context.allocator,
) -> (
	made: []mln_gfx.Shader_Key,
	err: Maybe(string),
) {
	keys := make([dynamic]mln_gfx.Shader_Key, allocator)
	for defines in variants {
		for projection in mln_engine.projection_variants(true) {
			key := mln_gfx.program_variant_key(program, nil, projection)
			for define in defines {
				name, _, value := strings.partition(define, "=")
				invalid: mln_gfx.Invalid_Define
				key, invalid = mln_gfx.shader_key_with_named_define(key, name, value, allocator)
				if invalid != nil {
					return nil, invalid_define_text(invalid)
				}
			}
			append(&keys, key)
		}
	}
	return keys[:], nil
}

// The program used for offline generation and freshness checks. It keeps
// `vertex` and `fragment`, which must live for the process. The error lives in
// temp memory.
plugin_program :: proc(
	desc: ^mln_plugin.Program_Desc,
	vertex, fragment: string,
) -> (
	program: ^mln_gfx.Program,
	err: mln_plugin.Error,
) {
	// As the program does, it lives for the process.
	source := new(mln_gfx.Glsl_Source, support.heap_allocator())
	source^ = {
		vertex   = vertex,
		fragment = fragment,
	}
	return mln_engine.program_with_source(desc, source)
}

// A stage of a variant, as the tools compile it.
Module_Source :: struct {
	stage: mln_gfx.Stage,
	text:  string, // Owned.
}

// A table of variant indices to vertex and fragment word ranges, then the
// distinct modules. For example, two projections often share a fragment.
//
// `keys` are variants of `program` with distinct modules: those that specialize
// their paint (`mln_gfx.spirv_specializes_paint`) have no uniforms. Returns memory from `allocator`; the error lives in temp
// memory.
pack :: proc(
	program: ^mln_gfx.Program,
	keys: []mln_gfx.Shader_Key,
	allocator := context.allocator,
) -> (
	packed: []u8,
	err: Maybe(string),
) {
	content := pack_content(program, keys, context.temp_allocator) or_return
	compressed := compress(content, context.temp_allocator) or_return
	stamp := fingerprint(program) or_return
	checksum := mln_gfx.spirv_checksum(program, compressed)
	return bytes.concatenate(
			{transmute([]u8)string(mln_gfx.SPIRV_MAGIC), stamp[:], checksum[:], compressed},
			allocator,
		),
		nil
}

// What `pack` compresses: the table's length in words, the table and the
// modules, as little-endian words. Returns memory from `allocator`; the error
// lives in temp memory.
pack_content :: proc(
	program: ^mln_gfx.Program,
	keys: []mln_gfx.Shader_Key,
	allocator := context.allocator,
) -> (
	content: []u8,
	err: Maybe(string),
) {
	ids := make(map[[16]u8]struct{}, context.temp_allocator)
	distinct_keys := len(keys) > 0
	for &key in keys {
		id := mln_gfx.spirv_variant(&key)
		specialized := mln_gfx.shader_key_uniform_mask(&key) != 0 && mln_gfx.spirv_specializes_paint(&key)
		if key.program != program || specialized || id in ids {
			distinct_keys = false
		}
		ids[id] = {}
	}
	if !distinct_keys {
		return nil, "expected distinct module variants of one program"
	}
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {
		return nil, "out of memory"
	}
	defer virtual.arena_destroy(&arena)
	scratch := virtual.arena_allocator(&arena)
	sources := make([dynamic]Module_Source, scratch)
	for &key in keys {
		for stage in mln_gfx.Stage {
			append(&sources, Module_Source{stage = stage, text = module_source(&key, stage, scratch) or_return})
		}
	}
	compiled := compile(sources[:], scratch) or_return
	modules := make(map[string]u32, scratch)
	code := make([dynamic]u8, scratch)
	table := make([dynamic]u8, scratch)
	word :: proc(out: ^[dynamic]u8, value: u32) {
		word := transmute([4]u8)u32le(value)
		append(out, ..word[:])
	}
	for &key, i in keys {
		id := mln_gfx.spirv_variant(&key)
		append(&table, ..id[:])
		for stage in mln_gfx.Stage {
			module := compiled[i * len(mln_gfx.Stage) + int(stage)]
			offset, found := modules[string(module)]
			if !found {
				offset = u32(len(code) / 4)
				modules[string(module)] = offset
				append(&code, ..module)
			}
			word(&table, offset)
			word(&table, u32(len(module) / 4))
		}
	}
	length := transmute([4]u8)u32le(len(table) / 4)
	return bytes.concatenate({length[:], table[:], code[:]}, allocator), nil
}

// Whether `packed`, a pack of `program`, has `content` (`pack_content`).
pack_has_content :: proc(program: ^mln_gfx.Program, packed, content: []u8) -> bool {
	compressed, err := mln_gfx.spirv_payload(program, packed)
	if err != nil {
		return false
	}
	// One byte more than the content, which a longer stream fills.
	output := make([]u8, len(content) + 1)
	defer delete(output)
	result, written := brotli_decompressor.brotli_decompress_stream(compressed, output)
	return result == .Result_Success && slice.equal(output[:written], content)
}

// The text that `glslc` compiles for `stage` of `key`. Returns memory from
// `allocator`; the error lives in temp memory.
module_source :: proc(
	key: ^mln_gfx.Shader_Key,
	stage: mln_gfx.Stage,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	program := key.program
	source := program.sources.glsl
	if source == nil {
		return "", "missing GLSL"
	}
	header := strings.builder_make(context.temp_allocator)
	strings.write_string(&header, "#extension GL_EXT_samplerless_texture_functions : require\n")
	for define in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
		fmt.sbprintf(&header, "#define %s %s\n", define.name, define.value)
	}
	specializes := mln_gfx.spirv_specializes_paint(key)
	if specializes {
		strings.write_string(&header, "layout(constant_id = 0) const uint mln_uniforms = 0u;\n")
	}
	if stage == .Vertex {
		// The default gl_PerVertex also declares gl_PointSize. Some drivers
		// take a slower path even when the shader never writes it.
		strings.write_string(&header, "out gl_PerVertex { vec4 gl_Position; };\n#define main mln_main\n")
	}
	composed := vulkan_compose(source, program, stage, strings.to_string(header), context.temp_allocator) or_return
	if specializes {
		composed = specialize(program, composed, context.temp_allocator) or_return
	}
	// Vulkan's Y axis points down. The wrapper also flips early returns.
	flip := "\n#undef main\nvoid main() { mln_main(); gl_Position.y = -gl_Position.y; }\n"
	return strings.concatenate({composed, flip if stage == .Vertex else ""}, allocator), nil
}

// The Vulkan SDK's tools that compile a module.
TOOLS :: [3]string{"glslc", "spirv-opt", "spirv-val"}

// Locates a Vulkan SDK CLI tool (`glslc`, `spirv-opt`, `spirv-val`).
//
// Checks `VULKAN_SDK` (`Bin` / `bin`), then Windows's default `C:\VulkanSDK`
// install root (so tools work in an existing shell right after `winget`
// installs the SDK), falling back to `PATH`. Returns memory from `allocator`.
tool :: proc(name: string, allocator := context.allocator) -> string {
	exe := fmt.tprintf("%s.exe", name) when ODIN_OS == .Windows else name
	if sdk, set := os.lookup_env("VULKAN_SDK", context.temp_allocator); set {
		for dir in ([?]string{"Bin", "bin"}) {
			candidate, joined := filepath.join({sdk, dir, exe}, context.temp_allocator)
			if joined == nil && os.is_file(candidate) {
				return strings.clone(candidate, allocator)
			}
		}
	}
	when ODIN_OS == .Windows {
		pattern := fmt.tprintf(`C:\VulkanSDK\*\Bin\%s`, exe)
		if found, failed := filepath.glob(pattern, context.temp_allocator); failed == nil && len(found) > 0 {
			slice.sort(found)
			return strings.clone(slice.last(found), allocator)
		}
	}
	return strings.clone(name, allocator)
}

// Whether the tool `name` runs on this machine.
tool_runs :: proc(name: string) -> bool {
	state, _, _, err := os.process_exec(
		{command = {tool(name, context.temp_allocator), "--version"}},
		context.temp_allocator,
	)
	return err == nil && state.success
}

// The SPIR-V module of each of `sources`, in their order; sources with one text
// are compiled once. The tools run as many at a time as the machine has
// processors. Returns memory from `allocator`; the error lives in temp memory.
compile :: proc(sources: []Module_Source, allocator := context.allocator) -> (modules: [][]u8, err: Maybe(string)) {
	dir, dir_err := os.make_directory_temp("", "mln-glsl-*", context.temp_allocator)
	if dir_err != nil {
		return nil, fmt.tprintf("a temporary directory: %v", dir_err)
	}
	defer os.remove_all(dir)
	// The index of the first source of each text, whose files are the text's.
	firsts := make(map[Module_Source]int, context.temp_allocator)
	uniques := make([dynamic]int, context.temp_allocator)
	for source, i in sources {
		if source in firsts {
			continue
		}
		firsts[source] = i
		append(&uniques, i)
		input := stage_path(dir, i, source.stage)
		if failed := os.write_entire_file(input, source.text); failed != nil {
			return nil, fmt.tprintf("%s: %v", input, failed)
		}
	}
	commands := make([dynamic][]string, context.temp_allocator)
	arguments :: proc(arguments: ..string) -> []string {
		return slice.clone(arguments, context.temp_allocator)
	}
	glslc := tool("glslc", context.temp_allocator)
	for i in uniques {
		input, output := stage_path(dir, i, sources[i].stage), module_path(dir, i)
		append(&commands, arguments(glslc, "--target-env=vulkan1.0", "-O", input, "-o", output))
	}
	run_all(commands[:], dir) or_return
	// Stable IDs let Brotli share more code across variants.
	clear(&commands)
	opt := tool("spirv-opt", context.temp_allocator)
	for i in uniques {
		output := module_path(dir, i)
		append(&commands, arguments(opt, "--target-env=vulkan1.0", "--canonicalize-ids", output, "-o", output))
	}
	run_all(commands[:], dir) or_return
	clear(&commands)
	val := tool("spirv-val", context.temp_allocator)
	for i in uniques {
		append(&commands, arguments(val, "--target-env", "vulkan1.0", module_path(dir, i)))
	}
	run_all(commands[:], dir) or_return
	made := make([][]u8, len(sources), allocator)
	for source, i in sources {
		first := firsts[source]
		if first != i {
			made[i] = made[first]
			continue
		}
		read_err: os.Error
		made[i], read_err = os.read_entire_file(module_path(dir, i), allocator)
		if read_err != nil {
			return nil, fmt.tprintf("%s: %v", module_path(dir, i), read_err)
		}
	}
	return made, nil
}

// The module of the GLSL file `input`, whose extension is its stage's, for
// Vulkan 1.0 and validated. Returns memory from `allocator`; the error lives in
// temp memory.
compile_file :: proc(input: string, allocator := context.allocator) -> (module: []u8, err: Maybe(string)) {
	dir, dir_err := os.make_directory_temp("", "mln-glsl-*", context.temp_allocator)
	if dir_err != nil {
		return nil, fmt.tprintf("a temporary directory: %v", dir_err)
	}
	defer os.remove_all(dir)
	output := module_path(dir, 0)
	glslc, val := tool("glslc", context.temp_allocator), tool("spirv-val", context.temp_allocator)
	run_all({{glslc, "--target-env=vulkan1.0", "-O", input, "-o", output}}, dir) or_return
	run_all({{val, "--target-env", "vulkan1.0", output}}, dir) or_return
	read_err: os.Error
	module, read_err = os.read_entire_file(output, allocator)
	if read_err != nil {
		return nil, fmt.tprintf("%s: %v", output, read_err)
	}
	return module, nil
}

@(private = "file")
stage_path :: proc(dir: string, index: int, stage: mln_gfx.Stage) -> string {
	return fmt.tprintf("%s/%d.%s", dir, index, "vert" if stage == .Vertex else "frag")
}

@(private = "file")
module_path :: proc(dir: string, index: int) -> string {
	return fmt.tprintf("%s/%d.spv", dir, index)
}

// Runs `commands`, as many at a time as the machine has processors, and fails
// with the output of the first that fails, in temp memory. `dir` takes the
// commands' output files.
@(private = "file")
run_all :: proc(commands: [][]string, dir: string) -> (err: Maybe(string)) {
	Running :: struct {
		process: os.Process,
		log:     string,
	}
	limit := max(os.get_processor_core_count(), 1)
	running := make([]Running, len(commands), context.temp_allocator)
	started := 0
	for command, i in commands {
		for ; started < len(commands) && started < i + limit; started += 1 {
			log_path := fmt.tprintf("%s/%d.log", dir, started)
			log, open_err := os.open(log_path, {.Write, .Create, .Trunc})
			if open_err != nil {
				err = fmt.tprintf("%s: %v", log_path, open_err) if err == nil else err
				break
			}
			process, start_err := os.process_start({command = commands[started], stdout = log, stderr = log})
			os.close(log)
			if start_err != nil {
				err = fmt.tprintf("%v: %v", commands[started], start_err) if err == nil else err
				break
			}
			running[started] = {process, log_path}
		}
		if i >= started {
			return err
		}
		state, wait_err := os.process_wait(running[i].process)
		if err != nil {
			continue
		}
		if wait_err != nil {
			err = fmt.tprintf("%v: %v", command, wait_err)
		} else if !state.success {
			output, _ := os.read_entire_file(running[i].log, context.temp_allocator)
			err = fmt.tprintf("%v\n%s", command, output)
		}
		if err != nil {
			// What runs is waited for, and nothing more starts.
			limit = 0
		}
	}
	return err
}

// Keep every property input and varying in the interface. Inside main,
// turn the GLSL paint guards into branches on the specialization mask.
// A variable assigned in both arms must be declared before the guard.
// Returns memory from `allocator`; the error lives in temp memory.
@(private)
specialize :: proc(
	program: ^mln_gfx.Program,
	source: string,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	MAIN :: "void main()"
	at := strings.index(source, MAIN)
	if at < 0 {
		return "", "no main"
	}
	out := strings.builder_make(context.temp_allocator)
	strings.write_string(&out, source[:at + len(MAIN)])
	paint := false
	body := source[at + len(MAIN):]
	for line in strings.split_lines_iterator(&body) {
		directive := strings.trim_space(line)
		name, negated, conditional := property_guard(directive)
		if conditional {
			if paint {
				return "", fmt.tprintf("nested property guard: %s", line)
			}
			bit, known := mln_gfx.program_property_index(program, name)
			if !known {
				return "", fmt.tprintf("unknown property %s", name)
			}
			fmt.sbprintf(&out, "if ((mln_uniforms & %du) %s 0u) {{\n", 1 << uint(bit), "==" if negated else "!=")
			paint = true
		} else if paint && directive == "#else" {
			strings.write_string(&out, "} else {\n")
		} else if paint && directive == "#endif" {
			strings.write_string(&out, "}\n")
			paint = false
		} else if (paint && strings.has_prefix(directive, "#")) ||
		   strings.contains(directive, mln_gfx.UNIFORM_DEFINE_PREFIX) {
			return "", fmt.tprintf("unsupported property guard: %s", line)
		} else {
			strings.write_string(&out, line)
			strings.write_byte(&out, '\n')
		}
	}
	if paint {
		return "", "unfinished property guard"
	}
	return strings.clone(strings.to_string(out), allocator), nil
}

// The property whose uniform define `directive` tests, and whether for its
// absence. Borrowed: part of `directive`.
@(private = "file")
property_guard :: proc(directive: string) -> (name: string, negated, ok: bool) {
	for prefix in ([?]string{"#if defined(", "#if !defined(", "#ifdef ", "#ifndef "}) {
		if !strings.has_prefix(directive, prefix) {
			continue
		}
		define := strings.trim_right(directive[len(prefix):], ")")
		if strings.has_prefix(define, mln_gfx.UNIFORM_DEFINE_PREFIX) {
			negates := prefix == "#if !defined(" || prefix == "#ifndef "
			return define[len(mln_gfx.UNIFORM_DEFINE_PREFIX):], negates, true
		}
	}
	return "", false, false
}

// The message of `err`, in temp memory.
plugin_error_text :: proc(err: mln_plugin.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return strings.to_string(b)
}
