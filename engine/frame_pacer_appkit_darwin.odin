#+build darwin:default
package mln_engine

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import mln_style "mln:style"
import AK "vendor:darwin/AppKit"
import CA "vendor:darwin/QuartzCore"

// macOS's display links, for frame_pacer_apple_darwin.odin.

// What makes the link: the view, whose link follows its window between
// displays, or the main `NSScreen`. Runs on the main thread, or without
// a view, on any. Returns a +1 object: the caller releases it.
@(private = "file")
display_link_link_owner :: proc(view: Maybe(Display_Link_View)) -> (owner: ^NS.Object, err: mln_style.Error) {
	if view, ok := view.?; ok {
		return display_link_view_retain(view)
	}
	NO_DISPLAY :: "the system has no display for the pacer to follow"
	// An array of screens, or nil without a window server.
	screens := AK.Screen.screens()
	if screens == nil {
		return nil, mln_style.error_failed(NO_DISPLAY)
	}
	// The main display, or nil.
	screen := (^NS.Object)(screens->firstObject())
	if screen == nil {
		return nil, mln_style.error_failed(NO_DISPLAY)
	}
	screen->retain()
	return screen, nil
}

// A new display link that sends `selector` to `target`, or nil without a display.
// It calls back at its display's highest rate with the default range, and follows
// the view's window to a display with another. The caller retains it.
@(private)
display_link_make :: proc(
	target: ^NS.Object,
	selector: ^intrinsics.objc_selector,
	view: Maybe(Display_Link_View),
) -> (
	link: ^CA.DisplayLink,
	err: mln_style.Error,
) {
	owner := display_link_link_owner(view) or_return
	defer owner->release()
	// macOS 14 added the method to NSView and NSScreen.
	if !owner->respondsToSelector(intrinsics.objc_find_selector("displayLinkWithTarget:selector:")) {
		return nil, mln_style.error_unsupported("the frame pacer needs macOS 14 or later")
	}
	// The owner is an NSView or an NSScreen, whose methods of this name have
	// one signature.
	return (^AK.Screen)(owner)->displayLinkWithTarget(target, selector), nil
}
