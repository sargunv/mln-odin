#+test
#+private file
package mln_backends_gl

import "core:testing"

import "mln:support/testkit"

@(test)
gpu__storage_window_tests__detects_adreno_3xx_renderers_directly_and_under_angle :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, is_adreno_3xx("Adreno (TM) 308"))
	testing.expect(t, is_adreno_3xx("Adreno (TM) 330"))
	testing.expect(t, is_adreno_3xx("Adreno 306"))
	testing.expect(t, is_adreno_3xx("ANGLE (Qualcomm, Adreno (TM) 308, OpenGL ES 3.0 V@0502.0)"))
	testing.expect(t, !is_adreno_3xx("Adreno (TM) 619"))
	testing.expect(t, !is_adreno_3xx("ANGLE (Qualcomm, Adreno (TM) 830, OpenGL ES 3.2)"))
	testing.expect(t, !is_adreno_3xx("Adreno (TM) 3000"))
	testing.expect(t, !is_adreno_3xx("ANGLE (Apple, ANGLE Metal Renderer: Apple M5 Pro, Unspecified Version)"))
	testing.expect(t, !is_adreno_3xx("Apple M1, or similar"))
	testing.expect(t, !is_adreno_3xx("WebKit WebGL"))
}
