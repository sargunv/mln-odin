// Package mln_gfx is the backend-independent graphics layer: the `Gpu`
// interface that a backend implements, and the renderer data drawn through
// it. `mln_backends_metal` implements it on Metal.
//
// A backend's `Renderer_Backend` owns its `Gpu` and lends it, to the
// renderer and to the `Frame_Target` that the renderer draws into; the `Gpu`
// owns the renderer's buffers, textures and the groups of buffers its
// draws bind, which the renderer keeps in `mln_engine`. The targets that
// draw into rings of the host's textures, or of images they export, are
// generic over each backend's part (`Borrowed_Target`, `Exported_Target`).
// What a shader program reads, and the text it compiles from, is a
// `Program`; the renderer declares the programs.
//
// gfx logs devices, frames and presenting through `support.log_event` under
// the target `mln_gfx::render`, and a backend under one of its own, such as
// `mln_mtl::render`.
package mln_gfx

@(private)
LOG_TARGET_RENDER :: "mln_gfx::render"
