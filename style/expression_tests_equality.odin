#+test
#+private file
package mln_style

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Expressions compare equal when they parse from the same JSON, and unequal
// when any part of them differs: each `<name>.a.json` and `<name>.b.json`
// in `testdata/expression_equality` differ in one place.

// The fixtures' directory, in temp memory.
fixtures :: proc() -> string {
	return testkit.crate_file("crates/core/style", "testdata/expression_equality")
}

// The expression of the fixture `name` (released with `support.arc_release`), or why it
// doesn't parse, in temp memory. A fixture that can't be read, or isn't JSON,
// panics.
parse_file :: proc(name: string) -> (expr: ^Shared_Expr, err: Maybe(string)) {
	path, _ := os.join_path({fixtures(), name}, context.temp_allocator)
	text, read_err := os.read_entire_file_from_path(path, context.temp_allocator)
	if read_err != nil {
		panic(fmt.tprintf("%s: %v", path, read_err))
	}
	document, json_err := serde_json.from_str(string(text), context.temp_allocator)
	if json_err != nil {
		panic(fmt.tprintf("%s: not JSON", path))
	}
	parsed, parse_err := parse_expression(&document)
	if message, failed := parse_err.?; failed {
		return {}, fmt.tprintf("%s: %s", name, message)
	}
	return parsed, nil
}

// Why the fixtures `name` break the contract, in temp memory; nil when they
// keep it.
check :: proc(name: string) -> Maybe(string) {
	a1, a1_err := parse_file(fmt.tprintf("%s.a.json", name))
	if a1_err != nil {
		return a1_err
	}
	defer support.arc_release(a1)
	a2, a2_err := parse_file(fmt.tprintf("%s.a.json", name))
	if a2_err != nil {
		return a2_err
	}
	defer support.arc_release(a2)
	b, b_err := parse_file(fmt.tprintf("%s.b.json", name))
	if b_err != nil {
		return b_err
	}
	defer support.arc_release(b)
	if !expr_equal(&a1.expr, &a2.expr) {
		return fmt.tprintf("%s: a != a", name)
	}
	if expr_equal(&a1.expr, &b.expr) {
		return fmt.tprintf("%s: a == b", name)
	}
	// An expression of another kind of node.
	other: Expr
	if expr_literal_value(&b.expr) != nil {
		other = id()
	} else {
		other = dsl_literal(Expression_Value(f64(0.0)))
	}
	if expr_equal(&b.expr, &other) {
		return fmt.tprintf("%s: b == %s", name, expr_operator(&other))
	}
	return nil
}

@(test)
expression__tests__equality__expressions_equal_only_what_they_parse_alike :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	entries, read_err := os.read_all_directory_by_path(fixtures(), context.temp_allocator)
	if !testing.expect_value(t, read_err, nil) {
		return
	}
	names := make([dynamic]string, context.temp_allocator)
	for entry in entries {
		if strings.has_suffix(entry.name, ".a.json") {
			name := entry.name[:len(entry.name) - len(".a.json")]
			locale := strings.has_prefix(name, "collator") || strings.has_prefix(name, "number-format")
			if !has_left_out_operator(name) && (FEATURE_LOCALE || !locale) {
				append(&names, name)
			}
		}
	}
	slice.sort(names[:])
	testing.expect(t, len(names) != 0)
	failures := make([dynamic]string, context.temp_allocator)
	for name in names {
		if failure, failed := check(name).?; failed {
			append(&failures, failure)
		}
	}
	testing.expectf(t, len(failures) == 0, "%s", strings.join(failures[:], "\n", context.temp_allocator))
}
