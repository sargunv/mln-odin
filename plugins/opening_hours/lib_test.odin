#+test
#+private file
package mln_plugins_opening_hours

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// 2026-06-08T10:30:00 (Monday 10:30 local time).
MONDAY_10_30 :: 1_780_914_600

evaluate :: proc(
	plugin: ^Is_Open_Now_Plugin,
	args: []mln_plugin.Expr_Arg,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	cx: mln_plugin.Expr_Eval_Cx
	return is_open_now_plugin_type.evaluate(plugin, 0, args, &cx, context.allocator)
}

evaluate_schedule :: proc(plugin: ^Is_Open_Now_Plugin, schedule: string) -> (open: bool, err: Maybe(string)) {
	value := evaluate(plugin, {mln_plugin.Expr_Arg_String(schedule)}) or_return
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
	clock := opening_hours_clock_create(0)
	defer opening_hours_clock_destroy(clock)
	plugin := is_open_now_plugin_make(opening_hours_clock_clone(clock))
	defer is_open_now_plugin_destroy(&plugin)
	checked := 0
	lines := string(data)
	for line in strings.split_lines_iterator(&lines) {
		fields := strings.split(line, "\t", context.temp_allocator)
		seconds_text, _, result := strings.partition(fields[0], " ")
		seconds, ok := strconv.parse_i64(seconds_text)
		if !testing.expectf(t, ok && len(fields) == (3 if result == "!" else 2), "malformed line: %s", line) {
			return
		}
		opening_hours_clock_set_unix_seconds(clock, seconds)
		// The cache must not keep the caller's text.
		schedule := strings.clone(unescape(fields[1]))
		value, err := evaluate(&plugin, {mln_plugin.Expr_Arg_String(schedule)})
		delete(schedule)
		if result == "!" {
			want := unescape(fields[2])
			testing.expectf(t, (err.? or_else "") == want, "%s: got %v", line, err)
			_, is_null := value.(mln_plugin.Expr_Value_Null)
			testing.expect(t, is_null)
		} else {
			open, is_bool := value.(bool)
			testing.expectf(t, err == nil && is_bool && open == (result == "1"), "%s: got %v, %v", line, value, err)
		}
		checked += 1
	}
	testing.expect_value(t, checked, 600)
}

@(test)
port__lib__evaluate_rejects_other_arguments :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The arguments are checked before the clock.
	plugin := is_open_now_plugin_make(opening_hours_clock_create(max(i64)))
	defer is_open_now_plugin_destroy(&plugin)
	cases := [?][]mln_plugin.Expr_Arg {
		{},
		{true},
		{mln_plugin.Expr_Arg_Null{}},
		{mln_plugin.Expr_Arg_String("24/7"), mln_plugin.Expr_Arg_String("24/7")},
	}
	for args in cases {
		value, err := evaluate(&plugin, args)
		testing.expect_value(t, err.? or_else "", "org.maplibre.mlnrs.plugin.is-open-now expects (string)")
		_, is_null := value.(mln_plugin.Expr_Value_Null)
		testing.expect(t, is_null)
	}
}

@(test)
port__lib__the_cache_is_cleared_when_full :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := is_open_now_plugin_make(opening_hours_clock_create(MONDAY_10_30))
	defer is_open_now_plugin_destroy(&plugin)
	for i in 0 ..< 256 {
		// Every other schedule is open at 10:30; keys arrive out of order.
		open, err := evaluate_schedule(&plugin, fmt.tprintf("%02d:00-12:%02d", 9 + i % 2 * 2, 59 - i % 60))
		testing.expect(t, err == nil && open == (i % 2 == 0))
	}
	testing.expect_value(t, len(plugin.cache.entries), 60)
	for i in 0 ..< 196 {
		_, err := evaluate_schedule(&plugin, fmt.tprintf("%02d:%02d-23:00", i / 60, i % 60))
		testing.expect_value(t, err, nil)
	}
	testing.expect_value(t, len(plugin.cache.entries), 256)
	for i in 1 ..< len(plugin.cache.entries) {
		testing.expect(t, plugin.cache.entries[i - 1].schedule < plugin.cache.entries[i].schedule)
	}

	// Neither a hit nor an error clears it.
	_, hit_err := evaluate_schedule(&plugin, "00:00-23:00")
	testing.expect_value(t, hit_err, nil)
	_, bad_err := evaluate_schedule(&plugin, "bad")
	testing.expect(t, bad_err != nil)
	testing.expect_value(t, len(plugin.cache.entries), 256)

	// A schedule the full cache lacks does.
	open, err := evaluate_schedule(&plugin, "24/7")
	testing.expect(t, open && err == nil)
	testing.expect_value(t, len(plugin.cache.entries), 1)
	testing.expect_value(t, plugin.cache.entries[0].schedule, "24/7")
	testing.expect_value(t, support.arc_strong_count(plugin.cache.entries[0].parsed), 1)
}

