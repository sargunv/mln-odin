package mln_tools_parity

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// What the baseline says about a test, and so what the test must do here.
@(private)
Baseline_Result :: enum u8 {
	// It ran and passed: the test must pass.
	Pass,
	// It ran and failed: the test must fail.
	Fail,
	// It did not run (`ignored`, `skipped`, `not_run`): the test must exist;
	// its outcome is not compared.
	Not_Run,
}

// One baselined test that a package must hold.
@(private)
Expected :: struct {
	name:   string, // the Odin test name
	rust:   string, // nextest's name, `<binary_id> <path>`
	result: Baseline_Result,
	label:  string, // the baseline's result word: pass, fail, ignored, skipped, not_run
}

// A test row of the names table: where the test belongs, keyed by its name
// here.
@(private)
Test_Row :: struct {
	rust_path: string,
	odin_dir:  string,
	dropped:   string, // the drop reason; "" when the test must exist
}

// The baseline and the names table, joined: what each package must hold, and
// where every test the table knows lives, in the memory `data_load` was given.
@(private)
Data :: struct {
	// Package directory (`style`) → the tests it must hold, in the
	// baseline's order.
	expected:        map[string][dynamic]Expected,
	// Odin test name → every test row of that name.
	rows:            map[string][dynamic]Test_Row,
	// Odin test name → the package that must hold the baselined test.
	placed:          map[string][dynamic]string,
	// Baselined tests without a test row: `<binary_id> <path>`.
	unplaced:        [dynamic]string,
	// Tests the baseline leaves out (gated to a non-Metal backend), by Odin name.
	not_in_baseline: map[string]struct{},
	// Every directory, and every file of one (`style/color.odin`), that
	// the names table has a row for: what is outside is outside the count.
	covered:         map[string]struct{},
}

@(private)
Allocator :: runtime.Allocator

// The kinds of finding. Every kind before `Unbaselined` fails the run.
@(private)
Finding_Kind :: enum u8 {
	Missing,
	Extra,
	Differs,
	No_Report,
	Bad_Report,
	// A test whose row isn't dropped, but that the baseline has no result for
	// (built under features the baseline's run left off): reported, not failed.
	Unbaselined,
	// A test of a file outside the count without the `port__` prefix.
	Unprefixed,
	// Open: the baseline ran it, and a feature define compiles it out here.
	Gated,
}

@(private, rodata)
finding_words := [Finding_Kind]string {
	.Missing     = "missing",
	.Extra       = "extra",
	.Differs     = "differs",
	.No_Report   = "no report",
	.Bad_Report  = "bad report",
	.Unbaselined = "unbaselined",
	.Unprefixed  = "unprefixed",
	.Gated       = "gated",
}

@(private)
Finding :: struct {
	kind:   Finding_Kind,
	name:   string,
	detail: string,
}

// The join of one package's report to the tests it must hold.
@(private)
Package_Result :: struct {
	pkg:          string, // relative to the collection: `style`, `backends/metal/tests/unit`
	expected:     int, // tests the package must hold
	matched:      int, // of those, present with the same outcome
	not_compared: int, // of those, present, not run in the baseline
	gated:        int, // of those, compiled out by a feature define
	port_only:    int, // `port__` tests, which the baseline doesn't have
	findings:     [dynamic]Finding,
}

// Whether the package differs from the baseline.
@(private)
package_result_failed :: proc(r: ^Package_Result) -> bool {
	for f in r.findings {
		if f.kind < .Unbaselined {
			return true
		}
	}
	return false
}

// The baseline file's fields this tool reads.
@(private = "file")
Baseline_File :: struct {
	package_:        string `json:"package"`,
	binaries:        []Baseline_Binary,
	tests:           []Baseline_Test,
	not_in_baseline: struct {
		tests: []struct {
			binary_id: string,
			path:      string,
		},
	},
}

@(private = "file")
Baseline_Binary :: struct {
	binary_id:   string,
	binary_name: string,
	cargo_kind:  string,
}

@(private = "file")
Baseline_Test :: struct {
	binary_id: string,
	path:      string,
	result:    string,
}

