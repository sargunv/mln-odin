package mln_third_party_raw_window_metal

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import CG "core:sys/darwin/CoreGraphics"
import NS "core:sys/darwin/Foundation"
import "mln:support"
import CA "vendor:darwin/QuartzCore"

@(private)
Observer_Layer_Ivars :: struct {
	// An Objective-C `__weak` slot, written and read only through
	// `objc_initWeak`, `objc_loadWeakRetained` and `objc_destroyWeak`.
	root_layer: rawptr, // Weak.
}

// A `CAMetalLayer` layer that will automatically update its bounds and scale
// factor to match its super layer.
//
// We do this by subclassing, to allow the user to just store the layer as a
// `^CA.MetalLayer`, and still have our observers work.
//
// See the documentation on Key-Value Observing for details on how this works
// in general:
// <https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/KeyValueObserving/KeyValueObserving.html>
//
// The superclass CAMetalLayer does not have any subclassing requirements. The
// `dealloc` override does not call an overridden method and does not `retain`
// the layer itself.
@(private, objc_class = "RawWindowMetalLayer", objc_superclass = CA.MetalLayer, objc_implement, objc_ivar = Observer_Layer_Ivars, objc_context_provider = observer_layer_context_provider)
Observer_Layer :: struct {
	using _: CA.MetalLayer,
}

// The layer's methods run on whichever thread Core Animation or KVO calls
// them, owned by no allocator: they allocate nothing.
@(private = "file")
observer_layer_context_provider :: proc "c" (self: ^Observer_Layer) -> runtime.Context {
	return support.thread_context(support.process_allocator())
}

// `NSKeyValueObserving` category.
@(private = "file", objc_type = Observer_Layer, objc_name = "observeValueForKeyPath", objc_selector = "observeValueForKeyPath:ofObject:change:context:", objc_implement)
Observer_Layer_observeValueForKeyPath :: proc(
	self: ^Observer_Layer,
	key_path: ^NS.String,
	object: ^NS.Object,
	change: ^NS.Dictionary,
	context_: rawptr,
) {
	// An unrecognized context must belong to the super class.
	if context_ != observer_layer_context() {
		// It's safe to forward to the superclass' method when we're overriding
		// the method.
		intrinsics.objc_super(self)->observeValueForKeyPath(key_path, object, change, context_)
		return
	}

	// The observers ask for the new value, so a change always has one.
	if key_path == nil || change == nil {
		return
	}
	new_value := (^NS.Object)(change->objectForKey(NS.KeyValueChangeNewKey))
	if new_value == nil {
		return
	}

	// NOTE: Setting these values usually causes a quarter second animation to
	// occur, which is undesirable.
	//
	// However, since we're setting them inside an observer, there already is a
	// transaction ongoing, and as such we don't need to wrap this in a
	// `CATransaction` ourselves.

	if key_path->isEqualToString(NS.AT("contentsScale")) {
		// `contentsScale` is a CGFloat, and so the observed value is always a
		// NSNumber.
		if !new_value->isKindOfClass(intrinsics.objc_find_class("NSNumber")) {
			return
		}
		scale_factor := CG.Float((^NS.Number)(new_value)->doubleValue())

		// Set the scale factor of the layer to match the root layer when it
		// changes (e.g. if moved to a different monitor, or monitor settings
		// changed).
		self->setContentsScale(scale_factor)
	} else if key_path->isEqualToString(NS.AT("bounds")) {
		// `bounds` is a CGRect, and so the observed value is always a NSValue.
		if !new_value->isKindOfClass(intrinsics.objc_find_class("NSValue")) {
			return
		}
		value := (^NS.Value)(new_value)
		if !value_contains_cg_rect(value) {
			return
		}
		bounds: CG.Rect
		value->getValue_size(&bounds, size_of(bounds))

		// Set `bounds` and `position` so that the new layer is inside the
		// superlayer.
		//
		// This differs from just setting the `bounds`, as it also takes into
		// account any translation that the superlayer may have that we'd want
		// to preserve.
		self->setFrame(bounds)
	}
	// No other key path is observed with this context.
}

