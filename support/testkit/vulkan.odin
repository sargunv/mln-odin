package mln_support_testkit

import "core:log"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

// What the tests that draw with Vulkan need of the machine.

// Homebrew's MoltenVK, whose manifest its loader doesn't find by itself. Only the
// loader has the validation layer, so the tests point it there.
@(private = "file")
MOLTENVK_MANIFEST :: "/opt/homebrew/opt/molten-vk/etc/vulkan/icd.d/MoltenVK_icd.json"

// Homebrew's validation layer, whose manifest names a library that the system
// doesn't look for in Homebrew's directory.
@(private = "file")
VALIDATION_MANIFEST :: "/opt/homebrew/share/vulkan/explicit_layer.d/VkLayer_khronos_validation.json"
@(private = "file")
VALIDATION_LIBRARY :: "libVkLayer_khronos_validation.dylib"

// Has the Vulkan loader find Homebrew's driver and validation layer, where they are
// installed and the environment names no others. `make_instance` makes the process's
// instance, which is when the loader reads the layer's manifest: a copy that names the
// layer's library by its path, gone afterwards. Without a layer it isn't called.
vulkan_environment :: proc(make_instance: proc()) {
	if _, set := os.lookup_env("VK_DRIVER_FILES", context.temp_allocator); !set && os.exists(MOLTENVK_MANIFEST) {
		_ = os.set_env("VK_DRIVER_FILES", MOLTENVK_MANIFEST)
	}
	manifest, read_err := os.read_entire_file(VALIDATION_MANIFEST, context.temp_allocator)
	if _, set := os.lookup_env("VK_LAYER_PATH", context.temp_allocator); set || read_err != nil {
		return
	}
	directory, err := temp_dir_make(context.temp_allocator)
	if err != nil do return
	defer temp_dir_destroy(&directory)
	by_path, _ := strings.replace_all(
		string(manifest),
		`"` + VALIDATION_LIBRARY,
		`"/opt/homebrew/lib/` + VALIDATION_LIBRARY,
		context.temp_allocator,
	)
	path, join_err := filepath.join({directory.path, "validation.json"}, context.temp_allocator)
	if join_err != nil || os.write_entire_file(path, by_path) != nil do return
	_ = os.set_env("VK_LAYER_PATH", directory.path)
	defer os.unset_env("VK_LAYER_PATH")
	make_instance()
}

// Whether a test goes on after no Vulkan device was made, which is never: it logs why
// and the test ends early and passes where the machine has none (`missing`), and
// fails otherwise, and when `MLN_RENDER_BACKEND` asks for `vulkan`.
require_vulkan :: proc(t: ^testing.T, missing: bool, reason: string, loc := #caller_location) -> bool {
	backend := os.get_env("MLN_RENDER_BACKEND", context.temp_allocator)
	if missing && !strings.equal_fold(backend, "vulkan") {
		log.infof("skipped: %s", reason, location = loc)
	} else {
		testing.expectf(t, false, "Vulkan device: %s", reason, loc = loc)
	}
	return false
}
