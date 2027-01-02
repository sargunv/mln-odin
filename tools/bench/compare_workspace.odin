package mln_tools_bench

// The base's checkout, harness overlay, builds through the build driver,
// file locking, and kept-sample storage for benchmark comparisons.
//
// Both sides are built by this checkout's `build.sh bench --build`, for
// the collection of whichever tree it builds. The harness is
// `tools/bench`, with the fixture manifest that it embeds
// (`upstream/tools/bench/fixtures.json`), and the libraries' `bench` files.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// The fixture manifest that the harness embeds, in a checkout.
@(private)
FIXTURES :: "upstream/tools/bench/fixtures.json"

// `path` in `dir`, in temp memory.
@(private, require_results)
join :: proc(dir, path: string) -> string {
	return support.path_join(dir, path, context.temp_allocator)
}

// Whether the checkout at `root` has a harness.
@(private, require_results)
has_harness :: proc(root: string) -> bool {
	return os.exists(join(root, "tools/bench/config.odin"))
}

// Returns the already-built benchmark binary when this process was built by
// the build driver with its release flags, avoiding a redundant build;
// otherwise builds this checkout.
@(private, require_results)
current_binary :: proc(root: string) -> (binary: string, err: Maybe(string)) {
	if ODIN_DISABLE_ASSERT && MLN_BENCH_HARNESS != "" && check_build() == nil {
		path, path_err := os.get_executable_path(context.allocator)
		if path_err != nil {
			return "", common.io_error_text(path_err)
		}
		return path, nil
	}
	fmt.eprintln("mln-bench: building this checkout")
	return build(root, root, nil, nil)
}

// Builds the harness of the checkout at `collection`, with the build driver and release flags of the checkout at
// `root`, with this process's compiler, and the harness's `features`: nil, or
// "layout-probe" for `FEATURE_LAYOUT_PROBE`. Returns the binary, in
// `target_dir` if there is one.
@(private, require_results)
build :: proc(
	root: string,
	collection: string,
	target_dir: Maybe(string),
	features: Maybe(string),
) -> (
	binary: string,
	err: Maybe(string),
) {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, "sh", join(root, "build.sh"), "--root", collection, "bench", "--build")
	// nil: this process's own, with the compiler that `ODIN` names.
	env: []string
	if dir, ok := target_dir.?; ok {
		own, env_err := os.environ(context.temp_allocator)
		common.path_error("the environment", env_err) or_return
		vars := make([dynamic]string, 0, len(own) + 1, context.temp_allocator)
		for var in own {
			if !strings.has_prefix(var, "MLN_ODIN_OUT=") {
				append(&vars, var)
			}
		}
		append(&vars, strings.concatenate({"MLN_ODIN_OUT=", dir}, context.temp_allocator))
		env = vars[:]
	}
	if feature, ok := features.?; ok {
		append(&command, strings.concatenate({"--", feature}, context.temp_allocator))
	}
	status, output, output_err := common.command_output(
		{working_dir = root, command = command[:], env = env, stderr = os.stderr},
	)
	common.path_error("sh", output_err) or_return
	if status != 0 {
		return "", fmt.tprintf("building %s failed", collection)
	}
	// The path is the last line that the build driver prints.
	rest := support.string_from_utf8_lossy(output, context.temp_allocator)
	printed := ""
	for line in support.lines_next(&rest) {
		if line != "" {
			printed = line
		}
	}
	if printed == "" {
		return "", fmt.tprintf("building %s gave no mln-bench binary", collection)
	}
	return strings.clone(printed), nil
}

// The flags that both sides build with, the `RELEASE_FLAGS` line of the build
// driver of the checkout at `root`, for `samples_name`.
@(private, require_results)
release_flags :: proc(root: string) -> (flags: string, err: Maybe(string)) {
	path := join(root, "build.sh")
	contents := read(path) or_return
	rest := string(contents)
	for line in support.lines_next(&rest) {
		if value, found := support.strip_prefix(line, "RELEASE_FLAGS="); found {
			value = support.trim_end_matches(support.trim_start_matches(value, "\""), "\"")
			return strings.clone(value), nil
		}
	}
	return "", fmt.tprintf("%s sets no RELEASE_FLAGS", path)
}

