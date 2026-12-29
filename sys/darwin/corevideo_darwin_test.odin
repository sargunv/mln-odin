#+build darwin
#+test
#+private file
package mln_sys_darwin

import CF "core:sys/darwin/CoreFoundation"
import "core:testing"
import "mln:support/testkit"

// An IOSurface-backed, Metal-compatible pixel buffer, as the video tests
// make them, which the caller releases; nil when CoreVideo refuses.
surface_pixel_buffer :: proc(t: ^testing.T, width, height: int, format: OSType) -> CVPixelBufferRef {
	surface := CF.DictionaryCreate(
		nil,
		nil,
		nil,
		0,
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	defer CF.Release(CF.TypeRef(surface))
	keys := [2]rawptr{kCVPixelBufferIOSurfacePropertiesKey, kCVPixelBufferMetalCompatibilityKey}
	values := [2]rawptr{surface, CF.kBooleanTrue}
	attributes := CF.DictionaryCreate(
		nil,
		&keys[0],
		&values[0],
		2,
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	defer CF.Release(CF.TypeRef(attributes))
	buffer: CVPixelBufferRef
	status := CVPixelBufferCreate(nil, uint(width), uint(height), format, attributes, &buffer)
	testing.expect_value(t, status, kCVReturnSuccess)
	return buffer
}

@(test)
port__corevideo__an_nv12_buffer_has_two_surface_backed_planes_and_its_attachment :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := surface_pixel_buffer(t, 6, 3, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
	if !testing.expect(t, buffer != nil, "CVPixelBufferCreate") {
		return
	}
	defer CF.Release(CF.TypeRef(buffer))

	testing.expect(t, CVPixelBufferGetIOSurface(buffer) != nil, "an IOSurface-backed buffer")
	testing.expect_value(t, CVPixelBufferGetPixelFormatType(buffer), kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
	testing.expect_value(t, CVPixelBufferGetWidth(buffer), 6)
	testing.expect_value(t, CVPixelBufferGetHeight(buffer), 3)
	testing.expect(t, bool(CVPixelBufferIsPlanar(buffer)))
	testing.expect_value(t, CVPixelBufferGetPlaneCount(buffer), 2)
	testing.expect_value(t, CVPixelBufferGetWidthOfPlane(buffer, 0), 6)
	testing.expect_value(t, CVPixelBufferGetHeightOfPlane(buffer, 0), 3)
	testing.expect_value(t, CVPixelBufferGetWidthOfPlane(buffer, 1), 3)
	testing.expect_value(t, CVPixelBufferGetHeightOfPlane(buffer, 1), 2)

	testing.expect_value(t, CVPixelBufferLockBaseAddress(buffer, {}), kCVReturnSuccess)
	for plane in 0 ..< uint(2) {
		stride := int(CVPixelBufferGetBytesPerRowOfPlane(buffer, plane))
		rows := int(CVPixelBufferGetHeightOfPlane(buffer, plane))
		base := ([^]u8)(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
		testing.expectf(t, base != nil && stride >= 6, "plane %d: base %p, stride %d", plane, base, stride)
		for y in 0 ..< rows {
			base[y * stride] = u8(10 * int(plane) + y)
		}
	}
	testing.expect_value(t, CVPixelBufferUnlockBaseAddress(buffer, {}), kCVReturnSuccess)

	testing.expect_value(t, CVPixelBufferLockBaseAddress(buffer, {.ReadOnly}), kCVReturnSuccess)
	uv_stride := int(CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
	uv := ([^]u8)(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
	testing.expect_value(t, uv[uv_stride], 11)
	testing.expect_value(t, CVPixelBufferUnlockBaseAddress(buffer, {.ReadOnly}), kCVReturnSuccess)

	testing.expect(t, CVBufferGetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) == nil, "no matrix yet")
	CVBufferSetAttachment(
		buffer,
		kCVImageBufferYCbCrMatrixKey,
		kCVImageBufferYCbCrMatrix_ITU_R_601_4,
		.ShouldPropagate,
	)
	mode: CVAttachmentMode
	value := CVBufferGetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, &mode)
	testing.expect(t, value != nil)
	name := CF.StringRef(value)
	testing.expect(t, CF.StringCompare(name, kCVImageBufferYCbCrMatrix_ITU_R_601_4, {}) == .EqualTo)
	testing.expect(t, CF.StringCompare(name, kCVImageBufferYCbCrMatrix_ITU_R_709_2, {}) != .EqualTo)
	testing.expect(t, CF.StringCompare(name, kCVImageBufferYCbCrMatrix_ITU_R_2020, {}) != .EqualTo)
	testing.expect_value(t, mode, CVAttachmentMode.ShouldPropagate)
}

@(test)
port__corevideo__a_bgra_buffer_has_one_plane_of_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := surface_pixel_buffer(t, 5, 4, kCVPixelFormatType_32BGRA)
	if !testing.expect(t, buffer != nil, "CVPixelBufferCreate") {
		return
	}
	defer CF.Release(CF.TypeRef(buffer))
	surface := CVPixelBufferGetIOSurface(buffer)
	testing.expect(t, surface != nil)
	testing.expect_value(t, IOSurfaceGetPixelFormat(surface), kCVPixelFormatType_32BGRA)
	testing.expect(t, !bool(CVPixelBufferIsPlanar(buffer)))

	testing.expect_value(t, CVPixelBufferLockBaseAddress(buffer, {}), kCVReturnSuccess)
	stride := int(CVPixelBufferGetBytesPerRow(buffer))
	testing.expect(t, stride >= 5 * 4)
	base := ([^]u8)(CVPixelBufferGetBaseAddress(buffer))
	base[3 * stride + 4 * 4 + 2] = 0xab
	testing.expect_value(t, CVPixelBufferUnlockBaseAddress(buffer, {}), kCVReturnSuccess)

	// The buffer's pixels are the surface's.
	testing.expect_value(t, IOSurfaceLock(surface, {.ReadOnly}, nil), 0)
	testing.expect_value(
		t,
		([^]u8)(IOSurfaceGetBaseAddress(surface))[3 * int(IOSurfaceGetBytesPerRow(surface)) + 18],
		0xab,
	)
	testing.expect_value(t, IOSurfaceUnlock(surface, {.ReadOnly}, nil), 0)

	// The video sources reject 4:2:2, whose format CoreVideo still makes.
	other := surface_pixel_buffer(t, 4, 2, kCVPixelFormatType_422YpCbCr8)
	defer if other != nil do CF.Release(CF.TypeRef(other))
	testing.expect(t, other != nil && CVPixelBufferGetPixelFormatType(other) == kCVPixelFormatType_422YpCbCr8)
	testing.expect(t, CVPixelBufferGetIOSurface(other) != nil)
}
