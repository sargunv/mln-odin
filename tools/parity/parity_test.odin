#+test
#+private file
package mln_tools_parity

import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

Fixture :: struct {
	arena:     virtual.Arena,
	allocator: Allocator,
	data:      Data,
}

// Loads testdata's made-up baseline and names table into an arena;
// `fixture_destroy` frees it.
fixture_load :: proc(t: ^testing.T, fx: ^Fixture) -> bool {
	if virtual.arena_init_growing(&fx.arena) != nil {
		testing.fail_now(t, "cannot reserve memory")
	}
	fx.allocator = virtual.arena_allocator(&fx.arena)
	err: string
	fx.data, err = data_load(
		testkit.package_file("testdata/names.tsv"),
		testkit.package_file("testdata/baselines/nextest"),
		fx.allocator,
	)
	return testing.expect_value(t, err, "")
}

fixture_destroy :: proc(fx: ^Fixture) {
	virtual.arena_destroy(&fx.arena)
}

compare :: proc(fx: ^Fixture, pkg, report: string) -> Package_Result {
	return package_compare(&fx.data, pkg, testkit.package_file(report), fx.allocator)
}

@(test)
port__parity__test_names_and_clauses_follow_the_guide :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	testing.expect_value(t, odin_test_name("a::tests::r#type::case_1_one", a), "a__tests__type__case_1_one")
	testing.expect_value(t, odin_test_name("round_trip", a), "round_trip")
	testing.expect_value(t, package_clause("backends/metal/tests/unit", a), "mln_backends_metal_tests_unit")
	testing.expect_value(t, package_clause("style", a), "mln_style")
}

@(test)
port__parity__the_baseline_places_each_test_in_its_names_tsv_package :: proc(t: ^testing.T) {
	testkit.begin(t)
	fx: Fixture
	defer fixture_destroy(&fx)
	if !fixture_load(t, &fx) do return
	pkgs := data_packages(&fx.data, fx.allocator)
	testing.expect_value(t, len(pkgs), 4)
	if len(pkgs) == 4 {
		testing.expect_value(t, pkgs[0], "demo")
		testing.expect_value(t, pkgs[1], "demo/tests/integration")
		testing.expect_value(t, pkgs[2], "demo/tests/unit")
		testing.expect_value(t, pkgs[3], "tools/tool")
	}
	// The dropped row leaves its test out of demo's.
	testing.expect_value(t, len(fx.data.expected["demo"]), 6)
	testing.expect_value(t, len(fx.data.unplaced), 1)
	if len(fx.data.unplaced) == 1 {
		testing.expect_value(t, fx.data.unplaced[0], "mln-rs-tool::bin/tool tests::unrowed")
	}
}

@(test)
port__parity__a_report_that_agrees_with_the_baseline_is_clean :: proc(t: ^testing.T) {
	testkit.begin(t)
	fx: Fixture
	defer fixture_destroy(&fx)
	if !fixture_load(t, &fx) do return

	r := compare(&fx, "demo", "testdata/reports/mismatch-free/mln_demo.json")
	testing.expect_value(t, r.expected, 6)
	testing.expect_value(t, r.matched, 5)
	testing.expect_value(t, r.not_compared, 1)
	testing.expect_value(t, r.port_only, 1)
	testing.expect_value(t, len(r.findings), 0)
	testing.expect(t, !package_result_failed(&r))

	// A test moved to another package is that package's.
	unit := compare(&fx, "demo/tests/unit", "testdata/reports/mismatch-free/mln_demo_tests_unit.json")
	testing.expect_value(t, unit.expected, 1)
	testing.expect_value(t, unit.matched, 1)
	testing.expect_value(t, len(unit.findings), 0)

	// A bin-only crate's tests are found through `<package>[bin:<name>]`.
	tool := compare(&fx, "tools/tool", "testdata/reports/mismatch-free/mln_tools_tool.json")
	testing.expect_value(t, tool.expected, 1)
	testing.expect_value(t, tool.matched, 1)
	testing.expect_value(t, len(tool.findings), 0)
}

@(test)
port__parity__a_fabricated_mismatch_reports_each_difference :: proc(t: ^testing.T) {
	testkit.begin(t)
	fx: Fixture
	defer fixture_destroy(&fx)
	if !fixture_load(t, &fx) do return

	r := compare(&fx, "demo", "testdata/reports/mln_demo.json")
	testing.expect_value(t, r.expected, 6)
	testing.expect_value(t, r.matched, 2)
	testing.expect_value(t, r.not_compared, 1)
	testing.expect_value(t, r.port_only, 1)
	testing.expect(t, package_result_failed(&r))

	b := strings.builder_make(fx.allocator)
	package_result_write(&b, &r)
	testing.expect_value(
		t,
		strings.to_string(b),
		"== demo: 2 of 6 Rust tests match, 1 present but not run by Rust, 1 port__ tests skipped\n" +
		"differs     a__tests__fails_in_odin (Rust pass, Odin fail: expected 2, got 3)\n" +
		"missing     a__tests__missing_in_odin (mln-rs-demo a::tests::missing_in_odin)\n" +
		"differs     a__tests__fails_in_rust (Rust fail, Odin pass)\n" +
		"extra       b__tests__moved (the Rust test belongs in demo/tests/unit)\n" +
		"extra       c__tests__dropped_one (names.tsv drops it: dropped: tests unwinding (#[should_panic]))\n" +
		"unbaselined d__tests__gated (mln_demo::d::tests::gated has no result in the baseline)\n" +
		"extra       e__tests__on_webgpu (gated to a non-Metal backend (the baseline's not_in_baseline))\n" +
		"extra       stray (not a Rust test of this package)\n",
	)
}

