#+build darwin, linux, freebsd, openbsd, netbsd
#+test
#+private file
package mln_tools_c_abi_test

// The runner against shell scripts that stand in for the suite and the exit
// programs.
//
// The runner frees nothing and its threads share its allocator: each test gives
// it an arena, which locks, after taking its temporary directory.

import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "mln:support/testkit"

// An executable shell script in the directory.
script :: proc(directory: string, name: string, body: string) -> string {
	path, join_err := os.join_path({directory, name}, context.allocator)
	ensure(join_err == nil)
	write_err := os.write_entire_file(path, strings.concatenate({"#!/bin/sh\n", body, "\n"}))
	ensure(write_err == nil, os.error_string(write_err))
	mode_err := os.change_mode(path, transmute(os.Permissions)u32(0o755))
	ensure(mode_err == nil, os.error_string(mode_err))
	return path
}

@(test)
tests__a_file_runs_together_until_a_case_fails_and_its_later_cases_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	// Unity's listing and results: a.c's second case fails, and c.c crashes.
	suite := script(
		directory,
		"suite",
		`[ -n "$MLN_FFI_TEST_FIXTURE_DIR" ] || exit 1
case "$1 $2" in
    "-l ") printf 'tests/native/%s\n' a.c:one a.c:two a.c:three c.c:crash ;;
    "-f tests/native/a.c")
        echo tests/native/a.c:1:one:PASS
        echo 'tests/native/a.c:2:two:FAIL: expected 1 was 2'
        echo tests/native/a.c:3:three:PASS ;;
    "-f tests/native/c.c") kill -SEGV $$ ;;
    "-n tests/native/a.c:three") echo tests/native/a.c:3:three:IGNORE ;;
esac`,
	)
	files, list_err := list_cases(suite)
	if !testing.expectf(t, list_err == nil, "list_cases: %v", list_err) {
		return
	}
	testing.expect_value(t, files[0].file, "a.c")
	testing.expect(t, slice.equal(files[0].cases[:], []string{"one", "two", "three"}))

	outcomes, alone, file_err := run_file(suite, "a.c", files[0].cases[:])
	if !testing.expectf(t, file_err == nil, "run_file: %v", file_err) {
		return
	}
	one, has_one := outcomes["a.c:one"]
	_, one_passed := one.(Outcome_Pass)
	testing.expect(t, has_one && one_passed)
	two, has_two := outcomes["a.c:two"]
	message, two_failed := two.(Outcome_Fail)
	testing.expect(t, has_two && two_failed && message == "expected 1 was 2")
	testing.expect(t, slice.equal(alone[:], []string{"a.c:three"}))
	three, case_err := run_case(suite, "a.c:three")
	if !testing.expectf(t, case_err == nil, "run_case: %v", case_err) {
		return
	}
	_, three_ignored := three.(Outcome_Ignore)
	testing.expect(t, three_ignored)

	if !testing.expect(t, len(files) > 1) {
		return
	}
	crashed, _, crash_err := run_file(suite, "c.c", files[1].cases[:])
	if !testing.expectf(t, crash_err == nil, "run_file: %v", crash_err) {
		return
	}
	crash, has_crash := crashed["c.c:crash"]
	crash_message, crash_failed := crash.(Outcome_Fail)
	testing.expect(t, has_crash && crash_failed && crash_message == "died of signal 11 before reporting")
}

@(test)
tests__exit_programs_pass_when_they_exit_with_status_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	script(directory, "ok", "exit 0")
	script(directory, "bad", "echo out; echo err >&2; exit 3")
	programs, err := exit_programs(directory)
	if !testing.expectf(t, err == nil, "exit_programs: %v", err) {
		return
	}
	if !testing.expect(t, len(programs) > 1) {
		return
	}
	testing.expect_value(t, run_exit_program(programs[0]), Maybe(string)("exited with status 3: out; err"))
	testing.expect_value(t, run_exit_program(programs[1]), nil)
}

// What the two above don't reach. The texts and statuses are the oracle's for
// the same scripts and arguments.

