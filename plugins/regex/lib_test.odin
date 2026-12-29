#+test
#+private file
package mln_plugins_regex

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// The replaced string is from `context.allocator`.
evaluate :: proc(
	table: ^mln_plugin.Expression_Plugin_Type($P),
	plugin: ^P,
	args: []mln_plugin.Expr_Arg,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	cx: mln_plugin.Expr_Eval_Cx
	return table.evaluate(plugin, 0, args, &cx, context.allocator)
}

evaluate_match :: proc(plugin: ^Regex_Match_Plugin, text, pattern: string) -> (matched: bool, err: Maybe(string)) {
	args := []mln_plugin.Expr_Arg{mln_plugin.Expr_Arg_String(text), mln_plugin.Expr_Arg_String(pattern)}
	value := evaluate(&regex_match_plugin_type, plugin, args) or_return
	return value.(bool) or_else false, nil
}

unescape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(s); i += 1 {
		if s[i] != '\\' || i + 1 == len(s) {
			strings.write_byte(&b, s[i])
			continue
		}
		i += 1
		switch s[i] {
		case 'n':
			strings.write_byte(&b, '\n')
		case 't':
			strings.write_byte(&b, '\t')
		case 'r':
			strings.write_byte(&b, '\r')
		case:
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

@(test)
port__lib__evaluate_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/evaluate.txt")
	data, read_err := os.read_entire_file(path, context.allocator)
	defer delete(data)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return
	}
	matcher := regex_match_plugin_make()
	defer regex_match_plugin_destroy(&matcher)
	replacer := regex_replace_plugin_make()
	defer regex_replace_plugin_destroy(&replacer)
	checked := 0
	lines := string(data)
	for line in strings.split_lines_iterator(&lines) {
		fields := strings.split(line, "\t", context.temp_allocator)
		is_match := fields[0] == "match"
		if !testing.expectf(t, len(fields) >= 4, "malformed line: %s", line) {
			return
		}
		text, pattern := unescape(fields[1]), unescape(fields[2])
		value: mln_plugin.Expr_Value
		err: Maybe(string)
		outcome: []string
		if is_match {
			// The cache must not keep the caller's text.
			key := strings.clone(pattern)
			value, err = evaluate(
				&regex_match_plugin_type,
				&matcher,
				{mln_plugin.Expr_Arg_String(text), mln_plugin.Expr_Arg_String(key)},
			)
			delete(key)
			outcome = fields[3:]
		} else {
			value, err = evaluate(
				&regex_replace_plugin_type,
				&replacer,
				{
					mln_plugin.Expr_Arg_String(text),
					mln_plugin.Expr_Arg_String(pattern),
					mln_plugin.Expr_Arg_String(unescape(fields[3])),
				},
			)
			outcome = fields[4:]
		}
		switch outcome[0] {
		case "!":
			testing.expectf(t, (err.? or_else "") == unescape(outcome[1]), "%s: got %v", line, err)
			_, is_null := value.(mln_plugin.Expr_Value_Null)
			testing.expect(t, is_null)
		case "=":
			replaced, is_string := value.(mln_plugin.Expr_Value_String)
			testing.expectf(
				t,
				err == nil && is_string && string(replaced) == unescape(outcome[1]),
				"%s: got %v, %v",
				line,
				value,
				err,
			)
			// Also where nothing matched: the value is the caller's own.
			delete(string(replaced))
		case:
			matched, is_bool := value.(bool)
			testing.expectf(
				t,
				err == nil && is_bool && matched == (outcome[0] == "1"),
				"%s: got %v, %v",
				line,
				value,
				err,
			)
		}
		checked += 1
	}
	testing.expect_value(t, checked, 818)
}

