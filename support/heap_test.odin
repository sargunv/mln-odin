#+test
#+private file
package mln_support

import "base:runtime"
import "core:testing"
import "mln:support/testkit"

// A block at each alignment is aligned, keeps its bytes when it grows and
// shrinks, and has zeros past them where the mode asks for it.
@(test)
port__heap__blocks_keep_their_bytes_and_alignment :: proc(t: ^testing.T) {
	testkit.begin(t)
	heap := heap_allocator()
	for alignment := 1; alignment <= 4096; alignment *= 2 {
		block, err := runtime.mem_alloc_bytes(100, alignment, heap)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		testing.expect_value(t, uintptr(raw_data(block)) % uintptr(alignment), 0)
		for &b, i in block {
			testing.expect_value(t, b, 0)
			b = u8(i + 1)
		}
		for size in ([?]int{100_000, 50, 300}) {
			kept := min(len(block), size, 50)
			old := len(block)
			block, err = runtime.mem_resize(raw_data(block), old, size, alignment, heap)
			testing.expect_value(t, err, runtime.Allocator_Error.None)
			testing.expect_value(t, len(block), size)
			testing.expect_value(t, uintptr(raw_data(block)) % uintptr(alignment), 0)
			for b, i in block[:kept] {
				testing.expect_value(t, b, u8(i + 1))
			}
			for b in block[min(old, size):] {
				testing.expect_value(t, b, 0)
			}
		}
		testing.expect_value(t, runtime.mem_free(raw_data(block), heap), runtime.Allocator_Error.None)
	}
}
