// The `org.maplibre.mlnrs.plugin.is-open-now` style expression,
// `Is_Open_Now_Plugin`: whether a place with an OpenStreetMap `opening_hours`
// schedule is open at the time of an `Opening_Hours_Clock`, which the host
// sets.
//
// It is built solely on the plugin SDK, so it registers alike on an in-process
// registry and over the C plugin ABI.
package mln_plugins_opening_hours

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import opening_hours "mln:third_party/opening_hours"
import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// Style expression name for `Is_Open_Now_Plugin`.
IS_OPEN_NOW_EXPRESSION :: "org.maplibre.mlnrs.plugin.is-open-now"

// Maximum number of parsed OSM `opening_hours` schedules retained in memory.
@(private = "file")
OPENING_HOURS_CACHE_LIMIT :: 256

// Small thread-safe bounded cache of parsed OSM `opening_hours` schedules.
//
// The header's `allocator` allocates the entries, their keys and the parsed
// schedules, on whichever thread evaluates: it must be thread-safe. Crosses
// threads.
@(private = "file")
Opening_Hours_Cache :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// Sorted by `schedule`.
	entries:   [dynamic]Opening_Hours_Cache_Entry, // guarded by mutex
}

// One entry of an `Opening_Hours_Cache`'s map.
@(private = "file")
Opening_Hours_Cache_Entry :: struct {
	schedule: string, // Owned.
	parsed:   ^Shared_Opening_Hours, // Strong.
}

// A parsed schedule shared between the cache and the evaluations holding it, so
// an evicted one stays alive while an evaluation still uses it.
@(private = "file")
Shared_Opening_Hours :: struct {
	using arc:     support.Arc,
	opening_hours: opening_hours.Opening_Hours, // Owned.
}

// An empty cache. Returns memory from `allocator`, which must be thread-safe;
// release it with `support.arc_release`.
@(private = "file", require_results)
opening_hours_cache_default :: proc(allocator := context.allocator) -> ^Opening_Hours_Cache {
	return support.arc_create(
		Opening_Hours_Cache{entries = make([dynamic]Opening_Hours_Cache_Entry, allocator)},
		opening_hours_cache_contents_destroy,
		allocator,
	)
}

@(private = "file")
opening_hours_cache_contents_destroy :: proc(cache: ^Opening_Hours_Cache) {
	// No reference is left, so nothing else can hold the mutex.
	opening_hours_cache_entries_destroy(cache.entries, cache.allocator)
}

@(private = "file")
shared_opening_hours_destroy :: proc(self: ^Shared_Opening_Hours) {
	opening_hours.opening_hours_destroy(&self.opening_hours)
}

// Returns a strong reference to the parsed `schedule`, parsing it outside the
// lock on a miss; the caller releases it with `support.arc_release`. Inserting
// into a full cache that lacks `schedule` clears the whole cache first; the
// cleared entries are released after unlocking. The error text (`invalid
// opening_hours '{schedule}': {err}`) lives in temp memory.
@(private = "file")
opening_hours_cache_get_or_parse :: proc(
	cache: ^Opening_Hours_Cache,
	schedule: string,
) -> (
	parsed: ^Shared_Opening_Hours,
	err: Maybe(string),
) {
	{
		sync.guard(&cache.mutex)
		if at, found := opening_hours_cache_search(cache.entries[:], schedule); found {
			return support.arc_clone(cache.entries[at].parsed), nil
		}
	}
	oh, parse_err := opening_hours.opening_hours_from_str(schedule, cache.allocator)
	if parse_err != nil {
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "invalid opening_hours '%s': ", schedule)
		opening_hours_syntax.error_format(&b, parse_err)
		return nil, strings.to_string(b)
	}
	parsed = support.arc_create(
		Shared_Opening_Hours{opening_hours = oh},
		shared_opening_hours_destroy,
		cache.allocator,
	)
	// What the insertion drops, released after unlocking.
	cleared: [dynamic]Opening_Hours_Cache_Entry
	replaced: ^Shared_Opening_Hours
	{
		sync.guard(&cache.mutex)
		at, found := opening_hours_cache_search(cache.entries[:], schedule)
		if len(cache.entries) >= OPENING_HOURS_CACHE_LIMIT && !found {
			cleared = cache.entries
			cache.entries = make([dynamic]Opening_Hours_Cache_Entry, cache.allocator)
			at = 0
		}
		if found {
			// Another evaluation parsed the same schedule meanwhile: the newer
			// value replaces its one.
			replaced = cache.entries[at].parsed
			cache.entries[at].parsed = support.arc_clone(parsed)
		} else {
			inject_at(
				&cache.entries,
				at,
				Opening_Hours_Cache_Entry {
					schedule = strings.clone(schedule, cache.allocator),
					parsed = support.arc_clone(parsed),
				},
			)
		}
	}
	opening_hours_cache_entries_destroy(cleared, cache.allocator)
	support.arc_release(replaced)
	return parsed, nil
}

