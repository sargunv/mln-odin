#+build linux:android
#+test
#+private file
package mln_engine

import "core:testing"

import "mln:support"
import "mln:support/testkit"
import "mln:sys/jni"

// Verifies on ART that the compiled bridge loads through
// `InMemoryDexClassLoader`, binds its native methods, and routes `onAvailable`
// and `onLost` to the callback.
@(test)
storage__network_monitor__android__tests__dex_bridge_loads_and_invokes_native_callbacks_on_art :: proc(t: ^testing.T) {
	testkit.begin(t)
	events := make([dynamic]Status, support.process_allocator())
	defer delete(events)
	id, entry := android_monitor_register(
		support.arc_closure_create(&events, proc(env: rawptr, status: Status, _path_changed: bool) {
				append((^^[dynamic]Status)(env)^, status)
			}, support.process_allocator()),
	)
	defer support.arc_release(entry)
	{
		env, err := jni.begin()
		if !testing.expect_value(t, err, nil) do return
		defer jni.end(env)
		invoke :: proc(env: jni.Env, id: i64) -> jni.Error {
			loader := jni.call_static(
				env,
				"java/lang/ClassLoader",
				"getSystemClassLoader",
				"()Ljava/lang/ClassLoader;",
			) or_return
			class := android_monitor_bridge_class(env, loader)
			if class == nil {
				return .Null
			}
			instance := jni.new_object_of_class(env, class, "(J)V", {j = id}) or_return
			jni.call_void(env, instance, "onAvailable", "(Landroid/net/Network;)V", {l = nil}) or_return
			jni.call_void(env, instance, "onLost", "(Landroid/net/Network;)V", {l = nil}) or_return
			android_monitor_unregister(id)
			// Nobody hears of this one.
			return jni.call_void(env, instance, "onAvailable", "(Landroid/net/Network;)V", {l = nil})
		}
		if invoke_err := invoke(env, id); invoke_err != nil {
			testing.fail_now(t, jni.error_text(env, invoke_err))
		}
	}
	if testing.expect_value(t, len(events), 2) {
		testing.expect_value(t, events[0], Status.Online)
		testing.expect_value(t, events[1], Status.Offline)
	}
}

// The process of the tests is no app.
@(test)
port__storage__network_monitor__android__without_a_context_nothing_is_monitored :: proc(t: ^testing.T) {
	testkit.begin(t)
	callback := support.arc_closure_from_proc(proc(_env: rawptr, _status: Status, _path_changed: bool) {})
	testing.expect(t, network_monitor_start(callback, context.allocator) == nil)
}
