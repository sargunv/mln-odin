#+build !windows
package mln_examples_desktop

import mln_engine "mln:engine"
import "mln:support"

// The controls' overlay off Windows, where there is no D3D12: no device reaches
// it, and it paints nothing.
//
// Takes ownership of `paint` (one strong reference).
@(private, require_results)
d3d12_overlay :: proc(paint: Shared_Paint, allocator := context.allocator) -> mln_engine.Surface_Overlay_D3d12 {
	support.arc_release(paint)
	return {}
}