// Copies the binary `built` to `kept`, unless it holds the same already,
// and returns `kept`.
@(private, require_results)
keep_binary :: proc(built, kept: string) -> (path: string, err: Maybe(string)) {
	common.make_parent_directory(kept) or_return
	contents := read(built) or_return
	write_if_changed(kept, contents) or_return
	info, info_err := os.stat(built, context.temp_allocator)
	common.path_error(built, info_err) or_return
	common.path_error(kept, os.change_mode(kept, info.mode)) or_return
	return strings.clone(kept), nil
}

// Whether the harness of the checkout at `tree` has the layout probe: its
// `config.odin` reads `MLN_BENCH_LAYOUT_PROBE`.
@(private, require_results)
has_layout_probe :: proc(tree: string) -> bool {
	config, err := read(join(tree, "tools/bench/config.odin"))
	return err == nil && strings.contains(string(config), "MLN_BENCH_LAYOUT_PROBE")
}

// Whether the clone at `tree` has `commit` checked out.
@(private = "file", require_results)
is_at :: proc(tree, commit: string) -> bool {
	head, err := git(tree, {"rev-parse", "HEAD"})
	return err == nil && head == commit
}

// Checks `commit` out at `tree`, a clone that borrows the objects of the
// checkout's repository, which keeps no record of it as it does of a worktree, and
// with `overlay` lays this checkout's harness over it: `tools/bench`, the
// fixture manifest it embeds, and each library's `bench` files, in place of all
// that the commit has in the same directory; a directory whose `bench` files
// only the commit has goes back to the commit's. A file is written only where
// its contents differ.
//
// The error text lives in temp memory.
@(private, require_results)
prepare_tree :: proc(root, tree, commit: string, overlay: bool) -> (err: Maybe(string)) {
	if os.is_directory(join(tree, ".git")) {
		// With the overlay, the tree keeps the harness of the last
		// comparison when it has the commit already. Without, it goes back
		// to the commit's: checking out writes only the files that differ.
		if !overlay || !is_at(tree, commit) {
			_ = git(tree, {"checkout", "-q", "--force", "--detach", commit}) or_return
			_ = git(tree, {"clean", "-q", "-d", "--force"}) or_return
		}
	} else {
		if os.exists(tree) {
			common.path_error(tree, os.remove_all(tree)) or_return
		}
		_ = git(root, {"clone", "-q", "--shared", "--no-checkout", ".", tree}) or_return
		_ = git(tree, {"checkout", "-q", "--detach", commit}) or_return
	}
	if overlay {
		sync_dir(join(root, "tools/bench"), join(tree, "tools/bench")) or_return
		if os.is_file(join(root, FIXTURES)) {
			contents := read(join(root, FIXTURES)) or_return
			common.make_parent_directory(join(tree, FIXTURES)) or_return
			write_if_changed(join(tree, FIXTURES), contents) or_return
		}
		modules := bench_modules(root) or_return
		// The directories that this checkout has `bench` files in, whose files
		// belong together: one that only the commit has is removed.
		overlaid := make([dynamic]string, context.temp_allocator)
		for module in modules {
			parent, _ := os.split_path(module)
			path := join(tree, module)
			if !os.is_directory(join(tree, parent)) {
				return fmt.tprintf(
					"%s has no %s, so this checkout's harness, which calls its %s, can't build against it: compare " +
					"with each side's own harness instead (--own-harness)",
					short(commit),
					parent,
					module,
				)
			}
			contents := read(join(root, module)) or_return
			write_if_changed(path, contents) or_return
			if !slice.contains(overlaid[:], parent) {
				append(&overlaid, parent)
			}
		}
		// A module that only the commit has goes back to the commit's.
		in_tree := bench_modules(tree) or_return
		for module in in_tree {
			if slice.contains(modules, module) {
				continue
			}
			parent, _ := os.split_path(module)
			restored := false
			if !slice.contains(overlaid[:], parent) {
				_, checkout_err := git(tree, {"checkout", "-q", commit, "--", module})
				restored = checkout_err == nil
			}
			if !restored {
				path := join(tree, module)
				common.path_error(path, os.remove(path)) or_return
			}
		}
		// So do the files of one that an earlier comparison's harness removed.
		deleted := git(tree, {"ls-files", "-z", "--deleted"}) or_return
		for module in strings.split(deleted, "\x00", context.temp_allocator) {
			parent, _ := os.split_path(module)
			if is_bench_module(module) && !slice.contains(overlaid[:], parent) {
				_ = git(tree, {"checkout", "-q", commit, "--", module}) or_return
			}
		}
	}
	return nil
}

