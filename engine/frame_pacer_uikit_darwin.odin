#+build darwin:ios
package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import mln_style "mln:style"
import "mln:support"
import CA "vendor:darwin/QuartzCore"
import UI "vendor:darwin/UIKit"

// iOS's display links, for frame_pacer_apple_darwin.odin.

// A display link, which only the link thread uses.
//
// The link's methods run only on the thread that makes it, until it hands the
// link to the link thread, and on the link thread after; other threads only
// retain and release it, which is thread-safe. Crosses threads.
@(private)
Display_Link_Link :: ^Display_Link_Link_Inner // Strong.

@(private)
Display_Link_Link_Inner :: struct {
	using arc: support.Arc,
	link:      ^CA.DisplayLink, // Strong (+1).
	mutex:     sync.Mutex,
	rate:      Display_Link_Rate_State, // guarded by mutex
}

@(private = "file")
display_link_link_inner_destroy :: proc(self: ^Display_Link_Link_Inner) {
	self.link->release()
	self.link = nil
}

// The link that `raw` is, at `limit`, which asks for the owner's range without
// one. Takes ownership of `raw` (+1); free the link with
// `display_link_link_destroy`.
@(private)
display_link_link_own :: proc(
	raw: ^CA.DisplayLink,
	limit: Maybe(Limit),
	owner: Display_Link_Owner,
) -> Display_Link_Link {
	link := support.arc_create(
		Display_Link_Link_Inner{link = raw, rate = display_link_rate_state_make(limit, owner.unlimited)},
		display_link_link_inner_destroy,
		support.process_allocator(),
	)
	display_link_link_set_limit(&link, limit)
	return link
}

// Another strong reference to the link; release it with
// `display_link_link_destroy`.
@(private)
display_link_link_clone :: proc(self: ^Display_Link_Link) -> Display_Link_Link {
	return support.arc_clone(self^)
}

// Releases the link, if there is one.
@(private)
display_link_link_destroy :: proc(self: ^Display_Link_Link) {
	support.arc_release(self^)
	self^ = nil
}

// Core Animation's link. Borrowed: valid while `self` is.
@(private)
display_link_link_raw :: proc(self: ^Display_Link_Link) -> ^CA.DisplayLink {
	return self^.link
}

// Lets a display with a variable refresh rate slow down to `limit`,
// or, without one, run at its own rate again. Runs on the link
// thread.
@(private)
display_link_link_set_limit :: proc(self: ^Display_Link_Link, limit: Maybe(Limit)) {
	range: CA.FrameRateRange
	{
		sync.guard(&self^.mutex)
		range = display_link_rate_state_set_limit(&self^.rate, limit)
	}
	self^.link->setPreferredFrameRateRange(range)
}

// Updates the screen's unlimited range after a display or system
// state change. Runs on the link thread.
@(private = "file")
display_link_link_set_unlimited :: proc(self: ^Display_Link_Link, unlimited: CA.FrameRateRange) {
	changed: Maybe(CA.FrameRateRange)
	{
		sync.guard(&self^.mutex)
		changed = display_link_rate_state_set_unlimited(&self^.rate, unlimited)
	}
	if range, ok := changed.?; ok {
		self^.link->setPreferredFrameRateRange(range)
	}
}

// Runs on the link thread.
@(private)
display_link_link_invalidate :: proc(self: ^Display_Link_Link) {
	{
		sync.guard(&self^.mutex)
		display_link_rate_state_invalidate(&self^.rate)
	}
	self^.link->invalidate()
}

// What makes a link: the screen of the view's window, or the main screen.
@(private)
Display_Link_Owner :: struct {
	screen:     ^UI.Screen, // Strong (+1); nil for the main screen.
	unlimited:  CA.FrameRateRange, // What a link asks for without a limit.
	// Whether the thread that makes the pacer makes the link, or the link
	// thread.
	links_here: bool,
}

