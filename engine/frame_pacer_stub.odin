#+build !darwin
#+build !linux:android
package mln_engine

import mln_style "mln:style"

// Fails: this platform's display has no frame pacer. Takes ownership of `vsyncs`.
@(private)
platform_vsync_source_create :: proc(
	vsyncs: Vsyncs,
	_: Maybe(Limit),
) -> (
	source: ^Vsync_Source,
	err: mln_style.Error,
) {
	vsyncs := vsyncs
	vsyncs_destroy(&vsyncs)
	return nil, mln_style.error_unsupported("the platform's display has no frame pacer")
}
