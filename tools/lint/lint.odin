package mln_tools_lint

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strings"

// A lint rule. Its id (rule_ids) names it in output and in suppressions.
Rule :: enum u8 {
	Parse,
	Suppression,
	Panic,
	Type_Assert,
	No_Bounds_Check,
	Fini,
	Default_Context,
	Stderr,
	Clock,
	Darwin_Import,
	System_Import,
	Import_Alias,
	Float_To_Int,
	Core_Math,
	Fmt_Verb,
	Allocator_Error,
	Dynamic_Literals,
	Alias_Cycle,
	Encoding_Json,
	Test_Begin,
	Generated_Header,
	Load_Path,
	Os_Token,
	Layers,
	Names,
	Package_Clause,
	Reserved_Name,
	Hash_Signature,
	Format_Signature,
	Public_Variable,
	Plugin_Register,
	Port_Prose,
	Positional_Field,
	Unit,
	Arc_Reset,
	Some_Ok,
	Static_Getter,
	Error_Format,
	Context_Allocator,
	File_Map,
}

@(private, rodata)
rule_ids := [Rule]string {
	.Parse             = "parse",
	.Suppression       = "suppression",
	.Panic             = "panic",
	.Type_Assert       = "type-assert",
	.No_Bounds_Check   = "no-bounds-check",
	.Fini              = "fini",
	.Default_Context   = "default-context",
	.Stderr            = "stderr",
	.Clock             = "clock",
	.Darwin_Import     = "darwin-import",
	.System_Import     = "system-import",
	.Import_Alias      = "import-alias",
	.Float_To_Int      = "float-to-int",
	.Core_Math         = "core-math",
	.Fmt_Verb          = "fmt-verb",
	.Allocator_Error   = "allocator-error",
	.Dynamic_Literals  = "dynamic-literals",
	.Alias_Cycle       = "alias-cycle",
	.Encoding_Json     = "encoding-json",
	.Test_Begin        = "test-begin",
	.Generated_Header  = "generated-header",
	.Load_Path         = "load-path",
	.Os_Token          = "os-token",
	.Layers            = "layers",
	.Names             = "names",
	.Package_Clause    = "package-clause",
	.Reserved_Name     = "reserved-name",
	.Hash_Signature    = "hash-signature",
	.Format_Signature  = "format-signature",
	.Public_Variable   = "public-variable",
	.Plugin_Register   = "plugin-register",
	.Port_Prose        = "port-prose",
	.Positional_Field  = "positional-field",
	.Unit              = "unit",
	.Arc_Reset         = "arc-reset",
	.Some_Ok           = "some-ok",
	.Static_Getter     = "static-getter",
	.Error_Format      = "error-format",
	.Context_Allocator = "context-allocator",
	.File_Map          = "file-map",
}

rule_from_id :: proc(id: string) -> (rule: Rule, ok: bool) {
	for r in Rule {
		if rule_ids[r] == id {
			return r, true
		}
	}
	return
}

Finding :: struct {
	path:    string, // as found from the arguments
	line:    int,
	column:  int,
	rule:    Rule,
	message: string,
}

finding_less :: proc(a, b: Finding) -> bool {
	if a.path != b.path {
		return a.path < b.path
	}
	if a.line != b.line {
		return a.line < b.line
	}
	if a.column != b.column {
		return a.column < b.column
	}
	if a.rule != b.rule {
		return a.rule < b.rule
	}
	return a.message < b.message
}

// The command line.
Options :: struct {
	collection:    string `args:"pos=0,required" usage:"The mln collection's root."`,
	recursive:     bool `args:"name=r" usage:"Lint the packages below each package directory too."`,
	json:          bool `usage:"Print the compiler's -json-errors shape."`,
	packages_path: string `args:"name=packages" usage:"packages.json. Default: the collection's."`,
	names_path:    string `args:"name=names" usage:"names.tsv. Default: the one beside packages.json."`,
	repo:          string `usage:"The files copied from mln-rs. Default: the collection's upstream directory."`,
	// core:flags's name for the arguments that no other field takes.
	overflow:      [dynamic]string `usage:"The package directories to lint. Default: every package of the collection."`,
}

