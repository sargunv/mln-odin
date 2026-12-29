#+build !windows
package mln_gfx

// Only Windows has NT handles to close.
@(private)
close_shared_handle :: proc(handle: Shared_Handle) {
}