@(test)
port__lib__clones_share_the_clock_and_the_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	clock := opening_hours_clock_create(MONDAY_10_30)
	defer opening_hours_clock_destroy(clock)
	plugin := is_open_now_plugin_make(opening_hours_clock_clone(clock))
	clone := is_open_now_plugin_clone(&plugin)
	testing.expect_value(t, support.arc_strong_count(clock), 3)
	testing.expect(t, clone.clock == clock && clone.cache == plugin.cache)

	open, err := evaluate_schedule(&plugin, "Mo 10:00-11:00")
	testing.expect(t, open && err == nil)
	is_open_now_plugin_destroy(&plugin)
	is_open_now_plugin_destroy(&plugin)
	testing.expect_value(t, plugin, Is_Open_Now_Plugin{})
	testing.expect_value(t, support.arc_strong_count(clock), 2)
	testing.expect_value(t, len(clone.cache.entries), 1)

	opening_hours_clock_set_unix_seconds(clock, MONDAY_10_30 + 3600)
	open, err = evaluate_schedule(&clone, "Mo 10:00-11:00")
	testing.expect(t, !open && err == nil)
	is_open_now_plugin_destroy(&clone)
	testing.expect_value(t, support.arc_strong_count(clock), 1)
}

@(test)
port__lib__threads_evaluate_through_one_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	Shared :: struct {
		plugin:   Is_Open_Now_Plugin,
		start:    sync.Barrier,
		failures: int, // atomic
	}
	// The cache allocates on every thread.
	allocator := support.process_allocator()
	shared: Shared
	shared.plugin = is_open_now_plugin_make(opening_hours_clock_create(MONDAY_10_30), allocator)
	defer is_open_now_plugin_destroy(&shared.plugin)
	threads: [4]^thread.Thread
	sync.barrier_init(&shared.start, len(threads))
	for &handle in threads {
		handle = thread.create_and_start_with_poly_data(
		&shared,
		proc(shared: ^Shared) {
			sync.barrier_wait(&shared.start)
			// More schedules than the cache holds, so threads race to insert
			// the same one and clear entries that others are using.
			for n in 0 ..< 6000 {
				i := n % 600
				open, err := evaluate_schedule(
					&shared.plugin,
					fmt.tprintf("%02d:%02d-10:%02d", i / 60, i % 60, 30 + i % 2),
				)
				if err != nil || open != (i % 2 == 1) {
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
}

@(test)
port__lib__debug_text_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := is_open_now_plugin_make(opening_hours_clock_create(-42))
	defer is_open_now_plugin_destroy(&plugin)
	b := strings.builder_make(context.temp_allocator)
	is_open_now_plugin_debug_format(&b, &plugin)
	testing.expect_value(t, strings.to_string(b), "IsOpenNowPlugin { clock: OpeningHoursClock(-42), .. }")
}

@(test)
port__lib__overloads_describe_a_host_function_of_a_string :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := is_open_now_plugin_make(opening_hours_clock_create(0))
	defer is_open_now_plugin_destroy(&plugin)
	table := &is_open_now_plugin_type
	testing.expect_value(t, table.name, IS_OPEN_NOW_EXPRESSION)
	expect_overloads(t, table.overloads(&plugin, context.allocator))
}

// Takes ownership of `overloads`, which are from `context.allocator`.
expect_overloads :: proc(t: ^testing.T, overloads: []mln_plugin.Expr_Overload_Desc) {
	defer {
		support.destroy_all(overloads[:], mln_plugin.expr_overload_desc_destroy)
		delete(overloads, context.allocator)
	}
	if !testing.expect_value(t, len(overloads), 1) {
		return
	}
	params, is_fixed := overloads[0].params.([dynamic]mln_plugin.Expr_Type)
	if !testing.expect(t, is_fixed && len(params) == 1) {
		return
	}
	// The array comes from the caller's allocator.
	testing.expect(t, params.allocator == context.allocator)
	_, is_string := params[0].(mln_plugin.Expr_Type_String)
	testing.expect(t, is_string)
	_, is_boolean := overloads[0].result.(mln_plugin.Expr_Type_Boolean)
	testing.expect(t, is_boolean)
	testing.expect_value(t, overloads[0].capabilities, mln_plugin.Expr_Capabilities{.Host})
}

// A host that calls the plugin it is given, then drops it and returns `err`.
Host :: struct {
	registrar: mln_plugin.Plugin_Registrar,
	t:         ^testing.T,
	calls:     int,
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
	defer support.erased_destroy(&plugin)
	host.calls += 1
	is_open_now, ok := support.erased_get(plugin, Is_Open_Now_Plugin)
	if testing.expect(host.t, ok) {
		// The cache allocates from the allocator `register` was given.
		testing.expect(host.t, is_open_now.cache.allocator == context.allocator)
		testing.expect(host.t, is_open_now.cache.entries.allocator == context.allocator)
	}
	unit := (^struct{})(plugin.ptr)
	testing.expect_value(host.t, table.name, "org.maplibre.mlnrs.plugin.is-open-now")
	expect_overloads(host.t, table.overloads(unit, context.allocator))
	cx: mln_plugin.Expr_Eval_Cx
	value, err := table.evaluate(unit, 0, {mln_plugin.Expr_Arg_String("Mo 10:30-10:31")}, &cx, context.allocator)
	testing.expect_value(host.t, err, nil)
	testing.expect(host.t, value.(bool) or_else false)
	return host.err
}

@(test)
port__lib__register_adds_the_expression_and_returns_the_hosts_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	clock := opening_hours_clock_create(MONDAY_10_30)
	defer opening_hours_clock_destroy(clock)
	host := Host {
		registrar = {vtable = &host_vtable},
		t = t,
	}
	testing.expect(t, register(&host.registrar, opening_hours_clock_clone(clock)) == nil)
	testing.expect_value(t, host.calls, 1)
	// The registered plugin owned the reference it was given.
	testing.expect_value(t, support.arc_strong_count(clock), 1)

	host.err = mln_plugin.error_already_exists("taken")
	testing.expect(t, register(&host.registrar, opening_hours_clock_clone(clock)) == host.err)
	testing.expect_value(t, host.calls, 2)
	testing.expect_value(t, support.arc_strong_count(clock), 1)
}

// What the cache keeps outlives the evaluation, so none of it may come from
// the evaluating thread's allocator.
@(test)
port__lib__the_cache_keeps_nothing_from_the_evaluations_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := is_open_now_plugin_make(opening_hours_clock_create(MONDAY_10_30))
	defer is_open_now_plugin_destroy(&plugin)
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	{
		context.allocator = mem.tracking_allocator(&tracking)
		for schedule in ([?]string{"Mo-Fr 09:00-17:00 \"by appointment\"", "24/7", "Mo-Fr 09:00-17:00 \"by appointment\""}) {
			open, err := evaluate_schedule(&plugin, schedule)
			testing.expect(t, open && err == nil)
		}
		_, bad_err := evaluate_schedule(&plugin, "bad")
		testing.expect(t, bad_err != nil)
	}
	testing.expect_value(t, len(plugin.cache.entries), 2)
	{
		// Nor may the array that replaces a full cache's.
		context.allocator = mem.tracking_allocator(&tracking)
		for i in 0 ..< 256 {
			_, err := evaluate_schedule(&plugin, fmt.tprintf("%02d:%02d-23:00", i / 60, i % 60))
			testing.expect_value(t, err, nil)
		}
	}
	testing.expect_value(t, len(plugin.cache.entries), 2)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}