// `main` says whether this is the main thread, which a view needs, and without
// which the range is the default one.
@(private)
display_link_owner_make :: proc(
	view: Maybe(Display_Link_View),
	main: bool,
) -> (
	owner: Display_Link_Owner,
	err: mln_style.Error,
) {
	owner.unlimited = CA.FrameRateRangeDefault
	view, has_view := view.?
	if !has_view {
		if main {
			if range, ok := display_link_screen_unlimited_range(UI.Screen.mainScreen()); ok {
				owner.unlimited = range
			}
		}
		return owner, nil
	}
	object := display_link_view_retain(view) or_return
	defer object->release()
	// nil for a view in no window.
	window := (^UI.View)(object)->window()
	if window == nil {
		return {}, mln_style.error_invalid_state("the frame pacer's view is in no window")
	}
	screen := window->screen()
	if screen == nil {
		return {}, mln_style.error_failed("the system has no display for the pacer to follow")
	}
	screen->retain()
	owner.screen = screen
	owner.unlimited, _ = display_link_screen_unlimited_range(screen)
	owner.links_here = true
	return owner, nil
}

@(private)
display_link_owner_destroy :: proc(self: ^Display_Link_Owner) {
	if self.screen != nil {
		self.screen->release()
	}
	self^ = {}
}

// A new display link that sends `selector` to `target`, or nil without a
// display. Runs on the main thread, or for the main screen, on any. The caller
// retains it.
@(private)
display_link_owner_link :: proc(
	self: Display_Link_Owner,
	target: ^NS.Object,
	selector: ^intrinsics.objc_selector,
) -> (
	link: ^CA.DisplayLink,
	err: mln_style.Error,
) {
	if self.screen != nil {
		return self.screen->displayLinkWithTarget(target, selector), nil
	}
	return CA.DisplayLink.displayLinkWithTarget(target, selector), nil
}

// The unlimited range for `screen`, or not ok without one. Runs on the main
// thread.
@(private = "file")
display_link_screen_unlimited_range :: proc(screen: ^UI.Screen) -> (range: CA.FrameRateRange, ok: bool) {
	if screen == nil {
		return {}, false
	}
	return display_link_range_for_rate(int(screen->maximumFramesPerSecond()), CA.FrameRateRangeDefault), true
}

// Watches the notifications that can change `UIScreen.maximumFramesPerSecond`
// (display mode, Low Power Mode, thermal throttling, and returning to the
// foreground), and updates the link's unlimited range from the main thread.
@(private)
Display_Link_Observers :: struct {
	screen: ^Display_Link_Observed_Screen, // Strong (+1).
}

// Starts observing screen and system rate changes for `link`. A pacer of the main
// screen that is made off the main thread, `main`, has that screen's rate read
// there as well.
@(private)
display_link_observers_make :: proc(
	thread_: ^Display_Link_Link_Thread,
	link: ^Display_Link_Link,
	owner: Display_Link_Owner,
	main: bool,
) -> Display_Link_Observers {
	screen := Display_Link_Observed_Screen.alloc()->init()
	observed := intrinsics.objc_ivar_get(screen)
	observed^ = {
		thread = thread_,
		link   = support.arc_downgrade(link^),
		main   = owner.screen == nil,
	}
	if owner.screen != nil {
		objc_initWeak(&observed.screen, owner.screen)
	}

	// Foundation requires reading `thermalState` before registering
	// for `NSProcessInfoThermalStateDidChangeNotification`.
	_ = NS.ProcessInfo.processInfo()->thermalState()

	center := NS.NotificationCenter.defaultCenter()
	// No sender filter is passed, so a disconnected external `UIScreen` can
	// deallocate safely; the callback reads through a weak reference.
	for name in ([?]^NS.String{UI.ScreenModeDidChangeNotification, NS.ProcessInfoPowerStateDidChangeNotification, NS.ProcessInfoThermalStateDidChangeNotification, UI.ApplicationDidBecomeActiveNotification}) {
		center->addObserver(screen, intrinsics.objc_find_selector("changed:"), name, nil)
	}
	if !main {
		display_link_observed_screen_changed(screen, nil)
	}
	return {screen}
}

@(private)
display_link_observers_destroy :: proc(self: ^Display_Link_Observers) {
	if self.screen == nil {
		return
	}
	NS.NotificationCenter.defaultCenter()->removeObserver_(self.screen)
	self.screen->release()
	self.screen = nil
}

