#+test
#+private file
package mln_engine

import "base:runtime"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
// feature: sqlite-cache
@(require) import "core:sys/posix"
import "core:testing"
// feature: sqlite-cache
@(require) import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
// feature: sqlite-cache
@(require) import "mln:sys/platform"
import httpmock "mln:third_party/httpmock"
import mln_wire "mln:wire"

Shared_Atomic_Bool :: struct {
	using arc:   support.Arc,
	atomic_bool: bool, // atomic
}

Shared_Atomic_Usize :: struct {
	using arc:    support.Arc,
	atomic_usize: int, // atomic
}

// A new strong reference; release it with `support.arc_release`.
registry :: proc() -> ^Registry {
	return tests_registry()
}

new_network_status :: proc() -> ^Network_Status {
	return support.arc_create(network_status_make(), network_status_destroy)
}

// Free it with `context_destroy`.
test_context :: proc(t: ^testing.T, loc := #caller_location) -> Context {
	status := new_network_status()
	defer support.arc_release(status)
	options := Context_Options {
		network_status = status,
	}
	context_, err := context_with_registry(&options, registry())
	testing.expect(t, err == nil, "create context", loc = loc)
	return context_
}

expect_kind :: proc(t: ^testing.T, err: mln_style.Error, kind: mln_style.Error_Kind, loc := #caller_location) {
	if testing.expect(t, err != nil, loc = loc) {
		testing.expect_value(t, err.kind, kind, loc)
	}
}

@(test)
context__tests__automatic_worker_limit_leaves_room_for_rendering_and_scales_with_parallelism :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, default_pool_threads(1), 1)
	testing.expect_value(t, default_pool_threads(2), 1)
	testing.expect_value(t, default_pool_threads(3), 2)
	testing.expect_value(t, default_pool_threads(4), 2)
	testing.expect_value(t, default_pool_threads(6), 4)
	testing.expect_value(t, default_pool_threads(8), 6)
	testing.expect_value(t, default_pool_threads(12), 10)
	testing.expect_value(t, default_pool_threads(32), 30)
}

@(test)
context__tests__explicit_worker_limit_replaces_the_automatic_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	for count in ([2]int{1, 12}) {
		options := Context_Options {
			worker_thread_count = count,
		}
		context_, err := context_with_registry(&options, registry())
		defer context_destroy(&context_)
		testing.expect(t, err == nil, "create context")
		testing.expect_value(t, pool_threads(context_pool(&context_)), count)
	}
}

@(test)
context__tests__context_validates_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Invalid user agent fails upfront.
	{
		status := new_network_status()
		defer support.arc_release(status)
		bad_ua := Context_Options {
			user_agent     = "bad\r\nagent",
			network_status = status,
		}
		context_, err := context_with_registry(&bad_ua, registry())
		defer context_destroy(&context_)
		expect_kind(t, err, .Invalid_Argument)
	}

	// Unwritable cache path fails upfront.
	{
		status := new_network_status()
		defer support.arc_release(status)
		bad_path := Context_Options {
			cache_path     = "/nonexistent_dir_mln_ctx_test/cache.db",
			network_status = status,
		}
		context_, err := context_with_registry(&bad_path, registry())
		defer context_destroy(&context_)
		when HAS_CACHE_DATABASE {
			expect_kind(t, err, .Invalid_Argument)
		} else {
			expect_kind(t, err, .Unsupported)
		}
	}
}

@(test)
context__tests__context_clone_shares_state_and_no_actor_thread_needed :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := test_context(t)
	defer context_destroy(&ctx)
	cloned := context_clone(&ctx)
	defer context_destroy(&cloned)
	testing.expect(t, context_registry(&ctx) == context_registry(&cloned))
	testing.expect(t, ctx.inner.glyph_cache == cloned.inner.glyph_cache)

	// Global network mode round-trip.
	prev := network_mode()
	set_network_mode(.Offline)
	testing.expect_value(t, network_mode(), Network_Mode.Offline)
	testing.expect_value(t, network_status(), Status.Offline)
	set_network_mode(prev)
}