// A suite whose files end in every way the runner tells apart.
MIXED_SUITE :: `[ -d "$MLN_FFI_TEST_FIXTURE_DIR" ] || exit 1
case "$1 $2" in
    "-l ")
        printf 'tests/native/%s\n' b/z.c:only a.c:one a.c:two a.c:three a.c:four c.c:crash
        printf 'tests/native/%s\n' e.c:a e.c:b e.c:c f.c:u g.c:q j.c:has:colon
        printf 'other/x.c:foo\ntests/native/nocase\ntests/native/h.c:\ntests/native/i.c:cr\r\ntests/native/last.c:nonl' ;;
    "-f tests/native/a.c")
        echo tests/native/a.c:1:one:PASS
        echo 'tests/native/a.c:2:two:FAIL:  expected 1 was 2 (3 ms) '
        echo tests/native/a.c:3:three:PASS ;;
    "-f tests/native/b/z.c") echo 'tests/native/b/z.c:1:only:PASS:extra'; echo err >&2; exit 5 ;;
    "-f tests/native/c.c") kill -SEGV $$ ;;
    "-f tests/native/e.c") echo tests/native/e.c:1:a:FAIL:first; echo tests/native/e.c:1:a:IGNORE:why; echo MLN_TEST_HANG >&2; kill -ABRT $$ ;;
    "-f tests/native/f.c") echo ' tests/native/f.c:1:u:PASS'; echo tests/native/f.c:x:u:PASS ;;
    "-f tests/native/g.c") printf 'tests/native/g.c:12:q:FAIL: bad \377 end' ; echo ' of stdout' >&2 ;;
    "-f tests/native/i.c") printf 'tests/native/i.c:1:cr:PASS\r\n' ;;
    "-f tests/native/last.c") printf 'tests/native/last.c:1:nonl:PASS' ;;
    "-n tests/native/a.c:three") echo tests/native/a.c:3:three:IGNORE ;;
    "-n tests/native/a.c:four") echo tests/native/a.c:4:four:FAIL ;;
    "-n tests/native/e.c:c") echo ' MLN_TEST_HANG'; exit 7 ;;
esac`
MIXED_REPORT :: `14 cases in 9 files: 4 passed, 8 failed, 2 ignored
FAILED: a.c:four: 
FAILED: a.c:two: expected 1 was 2 (3 ms)
FAILED: c.c:crash: died of signal 11 before reporting
FAILED: e.c:b: hung (the suite's watchdog)
FAILED: e.c:c: exited with status 7 before reporting
FAILED: f.c:u: exited with status 0 before reporting
FAILED: g.c:q: bad � end of stdout
FAILED: j.c:has:colon: exited with status 0 before reporting
`

PASSING_SUITE :: `case "$1 $2" in
    "-l ") echo tests/native/p.c:one ;;
    *) echo tests/native/p.c:1:one:PASS ;;
esac`
PASSED :: "1 cases in 1 files: 1 passed, 0 failed, 0 ignored\n"

USAGE_TEXT :: `usage: c-abi-test <suite> [--exit-programs <dir>] [--jobs <n>]

<suite> is the suite binary, mln_native_abi_tests. --exit-programs names the
directory of the exit programs to run, and --jobs how many test files or exit
programs to run at once (0, the default, for one per CPU).
`

// The variable that gives a child run the program's arguments, one per line.
ARGS_ENV :: "MLN_C_ABI_TEST_ARGS"

// The program's run with the arguments, in a child: what it writes to stdout
// and to stderr, and its exit status.
expect_main :: proc(
	t: ^testing.T,
	arguments: []string,
	stdout, stderr: string,
	exit_code: int,
	loc := #caller_location,
) {
	exe, exe_err := os.get_executable_path(context.temp_allocator)
	testing.expect_value(t, exe_err, nil, loc = loc)
	joined := strings.join(arguments, "\n", context.temp_allocator)
	child := command(exe)
	command_args(&child, {"-tests:port__main__child"})
	child.env = slice.concatenate(
		[][]string {
			child.env,
			{testkit.CHILD_RUN_ENV + "=1", strings.concatenate({ARGS_ENV, "=", joined}, context.temp_allocator)},
		},
		context.temp_allocator,
	)
	out, err, state, run_err := command_output(child, os.TIMEOUT_INFINITE)
	testing.expect_value(t, run_err, nil, loc = loc)
	testing.expect_value(t, string(out[:]), stdout, loc = loc)
	// The child's test runner logs to stderr too, before or after `main` does.
	testing.expectf(
		t,
		strings.contains(string(err[:]), stderr),
		"%q wrote to stderr:\n%s",
		arguments,
		string(err[:]),
		loc = loc,
	)
	testing.expect(t, stderr != "" || !strings.contains(string(err[:]), "c-abi-test"), loc = loc)
	status, _ := state.?
	testing.expect_value(t, status.signal, 0, loc = loc)
	testing.expect_value(t, status.exit_code, exit_code, loc = loc)
}

