#+test
#+private file
package mln_ffi_runtime_tests_integration

// Command order, completions and the lifecycle of runtimes and maps.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

Applied_Result :: mln_runtime.Reply_Result(mln_runtime.Applied)

// `width` by `height` logical pixels at a scale factor of 1.
extent :: proc(width, height: u32) -> mln_engine.Logical_Extent {
	return {size = {width, height}, scale_factor = 1.0}
}

// A reply that nobody reads.
ignored :: proc() -> mln_runtime.Reply(mln_runtime.Applied) {
	return mln_runtime.reply_ignore(mln_runtime.Applied)
}

// Holds the runtime's thread until the returned sender sends.
hold_until_open :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> support.Sender(struct {}) {
	open, gate := support.channel_make(struct {})
	post_with_core(map_, gate, proc(gate: ^support.Receiver(struct {}), _: ^mln_engine.Map) {
			support.receiver_recv(gate^)
		}, proc(gate: ^support.Receiver(struct {})) {support.receiver_destroy(gate)}, loc)
	return open
}

@(test)
actor__commands__commands_run_in_the_order_each_thread_sent_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	// The gate holds the runtime's thread until every command is sent, so
	// each reply's callback runs there, in the order they apply.
	open := hold_until_open(&map_)
	defer support.sender_destroy(&open)
	// The sending thread, and the command's number or its applied sequence.
	Sent :: struct {
		thread: int,
		value:  u64,
	}
	ran := shared_list_create(Sent)
	defer support.arc_release(ran)
	applied := shared_list_create(Sent)
	defer support.arc_release(applied)
	// What a sending thread and each of its callbacks hold.
	Captures :: struct {
		map_:    mln_runtime.Map, // Owned.
		ran:     ^Shared_List(Sent), // Strong.
		applied: ^Shared_List(Sent), // Strong.
		thread:  int,
	}
	Record :: struct {
		list: ^Shared_List(Sent), // Strong.
		sent: Sent,
	}
	senders: [4]^Spawned(struct {})
	for &sender, thread_ in senders {
		captures := Captures{mln_runtime.map_clone(&map_), support.arc_clone(ran), support.arc_clone(applied), thread_}
		sender = spawn(captures, proc(c_: ^Captures) {
			context.allocator = support.process_allocator()
			defer {
				mln_runtime.map_destroy(&c_.map_)
				support.arc_release(c_.ran)
				support.arc_release(c_.applied)
			}
			for i in 0 ..< 50 {
				post_with_core(
					&c_.map_,
					Record{support.arc_clone(c_.ran), {c_.thread, u64(i)}},
					proc(record: ^Record, _: ^mln_engine.Map) {
						shared_list_push(record.list, record.sent)
					},
					proc(record: ^Record) {support.arc_release(record.list)},
				)
				callback := support.task_make(
					Record{support.arc_clone(c_.applied), {c_.thread, 0}},
					proc(record: ^Record, result: Applied_Result) {
						expect_ok(result.err)
						shared_list_push(record.list, Sent{record.sent.thread, result.value.sequence})
					},
					proc(record: ^Record) {support.arc_release(record.list)},
				)
				expect_ok(mln_runtime.map_request_repaint(&c_.map_, mln_runtime.reply_callback(callback)))
			}
		})
	}
	for sender in senders {
		spawned_join(sender)
	}
	testing.expect(t, support.sender_send(open))
	wait(command(&map_, mln_runtime.map_request_repaint))
	applied_items := shared_list_items(applied)
	testing.expect_value(t, len(applied_items), 200)
	for item, i in applied_items {
		testing.expectf(t, i == 0 || applied_items[i - 1].value < item.value, "%v", applied_items)
	}
	ran_items := shared_list_items(ran)
	testing.expect_value(t, len(ran_items), 200)
	for thread_ in 0 ..< 4 {
		next := u64(0)
		for item in ran_items {
			if item.thread == thread_ {
				testing.expect_value(t, item.value, next)
				next += 1
			}
		}
		testing.expect_value(t, next, 50)
	}
	testing.expect_value(t, mln_runtime.map_applied_sequence(&map_), mln_runtime.map_sent_sequence(&map_))
}