Tracked_Provider :: struct {
	resource_provider: Resource_Provider,
	body:              string,
	dropped:           ^Shared_Atomic_Bool, // Strong.
	calls:             ^Shared_Atomic_Usize, // Strong.
	allocator:         runtime.Allocator,
}

@(rodata)
tracked_provider_vtable := Resource_Provider_VTable {
	serves  = tracked_provider_serves,
	request = tracked_provider_request,
	destroy = tracked_provider_destroy,
}

// Records that the provider goes, and frees it.
tracked_provider_destroy :: proc(provider: ^Resource_Provider) {
	self := container_of(provider, Tracked_Provider, "resource_provider")
	sync.atomic_store_explicit(&self.dropped.atomic_bool, true, .Seq_Cst)
	support.arc_release(self.dropped)
	support.arc_release(self.calls)
	free(self, self.allocator)
}

tracked_provider_serves :: proc(_: ^Resource_Provider, _: Kind, url: string) -> bool {
	return strings.has_prefix(url, "custom://")
}

tracked_provider_request :: proc(provider: ^Resource_Provider, request: Resource_Request) {
	self := container_of(provider, Tracked_Provider, "resource_provider")
	sync.atomic_add_explicit(&self.calls.atomic_usize, 1, .Seq_Cst)
	body := slice.clone_to_dynamic(transmute([]u8)self.body)
	_ = resource_request_respond(request, response_ok(mln_wire.shared_bytes_create(body)))
}

@(test)
context__tests__context_resource_provider_serves_and_drops_replaced :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := test_context(t)
	defer context_destroy(&ctx)
	dropped_first := support.arc_create(Shared_Atomic_Bool{})
	defer support.arc_release(dropped_first)
	calls_first := support.arc_create(Shared_Atomic_Usize{})
	defer support.arc_release(calls_first)
	provider := new(Tracked_Provider)
	provider^ = {
		resource_provider = {vtable = &tracked_provider_vtable},
		body = "hello-v1",
		dropped = support.arc_clone(dropped_first),
		calls = support.arc_clone(calls_first),
		allocator = context.allocator,
	}
	context_set_resource_provider(&ctx, &provider.resource_provider)

	fs := context_file_source(&ctx)
	defer file_source_release(fs)
	tx, rx := support.channel_make(Response, proc(response: ^Response) {response_destroy(response)})
	defer support.receiver_destroy(&rx)
	style := resource_style("custom://style.json")
	defer resource_destroy(&style)
	req := file_source_ext_request(fs, &style, support.closure_create(tx, proc(env: rawptr, response: Response) {
				support.sender_send((^support.Sender(Response))(env)^, response)
			}, support.sender_destroy))
	defer request_destroy(&req)
	resp, received := support.receiver_recv(rx)
	defer response_destroy(&resp)
	testing.expect(t, received, "response")
	if data := response_data(&resp); testing.expect(t, data != nil) {
		testing.expect_value(t, string(data.bytes[:]), "hello-v1")
	}
	testing.expect_value(t, sync.atomic_load_explicit(&calls_first.atomic_usize, .Seq_Cst), 1)

	// Replacing the provider drops the previous one outside any lock.
	context_clear_resource_provider(&ctx)
	testing.expect(t, sync.atomic_load_explicit(&dropped_first.atomic_bool, .Seq_Cst))
}

@(test)
context__tests__context_transforms_and_cache_operations :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := test_context(t)
	defer context_destroy(&ctx)

	context_set_resource_transform(&ctx, {
		call = proc(_: rawptr, _: Kind, _: string, finished: Finished_Callback) {
			finished := finished
			support.task_run(&finished, Transform_Result{value = Transformed{}})
		},
	})
	context_clear_resource_transform(&ctx)

	op_err := context_run_cache_database_operation(&ctx, .Clear)
	size_err := context_set_maximum_ambient_cache_size(&ctx, 1024 * 1024)

	when HAS_CACHE_DATABASE || HAS_MEMORY_CACHE {
		testing.expect(t, op_err == nil, "clear ambient cache")
		testing.expect(t, size_err == nil, "set ambient cache size")
		testing.expect(t, context_run_cache_database_operation(&ctx, .Invalidate) == nil, "invalidate")
		testing.expect(t, context_run_cache_database_operation(&ctx, .Pack) == nil, "pack")
		testing.expect(t, context_run_cache_database_operation(&ctx, .Reset) == nil, "reset")
	} else {
		expect_kind(t, op_err, .Unsupported)
		expect_kind(t, size_err, .Unsupported)
	}
}