// What a package is, which decides the rules that apply to it.
Class :: enum u8 {
	// Every package outside `tests/`, `examples/` and `main/` directories that
	// declares no `main` proc, a tool's library included.
	Library,
	// A program: a package under `examples/` or `main/`, or one that declares
	// `main` (a bin-only crate's package). It may print and exit.
	Program,
	// A test package (under `tests/`), support/testkit and support/test_host: test code.
	Test,
}

Lint :: struct {
	collection:        string, // absolute, clean
	repo:              string, // the files copied from mln-rs, absolute, clean
	plan:              Plan,
	names:             Names, // empty without a names table
	findings:          [dynamic]Finding,
	// rust_files.tsv: an Odin file's path under the collection → the files of mln-rs that it comes from, absolute.
	sources:           map[string][dynamic]string,
	values:            map[string]map[string]Package_Value, // package key → its package-level declarations
	foreign_writes:    [dynamic]Foreign_Write,
	// The well-formed `// lint:` suppressions, by the rule each names.
	suppression_count: [Rule]int,
}

// What one run found: the findings, sorted by position, and how many
// suppressions name each rule.
Result :: struct {
	findings:          []Finding,
	suppression_count: [Rule]int,
}

Package :: struct {
	key:                     string, // the directory under the collection, as packages.json names it
	abs:                     string,
	plan:                    ^Plan_Package, // nil when packages.json does not list the package
	class:                   Class,
	files:                   [dynamic]^File,
	types:                   Package_Types,
	values:                  map[string]Package_Value, // the declarations that are not file-private
	// The names locals, parameters and package-level names never take:
	// reserved_imports and the names the package imports `mln:` packages by.
	reserved:                map[string]struct{},
	// The procs the package registers as the destructor of its scratch
	// arena's pthread key (ffi/c's scratch-key destructor).
	scratch_key_destructors: map[string]struct{},
}

File :: struct {
	pkg:             ^Package,
	node:            ^ast.File, // nil when the file does not parse
	abs:             string,
	path:            string, // as reported
	name:            string,
	lines:           []string,
	is_test:         bool, // `#+test`, a `_test.odin` file, or a file of a test package
	private:         bool, // `#+private`
	private_to_file: bool, // `#+private file`
	values:          map[string]Package_Value, // the file-private declarations
	build:           string, // the `#+build` constraints, a line each; "" when there is none
	features:        [dynamic]tokenizer.Token, // `#+feature` tags
	imports:         map[string]string, // import name → import path ("core:fmt")
	sources:         []string, // the files of mln-rs that it comes from (rust_files.tsv), absolute
	extents:         map[int]int, // line → last line of the nodes that start on it
	findings:        [dynamic]Finding,
}

is_generated :: proc(name: string) -> bool {
	return strings.has_suffix(name, "_generated.odin") || strings.has_suffix(name, "_derived.odin")
}

report :: proc(f: ^File, pos: tokenizer.Pos, rule: Rule, format: string, args: ..any) {
	append(
		&f.findings,
		Finding {
			path = f.path,
			line = max(pos.line, 1),
			column = max(pos.column, 1),
			rule = rule,
			message = fmt.aprintf(format, ..args),
		},
	)
}

// Library code: the non-test files of a library package.
lib_code :: proc(f: ^File) -> bool {
	return f.pkg.class == .Library && !f.is_test
}

// Library and test code: everything but a program's non-test files.
lib_or_test_code :: proc(f: ^File) -> bool {
	return lib_code(f) || f.is_test
}

