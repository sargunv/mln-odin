#+build linux:android
#+test
#+private file
package mln_engine

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import "mln:sys/jni"

@(require_results)
response_text :: proc(t: ^testing.T, response: ^Response) -> string {
	data := response_data(response)
	if data == nil {
		testing.expect(t, false, response_error_ref(response).message)
		return ""
	}
	return string(data.bytes[:])
}

// `android_init` gives the file sources an app's assets, and the network
// controller its connectivity.
@(test)
port__storage__android__initialization_gives_the_apps_assets_and_connectivity :: proc(t: ^testing.T) {
	testkit.begin(t)
	name :: "mln_engine.port__storage__android__initialization_gives_the_apps_assets_and_connectivity"
	if !testkit.in_child_run_of(t, name) {
		return
	}
	context.allocator = support.process_allocator()
	// In the system's own package, whose assets every app has.
	asset :: "images/android-logo-mask.png"
	{
		response := app_asset_response(asset, nil)
		defer response_destroy(&response)
		if err := response_error_ref(&response); testing.expect(t, err != nil) {
			testing.expect_value(t, err.message, "the app's assets are unknown before Android initialization")
		}
	}

	env, attach_err := jni.begin()
	if !testing.expect_value(t, attach_err, nil) do return
	defer jni.end(env)
	// No `Context`.
	err := android_init(env, jni.new_string(env, "context") or_else nil)
	message := fmt.tprintf("%v", err)
	testing.expectf(
		t,
		strings.contains(message, "Android initialization failed: java.lang.NoSuchMethodError: "),
		"%s",
		message,
	)
	testing.expect(t, env->ExceptionCheck() == 0)

	context_, context_err := jni.shell_context(env)
	if !testing.expect(t, context_err == nil, jni.error_text(env, context_err)) do return
	for _ in 0 ..< 2 {
		err = android_init(env, context_)
		testing.expectf(t, err == nil, "%v", err)
	}

	{
		whole := app_asset_response(asset, nil)
		defer response_destroy(&whole)
		text := response_text(t, &whole)
		testing.expect(t, strings.has_prefix(text, "\x89PNG\r\n"))
		part := app_asset_response(asset, [2]u64{1, 3})
		defer response_destroy(&part)
		testing.expect_value(t, response_text(t, &part), "PNG")
		testing.expect_value(t, part.total_size, u64(len(text)))
		past := app_asset_response(asset, [2]u64{1 << 30, 1 << 31})
		defer response_destroy(&past)
		testing.expect(t, response_is_error(&past))
		none := app_asset_response("none.json", nil)
		defer response_destroy(&none)
		if none_err := response_error_ref(&none); testing.expect(t, none_err != nil) {
			testing.expect_value(t, none_err.reason, Reason.Not_Found)
			testing.expect_value(t, none_err.message, "Cannot find asset none.json")
		}
	}

	// The callback hears of the network that there is, or that there is none.
	Heard :: struct {
		using arc: support.Arc,
		calls:     int, // atomic
	}
	heard := support.arc_create(Heard{})
	defer support.arc_release(heard)
	monitor := network_monitor_start(
		support.arc_closure_create(support.arc_clone(heard), proc(env: rawptr, _status: Status, _path_changed: bool) {
				sync.atomic_add(&(^^Heard)(env)^.calls, 1)
			}, proc(env: ^^Heard) {support.arc_release(env^)}),
		context.allocator,
	)
	if !testing.expect(t, monitor != nil, "a monitor") do return
	platform_monitor_destroy(monitor)
	calls := sync.atomic_load(&heard.calls)
	testing.expect(t, calls > 0)
}
