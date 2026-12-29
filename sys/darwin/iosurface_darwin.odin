package mln_sys_darwin

// The IOSurface framework, of which the bundled packages have only the type
// `CG.IOSurfaceRef`. `vendor:darwin/Metal` takes that type, so the surfaces
// made here pass straight to `newTextureWithDescriptor:iosurface:plane:`.

import "core:c"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"

foreign import iosurface "system:IOSurface.framework"

// A shared GPU/CPU surface; a CF type (`CF.Retain`/`CF.Release`).
IOSurfaceRef :: CG.IOSurfaceRef

// `IOSurfaceLockOptions`.
IOSurfaceLockOption :: enum u32 {
	ReadOnly  = 0, // kIOSurfaceLockReadOnly = 1
	AvoidSync = 1, // kIOSurfaceLockAvoidSync = 2
}
IOSurfaceLockOptions :: bit_set[IOSurfaceLockOption;u32]

// `kern_return_t`: 0 is success.
kern_return_t :: c.int

@(default_calling_convention = "c")
foreign iosurface {
	// Property keys of `IOSurfaceCreate`'s dictionary: constant strings the
	// framework owns.
	kIOSurfaceWidth: CF.StringRef
	kIOSurfaceHeight: CF.StringRef
	kIOSurfaceBytesPerElement: CF.StringRef
	kIOSurfaceBytesPerRow: CF.StringRef
	kIOSurfacePixelFormat: CF.StringRef

	// A new surface with `properties` (CFString keys to CFNumber values), or
	// nil. Create rule: the caller releases it with `CF.Release`.
	IOSurfaceCreate :: proc(properties: CF.DictionaryRef) -> IOSurfaceRef ---
	// `value` rounded up to the alignment `property` needs.
	IOSurfaceAlignProperty :: proc(property: CF.StringRef, value: c.size_t) -> c.size_t ---
	IOSurfaceGetWidth :: proc(buffer: IOSurfaceRef) -> c.size_t ---
	IOSurfaceGetHeight :: proc(buffer: IOSurfaceRef) -> c.size_t ---
	IOSurfaceGetBytesPerRow :: proc(buffer: IOSurfaceRef) -> c.size_t ---
	// The four-character code of the surface's pixels, such as 'BGRA'.
	IOSurfaceGetPixelFormat :: proc(buffer: IOSurfaceRef) -> u32 ---
	// The CPU address of the pixels; valid only between `IOSurfaceLock` and
	// `IOSurfaceUnlock`.
	IOSurfaceGetBaseAddress :: proc(buffer: IOSurfaceRef) -> rawptr ---
	IOSurfaceLock :: proc(buffer: IOSurfaceRef, options: IOSurfaceLockOptions, seed: ^u32) -> kern_return_t ---
	IOSurfaceUnlock :: proc(buffer: IOSurfaceRef, options: IOSurfaceLockOptions, seed: ^u32) -> kern_return_t ---
}
