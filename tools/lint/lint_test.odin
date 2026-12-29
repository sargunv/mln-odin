#+test
#+private file
package mln_tools_lint

import "core:flags"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// Each rule has `<id>.bad.txtar` and `<id>.good.txtar`. A fixture is a txtar
// archive of the files of a small repository (`-- <path> --` starts a file);
// the lines before the first file are comments and the findings the bad one
// must produce, exactly: `want <path>:<line> <rule>`. A good fixture produces
// no finding at all. What mln-rs has is under `upstream/`. Without
// its own packages.json, a fixture gets DEFAULT_PACKAGES; its names table and
// `rust_files.tsv` are optional. A finding of port-prose counts only in its own
// fixtures.
fixtures := #load_directory("testdata")

DEFAULT_PACKAGES :: `[
{"dir": "support", "kind": "support", "layer": 0, "rust_sources": ["Rust std semantics"], "depends_on": []},
{"dir": "support/testkit", "kind": "support", "layer": 0, "rust_sources": ["approx 0.5.1"], "depends_on": []},
{"dir": "sys/darwin", "kind": "support", "layer": 0, "rust_sources": ["objc2 bindings"], "depends_on": []},
{"dir": "third_party/geo_types", "kind": "dep", "layer": 0, "rust_sources": ["geo-types 0.7.21"], "depends_on": []},
{"dir": "gfx", "kind": "core", "layer": 1, "rust_sources": ["crates/core/gfx (mln_gfx)"], "depends_on": ["support"]},
{"dir": "style", "kind": "core", "layer": 2, "rust_sources": ["crates/core/style (mln_style)"], "depends_on": ["support", "third_party/geo_types"]},
{"dir": "engine", "kind": "core", "layer": 3, "rust_sources": ["crates/core/engine (mln_engine)"], "depends_on": ["gfx", "style", "support", "support/testkit", "sys/darwin"], "test_only": ["support/testkit"]},
{"dir": "engine/tests/layer_type", "kind": "core", "layer": 4, "rust_sources": ["crates/core/engine/tests/layer_type.rs"], "depends_on": ["engine", "support/testkit"]},
{"dir": "ffi/c", "kind": "ffi", "layer": 4, "rust_sources": ["ffi/c (maplibre_native_c)"], "depends_on": ["engine", "support"]},
{"dir": "tools/gen", "kind": "tool", "layer": 1, "rust_sources": ["tools/gen"], "depends_on": ["support"]},
{"dir": "tools/c_abi_gen", "kind": "tool", "layer": 0, "rust_sources": ["tools/c-abi-gen"], "depends_on": []},
{"dir": "tools/render", "kind": "tool", "layer": 4, "rust_sources": ["tools/render lib (render)"], "depends_on": ["engine", "support"]},
{"dir": "tools/render/main", "kind": "tool", "layer": 5, "rust_sources": ["tools/render/src/main.rs"], "depends_on": ["tools/render"]},
{"dir": "tools/bench", "kind": "tool", "layer": 4, "rust_sources": ["tools/bench"], "depends_on": ["engine", "support"]},
{"dir": "examples/demo", "kind": "example", "layer": 4, "rust_sources": ["examples/demo"], "depends_on": ["engine"]}
]
`

Fixture_File :: struct {
	path: string,
	data: strings.Builder,
}

Fixture :: struct {
	wants: [dynamic]string,
	files: [dynamic]Fixture_File,
}

fixture_parse :: proc(text: string) -> (fx: Fixture) {
	current := -1
	for line in strings.split_lines(text) {
		if strings.has_prefix(line, "-- ") && strings.has_suffix(line, " --") && len(line) > 6 {
			append(
				&fx.files,
				Fixture_File{path = strings.trim_space(line[3:len(line) - 3]), data = strings.builder_make()},
			)
			current = len(fx.files) - 1
			continue
		}
		if current < 0 {
			if strings.has_prefix(line, "want ") {
				append(&fx.wants, strings.trim_space(line[len("want "):]))
			}
			continue
		}
		strings.write_string(&fx.files[current].data, line)
		strings.write_byte(&fx.files[current].data, '\n')
	}
	return
}

fixture_text :: proc(name: string) -> (text: string, ok: bool) {
	for f in fixtures {
		if f.name == name {
			return string(f.data), true
		}
	}
	return "", false
}

make_dirs :: proc(t: ^testing.T, dir: string) {
	err := os.make_directory_all(dir)
	testing.expectf(t, err == nil || err == .Exist, "make_directory_all(%s): %v", dir, err)
}