// A reply that adds `name` to `order` once the command succeeded.
recording :: proc($T: typeid, order: ^Shared_List(string), name: string) -> mln_runtime.Reply(T) {
	Captures :: struct {
		order: ^Shared_List(string), // Strong.
		name:  string,
	}
	callback := support.task_make(
		Captures{support.arc_clone(order), name},
		proc(c_: ^Captures, result: mln_runtime.Reply_Result(T)) {
			expect_ok(result.err)
			shared_list_push(c_.order, c_.name)
		},
		proc(c_: ^Captures) {support.arc_release(c_.order)},
	)
	return mln_runtime.reply_callback(callback)
}

@(test)
actor__commands__completions_arrive_in_send_order_across_maps_and_the_runtime :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	first, second := map_(&runtime_), map_(&runtime_)
	defer mln_runtime.map_destroy(&first)
	defer mln_runtime.map_destroy(&second)
	order := shared_list_create(string)
	defer support.arc_release(order)
	expect_ok(mln_runtime.map_request_repaint(&first, recording(mln_runtime.Applied, order, "first")))
	expect_ok(mln_runtime.runtime_clear_event_handler(&runtime_, recording(struct {}, order, "runtime")))
	expect_ok(mln_runtime.map_resize(&second, extent(100, 100), recording(mln_runtime.Applied, order, "second")))
	expect_ok(mln_runtime.map_resize(&first, extent(100, 100), recording(mln_runtime.Applied, order, "first again")))
	wait(command(&runtime_.runtime, mln_runtime.runtime_clear_resource_transform))
	names := shared_list_items(order)
	testing.expectf(t, slice.equal(names, []string{"first", "runtime", "second", "first again"}), "%v", names)
}

@(test)
actor__commands__host_code_can_call_back_into_the_library :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	Handler :: struct {
		inner_runtime: mln_runtime.Runtime, // Owned.
		inner_map:     mln_runtime.Map, // Owned.
		tx:            support.Sender(struct {}), // Owned.
	}
	tx, rx := support.channel_make(struct {})
	defer support.receiver_destroy(&rx)
	handler := mln_runtime.Event_Handler(
		support.arc_closure_create(
		Handler{mln_runtime.runtime_clone(&runtime_), mln_runtime.map_clone(&map_), tx},
		proc(env: rawptr, _: []mln_runtime.Runtime_Event) {
			// No library lock is held while the handler runs.
			c_ := (^Handler)(env)
			if shown, err := mln_runtime.map_snapshot(&c_.inner_map); err == nil {
				mln_engine.map_snapshot_destroy(&shown)
			}
			_ = mln_runtime.map_request_repaint(&c_.inner_map, ignored())
			_ = mln_runtime.runtime_clear_resource_transform(&c_.inner_runtime, mln_runtime.reply_ignore(struct {}))
			support.sender_send(c_.tx)
		},
		proc(c_: ^Handler) {
			mln_runtime.runtime_destroy(&c_.inner_runtime)
			mln_runtime.map_destroy(&c_.inner_map)
			support.sender_destroy(&c_.tx)
		},
		),
	)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_event_handler, handler))
	Done :: struct {
		map_: mln_runtime.Map, // Owned.
		done: support.Sender(bool), // Owned.
	}
	done, finished := support.channel_make(bool)
	defer support.receiver_destroy(&finished)
	callback := support.task_make(Done{mln_runtime.map_clone(&map_), done}, proc(c_: ^Done, _: Applied_Result) {
		_ = mln_runtime.map_event_mask(&c_.map_)
		if shown, err := mln_runtime.map_snapshot(&c_.map_); err == nil {
			mln_engine.map_snapshot_destroy(&shown)
		}
		support.sender_send(c_.done, mln_runtime.map_request_repaint(&c_.map_, ignored()) == nil)
	}, proc(c_: ^Done) {
		mln_runtime.map_destroy(&c_.map_)
		support.sender_destroy(&c_.done)
	})
	expect_ok(mln_runtime.map_set_style_json(&map_, EMPTY_STYLE, mln_runtime.reply_callback(callback)))
	receive(rx)
	testing.expect(t, receive(finished))
	wait(command(&runtime_.runtime, mln_runtime.runtime_clear_event_handler))
	wait(command(&map_, mln_runtime.map_release))
}

