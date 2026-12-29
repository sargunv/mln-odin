#+test
#+private file
#+build linux
package mln_sys_platform

import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
port__platform__a_control_group_and_those_around_it_limit_the_processors :: proc(t: ^testing.T) {
	testkit.begin(t)
	mount := testkit.temp_dir(t)
	in_mount :: proc(mount, path: string) -> string {
		return strings.concatenate({mount, path}, context.temp_allocator)
	}
	testing.expect_value(t, path_make_directories(in_mount(mount, "/a/b")), nil)
	testing.expect_value(t, cgroup_processors(mount, "0::/a/b\n"), max(int))

	testing.expect_value(t, os.write_entire_file(in_mount(mount, "/cpu.max"), "800000 100000\n"), nil)
	testing.expect_value(t, os.write_entire_file(in_mount(mount, "/a/cpu.max"), "350000 100000\n"), nil)
	testing.expect_value(t, os.write_entire_file(in_mount(mount, "/a/b/cpu.max"), "max 100000\n"), nil)
	testing.expect_value(t, cgroup_processors(mount, "12:cpu,cpuacct:/x\n0::/a/b\n"), 3)
	testing.expect_value(t, cgroup_processors(mount, "0::/\n"), 8)
	testing.expect_value(t, cgroup_processors(mount, "1:cpu:/a\n"), max(int))
}