// A core:testing JSON report (`ODIN_TEST_JSON_REPORT`), or `build.sh test`'s,
// which has the same shape without timings and adds `status` and `file`.
@(private = "file")
Report :: struct {
	packages: map[string][]Report_Test,
}

@(private = "file")
Report_Test :: struct {
	name:        string,
	success:     bool,
	fail_reason: Maybe(string),
	// pass, fail, gated, skipped or not run; "" in core:testing's own.
	status:      string,
	file:        string, // `style/color_test.odin`; "" when unknown
}

// The package clause of a package directory: `mln_` + the directory with `/` →
// `_`, which names its report `<clause>.json`.
@(private)
package_clause :: proc(pkg: string, allocator: Allocator) -> string {
	s, _ := strings.replace_all(pkg, "/", "_", allocator)
	return strings.concatenate({"mln_", s}, allocator)
}

// The Odin name of a test's nextest path: `::` → `__`, a raw `r#x` segment →
// `x`.
@(private)
odin_test_name :: proc(path: string, allocator: Allocator) -> string {
	b := strings.builder_make(allocator)
	rest := path
	first := true
	for {
		seg, sep, after := strings.partition(rest, "::")
		if !first {
			strings.write_string(&b, "__")
		}
		first = false
		strings.write_string(&b, strings.trim_prefix(seg, "r#"))
		if sep == "" {
			break
		}
		rest = after
	}
	return strings.to_string(b)
}

// The prefix of a baseline binary's tests in the names table's `rust_path`: the
// lib crate's name for its unit tests, `<lib>[test:<target>]` for an
// integration target and `<lib>[bin:<name>]` for a binary's tests, where
// `<lib>` is the crate's library name, or its package name with `-` → `_` when
// it has no library.
@(private = "file")
binary_prefix :: proc(file: ^Baseline_File, binary: Baseline_Binary, allocator: Allocator) -> string {
	lib := ""
	for b in file.binaries {
		if b.cargo_kind == "lib" || b.cargo_kind == "proc-macro" {
			lib = b.binary_name
		}
	}
	if lib == "" {
		lib, _ = strings.replace_all(file.package_, "-", "_", allocator)
	}
	switch binary.cargo_kind {
	case "lib", "proc-macro":
		return lib
	case "test":
		return strings.concatenate({lib, "[test:", binary.binary_name, "]"}, allocator)
	}
	return strings.concatenate({lib, "[bin:", binary.binary_name, "]"}, allocator)
}