// The index of the entry of `schedule` in entries sorted by it, or the index
// where it would be inserted.
@(private = "file")
opening_hours_cache_search :: proc(
	entries: []Opening_Hours_Cache_Entry,
	schedule: string,
) -> (
	index: int,
	found: bool,
) {
	return slice.binary_search_by(
		entries,
		schedule,
		proc(entry: Opening_Hours_Cache_Entry, schedule: string) -> slice.Ordering {
			return slice.Ordering(strings.compare(entry.schedule, schedule))
		},
	)
}

// Frees the keys, which came from `allocator`, and the array, and releases the
// schedules. Takes ownership of `entries`.
@(private = "file")
opening_hours_cache_entries_destroy :: proc(
	entries: [dynamic]Opening_Hours_Cache_Entry,
	allocator: runtime.Allocator,
) {
	for entry in entries {
		delete(entry.schedule, allocator)
		support.arc_release(entry.parsed)
	}
	delete(entries)
}

// Host-controlled wall clock read by `Is_Open_Now_Plugin`.
//
// Stores local wall-clock time as seconds since `1970-01-01T00:00:00` (matching
// OSM `opening_hours` local-time semantics). An application updates this clock
// on a cadence (for example, once per minute or as the user drags a time
// scrubber) and then has the map evaluate `IS_OPEN_NOW_EXPRESSION` again
// (`mln_engine.map_invalidate_expression_functions`).
//
// An update is visible to every thread of a process. When browser tile workers
// are enabled (each with its own Wasm linear memory and plugin instance), the
// host must deliver the updated timestamp to every worker and wait for each
// worker to apply and acknowledge it before it invalidates the expression, so
// that relayout jobs sent over the tile-worker port cannot observe the old
// clock.
//
// Crosses threads.
Opening_Hours_Clock :: struct {
	using arc:          support.Arc,
	local_unix_seconds: i64, // atomic
}

// Creates a clock initialized to `local_unix_seconds`. Returns memory from
// `allocator`; release it with `opening_hours_clock_destroy`.
@(require_results)
opening_hours_clock_create :: proc(local_unix_seconds: i64, allocator := context.allocator) -> ^Opening_Hours_Clock {
	return support.arc_create(Opening_Hours_Clock{local_unix_seconds = local_unix_seconds}, allocator)
}

// Adds a strong reference. Nil is allowed.
@(require_results)
opening_hours_clock_clone :: proc(clock: ^Opening_Hours_Clock) -> ^Opening_Hours_Clock {
	return support.arc_clone(clock)
}

// Releases one strong reference.
opening_hours_clock_destroy :: proc(clock: ^Opening_Hours_Clock) {
	support.arc_release(clock)
}

// Updates the local wall-clock timestamp read by `Is_Open_Now_Plugin`.
opening_hours_clock_set_unix_seconds :: proc(clock: ^Opening_Hours_Clock, local_unix_seconds: i64) {
	sync.atomic_store_explicit(&clock.local_unix_seconds, local_unix_seconds, .Relaxed)
}

// Returns the current local wall-clock timestamp in seconds since
// `1970-01-01T00:00:00`.
@(require_results)
opening_hours_clock_unix_seconds :: proc(clock: ^Opening_Hours_Clock) -> i64 {
	return sync.atomic_load_explicit(&clock.local_unix_seconds, .Relaxed)
}

// Writes `OpeningHoursClock(<seconds>)`.
@(private = "file")
opening_hours_clock_debug_format :: proc(b: ^strings.Builder, clock: ^Opening_Hours_Clock) {
	strings.write_string(b, "OpeningHoursClock(")
	strings.write_i64(b, opening_hours_clock_unix_seconds(clock))
	strings.write_byte(b, ')')
}