@(test)
port__lib__evaluate_rejects_other_arguments :: proc(t: ^testing.T) {
	testkit.begin(t)
	matcher := regex_match_plugin_make()
	defer regex_match_plugin_destroy(&matcher)
	replacer := regex_replace_plugin_make()
	defer regex_replace_plugin_destroy(&replacer)
	S :: mln_plugin.Expr_Arg_String
	match_cases := [?][]mln_plugin.Expr_Arg{{}, {S("a")}, {S("a"), true}, {f64(1), S("a")}, {S("a"), S("a"), S("a")}}
	for args in match_cases {
		value, err := evaluate(&regex_match_plugin_type, &matcher, args)
		testing.expect_value(t, err.? or_else "", "org.maplibre.mlnrs.plugin.regex-match expects (string, string)")
		_, is_null := value.(mln_plugin.Expr_Value_Null)
		testing.expect(t, is_null)
	}
	replace_cases := [?][]mln_plugin.Expr_Arg {
		{},
		{S("a"), S("a")},
		{true, S("a"), S("a")},
		{S("a"), true, S("a")},
		{S("a"), S("a"), mln_plugin.Expr_Arg_Null{}},
		{S("a"), S("a"), S("a"), S("a")},
	}
	for args in replace_cases {
		value, err := evaluate(&regex_replace_plugin_type, &replacer, args)
		testing.expect_value(
			t,
			err.? or_else "",
			"org.maplibre.mlnrs.plugin.regex-replace expects (string, string, string)",
		)
		_, is_null := value.(mln_plugin.Expr_Value_Null)
		testing.expect(t, is_null)
	}
	testing.expect_value(t, len(matcher.cache.regexes), 0)
	testing.expect_value(t, len(replacer.cache.regexes), 0)
}

@(test)
port__lib__the_cache_is_cleared_when_full :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := regex_match_plugin_make()
	defer regex_match_plugin_destroy(&plugin)
	for i in 0 ..< 64 {
		matched, err := evaluate_match(&plugin, "17", fmt.tprintf("^%d$", i))
		testing.expect(t, err == nil && matched == (i == 17))
	}
	testing.expect_value(t, len(plugin.cache.regexes), 64)

	// Neither a hit nor an error clears it.
	matched, err := evaluate_match(&plugin, "0", "^0$")
	testing.expect(t, matched && err == nil)
	_, err = evaluate_match(&plugin, "0", "[")
	testing.expect(t, err != nil)
	testing.expect_value(t, len(plugin.cache.regexes), 64)

	// An evaluation that holds an entry keeps it alive past the clearing.
	held := support.arc_clone(plugin.cache.regexes["^17$"])
	defer support.arc_release(held)
	testing.expect_value(t, support.arc_strong_count(held), 2)

	// A pattern the full cache lacks does.
	matched, err = evaluate_match(&plugin, "x", "x")
	testing.expect(t, matched && err == nil)
	testing.expect_value(t, len(plugin.cache.regexes), 1)
	testing.expect_value(t, support.arc_strong_count(plugin.cache.regexes["x"]), 1)
	testing.expect_value(t, support.arc_strong_count(held), 1)
}

@(test)
port__lib__plugins_and_clones_share_one_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := regex_cache_create()
	matcher := Regex_Match_Plugin {
		cache = regex_cache_clone(cache),
	}
	replacer := Regex_Replace_Plugin {
		cache = cache,
	}
	matcher_clone := regex_match_plugin_clone(&matcher)
	replacer_clone := regex_replace_plugin_clone(&replacer)
	testing.expect_value(t, support.arc_strong_count(cache), 4)
	testing.expect(t, matcher.cache == cache && matcher_clone.cache == cache)
	testing.expect(t, replacer.cache == cache && replacer_clone.cache == cache)

	matched, err := evaluate_match(&matcher, "Route 66", "\\d+")
	testing.expect(t, matched && err == nil)
	regex_match_plugin_destroy(&matcher)
	regex_match_plugin_destroy(&matcher)
	testing.expect_value(t, matcher, Regex_Match_Plugin{})
	regex_replace_plugin_destroy(&replacer)
	regex_replace_plugin_destroy(&replacer)
	testing.expect_value(t, replacer, Regex_Replace_Plugin{})
	testing.expect_value(t, support.arc_strong_count(cache), 2)

	shared := cache.regexes["\\d+"]
	S :: mln_plugin.Expr_Arg_String
	value, replace_err := evaluate(&regex_replace_plugin_type, &replacer_clone, {S("Route 66"), S("\\d+"), S("[$0]")})
	testing.expect_value(t, replace_err, nil)
	replaced, _ := value.(mln_plugin.Expr_Value_String)
	defer delete(string(replaced))
	testing.expect_value(t, string(replaced), "Route [66]")
	testing.expect(t, len(cache.regexes) == 1 && cache.regexes["\\d+"] == shared)

	regex_replace_plugin_destroy(&replacer_clone)
	testing.expect_value(t, support.arc_strong_count(cache), 1)
	regex_match_plugin_destroy(&matcher_clone)
}

