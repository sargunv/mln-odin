package mln_sys_web

foreign import mln_objects "mln_objects"

@(private = "file", default_calling_convention = "contextless")
foreign mln_objects {
	object_free :: proc(object: Object) ---
	object_store_again :: proc(object: Object) -> Object ---
	object_same :: proc(a, b: Object) -> b32 ---
	object_bytes_size :: proc(array: Object) -> i32 ---
	object_bytes_copy :: proc(array: Object, from, size: i32, output: [^]u8) ---
}

// A number of its own for the value of `object`; free it with `object_destroy`.
// The zero value's is the zero value.
@(require_results)
object_clone :: proc "contextless" (object: Object) -> Object {
	return object if object == {} else object_store_again(object)
}

// Lets go of the value.
object_destroy :: proc "contextless" (object: ^Object) {
	freed := object^
	object^ = {}
	if freed != {} {
		object_free(freed)
	}
}

// Whether they name one value.
@(require_results)
object_equal :: proc "contextless" (a, b: Object) -> bool {
	return a == b || bool(object_same(a, b))
}

// The length of a `Uint8Array`.
@(require_results)
bytes_size :: proc "contextless" (array: Object) -> int {
	return int(object_bytes_size(array))
}

// Copies the bytes from `from` of a `Uint8Array`, which has them, to all of
// `output`.
bytes_copy :: proc "contextless" (array: Object, from: int, output: []u8) {
	object_bytes_copy(array, i32(from), i32(len(output)), raw_data(output))
}
