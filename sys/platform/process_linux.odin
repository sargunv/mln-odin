package mln_sys_platform

import "base:runtime"
import "core:os"
import "core:strconv"
import "core:strings"

// How many threads the process may run at once: the processors that it may use, or
// fewer where a control group, such as a container's, limits its time on them. 0 if
// the system can't say.
processor_count :: proc() -> int {
	count := os.get_processor_core_count()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	groups, err := os.read_entire_file("/proc/self/cgroup", context.temp_allocator)
	if err != nil {
		return count
	}
	return min(count, max(cgroup_processors("/sys/fs/cgroup", string(groups)), 1))
}

// How many processors' time the control group that `groups` names, a text as
// `/proc/self/cgroup` has, and those that it is in allow: the largest integer without a
// limit, or with one that only version 1 of control groups has. `mount` is where the
// groups' files are.
@(private, require_results)
cgroup_processors :: proc(mount, groups: string) -> int {
	groups := groups
	allowed := max(int)
	for line in strings.split_lines_iterator(&groups) {
		// The one of version 2: no hierarchy's number and no controllers.
		if !strings.has_prefix(line, "0::/") {
			continue
		}
		group := strings.trim_right(line[len("0::"):], "/")
		for {
			path := strings.concatenate({mount, group, "/cpu.max"}, context.temp_allocator)
			if limit, err := os.read_entire_file(path, context.temp_allocator); err == nil {
				// Microseconds, or "max", in each period of so many.
				quota, _, period := strings.partition(strings.trim_space(string(limit)), " ")
				time, is_limited := strconv.parse_int(quota, 10)
				of, is_period := strconv.parse_int(period, 10)
				if is_limited && is_period && of > 0 {
					allowed = min(allowed, time / of)
				}
			}
			if group == "" {
				return allowed
			}
			group = group[:strings.last_index_byte(group, '/')]
		}
	}
	return allowed
}