// Lints the packages `opts` names. Returns the findings sorted by position and
// the suppression count, or `err` when the inputs can't be read.
lint_run :: proc(opts: Options) -> (result: Result, err: string) {
	l: Lint
	ok: bool
	l.collection, ok = absolute(opts.collection)
	if !ok || !os.is_directory(l.collection) {
		return {}, fmt.tprintf("%s is not a directory", opts.collection)
	}
	if opts.repo != "" {
		l.repo, _ = absolute(opts.repo)
	} else {
		l.repo = join(l.collection, "upstream")
	}

	packages_path := opts.packages_path
	if packages_path == "" {
		packages_path = find_packages_json(l.collection)
	}
	if packages_path == "" {
		return {}, "no packages.json: pass -packages:<file>"
	}
	l.plan, err = plan_load(packages_path)
	if err != "" {
		return {}, err
	}
	names_path := opts.names_path
	if names_path == "" {
		names_path = join(slashpath.dir(packages_path), "names.tsv")
	}
	if os.is_file(names_path) {
		l.names, err = names_load(names_path)
		if err != "" {
			return {}, err
		}
	}

	file_map_load(&l, opts.collection)

	dirs := make([dynamic]string)
	if len(opts.overflow) == 0 {
		collect_package_dirs(opts.collection, true, &dirs)
	} else {
		for t in opts.overflow {
			if !os.is_directory(t) {
				return {}, fmt.tprintf("%s is not a directory", t)
			}
			collect_package_dirs(t, opts.recursive, &dirs)
		}
	}
	for d in dirs {
		if err = lint_package(&l, d); err != "" {
			return {}, err
		}
	}
	check_foreign_writes(&l)
	slice.sort_by(l.findings[:], finding_less)
	return {findings = l.findings[:], suppression_count = l.suppression_count}, ""
}

// The path from the root, clean and with `/` on every system.
absolute :: proc(path: string) -> (abs: string, ok: bool) {
	p, err := os.get_absolute_path(path, context.allocator)
	if err != nil {
		return "", false
	}
	p, err = os.replace_path_separators(p, '/', context.allocator)
	return slashpath.clean(p), err == nil
}

join :: proc(elems: ..string) -> string {
	return slashpath.join(elems)
}

