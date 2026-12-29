#+build !darwin
package mln_examples_desktop

import mln_engine "mln:engine"
import "mln:support"

// The controls' overlay off macOS, where the app has no backend: no device
// reaches it, and it paints nothing.
//
// Takes ownership of `paint` (one strong reference).
@(private, require_results)
metal_overlay :: proc(paint: Shared_Paint, allocator := context.allocator) -> mln_engine.Surface_Overlay_Metal {
	support.arc_release(paint)
	return {}
}
