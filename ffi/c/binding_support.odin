package mln_ffi_c

import "mln:support"

// `binding_support.h`: what the bindings of maplibre-native-ffi use to tie a
// handle's life to a host runtime's garbage collector, and to wake a Dart
// isolate.

// A finalizer token: the owned handle that a host's finalizer disposes of. In a
// box from the process allocator.
@(private = "file")
Owner_Token :: struct {
	handle: u64,
}

// The allocation can't fail: running out of memory aborts the process.
@(private)
mln_binding_owner_token_create :: proc(handle: u64) -> rawptr {
	return new_clone(Owner_Token{handle = handle}, support.process_allocator())
}

// `token` is null, or a token from `mln_binding_owner_token_create` that
// wasn't destroyed or finalized.
@(private)
mln_binding_owner_token_destroy :: proc(token: rawptr) {
	install_logger()
	free((^Owner_Token)(token), support.process_allocator())
}

// `token` is as `mln_binding_owner_token_destroy` takes it.
@(private)
mln_binding_owner_finalize :: proc(token: rawptr) {
	owned := (^Owner_Token)(token)
	if owned == nil {
		return
	}
	defer free(owned, support.process_allocator())
	// A host's finalizers can run while the process exits, after the host's
	// graphics objects are gone, so a map keeps its attached target's
	// graphics objects.
	install_logger()
	if err := base_dispose(owned.handle, true); err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"owner finalization failed",
			{"handle", owned.handle},
			{"status", i64(error_status(err))},
			{"error", support.Str(err.message)},
		)
	}
}

// The integer message of Dart's native API, version 2: a `Dart_CObject` of
// type `Dart_CObject_kInt64`. The union's size is the whole value union's,
// whose largest member is five words.
@(private)
Dart_Integer_Message :: struct {
	kind:  i32,
	value: Dart_Value,
}

@(private)
Dart_Value :: struct #raw_union {
	as_int64:  i64,
	_reserved: [5]uint,
}

#assert(offset_of(Dart_Integer_Message, value) == 8)
#assert(size_of(Dart_Integer_Message) == 48)

// `Dart_CObject_kInt64`.
@(private = "file")
DART_INT64 :: i32(3)

// `Dart_PostCObject`: posts a message to a port, and returns whether the
// port took it.
@(private = "file")
Dart_Post :: #type proc "c" (port: i64, message: ^Dart_Integer_Message) -> bool

#assert(size_of(Dart_Post) == size_of(rawptr))

// A Dart wake's user data: where it posts. In a box from the process allocator.
@(private = "file")
Dart_Port :: struct {
	post: Dart_Post,
	port: i64,
}

@(private = "file")
dart_port_notify :: proc(self: ^Dart_Port, value: i64) {
	message_ := Dart_Integer_Message {
		kind = DART_INT64,
		value = {as_int64 = value},
	}
	// `post` is `NativeApi.postCObject`, which the creator passed and which
	// lives as long as the process, and the message is a valid integer message
	// for the call. A closed port only drops it.
	_ = self.post(self.port, &message_)
}

// The wake's callback: posts 0.
@(private = "file")
dart_wake :: proc "c" (user_data: rawptr) {
	context = library_context()
	install_logger()
	if user_data == nil {
		return
	}
	// The wake's user data, a live `Dart_Port` until its release.
	dart_port_notify((^Dart_Port)(user_data), 0)
}

// The wake's release: posts 1, then frees the user data.
@(private = "file")
dart_wake_release :: proc "c" (user_data: rawptr) {
	context = library_context()
	install_logger()
	if user_data == nil {
		return
	}
	// The wake's user data, which `mln_binding_dart_wake_create` made and which
	// the library releases once.
	port := (^Dart_Port)(user_data)
	defer free(port, support.process_allocator())
	dart_port_notify(port, 1)
}

// `post_cobject` is null or Dart's `NativeApi.postCObject`, and each other
// pointer is null or valid for the header's use of it.
@(private)
mln_binding_dart_wake_create :: proc(post_cobject: rawptr, port: i64, out_wake: ^mln_wake) -> Error {
	require_non_null(post_cobject, "post_cobject") or_return
	require_non_null(out_wake, "out_wake") or_return
	if port == 0 {
		return error_invalid_argument("port must not be zero")
	}
	// The caller's contract: a non-null `post_cobject` is the address of a
	// function of `Dart_Post`'s signature.
	post := Dart_Post(post_cobject)
	user_data := new_clone(Dart_Port{post, port}, support.process_allocator())
	out_wake^ = mln_wake {
		callback          = dart_wake,
		user_data         = user_data,
		release_user_data = dart_wake_release,
		queue             = NULL,
	}
	return nil
}