// Returns the refcount of the cached parse of `schedule`, nil if there is
// none. Borrowed: valid until the cache drops the entry.
cached :: proc(plugin: ^Is_Open_Now_Plugin, schedule: string) -> ^support.Arc {
	for entry in plugin.cache.entries {
		if entry.schedule == schedule {
			return &entry.parsed.arc
		}
	}
	return nil
}

// An allocator that, on its first allocation once armed, evaluates `schedule`
// itself: another evaluation parsing the same schedule between the outer
// one's miss and its insertion.
Interleaving :: struct {
	backing:  runtime.Allocator,
	plugin:   ^Is_Open_Now_Plugin,
	schedule: string, // Armed when not empty.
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
	if self.schedule != "" && (mode == .Alloc || mode == .Alloc_Non_Zeroed) {
		schedule := self.schedule
		self.schedule = ""
		// Hangs or crashes if the caller parses under the lock.
		_, _ = evaluate_schedule(self.plugin, schedule)
		self.inserted = cached(self.plugin, schedule)
		support.arc_retain(self.inserted)
	}
	return self.backing.procedure(self.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
port__lib__the_later_of_two_parses_replaces_the_cached_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	interleaving := Interleaving {
		backing = context.allocator,
	}
	plugin := is_open_now_plugin_make(
		opening_hours_clock_create(MONDAY_10_30),
		runtime.Allocator{procedure = interleaving_allocator_proc, data = &interleaving},
	)
	defer is_open_now_plugin_destroy(&plugin)
	interleaving.plugin = &plugin
	for i in 0 ..< 255 {
		_, err := evaluate_schedule(&plugin, fmt.tprintf("%02d:%02d-23:00", i / 60, i % 60))
		testing.expect_value(t, err, nil)
	}
	testing.expect_value(t, len(plugin.cache.entries), 255)

	// The other evaluation fills the cache with this very schedule, so the
	// insertion replaces the entry instead of clearing the cache.
	interleaving.schedule = "24/7"
	open, err := evaluate_schedule(&plugin, "24/7")
	testing.expect(t, open && err == nil)
	testing.expect_value(t, interleaving.schedule, "")
	testing.expect_value(t, len(plugin.cache.entries), 256)
	parsed := cached(&plugin, "24/7")
	if testing.expect(t, parsed != nil && interleaving.inserted != nil) {
		testing.expect(t, parsed != interleaving.inserted)
		testing.expect_value(t, support.arc_strong_count(parsed), 1)
		testing.expect_value(t, support.arc_strong_count(interleaving.inserted), 1)
	}
	support.arc_release(interleaving.inserted)

	// A hit keeps the cached value.
	open, err = evaluate_schedule(&plugin, "24/7")
	testing.expect(t, open && err == nil)
	testing.expect(t, cached(&plugin, "24/7") == parsed)
}
