#+build !windows
package mln_support_testkit

import "core:os"

// Makes the symbolic link `link` to `target`.
symlink :: proc(target, link: string) -> os.Error {
	return os.symlink(target, link)
}
