#+build js, windows
package mln_sys_platform

import "core:c"

// A Unix descriptor, which only a Unix system hands over.
FD :: distinct c.int

fd_close :: proc(fd: FD) {
}
