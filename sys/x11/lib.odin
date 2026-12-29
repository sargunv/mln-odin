// Package mln_sys_x11 has bindings to the system's Xlib and its extensions XKB,
// XInput 2 and RandR, which `load` finds as the program runs, on Linux; on other
// systems the package is empty. `vendor:x11/xlib` has the types and constants,
// and what it lacks of them is here. Its procedures aren't used, as calling one
// links the program with the libraries. Procedures keep their C names without
// the prefix `X`, `Xkb`, `XI` or `XRR`, as fields of `Api`. Only what the windows
// of `examples/desktop` reach is bound.
package mln_sys_x11
