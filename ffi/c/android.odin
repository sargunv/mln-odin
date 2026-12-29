package mln_ffi_c

// `platform/android.h`: the library's setup in an Android app, which it doesn't
// support.

// Refuses null arguments, and fails as unsupported with any others.
@(private)
mln_android_init :: proc(jni_env: rawptr, context_: rawptr) -> Error {
	if jni_env == nil || context_ == nil {
		return error_invalid_argument("jni_env and context must not be null")
	}
	return error_make(.Unsupported, "Android initialization is not supported")
}