@(test)
port__context__options_clone_shares_the_status_and_copies_the_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	status := new_network_status()
	defer support.arc_release(status)
	other_status := new_network_status()
	defer support.arc_release(other_status)
	options := Context_Options {
		asset_path     = "assets",
		cache_path     = "cache.db",
		network_status = status,
		user_agent     = "agent",
	}
	copied := context_options_clone(&options)
	testing.expect_value(t, support.arc_strong_count(status), 2)
	testing.expect(t, context_options_equal(&options, &copied))
	other := options
	other.user_agent = nil
	testing.expect(t, !context_options_equal(&options, &other))
	other = options
	other.asset_path = "other"
	testing.expect(t, !context_options_equal(&options, &other))
	other = options
	other.cache_path = nil
	testing.expect(t, !context_options_equal(&options, &other))
	other = options
	other.network_status = other_status
	testing.expect(t, !context_options_equal(&options, &other))
	context_options_destroy(&copied)
	context_options_destroy(&copied)
	testing.expect_value(t, support.arc_strong_count(status), 1)
	testing.expect(t, context_options_equal(&copied, &Context_Options{}))
}

// What `context_set_resource_transform` wraps around a host's transform.
@(test)
port__context__a_transform_answers_without_the_managed_headers :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := test_context(t)
	defer context_destroy(&ctx)
	testing.expect(t, context_resource_transform(&ctx) == nil)

	context_set_resource_transform(&ctx, {
		call = proc(_: rawptr, _: Kind, url: string, finished: Finished_Callback) {
			finished := finished
			if url == "failed" {
				support.task_run(&finished, Transform_Result{err = resource_error_make(.Other, "no")})
				return
			}
			headers := make(Http_Headers)
			for header in ([3][2]string{{"Host", "example.com"}, {"X-Name", "first"}, {"x-name", "second"}}) {
				append(
					&headers,
					Http_Headers_Header{name = strings.clone(header[0]), value = strings.clone(header[1])},
				)
			}
			transformed := Transformed {
				url       = strings.clone(url),
				headers   = headers,
				allocator = context.allocator,
			}
			support.task_run(&finished, Transform_Result{value = transformed})
		},
	})

	transform := context_resource_transform(&ctx)
	defer support.arc_release(transform)
	answer :: proc(transform: Resource_Transform, url: string) -> (result: Transform_Result) {
		finished := support.task_make(
			&result,
			proc(into: ^^Transform_Result, result: Transform_Result) {into^^ = result},
		)
		transform.closure.call(transform.closure.env, .Style, url, finished)
		return result
	}
	result := answer(transform, "https://example.com/style.json")
	defer transformed_destroy(&result.value)
	testing.expect(t, result.err == nil)
	testing.expect_value(t, result.value.url, "https://example.com/style.json")
	expected := [1]Http_Headers_Header{{"X-Name", "second"}}
	testing.expect(t, slice.equal(result.value.headers[:], expected[:]))

	failed := answer(transform, "failed")
	if testing.expect(t, failed.err != nil) {
		testing.expect_value(t, failed.err.message, "no")
	}

	context_clear_resource_transform(&ctx)
	testing.expect(t, context_resource_transform(&ctx) == nil)
}

// The text of the errors of the options, which `mln_context_create` reports.
@(test)
port__context__the_errors_of_the_options_name_the_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		options: Context_Options,
		message: string,
	}
	missing :=
		"can't open the cache database /nonexistent_dir_mln_ctx_test/cache.db: " + testkit.MISSING_DIRECTORY_TEXT
	when !HAS_CACHE_DATABASE {
		missing = "mln-rs was built without its `sqlite-cache` feature, so it has no cache database"
	}
	cases := []Case {
		{
			{asset_path = "a\xff", cache_path = "/nonexistent_dir_mln_ctx_test/cache.db"},
			"the asset path a\ufffd isn't UTF-8",
		},
		{{cache_path = "/nonexistent_dir_mln_ctx_test/cache.db"}, missing},
	}
	for c_ in cases {
		options := c_.options
		context_, err := context_with_registry(&options, registry())
		defer context_destroy(&context_)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.message, c_.message)
		}
	}
	when HAS_CACHE_DATABASE {
		context_, err := context_with_registry(&Context_Options{cache_path = "c\xff"}, registry())
		defer context_destroy(&context_)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.message, "the cache path c\ufffd isn't UTF-8")
		}
	}
}