// The collection's packages.json, else that of the tree this tool was built
// from; "" when neither has one.
find_packages_json :: proc(collection: string) -> string {
	candidates := [2]string{join(collection, "packages.json"), join(#directory, "..", "..", "packages.json")}
	for c in candidates {
		if os.is_file(c) {
			return c
		}
	}
	return ""
}

// Appends `dir` when it holds .odin files and, with `recursive`, every such
// directory below it but hidden ones, `testdata`, `target` and `upstream`.
collect_package_dirs :: proc(dir: string, recursive: bool, out: ^[dynamic]string) {
	entries, err := os.read_directory_by_path(dir, -1, context.allocator)
	if err != nil {
		return
	}
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	for e in entries {
		if strings.has_suffix(e.name, ".odin") && !os.is_directory(e.fullpath) {
			append(out, dir)
			break
		}
	}
	if !recursive {
		return
	}
	for e in entries {
		if strings.has_prefix(e.name, ".") || !os.is_directory(e.fullpath) {
			continue
		}
		switch e.name {
		case "testdata", "target", "upstream":
			continue
		}
		collect_package_dirs(join(dir, e.name), true, out)
	}
}

package_key :: proc(l: ^Lint, abs: string) -> (key: string, ok: bool) {
	if abs == l.collection {
		return ".", true
	}
	if !strings.has_prefix(abs, l.collection) || abs[len(l.collection)] != '/' {
		return "", false
	}
	return abs[len(l.collection) + 1:], true
}

// A package's class, from where it sits and whether it declares `main`; a
// tool's library package (`tools/render_test`) is a library like any other.
classify :: proc(pkg: ^Package) -> Class {
	// testkit is linked only into tests, and test_host into them and the programs of the
	// suites: test code, not library code.
	if pkg.key == "support/testkit" || pkg.key == "support/test_host" {
		return .Test
	}
	program := false
	for seg in strings.split(pkg.key, "/", context.temp_allocator) {
		switch seg {
		case "tests":
			return .Test
		case "examples", "main":
			program = true
		}
	}
	if program || declares_main(pkg) {
		return .Program
	}
	return .Library
}

// Does a non-test file of `pkg` declare the file-scope proc `main`?
declares_main :: proc(pkg: ^Package) -> bool {
	for f in pkg.files {
		if f.node == nil || f.is_test {
			continue
		}
		found := false
		each_package_decl(f, proc(f: ^File, decl: ^ast.Value_Decl, found: ^bool) {
				for name, i in decl.names {
					if ident_name(name) == "main" &&
					   !decl.is_mutable &&
					   i < len(decl.values) &&
					   is_proc_lit(decl.values[i]) {
						found^ = true
					}
				}
			}, &found)
		if found {
			return true
		}
	}
	return false
}

// The first syntax error of the file being parsed (the parser's error
// handler has no user data); per thread, as tests lint in parallel.
@(private = "file", thread_local)
parse_error_pos: tokenizer.Pos
@(private = "file", thread_local)
parse_error_text: string

@(private = "file")
on_parse_error :: proc(pos: tokenizer.Pos, format: string, args: ..any) {
	if parse_error_text == "" {
		parse_error_pos = pos
		parse_error_text = fmt.aprintf(format, ..args)
	}
}

@(private = "file")
on_parse_warning :: proc(pos: tokenizer.Pos, format: string, args: ..any) {}

lint_package :: proc(l: ^Lint, dir: string) -> (err: string) {
	pkg := new(Package)
	ok: bool
	pkg.abs, ok = absolute(dir)
	if !ok {
		return fmt.tprintf("%s is not a directory", dir)
	}
	pkg.key, ok = package_key(l, pkg.abs)
	if !ok {
		return fmt.tprintf("%s is not inside the collection %s", dir, l.collection)
	}
	pkg.plan = l.plan.packages[pkg.key]

	entries, rerr := os.read_directory_by_path(dir, -1, context.allocator)
	if rerr != nil {
		return fmt.tprintf("cannot read %s", dir)
	}
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	ast_pkg := ast.new(ast.Package, tokenizer.Pos{}, tokenizer.Pos{})
	ast_pkg.fullpath = pkg.abs
	for e in entries {
		if !strings.has_suffix(e.name, ".odin") || os.is_directory(e.fullpath) {
			continue
		}
		f, ferr := file_load(pkg, ast_pkg, join(dir, e.name), e.name)
		if ferr != "" {
			return ferr
		}
		append(&pkg.files, f)
	}
	if len(pkg.files) == 0 {
		return ""
	}
	pkg.class = classify(pkg)
	if pkg.class == .Test {
		for f in pkg.files {
			f.is_test = true
		}
	}
	for f in pkg.files {
		path := strings.concatenate({pkg.key, "/", f.name})
		if sources, known := l.sources[path]; known {
			f.sources = sources[:]
		}
	}
	collect_package_types(pkg)
	collect_package_values(pkg)
	l.values[pkg.key] = pkg.values
	collect_scratch_key_destructors(pkg)
	collect_reserved_names(pkg)

	if pkg.plan == nil {
		first := pkg.files[0]
		pos := tokenizer.Pos {
			line   = 1,
			column = 1,
		}
		if first.node != nil && first.node.pkg_decl != nil {
			pos = first.node.pkg_decl.pos
		}
		report(first, pos, .Layers, "package %s is not in packages.json", pkg.key)
	}
	for f in pkg.files {
		if f.node == nil {
			continue
		}
		check_file(l, f)
		check_package_decls(f)
		walk_file(l, f)
	}
	check_alias_cycles(pkg)
	check_names(l, pkg)
	for f in pkg.files {
		apply_suppressions(l, f)
		append(&l.findings, ..f.findings[:])
	}
	return ""
}

file_load :: proc(pkg: ^Package, ast_pkg: ^ast.Package, path, name: string) -> (f: ^File, err: string) {
	f = new(File)
	f.pkg = pkg
	f.path = path
	f.name = name
	f.abs = join(pkg.abs, name)
	f.imports = make(map[string]string)
	f.extents = make(map[int]int)
	src, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		return nil, fmt.tprintf("cannot read %s", path)
	}
	f.lines = strings.split_lines(string(src))

	node := ast.new(ast.File, tokenizer.Pos{}, tokenizer.Pos{})
	node.pkg = ast_pkg
	node.src = string(src)
	node.fullpath = f.abs
	p := parser.default_parser()
	p.err = on_parse_error
	p.warn = on_parse_warning
	parse_error_text = ""
	parsed := parser.parse_file(&p, node)
	if !parsed || node.syntax_error_count > 0 || node.pkg_decl == nil {
		pos := parse_error_pos if parse_error_text != "" else tokenizer.Pos{line = 1, column = 1}
		text := parse_error_text if parse_error_text != "" else "no package declaration"
		report(f, pos, .Parse, "the file does not parse: %s", text)
		return f, ""
	}
	f.node = node
	// Odin builds a `_test.odin` file only in test mode, `#+test` or not.
	f.is_test = strings.has_suffix(name, "_test.odin")

	for tag in node.tags {
		text := strings.trim_space(strings.trim_prefix(tag.text, "#+"))
		word, _, rest := strings.partition(text, " ")
		rest = strings.trim_space(rest)
		switch word {
		case "test":
			f.is_test = true
		case "private":
			f.private = true
			f.private_to_file = rest == "file"
		case "build":
			f.build = rest if f.build == "" else strings.concatenate({f.build, "\n", rest})
		case "feature":
			append(&f.features, tag)
		}
	}
	for imp in node.imports {
		ipath := unquote(imp.relpath.text)
		f.imports[import_name(imp, ipath)] = ipath
	}
	return f, ""
}

// The name an import is used by: its alias, else the last element of its path.
import_name :: proc(imp: ^ast.Import_Decl, path: string) -> string {
	if imp.name.text != "" {
		return imp.name.text
	}
	name := path
	if i := strings.last_index_byte(name, ':'); i >= 0 {
		name = name[i + 1:]
	}
	if i := strings.last_index_byte(name, '/'); i >= 0 {
		name = name[i + 1:]
	}
	return name
}

unquote :: proc(s: string) -> string {
	if len(s) >= 2 && (s[0] == '"' || s[0] == '`') && s[len(s) - 1] == s[0] {
		return s[1:len(s) - 1]
	}
	return s
}

// The import path `name` refers to in `f` ("core:math"), or "" when it is not
// an import.
import_path :: proc(f: ^File, e: ^ast.Expr) -> string {
	return f.imports[ident_name(e)] or_else ""
}

// The name `f` imports `path` by, or "" when it does not import it.
import_alias :: proc(f: ^File, path: string) -> string {
	for name, p in f.imports {
		if p == path {
			return name
		}
	}
	return ""
}

ident_name :: proc(e: ^ast.Expr) -> string {
	if e == nil {
		return ""
	}
	if id, ok := e.derived_expr.(^ast.Ident); ok {
		return id.name
	}
	return ""
}

has_attribute :: proc(attrs: []^ast.Attribute, name: string) -> (attr: ^ast.Attribute, ok: bool) {
	for a in attrs {
		for elem in a.elems {
			key := elem
			if fv, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
				key = fv.field
			}
			if ident_name(key) == name {
				return a, true
			}
		}
	}
	return nil, false
}