@(test)
port__parity__an_unbaselined_test_alone_does_not_fail :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := Package_Result {
		findings = make([dynamic]Finding, context.temp_allocator),
	}
	append(&r.findings, Finding{.Unbaselined, "d__tests__gated", ""})
	testing.expect(t, !package_result_failed(&r))
	append(&r.findings, Finding{.Extra, "stray", ""})
	testing.expect(t, package_result_failed(&r))
}

@(test)
port__parity__an_open_test_is_counted_and_is_not_a_difference :: proc(t: ^testing.T) {
	testkit.begin(t)
	fx: Fixture
	defer fixture_destroy(&fx)
	if !fixture_load(t, &fx) do return

	r := compare(&fx, "demo", "testdata/reports/open/mln_demo.json")
	testing.expect_value(t, r.expected, 6)
	testing.expect_value(t, r.matched, 2)
	testing.expect_value(t, r.not_compared, 1)
	testing.expect_value(t, r.gated, 3)
	testing.expect(t, !package_result_failed(&r))

	b := strings.builder_make(fx.allocator)
	package_result_write(&b, &r)
	HEADER :: "== demo: 2 of 6 Rust tests match, 1 present but not run by Rust, 3 gated, " + "1 port__ tests skipped\n"
	UNPREFIXED :: "unprefixed  odin_only (names.tsv does not cover demo/odin_only_test.odin)\n"
	testing.expect_value(t, strings.to_string(b), HEADER + UNPREFIXED)

	strings.builder_reset(&b)
	package_result_write(&b, &r, true)
	testing.expect_value(
		t,
		strings.to_string(b),
		HEADER +
		"gated       a__tests__fails_in_odin (compiled out by `when FEATURE_Y`: needs MLN_DEMO_Y=true)\n" +
		"gated       a__tests__missing_in_odin (compiled out by `when FEATURE_X`: needs MLN_DEMO_X=true)\n" +
		"gated       a__tests__fails_in_rust (compiled out by `when FEATURE_Y`: needs MLN_DEMO_Y=true)\n" +
		UNPREFIXED,
	)
}

// The baseline ran the test, so one that is ignored here differs.
@(test)
port__parity__a_test_the_port_skips_and_rust_runs_differs :: proc(t: ^testing.T) {
	testkit.begin(t)
	fx: Fixture
	defer fixture_destroy(&fx)
	if !fixture_load(t, &fx) do return

	r := compare(&fx, "demo/tests/integration", "testdata/reports/open/mln_demo_tests_integration.json")
	testing.expect_value(t, len(r.findings), 1)
	if len(r.findings) == 1 {
		testing.expect_value(t, r.findings[0].kind, Finding_Kind.Differs)
		testing.expect_value(t, r.findings[0].detail, "Rust pass, Odin skipped")
	}
	testing.expect(t, package_result_failed(&r))
}

// The tests of a package the names table has no rows for (third_party/*, sys/*)
// are outside the count, `port__` prefix or not, even under a baselined test's
// name.
@(test)
port__parity__a_package_names_tsv_does_not_cover_has_no_extra_tests :: proc(t: ^testing.T) {
	testkit.begin(t)
	fx: Fixture
	defer fixture_destroy(&fx)
	if !fixture_load(t, &fx) do return

	r := compare(&fx, "third_party/lib", "testdata/reports/open/mln_third_party_lib.json")
	testing.expect_value(t, r.expected, 0)
	testing.expect_value(t, r.port_only, 1)
	testing.expect_value(t, len(r.findings), 2)
	for f in r.findings {
		testing.expect_value(t, f.kind, Finding_Kind.Unprefixed)
	}
	testing.expect(t, !package_result_failed(&r))
}