@(test)
actor__commands__creation_reply_precedes_initial_map_events :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	Delivery :: union #no_nil {
		mln_runtime.Applied,
		mln_runtime.Event_Source,
	}
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	tx, rx := support.channel_make(Delivery)
	defer support.receiver_destroy(&rx)
	handler := mln_runtime.Event_Handler(
		support.arc_closure_create(support.sender_clone(tx), proc(env: rawptr, batch: []mln_runtime.Runtime_Event) {
				for event in batch {
					support.sender_send((^support.Sender(Delivery))(env)^, Delivery(event.source))
				}
			}, support.sender_destroy),
	)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_event_handler, handler))
	created := support.task_make(tx, proc(tx: ^support.Sender(Delivery), result: Applied_Result) {
		expect_ok(result.err)
		support.sender_send(tx^, Delivery(result.value))
	}, proc(tx: ^support.Sender(Delivery)) {support.sender_destroy(tx)})
	map_, map_err := mln_runtime.runtime_create_map(&runtime_, map_options(), mln_runtime.reply_callback(created))
	expect_ok(map_err)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&runtime_.runtime, mln_runtime.runtime_clear_event_handler))

	shown := snapshot(&map_)
	defer mln_engine.map_snapshot_destroy(&shown)
	applied := mln_runtime.Applied {
		sequence                 = 1,
		generation               = shown.generation,
		render_update_generation = shown.update_generation,
	}
	first, first_came, _ := support.receiver_try_recv(rx)
	testing.expect(t, first_came)
	testing.expectf(t, first == Delivery(applied), "%v, expected %v", first, applied)
	second, second_came, _ := support.receiver_try_recv(rx)
	testing.expect(t, second_came)
	source := mln_runtime.Event_Source_Map{mln_runtime.map_id(&map_), shown.generation}
	testing.expectf(t, second == Delivery(mln_runtime.Event_Source(source)), "%v, expected %v", second, source)
}

@(test)
actor__commands__commands_sent_before_the_map_is_built_wait_for_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_, created := create_map(&runtime_, map_options())
	defer mln_runtime.map_destroy(&map_)
	resized := start(command(&map_, mln_runtime.map_resize, extent(320, 240)))
	created_applied, created_err := reply_waiter_wait(created)
	expect_ok(created_err)
	testing.expect_value(t, created_applied.sequence, 1)
	resized_applied, resized_err := reply_waiter_wait(resized)
	expect_ok(resized_err)
	testing.expect_value(t, resized_applied.sequence, 2)
	testing.expect_value(t, snapshot_extent(&map_).size, mln_style.Size{320, 240})
}

@(test)
actor__commands__a_map_that_fails_to_build_fails_its_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	options := map_options()
	options.map_.fallback_font_faces = strings.clone("not JSON")
	map_, created := create_map(&runtime_, options)
	defer mln_runtime.map_destroy(&map_)
	repaint := start(command(&map_, mln_runtime.map_request_repaint))
	_, created_err := reply_waiter_wait(created)
	expect_kind(t, created_err, .Invalid_Argument)
	_, repaint_err := reply_waiter_wait(repaint)
	expect_kind(t, repaint_err, .Invalid_State)
	_, snapshot_err := mln_runtime.map_snapshot(&map_)
	expect_kind(t, snapshot_err, .Invalid_State)
	wait(command(&map_, mln_runtime.map_release))
}

@(test)
actor__commands__creation_rejects_options_that_no_map_can_have :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	empty := mln_runtime.MAP_OPTIONS_DEFAULT
	empty.map_.size = {0, 10}
	_, empty_err := mln_runtime.runtime_create_map(&runtime_, empty, ignored())
	expect_kind(t, empty_err, .Invalid_Argument)
	scale := mln_runtime.MAP_OPTIONS_DEFAULT
	scale.map_.scale_factor = math.INF_F64
	_, scale_err := mln_runtime.runtime_create_map(&runtime_, scale, ignored())
	expect_kind(t, scale_err, .Invalid_Argument)
}

