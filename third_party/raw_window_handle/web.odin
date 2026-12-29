package mln_third_party_raw_window_handle

import "core:strings"

// Raw display handle for the Web.
Web_Display_Handle :: struct {}

web_display_handle_debug_format :: proc(b: ^strings.Builder, h: Web_Display_Handle) {
	strings.write_string(b, "WebDisplayHandle")
}

// A Web-based display handle. It borrows nothing.
DISPLAY_HANDLE_WEB :: Display_Handle {
	raw = Web_Display_Handle{},
}

// Raw window handle for the Web.
Web_Window_Handle :: struct {
	// An ID value inserted into the [data attributes] of the canvas element as '`raw-handle`'.
	//
	// When accessing from JS, the attribute will automatically be called `rawHandle`.
	//
	// Each canvas created by the windowing system should be assigned their own unique ID.
	//
	// [data attributes]: https://developer.mozilla.org/en-US/docs/Web/HTML/Global_attributes/data-*
	id: u32,
}

web_window_handle_debug_format :: proc(b: ^strings.Builder, h: Web_Window_Handle) {
	strings.write_string(b, "WebWindowHandle { id: ")
	strings.write_u64(b, u64(h.id))
	strings.write_string(b, " }")
}

// Raw window handle for a Web canvas registered via [`wasm-bindgen`].
//
// [`wasm-bindgen`]: https://crates.io/crates/wasm-bindgen
Web_Canvas_Window_Handle :: struct {
	// A pointer to the [`JsValue`] of an [`HtmlCanvasElement`].
	//
	// [`JsValue`]: https://docs.rs/wasm-bindgen/latest/wasm_bindgen/struct.JsValue.html
	// [`HtmlCanvasElement`]: https://docs.rs/web-sys/latest/web_sys/struct.HtmlCanvasElement.html
	obj: rawptr, // Borrowed: valid while the host keeps the canvas; never nil.
}

web_canvas_window_handle_debug_format :: proc(b: ^strings.Builder, h: Web_Canvas_Window_Handle) {
	strings.write_string(b, "WebCanvasWindowHandle { obj: ")
	write_debug_pointer(b, h.obj)
	strings.write_string(b, " }")
}

// Raw window handle for a Web offscreen canvas registered via
// [`wasm-bindgen`].
//
// [`wasm-bindgen`]: https://crates.io/crates/wasm-bindgen
Web_Offscreen_Canvas_Window_Handle :: struct {
	// A pointer to the [`JsValue`] of an [`OffscreenCanvas`].
	//
	// [`JsValue`]: https://docs.rs/wasm-bindgen/latest/wasm_bindgen/struct.JsValue.html
	// [`OffscreenCanvas`]: https://docs.rs/web-sys/latest/web_sys/struct.OffscreenCanvas.html
	obj: rawptr, // Borrowed: valid while the host keeps the canvas; never nil.
}

web_offscreen_canvas_window_handle_debug_format :: proc(b: ^strings.Builder, h: Web_Offscreen_Canvas_Window_Handle) {
	strings.write_string(b, "WebOffscreenCanvasWindowHandle { obj: ")
	write_debug_pointer(b, h.obj)
	strings.write_string(b, " }")
}