@(test)
port__parity__open_tests_fail_only_a_complete_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)

	opts, usage := options_parse(
		{
			"-complete",
			strings.concatenate({"-names:", testkit.package_file("testdata/names.tsv")}, a),
			strings.concatenate({"-baselines:", testkit.package_file("testdata/baselines/nextest")}, a),
			strings.concatenate({"-reports:", testkit.package_file("testdata/reports/open")}, a),
			testkit.package_file("testdata/collection"),
			"demo",
			"not/there",
			"third_party/lib",
		},
		a,
	)
	testing.expect(t, usage == nil)
	testing.expect(t, opts.complete)
	b := strings.builder_make(a)
	failed, err := parity_run(&opts, &b, a)
	testing.expect_value(t, err, "")
	testing.expect(t, failed)
	testing.expect(t, strings.has_suffix(strings.to_string(b), "parity failed in 2 of 3 packages: demo not/there\n"))

	opts.complete = false
	strings.builder_reset(&b)
	failed, err = parity_run(&opts, &b, a)
	testing.expect_value(t, err, "")
	testing.expect(t, !failed)
	text := strings.to_string(b)
	testing.expect(t, strings.contains(text, "== not/there: not in the collection, 0 Rust tests open\n"))
	testing.expect(
		t,
		strings.has_suffix(
			text,
			"total: 2 of 6 Rust tests match, 1 present but not run by Rust; " +
			"open: 3 gated, 0 of 1 packages that are not in the collection\n" +
			"parity: 2 packages have no difference from the Rust baseline, but it is not complete: " +
			"3 gated, 0 of 1 packages that are not in the collection\n",
		),
	)

	opts.collection = "no/such/collection"
	_, err = parity_run(&opts, &b, a)
	testing.expect_value(t, err, "no collection no/such/collection")
}

@(test)
port__parity__a_package_without_a_report_misses_its_rust_tests :: proc(t: ^testing.T) {
	testkit.begin(t)
	fx: Fixture
	defer fixture_destroy(&fx)
	if !fixture_load(t, &fx) do return

	r := compare(&fx, "demo/tests/integration", "testdata/reports/mismatch-free/mln_demo_tests_integration.json")
	testing.expect_value(t, r.expected, 1)
	testing.expect_value(t, len(r.findings), 1)
	if len(r.findings) == 1 {
		testing.expect_value(t, r.findings[0].kind, Finding_Kind.No_Report)
		testing.expect_value(
			t,
			r.findings[0].detail,
			"its 1 Rust tests are missing: run `build.sh test demo/tests/integration`",
		)
	}
	testing.expect(t, package_result_failed(&r))

	// A package with no baselined tests and no report has nothing to find.
	none := compare(&fx, "other", "testdata/reports/mismatch-free/mln_other.json")
	testing.expect_value(t, len(none.findings), 0)
}

@(test)
port__parity__a_report_that_is_not_json_is_a_finding :: proc(t: ^testing.T) {
	testkit.begin(t)
	fx: Fixture
	defer fixture_destroy(&fx)
	if !fixture_load(t, &fx) do return

	r := compare(&fx, "demo", "testdata/reports/mismatch-free/mln_broken.json")
	testing.expect_value(t, len(r.findings), 1)
	if len(r.findings) == 1 {
		testing.expect_value(t, r.findings[0].kind, Finding_Kind.Bad_Report)
	}
	testing.expect(t, package_result_failed(&r))
}

@(test)
port__parity__a_run_fails_on_any_failing_package :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)

	opts, usage := options_parse(
		{
			strings.concatenate({"-names:", testkit.package_file("testdata/names.tsv")}, a),
			strings.concatenate({"-baselines:", testkit.package_file("testdata/baselines/nextest")}, a),
			strings.concatenate({"-reports:", testkit.package_file("testdata/reports/mismatch-free")}, a),
			testkit.package_file("testdata/collection"),
			"demo",
			"./demo/tests/unit/",
			"tools/tool",
		},
		a,
	)
	testing.expect(t, usage == nil)
	testing.expect(t, !opts.all)
	b := strings.builder_make(a)
	failed, err := parity_run(&opts, &b, a)
	testing.expect_value(t, err, "")
	testing.expect(t, !failed)
	testing.expect(t, strings.has_suffix(strings.to_string(b), "parity: 3 packages match the Rust baseline\n"))

	// Every package the baseline places tests in: demo/tests/integration
	// has no report, and one baselined test has no row.
	opts.all = true
	strings.builder_reset(&b)
	failed, err = parity_run(&opts, &b, a)
	testing.expect_value(t, err, "")
	testing.expect(t, failed)
	text := strings.to_string(b)
	testing.expect(t, strings.contains(text, "unplaced    mln-rs-tool::bin/tool tests::unrowed\n"))
	testing.expect(
		t,
		strings.has_suffix(text, "parity failed in 2 of 4 packages: (unplaced) demo/tests/integration\n"),
	)
}

@(test)
port__parity__the_command_line_needs_a_collection_and_known_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)

	_, usage := options_parse({}, a)
	testing.expect(t, usage != nil)
	_, usage = options_parse({"-bogus", "mln"}, a)
	testing.expect(t, usage != nil)
	opts: Options
	opts, usage = options_parse({"mln/"}, a)
	testing.expect(t, usage == nil)
	testing.expect(t, opts.all)
	testing.expect_value(t, opts.names, "mln/names.tsv")
	testing.expect_value(t, opts.baselines, "mln/tools/parity/testdata/rust/nextest")
	testing.expect_value(t, opts.reports, "mln/target/reports")
}
