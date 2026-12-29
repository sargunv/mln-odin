// Two style expressions of regular expressions:
//
// - `Regex_Match_Plugin` (`org.maplibre.mlnrs.plugin.regex-match`) tests
//   whether one matches anywhere in a string.
// - `Regex_Replace_Plugin` (`org.maplibre.mlnrs.plugin.regex-replace`) replaces
//   all its matches in a string, with `$1` for a capture group.
//
// They are built solely on the plugin SDK, so they register alike on an
// in-process registry and over the C plugin ABI.
package mln_plugins_regex

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import regex "mln:third_party/regex"

// Style expression name for `Regex_Match_Plugin`.
REGEX_MATCH_EXPRESSION :: "org.maplibre.mlnrs.plugin.regex-match"

// Style expression name for `Regex_Replace_Plugin`.
REGEX_REPLACE_EXPRESSION :: "org.maplibre.mlnrs.plugin.regex-replace"

// Maximum number of compiled regular expressions retained in a `Regex_Cache`.
@(private = "file")
REGEX_CACHE_LIMIT :: 64

// Thread-safe bounded cache of compiled regular expressions that can be shared
// between `Regex_Match_Plugin` and `Regex_Replace_Plugin`.
//
// The header's `allocator` allocates the map, its keys and the compiled
// regexes, on whichever thread evaluates: it must be thread-safe. Crosses
// threads.
Regex_Cache :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// Owned keys, Strong values.
	regexes:   map[string]^Shared_Regex, // guarded by mutex
}

// A compiled regex shared between the cache and the evaluations holding it, so
// an evicted one stays alive while an evaluation still uses it.
@(private = "file")
Shared_Regex :: struct {
	using arc: support.Arc,
	regex:     regex.Regex, // Owned.
}

// An empty cache. Returns memory from `allocator`, which must be thread-safe;
// release it with `regex_cache_destroy`.
@(require_results)
regex_cache_create :: proc(allocator := context.allocator) -> ^Regex_Cache {
	return support.arc_create(
		Regex_Cache{regexes = make(map[string]^Shared_Regex, allocator)},
		regex_cache_contents_destroy,
		allocator,
	)
}

// Adds a strong reference. Nil is allowed.
@(require_results)
regex_cache_clone :: proc(cache: ^Regex_Cache) -> ^Regex_Cache {
	return support.arc_clone(cache)
}

// Releases one strong reference.
regex_cache_destroy :: proc(cache: ^Regex_Cache) {
	support.arc_release(cache)
}

@(private = "file")
regex_cache_contents_destroy :: proc(cache: ^Regex_Cache) {
	// No reference is left, so nothing else can hold the mutex.
	regex_cache_entries_destroy(cache.regexes, cache.allocator)
}

@(private = "file")
shared_regex_destroy :: proc(self: ^Shared_Regex) {
	regex.regex_destroy(&self.regex)
}

// Returns a strong reference to the compiled `pattern`, compiling it outside
// the lock on a miss; the caller releases it with `support.arc_release`.
// Inserting into a full cache that lacks `pattern` clears the whole cache
// first; the cleared entries are released after unlocking. The error text
// (`invalid regex '{pattern}': {err}`) lives in temp memory.
@(private = "file")
regex_cache_get_or_compile :: proc(cache: ^Regex_Cache, pattern: string) -> (re: ^Shared_Regex, err: Maybe(string)) {
	{
		sync.guard(&cache.mutex)
		if cached, found := cache.regexes[pattern]; found {
			return support.arc_clone(cached), nil
		}
	}
	compiled_regex, regex_err := regex.regex_make(pattern, cache.allocator)
	if regex_err != nil {
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "invalid regex '%s': ", pattern)
		regex.error_format(&b, regex_err)
		return nil, strings.to_string(b)
	}
	compiled := support.arc_create(Shared_Regex{regex = compiled_regex}, shared_regex_destroy, cache.allocator)
	// What the insertion drops, released after unlocking.
	cleared: map[string]^Shared_Regex
	replaced: ^Shared_Regex
	{
		sync.guard(&cache.mutex)
		cached, found := cache.regexes[pattern]
		if len(cache.regexes) >= REGEX_CACHE_LIMIT && !found {
			cleared = cache.regexes
			cache.regexes = make(map[string]^Shared_Regex, cache.allocator)
		}
		if found {
			// Another evaluation compiled the same pattern meanwhile: the newer
			// value replaces its one and the key stays.
			replaced = cached
			cache.regexes[pattern] = support.arc_clone(compiled)
		} else {
			cache.regexes[strings.clone(pattern, cache.allocator)] = support.arc_clone(compiled)
		}
	}
	regex_cache_entries_destroy(cleared, cache.allocator)
	support.arc_release(replaced)
	return compiled, nil
}