// Loads the style at `url`, and returns the response, which the caller owns.
load_style :: proc(
	t: ^testing.T,
	fs: ^File_Source,
	url: string,
	method := Loading_Method.All,
	loc := #caller_location,
) -> Response {
	tx, rx := support.channel_make(Response, response_destroy)
	defer support.receiver_destroy(&rx)
	resource := resource_style(url)
	defer resource_destroy(&resource)
	resource.loading_method = method
	request := file_source_ext_request(
		fs,
		&resource,
		support.closure_create(tx, proc(env: rawptr, response: Response) {
				support.sender_send((^support.Sender(Response))(env)^, response)
			}, support.sender_destroy),
	)
	defer request_destroy(&request)
	response, received := support.receiver_recv(rx)
	testing.expect(t, received, "response", loc = loc)
	return response
}

// Loads the style at `url` and expects `body`.
expect_style :: proc(
	t: ^testing.T,
	fs: ^File_Source,
	url: string,
	body: string,
	method := Loading_Method.All,
	loc := #caller_location,
) {
	response := load_style(t, fs, url, method, loc)
	defer response_destroy(&response)
	if data := response_data(&response); testing.expectf(t, data != nil, "%v", response.body, loc = loc) {
		testing.expect_value(t, string(data.bytes[:]), body, loc)
	}
}

// The files, the agent, the transform and the cache that the options and the
// setters name are the ones that the context's requests use.
@(test)
port__context__requests_use_the_options_and_the_transform :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server, server_err := httpmock.mock_server_start()
	if !testing.expectf(t, server_err == nil, "the mock server: %v", server_err) {
		return
	}
	defer httpmock.mock_server_destroy(server)
	agent := []httpmock.Header{{"User-Agent", "ContextApp/1.0"}}
	fresh := []httpmock.Header{{"Cache-Control", "max-age=1000"}}
	first := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/first.json", headers = agent},
		{status = 200, headers = fresh, body = "first"},
	)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/second.json", headers = agent},
		{status = 200, headers = fresh, body = "second"},
	)
	dir := testkit.temp_dir(t)
	asset := support.path_join(dir, "asset.json", context.temp_allocator)
	testing.expect(t, os.write_entire_file(asset, "asset") == nil)

	status := new_network_status()
	defer support.arc_release(status)
	options := Context_Options {
		asset_path     = dir,
		network_status = status,
		user_agent     = "ContextApp/1.0",
	}
	ctx, err := context_with_registry(&options, registry())
	defer context_destroy(&ctx)
	testing.expect(t, err == nil, "context")
	fs := context_file_source(&ctx)
	defer file_source_release(fs)
	expect_style(t, fs, "asset://asset.json", "asset")

	url := httpmock.mock_server_url(server, "/first.json", context.temp_allocator)
	expect_style(t, fs, url, "first")
	httpmock.mock_assert_calls(t, first, 1)
	when HAS_AMBIENT_CACHE {
		expect_style(t, fs, url, "first", .Cache_Only)
		httpmock.mock_assert_calls(t, first, 1)
		testing.expect(t, context_run_cache_database_operation(&ctx, .Clear) == nil)
		cleared := load_style(t, fs, url, .Cache_Only)
		defer response_destroy(&cleared)
		testing.expect(t, response_is_error(&cleared))
	}

	context_set_resource_transform(&ctx, {
		call = proc(_: rawptr, _: Kind, url: string, finished: Finished_Callback) {
			finished := finished
			instead, _ := strings.replace(url, "third", "second", 1, context.allocator)
			support.task_run(
				&finished,
				Transform_Result{value = Transformed{url = instead, allocator = context.allocator}},
			)
		},
	})
	expect_style(t, fs, httpmock.mock_server_url(server, "/third.json", context.temp_allocator), "second")
}

