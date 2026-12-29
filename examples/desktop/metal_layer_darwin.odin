package mln_examples_desktop

// The window's CAMetalLayer, which the backend presents to: made in the
// window's view on the main thread, which AppKit requires, once, and handed
// to the render thread for each backend it makes. A layer per backend would
// leave the last one's frame in the view under the next.

import "core:strings"

import raw_window_handle "mln:third_party/raw_window_handle"
import raw_window_metal "mln:third_party/raw_window_metal"
import CA "vendor:darwin/QuartzCore"

// A layer in the window's view, sized and scaled with it. Clones share it.
//
// Free it with `metal_layer_destroy`. Crosses threads.
@(private)
Metal_Layer :: distinct raw_window_metal.Layer // Owned.

// The same layer, retained once more.
@(private, require_results)
metal_layer_clone :: proc(self: ^Metal_Layer) -> Metal_Layer {
	return Metal_Layer(raw_window_metal.layer_clone(raw_window_metal.Layer(self^)))
}

@(private)
metal_layer_destroy :: proc(self: ^Metal_Layer) {
	raw_window_metal.layer_destroy((^raw_window_metal.Layer)(self))
}

// Makes the window's view layer-backed with a `CAMetalLayer`. Call on the
// main thread. The error text lives in temp memory.
@(private, require_results)
metal_layer_make :: proc(window: ^Window) -> (layer: Metal_Layer, err: Maybe(string)) {
	handle, handle_err := window_window_handle(window)
	if handle_err != .None {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "The window has no handle: ")
		raw_window_handle.handle_error_format(&b, handle_err)
		return {}, strings.to_string(b)
	}
	app_kit, ok := handle.(raw_window_handle.App_Kit_Window_Handle)
	if !ok {
		return {}, "The window is not an AppKit window"
	}
	// The handle's view is the window's NSView, and this runs on the main
	// thread with the window alive.
	made := raw_window_metal.layer_from_ns_view(app_kit.ns_view)
	if made.layer == nil {
		return {}, "The window's view has no layer"
	}
	return Metal_Layer(made), nil
}

// The layer itself, strong (+1): the caller releases it. Takes ownership of
// `self`.
@(private, require_results)
metal_layer_into_layer :: proc(self: Metal_Layer) -> ^CA.MetalLayer {
	return (^CA.MetalLayer)(raw_window_metal.Layer(self).layer)
}
