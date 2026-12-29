package mln_sys_platform

import "core:sync"
import win32 "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"
foreign import ntdll "system:ntdll.lib"

// What core:sys/windows lacks.
@(private = "file", default_calling_convention = "system")
foreign kernel32 {
	// <fibersapi.h>: a slot for a value of each thread, or of each fiber where a
	// host uses those, whose `callback` gets every value but nil as its owner ends.
	FlsAlloc :: proc(callback: proc "system" (value: rawptr)) -> win32.DWORD ---
	FlsSetValue :: proc(index: win32.DWORD, value: rawptr) -> win32.BOOL ---
	// <libloaderapi.h>
	GetModuleHandleExW :: proc(flags: win32.DWORD, name: rawptr, module: ^win32.HMODULE) -> win32.BOOL ---
}
@(private = "file", default_calling_convention = "system")
foreign ntdll {
	// Whether the process is ending.
	RtlDllShutdownInProgress :: proc() -> win32.BOOLEAN ---
}

@(private = "file")
FLS_OUT_OF_INDEXES :: ~win32.DWORD(0)
@(private = "file")
GET_MODULE_HANDLE_EX_FLAG_PIN :: 1
@(private = "file")
GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS :: 4

@(private = "file")
exit_once: sync.Once
@(private = "file")
exit_index: win32.DWORD = FLS_OUT_OF_INDEXES // written once, under exit_once
@(private = "file")
exit_run: proc "c" (_: rawptr) // written once, under exit_once

// Calls `run(nil)` as the calling thread exits, its `@(thread_local)` variables
// still as the thread left them. Not from a `run` itself. `run` is the same
// procedure for every call.
//
// No thread's runs when the process ends. On a thread that a host has turned into
// a fiber, it runs as that fiber is deleted. Not ok when the process is out of
// slots for thread-local values.
//
// The first call keeps the DLL that this is in loaded until the process ends:
// the system would call the code of an unloaded one as a thread exits.
thread_at_exit :: proc(run: proc "c" (_: rawptr)) -> (ok: bool) {
	run := run
	sync.once_do(&exit_once, proc "contextless" (data: rawptr) {
			exit_run = (^proc "c" (_: rawptr))(data)^
			module: win32.HMODULE
			GetModuleHandleExW(
				GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
				rawptr(on_exit),
				&module,
			)
			exit_index = FlsAlloc(on_exit)
		}, &run)
	// Any value but nil makes the thread's exit call `on_exit`.
	return exit_index != FLS_OUT_OF_INDEXES && bool(FlsSetValue(exit_index, &exit_index))
}

// The process ends its other threads first, wherever they are, so a lock that
// `run` takes may never be released: the thread that ends the process skips it.
@(private = "file")
on_exit :: proc "system" (_: rawptr) {
	if !RtlDllShutdownInProgress() {
		exit_run(nil)
	}
}