// What else holds the file sources, the database and the pool finds them
// stopped.
@(test)
port__context__the_last_handle_stops_what_the_context_started :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Its own, whose references no other test counts.
	registry_ := registry_builder_build(registry_builder())
	defer support.arc_release(registry_)
	status := new_network_status()
	defer support.arc_release(status)
	options := Context_Options {
		network_status      = status,
		user_agent          = "ContextApp/1.0",
		worker_thread_count = 4,
	}
	ctx, err := context_with_registry(&options, support.arc_clone(registry_))
	testing.expect(t, err == nil, "context")
	pool := pool_clone(context_pool(&ctx))
	defer pool_destroy(&pool)
	testing.expect_value(t, pool_threads(&pool), 4)
	testing.expect(t, ctx.inner.glyph_cache != nil && ctx.inner.font_face_engine != nil)
	fs := context_file_source(&ctx)
	second := context_clone(&ctx)

	context_destroy(&ctx)
	testing.expect(t, pool_runs(&pool), "another handle keeps the pool")
	when HAS_CACHE_DATABASE {
		database := support.arc_clone(context_cache_database(&second))
	}
	context_destroy(&second)
	context_destroy(&second)
	testing.expect(t, !pool_runs(&pool), "the pool is shut down")
	when HAS_CACHE_DATABASE {
		offline := Offline {
			database = database,
		}
		regions, offline_err := offline_regions(&offline)
		regions_destroy(&regions)
		expect_kind(t, offline_err, .Cancelled)
		support.arc_release(database)
	}
	response := load_style(t, fs, "http://example.invalid/style.json", .Network_Only)
	defer response_destroy(&response)
	if error := response_error_ref(&response); testing.expect(t, error != nil) {
		testing.expect_value(t, error.message, "The online file source's thread isn't running.")
	}
	file_source_release(fs)
	testing.expect_value(t, support.arc_strong_count(registry_), 1)
}

// Whether a task spawned on `pool` runs rather than drops.
pool_runs :: proc(pool: ^Pool) -> bool {
	tx, rx := support.channel_make(struct {})
	defer support.receiver_destroy(&rx)
	pool_spawn(pool, support.job_make(tx, proc(tx: ^support.Sender(struct {})) {
			support.sender_send(tx^)
		}, proc(tx: ^support.Sender(struct {})) {
			support.sender_destroy(tx)
		}))
	_, ran := support.receiver_recv(rx)
	return ran
}

// A context on the caller's pool and file source uses them, and leaves the
// pool running.
@(test)
port__context__the_callers_pool_and_file_source_outlive_the_context :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Its own, whose references no other test counts.
	registry_ := registry_builder_build(registry_builder())
	defer support.arc_release(registry_)
	pool := pool_make(1)
	defer pool_destroy(&pool)
	stub := stub_file_source_create(.Manual)
	defer support.arc_release(stub)
	ctx := context_with_pool_and_file_source(
		support.arc_clone(registry_),
		pool_clone(&pool),
		file_source_retain(&stub.file_source),
	)
	fs := context_file_source(&ctx)
	testing.expect(t, fs == &stub.file_source)
	file_source_release(fs)
	testing.expect(t, context_registry(&ctx) == registry_)
	testing.expect(t, context_pool(&ctx).workers == pool.workers)
	testing.expect(t, ctx.inner.font_face_engine != nil)
	context_clear_resource_provider(&ctx)
	// Makes an online file source over the context's own network status.
	context_clear_resource_transform(&ctx)

	context_set_tile_worker_instances(&ctx, 3)
	factory := context_renderer_factory(&ctx, Local_Glyphs{ideographs = true})
	testing.expect(t, factory.glyph_cache == ctx.inner.glyph_cache)
	testing.expect(t, factory.font_face_engine == ctx.inner.font_face_engine)
	testing.expect(t, factory.registry == registry_)
	testing.expect(t, factory.pool.workers == pool.workers)
	testing.expect_value(t, factory.tile_worker_instances, 3)
	testing.expect(t, factory.local_glyphs.ideographs && factory.text_language == nil)
	testing.expect_value(t, support.arc_strong_count(factory.glyph_cache), 2)

	context_destroy(&ctx)
	support.arc_release(factory.glyph_cache)
	font_face_engine_release(factory.font_face_engine)
	support.arc_release(factory.registry)
	local_glyphs_destroy(&factory.local_glyphs)
	pool_destroy(&factory.pool)
	testing.expect(t, pool_runs(&pool), "the pool still runs")
	testing.expect_value(t, support.arc_strong_count(registry_), 1)
	testing.expect_value(t, support.arc_strong_count(stub), 1)
}

