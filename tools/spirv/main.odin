// Generate the Vulkan modules that the programs load.
//
//	spirv [--check] [--rebuild] --root <collection>
//
// A program's pack (`mln_gfx.spirv_payload`) has the modules of its variants,
// compiled from its GLSL with the Vulkan SDK's `glslc`, `spirv-opt` and
// `spirv-val`, and the fingerprint of that GLSL. A run compiles the packs whose
// program has changed, and with --rebuild all of them, as for another version of
// the tools. Without the tools it fails if a pack has to be compiled.
//
// --check writes nothing, and fails naming the packs that a run would compile,
// for which it needs no tools. With --rebuild it compiles all of them and fails
// naming those whose modules differ; without the tools it says that it skips
// this.
//
// The tool is built with the programs' GLSL and without their packs
// (`-define:MLN_GFX_GLSL=true -define:MLN_GFX_GLSL_ES=true
// -define:MLN_BUILTINS_GPU_CONFORMANCE=true -define:MLN_GFX_SPIRV=false`).
package mln_tools_spirv

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import mln_glsl "mln:backends/glsl"

USAGE :: "usage: spirv [--check] [--rebuild] --root <collection>"

main :: proc() {
	options, parsed := parse_args(os.args[1:])
	if !parsed {
		fmt.eprintln(USAGE)
		os.exit(2)
	}
	if err, failed := run(options).?; failed {
		fmt.eprintfln("spirv: %s", err)
		os.exit(1)
	}
}

Options :: struct {
	root:    string, // Borrowed: part of the arguments.
	check:   bool,
	rebuild: bool,
}

@(private)
parse_args :: proc(args: []string) -> (options: Options, ok: bool) {
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--check":
			options.check = true
		case "--rebuild":
			options.rebuild = true
		case "--root":
			i += 1
			if i == len(args) {
				return {}, false
			}
			options.root = args[i]
		case:
			return {}, false
		}
	}
	return options, options.root != ""
}

// The error lives in temp memory.
@(private)
run :: proc(options: Options) -> (err: Maybe(string)) {
	targets := pack_targets(context.allocator) or_return
	stale := make([dynamic]Pack_Target)
	for target in targets {
		reason, is_stale := pack_staleness(options.root, target).?
		if is_stale && options.check {
			fmt.eprintfln("%s %s", target.path, reason)
		}
		if is_stale || options.rebuild {
			append(&stale, target)
		}
	}
	missing := missing_tools()
	if options.check && !options.rebuild {
		if len(stale) > 0 {
			return fmt.tprintf("%d of %d packs are stale: run `mise run gen`", len(stale), len(targets))
		}
		fmt.printfln("%d packs match their programs", len(targets))
		return nil
	}
	if missing != "" {
		if options.check {
			fmt.printfln("skipped: the packs are not compiled, as this machine has no %s", missing)
			return nil
		}
		if len(stale) > 0 {
			return fmt.tprintf("%d packs have to be compiled, and this machine has no %s", len(stale), missing)
		}
	}
	differing := 0
	for target in stale {
		same := build_pack(options, target) or_return
		if !same {
			fmt.eprintfln("%s has other modules than its GLSL compiles to", target.path)
			differing += 1
		}
		free_all(context.temp_allocator)
	}
	if options.rebuild || !overlay_exists(options.root) {
		differing += build_overlay(options) or_return
	}
	if differing > 0 {
		return fmt.tprintf("%d files differ from what the tools make", differing)
	}
	fmt.printfln("%d packs, %d %s", len(targets), len(stale), "compiled and equal" if options.check else "compiled")
	return nil
}

// The tools that this machine lacks, joined, in temp memory.
@(private)
missing_tools :: proc() -> string {
	missing := make([dynamic]string, context.temp_allocator)
	for name in mln_glsl.TOOLS {
		if !mln_glsl.tool_runs(name) {
			append(&missing, name)
		}
	}
	return strings.join(missing[:], ", ", context.temp_allocator)
}

// Compiles the pack of `target` and writes it, or with `--check` tells whether
// the one checked in has the same modules. The error lives in temp memory.
@(private)
build_pack :: proc(options: Options, target: Pack_Target) -> (same: bool, err: Maybe(string)) {
	path := root_path(options.root, target.path)
	if options.check {
		checked_in, read_err := os.read_entire_file(path, context.temp_allocator)
		if read_err != nil {
			return false, nil
		}
		content := mln_glsl.pack_content(target.program, target.keys, context.temp_allocator) or_return
		return mln_glsl.pack_has_content(target.program, checked_in, content), nil
	}
	packed, pack_err := mln_glsl.pack(target.program, target.keys, context.temp_allocator)
	if text, failed := pack_err.?; failed {
		return false, fmt.tprintf("%s: %s", target.program.name, text)
	}
	if dir_err := os.make_directory_all(filepath.dir(path)); dir_err != nil && dir_err != .Exist {
		return false, fmt.tprintf("%s: %v", filepath.dir(path), dir_err)
	}
	if write_err := os.write_entire_file(path, packed); write_err != nil {
		return false, fmt.tprintf("%s: %v", path, write_err)
	}
	fmt.println("wrote", target.path)
	return true, nil
}

// `path` below `root`, in temp memory.
@(private)
root_path :: proc(root, path: string) -> string {
	return strings.concatenate({root, "/", path}, context.temp_allocator)
}
