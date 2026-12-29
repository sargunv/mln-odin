package mln_third_party_raw_window_handle

import "core:strings"

// Raw display handle for Android.
Android_Display_Handle :: struct {}

android_display_handle_debug_format :: proc(b: ^strings.Builder, h: Android_Display_Handle) {
	strings.write_string(b, "AndroidDisplayHandle")
}

// An Android-based display handle. It borrows nothing.
DISPLAY_HANDLE_ANDROID :: Display_Handle {
	raw = Android_Display_Handle{},
}

// Raw window handle for Android NDK.
Android_Ndk_Window_Handle :: struct {
	// A pointer to an `ANativeWindow`.
	a_native_window: rawptr, // Borrowed: valid while the host keeps the window; never nil.
}

android_ndk_window_handle_debug_format :: proc(b: ^strings.Builder, h: Android_Ndk_Window_Handle) {
	strings.write_string(b, "AndroidNdkWindowHandle { a_native_window: ")
	write_debug_pointer(b, h.a_native_window)
	strings.write_string(b, " }")
}
