#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"

// A granularity past what 16-bit indexes can address is capped to the
// largest that fits.
@(test)
render__globe__tile_mesh__tests__granularity_past_the_index_limit_is_capped :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertex_count :: proc(options: Tile_Mesh_Options) -> int {
		mesh := create_tile_mesh(options)
		defer tile_mesh_destroy(&mesh)
		return len(mesh.vertices)
	}
	plain :: proc(granularity: u32) -> Tile_Mesh_Options {
		options := tile_mesh_options_default()
		options.granularity = granularity
		return options
	}
	bordered :: proc(granularity: u32) -> Tile_Mesh_Options {
		options := tile_mesh_options_default()
		options.granularity = granularity
		options.generate_borders = true
		return options
	}
	testing.expect_value(t, vertex_count(plain(255)), 256 * 256)
	for granularity in ([3]u32{256, 50_000, max(u32)}) {
		testing.expect_value(t, vertex_count(plain(granularity)), 256 * 256)
		testing.expect_value(t, vertex_count(bordered(granularity)), 256 * 256)
	}
}

// The plain tile quad.
tile_mesh_options_default :: proc() -> Tile_Mesh_Options {
	return {granularity = 1, generate_borders = false, extend_to_north_pole = false, extend_to_south_pole = false}
}
