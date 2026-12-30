#+test
#+private file
package mln_backends_gl

import "core:testing"

import mln_gfx "mln:gfx"
import "mln:support/testkit"

@(test)
gpu__storage_window_tests__guaranteed_webgl2_renderable_excludes_float_and_bgra_formats :: proc(t: ^testing.T) {
	testkit.begin(t)
	Format :: mln_gfx.Texture_Format
	for format in ([?]Format{.Rgba8_Unorm, .R8_Unorm, .Depth24_Plus_Stencil8, .Depth32_Float}) {
		testing.expect(t, webgl2_renders_into(format))
	}
	for format in ([?]Format{.R16_Float, .Rgba16_Float, .Rgba32_Float, .Bgra8_Unorm}) {
		testing.expect(t, !webgl2_renders_into(format))
	}
}
