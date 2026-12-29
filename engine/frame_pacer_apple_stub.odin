#+build !darwin
package mln_engine

import mln_style "mln:style"

// A view whose window's display a pacer follows; none on this platform.
@(private)
Display_Link_View :: struct {
	ns_view: rawptr, // Borrowed: valid during the call that makes the pacer.
}

// Fails: this platform's display has no frame pacer. Takes ownership of
// `vsyncs`.
@(private)
display_link_display_link_source_make :: proc(
	vsyncs: Vsyncs,
	limit: Maybe(Limit),
	view: Maybe(Display_Link_View),
) -> (
	source: ^Vsync_Source,
	err: mln_style.Error,
) {
	vsyncs := vsyncs
	vsyncs_destroy(&vsyncs)
	return nil, mln_style.error_unsupported("the platform's display has no frame pacer")
}