// The child's side of `expect_main`, nothing in any other run.
@(test)
port__main__child :: proc(t: ^testing.T) {
	testkit.begin(t)
	joined, set := os.lookup_env(ARGS_ENV, context.temp_allocator)
	if !testkit.in_child_run() || !set {
		return
	}
	arguments := make([dynamic]string, context.temp_allocator)
	append(&arguments, "c-abi-test")
	if joined != "" {
		append(&arguments, ..strings.split(joined, "\n", context.temp_allocator))
	}
	os.args = arguments[:]
	// `main` restores the action its children start with.
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
	main()
	os.exit(0)
}

@(test)
port__main__reports_every_case_and_exit_program :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	suite := script(directory, "suite", MIXED_SUITE)
	passing := script(directory, "passing", PASSING_SUITE)
	failing := script(directory, "failing", `case $1 in -l) echo tests/native/p.c:one ;; *) exit 4 ;; esac`)
	ignoring := script(
		directory,
		"ignoring",
		`case $1 in -l) echo tests/native/p.c:one ;; *) echo tests/native/p.c:1:one:IGNORE ;; esac`,
	)
	good := strings.concatenate({directory, "/good"})
	testing.expect_value(t, os.make_directory(good), nil)
	script(good, "a", "exit 0")
	script(good, "b", "exit 0")
	bad := strings.concatenate({directory, "/bad"})
	testing.expect_value(t, os.make_directory(bad), nil)
	script(bad, "ok", "exit 0")
	script(bad, "Zed", "exit 1")
	script(bad, "lines", `printf ' a\r\nb\n\nc\240 \n'; exit 2`)
	script(bad, "pipe", "kill -PIPE $$; exit 0")
	// Any of the three execute bits makes a program, also one we can't run.
	group := script(bad, "group", "exit 0")
	testing.expect_value(t, os.change_mode(group, transmute(os.Permissions)u32(0o610)), nil)

	expect_main(t, {suite}, MIXED_REPORT, "", 1)
	expect_main(t, {suite, "--jobs", "1"}, MIXED_REPORT, "", 1)
	expect_main(t, {passing}, PASSED, "", 0)
	expect_main(t, {ignoring}, "1 cases in 1 files: 0 passed, 0 failed, 1 ignored\n", "", 0)
	FAILED :: "1 cases in 1 files: 0 passed, 1 failed, 0 ignored\nFAILED: p.c:one: exited with status 4 before reporting\n"
	GOOD :: "2 exit programs: 2 passed, 0 failed\n"
	expect_main(t, {passing, "--exit-programs", good}, PASSED + GOOD, "", 0)
	expect_main(t, {failing, "--exit-programs", good}, FAILED + GOOD, "", 1)
	expect_main(
		t,
		{strings.concatenate({"--exit-programs=", bad, "/"}), "--jobs=3", passing},
		strings.concatenate(
			{
				PASSED,
				"5 exit programs: 1 passed, 4 failed\n",
				"FAILED: exit/Zed.c: exited with status 1\n",
				"FAILED: exit/group.c: ",
				group,
				": Permission denied (os error 13)\n",
				"FAILED: exit/lines.c: exited with status 2: a\r; b; ; c\ufffd\n",
				"FAILED: exit/pipe.c: died of signal 13\n",
			},
		),
		"",
		1,
	)
}

