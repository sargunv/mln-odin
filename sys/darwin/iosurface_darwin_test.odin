#+build darwin
#+test
#+private file
package mln_sys_darwin

import "core:c"
import CF "core:sys/darwin/CoreFoundation"
import "core:testing"
import "mln:support/testkit"

// A CFDictionary of CFString keys to CFNumber (i64) values, which the caller
// releases.
number_dictionary :: proc(keys: []CF.StringRef, values: []i64) -> CF.DictionaryRef {
	numbers := make([]rawptr, len(values), context.temp_allocator)
	for &v, i in values {
		numbers[i] = CF.NumberCreate(nil, .SInt64Type, &v)
	}
	dict := CF.DictionaryCreate(
		nil,
		(^rawptr)(raw_data(keys)),
		raw_data(numbers),
		CF.Index(len(keys)),
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	for n in numbers {
		CF.Release(n) // the dictionary retained it
	}
	return dict
}

@(test)
port__iosurface__a_surface_has_its_properties_and_keeps_cpu_writes :: proc(t: ^testing.T) {
	testkit.begin(t)
	WIDTH :: 13
	HEIGHT :: 5
	BGRA :: u32(0x42475241)
	bytes_per_row := IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, c.size_t(WIDTH * 4))
	testing.expect(t, bytes_per_row >= WIDTH * 4)
	props := number_dictionary(
		{kIOSurfaceWidth, kIOSurfaceHeight, kIOSurfaceBytesPerElement, kIOSurfaceBytesPerRow, kIOSurfacePixelFormat},
		{WIDTH, HEIGHT, 4, i64(bytes_per_row), i64(BGRA)},
	)
	defer CF.Release(CF.TypeRef(props))
	surface := IOSurfaceCreate(props)
	if !testing.expect(t, surface != nil, "IOSurfaceCreate") {
		return
	}
	defer CF.Release(CF.TypeRef(surface))

	testing.expect_value(t, IOSurfaceGetWidth(surface), WIDTH)
	testing.expect_value(t, IOSurfaceGetHeight(surface), HEIGHT)
	testing.expect_value(t, IOSurfaceGetBytesPerRow(surface), bytes_per_row)
	testing.expect_value(t, IOSurfaceGetPixelFormat(surface), BGRA)

	testing.expect_value(t, IOSurfaceLock(surface, {}, nil), 0)
	base := ([^]u8)(IOSurfaceGetBaseAddress(surface))
	testing.expect(t, base != nil)
	for y in 0 ..< HEIGHT {
		for x in 0 ..< WIDTH * 4 {
			base[y * int(bytes_per_row) + x] = u8(y * 31 + x)
		}
	}
	testing.expect_value(t, IOSurfaceUnlock(surface, {}, nil), 0)

	seed: u32
	testing.expect_value(t, IOSurfaceLock(surface, {.ReadOnly}, &seed), 0)
	again := ([^]u8)(IOSurfaceGetBaseAddress(surface))
	same := true
	for y in 0 ..< HEIGHT {
		for x in 0 ..< WIDTH * 4 {
			same &&= again[y * int(bytes_per_row) + x] == u8(y * 31 + x)
		}
	}
	testing.expect(t, same, "the surface keeps what the CPU wrote")
	testing.expect_value(t, IOSurfaceUnlock(surface, {.ReadOnly}, &seed), 0)
}