@(test)
actor__commands__failed_map_publication_releases_the_runtime_even_if_the_handle_escaped :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	published: Maybe(mln_runtime.Map)
	// A caller whose publication fails cancels the creation.
	create :: proc(runtime_: ^mln_runtime.Runtime, published: ^Maybe(mln_runtime.Map)) -> (err: mln_style.Error) {
		creation := mln_runtime.runtime_begin_create_map(runtime_, map_options(), ignored()) or_return
		defer mln_runtime.map_creation_destroy(&creation)
		published^ = mln_runtime.map_clone(&creation.map_)
		return mln_style.error_invalid_state("registration failed")
	}
	err := create(&runtime_, &published)
	expect_kind(t, err, .Invalid_State)
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
	escaped, ok := &published.?
	if testing.expect(t, ok) {
		expect_kind(t, mln_runtime.map_request_repaint(escaped, ignored()), .Invalid_State)
		mln_runtime.map_destroy(escaped)
	}
}

@(test)
actor__commands__a_released_map_rejects_its_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	clone := mln_runtime.map_clone(&map_)
	defer mln_runtime.map_destroy(&clone)
	wait(command(&map_, mln_runtime.map_release))
	expect_kind(t, mln_runtime.map_request_repaint(&clone, ignored()), .Invalid_State)
	_, snapshot_err := mln_runtime.map_snapshot(&clone)
	expect_kind(t, snapshot_err, .Invalid_State)
	expect_kind(t, mln_runtime.map_release(&clone, mln_runtime.reply_ignore(struct {})), .Invalid_State)
}

@(test)
actor__commands__a_runtime_releases_after_its_maps :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	early := mln_runtime.runtime_release(&runtime_, mln_runtime.reply_ignore(struct {}))
	expect_kind(t, early, .Invalid_State)
	wait(command(&runtime_.runtime, mln_runtime.runtime_clear_resource_transform))

	wait(command(&map_, mln_runtime.map_release))
	clone := mln_runtime.runtime_clone(&runtime_)
	defer mln_runtime.runtime_destroy(&clone)
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
	_, create_err := mln_runtime.runtime_create_map(&clone, map_options(), ignored())
	expect_kind(t, create_err, .Invalid_State)
	clear_err := mln_runtime.runtime_clear_event_handler(&clone, mln_runtime.reply_ignore(struct {}))
	expect_kind(t, clear_err, .Invalid_State)
	release_err := mln_runtime.runtime_release(&clone, mln_runtime.reply_ignore(struct {}))
	expect_kind(t, release_err, .Invalid_State)
	expect_kind(t, mln_runtime.runtime_dispose(&clone), .Invalid_State)
}

@(test)
actor__commands__a_runtime_and_map_outlive_the_thread_that_made_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	Made :: struct {
		runtime: Test_Runtime,
		map_:    mln_runtime.Map,
	}
	made := spawned_join(spawn(proc() -> Made {
			context.allocator = support.process_allocator()
			runtime_ := support_runtime_()
			map_ := map_(&runtime_)
			return {runtime_, map_}
		}))
	defer test_runtime_destroy(&made.runtime)
	defer mln_runtime.map_destroy(&made.map_)
	wait(command(&made.map_, mln_runtime.map_resize, extent(320, 240)))
	testing.expect_value(t, snapshot_extent(&made.map_).size, mln_style.Size{320, 240})
	wait(command(&made.map_, mln_runtime.map_release))
	wait(command(&made.runtime.runtime, mln_runtime.runtime_release))
}

// A provider that holds a sender, whose receiver disconnects once the
// provider is destroyed.
Destroy_Signal :: struct {
	resource_provider: mln_engine.Resource_Provider,
	destroyed:         support.Sender(struct {}), // Owned: held until the provider is destroyed.
	allocator:         runtime.Allocator, // Of this box.
}

