package mln_sys_darwin

// `core:sys/darwin/CoreFoundation` binds libdispatch's functions
// (`dispatch_async_f`, `dispatch_sync_f`, `dispatch_queue_create`, ...) but not
// the main queue, which C reaches through an inline function over a global of
// libSystem.

import CF "core:sys/darwin/CoreFoundation"

foreign import libsystem "system:System"

@(default_calling_convention = "c")
foreign libsystem {
	_dispatch_main_q: CF.dispatch_queue_s
}

// The serial queue of the main thread, which runs its work while the main
// thread runs `dispatch_main` or its run loop. Never released.
dispatch_get_main_queue :: proc "contextless" () -> CF.dispatch_queue_main_t {
	return &_dispatch_main_q
}
