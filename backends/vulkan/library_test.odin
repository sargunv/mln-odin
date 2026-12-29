#+test
package mln_backends_vulkan

import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"

@(test)
port__a_missing_library_is_unsupported :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := entry_load_first({"/nonexistent/libvulkan.so.1"})
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, mln_gfx.Error_Kind.Unsupported)
		testing.expect(t, strings.has_prefix(err.message, "No Vulkan library: "), err.message)
	}
}

@(test)
port__the_first_library_that_loads_serves :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, installed := entry_load()
	if !require_vulkan(t, installed) do return
	candidates := make([dynamic]string, context.temp_allocator)
	append(&candidates, "/nonexistent/libvulkan.so.1")
	append(&candidates, ..loader_candidates())
	append(&candidates, ..moltenvk_candidates())
	entry, err := entry_load_first(candidates[:])
	testing.expect_value(t, err, nil)
	testing.expect(t, entry.GetInstanceProcAddr != nil)
	testing.expect(t, entry.CreateInstance != nil)
	testing.expect(t, entry.EnumerateInstanceExtensionProperties != nil)
	testing.expect(t, entry.EnumerateInstanceLayerProperties != nil)
}