@(rodata)
destroy_signal_vtable := mln_engine.Resource_Provider_VTable {
	request = destroy_signal_request,
	destroy = destroy_signal_destroy,
}

destroy_signal_request :: proc(_: ^mln_engine.Resource_Provider, request: mln_engine.Resource_Request) {
	_ = mln_engine.resource_request_pass_through(request)
}

destroy_signal_destroy :: proc(resource_provider: ^mln_engine.Resource_Provider) {
	self := container_of(resource_provider, Destroy_Signal, "resource_provider")
	support.sender_destroy(&self.destroyed)
	free(self, self.allocator)
}

// A runtime that is disposed, or whose handles all drop, shuts down once
// its last map goes, which lets go of its provider.
@(test)
actor__commands__a_runtime_disposed_or_dropped_shuts_down_after_its_last_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	for dispose in ([2]bool{true, false}) {
		// Not the tests' runtime, whose drop waits for the runtime's maps.
		options: mln_engine.Context_Options
		runtime_ := runtime_make(&options)
		defer mln_runtime.runtime_destroy(&runtime_)
		held, destroyed := support.channel_make(struct {})
		defer support.receiver_destroy(&destroyed)
		signal := new_clone(Destroy_Signal{destroyed = held, allocator = context.allocator})
		signal.resource_provider.vtable = &destroy_signal_vtable
		wait(command(&runtime_, mln_runtime.runtime_set_resource_provider, &signal.resource_provider))
		map_ := map_(&runtime_)
		if dispose {
			expect_ok(mln_runtime.runtime_dispose(&runtime_))
			clear_err := mln_runtime.runtime_clear_resource_provider(&runtime_, mln_runtime.reply_ignore(struct {}))
			expect_kind(t, clear_err, .Invalid_State)
		} else {
			mln_runtime.runtime_destroy(&runtime_)
		}
		wait(command(&map_, mln_runtime.map_request_repaint))
		_, came, disconnected := support.receiver_try_recv(destroyed)
		testing.expectf(t, !came && !disconnected, "dispose %v", dispose)
		mln_runtime.map_destroy(&map_)
		_, sent := support.receiver_recv(destroyed)
		testing.expectf(t, !sent, "dispose %v: the provider drops", dispose)
	}
}

@(test)
actor__commands__a_cache_file_that_cant_be_created_fails_the_runtime :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.FEATURE_SQLITE_CACHE, "a cache database") do return
	context.allocator = support.process_allocator()
	dir := temp_dir_make()
	defer temp_dir_destroy(&dir)
	unwritable := temp_dir_path(&dir, "missing-directory/cache.db")
	options := mln_engine.Context_Options {
		cache_path = unwritable,
	}
	_, err := mln_runtime.runtime_make(&options)
	expect_kind(t, err, .Invalid_Argument)
	expect_message(t, err, unwritable)

	writable := temp_dir_path(&dir, "cache.db")
	options.cache_path = writable
	runtime_, runtime_err := mln_runtime.runtime_make(&options)
	defer mln_runtime.runtime_destroy(&runtime_)
	testing.expect(t, os.exists(writable))
	expect_ok(runtime_err)
	wait(command(&runtime_, mln_runtime.runtime_release))
}

// Ends the test when the registration failed.
expect_registered :: proc(err: mln_style.Register_Error, loc := #caller_location) {
	if err == nil {
		return
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.register_error_format(&b, err)
	fmt.panicf("unwrap: %s", strings.to_string(b), loc = loc)
}

// A function whose every value is 7.
Seven :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: mln_style.Dynamic_Evaluator,
}

@(rodata)
seven_vtable := mln_style.Dynamic_Evaluator_VTable {
	evaluate = seven_evaluate,
}

seven_evaluate :: proc(
	_: ^mln_style.Dynamic_Evaluator,
	_args: []mln_style.Expr,
	_cx: ^mln_style.Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: mln_style.Expression_Value,
	err: mln_style.Evaluation_Error,
) {
	return 7.0, {}
}

