// Package mln_third_party_raw_window_metal makes a `CAMetalLayer` to draw into
// from a view of `mln:third_party/raw_window_handle`, as the raw-window-metal
// crate 1.1.0 (MIT or Apache-2.0 license) does. `Layer` is its one type; on
// targets without Metal the package is empty.
//
//     layer: Layer
//     switch h in window.raw {
//     case raw_window_handle.App_Kit_Window_Handle:
//         layer = layer_from_ns_view(h.ns_view)
//     case raw_window_handle.Ui_Kit_Window_Handle:
//         layer = layer_from_ui_view(h.ui_view)
//     case:
//         // unsupported handle
//     }
//     defer layer_destroy(&layer)
//
// A view whose layer is a `CAMetalLayer` already gives that layer. For any
// other view the package adds a sublayer, since `UIView`'s layer can't be
// replaced, and replacing `NSView`'s would turn off the view's own drawing
// callbacks, which windowing libraries redraw by. The sublayer follows the
// `bounds` and `contentsScale` of its superlayer by itself.
//
// Set what is `CAMetalLayer`'s own, such as `drawableSize` and `colorspace`, as
// you like, but leave the common `CALayer` properties (`bounds`,
// `contentsGravity`, `opacity`) alone: in a layer that existed they belong to
// the application, and in a sublayer the package overwrites them.
package mln_third_party_raw_window_metal

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "mln:support"
import CA "vendor:darwin/QuartzCore"

// A wrapper around `CAMetalLayer`.
//
// `CAMetalLayer` is thread safe, like most things in Core Animation, see:
// https://developer.apple.com/documentation/quartzcore/catransaction/1448267-lock?language=objc
// https://stackoverflow.com/questions/76250226/how-to-render-content-of-calayer-on-a-background-thread
//
// Crosses threads.
Layer :: struct {
	// Nil only when `layer_from_ns_view` or `layer_from_ui_view` failed; such a
	// value owns nothing.
	layer:        ^CA.MetalLayer, // Strong (+1).
	pre_existing: bool,
}

// The same `CAMetalLayer`, retained once more. Free with
// `layer_destroy`.
layer_clone :: proc(l: Layer) -> Layer {
	if l.layer != nil {
		l.layer->retain()
	}
	return l
}

// Releases the layer.
layer_destroy :: proc(l: ^Layer) {
	if l.layer != nil {
		l.layer->release()
	}
	l^ = {}
}

// Whether the two layers are equal under `-[NSObject isEqual:]`.
layer_equal :: proc(a, b: Layer) -> bool {
	if a.layer == nil || b.layer == nil {
		return a.layer == b.layer
	}
	return a.layer->isEqual(b.layer)
}

// Writes the layer's `-[NSObject hash]`.
layer_hash :: proc(l: Layer, h: ^support.Hasher) {
	support.hasher_write_u64(h, u64(l.layer->hash()))
}

// Get or create a new `CAMetalLayer` from the given `CALayer`.
//
// If the given layer is a `CAMetalLayer`, this will simply return that layer.
// If not, a new `CAMetalLayer` is created and inserted as a sublayer, and then
// configured such that it will have the same bounds and scale factor as the
// given layer.
//
// # Safety
//
// The given layer pointer must be a valid instance of `CALayer`.
//
// # Examples
//
// Create a new layer from a `CAMetalLayer`:
//
//     metal_layer := CA.MetalLayer.alloc()->init()
//     layer := layer_from_ca_layer(metal_layer)
//     assert(layer.pre_existing)
//
// Create a `CAMetalLayer` sublayer in a `CALayer`:
//
//     ca_layer := CA.Layer.alloc()->init()
//     layer := layer_from_ca_layer(ca_layer)
//     assert(!layer.pre_existing)
//
// Returns a value to free with `layer_destroy`.
layer_from_ca_layer :: proc(layer_ptr: rawptr) -> Layer {
	// SAFETY: Caller ensures that the pointer is a valid `CALayer`.
	root_layer := (^CA.Layer)(layer_ptr)

	// Debug check that the given layer actually _is_ a CALayer.
	when !ODIN_DISABLE_ASSERT {
		assert(root_layer->isKindOfClass(intrinsics.objc_find_class("CALayer")), "view was not a valid CALayer")
	}

	root_layer->retain()
	return layer_from_retained_layer(root_layer)
}

