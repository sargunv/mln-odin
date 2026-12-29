#+build linux:android
package mln_support_test_host

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/android"
import "core:sys/posix"
import "core:testing"

// The path of what starts this program once more: the script beside the library, which has
// its name without the `.so` and gives it to the test host. Returns memory from
// `allocator`.
@(require_results)
program_path :: proc(allocator := context.allocator) -> (path: string, err: os.Error) {
	arguments, _ := runtime.args__.([]cstring)
	return strings.clone(strings.trim_suffix(string(arguments[0]), ".so"), allocator)
}

// `TestHost.run`: runs the program with the arguments, the first of them this library's
// path, and returns its exit status.
@(export, private = "file")
Java_mlnodin_TestHost_run :: proc "c" (
	env: ^android.JNIEnv,
	_: android.jclass,
	arguments: android.jobjectArray,
) -> android.jint {
	context = runtime.default_context()
	vm: ^android.JavaVM
	if env->GetJavaVM(&vm) == android.JNI_OK {
		android.jni_set_vm(vm)
	}
	// They live as long as the process.
	args := make([]string, env->GetArrayLength(arguments))
	argv := make([]cstring, len(args))
	for &argument, i in argv {
		argument = env->GetStringUTFChars(env->GetObjectArrayElement(arguments, android.jsize(i)), nil)
		args[i] = string(argument)
	}
	runtime.args__ = argv
	os.args = args
	when ODIN_TEST {
		return run_tests(argv[0])
	} else {
		intrinsics.__entry_point()
		return 0
	}
}

when ODIN_TEST {
	// Bionic has no cancellation of threads. core:testing asks for it in a thread that a
	// signal stopped, which waits then until the process ends.
	@(export, private = "file")
	pthread_testcancel :: proc "c" () {
	}

	// core:testing's procedure for the `main` of a test build, which only the compiler can
	// name, and it writes none into a library.
	@(private = "file")
	RUNNER :: "testing::[runner.odin]::runner"

	// The exit status of a run without a runner or without tests.
	@(private = "file")
	NOT_RUN :: 127

	// Runs the tests that the file `<library>.tests` lists, a line for each with its package,
	// its name and the symbol of its procedure. core:testing reads from the arguments which of
	// them to run.
	@(private = "file")
	run_tests :: proc(library: cstring) -> c.int {
		handle := posix.dlopen(library, {.NOW})
		runner := (proc(tests: []testing.Internal_Test) -> bool)(posix.dlsym(handle, RUNNER))
		if runner == nil {
			fmt.eprintfln("test-host: %s", posix.dlerror())
			return NOT_RUN
		}
		list, err := os.read_entire_file(strings.concatenate({string(library), ".tests"}), context.allocator)
		if err != nil {
			fmt.eprintfln("test-host: %s.tests: %s", library, os.error_string(err))
			return NOT_RUN
		}
		tests := make([dynamic]testing.Internal_Test)
		lines := string(list)
		for line in strings.split_lines_iterator(&lines) {
			fields := strings.fields(line)
			procedure := posix.dlsym(handle, strings.clone_to_cstring(fields[2]))
			if procedure == nil {
				fmt.eprintfln("test-host: %s", posix.dlerror())
				return NOT_RUN
			}
			append(&tests, testing.Internal_Test{fields[0], fields[1], testing.Test_Signature(procedure)})
		}
		return 0 if runner(tests[:]) else 1
	}

	// Whether the tested package has a `main`: the compiler takes one only from a program that
	// calls it, and the tests' never do.
	@(private = "file")
	HAS_MAIN :: #config(MLN_TEST_HOST_MAIN, false)

	when HAS_MAIN {
		@(export, private = "file")
		mln_test_host_main :: proc "c" () {
			context = runtime.default_context()
			intrinsics.__entry_point()
		}
	}
}
