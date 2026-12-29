package mln_tools_spirv

// The modules of the desktop example's overlay, which draws with Vulkan itself.
// Each is a file of its own, which the example passes to the driver as it is.

import "core:fmt"
import "core:os"
import "core:slice"
import mln_glsl "mln:backends/glsl"

OVERLAY_SOURCES :: "upstream/examples/desktop/src"
OVERLAY_MODULES :: "examples/desktop"
OVERLAY_STAGES :: [2]string{"overlay.vert", "overlay.frag"}

@(private)
overlay_exists :: proc(root: string) -> bool {
	for name in OVERLAY_STAGES {
		if !os.is_file(root_path(root, fmt.tprintf("%s/%s.spv", OVERLAY_MODULES, name))) {
			return false
		}
	}
	return true
}

// Compiles the overlay's modules and writes them, or with `--check` counts those
// that differ. The error lives in temp memory.
@(private)
build_overlay :: proc(options: Options) -> (differing: int, err: Maybe(string)) {
	for name in OVERLAY_STAGES {
		input := root_path(options.root, fmt.tprintf("%s/%s", OVERLAY_SOURCES, name))
		module := mln_glsl.compile_file(input, context.temp_allocator) or_return
		path := fmt.tprintf("%s/%s.spv", OVERLAY_MODULES, name)
		output := root_path(options.root, path)
		if options.check {
			checked_in, _ := os.read_entire_file(output, context.temp_allocator)
			if !slice.equal(checked_in, module) {
				fmt.eprintfln("%s differs from what its GLSL compiles to", path)
				differing += 1
			}
			continue
		}
		if write_err := os.write_entire_file(output, module); write_err != nil {
			return differing, fmt.tprintf("%s: %v", output, write_err)
		}
		fmt.println("wrote", path)
	}
	return differing, nil
}
