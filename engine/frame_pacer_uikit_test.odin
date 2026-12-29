#+build darwin:ios
#+test
#+private file
package mln_engine

import "base:intrinsics"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import CA "vendor:darwin/QuartzCore"
import UI "vendor:darwin/UIKit"

// A pacer for a view calls back at the refreshes of the display that the view's
// window is on, from the display itself, with and without a limit.
@(test)
port__frame_pacer__a_ui_views_pacer_follows_its_display :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What the waiter holds outlives the test's allocator.
	context.allocator = support.process_allocator()
	for limit in ([]Maybe(Limit){nil, limit_make(30)}) {
		Made :: struct {
			limit: Maybe(Limit),
			pacer: ^Frame_Pacer, // Strong.
		}
		made := Made {
			limit = limit,
		}
		in_app := testkit.with_app_view(t, &made, proc(t: ^testing.T, view: rawptr, made: ^Made) {
			err: mln_style.Error
			made.pacer, err = frame_pacer_for_view(view, made.limit)
			testing.expect(t, err == nil)
		})
		if !in_app || made.pacer == nil do return
		defer support.arc_release(made.pacer)
		sender, called := support.channel_make(time.Duration)
		defer support.receiver_destroy(&called)
		waiter := refresh_waiter_from_closure(support.closure_create(sender, proc(env: rawptr, time_: time.Duration) {
					_ = support.sender_send((^support.Sender(time.Duration))(env)^, time_)
				}, support.sender_destroy))
		defer refresh_waiter_release(waiter)
		last: time.Duration
		for _ in 0 ..< 3 {
			frame_pacer_request(made.pacer, waiter)
			time_, ok := support.receiver_recv(called)
			if !testing.expect(t, ok, "the display link calls back") do return
			if limit != nil && last != 0 {
				testing.expectf(t, time_ - last > 25 * time.Millisecond, "%v after %v", time_, last)
			}
			testing.expectf(t, time_ > last, "%v after %v", time_, last)
			last = time_
		}
	}
}

// A view that is in no window has no display to follow.
@(test)
port__frame_pacer__a_ui_view_in_no_window_makes_no_pacer :: proc(t: ^testing.T) {
	testkit.begin(t)
	nothing: struct{}
	testkit.with_app_view(t, &nothing, proc(t: ^testing.T, view: rawptr, _: ^struct{}) {
		(^UI.View)(view)->removeFromSuperview()
		pacer, err := frame_pacer_for_view(view, nil)
		defer support.arc_release(pacer)
		if testing.expect(t, pacer == nil && err != nil) {
			testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_State)
		}
	})
}

// Without a limit a link asks for its screen's highest rate, read again when the
// screen's mode or the system's state may have changed it, or the app comes to
// the foreground. Another notification, or one after the observers are destroyed,
// changes nothing.
@(test)
port__frame_pacer__the_links_range_follows_its_screen :: proc(t: ^testing.T) {
	testkit.begin(t)
	nothing: struct{}
	testkit.with_app_view(
		t,
		&nothing,
		proc(t: ^testing.T, view: rawptr, _: ^struct{}) {
			support.autorelease_scope()
			// The link's range without a limit, read on the link thread after the main
			// thread's run loop ran what a notification left it.
			unlimited :: proc(link: Display_Link_Link) -> CA.FrameRateRange {
				CF.RunLoopRunInMode(CF.kRunLoopDefaultMode, 0.01, false)
				thread_, _ := display_link_link_thread_get()
				task := support.task_make(link, proc(link: ^Display_Link_Link, range: ^CA.FrameRateRange) {
						range^ = link^.rate.unlimited
					}, proc(link: ^Display_Link_Link) {}, support.process_allocator())
				return display_link_link_thread_call(thread_, task)
			}
			default := CA.FrameRateRangeDefault
			screens := display_link_range_for_rate(
				int((^UI.View)(view)->window()->screen()->maximumFramesPerSecond()),
				default,
			)
			testing.expect(t, screens != default)

			owner, owner_err := display_link_owner_make(Display_Link_View{view}, true)
			if !testing.expect(t, owner_err == nil) do return
			defer display_link_owner_destroy(&owner)
			testing.expect_value(t, owner.unlimited, screens)
			thread_, thread_err := display_link_link_thread_get()
			if !testing.expect(t, thread_err == nil) do return
			target := NS.Object.alloc()->init()
			defer target->release()
			raw, link_err := display_link_owner_link(owner, target, intrinsics.objc_find_selector("description"))
			if !testing.expect(t, link_err == nil && raw != nil) do return
			raw->retain()
			owner.unlimited = default
			link := display_link_link_own(raw, nil, owner)
			defer display_link_link_destroy(&link)
			defer display_link_link_invalidate(&link)

			observers := display_link_observers_make(thread_, &link, owner, true)
			center := NS.NotificationCenter.defaultCenter()
			center->postNotificationName(NS.AT("MLNOdinNoChange"), nil)
			testing.expect_value(t, unlimited(link), default)
			for name in ([?]^NS.String{UI.ScreenModeDidChangeNotification, NS.ProcessInfoPowerStateDidChangeNotification, NS.ProcessInfoThermalStateDidChangeNotification, UI.ApplicationDidBecomeActiveNotification}) {
				link.rate.unlimited = default
				center->postNotificationName(name, nil)
				for unlimited(link) != screens {}
				testing.expect_value(t, link.link->preferredFrameRateRange(), screens)
			}
			link.rate.unlimited = default
			display_link_observers_destroy(&observers)
			center->postNotificationName(UI.ApplicationDidBecomeActiveNotification, nil)
			testing.expect_value(t, unlimited(link), default)
		},
	)
}
