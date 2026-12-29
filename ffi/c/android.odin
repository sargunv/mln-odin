package mln_ffi_c

@(require) import mln_gfx "mln:gfx" // system: Android
@(require) import "mln:support" // system: Android
@(require) import raw_window_handle "mln:third_party/raw_window_handle" // system: Android

// `platform/android.h`: the library's setup in an Android app, which it doesn't
// support, and the Android windows that window targets present to.

// Refuses null arguments, and fails as unsupported with any others.
@(private)
mln_android_init :: proc(jni_env: rawptr, context_: rawptr) -> Error {
	if jni_env == nil || context_ == nil {
		return error_invalid_argument("jni_env and context must not be null")
	}
	return error_make(.Unsupported, "Android initialization is not supported")
}

when ODIN_PLATFORM_SUBTARGET == .Android {
	foreign import android "system:android"

	@(default_calling_convention = "c", private = "file")
	foreign android {
		ANativeWindow_acquire :: proc(window: rawptr) ---
		ANativeWindow_release :: proc(window: rawptr) ---
	}

	// A reference of the session's own to a host's `ANativeWindow`, which keeps
	// the window alive until the session lets go of its target.
	//
	// Crosses threads: a window's references may be taken and released on any
	// thread, and the backends present to it from the session's.
	@(private = "file")
	Android_Window :: struct {
		using arc:  support.Arc,
		gfx_window: mln_gfx.Window, // The interface that the backends take.
		native:     rawptr, // Strong: the reference is this one's.
	}

	@(private = "file", rodata)
	android_window_vtable := mln_gfx.Window_VTable {
		window_handle  = android_window_window_handle,
		display_handle = android_window_display_handle,
	}

	// Takes a reference to `native`, a live `ANativeWindow`. Returns a strong
	// reference, in memory from `allocator`, which any thread may free to.
	@(private, require_results)
	android_window_create :: proc(native: rawptr, allocator := context.allocator) -> ^mln_gfx.Window {
		ANativeWindow_acquire(native)
		self := support.arc_create(Android_Window{native = native}, proc(self: ^Android_Window) {
				ANativeWindow_release(self.native)
			}, allocator)
		self.gfx_window = {
			owner  = &self.arc,
			vtable = &android_window_vtable,
		}
		return &self.gfx_window
	}

	@(private = "file")
	android_window_window_handle :: proc(
		h: ^raw_window_handle.Has_Window_Handle,
	) -> (
		handle: raw_window_handle.Window_Handle,
		err: raw_window_handle.Handle_Error,
	) {
		// The slot takes the `^Window` as its interface pointer (see
		// `mln_gfx.Window`).
		self := container_of((^mln_gfx.Window)(h), Android_Window, "gfx_window")
		return {raw = raw_window_handle.Android_Ndk_Window_Handle{a_native_window = self.native}}, .None
	}

	@(private = "file")
	android_window_display_handle :: proc(
		h: ^raw_window_handle.Has_Display_Handle,
	) -> (
		handle: raw_window_handle.Display_Handle,
		err: raw_window_handle.Handle_Error,
	) {
		return {raw = raw_window_handle.Android_Display_Handle{}}, .None
	}
}