// `["org.maplibre.mlnrs.plugin.is-open-now", ["get", "opening_hours"]] -> boolean` (`HOST` capability).
// Evaluating it is an error while the clock is past the year 9999, the last
// that schedules cover.
Is_Open_Now_Plugin :: struct {
	clock: ^Opening_Hours_Clock, // Strong.
	cache: ^Opening_Hours_Cache, // Strong.
}

// Creates a new plugin reading local wall-clock time from `clock`. Takes
// ownership of `clock` (one strong reference). The plugin's own empty cache
// comes from `allocator`, which must be thread-safe. Free the plugin with
// `is_open_now_plugin_destroy`.
@(require_results)
is_open_now_plugin_make :: proc(clock: ^Opening_Hours_Clock, allocator := context.allocator) -> Is_Open_Now_Plugin {
	return {clock = clock, cache = opening_hours_cache_default(allocator)}
}

// A plugin sharing `plugin`'s clock and cache. Free it with
// `is_open_now_plugin_destroy`.
@(require_results)
is_open_now_plugin_clone :: proc(plugin: ^Is_Open_Now_Plugin) -> Is_Open_Now_Plugin {
	return {clock = opening_hours_clock_clone(plugin.clock), cache = support.arc_clone(plugin.cache)}
}

is_open_now_plugin_destroy :: proc(plugin: ^Is_Open_Now_Plugin) {
	opening_hours_clock_destroy(plugin.clock)
	support.arc_release(plugin.cache)
	plugin^ = {}
}

// Writes `IsOpenNowPlugin { clock: OpeningHoursClock(<seconds>), .. }`.
is_open_now_plugin_debug_format :: proc(b: ^strings.Builder, plugin: ^Is_Open_Now_Plugin) {
	strings.write_string(b, "IsOpenNowPlugin { clock: ")
	opening_hours_clock_debug_format(b, plugin.clock)
	strings.write_string(b, ", .. }")
}

// The type of `Is_Open_Now_Plugin`, which `register` adds.
@(rodata)
is_open_now_plugin_type := mln_plugin.Expression_Plugin_Type(Is_Open_Now_Plugin) {
	name      = IS_OPEN_NOW_EXPRESSION,
	overloads = is_open_now_plugin_overloads,
	evaluate  = is_open_now_plugin_evaluate,
	destroy   = is_open_now_plugin_destroy,
}

// Returns memory from `allocator`; the caller frees each descriptor with
// `expr_overload_desc_destroy`, then the array.
@(private = "file")
is_open_now_plugin_overloads :: proc(
	plugin: ^Is_Open_Now_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	overloads := make([dynamic]mln_plugin.Expr_Overload_Desc, 0, 1, allocator)
	params := slice.clone_to_dynamic([]mln_plugin.Expr_Type{mln_plugin.Expr_Type_String{}}, allocator)
	append(
		&overloads,
		mln_plugin.Expr_Overload_Desc {
			params = params,
			result = mln_plugin.Expr_Type_Boolean{},
			capabilities = {.Host},
		},
	)
	return overloads[:]
}

// The error text lives in temp memory.
@(private = "file")
is_open_now_plugin_evaluate :: proc(
	plugin: ^Is_Open_Now_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	MISMATCH :: "org.maplibre.mlnrs.plugin.is-open-now expects (string)"
	if len(args) != 1 {
		return {}, MISMATCH
	}
	schedule, ok := args[0].(mln_plugin.Expr_Arg_String)
	if !ok {
		return {}, MISMATCH
	}
	seconds := opening_hours_clock_unix_seconds(plugin.clock)
	// Schedules cover the dates before `DATE_END`, and the state of a
	// later time is not theirs to give.
	now, in_range := opening_hours_syntax.date_time_from_timestamp(seconds, 0)
	if !in_range || opening_hours_syntax.naive_date_time_cmp(now, opening_hours.DATE_END) != .Less {
		return {}, fmt.tprintf("opening_hours timestamp out of range: %d", seconds)
	}
	parsed := opening_hours_cache_get_or_parse(plugin.cache, string(schedule)) or_return
	defer support.arc_release(parsed)
	return opening_hours.opening_hours_is_open(&parsed.opening_hours, now), nil
}

// Registers `Is_Open_Now_Plugin` with `clock` on `registrar`. Takes ownership
// of `clock` (one strong reference). The plugin's cache allocates from
// `allocator`, which must be thread-safe.
register :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	clock: ^Opening_Hours_Clock,
	allocator := context.allocator,
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_expression_plugin(
		registrar,
		is_open_now_plugin_make(clock, allocator),
		&is_open_now_plugin_type,
	)
}