// Reads the names table's test rows and every `<crate>.json` of
// `baselines_dir`, and places each baselined test in its package. Returns
// memory from `allocator`, which should be an arena: nothing is freed
// piecemeal.
@(private)
data_load :: proc(names_path, baselines_dir: string, allocator: Allocator) -> (data: Data, err: string) {
	context.allocator = allocator
	data.expected = make(map[string][dynamic]Expected)
	data.rows = make(map[string][dynamic]Test_Row)
	data.placed = make(map[string][dynamic]string)
	data.unplaced = make([dynamic]string)
	data.not_in_baseline = make(map[string]struct{})
	data.covered = make(map[string]struct{})

	// rust_path → row, for the baseline's lookup.
	by_path := make(map[string]Test_Row)
	text, rerr := os.read_entire_file(names_path, allocator)
	if rerr != nil {
		return data, fmt.aprintf("cannot read %s: %s", names_path, os.error_string(rerr))
	}
	lines := string(text)
	for line in strings.split_lines_iterator(&lines) {
		if line == "" || strings.has_prefix(line, "#") || strings.has_prefix(line, "rust_path\t") {
			continue
		}
		cols := strings.split(line, "\t")
		// rust_path kind odin_dir odin_file odin_ident origin
		if len(cols) != 6 {
			return data, fmt.aprintf("%s: a row of %d columns, not 6: %s", names_path, len(cols), line)
		}
		data.covered[cols[2]] = {}
		data.covered[strings.concatenate({cols[2], "/", cols[3]})] = {}
		if cols[1] != "test" {
			continue
		}
		row := Test_Row {
			rust_path = cols[0],
			odin_dir  = cols[2],
		}
		if strings.has_prefix(cols[5], "dropped") {
			row.dropped = cols[5]
		}
		name := cols[4]
		if name == "" || name == "-" {
			// A dropped row has no Odin name; its test would carry the
			// nextest path's.
			_, _, path := strings.partition(row.rust_path, "]::")
			if path == "" {
				_, _, path = strings.partition(row.rust_path, "::")
			}
			name = odin_test_name(path, allocator)
		}
		by_path[row.rust_path] = row
		list := data.rows[name] or_else make([dynamic]Test_Row)
		append(&list, row)
		data.rows[name] = list
	}

	entries, derr := os.read_directory_by_path(baselines_dir, -1, allocator)
	if derr != nil {
		return data, fmt.aprintf("cannot read %s: %s", baselines_dir, os.error_string(derr))
	}
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	for e in entries {
		if !strings.has_suffix(e.name, ".json") {
			continue
		}
		bytes_, ferr := os.read_entire_file(e.fullpath, allocator)
		if ferr != nil {
			return data, fmt.aprintf("cannot read %s: %s", e.fullpath, os.error_string(ferr))
		}
		file: Baseline_File
		if jerr := json.unmarshal(bytes_, &file, allocator = allocator); jerr != nil {
			return data, fmt.aprintf("%s is not a nextest baseline: %v", e.fullpath, jerr)
		}
		prefixes := make(map[string]string)
		for b in file.binaries {
			prefixes[b.binary_id] = binary_prefix(&file, b, allocator)
		}
		for t in file.tests {
			rust := strings.concatenate({t.binary_id, " ", t.path})
			prefix, known := prefixes[t.binary_id]
			row, ok := by_path[strings.concatenate({prefix, "::", t.path})]
			if !known || !ok {
				append(&data.unplaced, rust)
				continue
			}
			if row.dropped != "" {
				continue
			}
			result := Baseline_Result.Not_Run
			switch t.result {
			case "pass":
				result = .Pass
			case "fail":
				result = .Fail
			}
			name := odin_test_name(t.path, allocator)
			list := data.expected[row.odin_dir] or_else make([dynamic]Expected)
			append(&list, Expected{name = name, rust = rust, result = result, label = t.result})
			data.expected[row.odin_dir] = list
			places := data.placed[name] or_else make([dynamic]string)
			append(&places, row.odin_dir)
			data.placed[name] = places
		}
		for t in file.not_in_baseline.tests {
			data.not_in_baseline[odin_test_name(t.path, allocator)] = {}
		}
	}
	return data, ""
}

// The packages the baseline places tests in, as collection-relative
// directories, sorted.
@(private)
data_packages :: proc(data: ^Data, allocator: Allocator) -> []string {
	out := make([dynamic]string, allocator)
	for dir in data.expected {
		append(&out, dir)
	}
	slice.sort(out[:])
	return out[:]
}

