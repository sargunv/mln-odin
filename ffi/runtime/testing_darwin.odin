package mln_ffi_runtime

// feature: testing
@(require) import "core:time"
// feature: testing
@(require) import mln_engine "mln:engine"
// feature: testing
@(require) import mln_style "mln:style"

// Settings for tests that no host has a use for. They aren't API, and are built
// only with the `testing` feature.

when FEATURE_TESTING {
	// The display refreshes that a test gives the frame pacers of the
	// platform's display (`mln_engine.frame_pacer_create` and
	// `mln_engine.frame_pacer_for_view`) that its thread makes, in place of the
	// display, which calls back at no refresh while it sleeps. A refresh of the
	// display that comes first calls the waiters back as the test's would, so a
	// test that waits for its waiters' calls passes whether the display sleeps
	// or not. Tests that run at once on threads of one process refresh only
	// their own pacers.
	Display_Refreshes :: distinct mln_engine.Display_Link_Refreshes

	// Refreshes that answer the pacers that this thread makes, when they
	// schedule a refresh from now on.
	@(require_results)
	display_refreshes_make :: proc() -> Display_Refreshes {
		return Display_Refreshes(mln_engine.display_link_refreshes_make())
	}

	// Waits until one of this thread's pacers schedules a refresh since the
	// last one, then refreshes each of their display links that waits for one
	// at `time_` on its thread, as the display would.
	//
	// Fails when the display links' thread can't start.
	display_refreshes_refresh_when_scheduled :: proc(
		self: ^Display_Refreshes,
		time_: time.Duration,
	) -> (
		err: mln_style.Error,
	) {
		return mln_engine.display_link_refreshes_refresh_when_scheduled(
			(^mln_engine.Display_Link_Refreshes)(self),
			time_,
		)
	}
}