@(test)
port__lib__threads_evaluate_through_one_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	Shared :: struct {
		plugin:   Regex_Match_Plugin,
		start:    sync.Barrier,
		failures: int, // atomic
	}
	// The cache allocates on every thread.
	allocator := support.process_allocator()
	shared: Shared
	shared.plugin = regex_match_plugin_make(allocator)
	defer regex_match_plugin_destroy(&shared.plugin)
	threads: [4]^thread.Thread
	sync.barrier_init(&shared.start, len(threads))
	for &handle in threads {
		handle = thread.create_and_start_with_poly_data(
		&shared,
		proc(shared: ^Shared) {
			sync.barrier_wait(&shared.start)
			// More patterns than the cache holds, so threads race to insert
			// the same one and clear entries that others are using.
			for n in 0 ..< 3000 {
				i := n % 100
				matched, err := evaluate_match(&shared.plugin, "42", fmt.tprintf("^%d$", i))
				if err != nil || matched != (i == 42) {
					sync.atomic_add_explicit(&shared.failures, 1, .Relaxed)
				}
				free_all(context.temp_allocator)
			}
		},
		)
	}
	for handle in threads {
		thread.destroy(handle)
	}
	testing.expect_value(t, sync.atomic_load_explicit(&shared.failures, .Relaxed), 0)
	testing.expect(t, len(shared.plugin.cache.regexes) <= 64)
}

// What the cache keeps outlives the evaluation, so none of it may come from
// the evaluating thread's allocator.
@(test)
port__lib__the_cache_keeps_nothing_from_the_evaluations_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := regex_match_plugin_make()
	defer regex_match_plugin_destroy(&plugin)
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	{
		context.allocator = mem.tracking_allocator(&tracking)
		// One more than the cache holds: nor may the map that replaces a full
		// cache's.
		for i in 0 ..< 65 {
			_, err := evaluate_match(&plugin, "17", fmt.tprintf("^(?P<n>%d)$|\\p{{Greek}}", i))
			testing.expect_value(t, err, nil)
		}
		_, bad_err := evaluate_match(&plugin, "", "[")
		testing.expect(t, bad_err != nil)
	}
	testing.expect_value(t, len(plugin.cache.regexes), 1)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}

// An allocator that, on its first allocation once armed, evaluates `pattern`
// itself: another evaluation compiling the same pattern between the outer
// one's miss and its insertion.
Interleaving :: struct {
	backing:  runtime.Allocator,
	plugin:   ^Regex_Match_Plugin,
	pattern:  string, // Armed when not empty.
	inserted: ^support.Arc, // Strong. What the inner evaluation cached.
}