// Joins the report at `report_path` (absent: every test is missing) to the
// tests package `pkg` must hold. Returns memory from `allocator`.
@(private)
package_compare :: proc(data: ^Data, pkg, report_path: string, allocator: Allocator) -> (r: Package_Result) {
	context.allocator = allocator
	r.pkg = pkg
	r.findings = make([dynamic]Finding)
	listed := data.expected[pkg]
	expected := listed[:]
	r.expected = len(expected)

	if !os.exists(report_path) {
		// Every test is missing; one line says so.
		if len(expected) > 0 {
			detail := fmt.aprintf("its %d Rust tests are missing: run `build.sh test %s`", len(expected), pkg)
			append(&r.findings, Finding{.No_Report, report_path, detail})
		}
		return r
	}
	bytes_, rerr := os.read_entire_file(report_path, allocator)
	if rerr != nil {
		append(&r.findings, Finding{.Bad_Report, report_path, strings.clone(os.error_string(rerr))})
		return r
	}
	report: Report
	if jerr := json.unmarshal(bytes_, &report, allocator = allocator); jerr != nil {
		append(&r.findings, Finding{.Bad_Report, report_path, fmt.aprintf("not a test report: %v", jerr)})
		return r
	}
	// Every package's tests the report holds: a test binary reports its own
	// package's.
	keys, _ := slice.map_keys(report.packages)
	slice.sort(keys)
	tests := make([dynamic]Report_Test)
	for k in keys {
		append(&tests, ..report.packages[k])
	}

	ran := make(map[string]int) // Odin name → index in tests
	for t, i in tests {
		ran[t.name] = i
	}
	wanted := make(map[string]struct{})
	for e in expected {
		wanted[e.name] = {}
		i, ok := ran[e.name]
		if !ok {
			append(&r.findings, Finding{.Missing, e.name, e.rust})
			continue
		}
		t := tests[i]
		switch e.result {
		case .Not_Run:
			r.not_compared += 1
		case .Pass, .Fail:
			odin := t.status
			switch t.status {
			case "gated":
				r.gated += 1
				append(&r.findings, Finding{.Gated, e.name, first_line(t.fail_reason.? or_else "")})
				continue
			case "skipped", "not run":
			case:
				odin = "pass" if t.success else "fail"
				if t.success == (e.result == .Pass) {
					r.matched += 1
					continue
				}
			}
			detail := fmt.aprintf("Rust %s, Odin %s", e.label, odin)
			if reason, has := t.fail_reason.?; has && reason != "" {
				detail = fmt.aprintf("%s: %s", detail, first_line(reason))
			}
			append(&r.findings, Finding{.Differs, e.name, detail})
		}
	}
	for t in tests {
		if t.name in wanted {
			continue
		}
		if strings.has_prefix(t.name, "port__") {
			r.port_only += 1
			continue
		}
		append(&r.findings, extra_finding(data, pkg, t))
	}
	return r
}

// Why a test the package's report holds is not one that it must hold.
@(private = "file")
extra_finding :: proc(data: ^Data, dir: string, t: Report_Test) -> Finding {
	name := t.name
	if dir not_in data.covered {
		return {.Unprefixed, name, "names.tsv does not cover the package"}
	}
	if places, ok := data.placed[name]; ok {
		for p in places {
			if p != dir {
				return {.Extra, name, fmt.aprintf("the Rust test belongs in %s", p)}
			}
		}
	}
	if rows, ok := data.rows[name]; ok {
		for row in rows {
			if row.odin_dir != dir {
				continue
			}
			if row.dropped != "" {
				return {.Extra, name, fmt.aprintf("names.tsv drops it: %s", row.dropped)}
			}
			return {.Unbaselined, name, fmt.aprintf("%s has no result in the baseline", row.rust_path)}
		}
	}
	if name in data.not_in_baseline {
		return {.Extra, name, "gated to a non-Metal backend (the baseline's not_in_baseline)"}
	}
	if t.file != "" && t.file not_in data.covered {
		return {.Unprefixed, name, fmt.aprintf("names.tsv does not cover %s", t.file)}
	}
	return {.Extra, name, "not a Rust test of this package"}
}

@(private = "file")
first_line :: proc(s: string) -> string {
	line, _, _ := strings.partition(strings.trim_space(s), "\n")
	return line
}

// Writes one package's result: a header line, then a line per finding. Open
// tests are counted in the header, and listed with `list_open`.
@(private)
package_result_write :: proc(b: ^strings.Builder, r: ^Package_Result, list_open := false) {
	fmt.sbprintf(b, "== %s: %d of %d Rust tests match", r.pkg, r.matched, r.expected)
	if r.not_compared > 0 {
		fmt.sbprintf(b, ", %d present but not run by Rust", r.not_compared)
	}
	if r.gated > 0 {
		fmt.sbprintf(b, ", %d gated", r.gated)
	}
	if r.port_only > 0 {
		fmt.sbprintf(b, ", %d port__ tests skipped", r.port_only)
	}
	strings.write_string(b, "\n")
	for f in r.findings {
		if f.kind == .Gated && !list_open {
			continue
		}
		fmt.sbprintf(b, "%-11s %s", finding_words[f.kind], f.name)
		if f.detail != "" {
			fmt.sbprintf(b, " (%s)", f.detail)
		}
		strings.write_string(b, "\n")
	}
}