layer_infos_destroy :: proc(layers: ^[dynamic]mln_engine.Layer_Info) {
	support.destroy_all(layers[:], mln_engine.layer_info_destroy)
	delete(layers^)
	layers^ = nil
}

// A runtime's maps share its registry, so their styles parse the
// functions it registers.
@(test)
actor__commands__maps_parse_against_the_runtime_registry :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	expect_registered(mln_builtins.register_builtins(&builder))
	evaluator := support.arc_create(Seven{})
	evaluator.dynamic_evaluator = {
		owner  = &evaluator.arc,
		vtable = &seven_vtable,
	}
	overloads := make([dynamic]mln_style.Dynamic_Overload)
	append(
		&overloads,
		mln_style.Dynamic_Overload {
			result = mln_style.Type_Number{},
			params = make([dynamic]mln_style.Type),
			dependencies = {},
			eval = &evaluator.dynamic_evaluator,
		},
	)
	functions := &builder.functions
	expect_registered(mln_style.functions_add_dynamic(functions, "seven", overloads))
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	options: mln_engine.Context_Options
	custom_runtime, custom_err := mln_runtime.runtime_with_registry(&options, support.arc_clone(registry))
	expect_ok(custom_err)
	custom := Test_Runtime{custom_runtime}
	defer test_runtime_destroy(&custom)
	testing.expect(t, mln_runtime.runtime_registry(&custom) == registry)

	style := `{"version":8,"sources":{"points":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},
        "layers":[{"id":"sevens","type":"circle","source":"points","filter":["==",["seven"],7]}]}`
	{
		map_ := map_(&custom)
		defer mln_runtime.map_destroy(&map_)
		testing.expect(t, mln_runtime.map_registry(&map_) == registry)
		wait(command(&map_, mln_runtime.map_set_style_json, style))
		layers := wait(command(&map_, mln_runtime.map_style_layers))
		defer layer_infos_destroy(&layers)
		testing.expectf(t, len(layers) == 1 && layers[0].id == "sevens", "%v", layers)
	}

	// A map of a runtime with the built-ins drops the layer it can't parse.
	builtins := support_runtime_()
	defer test_runtime_destroy(&builtins)
	map_ := map_(&builtins)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_set_style_json, style))
	layers := wait(command(&map_, mln_runtime.map_style_layers))
	defer layer_infos_destroy(&layers)
	testing.expectf(t, len(layers) == 0, "%v", layers)
}

@(test)
actor__commands__invalidate_expression_functions_schedules_a_render_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	invalidate :: proc(map_: ^mln_runtime.Map, names: []string) -> u64 {
		applied := wait(command(map_, mln_runtime.map_invalidate_expression_functions, names))
		return applied.render_update_generation
	}
	before := invalidate(&map_, {"font-scale"})
	all := invalidate(&map_, nil)
	testing.expectf(t, all > before, "expected a new render update generation (%d > %d)", all, before)

	wait(command(&map_, mln_runtime.map_set_style_json, EMPTY_STYLE))
	after_style := invalidate(&map_, {"font-scale"})
	testing.expectf(t, after_style > all, "expected a new render update generation (%d > %d)", after_style, all)
}

@(test)
actor__commands__a_command_group_holds_updates_back_until_it_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	before := wait(command(&map_, mln_runtime.map_request_repaint)).render_update_generation

	group, group_err := mln_runtime.map_command_group(&map_)
	expect_ok(group_err)
	nested, nested_err := mln_runtime.map_command_group(&map_)
	expect_ok(nested_err)
	held := wait(command(&map_, mln_runtime.map_update_camera, mln_engine.Camera_Update{camera = {zoom = 3.0}}))
	// The held change names the update that the outermost end shows.
	testing.expect_value(t, held.render_update_generation, before + 1)
	{
		shown := snapshot(&map_)
		defer mln_engine.map_snapshot_destroy(&shown)
		testing.expect_value(t, shown.update_generation, before)
		testing.expect_value(t, shown.view.camera.zoom, 3.0)
	}
	ended, nested_end := reply_waiter_pair(mln_runtime.Applied)
	expect_ok(mln_runtime.command_group_end(nested, ended))
	nested_applied, nested_end_err := reply_waiter_wait(nested_end)
	expect_ok(nested_end_err)
	testing.expect_value(t, nested_applied.render_update_generation, before + 1)

	mln_runtime.command_group_destroy(&group)
	testing.expect(t, wait(command(&map_, mln_runtime.map_request_repaint)).render_update_generation > before)
	expect_kind(t, wait_err(command(&map_, mln_runtime.map_end_command_group)), .Invalid_State)
}

