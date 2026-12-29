#+build darwin:ios
package mln_support_testkit

import "base:runtime"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import UI "vendor:darwin/UIKit"

// The app that a test of UIKit runs in: tools/ios_test_host, whose window is empty.

// Calls `body` on the main thread with `data` and a new `UIView` in the app's
// window, which is there during the call, and waits for it. Where the test runs as a
// program and not in an app (`build.sh test --ios-app`), it calls nothing and
// returns false, and the test runner counts the test as skipped. Not for the main
// thread.
with_app_view :: proc(
	t: ^testing.T,
	data: ^$D,
	body: proc(t: ^testing.T, view: rawptr, data: ^D),
	loc := #caller_location,
) -> bool {
	Call :: struct {
		t:        ^testing.T,
		data:     ^D,
		body:     proc(t: ^testing.T, view: rawptr, data: ^D),
		context_: runtime.Context,
	}
	// A program has no bundle identifier, and its main thread runs no queue.
	in_app := NS.Bundle.mainBundle()->bundleIdentifier() != nil
	if !require_service(t, in_app, "an app's window (test --ios-app)", loc) {
		return false
	}
	call := Call{t, data, body, context}
	CF.dispatch_sync_f(&_dispatch_main_q, &call, proc "c" (env: rawptr) {
		call := (^Call)(env)
		context = call.context_
		app := UI.Application.sharedApplication()
		window := (^UI.WindowScene)(app->connectedScenes()->anyObject())->keyWindow()
		view := (^UI.View)(UI.View.alloc()->initWithFrame({size = {width = 32, height = 16}}))
		defer view->release()
		window->addSubview(view)
		defer view->removeFromSuperview()
		call.body(call.t, view, call.data)
	})
	return true
}

@(ignore_duplicates)
foreign import system "system:System"

@(private = "file")
foreign system {
	_dispatch_main_q: CF.dispatch_queue_s
}