// Writes the fixture into a temporary directory, lints its collection, and
// returns its findings as `<path>:<line> <rule>`, paths relative to the root.
fixture_run :: proc(t: ^testing.T, fx: ^Fixture, rule: Rule) -> (got: [dynamic]string, result: Result, ok: bool) {
	root, err := os.make_directory_temp("", "mln-lint-*", context.allocator)
	if !testing.expect_value(t, err, nil) {
		return
	}
	defer os.remove_all(root)
	has_packages := false
	for &file in fx.files {
		if file.path == "packages.json" {
			has_packages = true
		}
		path := join(root, file.path)
		make_dirs(t, os.dir(path))
		testing.expect_value(t, os.write_entire_file(path, strings.to_string(file.data)), nil)
	}
	if !has_packages {
		testing.expect_value(t, os.write_entire_file(join(root, "packages.json"), DEFAULT_PACKAGES), nil)
	}
	lint_err: string
	result, lint_err = lint_run(
		Options {
			collection = root,
			packages_path = join(root, "packages.json"),
			names_path = join(root, "names.tsv"),
			repo = join(root, "upstream"),
		},
	)
	if !testing.expectf(t, lint_err == "", "lint_run: %s", lint_err) {
		return
	}
	prefix := strings.concatenate({root, "/"})
	for f in result.findings {
		if f.rule == .Port_Prose && rule != .Port_Prose {
			continue
		}
		append(&got, fmt.aprintf("%s:%d %s", strings.trim_prefix(f.path, prefix), f.line, rule_ids[f.rule]))
		testing.expect(t, strings.has_prefix(f.path, prefix), f.path)
	}
	return got, result, true
}

// Runs both fixtures of `rule`: the bad one produces exactly its `want`
// findings, at least one of them of `rule`; the good one produces none.
expect_rule_fixtures :: proc(t: ^testing.T, rule: Rule) {
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	id := rule_ids[rule]
	for kind in ([2]string{"bad", "good"}) {
		name := fmt.aprintf("%s.%s.txtar", id, kind)
		text, found := fixture_text(name)
		if !testing.expectf(t, found, "testdata/%s is missing", name) {
			continue
		}
		fx := fixture_parse(text)
		got, _, ran := fixture_run(t, &fx, rule)
		if !ran {
			continue
		}
		if kind == "good" {
			testing.expectf(t, len(fx.wants) == 0, "%s: a good fixture wants no finding", name)
		} else {
			own := 0
			for want in fx.wants {
				if strings.has_suffix(want, strings.concatenate({" ", id})) {
					own += 1
				}
			}
			testing.expectf(t, own > 0, "%s: a bad fixture wants a %s finding", name, id)
		}
		for want in fx.wants {
			hit := false
			for g in got {
				hit = hit || g == want
			}
			testing.expectf(t, hit, "%s: missing finding %s", name, want)
		}
		for g in got {
			wanted := false
			for want in fx.wants {
				wanted = wanted || g == want
			}
			testing.expectf(t, wanted, "%s: unexpected finding %s", name, g)
		}
	}
}

@(test)
port__lint__parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Parse)
}

@(test)
port__lint__suppression :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Suppression)
}

@(test)
port__lint__panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Panic)
}

@(test)
port__lint__type_assert :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Type_Assert)
}

@(test)
port__lint__no_bounds_check :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .No_Bounds_Check)
}

@(test)
port__lint__fini :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Fini)
}

@(test)
port__lint__default_context :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Default_Context)
}

@(test)
port__lint__stderr :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Stderr)
}

@(test)
port__lint__clock :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Clock)
}

@(test)
port__lint__system_import :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .System_Import)
}

@(test)
port__lint__darwin_import :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Darwin_Import)
}

@(test)
port__lint__import_alias :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Import_Alias)
}

@(test)
port__lint__float_to_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Float_To_Int)
}

@(test)
port__lint__core_math :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Core_Math)
}

@(test)
port__lint__fmt_verb :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Fmt_Verb)
}

@(test)
port__lint__allocator_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Allocator_Error)
}

@(test)
port__lint__dynamic_literals :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Dynamic_Literals)
}

@(test)
port__lint__alias_cycle :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Alias_Cycle)
}

@(test)
port__lint__encoding_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Encoding_Json)
}

@(test)
port__lint__test_begin :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Test_Begin)
}

@(test)
port__lint__generated_header :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Generated_Header)
}

@(test)
port__lint__load_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Load_Path)
}

@(test)
port__lint__os_token :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Os_Token)
}

@(test)
port__lint__layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Layers)
}

@(test)
port__lint__names :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Names)
}

@(test)
port__lint__package_clause :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Package_Clause)
}

@(test)
port__lint__reserved_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Reserved_Name)
}

@(test)
port__lint__hash_signature :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Hash_Signature)
}

@(test)
port__lint__format_signature :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Format_Signature)
}

@(test)
port__lint__public_variable :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Public_Variable)
}

@(test)
port__lint__plugin_register :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Plugin_Register)
}