// Takes the observers off the root layer.
@(private = "file", objc_type = Observer_Layer, objc_name = "dealloc", objc_selector = "dealloc", objc_implement)
Observer_Layer_dealloc :: proc(self: ^Observer_Layer) {
	ivars := intrinsics.objc_ivar_get(self)

	// It is possible for the root layer to be de-allocated before the custom
	// layer.
	//
	// In that case, the observer is already de-registered, and so we don't
	// need to do anything.
	//
	// We use a weak variable here to avoid issues if the layer was removed from
	// the super layer, and then later de-allocated, without de-registering
	// these observers.
	if root_layer := (^CA.Layer)(objc_loadWeakRetained(&ivars.root_layer)); root_layer != nil {
		// The observer is registered for these key paths in `observer_layer_create`.
		root_layer->removeObserver_forKeyPath(self, NS.AT("contentsScale"))
		root_layer->removeObserver_forKeyPath(self, NS.AT("bounds"))
		root_layer->release()
	}

	objc_destroyWeak(&ivars.root_layer)
	intrinsics.objc_super(self)->dealloc()
}

// The context pointer, to differentiate between key-value observing registered
// by this class, and the superclass.
@(private = "file")
observer_layer_context :: proc() -> rawptr {
	return rawptr(intrinsics.objc_find_class("RawWindowMetalLayer"))
}

// Create a new custom layer that tracks parameters from the given super layer.
//
// Returns a +1 layer: the caller releases it.
@(private)
observer_layer_create :: proc(root_layer: ^CA.Layer) -> ^Observer_Layer {
	this := Observer_Layer.alloc()
	objc_initWeak(&intrinsics.objc_ivar_get(this).root_layer, root_layer)
	// Initializing `CAMetalLayer` is safe.
	this = (^Observer_Layer)(intrinsics.objc_super(this)->init())

	// Add the layer as a sublayer of the root layer.
	root_layer->addSublayer(this)

	// Do not use auto-resizing mask.
	//
	// This is done to work around a bug in macOS 14 and above, where views
	// using auto layout may end up setting fractional values as the bounds, and
	// that in turn doesn't propagate properly through the auto-resizing mask
	// and with contents gravity.
	//
	// Instead, we keep the bounds of the layer in sync with the root layer
	// using an observer, see below.
	//
	// this->setAutoresizingMask({.LayerHeightSizable, .LayerWidthSizable})

	// AppKit / UIKit automatically sets the correct scale factor and bounds for
	// layers attached to a view. Our layer, however, is not directly attached
	// to a view, and so we need to observe changes to the root layer's
	// parameters, and apply them to our layer.
	//
	// Note the use of `NSKeyValueObservingOptionInitial` to also set the
	// initial values here.
	//
	// Note that for AppKit, we _could_ make the layer match the window by
	// adding a delegate on the layer with the
	// `layer:shouldInheritContentsScale:fromWindow:` method returning `true` -
	// this tells the system to automatically update the scale factor when it
	// changes on a window. But this wouldn't support headless rendering very
	// well, and doesn't work on UIKit anyhow, so we might as well just always
	// use the observer technique.
	//
	// Observer deregistered in `dealloc` before the observer object is
	// deallocated.
	root_layer->addObserver(this, NS.AT("contentsScale"), {.New, .Initial}, observer_layer_context())
	root_layer->addObserver(this, NS.AT("bounds"), {.New, .Initial}, observer_layer_context())

	// The default content gravity (`kCAGravityResize`) is a fine choice for
	// most applications, as it masks / alleviates issues with resizing and
	// behaves better when moving the window between monitors, so we won't
	// modify that.
	//
	// Unfortunately, it may also make it harder to debug resize issues, swap
	// this for `kCAGravityTopLeft` instead when doing so.
	//
	// this->setContentsGravity(CA.GravityResize)

	return this
}

// Whether the value's `objCType` is `CGRect`'s encoding (`{CGRect={CGPoint=dd}{CGSize=dd}}`,
// or the field-less `{CGRect}`), after any leading type qualifiers.
@(private = "file")
value_contains_cg_rect :: proc(value: ^NS.Value) -> bool {
	encoding := strings.trim_left(string(value->objCType()), "rnNoORVAj")
	return encoding == "{CGRect={CGPoint=dd}{CGSize=dd}}" || encoding == "{CGRect}"
}

// The Objective-C runtime's weak-reference functions, which
// `core:sys/darwin/ObjectiveC` does not bind.
@(private = "file", default_calling_convention = "c")
foreign objc {
	objc_initWeak :: proc(location: ^rawptr, value: rawptr) -> rawptr ---
	objc_loadWeakRetained :: proc(location: ^rawptr) -> rawptr ---
	objc_destroyWeak :: proc(location: ^rawptr) ---
}

@(ignore_duplicates)
foreign import objc "system:objc"
