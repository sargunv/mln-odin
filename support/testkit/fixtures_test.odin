#+test
#+private file
package mln_support_testkit

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"

// A file of mln-rs is read from its copy in `upstream/`, one of `third_party/`
// in place.
@(test)
port__testkit__crate_file_finds_the_rust_crates_files :: proc(t: ^testing.T) {
	begin(t)
	path := crate_file("crates/core/style", "Cargo.toml")
	testing.expect(t, strings.has_suffix(path, "/crates/core/style/Cargo.toml"))
	testing.expect(t, strings.has_prefix(path, repo_root()))
	testing.expectf(t, os.exists(path), "%s does not exist", path)

	data, ok := read_crate_file(t, "crates/core/style", "Cargo.toml")
	defer delete(data)
	testing.expect(t, ok)
	testing.expect(t, strings.contains(string(data), `name = "mln-rs-style"`))

	here := crate_file("third_party/earcut", "LICENSE")
	testing.expect_value(t, here, crate_file("", "third_party/earcut/LICENSE"))
	testing.expect_value(
		t,
		here,
		strings.concatenate({repo_root(), "/third_party/earcut/LICENSE"}, context.temp_allocator),
	)
}

// Without an override the repository is the collection root, two levels above
// this package.
@(test)
port__testkit__repo_root_is_the_collection_root :: proc(t: ^testing.T) {
	begin(t)
	run, ok := child_run(t, {"port__testkit__fixture__print_fixture_paths"}, {REPO_ROOT_ENV + "="})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 0, "the child exited with %d:\n%s", run.exit_code, run.output)
	testkit_dir := strings.trim_right(#directory, "/")
	root := strings.trim_suffix(testkit_dir, "/support/testkit")
	testing.expect(t, root != testkit_dir)
	expect_output(t, run, strings.concatenate({"root: ", root, "\n"}, context.temp_allocator))
	expect_output(
		t,
		run,
		strings.concatenate(
			{"crate: ", root, "/upstream/crates/core/engine/tests/fixtures/x.pbf\n"},
			context.temp_allocator,
		),
	)
	expect_output(
		t,
		run,
		strings.concatenate({"package: ", testkit_dir, "/testdata/y.json\n"}, context.temp_allocator),
	)
}

// `MLN_TEST_REPO_ROOT` moves the fixtures of a crate and those of a package to
// that copy of the repository.
@(test)
port__testkit__repo_root_override_moves_every_fixture_path :: proc(t: ^testing.T) {
	begin(t)
	run, ok := child_run(t, {"port__testkit__fixture__print_fixture_paths"}, {REPO_ROOT_ENV + "=/elsewhere/repo"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 0, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "root: /elsewhere/repo\n")
	expect_output(t, run, "crate: /elsewhere/repo/upstream/crates/core/engine/tests/fixtures/x.pbf\n")
	expect_output(t, run, "package: /elsewhere/repo/support/testkit/testdata/y.json\n")
}

@(test)
port__testkit__fixture__print_fixture_paths :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	log.infof("\nroot: %s\n", repo_root())
	log.infof("\ncrate: %s\n", crate_file("crates/core/engine", "tests/fixtures/x.pbf"))
	log.infof("\npackage: %s\n", package_file("testdata/y.json"))
}

// A missing fixture fails the test with its path.
@(test)
port__testkit__read_crate_file_fails_the_test_on_a_missing_file :: proc(t: ^testing.T) {
	begin(t)
	run, ok := child_run(t, {"port__testkit__fixture__read_missing_fixture"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 1, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "could not read the fixture ")
	expect_output(t, run, "/crates/core/style/no-such-fixture.json")
	expect_output(t, run, "read_crate_file returned not ok")
}

@(test)
port__testkit__fixture__read_missing_fixture :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	data, ok := read_crate_file(t, "crates/core/style", "no-such-fixture.json")
	if !ok && data == nil {
		log.info("read_crate_file returned not ok")
	}
}