// Frees the keys, which came from `allocator`, and the map, and releases the
// regexes. Takes ownership of `entries`.
@(private = "file")
regex_cache_entries_destroy :: proc(entries: map[string]^Shared_Regex, allocator: runtime.Allocator) {
	for pattern, re in entries {
		delete(pattern, allocator)
		support.arc_release(re)
	}
	delete(entries)
}

// `["org.maplibre.mlnrs.plugin.regex-match", text, pattern] -> boolean`.
Regex_Match_Plugin :: struct {
	cache: ^Regex_Cache, // Strong.
}

// A plugin with its own empty cache from `allocator`, which must be
// thread-safe. Free it with `regex_match_plugin_destroy`.
@(require_results)
regex_match_plugin_make :: proc(allocator := context.allocator) -> Regex_Match_Plugin {
	return {cache = regex_cache_create(allocator)}
}

// A plugin sharing `plugin`'s cache. Free it with `regex_match_plugin_destroy`.
@(require_results)
regex_match_plugin_clone :: proc(plugin: ^Regex_Match_Plugin) -> Regex_Match_Plugin {
	return {cache = regex_cache_clone(plugin.cache)}
}

regex_match_plugin_destroy :: proc(plugin: ^Regex_Match_Plugin) {
	regex_cache_destroy(plugin.cache)
	plugin^ = {}
}

// The type of `Regex_Match_Plugin`, which `register` adds.
@(rodata)
regex_match_plugin_type := mln_plugin.Expression_Plugin_Type(Regex_Match_Plugin) {
	name      = REGEX_MATCH_EXPRESSION,
	overloads = regex_match_plugin_overloads,
	evaluate  = regex_match_plugin_evaluate,
	destroy   = regex_match_plugin_destroy,
}

// Returns memory from `allocator`; the caller frees each descriptor with
// `expr_overload_desc_destroy`, then the array.
@(private = "file")
regex_match_plugin_overloads :: proc(
	plugin: ^Regex_Match_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	overloads := make([dynamic]mln_plugin.Expr_Overload_Desc, 0, 1, allocator)
	params := slice.clone_to_dynamic(
		[]mln_plugin.Expr_Type{mln_plugin.Expr_Type_String{}, mln_plugin.Expr_Type_String{}},
		allocator,
	)
	append(&overloads, mln_plugin.Expr_Overload_Desc{params = params, result = mln_plugin.Expr_Type_Boolean{}})
	return overloads[:]
}

// The error text lives in temp memory.
@(private = "file")
regex_match_plugin_evaluate :: proc(
	plugin: ^Regex_Match_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	MISMATCH :: "org.maplibre.mlnrs.plugin.regex-match expects (string, string)"
	if len(args) != 2 {
		return {}, MISMATCH
	}
	text, text_ok := args[0].(mln_plugin.Expr_Arg_String)
	pattern, pattern_ok := args[1].(mln_plugin.Expr_Arg_String)
	if !text_ok || !pattern_ok {
		return {}, MISMATCH
	}
	re := regex_cache_get_or_compile(plugin.cache, string(pattern)) or_return
	defer support.arc_release(re)
	return regex.regex_is_match(&re.regex, string(text)), nil
}

