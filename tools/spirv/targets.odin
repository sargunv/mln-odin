package mln_tools_spirv

// The programs with a pack, and where each pack is.

import "core:fmt"
import "core:os"
import "core:slice"
import mln_glsl "mln:backends/glsl"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_example_common "mln:examples/common"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import mln_tools_plugin_programs "mln:tools/plugin_programs"

#assert(mln_gfx.FEATURE_GLSL, "the shaders are missing: build with -define:MLN_GFX_GLSL=true")
#assert(
	mln_builtins.FEATURE_GPU_CONFORMANCE,
	"a program is missing: build with -define:MLN_BUILTINS_GPU_CONFORMANCE=true",
)

// A pack to make.
Pack_Target :: struct {
	path:    string, // The pack's file, below the collection's root.
	program: ^mln_gfx.Program, // Borrowed: static.
	keys:    []mln_gfx.Shader_Key, // The variants that it has.
}

// A plugin's pack, and the sets of defines that its meshes use.
@(private)
Plugin_Pack :: struct {
	program:  string,
	path:     string,
	variants: [][]string,
}

@(private = "file", rodata)
no_defines := [?][]string{{}}

@(private = "file", rodata)
gltf_defines := [?][]string {
	{},
	{"SHADOWS"},
	{"ALPHA_MASK"},
	{"HAS_TEXTURE"},
	{"SHADOWS", "ALPHA_MASK"},
	{"SHADOWS", "HAS_TEXTURE"},
	{"ALPHA_MASK", "HAS_TEXTURE"},
	{"SHADOWS", "ALPHA_MASK", "HAS_TEXTURE"},
	{"DEPTH_ONLY"},
}

@(private = "file", rodata)
image_process_defines := [?][]string {
	{},
	{"HAS_OPS"},
	{"HAS_OPS", "HAS_NOISE"},
	{"KERNEL_BLUR"},
	{"KERNEL_BLUR", "HAS_OPS"},
	{"KERNEL_BLUR", "HAS_OPS", "HAS_NOISE"},
	{"KERNEL_CONVOLVE"},
	{"KERNEL_CONVOLVE", "HAS_OPS"},
	{"KERNEL_CONVOLVE", "HAS_OPS", "HAS_NOISE"},
	{"KERNEL_MORPH"},
	{"KERNEL_MORPH", "HAS_OPS"},
	{"KERNEL_MORPH", "HAS_OPS", "HAS_NOISE"},
}

// The packs of the plugins' programs and of those outside the plugins. The debug overlays' two programs have one.
@(private)
plugin_packs := [?]Plugin_Pack {
	{"CollisionBoxesShader", "plugins/debug_overlays/shader.br", no_defines[:]},
	{"TileBoundariesShader", "plugins/debug_overlays/shader.br", no_defines[:]},
	{"ImageProcessShader", "plugins/image_process/shader.br", image_process_defines[:]},
	{"LocationPuckShader", "plugins/location_puck/shader.br", no_defines[:]},
	{"NgonShader", "plugins/ngon/shader.br", no_defines[:]},
	{"ParticleOverlayShader", "plugins/particles/shader.br", no_defines[:]},
	{"StarfieldShader", "plugins/space/starfield.br", no_defines[:]},
	{"BackdropShader", "plugins/space/backdrop.br", no_defines[:]},
	{"GltfShader", "plugins/gltf/shader.br", gltf_defines[:]},
	{"ForecastSpriteShader", "examples/common/forecast_sprite.br", no_defines[:]},
	{"quad", "ffi/plugin_c/examples/quad.br", no_defines[:]},
}