@(test)
port__main__reads_its_arguments :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	suite := script(directory, "suite", PASSING_SUITE)

	for jobs in ([]string{"0", "+2", "18446744073709551615"}) {
		expect_main(t, {"--jobs", jobs, suite}, PASSED, "", 0)
	}
	for jobs in ([]string{"", "+", "-1", " 1", "1x", "18446744073709551616"}) {
		expect_main(t, {suite, strings.concatenate({"--jobs=", jobs})}, "", USAGE_TEXT, 1)
	}
	expect_main(t, {suite, "-h"}, USAGE_TEXT, "", 0)
	expect_main(t, {"--help"}, USAGE_TEXT, "", 0)
	for arguments in ([][]string{{}, {suite, suite}, {suite, "--jobs"}, {suite, "--exit-programs"}, {suite, "--other"}, {"-x"}, {"-h=x"}, {"--exit-programs", directory}}) {
		expect_main(t, arguments, "", USAGE_TEXT, 1)
	}
	// Only a `--` flag is split at its `=`.
	expect_main(t, {"a=b"}, "", "c-abi-test: a=b: No such file or directory (os error 2)\n", 1)
}

@(test)
port__main__says_why_it_could_not_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	// `run` names the suite by its canonical path.
	canonical, canonical_err := os.get_absolute_path(directory, context.allocator)
	testing.expect_value(t, canonical_err, nil)
	message :: proc(parts: ..string) -> string {
		return strings.concatenate({"c-abi-test: ", strings.concatenate(parts), "\n"})
	}

	expect_main(t, {"", "--jobs=1"}, "", message(": No such file or directory (os error 2)"), 1)
	suite := script(directory, "failing", "echo tests/native/a.c:one; exit 3")
	expect_main(t, {suite}, "", message(canonical, "/failing -l exited with status 3"), 1)
	suite = script(directory, "killed", "kill -TERM $$")
	expect_main(t, {suite}, "", message(canonical, "/killed -l died of signal 15"), 1)
	suite = script(directory, "empty", "echo none")
	expect_main(t, {suite}, "", message(canonical, "/empty -l listed no cases"), 1)
	suite = script(directory, "denied", "exit 0")
	testing.expect_value(t, os.change_mode(suite, transmute(os.Permissions)u32(0o644)), nil)
	expect_main(t, {suite}, "", message(canonical, "/denied: Permission denied (os error 13)"), 1)
	// A file that stops being executable once the suite is listed.
	suite = script(directory, "once", `case $1 in -l) echo tests/native/a.c:one; chmod 644 "$0" ;; esac`)
	expect_main(t, {suite}, "", message(canonical, "/once: Permission denied (os error 13)"), 1)
	suite = script(
		directory,
		"alone",
		`case $1 in -l) printf 'tests/native/%s\n' a.c:one a.c:two ;; -f) chmod 644 "$0" ;; esac`,
	)
	expect_main(t, {suite}, "", message(canonical, "/alone: Permission denied (os error 13)"), 1)

	suite = script(directory, "passing", PASSING_SUITE)
	expect_main(t, {suite, "--exit-programs="}, PASSED, message(": No such file or directory (os error 2)"), 1)
	missing := strings.concatenate({directory, "/missing"})
	expect_main(
		t,
		{suite, "--exit-programs", missing},
		PASSED,
		message(missing, ": No such file or directory (os error 2)"),
		1,
	)
	// Neither a directory, a link to nothing nor a plain file is a program.
	other := strings.concatenate({directory, "/other"})
	testing.expect_value(t, os.make_directory(other), nil)
	testing.expect_value(t, os.make_directory(strings.concatenate({other, "/directory"})), nil)
	testing.expect_value(t, testkit.symlink("nothing", strings.concatenate({other, "/link"})), nil)
	testing.expect_value(t, os.write_entire_file(strings.concatenate({other, "/plain"}), ""), nil)
	expect_main(t, {suite, "--exit-programs", other}, PASSED, message(other, " has no exit programs"), 1)
}

@(test)
port__list_cases__sorts_the_files_and_keeps_their_cases_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	suite := script(directory, "suite", `printf 'tests/native/%s\n' b.c:z a/c.c:y b.c:x B.c:w b.c:z`)

	files, err := list_cases(suite)
	if !testing.expectf(t, err == nil, "list_cases: %v", err) || !testing.expect_value(t, len(files), 3) {
		return
	}
	testing.expect_value(t, files[0].file, "B.c")
	testing.expect_value(t, files[1].file, "a/c.c")
	testing.expect_value(t, files[2].file, "b.c")
	testing.expect(t, slice.equal(files[2].cases[:], []string{"z", "x", "z"}))
}

