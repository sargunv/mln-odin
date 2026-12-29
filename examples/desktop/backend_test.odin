#+test
#+private file
package mln_examples_desktop

import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__backend__the_command_line_names_each_backend :: proc(t: ^testing.T) {
	testkit.begin(t)
	kinds := KIND_ALL
	names := strings.split(KIND_NAMES, ", ", context.temp_allocator)
	testing.expect_value(t, len(names), len(kinds))
	for name, i in names {
		kind, err := kind_parse(name)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, kind, kinds[i])
		testing.expect_value(t, kind_next(kind), kinds[(i + 1) % len(kinds)])
	}
	testing.expect_value(t, kind_name(.Metal), "Metal")
	testing.expect_value(t, kind_name(.Vulkan), "Vulkan")
	testing.expect_value(t, kind_name(.Open_Gl), "OpenGL ES")
	testing.expect_value(t, kind_name(.D3d12), "D3D12")
	_, err := kind_parse("Metal")
	testing.expect_value(t, err, "Unknown backend 'Metal' (available: " + KIND_NAMES + ")")
}
