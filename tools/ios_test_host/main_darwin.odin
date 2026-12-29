// Runs the programs that are built for iOS, tests and suites, in an iOS simulator or on an iPhone.
// tools/test_runner and `build.sh render-test --ios` start it, in one of two ways:
//
//	ios-test-host --exec <directory> <program> [arguments]
//
// becomes the program in the directory: `simctl spawn` starts a program in the simulator's data
// directory, and a simulator has no shell that would change to another. MLN_IOS_PID_FILE names a
// file for the program's process id, which is also this one's, for who has to end it.
//
//	<the app> <directory> <library> [arguments]
//
// The app loads the program, linked as a library that exports its `main`, into its own process
// once it is in the foreground, and calls that `main` in the directory, off the main thread. The
// program then runs as an app's code does: where iOS runs no other executable and gives the GPU
// only to an app in the foreground, as on an iPhone, and with UIKit on the main thread. A
// directory that isn't absolute is one of the app's bundle, and a library that isn't one of its
// Frameworks. The app exits with what `main` returns.
//
// `linker` in this directory links programs for both, and `Info.plist` is the app's.
package mln_tools_ios_test_host

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// The exit status when the program doesn't run.
@(private)
NOT_RUN :: 127

@(private)
main :: proc() {
	if len(os.args) >= 4 && os.args[1] == "--exec" {
		exec(os.args[2], os.args[3:])
	}
	if len(os.args) < 3 {
		fmt.eprintln("ios-test-host: --exec <directory> <program> [arguments], or <directory> <library> [arguments]")
		os.exit(NOT_RUN)
	}
	app_run()
}

// Turns this process into `arguments[0]` with the arguments, in `directory`.
@(private = "file")
exec :: proc(directory: string, arguments: []string) -> ! {
	if pid_file, set := os.lookup_env("MLN_IOS_PID_FILE", context.allocator); set {
		if err := os.write_entire_file(pid_file, transmute([]u8)fmt.tprintln(posix.getpid())); err != nil {
			fmt.eprintfln("ios-test-host: %s: %s", pid_file, os.error_string(err))
			os.exit(NOT_RUN)
		}
	}
	change_directory(directory)
	argv := c_strings(arguments)
	posix.execv(argv[0], raw_data(argv))
	fmt.eprintfln("ios-test-host: %s: %s", arguments[0], posix.strerror(posix.errno()))
	os.exit(NOT_RUN)
}

// Ends the process when it can't.
@(private)
change_directory :: proc(directory: string) {
	if posix.chdir(strings.clone_to_cstring(directory)) != .OK {
		fmt.eprintfln("ios-test-host: %s: %s", directory, posix.strerror(posix.errno()))
		os.exit(NOT_RUN)
	}
}

// The arguments as `main` takes them, with a nil after the last, which the slice leaves out. They live
// as long as the process.
@(private)
c_strings :: proc(arguments: []string) -> []cstring {
	argv := make([]cstring, len(arguments) + 1)
	for argument, i in arguments {
		argv[i] = strings.clone_to_cstring(argument)
	}
	return argv[:len(arguments)]
}

// What a program's `main` is to the C runtime.
@(private)
C_Main :: #type proc "c" (argc: c.int, argv: [^]cstring) -> c.int