@(test)
port__run_with_timeout__kills_what_runs_past_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Its pipes reach their end, and this test its own, only once it's killed.
	directory := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	sleeper := script(directory, "sleeper", "exec sleep 3600")
	output, status, err := run_with_timeout(command(sleeper), time.Millisecond)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, output, "")
	_, exited := status.?
	testing.expect(t, !exited)
}

// A script without a `#!` line is the shell's, as `posix_spawnp` has it.
@(test)
port__run_exit_program__runs_a_script_that_names_no_interpreter :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	program := strings.concatenate({directory, "/bare"})
	executable := os.Permissions_Read_All + os.Permissions_Execute_All
	testing.expect_value(t, os.write_entire_file(program, "echo \"$0\"; exit 5\n", executable), nil)
	expected := strings.concatenate({"exited with status 5: ", program})
	testing.expect_value(t, run_exit_program(program), Maybe(string)(expected))
}

// The low byte of what a process passes to `exit` is its status.
@(test)
port__run_exit_program__reads_an_exit_status_as_a_byte :: proc(t: ^testing.T) {
	testkit.begin(t)
	STATUS_ENV :: "MLN_C_ABI_TEST_STATUS"
	if testkit.in_child_run() {
		// A shell's `exit` cuts the status itself.
		status, _ := strconv.parse_int(os.get_env(STATUS_ENV, context.temp_allocator))
		posix._exit(i32(status))
	}
	directory := testkit.temp_dir(t)
	exe, exe_err := os.get_executable_path(context.temp_allocator)
	testing.expect_value(t, exe_err, nil)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	for status, i in ([]string{"256", "300", "-1"}) {
		program := script(
			directory,
			status,
			strings.concatenate(
				{
					STATUS_ENV,
					"=",
					status,
					" ",
					testkit.CHILD_RUN_ENV,
					"=1 exec '",
					exe,
					"' -tests:",
					#procedure,
					" 2>&-",
				},
			),
		)
		expected := []Maybe(string){nil, "exited with status 44", "exited with status 255"}
		testing.expect_value(t, run_exit_program(program), expected[i])
	}
}

@(test)
port__command__sets_the_fixture_directory_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	VARIABLE :: "MLN_FFI_TEST_FIXTURE_DIR"
	if !testkit.in_child_run() {
		run, ok := testkit.child_run(t, {#procedure}, {VARIABLE + "=/inherited"})
		if ok {
			testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		}
		return
	}
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	output, _, err := run_with_timeout(command("/usr/bin/env"), time.Minute)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, strings.count(output, VARIABLE + "="), 1)
	testing.expect(t, strings.contains(output, "/tools/c-abi-test/testdata/tests/native/fixtures\n"))
	testing.expect(t, !strings.contains(output, "/inherited"))
	testing.expect(t, strings.contains(output, "PATH="))
}

// The listing gets no stdin, and every other run this process's.
@(test)
port__run_with_timeout__passes_stdin_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		run, ok := testkit.child_run(t, {#procedure})
		if ok {
			testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		}
		return
	}
	directory := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	typed := strings.concatenate({directory, "/typed"})
	testing.expect_value(t, os.write_entire_file(typed, "tests/native/typed.c:one\n"), nil)
	input, open_err := os.open(typed)
	testing.expect_value(t, open_err, nil)
	defer os.close(input)
	testing.expect(t, posix.dup2(posix.FD(os.fd(input)), posix.STDIN_FILENO) != -1)

	suite := script(directory, "suite", "cat; echo tests/native/a.c:one")
	files, err := list_cases(suite)
	testing.expect_value(t, err, nil)
	testing.expect(t, len(files) == 1 && files[0].file == "a.c")
	testing.expect_value(
		t,
		run_exit_program(script(directory, "reads", "cat; exit 1")),
		Maybe(string)("exited with status 1: tests/native/typed.c:one"),
	)
}
