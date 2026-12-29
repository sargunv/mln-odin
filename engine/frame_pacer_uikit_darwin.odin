#+build darwin:ios
package mln_engine

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import mln_style "mln:style"
import CA "vendor:darwin/QuartzCore"
import UI "vendor:darwin/UIKit"

// iOS's display links, for frame_pacer_apple_darwin.odin.

// A new display link that sends `selector` to `target`: one of the screen that
// the view's window is on, or of the main screen. Runs on the main thread, or
// without a view, on any. With the default range it calls back at most 60 times a
// second on an iPhone, also on a faster screen. The caller retains it.
@(private)
display_link_make :: proc(
	target: ^NS.Object,
	selector: ^intrinsics.objc_selector,
	view: Maybe(Display_Link_View),
) -> (
	link: ^CA.DisplayLink,
	err: mln_style.Error,
) {
	view, has_view := view.?
	if !has_view {
		return CA.DisplayLink.displayLinkWithTarget(target, selector), nil
	}
	object := display_link_view_retain(view) or_return
	defer object->release()
	// nil for a view in no window.
	window := (^UI.View)(object)->window()
	if window == nil {
		return nil, mln_style.error_invalid_state("the frame pacer's view is in no window")
	}
	return window->screen()->displayLinkWithTarget(target, selector), nil
}
