#+test
#+private file
package mln_ffi_c

@(require) import "core:strings" // system: Android
import "core:testing"
import "mln:support/testkit"
@(require) import "mln:sys/jni" // system: Android

@(test)
android__init_tests__android_initialization_needs_its_arguments_and_android :: proc(t: ^testing.T) {
	testkit.begin(t)
	byte_: u8
	sentinel := rawptr(&byte_)
	for arguments in ([?][2]rawptr{{nil, sentinel}, {sentinel, nil}}) {
		out := diagnostic()
		defer free(out)
		testing.expect_value(t, _export_mln_android_init(arguments[0], arguments[1], out), mln_status.INVALID_ARGUMENT)
		testing.expect_value(t, message(out), "jni_env and context must not be null")
	}
	// No platform but Android reads the pointers.
	when ODIN_PLATFORM_SUBTARGET != .Android {
		out := diagnostic()
		defer free(out)
		testing.expect_value(t, _export_mln_android_init(sentinel, sentinel, out), mln_status.UNSUPPORTED)
		testing.expect_value(t, message(out), "Android initialization is not supported")
	}
}

when ODIN_PLATFORM_SUBTARGET == .Android {
	@(test)
	port__android__initialization_takes_a_context :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.in_child_run_of(t, "mln_ffi_c.port__android__initialization_takes_a_context") {
			return
		}
		env, attach_err := jni.begin()
		if !testing.expect_value(t, attach_err, nil) do return
		defer jni.end(env)
		out := diagnostic()
		defer free(out)
		// No `Context`.
		text, _ := jni.new_string(env, "context")
		testing.expect_value(t, _export_mln_android_init(env, text, out), mln_status.NATIVE_ERROR)
		testing.expectf(t, strings.has_prefix(message(out), "Android initialization failed: "), "%s", message(out))

		context_, context_err := jni.shell_context(env)
		if !testing.expect(t, context_err == nil, jni.error_text(env, context_err)) do return
		for _ in 0 ..< 2 {
			testing.expect_value(t, _export_mln_android_init(env, context_, out), mln_status.OK)
		}
	}
}
