#+build darwin:default
package mln_engine

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import mln_style "mln:style"
import AK "vendor:darwin/AppKit"
import CA "vendor:darwin/QuartzCore"

// macOS's display links, for frame_pacer_apple_darwin.odin.

// A display link, which only the link thread uses.
//
// The link's methods run only on the thread that makes it, until it hands the
// link to the link thread, and on the link thread after; other threads only
// retain and release it, which is thread-safe. Crosses threads.
@(private)
Display_Link_Link :: ^CA.DisplayLink // Strong (+1).

// The link that `raw` is, at `limit`. Takes ownership of `raw` (+1); free the link
// with `display_link_link_destroy`.
@(private)
display_link_link_own :: proc(
	raw: ^CA.DisplayLink,
	limit: Maybe(Limit),
	_owner: Display_Link_Owner,
) -> Display_Link_Link {
	link := raw
	if limit != nil {
		display_link_link_set_limit(&link, limit)
	}
	return link
}

// Another strong reference to the link; release it with
// `display_link_link_destroy`.
@(private)
display_link_link_clone :: proc(self: ^Display_Link_Link) -> Display_Link_Link {
	self^->retain()
	return self^
}

// Releases the link, if there is one.
@(private)
display_link_link_destroy :: proc(self: ^Display_Link_Link) {
	if self^ == nil {
		return
	}
	self^->release()
	self^ = nil
}

// Core Animation's link. Borrowed: valid while `self` is.
@(private)
display_link_link_raw :: proc(self: ^Display_Link_Link) -> ^CA.DisplayLink {
	return self^
}

// Lets a display with a variable refresh rate slow down to `limit`,
// or, without one, run at its own rate again. Runs on the link
// thread.
@(private)
display_link_link_set_limit :: proc(self: ^Display_Link_Link, limit: Maybe(Limit)) {
	range := CA.FrameRateRangeDefault
	if limit, ok := limit.?; ok {
		range = display_link_limit_range(limit)
	}
	self^->setPreferredFrameRateRange(range)
}

// Runs on the link thread.
@(private)
display_link_link_invalidate :: proc(self: ^Display_Link_Link) {
	self^->invalidate()
}

// What makes a link: the view, whose link follows its window between
// displays, or the main `NSScreen`.
@(private)
Display_Link_Owner :: struct {
	view:       Maybe(Display_Link_View), // Borrowed: valid during the call that makes the pacer.
	// Whether the thread that makes the pacer makes the link, or the link
	// thread.
	links_here: bool,
}

// `main` says whether this is the main thread.
@(private)
display_link_owner_make :: proc(
	view: Maybe(Display_Link_View),
	main: bool,
) -> (
	owner: Display_Link_Owner,
	err: mln_style.Error,
) {
	return {view = view, links_here = view != nil || main}, nil
}

@(private)
display_link_owner_destroy :: proc(self: ^Display_Link_Owner) {
	self^ = {}
}

// A new display link that sends `selector` to `target`, or nil without a display.
// It calls back at its display's highest rate with the default range, and follows
// the view's window to a display with another. Runs on the main thread, or
// without a view, on any. The caller retains it.
@(private)
display_link_owner_link :: proc(
	self: Display_Link_Owner,
	target: ^NS.Object,
	selector: ^intrinsics.objc_selector,
) -> (
	link: ^CA.DisplayLink,
	err: mln_style.Error,
) {
	object := display_link_owner_object(self) or_return
	defer object->release()
	// macOS 14 added the method to NSView and NSScreen.
	if !object->respondsToSelector(intrinsics.objc_find_selector("displayLinkWithTarget:selector:")) {
		return nil, mln_style.error_unsupported("the frame pacer needs macOS 14 or later")
	}
	// The object is an NSView or an NSScreen, whose methods of this name have
	// one signature.
	return (^AK.Screen)(object)->displayLinkWithTarget(target, selector), nil
}

// The view or the screen, retained (+1): the caller releases it.
@(private = "file")
display_link_owner_object :: proc(self: Display_Link_Owner) -> (object: ^NS.Object, err: mln_style.Error) {
	if view, ok := self.view.?; ok {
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

// What a pacer watches while it lives: nothing, since the link follows its
// display by itself.
@(private)
Display_Link_Observers :: struct {}

@(private)
display_link_observers_make :: proc(
	_thread: ^Display_Link_Link_Thread,
	_link: ^Display_Link_Link,
	_owner: Display_Link_Owner,
	_main: bool,
) -> Display_Link_Observers {
	return {}
}

@(private)
display_link_observers_destroy :: proc(self: ^Display_Link_Observers) {
	self^ = {}
}