// Takes ownership of `root_layer` (+1).
@(private = "file")
layer_from_retained_layer :: proc(root_layer: ^CA.Layer) -> Layer {
	if root_layer->isKindOfClass(intrinsics.objc_find_class("CAMetalLayer")) {
		return {layer = (^CA.MetalLayer)(root_layer), pre_existing = true}
	}
	defer root_layer->release()
	return {layer = observer_layer_create(root_layer)}
}

// Get or create a new `CAMetalLayer` from the given `NSView`.
//
// If the given view is not layer-backed, it will be made so.
//
// If the given view has a `CAMetalLayer` as the root layer (which can happen
// for example if the view has overwritten `-[NSView layerClass]` or the view
// is `MTKView`) this will simply return that layer. If not, a new
// `CAMetalLayer` is created and inserted as a sublayer into the view's layer,
// and then configured such that it will have the same bounds and scale factor
// as the given view.
//
// # Failure
//
// Called from a thread that is not the main thread, or for a view that does
// not become layer-backed, it returns a `Layer` whose `layer` is nil.
//
// # Safety
//
// The given view pointer must be a valid instance of `NSView`.
//
// # Example
//
//     handle: raw_window_handle.App_Kit_Window_Handle
//     layer := layer_from_ns_view(handle.ns_view)
//
// Returns a value to free with `layer_destroy`.
layer_from_ns_view :: proc(ns_view_ptr: rawptr) -> Layer {
	if !NS.Thread.isMainThreadStatic() {
		return {}
	}

	// SAFETY: Caller ensures that the pointer is a valid `NSView`.
	//
	// We use `NSObject` here to avoid importing AppKit.
	ns_view := (^NS.Object)(ns_view_ptr)

	// Debug check that the given view actually _is_ a NSView.
	when !ODIN_DISABLE_ASSERT {
		// Load the class at runtime (instead of using `objc_find_class`)
		// to ensure that this still works if AppKit isn't linked.
		cls := ObjC.objc_getClass("NSView")
		assert(cls != nil)
		assert(ns_view->isKindOfClass(cls), "view was not a valid NSView")
	}

	// Force the view to become layer backed
	intrinsics.objc_send(nil, ns_view, "setWantsLayer:", NS.BOOL(true))

	// `-[NSView layer]` returns an optional `CALayer`, autoreleased: retain it.
	root_layer := intrinsics.objc_send(^CA.Layer, ns_view, "layer")
	if root_layer == nil {
		return {}
	}
	root_layer->retain()

	return layer_from_retained_layer(root_layer)
}

// Get or create a new `CAMetalLayer` from the given `UIView`.
//
// If the given view has a `CAMetalLayer` as the root layer (which can happen
// for example if the view has overwritten `-[UIView layerClass]` or the view
// is `MTKView`) this will simply return that layer. If not, a new
// `CAMetalLayer` is created and inserted as a sublayer into the view's layer,
// and then configured such that it will have the same bounds and scale factor
// as the given view.
//
// # Failure
//
// Called from a thread that is not the main thread, it returns a `Layer` whose
// `layer` is nil.
//
// # Safety
//
// The given view pointer must be a valid instance of `UIView`.
//
// # Example
//
//     handle: raw_window_handle.Ui_Kit_Window_Handle
//     layer := layer_from_ui_view(handle.ui_view)
//
// Returns a value to free with `layer_destroy`.
layer_from_ui_view :: proc(ui_view_ptr: rawptr) -> Layer {
	if !NS.Thread.isMainThreadStatic() {
		return {}
	}

	// SAFETY: Caller ensures that the pointer is a valid `UIView`.
	//
	// We use `NSObject` here to avoid importing UIKit.
	ui_view := (^NS.Object)(ui_view_ptr)

	// Debug check that the given view actually _is_ a UIView.
	when !ODIN_DISABLE_ASSERT {
		// Load the class at runtime (instead of using `objc_find_class`)
		// to ensure that this still works if UIKit isn't linked.
		cls := ObjC.objc_getClass("UIView")
		assert(cls != nil)
		assert(ui_view->isKindOfClass(cls), "view was not a valid UIView")
	}

	// `-[UIView layer]` returns a non-optional `CALayer`, autoreleased: retain
	// it.
	root_layer := intrinsics.objc_send(^CA.Layer, ui_view, "layer")
	if root_layer == nil {
		return {}
	}
	root_layer->retain()

	// Unlike on macOS, we cannot replace the main view as `UIView` does
	// not allow it (when `NSView` does).
	return layer_from_retained_layer(root_layer)
}