// The libraries' `bench` files in the checkout at `root`, which belong to
// the harness, relative to `root` and sorted: every `bench.odin`, `bench_<N>.odin`, `bench_darwin.odin`, `bench_stub.odin` and
// `bench_test.odin` outside `tools/bench`, `target`, `upstream`, dot directories and `testdata`,
// as the build driver's harness id takes them.
//
// The error text lives in temp memory.
@(private, require_results)
bench_modules :: proc(root: string) -> (modules: []string, err: Maybe(string)) {
	list := make([dynamic]string)
	collect_bench_modules(root, root, &list) or_return
	slice.sort(list[:])
	return list[:], nil
}

// Appends the `bench` files of `dir` and of the directories in it, copies from
// `modules`' allocator. The error text lives in temp memory.
@(private = "file", require_results)
collect_bench_modules :: proc(root, dir: string, modules: ^[dynamic]string) -> (err: Maybe(string)) {
	entries, entries_err := os.read_all_directory_by_path(dir, context.temp_allocator)
	common.path_error(dir, entries_err) or_return
	for entry in entries {
		path := join(dir, entry.name)
		module := strings.trim_left(path[len(root):], "/")
		// Symbolic links are left alone, as the build driver's `find` does.
		#partial switch entry.type {
		case .Directory:
			if strings.has_prefix(entry.name, ".") || entry.name == "testdata" {
				continue
			}
			switch module {
			case "tools/bench", "target", "upstream":
				continue
			}
			collect_bench_modules(root, path, modules) or_return
		case .Regular:
			if is_bench_module(module) {
				append(modules, strings.clone(module))
			}
		}
	}
	return nil
}

// Whether `module`, relative to a checkout, is a library's `bench` file by its
// name and place (`bench_modules`).
@(private = "file", require_results)
is_bench_module :: proc(module: string) -> bool {
	dir, name := os.split_path(module)
	for other in ([3]string{"tools/bench", "target", "upstream"}) {
		if dir == other || strings.has_prefix(dir, strings.concatenate({other, "/"}, context.temp_allocator)) {
			return false
		}
	}
	for component in strings.split(dir, "/", context.temp_allocator) {
		if strings.has_prefix(component, ".") || component == "testdata" {
			return false
		}
	}
	switch name {
	case "bench.odin", "bench_darwin.odin", "bench_stub.odin", "bench_test.odin":
		return true
	}
	part, ok := support.strip_prefix(name, "bench_")
	return ok && strings.has_suffix(part, ".odin") && support.is_ascii_digit(part[0])
}

// The workspace manifest `manifest` with `tools/bench` among its members, which
// Cargo needs to build it.
//
// Nothing calls it but its test.
@(private, require_results)
with_member :: proc(manifest: string) -> (with: string, err: Maybe(string)) {
	if strings.contains(manifest, "\"tools/bench\"") {
		return strings.clone(manifest), nil
	}
	MEMBERS :: "members = ["
	at := strings.index(manifest, MEMBERS)
	if at < 0 {
		return "", "the base's Cargo.toml lists no workspace members"
	}
	at += len(MEMBERS)
	return strings.concatenate({manifest[:at], "\n  \"tools/bench\",", manifest[at:]}), nil
}

// Makes the directory `to` hold what `from` holds, leaving out build
// output, and writes only the files whose contents differ. The error text lives
// in temp memory.
@(private = "file", require_results)
sync_dir :: proc(from, to: string) -> (err: Maybe(string)) {
	common.path_error(to, common.make_directories(to)) or_return
	entries, entries_err := os.read_all_directory_by_path(from, context.temp_allocator)
	common.path_error(from, entries_err) or_return
	names := make([dynamic]string, 0, len(entries), context.temp_allocator)
	for entry in entries {
		path := join(from, entry.name)
		if entry.name == "target" {
			continue
		}
		if os.is_directory(path) {
			sync_dir(path, join(to, entry.name)) or_return
		} else {
			contents := read(path) or_return
			write_if_changed(join(to, entry.name), contents) or_return
		}
		append(&names, entry.name)
	}
	present, present_err := os.read_all_directory_by_path(to, context.temp_allocator)
	common.path_error(to, present_err) or_return
	for entry in present {
		if entry.name == "target" || slice.contains(names[:], entry.name) {
			continue
		}
		path := join(to, entry.name)
		removed := os.remove_all(path) if os.is_directory(path) else os.remove(path)
		common.path_error(path, removed) or_return
	}
	return nil
}

