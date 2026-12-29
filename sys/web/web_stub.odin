#+build !js
package mln_sys_web

// Only a browser's module holds JavaScript values: elsewhere these take no value but
// the zero one, and make no other.

@(require_results)
object_clone :: proc "contextless" (object: Object) -> Object {
	return {}
}

object_destroy :: proc "contextless" (object: ^Object) {
	object^ = {}
}

@(require_results)
object_equal :: proc "contextless" (a, b: Object) -> bool {
	return a == b
}

@(require_results)
bytes_make :: proc "contextless" (bytes_: []u8) -> Object {
	return {}
}

@(require_results)
bytes_size :: proc "contextless" (array: Object) -> int {
	return 0
}

bytes_copy :: proc "contextless" (array: Object, from: int, output: []u8) {}

@(require_results)
bitmap_size :: proc "contextless" (bitmap: Object) -> [2]u32 {
	return 0
}

bitmap_close :: proc "contextless" (bitmap: Object) {}