// `["org.maplibre.mlnrs.plugin.regex-replace", text, pattern, replacement] -> string`.
Regex_Replace_Plugin :: struct {
	cache: ^Regex_Cache, // Strong.
}

// A plugin with its own empty cache from `allocator`, which must be
// thread-safe. Free it with `regex_replace_plugin_destroy`.
@(require_results)
regex_replace_plugin_make :: proc(allocator := context.allocator) -> Regex_Replace_Plugin {
	return {cache = regex_cache_create(allocator)}
}

// A plugin sharing `plugin`'s cache. Free it with
// `regex_replace_plugin_destroy`.
@(require_results)
regex_replace_plugin_clone :: proc(plugin: ^Regex_Replace_Plugin) -> Regex_Replace_Plugin {
	return {cache = regex_cache_clone(plugin.cache)}
}

regex_replace_plugin_destroy :: proc(plugin: ^Regex_Replace_Plugin) {
	regex_cache_destroy(plugin.cache)
	plugin^ = {}
}

// The type of `Regex_Replace_Plugin`, which `register` adds.
@(rodata)
regex_replace_plugin_type := mln_plugin.Expression_Plugin_Type(Regex_Replace_Plugin) {
	name      = REGEX_REPLACE_EXPRESSION,
	overloads = regex_replace_plugin_overloads,
	evaluate  = regex_replace_plugin_evaluate,
	destroy   = regex_replace_plugin_destroy,
}

// Returns memory from `allocator`; the caller frees each descriptor with
// `expr_overload_desc_destroy`, then the array.
@(private = "file")
regex_replace_plugin_overloads :: proc(
	plugin: ^Regex_Replace_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	overloads := make([dynamic]mln_plugin.Expr_Overload_Desc, 0, 1, allocator)
	params := slice.clone_to_dynamic(
		[]mln_plugin.Expr_Type {
			mln_plugin.Expr_Type_String{},
			mln_plugin.Expr_Type_String{},
			mln_plugin.Expr_Type_String{},
		},
		allocator,
	)
	append(&overloads, mln_plugin.Expr_Overload_Desc{params = params, result = mln_plugin.Expr_Type_String{}})
	return overloads[:]
}

// The replaced string comes from `allocator`; the error text lives in temp
// memory.
@(private = "file")
regex_replace_plugin_evaluate :: proc(
	plugin: ^Regex_Replace_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	MISMATCH :: "org.maplibre.mlnrs.plugin.regex-replace expects (string, string, string)"
	if len(args) != 3 {
		return {}, MISMATCH
	}
	text, text_ok := args[0].(mln_plugin.Expr_Arg_String)
	pattern, pattern_ok := args[1].(mln_plugin.Expr_Arg_String)
	replacement, replacement_ok := args[2].(mln_plugin.Expr_Arg_String)
	if !text_ok || !pattern_ok || !replacement_ok {
		return {}, MISMATCH
	}
	re := regex_cache_get_or_compile(plugin.cache, string(pattern)) or_return
	defer support.arc_release(re)
	// Borrows `text` or lives in temp memory: the result is a clone.
	replaced := regex.regex_replace_all(&re.regex, string(text), string(replacement))
	return mln_plugin.Expr_Value_String(strings.clone(replaced, allocator)), nil
}

// Registers `Regex_Match_Plugin` and `Regex_Replace_Plugin` (sharing one
// `Regex_Cache`) on `registrar`. The shared cache allocates from `allocator`,
// which must be thread-safe.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar, allocator := context.allocator) -> (err: mln_plugin.Error) {
	cache := regex_cache_create(allocator)
	defer regex_cache_destroy(cache)
	mln_plugin.plugin_registrar_add_expression_plugin(
		registrar,
		Regex_Match_Plugin{cache = regex_cache_clone(cache)},
		&regex_match_plugin_type,
	) or_return
	return mln_plugin.plugin_registrar_add_expression_plugin(
		registrar,
		Regex_Replace_Plugin{cache = regex_cache_clone(cache)},
		&regex_replace_plugin_type,
	)
}