// Every pack, each once. Returns memory from `allocator`, which is not freed: a
// program's layout lives as long as the process. The error lives in temp memory.
@(private)
pack_targets :: proc(allocator := context.allocator) -> (targets: []Pack_Target, err: Maybe(string)) {
	made := make([dynamic]Pack_Target, allocator)
	// Programs that differ only in the step of their attributes share a pack,
	// which has the name of the first.
	seen := make(map[[32]u8]struct{}, context.temp_allocator)
	add_core :: proc(
		made: ^[dynamic]Pack_Target,
		seen: ^map[[32]u8]struct{},
		program: ^mln_gfx.Program,
	) -> Maybe(string) {
		if program.sources.glsl == nil {
			return nil
		}
		stamp := mln_glsl.fingerprint(program) or_return
		if stamp in seen {
			return nil
		}
		seen[stamp] = {}
		owner := "engine" if slice.contains(mln_engine.programs[:], program) else "builtins"
		keys := mln_glsl.variants(program, mln_builtins.projection_variants(program), made.allocator) or_return
		path := fmt.aprintf("%s/spirv/%s.br", owner, program.name, allocator = made.allocator)
		append(made, Pack_Target{path, program, keys})
		return nil
	}
	every := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&every) {
		add_core(&made, &seen, program) or_return
	}
	when mln_builtins.FEATURE_GPU_CONFORMANCE {
		add_core(&made, &seen, &mln_builtins.programs_depth_compare) or_return
	}
	plugins := mln_tools_plugin_programs.plugin_programs(plugin_program, context.temp_allocator) or_return
	quad, quad_err := quad_program()
	if quad_err != nil {
		return nil, mln_glsl.plugin_error_text(quad_err)
	}
	forecast_desc := mln_example_common.forecast_sprite_program_desc()
	forecast, forecast_err := plugin_program(&forecast_desc)
	if forecast_err != nil {
		return nil, mln_glsl.plugin_error_text(forecast_err)
	}
	for program in slice.concatenate([][]^mln_gfx.Program{plugins, {forecast, quad}}, context.temp_allocator) {
		pack: ^Plugin_Pack
		for &candidate in plugin_packs {
			if candidate.program == program.name {
				pack = &candidate
			}
		}
		if pack == nil {
			return nil, fmt.tprintf("the program %s has no entry in the table of plugins' packs", program.name)
		}
		listed := false
		for target in made {
			listed ||= target.path == pack.path
		}
		if listed {
			continue
		}
		keys := mln_glsl.plugin_keys(program, pack.variants, allocator) or_return
		append(&made, Pack_Target{pack.path, program, keys})
	}
	return made[:], nil
}

// Why the pack of `target` has to be compiled, for a sentence about it; nil if it
// need not be. In temp memory.
@(private)
pack_staleness :: proc(root: string, target: Pack_Target) -> Maybe(string) {
	pack, read_err := os.read_entire_file(root_path(root, target.path), context.temp_allocator)
	if read_err != nil {
		return "is missing"
	}
	if _, err := mln_gfx.spirv_payload(target.program, pack); err != nil {
		return fmt.tprintf("does not load: %s", err.?)
	}
	stamp, err := mln_glsl.fingerprint(target.program)
	if err != nil {
		return err
	}
	if !slice.equal(stamp[:], pack[len(mln_gfx.SPIRV_MAGIC):][:len(stamp)]) {
		return "was compiled from other GLSL"
	}
	return nil
}

// The example plugins use the same GLSL for GL and Vulkan. The layouts are those
// that their layer types make their programs of, so the tool never duplicates
// them.
@(private = "file")
plugin_program :: proc(desc: ^mln_plugin.Program_Desc) -> (program: ^mln_gfx.Program, err: mln_plugin.Error) {
	source, has_source := desc.glsl_es.?
	if !has_source {
		return nil, mln_plugin.error_invalid_argument("missing GLSL")
	}
	return mln_glsl.plugin_program(desc, source.vertex, source.fragment)
}

// The program of the C API's example plugins.
@(private = "file")
quad_program :: proc() -> (program: ^mln_gfx.Program, err: mln_plugin.Error) {
	attributes := [?]mln_plugin.Attribute_Desc{{name = "pos", format = .Float2}, {name = "color", format = .Float4}}
	desc := mln_plugin.Program_Desc {
		name = "quad",
		paint_params = .Vertex,
		projection = .None,
		attributes = attributes[:],
		glsl_es = mln_plugin.Glsl_Es_Source {
			vertex = #load("../../upstream/ffi/plugin-c/examples/quad.vert", string),
			fragment = #load("../../upstream/ffi/plugin-c/examples/quad.frag", string),
		},
	}
	return plugin_program(&desc)
}
