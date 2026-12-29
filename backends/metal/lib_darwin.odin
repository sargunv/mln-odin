// Package mln_backends_metal is the Metal backend: `Metal_Gpu`, a
// `mln_gfx.Gpu`, with its MSL shaders and the targets the renderer draws
// frames into.
//
// A `Renderer_Backend` renders on a `Device`, into an `Offscreen_Target`, a
// `Surface_Target`, a `Borrowed_Target` or an `Exported_Target` built on it.
//
// Metal exists on Apple platforms only; elsewhere this package is empty.
package mln_backends_metal

import mln_gfx "mln:gfx"

// `MTLCreateSystemDefaultDevice` returns nil in a process that doesn't link
// CoreGraphics, such as a command-line tool.
@(require) foreign import core_graphics "system:CoreGraphics.framework"

// The log target of this package's events.
@(private)
LOG_TARGET_RENDER :: "mln_mtl::render"

// Frames drawn into textures of the library's and read back.
Offscreen_Target :: mln_gfx.Offscreen_Target
