package mln_sys_darwin

// CoreVideo's pixel buffers. `vendor:darwin/CoreVideo` binds only
// CVDisplayLink, and AVFoundation and CoreMedia declare `CVPixelBufferRef` as
// an empty struct passed by value.

import "core:c"
import CF "core:sys/darwin/CoreFoundation"

foreign import corevideo "system:CoreVideo.framework"

__CVBuffer :: struct {}
// A CoreVideo buffer; a CF type (`CF.Retain`/`CF.Release`). As in C, an image
// buffer and a pixel buffer are the same reference.
CVBufferRef :: ^__CVBuffer
CVImageBufferRef :: CVBufferRef
CVPixelBufferRef :: CVImageBufferRef

// `CVReturn`: `kCVReturnSuccess` or an error code.
CVReturn :: i32
// A four-character code, such as 'BGRA'.
OSType :: u32

kCVReturnSuccess :: CVReturn(0)

kCVPixelFormatType_32BGRA :: OSType(0x42475241) // 'BGRA'
kCVPixelFormatType_422YpCbCr8 :: OSType(0x32767579) // '2vuy'
kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange :: OSType(0x34323076) // '420v'
kCVPixelFormatType_420YpCbCr8BiPlanarFullRange :: OSType(0x34323066) // '420f'

// `CVPixelBufferLockFlags`.
CVPixelBufferLockFlag :: enum u64 {
	ReadOnly = 0, // kCVPixelBufferLock_ReadOnly = 1
}
CVPixelBufferLockFlags :: bit_set[CVPixelBufferLockFlag;u64]

// `CVAttachmentMode`.
CVAttachmentMode :: enum u32 {
	ShouldNotPropagate = 0,
	ShouldPropagate    = 1,
}

@(default_calling_convention = "c")
foreign corevideo {
	// Pixel buffer attribute keys and YCbCr matrix attachment values:
	// constant strings the framework owns. They are NSStrings too
	// (toll-free bridged).
	kCVPixelBufferPixelFormatTypeKey: CF.StringRef
	kCVPixelBufferIOSurfacePropertiesKey: CF.StringRef
	kCVPixelBufferMetalCompatibilityKey: CF.StringRef
	kCVImageBufferYCbCrMatrixKey: CF.StringRef
	kCVImageBufferYCbCrMatrix_ITU_R_601_4: CF.StringRef
	kCVImageBufferYCbCrMatrix_ITU_R_709_2: CF.StringRef
	kCVImageBufferYCbCrMatrix_ITU_R_2020: CF.StringRef

	// Makes a pixel buffer into `pixelBufferOut`. Create rule: the caller
	// releases it with `CF.Release`.
	CVPixelBufferCreate :: proc(allocator: CF.AllocatorRef, width, height: c.size_t, pixelFormatType: OSType, pixelBufferAttributes: CF.DictionaryRef, pixelBufferOut: ^CVPixelBufferRef) -> CVReturn ---
	// The surface behind the buffer, or nil. Get rule: the buffer owns it.
	CVPixelBufferGetIOSurface :: proc(pixelBuffer: CVPixelBufferRef) -> IOSurfaceRef ---
	CVPixelBufferGetPixelFormatType :: proc(pixelBuffer: CVPixelBufferRef) -> OSType ---
	CVPixelBufferGetWidth :: proc(pixelBuffer: CVPixelBufferRef) -> c.size_t ---
	CVPixelBufferGetHeight :: proc(pixelBuffer: CVPixelBufferRef) -> c.size_t ---
	CVPixelBufferGetBytesPerRow :: proc(pixelBuffer: CVPixelBufferRef) -> c.size_t ---
	CVPixelBufferIsPlanar :: proc(pixelBuffer: CVPixelBufferRef) -> CF.Boolean ---
	CVPixelBufferGetPlaneCount :: proc(pixelBuffer: CVPixelBufferRef) -> c.size_t ---
	CVPixelBufferGetWidthOfPlane :: proc(pixelBuffer: CVPixelBufferRef, planeIndex: c.size_t) -> c.size_t ---
	CVPixelBufferGetHeightOfPlane :: proc(pixelBuffer: CVPixelBufferRef, planeIndex: c.size_t) -> c.size_t ---
	CVPixelBufferGetBytesPerRowOfPlane :: proc(pixelBuffer: CVPixelBufferRef, planeIndex: c.size_t) -> c.size_t ---
	// The CPU address of the pixels; valid only while the base address is
	// locked.
	CVPixelBufferGetBaseAddress :: proc(pixelBuffer: CVPixelBufferRef) -> rawptr ---
	CVPixelBufferGetBaseAddressOfPlane :: proc(pixelBuffer: CVPixelBufferRef, planeIndex: c.size_t) -> rawptr ---
	CVPixelBufferLockBaseAddress :: proc(pixelBuffer: CVPixelBufferRef, lockFlags: CVPixelBufferLockFlags) -> CVReturn ---
	CVPixelBufferUnlockBaseAddress :: proc(pixelBuffer: CVPixelBufferRef, unlockFlags: CVPixelBufferLockFlags) -> CVReturn ---
	// The attachment `key`, or nil; `attachmentMode` may be nil. Get rule: the
	// buffer owns the value (deprecated in favor of `CVBufferCopyAttachment`,
	// still exported, and what mln-rs calls).
	CVBufferGetAttachment :: proc(buffer: CVBufferRef, key: CF.StringRef, attachmentMode: ^CVAttachmentMode) -> CF.TypeRef ---
	CVBufferSetAttachment :: proc(buffer: CVBufferRef, key: CF.StringRef, value: CF.TypeRef, attachmentMode: CVAttachmentMode) ---
}
