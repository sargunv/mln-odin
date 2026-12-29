package mln_backends_d3d12

import mln_gfx "mln:gfx"

// The log target of this package's events.
@(private)
LOG_TARGET_RENDER :: "mln_d3d12::render"

// Frames drawn into textures of the library's and read back.
Offscreen_Target :: mln_gfx.Offscreen_Target
