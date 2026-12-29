package mln_third_party_raw_window_handle

import "core:strings"

// [OpenHarmony] OS Window Handles
//
// ## Background
//
// Applications on [OpenHarmony] use [ArkUI] for defining their UI. Applications can use an
// [XComponent] to render using native code via EGL.
// Native code will receive a callback `OnSurfaceCreatedCB(OH_NativeXComponent *component, void *window)`
// when the `XComponent` is created. The window argument has the type [`OHNativeWindow`] / `EGLNativeWindowType`.
// The window can then be used to create a surface with
// `eglCreateWindowSurface(eglDisplay_, eglConfig_, window, NULL)`
//
// [OpenHarmony]: https://gitee.com/openharmony/docs/blob/master/en/OpenHarmony-Overview.md
// [ArkUI]: https://gitee.com/openharmony/docs/blob/master/en/application-dev/ui/arkui-overview.md
// [XComponent]: https://gitee.com/openharmony/docs/blob/master/en/application-dev/ui/arkts-common-components-xcomponent.md
// [`OHNativeWindow`]: https://gitee.com/openharmony/docs/blob/master/en/application-dev/reference/apis-arkgraphics2d/_native_window.md

// Raw display handle for OpenHarmony.
Ohos_Display_Handle :: struct {}

ohos_display_handle_debug_format :: proc(b: ^strings.Builder, h: Ohos_Display_Handle) {
	strings.write_string(b, "OhosDisplayHandle")
}

// An OpenHarmony-based display handle. It borrows nothing.
DISPLAY_HANDLE_OHOS :: Display_Handle {
	raw = Ohos_Display_Handle{},
}

// Raw window handle for Ohos NDK.
Ohos_Ndk_Window_Handle :: struct {
	native_window: rawptr, // Borrowed: valid while the host keeps the window; never nil.
}

ohos_ndk_window_handle_debug_format :: proc(b: ^strings.Builder, h: Ohos_Ndk_Window_Handle) {
	strings.write_string(b, "OhosNdkWindowHandle { native_window: ")
	write_debug_pointer(b, h.native_window)
	strings.write_string(b, " }")
}