// Without a status of its own a context follows the process's controller, which
// it uses from its first request until it drops.
@(test)
port__context__a_context_follows_the_process_wide_network :: proc(t: ^testing.T) {
	testkit.begin(t)
	users :: proc() -> int {
		controller := network_controller_global()
		sync.mutex_guard(&controller.state_mutex)
		return controller.state.users
	}
	previous := network_mode()
	set_network_mode(.Offline)
	defer set_network_mode(previous)
	before := users()
	ctx, err := context_with_registry(&Context_Options{}, registry())
	testing.expect(t, err == nil, "context")
	testing.expect_value(t, users(), before)
	file_source_release(context_file_source(&ctx))
	testing.expect_value(t, users(), before + 1)
	context_destroy(&ctx)
	testing.expect_value(t, users(), before)

	ctx = test_context(t)
	defer context_destroy(&ctx)
	file_source_release(context_file_source(&ctx))
	testing.expect_value(t, users(), before)
}

// A provider and a transform that another replaces, or that are cleared, drop.
@(test)
port__context__replaced_hooks_drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := test_context(t)
	defer context_destroy(&ctx)
	dropped := support.arc_create(Shared_Atomic_Bool{})
	defer support.arc_release(dropped)
	calls := support.arc_create(Shared_Atomic_Usize{})
	defer support.arc_release(calls)
	provider := new(Tracked_Provider)
	provider^ = {
		resource_provider = {vtable = &tracked_provider_vtable},
		dropped = support.arc_clone(dropped),
		calls = support.arc_clone(calls),
		allocator = context.allocator,
	}
	context_set_resource_provider(&ctx, &provider.resource_provider)
	testing.expect(t, !sync.atomic_load_explicit(&dropped.atomic_bool, .Seq_Cst))
	context_set_resource_provider(&ctx, resource_provider_from_closure({
			call = proc(_: rawptr, request: Resource_Request) {
				request := request
				resource_request_destroy(&request)
			},
		}))
	testing.expect(t, sync.atomic_load_explicit(&dropped.atomic_bool, .Seq_Cst))

	tx, rx := support.channel_make(struct {})
	defer support.receiver_destroy(&rx)
	context_set_resource_transform(
		&ctx,
		support.closure_create(
			tx,
			proc(_: rawptr, _: Kind, _: string, finished: Finished_Callback) {
				// Dropped, unanswered.
				finished := finished
				support.task_discard(&finished)
			},
			support.sender_destroy,
		),
	)
	transform := context_resource_transform(&ctx)
	answer_tx, answer_rx := support.channel_make(struct {})
	defer support.receiver_destroy(&answer_rx)
	unanswered := support.task_make(answer_tx, proc(tx: ^support.Sender(struct {}), result: Transform_Result) {
		support.sender_send(tx^)
	}, proc(tx: ^support.Sender(struct {})) {
		support.sender_destroy(tx)
	})
	transform.closure.call(transform.closure.env, .Style, "https://example.com", unanswered)
	support.arc_release(transform)
	_, answered, dropped_answer := support.receiver_try_recv(answer_rx)
	testing.expect(t, !answered && dropped_answer)

	context_clear_resource_transform(&ctx)
	// The online file source lets go of it on its own thread.
	_, sent := support.receiver_recv(rx)
	testing.expect(t, !sent)
}

