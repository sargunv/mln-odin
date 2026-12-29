#+test
#+private file
package mln_ffi_c

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

when ODIN_OS == .Darwin {
	foreign import pthread "system:System"
} else {
	foreign import pthread "system:c"
}

@(default_calling_convention = "c")
foreign pthread {
	// Writes the name of `thread` and a NUL to the `len` bytes at `name`.
	pthread_getname_np :: proc(thread: posix.pthread_t, name: [^]u8, len: c.size_t) -> posix.Errno ---
}

@(test)
parse_thread__tests__work_runs_on_one_thread_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	Named :: struct {
		index: int,
		name:  string, // Owned.
	}
	names := make([dynamic]Named)
	defer {
		for named in names {
			delete(named.name)
		}
		delete(names)
	}
	for index in 0 ..< 3 {
		named, err := run(support.task_make(index, proc(index: ^int, named: ^Named) {
				named.index = index^
				buf: [64]u8
				if pthread_getname_np(posix.pthread_self(), &buf[0], len(buf)) == .NONE {
					named.name = strings.clone(string(cstring(&buf[0])))
				}
			}))
		testing.expect(t, err == nil)
		append(&names, named)
	}
	testing.expect_value(t, len(names), 3)
	for named, i in names {
		testing.expect_value(t, named.index, i)
		testing.expect_value(t, named.name, "mln-parse")
	}
}

@(test)
parse_thread__tests__the_deepest_json_parses :: proc(t: ^testing.T) {
	testkit.begin(t)
	// serde_json's recursion limit.
	depth := 127
	json_ := fmt.tprintf(
		"%s1%s",
		strings.repeat("[", depth, context.temp_allocator),
		strings.repeat("]", depth, context.temp_allocator),
	)
	parsed, err := run(support.task_make(json_, proc(json_: ^string, parsed: ^bool) {
				value, parse_err := serde_json.from_str(json_^)
				serde_json.value_destroy(&value)
				parsed^ = parse_err == nil
			}))
	testing.expect(t, err == nil)
	testing.expect(t, parsed)
}

@(test)
parse_thread__tests__nested_run_on_parse_thread_executes_inline_without_deadlocking :: proc(t: ^testing.T) {
	testkit.begin(t)
	Nested :: struct {
		value: int,
		err:   Error,
	}
	nested, err := run(support.task_from_proc(proc(nested: ^Nested) {
			nested.value, nested.err = run(support.task_from_proc(proc(value: ^int) {
					value^ = 42
				}))
		}))
	testing.expect(t, err == nil)
	testing.expect(t, nested.err == nil)
	testing.expect_value(t, nested.value, 42)
}

// What the work allocates, and the error it returns in temp memory, are the
// caller's.
@(test)
port__parse_thread__work_allocates_from_its_caller :: proc(t: ^testing.T) {
	testkit.begin(t)
	Parsed :: struct {
		text: string,
		err:  Error,
	}
	parsed, err := run(support.task_from_proc(proc(parsed: ^Parsed) {
			parsed.text = strings.clone("owned")
			parsed.err = error_make(.Busy, "in temp memory")
		}))
	testing.expect(t, err == nil)
	defer delete(parsed.text)
	testing.expect_value(t, parsed.text, "owned")
	// Another job doesn't disturb it.
	_, err = run(support.task_from_proc(proc(value: ^int) {
			_ = fmt.tprintf("another %d", 7)
			value^ = 7
		}))
	testing.expect(t, err == nil)
	if !testing.expect(t, parsed.err != nil) {
		return
	}
	testing.expect_value(t, error_status(parsed.err), mln_status.BUSY)
	testing.expect_value(t, parsed.err.message, "in temp memory")
}
