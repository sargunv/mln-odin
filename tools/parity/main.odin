/*
parity joins the tests of this tree to a baseline: the results of the cargo
tests that they mirror.

	parity [-all] [-complete] [-names:<file>] [-baselines:<dir>] [-reports:<dir>] <collection> [<package>...]

Each <package> is a directory under the collection (`style`,
`backends/metal/tests/unit`). Its report is `<reports>/<clause>.json`, the
JSON that `build.sh test` writes: core:testing's `ODIN_TEST_JSON_REPORT` shape, with
each test's `status` and `file`.
The tests a package must hold are the baseline's (`<baselines>/<crate>.json`,
nextest's run on macOS with Metal) that the names table (-names) places in that
package and does not drop: a test is found by its Odin name (its nextest path,
`::` → `__`), in whichever package the table puts it. With -all, or with no
package, every package the baseline places tests in is joined too, and a
baselined test the table has no row for is a finding.

Differences, one per line under each package's header:

	missing      a baselined test the report does not hold
	extra        a test that is not one the package must hold
	differs      a test the baseline passes and this tree fails or skips, or the reverse
	no report    the package has baselined tests and no report

Not differences, listed too:

	unbaselined  a test with a row in the names table that the baseline has no
	             result for (built under features its run left off)
	unprefixed   a test outside the count (of a third-party file or another one
	             that the names table has no rows for) without the `port__`
	             prefix it should have

Open tests, which were not compared, and so are neither: `gated` ones (compiled
out by a feature define: `build.sh test --gated` runs them) and those of a package
that the collection doesn't have. They are counted, and listed and failed with
-complete, which asks whether the whole baseline is matched.

`port__` tests have no counterpart in the baseline and are skipped. A baselined
test that nextest did not run (`ignored`, `skipped`) must exist; its outcome is
not compared.

Defaults: -names is <collection>/names.tsv, -baselines is
<collection>/tools/parity/testdata/rust/nextest, and -reports is
<collection>/target/reports.
The exit status is 0 when no package differs (with -complete: and no test is
open), else 1; 2 on a usage or input error.
*/
package mln_tools_parity

import "core:flags"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

@(private)
Options :: struct {
	collection: string `args:"pos=0,required" usage:"The collection directory."`,
	all:        bool `usage:"Join every package the baseline places tests in too, as without a package."`,
	complete:   bool `usage:"Fail while any test is open."`,
	names:      string `usage:"The names table. Default: <collection>/names.tsv."`,
	baselines:  string `usage:"The Rust baselines. Default: <collection>/tools/parity/testdata/rust/nextest."`,
	reports:    string `usage:"The reports of build.sh test. Default: <collection>/target/reports."`,
	// core:flags's name for the arguments that no other field takes.
	overflow:   [dynamic]string `usage:"The packages to join, as directories under the collection."`,
}

main :: proc() {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {
		fmt.eprintln("parity: cannot reserve memory")
		os.exit(2)
	}
	context.allocator = virtual.arena_allocator(&arena)

	opts, usage_error := options_parse(os.args[1:], context.allocator)
	if usage_error != nil {
		flags.print_errors(Options, usage_error, "parity")
		_, asked := usage_error.(flags.Help_Request)
		os.exit(0 if asked else 2)
	}
	b := strings.builder_make()
	failed, err := parity_run(&opts, &b, context.allocator)
	fmt.print(strings.to_string(b))
	if err != "" {
		fmt.eprintfln("parity: %s", err)
		os.exit(2)
	}
	os.exit(1 if failed else 0)
}

// The options that the command line gives, with the default paths.
@(private)
options_parse :: proc(args: []string, allocator: Allocator) -> (opts: Options, err: flags.Error) {
	flags.parse(&opts, args, allocator = allocator) or_return
	opts.collection = strings.trim_right(opts.collection, "/")
	for &pkg in opts.overflow {
		pkg = strings.trim_right(strings.trim_prefix(pkg, "./"), "/")
	}
	if opts.names == "" {
		opts.names, _ = filepath.join({opts.collection, "names.tsv"}, allocator)
	}
	if opts.baselines == "" {
		opts.baselines, _ = filepath.join(
			{opts.collection, "tools", "parity", "testdata", "rust", "nextest"},
			allocator,
		)
	}
	if opts.reports == "" {
		opts.reports, _ = filepath.join({opts.collection, "target", "reports"}, allocator)
	}
	if len(opts.overflow) == 0 {
		opts.all = true
	}
	return opts, nil
}