// Calls `fn` for every package-level value declaration of `f`, including those
// inside file-scope `when` blocks.
each_package_decl :: proc {
	each_package_decl_plain,
	each_package_decl_data,
}

each_package_decl_plain :: proc(f: ^File, fn: proc(f: ^File, decl: ^ast.Value_Decl)) {
	fn := fn
	each_package_decl_data(f, proc(f: ^File, decl: ^ast.Value_Decl, fn: ^proc(f: ^File, decl: ^ast.Value_Decl)) {
			fn^(f, decl)
		}, &fn)
}

// `fn` gets `data`.
each_package_decl_data :: proc(f: ^File, fn: proc(f: ^File, decl: ^ast.Value_Decl, data: ^$D), data: ^D) {
	each_in_stmts :: proc(
		f: ^File,
		stmts: []^ast.Stmt,
		fn: proc(f: ^File, decl: ^ast.Value_Decl, data: ^D),
		data: ^D,
	) {
		for s in stmts {
			each_in_stmt(f, s, fn, data)
		}
	}
	each_in_stmt :: proc(f: ^File, s: ^ast.Stmt, fn: proc(f: ^File, decl: ^ast.Value_Decl, data: ^D), data: ^D) {
		if s == nil {
			return
		}
		#partial switch n in s.derived_stmt {
		case ^ast.Value_Decl:
			fn(f, n, data)
		case ^ast.When_Stmt:
			each_in_stmt(f, n.body, fn, data)
			each_in_stmt(f, n.else_stmt, fn, data)
		case ^ast.Block_Stmt:
			each_in_stmts(f, n.stmts, fn, data)
		}
	}
	each_in_stmts(f, f.node.decls[:], fn, data)
}

// The rules whose findings no `// lint:` comment suppresses: a layers finding
// is fixed in the import or in packages.json's edges, never hidden (a
// third-party package's import of support is an edge).
@(private)
UNSUPPRESSIBLE :: bit_set[Rule]{.Parse, .Suppression, .Layers}