when HAS_CACHE_DATABASE {
	// Free it with `context_destroy`.
	make_ctx :: proc(t: ^testing.T, path: string, loc := #caller_location) -> Context {
		status := new_network_status()
		defer support.arc_release(status)
		options := Context_Options {
			cache_path     = path,
			network_status = status,
		}
		context_, err := context_with_registry(&options, registry())
		testing.expect(t, err == nil, "context", loc = loc)
		return context_
	}

	// Borrows `style_url`, and owns nothing.
	def :: proc(t: ^testing.T, style_url: string) -> Offline_Region_Definition {
		a, a_err := mln_style.lat_lng_make(0.0, 0.0)
		testing.expect(t, a_err == nil)
		b, b_err := mln_style.lat_lng_make(1.0, 1.0)
		testing.expect(t, b_err == nil)
		return Offline_Tile_Pyramid_Region_Definition {
			style_url = style_url,
			bounds = mln_style.lat_lng_bounds_hull(a, b),
			min_zoom = 0.0,
			max_zoom = 2.0,
			pixel_ratio = 1.0,
			include_ideographs = false,
		}
	}

	regions_destroy :: proc(regions: ^[dynamic]Offline_Region) {
		support.destroy_all(regions[:], offline_region_destroy)
		delete(regions^)
		regions^ = nil
	}

	expect_merge_rejects :: proc(t: ^testing.T, offline: ^Offline, path: string, loc := #caller_location) {
		regions, err := offline_merge_regions(offline, path)
		defer regions_destroy(&regions)
		expect_kind(t, err, .Invalid_Argument, loc)
	}

	// The GPU caches of a process without a home directory go beside the cache
	// database that the path leads to.
	@(test)
	port__context__the_gpu_caches_fall_back_beside_the_database :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.in_child_run() {
			run, ok := testkit.child_run(t, {#procedure}, {"HOME=none", "XDG_CACHE_HOME=none", "LOCALAPPDATA=none"})
			testing.expectf(t, ok && run.exited && run.exit_code == 0, "%s", run.output)
			return
		}
		_, has_directory := mln_gfx.directory(context.temp_allocator)
		testing.expect(t, !has_directory)
		dir := testkit.temp_dir(t)
		link_dir := support.path_join(dir, "links", context.temp_allocator)
		testing.expect(t, os.make_directory(link_dir) == nil)
		link := support.path_join(link_dir, "cache.db", context.temp_allocator)
		testing.expect(t, testkit.symlink("../cache.db", link) == nil)
		ctx := make_ctx(t, link)
		defer context_destroy(&ctx)
		resolved, unresolved := platform.path_canonical(dir, context.temp_allocator)
		testing.expect_value(t, unresolved, platform.NO_ERROR)
		expected := support.path_join(resolved, "mln-rs-gpu", context.temp_allocator)
		testing.expect_value(t, mln_gfx.directory(context.temp_allocator) or_else "", expected)
		testing.expect(t, os.exists(support.path_join(dir, "cache.db", context.temp_allocator)))
	}

	// How many of this process's descriptors are open on the file at `path`,
	// which has a unique directory, so that other tests don't count.
	when ODIN_OS == .Darwin {
		open_descriptors :: proc(path: string) -> (count: int) {
			F_GETPATH :: posix.FCNTL_Cmd(50)
			// The kernel hands out the lowest free number.
			LIMIT :: 4096
			name: [1024]u8
			for fd in 0 ..< LIMIT {
				if posix.fcntl(posix.FD(fd), F_GETPATH, &name) != -1 {
					count += int(strings.has_suffix(string(cstring(raw_data(&name))), path))
				}
			}
			return
		}

		// What only checks that a database file opens closes it again.
		@(test)
		port__context__a_checked_database_file_is_closed_again :: proc(t: ^testing.T) {
			testkit.begin(t)
			dir := testkit.temp_dir(t)
			path := support.path_join(dir, "cache.db", context.temp_allocator)
			ctx := make_ctx(t, path)
			context_destroy(&ctx)
			testing.expect_value(t, open_descriptors(path), 0)
			testing.expect(t, offline_check_side_database(path) == nil)
			testing.expect_value(t, open_descriptors(path), 0)
			file, err := os.open(path)
			testing.expect(t, err == nil)
			defer os.close(file)
			testing.expect_value(t, open_descriptors(path), 1)
		}
	}

	@(test)
	context__tests__context_offline_regions_crud_and_merge :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := testkit.temp_dir(t)
		db_path := support.path_join(dir, "main.db", context.temp_allocator)
		side_path := support.path_join(dir, "side.db", context.temp_allocator)

		// Populate side database first and drop it so SQLite flushes cleanly.
		{
			side := make_ctx(t, side_path)
			defer context_destroy(&side)
			offline, offline_err := context_offline(&side)
			testing.expect(t, offline_err == nil, "side offline")
			definition := def(t, "https://example.com/side.json")
			region, err := offline_create_region(&offline, &definition, transmute([]u8)string("side-meta"))
			defer offline_region_destroy(&region)
			testing.expect(t, err == nil, "create side")
		}

		ctx := make_ctx(t, db_path)
		defer context_destroy(&ctx)
		offline, offline_err := context_offline(&ctx)
		testing.expect(t, offline_err == nil, "main offline")

		// Empty initially.
		{
			regions, err := offline_regions(&offline)
			defer regions_destroy(&regions)
			testing.expect(t, err == nil, "regions")
			testing.expect_value(t, len(regions), 0)
		}

		// Create + read + update metadata + status + expiry + observer + download state + invalidate.
		definition := def(t, "https://example.com/main.json")
		created, created_err := offline_create_region(&offline, &definition, transmute([]u8)string("v1"))
		defer offline_region_destroy(&created)
		testing.expect(t, created_err == nil, "create")
		fetched, exists, fetched_err := offline_region(&offline, created.id)
		defer offline_region_destroy(&fetched)
		testing.expect(t, fetched_err == nil, "get")
		testing.expect(t, exists, "exists")
		testing.expect_value(t, string(fetched.metadata[:]), "v1")

		updated, updated_err := offline_update_region_metadata(&offline, created.id, transmute([]u8)string("v2"))
		defer offline_region_destroy(&updated)
		testing.expect(t, updated_err == nil, "update metadata")
		testing.expect_value(t, string(updated.metadata[:]), "v2")

		status, status_err := offline_region_status(&offline, created.id)
		testing.expect(t, status_err == nil, "status")
		testing.expect_value(t, status.download_state, Offline_Region_Download_State.Inactive)
		_, expiry_err := offline_region_expiry(&offline, created.id)
		testing.expect(t, expiry_err == nil, "expiry")

		testing.expect(t, offline_set_region_observer(&offline, created.id, nil) == nil, "set observer")
		testing.expect(
			t,
			offline_set_region_download_state(&offline, created.id, .Inactive) == nil,
			"set download state",
		)
		testing.expect(t, offline_invalidate_region(&offline, created.id) == nil, "invalidate")

		// Merge rejects bad paths.
		expect_merge_rejects(t, &offline, "")
		expect_merge_rejects(t, &offline, ":memory:")

		// Merge from valid side database.
		merged, merged_err := offline_merge_regions(&offline, side_path)
		defer regions_destroy(&merged)
		testing.expect(t, merged_err == nil, "merge")
		testing.expect_value(t, len(merged), 1)
		{
			regions, err := offline_regions(&offline)
			defer regions_destroy(&regions)
			testing.expect(t, err == nil, "regions after merge")
			testing.expect_value(t, len(regions), 2)
		}

		// Delete removes the region.
		testing.expect(t, offline_delete_region(&offline, created.id) == nil, "delete")
		deleted, deleted_exists, deleted_err := offline_region(&offline, created.id)
		defer offline_region_destroy(&deleted)
		testing.expect(t, deleted_err == nil, "get deleted")
		testing.expect(t, !deleted_exists)
	}
}

when !HAS_CACHE_DATABASE {
	@(test)
	context__tests__context_offline_is_unsupported_without_sqlite_cache :: proc(t: ^testing.T) {
		testkit.begin(t)
		ctx := test_context(t)
		defer context_destroy(&ctx)
		_, err := context_offline(&ctx)
		expect_kind(t, err, .Unsupported)
	}
}