// Whether the collection holds package `pkg`: a directory with .odin files.
@(private)
package_exists :: proc(collection, pkg: string, allocator: Allocator) -> bool {
	dir, _ := filepath.join({collection, pkg}, allocator)
	entries, err := os.read_directory_by_path(dir, -1, allocator)
	if err != nil {
		return false
	}
	for e in entries {
		if strings.has_suffix(e.name, ".odin") {
			return true
		}
	}
	return false
}

// Joins every selected package and writes the results to `b`. `failed` is
// true when any package differs, or with `opts.complete` when a test is open;
// `err` names an input that could not be read. Returns memory from `allocator`.
@(private)
parity_run :: proc(opts: ^Options, b: ^strings.Builder, allocator: Allocator) -> (failed: bool, err: string) {
	data: Data
	data, err = data_load(opts.names, opts.baselines, allocator)
	if err != "" {
		return
	}
	pkgs := make([dynamic]string, allocator)
	seen := make(map[string]struct{}, allocator)
	add :: proc(pkgs: ^[dynamic]string, seen: ^map[string]struct{}, p: string) {
		if p in seen^ {
			return
		}
		seen[p] = {}
		append(pkgs, p)
	}
	for p in opts.overflow {
		add(&pkgs, &seen, p)
	}
	if opts.all {
		for p in data_packages(&data, allocator) {
			add(&pkgs, &seen, p)
		}
	}
	if !os.is_dir(opts.collection) {
		return false, fmt.aprintf("no collection %s", opts.collection, allocator = allocator)
	}
	failing := make([dynamic]string, allocator)
	expected, matched, not_run_by_rust, gated, absent, absent_tests: int
	for p in pkgs {
		if !package_exists(opts.collection, p, allocator) {
			n := len(data.expected[p])
			fmt.sbprintf(b, "== %s: not in the collection, %d Rust tests open\n", p, n)
			absent += 1
			absent_tests += n
			expected += n
			if opts.complete {
				append(&failing, p)
			}
			continue
		}
		report, _ := filepath.join(
			{opts.reports, strings.concatenate({package_clause(p, allocator), ".json"}, allocator)},
			allocator,
		)
		r := package_compare(&data, p, report, allocator)
		if r.expected == 0 && len(r.findings) == 0 && r.port_only == 0 && !os.exists(report) {
			// No baselined tests and no report: nothing to say.
			continue
		}
		expected += r.expected
		matched += r.matched
		not_run_by_rust += r.not_compared
		gated += r.gated
		package_result_write(b, &r, opts.complete)
		if package_result_failed(&r) || (opts.complete && r.gated > 0) {
			append(&failing, p)
		}
	}
	if opts.all && len(data.unplaced) > 0 {
		fmt.sbprintf(b, "== baseline tests names.tsv has no test row for (%d)\n", len(data.unplaced))
		for u in data.unplaced {
			fmt.sbprintf(b, "unplaced    %s\n", u)
		}
		append(&failing, "(unplaced)")
	}
	fmt.sbprintf(b, "total: %d of %d Rust tests match", matched, expected)
	if not_run_by_rust > 0 {
		fmt.sbprintf(b, ", %d present but not run by Rust", not_run_by_rust)
	}
	open := make([dynamic]string, allocator)
	if gated > 0 {
		append(&open, fmt.aprintf("%d gated", gated, allocator = allocator))
	}
	if absent > 0 {
		append(
			&open,
			fmt.aprintf(
				"%d of %d packages that are not in the collection",
				absent_tests,
				absent,
				allocator = allocator,
			),
		)
	}
	open_text := strings.join(open[:], ", ", allocator)
	if open_text != "" {
		fmt.sbprintf(b, "; open: %s", open_text)
	}
	if rest := expected - matched - not_run_by_rust - gated - absent_tests; rest > 0 {
		fmt.sbprintf(b, "; %d missing or different", rest)
	}
	strings.write_string(b, "\n")
	slice.sort(failing[:])
	if len(failing) > 0 {
		fmt.sbprintf(
			b,
			"parity failed in %d of %d packages: %s\n",
			len(failing),
			len(pkgs),
			strings.join(failing[:], " ", allocator),
		)
		return true, ""
	}
	if open_text != "" {
		fmt.sbprintf(
			b,
			"parity: %d packages have no difference from the Rust baseline, but it is not complete: %s\n",
			len(pkgs) - absent,
			open_text,
		)
		return false, ""
	}
	fmt.sbprintf(b, "parity: %d packages match the Rust baseline\n", len(pkgs))
	return false, ""
}
