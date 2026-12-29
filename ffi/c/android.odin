package mln_ffi_c

@(require) import "core:strings" // system: Android
@(require) import "core:sys/android" // system: Android

@(require) import mln_engine "mln:engine" // system: Android
@(require) import mln_gfx "mln:gfx" // system: Android
@(require) import "mln:support" // system: Android
@(require) import raw_window_handle "mln:third_party/raw_window_handle" // system: Android

// `platform/android.h`: the library's setup in an Android app, the Android
// windows that window targets present to, and Android's log.

// What the library needs of the app is the Java VM, whose `HttpURLConnection`
// fetches HTTP(S) and whose `android.icu` formats numbers and compares strings for
// the locale-sensitive expressions, the context's assets, which `asset://` URLs
// load when the runtime has no asset path, its connectivity, and the app's
// languages, which the system fonts are looked up for.
//
// Refuses null arguments, and on other systems fails as unsupported with any
// others.
@(private)
mln_android_init :: proc(jni_env: rawptr, context_: rawptr) -> Error {
	if jni_env == nil || context_ == nil {
		return error_invalid_argument("jni_env and context must not be null")
	}
	when ODIN_PLATFORM_SUBTARGET == .Android {
		when mln_engine.FEATURE_SYSTEM_FONTS {
			mln_engine.system_fonts_android_init(jni_env)
		}
		return error_from_error(mln_engine.android_init(jni_env, context_))
	} else {
		return error_make(.Unsupported, "Android initialization is not supported")
	}
}

when ODIN_PLATFORM_SUBTARGET == .Android {
	// Writes a line to Android's log (logcat), under the library's tag.
	@(private)
	android_log_write :: proc(level: support.Level, line: string) {
		priority: android.android_LogPriority
		switch level {
		case .Error:
			priority = .ERROR
		case .Warn:
			priority = .WARN
		case .Info:
			priority = .INFO
		case .Debug, .Trace:
			priority = .DEBUG
		}
		android.__android_log_write(priority, "mln", strings.clone_to_cstring(line, context.temp_allocator))
	}

	foreign import libandroid "system:android"

	@(default_calling_convention = "c", private = "file")
	foreign libandroid {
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
