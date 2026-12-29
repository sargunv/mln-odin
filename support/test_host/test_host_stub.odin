#+build !linux:android
package mln_support_test_host

import "core:os"

// The path of what starts this program once more. Returns memory from `allocator`.
@(require_results)
program_path :: proc(allocator := context.allocator) -> (path: string, err: os.Error) {
	return os.get_executable_path(allocator)
}