// Applies the file's `// lint:` comments to its findings: drops the findings
// they suppress, reports malformed and unused ones and those naming a rule in
// UNSUPPRESSIBLE, and counts the well-formed ones by rule in `l`.
apply_suppressions :: proc(l: ^Lint, f: ^File) {
	if f.node == nil {
		return
	}
	Suppression :: struct {
		pos:   tokenizer.Pos,
		rules: [dynamic]Rule,
		used:  [dynamic]bool,
		first: int,
		last:  int,
	}
	sups := make([dynamic]Suppression)
	for group in f.node.comments {
		for tok in group.list {
			if !strings.has_prefix(tok.text, "//") {
				continue
			}
			text := strings.trim_space(tok.text[2:])
			if !strings.has_prefix(text, "lint:") {
				continue
			}
			s := Suppression {
				pos = tok.pos,
			}
			why := suppression_parse(text[len("lint:"):], &s.rules)
			if why != "" {
				report(
					f,
					tok.pos,
					.Suppression,
					"malformed suppression: %s; write `// lint: <rule>[, <rule>] (<reason>)`",
					why,
				)
				continue
			}
			kept_rules := make([dynamic]Rule)
			for r in s.rules {
				l.suppression_count[r] += 1
				if r in UNSUPPRESSIBLE {
					report(
						f,
						tok.pos,
						.Suppression,
						"%s findings are never suppressed: remove `%s` from this comment and fix what it hid (an import that packages.json lacks goes into the package's depends_on there, if its layer allows it)",
						rule_ids[r],
						rule_ids[r],
					)
					continue
				}
				append(&kept_rules, r)
			}
			s.rules = kept_rules
			resize(&s.used, len(s.rules))
			s.first, s.last = suppression_range(f, tok.pos)
			append(&sups, s)
		}
	}
	kept := make([dynamic]Finding)
	outer: for finding in f.findings {
		if finding.rule not_in UNSUPPRESSIBLE {
			for &s in sups {
				if finding.line < s.first || finding.line > s.last {
					continue
				}
				for r, i in s.rules {
					if r == finding.rule {
						s.used[i] = true
						continue outer
					}
				}
			}
		}
		append(&kept, finding)
	}
	f.findings = kept
	for s in sups {
		for r, i in s.rules {
			if !s.used[i] {
				report(f, s.pos, .Suppression, "this suppression of %s suppresses nothing; remove it", rule_ids[r])
			}
		}
	}
}

// Parses `<rule>[, <rule>] (<reason>)`; `why` says what is wrong, "" when it is well formed.
suppression_parse :: proc(text: string, rules: ^[dynamic]Rule) -> (why: string) {
	open := strings.index_byte(text, '(')
	close := strings.last_index_byte(text, ')')
	if open < 0 || close < open || strings.trim_space(text[close + 1:]) != "" {
		return "no (reason)"
	}
	if strings.trim_space(text[open + 1:close]) == "" {
		return "the reason is empty"
	}
	ids := strings.trim_space(text[:open])
	if ids == "" {
		return "no rule"
	}
	for id in strings.split(ids, ",") {
		trimmed := strings.trim_space(id)
		r, ok := rule_from_id(trimmed)
		if !ok {
			return fmt.tprintf("unknown rule %q", trimmed)
		}
		append(rules, r)
	}
	return ""
}

// The lines a suppression at `pos` covers: a trailing comment, the nodes that
// start on its line; a comment on its own line, every line up to the end of
// the nodes that start on the next code line.
suppression_range :: proc(f: ^File, pos: tokenizer.Pos) -> (first, last: int) {
	line := pos.line
	before := ""
	if line - 1 < len(f.lines) && pos.column - 1 <= len(f.lines[line - 1]) {
		before = strings.trim_space(f.lines[line - 1][:pos.column - 1])
	}
	if before != "" {
		return line, max(line, f.extents[line] or_else line)
	}
	target := line + 1
	for target <= len(f.lines) {
		t := strings.trim_space(f.lines[target - 1])
		if t != "" && !strings.has_prefix(t, "//") && !strings.has_prefix(t, "@") {
			break
		}
		target += 1
	}
	return line + 1, max(target, f.extents[target] or_else target)
}
