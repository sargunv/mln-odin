#+build darwin, linux, freebsd, openbsd, netbsd
package mln_sys_platform

import "core:c/libc"

// The C heap. Every block is aligned for two pointers, and nil is no memory.

heap_alloc :: libc.malloc
// `heap_alloc_zeroed(count, size)`: a block of `count * size` zeros.
heap_alloc_zeroed :: libc.calloc
// `heap_alloc_aligned(alignment, size)`: `size` is a multiple of `alignment`.
heap_alloc_aligned :: libc.aligned_alloc
heap_resize :: libc.realloc
heap_free :: libc.free
