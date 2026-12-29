package mln_ffi_c

import "core:fmt"
import "core:strings"
import mln_gfx "mln:gfx"
import mln_style "mln:style"

// The failure that a C entry point reports as an `mln_status` and a
// diagnostic message.

// The `mln_status` that reports a failure of `kind`.
@(private, require_results)
status :: proc(kind: mln_style.Error_Kind) -> mln_status {
	switch kind {
	case .Invalid_Argument:
		return .INVALID_ARGUMENT
	case .Invalid_State:
		return .INVALID_STATE
	case .Unsupported:
		return .UNSUPPORTED
	case .Failed:
		return .NATIVE_ERROR
	case .Cancelled:
		return .CANCELLED
	case .Busy:
		return .BUSY
	case .Target_Lost:
		return .TARGET_LOST
	case .Not_Found:
		return .NOT_FOUND
	case .Already_Exists:
		return .ALREADY_EXISTS
	}
	return {}
}

// What kind of failure an `Error` is. `==` compares two.
@(private)
Kind :: union #no_nil {
	mln_style.Error_Kind,
	// A call on a thread other than the one that an object belongs to,
	// which no core error reports.
	Kind_Wrong_Thread,
}

@(private)
Kind_Wrong_Thread :: struct {}

// The `mln_status` that reports a failure of this kind.
@(private, require_results)
kind_status :: proc(self: Kind) -> mln_status {
	switch kind in self {
	case mln_style.Error_Kind:
		return status(kind)
	case Kind_Wrong_Thread:
		return .WRONG_THREAD
	}
	return {}
}

// The data that an `Error` points at.
@(private)
Error_Data :: struct {
	kind:    Kind,
	// Owned by the memory the error lives in: temp memory, or the allocator
	// of `error_clone`.
	message: string,
}

// A failure: its kind, which gives the status a C function returns or a
// completion carries, and the message its diagnostic shows; nil is success.
// The error and its text live in temp memory, which in an entry point is the
// call's scratch arena: one that is stored or crosses threads is an
// `error_clone`.
Error :: distinct ^Error_Data

// Copies `message`; the error lives in temp memory.
@(private, require_results)
error_make :: proc(kind: mln_style.Error_Kind, message: string) -> Error {
	return error_with_kind(kind, message)
}

// The procs that end in `f` format their message as `fmt.tprintf` does.
@(private, require_results)
error_makef :: proc(kind: mln_style.Error_Kind, format: string, args: ..any) -> Error {
	return error_make(kind, fmt.tprintf(format, ..args))
}

@(private, require_results)
error_invalid_argument :: proc(message: string) -> Error {
	return error_make(.Invalid_Argument, message)
}

@(private, require_results)
error_invalid_argumentf :: proc(format: string, args: ..any) -> Error {
	return error_makef(.Invalid_Argument, format, ..args)
}

@(private, require_results)
error_invalid_state :: proc(message: string) -> Error {
	return error_make(.Invalid_State, message)
}

@(private, require_results)
error_failed :: proc(message: string) -> Error {
	return error_make(.Failed, message)
}

@(private, require_results)
error_failedf :: proc(format: string, args: ..any) -> Error {
	return error_makef(.Failed, format, ..args)
}

@(private, require_results)
error_wrong_thread :: proc(message: string) -> Error {
	return error_with_kind(Kind_Wrong_Thread{}, message)
}

// An error in temp memory with a copy of `message`.
@(private = "file", require_results)
error_with_kind :: proc(kind: Kind, message: string) -> Error {
	data := new(Error_Data, context.temp_allocator)
	data^ = Error_Data {
		kind    = kind,
		message = strings.clone(message, context.temp_allocator),
	}
	return Error(data)
}

// The status, never `.OK`. `self` is not nil.
@(private, require_results)
error_status :: proc(self: Error) -> mln_status {
	return kind_status(self.kind)
}

// A copy of `err` and its message in `allocator` (nil stays nil). Returns
// memory from `allocator`; free it with `error_destroy`.
@(private, require_results)
error_clone :: proc(err: Error, allocator := context.allocator) -> Error {
	if err == nil {
		return nil
	}
	data := new(Error_Data, allocator)
	data^ = Error_Data {
		kind    = err.kind,
		message = strings.clone(err.message, allocator),
	}
	return Error(data)
}

// Frees an error that `error_clone` made in `allocator`, and leaves it nil.
@(private)
error_destroy :: proc(err: ^Error, allocator := context.allocator) {
	if err^ == nil {
		return
	}
	data := err^
	err^ = nil
	delete(data.message, allocator)
	free(data, allocator)
}

// Whether both have the same kind and message. nil equals only nil.
@(private, require_results)
error_equal :: proc(a, b: Error) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.kind == b.kind && a.message == b.message
}

// An error of style or gfx as this package's, with the same kind and message,
// in temp memory. nil maps to nil, so a caller writes `error_from_error(err)
// or_return`.
@(private)
error_from_error :: proc {
	error_from_style_error,
	error_from_gfx_error,
}

@(private = "file", require_results)
error_from_style_error :: proc(error: mln_style.Error) -> Error {
	if error == nil {
		return nil
	}
	return error_make(error.kind, error.message)
}

@(private = "file", require_results)
error_from_gfx_error :: proc(error: mln_gfx.Error) -> Error {
	if error == nil {
		return nil
	}
	return error_make(kind_from_gfx(error.kind), error.message)
}

@(private = "file", require_results)
kind_from_gfx :: proc(kind: mln_gfx.Error_Kind) -> mln_style.Error_Kind {
	switch kind {
	case .Invalid_Argument:
		return .Invalid_Argument
	case .Invalid_State:
		return .Invalid_State
	case .Unsupported:
		return .Unsupported
	case .Failed:
		return .Failed
	case .Not_Found:
		return .Not_Found
	}
	return {}
}