interleaving_allocator_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	self := (^Interleaving)(data)
	if self.pattern != "" && (mode == .Alloc || mode == .Alloc_Non_Zeroed) {
		pattern := self.pattern
		self.pattern = ""
		// Hangs or crashes if the caller compiles under the lock.
		_, _ = evaluate_match(self.plugin, "", pattern)
		self.inserted = self.plugin.cache.regexes[pattern]
		support.arc_retain(self.inserted)
	}
	return self.backing.procedure(self.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
port__lib__the_later_of_two_compilations_replaces_the_cached_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	interleaving := Interleaving {
		backing = context.allocator,
	}
	plugin := regex_match_plugin_make(runtime.Allocator{procedure = interleaving_allocator_proc, data = &interleaving})
	defer regex_match_plugin_destroy(&plugin)
	interleaving.plugin = &plugin
	for i in 0 ..< 63 {
		_, err := evaluate_match(&plugin, "", fmt.tprintf("^%d$", i))
		testing.expect_value(t, err, nil)
	}
	testing.expect_value(t, len(plugin.cache.regexes), 63)

	// The other evaluation fills the cache with this very pattern, so the
	// insertion replaces the entry instead of clearing the cache.
	interleaving.pattern = "x"
	matched, err := evaluate_match(&plugin, "x", "x")
	testing.expect(t, matched && err == nil)
	testing.expect_value(t, interleaving.pattern, "")
	testing.expect_value(t, len(plugin.cache.regexes), 64)
	cached := plugin.cache.regexes["x"]
	if testing.expect(t, cached != nil && interleaving.inserted != nil) {
		testing.expect(t, &cached.arc != interleaving.inserted)
		testing.expect_value(t, support.arc_strong_count(cached), 1)
		testing.expect_value(t, support.arc_strong_count(interleaving.inserted), 1)
	}
	support.arc_release(interleaving.inserted)

	// A hit keeps the cached value.
	matched, err = evaluate_match(&plugin, "x", "x")
	testing.expect(t, matched && err == nil)
	testing.expect(t, plugin.cache.regexes["x"] == cached)
}

// Takes ownership of `overloads`, which are to be from `allocator`.
expect_overload :: proc(
	t: ^testing.T,
	overloads: []mln_plugin.Expr_Overload_Desc,
	strings_: int,
	result: mln_plugin.Expr_Type,
	allocator := context.allocator,
) {
	result := result
	defer {
		support.destroy_all(overloads[:], mln_plugin.expr_overload_desc_destroy, allocator)
		delete(overloads, allocator)
	}
	if !testing.expect_value(t, len(overloads), 1) {
		return
	}
	params, is_fixed := overloads[0].params.([dynamic]mln_plugin.Expr_Type)
	if !testing.expect(t, is_fixed && len(params) == strings_) {
		return
	}
	// The array comes from the caller's allocator.
	testing.expect(t, params.allocator == allocator)
	for param in params {
		_, is_string := param.(mln_plugin.Expr_Type_String)
		testing.expect(t, is_string)
	}
	testing.expect(t, mln_plugin.expr_type_equal(&overloads[0].result, &result))
	testing.expect_value(t, overloads[0].capabilities, mln_plugin.Expr_Capabilities{})
}

@(test)
port__lib__overloads_describe_pure_functions_of_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	matcher := regex_match_plugin_make()
	defer regex_match_plugin_destroy(&matcher)
	testing.expect_value(t, regex_match_plugin_type.name, "org.maplibre.mlnrs.plugin.regex-match")
	expect_overload(
		t,
		regex_match_plugin_type.overloads(&matcher, context.allocator),
		2,
		mln_plugin.Expr_Type_Boolean{},
	)
	replacer := regex_replace_plugin_make()
	defer regex_replace_plugin_destroy(&replacer)
	testing.expect_value(t, regex_replace_plugin_type.name, "org.maplibre.mlnrs.plugin.regex-replace")
	expect_overload(
		t,
		regex_replace_plugin_type.overloads(&replacer, context.allocator),
		3,
		mln_plugin.Expr_Type_String{},
	)
}

