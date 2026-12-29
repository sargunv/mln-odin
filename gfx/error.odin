package mln_gfx

import "core:fmt"
import "core:strings"

// The error of the calls that make devices and render targets.
//
// An `Error` pairs an `Error_Kind`, which callers branch on, with a
// message for people. The `Gpu` calls fail with `Gpu_Error` instead.

// What went wrong, as a caller would react to it.
Error_Kind :: enum {
	// An argument is invalid, such as a size the device can't make.
	Invalid_Argument,
	// The call doesn't fit the current state, such as a read before the
	// first frame.
	Invalid_State,
	// The platform, the build or the render target lacks the feature.
	Unsupported,
	// The platform or the graphics driver failed.
	Failed,
	// Nothing matches what the call names, such as a device on a GPU the
	// host doesn't have.
	Not_Found,
}

// What an `Error` points at. Other packages read it through `Error` and make
// it with `error_make` and the procs of each kind.
Error_Data :: struct {
	kind:    Error_Kind,
	// Owned by the memory the error lives in: temp memory, or the allocator
	// of `error_clone`.
	message: string,
}

// A failed call: its `Error_Kind` and a message that says what failed; nil
// is success. The error and its text live in temp memory: a keeper clones it
// with `error_clone`.
Error :: distinct ^Error_Data

// Copies `message`; the error lives in temp memory.
@(require_results)
error_make :: proc(kind: Error_Kind, message: string) -> Error {
	data := new(Error_Data, context.temp_allocator)
	data^ = Error_Data {
		kind    = kind,
		message = strings.clone(message, context.temp_allocator),
	}
	return Error(data)
}

@(require_results)
error_invalid_argument :: proc(message: string) -> Error {
	return error_make(.Invalid_Argument, message)
}

// The procs that end in `f` format their message as `fmt.tprintf` does.
@(require_results)
error_invalid_argumentf :: proc(format: string, args: ..any) -> Error {
	return error_make(.Invalid_Argument, fmt.tprintf(format, ..args))
}

@(require_results)
error_invalid_state :: proc(message: string) -> Error {
	return error_make(.Invalid_State, message)
}

@(require_results)
error_unsupported :: proc(message: string) -> Error {
	return error_make(.Unsupported, message)
}

@(require_results)
error_unsupportedf :: proc(format: string, args: ..any) -> Error {
	return error_make(.Unsupported, fmt.tprintf(format, ..args))
}

@(require_results)
error_failed :: proc(message: string) -> Error {
	return error_make(.Failed, message)
}

@(require_results)
error_failedf :: proc(format: string, args: ..any) -> Error {
	return error_make(.Failed, fmt.tprintf(format, ..args))
}

@(require_results)
error_not_found :: proc(message: string) -> Error {
	return error_make(.Not_Found, message)
}

@(require_results)
error_not_foundf :: proc(format: string, args: ..any) -> Error {
	return error_make(.Not_Found, fmt.tprintf(format, ..args))
}

// A copy of `err` and its message in `allocator` (nil stays nil). Free it with
// `error_destroy`.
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

// Frees an error `error_clone` made in `allocator` and leaves it nil.
error_destroy :: proc(err: ^Error, allocator := context.allocator) {
	if err^ == nil {
		return
	}
	data := err^
	err^ = nil
	delete(data.message, allocator)
	free(data, allocator)
}
