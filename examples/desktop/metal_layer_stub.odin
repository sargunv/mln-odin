#+build !darwin
package mln_examples_desktop

// A layer in the window's view; none on this platform. It owns nothing.
@(private)
Metal_Layer :: struct {}

@(private, require_results)
metal_layer_clone :: proc(self: ^Metal_Layer) -> Metal_Layer {
	return self^
}

@(private)
metal_layer_destroy :: proc(self: ^Metal_Layer) {}

// Fails: the platform has no Metal.
@(private, require_results)
metal_layer_make :: proc(window: ^Window) -> (layer: Metal_Layer, err: Maybe(string)) {
	return {}, "The window is not an AppKit window"
}