@(private, require_results)
read :: proc(path: string, allocator := context.allocator) -> (contents: []u8, err: Maybe(string)) {
	read_err: os.Error
	contents, read_err = os.read_entire_file(path, allocator)
	common.path_error(path, read_err) or_return
	return contents, nil
}

// Writes `contents` to `path` unless it holds them already. The error text
// lives in temp memory.
@(private = "file", require_results)
write_if_changed :: proc(path: string, contents: []u8) -> (err: Maybe(string)) {
	current, current_err := os.read_entire_file(path, context.allocator)
	if current_err == nil && slice.equal(current, contents) {
		return nil
	}
	return common.path_error(path, os.write_entire_file(path, contents, os.Permissions_Read_Write_All))
}

// Holds the comparison's lock in `work` until the caller closes the file with
// `os.close`, so that two comparisons from one checkout take turns with the
// base's. The error text lives in temp memory.
@(private, require_results)
lock :: proc(work: string) -> (file: ^os.File, err: Maybe(string)) {
	path := join(work, "lock")
	open_err: os.Error
	file, open_err = os.open(path, {.Write, .Create, .Trunc}, os.Permissions_Read_Write_All)
	common.path_error(path, open_err) or_return
	if flock(file, exclusive = true, wait = false) != nil {
		fmt.eprintln("mln-bench: waiting for another comparison in this checkout")
		if lock_err := flock(file, exclusive = true, wait = true); lock_err != nil {
			_ = os.close(file)
			return nil, common.path_error(path, lock_err)
		}
	}
	return file, nil
}

// What `git args` prints in `dir`, trimmed.
@(private, require_results)
git :: proc(dir: string, args: []string) -> (output: string, err: Maybe(string)) {
	command := make([dynamic]string, 0, len(args) + 3, context.temp_allocator)
	append(&command, "git", "-C", dir)
	append(&command, ..args)
	state, stdout, stderr, exec_err := os.process_exec({command = command[:]}, context.temp_allocator)
	common.path_error("git", exec_err) or_return
	// On Windows core:os says `success` of any process that ended.
	if state.exit_code != 0 {
		return "", fmt.tprintf(
			"git %s: %s",
			strings.join(args, " ", context.temp_allocator),
			support.trim(support.string_from_utf8_lossy(stderr, context.temp_allocator)),
		)
	}
	printed := support.trim(support.string_from_utf8_lossy(stdout, context.temp_allocator))
	return strings.clone(printed), nil
}

// The file of the base's kept runs: by commit, and by `profile`, the
// `release_flags` that both sides build with, which the base's harness id
// doesn't cover.
@(private, require_results)
samples_name :: proc(commit: string, profile: string) -> string {
	// FNV-1a, which every build of the tool computes the same way.
	hash := u64(0xcbf2_9ce4_8422_2325)
	for i in 0 ..< len(profile) {
		hash = (hash ~ u64(profile[i])) * 0x0100_0000_01b3
	}
	return fmt.aprintf("%s-%016x.json", commit, hash)
}

// The base's kept runs, or none when there are none or they don't read.
@(private, require_results)
read_samples :: proc(path: string) -> Samples {
	json, read_err := common.read_text(path)
	if read_err != nil {
		return samples_make()
	}
	samples, json_err := serde_json.read_document(json, samples_from_json)
	if json_err != nil {
		mln_style.sorted_map_destroy(&samples)
		return samples_make()
	}
	return samples
}

// The error text lives in temp memory.
@(private, require_results)
write_samples :: proc(path: string, samples: ^Samples) -> (err: Maybe(string)) {
	common.make_parent_directory(path) or_return
	json := serde_json.write_document(samples, samples_to_json)
	return common.path_error(path, os.write_entire_file(path, json, os.Permissions_Read_Write_All))
}