// Only the test below reaches it.
reported_failures: struct {
	mutex: sync.Mutex,
	kinds: [4]mln_style.Error_Kind, // guarded by mutex
	count: int, // guarded by mutex
}

@(test)
actor__commands__a_discard_reply_passes_on_only_failures :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	on_failure :: proc(err: mln_style.Error) {
		sync.guard(&reported_failures.mutex)
		if reported_failures.count < len(reported_failures.kinds) {
			reported_failures.kinds[reported_failures.count] = err.kind
		}
		reported_failures.count += 1
	}
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	expect_ok(mln_runtime.map_request_repaint(&map_, mln_runtime.reply_discard(mln_runtime.Applied, on_failure)))
	expect_ok(mln_runtime.map_end_command_group(&map_, mln_runtime.reply_discard(mln_runtime.Applied, on_failure)))
	expect_ok(mln_runtime.map_request_repaint(&map_, ignored()))
	expect_ok(mln_runtime.map_end_command_group(&map_, ignored()))
	// Its failure went out before the result of a command sent after it.
	wait(command(&map_, mln_runtime.map_request_repaint))
	sync.guard(&reported_failures.mutex)
	testing.expect_value(t, reported_failures.count, 1)
	testing.expect_value(t, reported_failures.kinds[0], mln_style.Error_Kind.Invalid_State)
}

// The camera query and `mln_runtime.map_with_core` see the commands sent before
// them.
@(test)
actor__commands__reads_see_the_commands_sent_before_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	moved := start(
		command(&map_, mln_runtime.map_update_camera, mln_engine.Camera_Update{camera = {zoom = 6.0, bearing = 30.0}}),
	)
	expect_ok(mln_runtime.map_resize(&map_, extent(128, 64), ignored()))
	camera := wait(command(&map_, mln_runtime.map_camera))
	testing.expect_value(t, camera.camera.zoom, 6.0)
	testkit.expect_abs_diff_eq(t, camera.camera.bearing, 30.0, epsilon = 1e-9)
	moved_applied, moved_err := reply_waiter_wait(moved)
	expect_ok(moved_err)
	testing.expect(t, camera.generation >= moved_applied.generation)
	size := wait_with_core(&map_, proc(core: ^mln_engine.Map) -> mln_style.Size {
		return mln_engine.view_size(&core.transform.state.view)
	})
	testing.expect_value(t, size, mln_style.Size{128, 64})
}

// A resize sets the map's size and scale factor, and one to the extent
// that the map has renders nothing new. An invalid extent leaves the map
// and the scale factor for future targets as they were.
@(test)
actor__commands__a_resize_sets_the_extent_and_rejects_a_bad_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wanted := mln_engine.Logical_Extent {
		size         = {128, 64},
		scale_factor = 2.0,
	}
	resized := wait(command(&map_, mln_runtime.map_resize, wanted))
	again := wait(command(&map_, mln_runtime.map_resize, wanted))
	testing.expect_value(t, again.render_update_generation, resized.render_update_generation)
	testing.expect_value(t, snapshot_extent(&map_), wanted)
	testing.expect_value(t, mln_runtime.map_scale_factor(&map_), 2.0)
	for scale_factor, i in ([?]f64{0.0, -1.0, math.nan_f64(), math.INF_F64, 1e9}) {
		rejected := mln_runtime.map_resize(
			&map_,
			mln_engine.Logical_Extent{size = {128, 64}, scale_factor = scale_factor},
			ignored(),
		)
		expect_kind(t, rejected, .Invalid_Argument, fmt.tprintf("scale factor %d", i))
	}
	expect_kind(t, mln_runtime.map_resize(&map_, extent(0, 64), ignored()), .Invalid_Argument)
	testing.expect_value(t, snapshot_extent(&map_), wanted)
	testing.expect_value(t, mln_runtime.map_scale_factor(&map_), 2.0)
}

