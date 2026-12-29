package mln_engine

import "base:intrinsics"
import win32 "core:sys/windows"

// What a library thread does first and last on Windows, for hosts that run a Java
// VM.

// Commits the stack that a library thread needs before it calls Java, as its
// first work.
//
// A call into Java from a native thread touches the stack some pages below, which
// the VM's guard code answers for a thread it doesn't know by committing the page
// itself. That takes away the thread's guard page (JDK-8394484), and the next
// native call that needs more stack crashes the process. With the pages below
// committed already, the VM finds no page to commit.
//
// It can go once every supported JDK, from 25 on, has that fixed.
@(private)
library_thread_begin :: proc "contextless" () {
	#force_no_inline stack_commit()
}

@(private = "file")
STACK_COMMIT :: 256 * 1024

// The compiler probes a frame of more than a page from its top down, a page at a
// time, which is how the system commits a stack and moves its guard page.
@(private = "file")
stack_commit :: proc "contextless" () {
	pages: [STACK_COMMIT]u8 = ---
	intrinsics.volatile_store(&pages[0], 0)
}

// Detaches the thread from the process's Java VM, if there is one, as its last
// work. For a thread that the VM never attached it does nothing.
//
// The VM attaches a thread at its first call into Java, and detaches it as the
// thread exits, while the system holds the lock of its loader. It waits there for
// a safepoint, which can wait for a Java thread that has just started and needs
// that lock: the whole VM stops for good.
@(private)
library_thread_end :: proc "contextless" () {
	// JNI's `JNIInvokeInterface_`, up to what this calls.
	Invoke_Interface :: struct {
		reserved:              [3]rawptr,
		destroy_java_vm:       rawptr,
		attach_current_thread: rawptr,
		detach_current_thread: proc "system" (vm: ^Java_Vm) -> i32,
	}
	// JNI's `JavaVM`.
	Java_Vm :: struct {
		functions: ^Invoke_Interface,
	}
	Get_Created_Java_Vms :: #type proc "system" (vms: ^^Java_Vm, room: i32, count: ^i32) -> i32

	module := win32.GetModuleHandleW("jvm.dll")
	if module == nil {
		return
	}
	get_created := Get_Created_Java_Vms(win32.GetProcAddress(module, "JNI_GetCreatedJavaVMs"))
	if get_created == nil {
		return
	}
	vm: ^Java_Vm
	count: i32
	if get_created(&vm, 1, &count) != 0 || count < 1 || vm == nil {
		return
	}
	vm.functions.detach_current_thread(vm)
}