@(test)
port__lint__port_prose :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Port_Prose)
}

@(test)
port__lint__positional_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Positional_Field)
}

@(test)
port__lint__unit :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Unit)
}

@(test)
port__lint__arc_reset :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Arc_Reset)
}

@(test)
port__lint__some_ok :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Some_Ok)
}

@(test)
port__lint__static_getter :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Static_Getter)
}

@(test)
port__lint__error_format :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Error_Format)
}

@(test)
port__lint__context_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .Context_Allocator)
}

@(test)
port__lint__file_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_rule_fixtures(t, .File_Map)
}

// Every well-formed suppression counts once per rule it names, used or not,
// layers' too; malformed ones count nothing.
@(test)
port__lint__counts_suppressions_by_rule :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	want := [2][Rule]int{}
	want[0][.Panic] = 3
	want[0][.Stderr] = 2
	want[1][.Panic] = 1
	want[1][.Layers] = 1
	for name, i in ([2]string{"suppression.good.txtar", "suppression.bad.txtar"}) {
		text, found := fixture_text(name)
		if !testing.expectf(t, found, "testdata/%s is missing", name) {
			continue
		}
		fx := fixture_parse(text)
		_, result, ran := fixture_run(t, &fx, .Suppression)
		if !ran {
			continue
		}
		for r in Rule {
			testing.expectf(
				t,
				result.suppression_count[r] == want[i][r],
				"%s: %d suppressions of %s, want %d",
				name,
				result.suppression_count[r],
				rule_ids[r],
				want[i][r],
			)
		}
	}

	b := strings.builder_make()
	write_suppression_count(&b, want[0])
	testing.expect_value(
		t,
		strings.to_string(b),
		"lint: suppressions: panic 3\nlint: suppressions: stderr 2\nlint: suppressions: 5 in all\n",
	)
	strings.builder_reset(&b)
	write_suppression_count(&b, {})
	testing.expect_value(t, strings.to_string(b), "lint: suppressions: 0 in all\n")
}

@(test)
port__lint__every_fixture_belongs_to_a_rule :: proc(t: ^testing.T) {
	testkit.begin(t)
	for f in fixtures {
		id, _, rest := strings.partition(f.name, ".")
		_, known := rule_from_id(id)
		testing.expectf(
			t,
			known && (rest == "bad.txtar" || rest == "good.txtar"),
			"testdata/%s names no rule's fixture",
			f.name,
		)
	}
}

@(test)
port__lint__every_rule_has_fixtures :: proc(t: ^testing.T) {
	testkit.begin(t)
	for r in Rule {
		for kind in ([2]string{"bad", "good"}) {
			_, found := fixture_text(fmt.tprintf("%s.%s.txtar", rule_ids[r], kind))
			testing.expectf(t, found, "rule %s has no %s fixture", rule_ids[r], kind)
		}
	}
}

@(test)
port__lint__prints_unix_lines_and_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	findings := []Finding {
		{path = "engine/a.odin", line = 3, column = 5, rule = .Panic, message = "library code never calls `panic`"},
	}
	b := strings.builder_make()
	write_unix(&b, findings)
	testing.expect_value(
		t,
		strings.to_string(b),
		"engine/a.odin:3:5: Error: lint(panic): library code never calls `panic`\n",
	)

	strings.builder_reset(&b)
	count: [Rule]int
	count[.Clock] = 2
	write_json(&b, findings, count)
	text := strings.to_string(b)
	testing.expect(t, strings.contains(text, `"error_count": 1`), text)
	testing.expect(t, strings.contains(text, `"rule": "panic"`), text)
	testing.expect(t, strings.contains(text, `"file": "engine/a.odin"`), text)
	testing.expect(t, strings.contains(text, `"line": 3`), text)
	testing.expect(t, strings.contains(text, `"msgs": [`), text)
	testing.expect(t, strings.contains(text, `"suppressions": {`), text)
	testing.expect(t, strings.contains(text, `"clock": 2`), text)
}

@(test)
port__lint__parses_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	opts: Options
	usage := flags.parse(
		&opts,
		{"-json", "-r", "-packages:p.json", "-names:n.tsv", "-repo:..", "mln", "mln/engine", "mln/style"},
	)
	testing.expect(t, usage == nil)
	testing.expect(t, opts.json && opts.recursive)
	testing.expect_value(t, opts.packages_path, "p.json")
	testing.expect_value(t, opts.names_path, "n.tsv")
	testing.expect_value(t, opts.repo, "..")
	testing.expect_value(t, opts.collection, "mln")
	testing.expect_value(t, len(opts.overflow), 2)

	unknown, none: Options
	testing.expect(t, flags.parse(&unknown, {"-bogus", "mln"}) != nil)
	testing.expect(t, flags.parse(&none, {}) != nil)
}
