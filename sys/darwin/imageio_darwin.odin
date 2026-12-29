package mln_sys_darwin

// Image decoding through ImageIO, for WebP. A source made from the encoded
// bytes yields a `CG.ImageRef`, whose pixels `CG.ImageGetDataProvider` and
// `CG.DataProviderCopyData` copy without color conversion.

import "core:c"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"

foreign import imageio "system:ImageIO.framework"

CGImageSource :: struct {}
// An image source; a CF type (`CF.Release`).
CGImageSourceRef :: ^CGImageSource

@(default_calling_convention = "c")
foreign imageio {
	// A source over `data`, which it retains, or nil. Create rule: the caller
	// releases it with `CF.Release`. `options` may be nil.
	CGImageSourceCreateWithData :: proc(data: CF.DataRef, options: CF.DictionaryRef) -> CGImageSourceRef ---
	// The image at `index`, or nil when the data doesn't decode. Create rule:
	// the caller releases it with `CG.ImageRelease`.
	CGImageSourceCreateImageAtIndex :: proc(isrc: CGImageSourceRef, index: c.size_t, options: CF.DictionaryRef) -> CG.ImageRef ---
}