// The instance variables of `Display_Link_Observed_Screen`.
@(private = "file")
Display_Link_Observed_Screen_Ivars :: struct {
	thread: ^Display_Link_Link_Thread, // Borrowed: valid for the rest of the process.
	link:   support.Weak(Display_Link_Link_Inner), // Weak.
	main:   bool, // Whether it is the main screen, and not `screen`.
	screen: rawptr, // Weak: the Objective-C runtime's, which only the main thread loads.
}

// The observer of a pacer's screen. NSObject has no subclassing requirements,
// and the class adds only its instance variables. Its methods run on whichever
// thread posts a notification, but for `refresh:`, which runs on the main
// thread. Crosses threads.
@(private = "file", objc_class = "MLNOdinFramePacerScreen", objc_superclass = NS.Object, objc_implement, objc_ivar = Display_Link_Observed_Screen_Ivars, objc_context_provider = display_link_observed_screen_context_provider)
Display_Link_Observed_Screen :: struct {
	using _: NS.Object,
}

@(private = "file")
display_link_observed_screen_context_provider :: proc "c" (_self: ^Display_Link_Observed_Screen) -> runtime.Context {
	return support.thread_context(support.process_allocator())
}

// The rate may have changed: has the main thread read it, which retains the
// observer until then.
@(private = "file", objc_type = Display_Link_Observed_Screen, objc_name = "changed", objc_selector = "changed:", objc_implement)
display_link_observed_screen_changed :: proc(self: ^Display_Link_Observed_Screen, _notification: ^NS.Notification) {
	self->performSelectorOnMainThread(intrinsics.objc_find_selector("refresh:"), nil, false)
}

// Reads the screen's maximum refresh rate and updates the link on its thread
// while the pacer still lives. Runs on the main thread.
@(private = "file", objc_type = Display_Link_Observed_Screen, objc_name = "refresh", objc_selector = "refresh:", objc_implement)
display_link_observed_screen_refresh :: proc(self: ^Display_Link_Observed_Screen, _argument: ^NS.Object) {
	support.autorelease_scope()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	observed := intrinsics.objc_ivar_get(self)
	link := support.weak_upgrade(observed.link)
	if link == nil {
		return
	}
	range: CA.FrameRateRange
	found: bool
	if observed.main {
		range, found = display_link_screen_unlimited_range(UI.Screen.mainScreen())
	} else if screen := (^UI.Screen)(objc_loadWeakRetained(&observed.screen)); screen != nil {
		range, found = display_link_screen_unlimited_range(screen)
		screen->release()
	}
	if !found {
		display_link_link_destroy(&link)
		return
	}
	Captured :: struct {
		link:  Display_Link_Link, // Owned.
		range: CA.FrameRateRange,
	}
	task := support.job_make(Captured{link, range}, proc(captured: ^Captured) {
			display_link_link_set_unlimited(&captured.link, captured.range)
		}, proc(captured: ^Captured) {display_link_link_destroy(&captured.link)}, support.process_allocator())
	display_link_link_thread_send(observed.thread, task)
}

// Destroys the instance variables, then runs the superclass' `dealloc`.
@(private = "file", objc_type = Display_Link_Observed_Screen, objc_name = "dealloc", objc_selector = "dealloc", objc_implement)
display_link_observed_screen_dealloc :: proc(self: ^Display_Link_Observed_Screen) {
	observed := intrinsics.objc_ivar_get(self)
	support.weak_release(&observed.link)
	objc_destroyWeak(&observed.screen)
	intrinsics.objc_super(self)->dealloc()
}

// The Objective-C runtime's weak-reference functions, which
// `core:sys/darwin/ObjectiveC` does not bind.
@(private = "file", default_calling_convention = "c")
foreign objc {
	objc_initWeak :: proc(location: ^rawptr, value: rawptr) -> rawptr ---
	objc_loadWeakRetained :: proc(location: ^rawptr) -> rawptr ---
	objc_destroyWeak :: proc(location: ^rawptr) ---
}

@(ignore_duplicates)
foreign import objc "system:objc"