@(test)
actor__commands__only_a_continuous_map_repaints :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	still := map_options()
	still.map_.map_mode = .Static
	map_ := map_with(&runtime_, still)
	defer mln_runtime.map_destroy(&map_)
	expect_kind(t, mln_runtime.map_request_repaint(&map_, ignored()), .Invalid_State)
}

@(test)
actor__commands__a_disposed_map_lets_its_runtime_release :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	clone := mln_runtime.map_clone(&map_)
	defer mln_runtime.map_destroy(&clone)
	disposed := start(command(&map_, mln_runtime.map_dispose))
	expect_kind(t, mln_runtime.map_dispose(&clone, mln_runtime.reply_ignore(struct {})), .Invalid_State)
	_, disposed_err := reply_waiter_wait(disposed)
	expect_ok(disposed_err)
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

@(test)
actor__commands__a_panic_on_the_runtimes_thread_stops_the_runtime :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.in_child_run() {
		expect_child_panics(t, #procedure, "a bug in the library")
		return
	}
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	// The gate holds the runtime's thread until the commands after the panic
	// are sent, so they wait behind it.
	open := hold_until_open(&map_)
	defer support.sender_destroy(&open)
	panicked := start_with_core(&map_, proc(_: ^mln_engine.Map) {
		fmt.panicf("a bug in the library")
	})
	waited := start(command(&map_, mln_runtime.map_request_repaint))
	testing.expect(t, support.sender_send(open))

	_, panicked_err := reply_waiter_wait(panicked)
	expect_kind(t, panicked_err, .Failed)
	_, waited_err := reply_waiter_wait(waited)
	expect_kind(t, waited_err, .Cancelled)
	repaint_err := mln_runtime.map_request_repaint(&map_, ignored())
	expect_kind(t, repaint_err, .Failed)
	expect_message(t, repaint_err, "a bug in the library")
	clear_err := mln_runtime.runtime_clear_event_handler(&runtime_, mln_runtime.reply_ignore(struct {}))
	expect_kind(t, clear_err, .Failed)
	_, create_err := mln_runtime.runtime_create_map(&runtime_, map_options(), ignored())
	expect_kind(t, create_err, .Failed)
	scale_factor := mln_runtime.map_scale_factor(&map_)
	rejected := mln_runtime.map_resize(
		&map_,
		mln_engine.Logical_Extent{size = {128, 64}, scale_factor = scale_factor * 2.0},
		ignored(),
	)
	expect_kind(t, rejected, .Failed)
	testing.expect_value(t, mln_runtime.map_scale_factor(&map_), scale_factor)
	// The runtime and its maps release as usual.
	wait(command(&map_, mln_runtime.map_release))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

@(test)
actor__commands__a_panic_in_a_pool_task_stops_the_runtime :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.in_child_run() {
		expect_child_panics(t, #procedure, "a bug in the library")
		return
	}
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	// The runtime lets go of its event handler as it stops.
	held, stopped := support.channel_make(struct {})
	defer support.receiver_destroy(&stopped)
	handler := mln_runtime.Event_Handler(
		support.arc_closure_create(held, proc(env: rawptr, _: []mln_runtime.Runtime_Event) {}, support.sender_destroy),
	)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_event_handler, handler))
	wait_with_core(&map_, proc(core: ^mln_engine.Map) {
		task := support.job_from_proc(proc() {fmt.panicf("a bug in the library")})
		mln_engine.pool_spawn(&core.pool, task)
	})
	_, sent := support.receiver_recv(stopped)
	testing.expect(t, !sent, "the runtime stops")
	repaint_err := mln_runtime.map_request_repaint(&map_, ignored())
	expect_kind(t, repaint_err, .Failed)
	expect_message(t, repaint_err, "a bug in the library")
	wait(command(&map_, mln_runtime.map_release))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}