// Every proc that takes an allocator uses it for all it returns or keeps, never
// `context.allocator`.
@(test)
port__lib__what_is_returned_comes_from_the_allocator_given :: proc(t: ^testing.T) {
	testkit.begin(t)
	given := context.allocator
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, given)
	defer mem.tracking_allocator_destroy(&tracking)
	{
		context.allocator = mem.tracking_allocator(&tracking)

		matcher := regex_match_plugin_make(given)
		defer regex_match_plugin_destroy(&matcher)
		testing.expect(t, matcher.cache.allocator == given && matcher.cache.regexes.allocator == given)
		expect_overload(
			t,
			regex_match_plugin_type.overloads(&matcher, given),
			2,
			mln_plugin.Expr_Type_Boolean{},
			given,
		)

		replacer := regex_replace_plugin_make(given)
		defer regex_replace_plugin_destroy(&replacer)
		testing.expect(t, replacer.cache.allocator == given && replacer.cache.regexes.allocator == given)
		expect_overload(
			t,
			regex_replace_plugin_type.overloads(&replacer, given),
			3,
			mln_plugin.Expr_Type_String{},
			given,
		)

		S :: mln_plugin.Expr_Arg_String
		cx: mln_plugin.Expr_Eval_Cx
		for replacement in ([]string{"[$0]", "-"}) {
			args := []mln_plugin.Expr_Arg{S("Route 66"), S("\\d+"), S(replacement)}
			value, err := regex_replace_plugin_type.evaluate(&replacer, 0, args, &cx, given)
			testing.expect_value(t, err, nil)
			mln_plugin.expr_value_destroy(&value, given)
		}
	}
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}

// A host that keeps the plugins it is given until `host_destroy`, or drops
// one and returns `err` once `accepts` of them were added.
Host :: struct {
	registrar: mln_plugin.Plugin_Registrar,
	plugins:   [dynamic]support.Erased, // Owned.
	calls:     int,
	accepts:   int,
	err:       mln_plugin.Error,
}

@(rodata)
host_vtable := mln_plugin.Plugin_Registrar_VTable {
	add_expression_plugin = host_add_expression_plugin,
}

host_add_expression_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Expression_Plugin_Type(struct {}),
) -> mln_plugin.Error {
	host := container_of(registrar, Host, "registrar")
	plugin := plugin
	host.calls += 1
	if len(host.plugins) == host.accepts {
		support.erased_destroy(&plugin)
		return host.err
	}
	append(&host.plugins, plugin)
	return nil
}

host_destroy :: proc(host: ^Host) {
	support.destroy_list(&host.plugins, support.erased_destroy)
}

@(test)
port__lib__register_adds_both_plugins_over_one_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := Host {
		registrar = {vtable = &host_vtable},
		accepts = 2,
	}
	defer host_destroy(&host)
	// The cache is to come from the allocator given, not from the context's.
	given := context.allocator
	{
		context.allocator = support.process_allocator()
		testing.expect(t, register(&host.registrar, given) == nil)
	}
	if !testing.expect_value(t, len(host.plugins), 2) {
		return
	}
	matcher, is_match := support.erased_get(host.plugins[0], Regex_Match_Plugin)
	replacer, is_replace := support.erased_get(host.plugins[1], Regex_Replace_Plugin)
	if testing.expect(t, is_match && is_replace) {
		testing.expect(t, matcher.cache == replacer.cache)
		testing.expect(t, matcher.cache.allocator == given && matcher.cache.regexes.allocator == given)
		testing.expect_value(t, support.arc_strong_count(matcher.cache), 2)
	}
}

// `register` releases the cache on either error: the leak check sees it.
@(test)
port__lib__register_returns_the_hosts_error_and_drops_the_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	for accepts in 0 ..< 2 {
		host := Host {
			registrar = {vtable = &host_vtable},
			accepts = accepts,
			err = mln_plugin.error_already_exists("taken"),
		}
		defer host_destroy(&host)
		testing.expect(t, register(&host.registrar) == host.err)
		testing.expect_value(t, host.calls, accepts + 1)
	}
}
