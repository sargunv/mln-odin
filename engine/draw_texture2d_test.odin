#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"

@(test)
draw__texture2d__tests__bytes_u64_avoids_32_bit_overflow_for_large_textures :: proc(t: ^testing.T) {
	testkit.begin(t)
	FOUR_GIB :: 4 * 1024 * 1024 * 1024
	rgba8 := Texture2_D {
		size   = {32768, 32768},
		format = .Rgba8_Unorm,
	}
	testing.expect_value(t, texture2_d_bytes(&rgba8), FOUR_GIB)
	rgba32f := Texture2_D {
		size   = {16384, 16384},
		format = .Rgba32_Float,
	}
	testing.expect_value(t, texture2_d_bytes(&rgba32f), FOUR_GIB)
	mipmapped := Texture2_D {
		size      = {32768, 32768},
		format    = .Rgba8_Unorm,
		mipmapped = true,
	}
	testing.expect_value(t, texture2_d_bytes(&mipmapped), FOUR_GIB + FOUR_GIB / 3)
	largest := Texture2_D {
		size   = {max(u32), max(u32)},
		format = .Rgba32_Float,
	}
	testing.expect_value(t, texture2_d_bytes(&largest), max(int))
}
