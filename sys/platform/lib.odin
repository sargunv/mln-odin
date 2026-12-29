// Package platform is what the libraries ask of the operating system: files,
// mapped memory, the C heap, dynamic libraries, threads and what runs as one
// exits, a clock, the process, and the texts of the system's errors. No other
// library file imports core:os, core:sys/posix, core:thread, core:dynlib or
// core:c/libc, so what differs between systems is here, but the C library's math,
// which is in support/math.odin. Unix is in the `_unix`, `_darwin` and
// `_linux` files, Windows in the `_windows` files, the browser, which has no files
// and no threads, in the `_js` files, and the `_stub` files are what the systems
// without a file of their own have.
//
// Files are core:os's, which has them on every system but the browser.
package mln_sys_platform
