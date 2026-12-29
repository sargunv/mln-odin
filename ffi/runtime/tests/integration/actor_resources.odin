#+test
#+private file
package mln_ffi_runtime_tests_integration

// Resource providers, the resource transform, the cache database and offline
// regions.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import httpmock "mln:third_party/httpmock"
import mln_wire "mln:wire"

style_response :: proc() -> mln_engine.Response {
	allocator := support.process_allocator()
	body := slice.clone_to_dynamic(transmute([]u8)string(EMPTY_STYLE), allocator)
	return mln_engine.response_ok(mln_wire.shared_bytes_create(body, allocator), allocator)
}

// Answers `request`, which must still wait. Takes ownership of both.
respond :: proc(request: mln_engine.Resource_Request, response: mln_engine.Response, loc := #caller_location) {
	expect_ok(mln_engine.resource_request_respond(request, response), loc)
}

// A provider that passes every request through.
passing_through :: proc() -> ^mln_engine.Resource_Provider {
	return mln_engine.resource_provider_from_closure({
		call = proc(env: rawptr, request: mln_engine.Resource_Request) {
			expect_ok(mln_engine.resource_request_pass_through(request))
		},
	})
}

// A provider that sends every request to `requests`, of which it takes
// ownership.
sending_requests :: proc(requests: support.Sender(mln_engine.Resource_Request)) -> ^mln_engine.Resource_Provider {
	Requests :: support.Sender(mln_engine.Resource_Request)
	return mln_engine.resource_provider_from_closure(
		support.closure_create(requests, proc(env: rawptr, request: mln_engine.Resource_Request) {
				fmt.assertf(support.sender_send((^Requests)(env)^, request), "unwrap: the test is gone")
			}, support.sender_destroy),
	)
}

request_channel :: proc(
) -> (
	requests: support.Sender(mln_engine.Resource_Request),
	received: support.Receiver(mln_engine.Resource_Request),
) {
	return support.channel_make(mln_engine.Resource_Request, mln_engine.resource_request_destroy)
}

set_provider :: proc(
	runtime_: ^mln_runtime.Runtime,
	provider: ^mln_engine.Resource_Provider,
	loc := #caller_location,
) {
	wait(command(runtime_, mln_runtime.runtime_set_resource_provider, provider), loc)
}

expect_empty_style :: proc(t: ^testing.T, map_: ^mln_runtime.Map, loc := #caller_location) {
	loaded := wait(command(map_, mln_runtime.map_loaded_style_json), loc)
	defer delete(loaded)
	testing.expect_value(t, loaded, EMPTY_STYLE, loc = loc)
}

// Free it with `httpmock.mock_server_destroy`.
start_server :: proc(loc := #caller_location) -> ^httpmock.Mock_Server {
	server, err := httpmock.mock_server_start(support.process_allocator())
	fmt.assertf(err == nil, "the mock server starts: %v", err, loc = loc)
	return server
}

// In temp memory.
url_of :: proc(server: ^httpmock.Mock_Server, path: string) -> string {
	return httpmock.mock_server_url(server, path, context.temp_allocator)
}

load_url :: proc(map_: ^mln_runtime.Map, url: string, loc := #caller_location) {
	wait(command(map_, mln_runtime.map_set_style_url, url), loc)
}

@(test)
actor__resources__a_provider_serves_a_scheme_the_library_cant_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	Seen :: struct {
		kind: mln_engine.Kind,
		url:  string, // Owned: freed by the test.
	}
	seen := shared_list_create(Seen)
	defer support.arc_release(seen)
	Captures :: struct {
		record: ^Shared_List(Seen), // Strong.
	}
	provider := mln_engine.resource_provider_from_closure(
		support.closure_create(
			Captures{support.arc_clone(seen)},
			proc(env: rawptr, request: mln_engine.Resource_Request) {
				request := request
				resource := &request.resource
				url := strings.clone(resource.url, support.process_allocator())
				shared_list_push((^Captures)(env).record, Seen{resource.kind, url})
				fmt.assertf(!mln_engine.resource_request_is_cancelled(&request), "the request is cancelled")
				respond(request, style_response())
			},
			proc(env: ^Captures) {support.arc_release(env.record)},
		),
	)
	set_provider(&runtime_, provider)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	load_url(&map_, "custom://styles/empty")
	requests := shared_list_items(seen)
	defer for request in requests {
		delete(request.url)
	}
	if testing.expectf(t, len(requests) == 1, "%v", requests) {
		testing.expect_value(t, requests[0].kind, mln_engine.Kind.Style)
		testing.expect_value(t, requests[0].url, "custom://styles/empty")
	}
	expect_empty_style(t, &map_)
}

@(test)
actor__resources__a_provider_answers_later_from_another_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	requests, received := request_channel()
	defer support.receiver_destroy(&received)
	set_provider(&runtime_, sending_requests(requests))
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	style := start(command(&map_, mln_runtime.map_set_style_url, "custom://late"))
	respond(receive(received), style_response())
	_, style_err := reply_waiter_wait(style)
	expect_ok(style_err)
}

// Hands each request to the test, then stays in the call until the test
// opens its gate, as a provider thread that the system preempts there
// does.
Lingering :: struct {
	resource_provider: mln_engine.Resource_Provider,
	requests:          support.Sender(mln_engine.Resource_Request), // Owned.
	gate_mutex:        sync.Mutex,
	gate:              support.Receiver(struct {}), // guarded by gate_mutex. Owned.
	dropped:           ^Shared_Atomic(bool), // Strong.
	allocator:         runtime.Allocator, // Of this box.
}

@(rodata)
lingering_vtable := mln_engine.Resource_Provider_VTable {
	request = lingering_request,
	destroy = lingering_destroy,
}

lingering_request :: proc(resource_provider: ^mln_engine.Resource_Provider, request: mln_engine.Resource_Request) {
	self := container_of(resource_provider, Lingering, "resource_provider")
	fmt.assertf(support.sender_send(self.requests, request), "unwrap: the test is gone")
	sync.guard(&self.gate_mutex)
	support.receiver_recv(self.gate)
}

lingering_destroy :: proc(resource_provider: ^mln_engine.Resource_Provider) {
	self := container_of(resource_provider, Lingering, "resource_provider")
	atomic_store(self.dropped, true)
	support.sender_destroy(&self.requests)
	support.receiver_destroy(&self.gate)
	support.arc_release(self.dropped)
	free(self, self.allocator)
}

@(test)
actor__resources__a_replacement_completes_after_the_call_to_the_provider_it_replaces :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	requests, received := request_channel()
	defer support.receiver_destroy(&received)
	open, gate := support.channel_make(struct {})
	defer support.sender_destroy(&open)
	dropped := atomic_create(false)
	defer support.arc_release(dropped)
	provider := new_clone(
		Lingering {
			requests = requests,
			gate = gate,
			dropped = support.arc_clone(dropped),
			allocator = context.allocator,
		},
	)
	provider.resource_provider.vtable = &lingering_vtable
	set_provider(&runtime_, &provider.resource_provider)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	style := start(command(&map_, mln_runtime.map_set_style_url, "custom://lingering"))
	request := receive(received)

	// A host frees a provider's state on its release, so once the provider is
	// replaced, nothing may still be calling it. The call returns once the
	// replacement is on its way.
	cleared := start(command(&runtime_.runtime, mln_runtime.runtime_clear_resource_provider))
	// While the call stays in the provider, the replacement neither drops it
	// nor completes.
	_, came, disconnected := reply_waiter_try_recv(&cleared)
	testing.expect(t, !came && !disconnected)
	testing.expect(t, !atomic_load(dropped))
	support.sender_destroy(&open)
	_, cleared_err := reply_waiter_wait(cleared)
	expect_ok(cleared_err)
	testing.expect(t, atomic_load(dropped))
	respond(request, style_response())
	_, style_err := reply_waiter_wait(style)
	expect_ok(style_err)
}

// Serves only the URLs under a prefix.
Routed :: struct {
	resource_provider: mln_engine.Resource_Provider,
	prefix:            string,
	served:            ^Shared_Atomic(int), // Strong.
	allocator:         runtime.Allocator, // Of this box.
}

@(rodata)
routed_vtable := mln_engine.Resource_Provider_VTable {
	serves  = routed_serves,
	request = routed_request,
	destroy = routed_destroy,
}

routed_serves :: proc(resource_provider: ^mln_engine.Resource_Provider, _kind: mln_engine.Kind, url: string) -> bool {
	return strings.has_prefix(url, container_of(resource_provider, Routed, "resource_provider").prefix)
}

routed_request :: proc(resource_provider: ^mln_engine.Resource_Provider, request: mln_engine.Resource_Request) {
	atomic_add(container_of(resource_provider, Routed, "resource_provider").served, 1)
	respond(request, style_response())
}

routed_destroy :: proc(resource_provider: ^mln_engine.Resource_Provider) {
	self := container_of(resource_provider, Routed, "resource_provider")
	support.arc_release(self.served)
	free(self, self.allocator)
}

@(test)
actor__resources__a_provider_passes_through_or_leaves_what_it_doesnt_serve :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server()
	defer httpmock.mock_server_destroy(server)
	style := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/style.json"},
		{status = 200, body = EMPTY_STYLE},
	)
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	served := atomic_create(0)
	defer support.arc_release(served)
	routed := new_clone(
		Routed{prefix = "custom://", served = support.arc_clone(served), allocator = context.allocator},
	)
	routed.resource_provider.vtable = &routed_vtable
	set_provider(&runtime_, &routed.resource_provider)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	load_url(&map_, url_of(server, "/style.json"))
	testing.expect_value(t, atomic_load(served), 0)
	testing.expect_value(t, httpmock.mock_calls(style), 1)

	set_provider(&runtime_, passing_through())
	clear := mln_engine.Cache_Database_Operation.Clear
	wait(command(&runtime_.runtime, mln_runtime.runtime_run_cache_database_operation, clear))
	load_url(&map_, url_of(server, "/style.json?again"))
	testing.expect_value(t, httpmock.mock_calls(style), 2)

	wait(command(&runtime_.runtime, mln_runtime.runtime_clear_resource_provider))
	unserved := wait_err(command(&map_, mln_runtime.map_set_style_url, "custom://styles/empty"))
	expect_kind(t, unserved, .Failed)
}

@(test)
actor__resources__a_request_dropped_unanswered_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	provider := mln_engine.resource_provider_from_closure({
		call = proc(env: rawptr, request: mln_engine.Resource_Request) {
			request := request
			mln_engine.resource_request_destroy(&request)
		},
	})
	set_provider(&runtime_, provider)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	err := wait_err(command(&map_, mln_runtime.map_set_style_url, "custom://dropped"))
	expect_kind(t, err, .Failed)
	expect_message(t, err, "without a response")
}

@(test)
actor__resources__a_scheme_that_nothing_loads_fails_and_says_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	unknown := "jar://user:password@archive/style.json?access_token=secret#token"
	err := wait_err(command(&map_, mln_runtime.map_set_style_url, unknown))
	expect_message(t, err, `unsupported URL scheme "jar"`)
	expect_message(t, err, `"jar://archive/style.json"`)
	expect_message(t, err, "register a resource provider")
	for secret in ([?]string{"user", "password", "access_token", "secret"}) {
		testing.expectf(t, err != nil && !strings.contains(err.message, secret), "%s", err.message)
	}

	set_provider(&runtime_, passing_through())
	declined := wait_err(command(&map_, mln_runtime.map_set_style_url, "jar:file:/packaged/style.json"))
	expect_message(t, declined, "the registered resource provider declined")
}

@(test)
actor__resources__a_not_modified_answer_delivers_the_cached_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.FEATURE_SQLITE_CACHE, "a cache database") do return
	context.allocator = support.process_allocator()
	dir := temp_dir_make()
	defer temp_dir_destroy(&dir)
	options := mln_engine.Context_Options {
		cache_path = temp_dir_path(&dir, "cache.db"),
	}
	runtime_ := runtime_make(&options)
	defer mln_runtime.runtime_destroy(&runtime_)
	revalidations := atomic_create(0)
	defer support.arc_release(revalidations)
	Captures :: struct {
		counted: ^Shared_Atomic(int), // Strong.
	}
	provider := mln_engine.resource_provider_from_closure(
		support.closure_create(
		Captures{support.arc_clone(revalidations)},
		proc(env: rawptr, request: mln_engine.Resource_Request) {
			request := request
			allocator := support.process_allocator()
			prior, has_prior := &request.resource.prior.?
			if has_prior && prior.withheld != nil {
				atomic_add((^Captures)(env).counted, 1)
				fmt.assertf(prior.etag == `"v1"`, "%v", prior.etag)
				respond(request, mln_engine.response_not_modified(allocator))
			} else {
				// A copy that the cache keeps, but must check before each use.
				response := style_response()
				response.etag = strings.clone(`"v1"`, allocator)
				response.caching = {
					expires         = mln_engine.Timestamp(1),
					must_revalidate = true,
				}
				respond(request, response)
			}
		},
		proc(env: ^Captures) {support.arc_release(env.counted)},
		),
	)
	set_provider(&runtime_, provider)
	first := map_(&runtime_)
	defer mln_runtime.map_destroy(&first)
	load_url(&first, "custom://cached")
	second := map_(&runtime_)
	defer mln_runtime.map_destroy(&second)
	load_url(&second, "custom://cached")
	expect_empty_style(t, &second)
	testing.expect_value(t, atomic_load(revalidations), 1)
}

@(test)
actor__resources__a_cancelled_request_calls_back_and_takes_no_answer :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	requests, held := request_channel()
	defer support.receiver_destroy(&held)
	set_provider(&runtime_, sending_requests(requests))
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	load := start(command(&map_, mln_runtime.map_set_style_url, "custom://never"))
	request := receive(held)
	cancelled, on_cancel := support.channel_make(struct {})
	defer support.receiver_destroy(&on_cancel)
	callback := support.job_make(cancelled, proc(cancelled: ^support.Sender(struct {})) {
		fmt.assertf(support.sender_send(cancelled^), "unwrap: the test is gone")
	}, proc(cancelled: ^support.Sender(struct {})) {support.sender_destroy(cancelled)})
	expect_ok(mln_engine.resource_request_on_cancel(&request, callback))
	nothing :: proc() -> support.Job {
		return support.job_from_proc(proc() {})
	}
	expect_kind(t, mln_engine.resource_request_on_cancel(&request, nothing()), .Invalid_State)

	// A new style load drops the first one's request.
	wait(command(&map_, mln_runtime.map_set_style_json, EMPTY_STYLE))
	_, load_err := reply_waiter_wait(load)
	expect_kind(t, load_err, .Cancelled)
	receive(on_cancel)
	testing.expect(t, mln_engine.resource_request_is_cancelled(&request))
	expect_kind(t, mln_engine.resource_request_on_cancel(&request, nothing()), .Cancelled)
	expect_kind(t, mln_engine.resource_request_respond(request, style_response()), .Invalid_State)
}

// What `mln_runtime.runtime_set_resource_transform` takes.
Transform :: support.Closure(
	proc(env: rawptr, kind: mln_engine.Kind, url: string, finished: mln_engine.Finished_Callback),
)

// The headers come from the process's allocator.
headers_of :: proc(headers: [][2]string) -> mln_engine.Http_Headers {
	allocator := support.process_allocator()
	list := make(mln_engine.Http_Headers, allocator)
	for header in headers {
		append(&list, {strings.clone(header[0], allocator), strings.clone(header[1], allocator)})
	}
	return list
}

@(test)
actor__resources__a_resource_transform_rewrites_adds_headers_or_fails_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server()
	defer httpmock.mock_server_destroy(server)
	style := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/style.json", headers = {{"x-token", "secret"}, {"user-agent", "CustomApp/1.0"}}},
		{status = 200, body = EMPTY_STYLE},
	)
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	Captures :: struct {
		base: string, // Owned.
	}
	transform := Transform(
		support.closure_create(
			Captures{httpmock.mock_server_base_url(server)},
			proc(env: rawptr, kind: mln_engine.Kind, url: string, finished: mln_engine.Finished_Callback) {
				finished := finished
				if strings.contains(url, "blocked") {
					err := mln_engine.resource_error_make(.Other, "blocked by the transform")
					support.task_run(&finished, mln_engine.Transform_Result{err = err})
					return
				}
				fmt.assertf(kind == .Style, "%v", kind)
				allocator := support.process_allocator()
				rewritten, copied := strings.replace_all(
					url,
					"http://nowhere.invalid",
					(^Captures)(env).base,
					allocator,
				)
				if !copied {
					rewritten = strings.clone(url, allocator)
				}
				transformed := mln_engine.Transformed {
					url       = rewritten,
					headers   = headers_of(
						{{"X-Token", "secret"}, {"User-Agent", "CustomApp/1.0"}, {"Range", "bytes=0-1"}},
					),
					allocator = allocator,
				}
				support.task_run(&finished, mln_engine.Transform_Result{value = transformed})
			},
			proc(env: ^Captures) {delete(env.base, support.process_allocator())},
		),
	)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_resource_transform, transform))
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	set_url := mln_runtime.map_set_style_url
	load_url(&map_, "http://nowhere.invalid/style.json")
	testing.expect_value(t, httpmock.mock_calls(style), 1)
	expect_message(
		t,
		wait_err(command(&map_, set_url, "http://nowhere.invalid/blocked.json")),
		"blocked by the transform",
	)

	wait(command(&runtime_.runtime, mln_runtime.runtime_clear_resource_transform))
	expect_kind(t, wait_err(command(&map_, set_url, "http://nowhere.invalid/style.json?2")), .Failed)
	expect_kind(t, wait_err(command(&map_, set_url, url_of(server, "/style.json?3"))), .Failed)
}

@(test)
actor__resources__runtime_user_agent_is_validated_and_sent :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	for bad in ([?]string{"", "   ", "bad\r\nagent", "café/1.0"}) {
		options := mln_engine.Context_Options {
			user_agent = bad,
		}
		_, err := mln_runtime.runtime_make(&options)
		expect_kind(t, err, .Invalid_Argument, bad)
	}

	server := start_server()
	defer httpmock.mock_server_destroy(server)
	default_req := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/default.json", headers = {{"user-agent", "io.openbeta"}}},
		{status = 200, body = EMPTY_STYLE},
	)
	override_req := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/override.json", headers = {{"user-agent", "PerHost/2.0"}}},
		{status = 200, body = EMPTY_STYLE},
	)
	options := online_options()
	defer mln_engine.context_options_destroy(&options)
	options.user_agent = strings.clone("io.openbeta")
	runtime_ := Test_Runtime{runtime_make(&options)}
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	load_url(&map_, url_of(server, "/default.json"))
	testing.expect_value(t, httpmock.mock_calls(default_req), 1)

	transform := Transform {
		call = proc(env: rawptr, _: mln_engine.Kind, _: string, finished: mln_engine.Finished_Callback) {
			finished := finished
			transformed := mln_engine.Transformed {
				headers   = headers_of({{"User-Agent", "PerHost/2.0"}}),
				allocator = support.process_allocator(),
			}
			support.task_run(&finished, mln_engine.Transform_Result{value = transformed})
		},
	}
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_resource_transform, transform))
	load_url(&map_, url_of(server, "/override.json"))
	testing.expect_value(t, httpmock.mock_calls(override_req), 1)
}

when mln_runtime.HAS_CACHE_DATABASE || mln_runtime.HAS_MEMORY_CACHE {
	// The runtime's cache operations run on the cache that its maps load
	// through, the database or, with `memory-cache` and without `sqlite-cache`,
	// the in-memory cache, and complete once they ran; what each does to the
	// cache is the cache's own contract.
	@(test)
	actor__resources__cache_operations_reach_the_cache_that_maps_load_through :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
			return
		}
		context.allocator = support.process_allocator()
		server := start_server()
		defer httpmock.mock_server_destroy(server)
		style := httpmock.mock_server_mock(
			server,
			{method = "GET", path = "/style.json"},
			{status = 200, headers = {{"Cache-Control", "max-age=3600"}}, body = EMPTY_STYLE},
		)
		dir := temp_dir_make()
		defer temp_dir_destroy(&dir)
		options := online_options()
		defer mln_engine.context_options_destroy(&options)
		when mln_runtime.HAS_CACHE_DATABASE {
			options.cache_path = temp_dir_path(&dir, "cache.db", context.allocator)
		}
		runtime_ := runtime_make(&options)
		defer mln_runtime.runtime_destroy(&runtime_)
		map_ := map_(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		url := url_of(server, "/style.json")
		operate :: proc(runtime_: ^mln_runtime.Runtime, operation: mln_engine.Cache_Database_Operation) {
			wait(command(runtime_, mln_runtime.runtime_run_cache_database_operation, operation))
		}

		load_url(&map_, url)
		load_url(&map_, url)
		testing.expect_value(t, httpmock.mock_calls(style), 1)
		operate(&runtime_, .Pack)
		load_url(&map_, url)
		testing.expect_value(t, httpmock.mock_calls(style), 1)
		operate(&runtime_, .Clear)
		load_url(&map_, url)
		testing.expect_value(t, httpmock.mock_calls(style), 2)
		operate(&runtime_, .Reset)
		load_url(&map_, url)
		testing.expect_value(t, httpmock.mock_calls(style), 3)
		operate(&runtime_, .Invalidate)

		wait(command(&map_, mln_runtime.map_release))
		wait(command(&runtime_, mln_runtime.runtime_release))
	}
}

offline_regions_destroy :: proc(regions: ^[dynamic]mln_engine.Offline_Region) {
	support.destroy_all(regions[:], mln_engine.offline_region_destroy)
	delete(regions^)
	regions^ = nil
}

region_count :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) -> int {
	offline := mln_runtime.runtime_offline(runtime_)
	regions := wait(command(&offline, mln_runtime.offline_regions), loc)
	defer offline_regions_destroy(&regions)
	return len(regions)
}

@(test)
actor__resources__cache_settings_sent_before_the_first_map_reach_its_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.FEATURE_SQLITE_CACHE, "a cache database") do return
	if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server()
	defer httpmock.mock_server_destroy(server)
	style := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/style.json"},
		{status = 200, headers = {{"Cache-Control", "max-age=3600"}}, body = EMPTY_STYLE},
	)
	dir := temp_dir_make()
	defer temp_dir_destroy(&dir)
	options := online_options()
	defer mln_engine.context_options_destroy(&options)
	options.cache_path = temp_dir_path(&dir, "cache.db", context.allocator)
	runtime_ := runtime_make(&options)
	defer mln_runtime.runtime_destroy(&runtime_)
	// A cache of no size keeps nothing while the database has no regions.
	wait(command(&runtime_, mln_runtime.runtime_set_maximum_ambient_cache_size, 0))
	testing.expect_value(t, region_count(&runtime_), 0)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	load_url(&map_, url_of(server, "/style.json"))
	load_url(&map_, url_of(server, "/style.json"))
	testing.expect_value(t, httpmock.mock_calls(style), 2)
	wait(command(&map_, mln_runtime.map_release))
	wait(command(&runtime_, mln_runtime.runtime_release))
}

@(test)
actor__resources__a_runtime_without_maps_runs_cache_and_offline_calls_and_releases :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.FEATURE_SQLITE_CACHE, "a cache database") do return
	context.allocator = support.process_allocator()
	untouched := support_runtime_()
	defer test_runtime_destroy(&untouched)
	wait(command(&untouched.runtime, mln_runtime.runtime_release))

	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	testing.expect_value(t, region_count(&runtime_), 0)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_maximum_ambient_cache_size, 1 << 20))
	clear := mln_engine.Cache_Database_Operation.Clear
	wait(command(&runtime_.runtime, mln_runtime.runtime_run_cache_database_operation, clear))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

// A provider that holds the thread that drops it, the runtime's, until its
// gate opens.
Gate :: struct {
	resource_provider: mln_engine.Resource_Provider,
	entered:           support.Sender(struct {}), // Owned.
	gate_mutex:        sync.Mutex,
	gate:              support.Receiver(struct {}), // guarded by gate_mutex. Owned.
	allocator:         runtime.Allocator, // Of this box.
}

@(rodata)
gate_vtable := mln_engine.Resource_Provider_VTable {
	request = gate_request,
	destroy = gate_destroy,
}

gate_request :: proc(_: ^mln_engine.Resource_Provider, _request: mln_engine.Resource_Request) {
	request := _request
	mln_engine.resource_request_destroy(&request)
}

gate_destroy :: proc(resource_provider: ^mln_engine.Resource_Provider) {
	self := container_of(resource_provider, Gate, "resource_provider")
	support.sender_send(self.entered)
	if sync.guard(&self.gate_mutex) {
		support.receiver_recv(self.gate)
	}
	support.sender_destroy(&self.entered)
	support.receiver_destroy(&self.gate)
	free(self, self.allocator)
}

// The offline region that the tests create: from (1, 2) to (3, 4), at zooms 0
// to 1.
region_definition :: proc(style_url: string, loc := #caller_location) -> mln_engine.Offline_Region_Definition {
	a, a_err := mln_style.lat_lng_make(1.0, 2.0)
	expect_ok(a_err, loc)
	b, b_err := mln_style.lat_lng_make(3.0, 4.0)
	expect_ok(b_err, loc)
	bounds := mln_style.lat_lng_bounds_hull(a, b)
	definition, err := mln_engine.offline_tile_pyramid_region_definition_make(style_url, bounds, 0.0, 0.0, 1.0, false)
	expect_ok(err, loc)
	return definition
}

metadata_of :: proc(text: string) -> mln_engine.Offline_Region_Metadata {
	return slice.clone_to_dynamic(transmute([]u8)text)
}

@(test)
actor__resources__an_offline_operation_sent_before_a_release_completes_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.FEATURE_SQLITE_CACHE, "a cache database") do return
	context.allocator = support.process_allocator()
	dir := temp_dir_make()
	defer temp_dir_destroy(&dir)
	options := mln_engine.Context_Options {
		cache_path = temp_dir_path(&dir, "release.db"),
	}
	runtime_ := runtime_make(&options)
	defer mln_runtime.runtime_destroy(&runtime_)
	// The gate holds the runtime's thread until the release is sent, so the
	// release reaches the thread before the database's answer: a replaced
	// provider is dropped there.
	open, gate := support.channel_make(struct {})
	defer support.sender_destroy(&open)
	entered, parked := support.channel_make(struct {})
	defer support.receiver_destroy(&parked)
	provider := new_clone(Gate{entered = entered, gate = gate, allocator = context.allocator})
	provider.resource_provider.vtable = &gate_vtable
	set_provider(&runtime_, &provider.resource_provider)
	cleared := start(command(&runtime_, mln_runtime.runtime_clear_resource_provider))
	receive(parked)
	// What completed, or the message of its error.
	Recorded :: struct {
		name:    string,
		message: Maybe(string), // Owned: freed by the test.
	}
	Captures :: struct {
		record: support.Sender(Recorded), // Owned.
		name:   string,
	}
	recording :: proc($T: typeid, captures: Captures, destroy_t: proc(value: ^T)) -> mln_runtime.Reply(T) {
		Record :: struct {
			using captures: Captures,
			destroy_t:      proc(value: ^T),
		}
		callback := support.task_make(
			Record{captures, destroy_t},
			proc(c_: ^Record, result: mln_runtime.Reply_Result(T)) {
				message: Maybe(string)
				if result.err != nil {
					message = strings.clone(result.err.message, support.process_allocator())
				}
				support.sender_send(c_.record, Recorded{c_.name, message})
				value := result.value
				if c_.destroy_t != nil {
					c_.destroy_t(&value)
				}
			},
			proc(c_: ^Record) {support.sender_destroy(&c_.record)},
		)
		return mln_runtime.reply_callback(callback)
	}
	record, order := support.channel_make(Recorded)
	defer support.receiver_destroy(&order)
	offline := mln_runtime.runtime_offline(&runtime_)
	created := recording(
		mln_engine.Offline_Region,
		Captures{support.sender_clone(record), "created"},
		mln_engine.offline_region_destroy,
	)
	definition := region_definition("custom://style.json")
	expect_ok(mln_runtime.offline_create_region(&offline, definition, metadata_of("raced"), created))
	released := recording(struct {}, Captures{record, "released"}, nil)
	expect_ok(mln_runtime.runtime_release(&runtime_, released))
	support.sender_destroy(&open)
	_, cleared_err := reply_waiter_wait(cleared)
	expect_ok(cleared_err)
	for name in ([?]string{"created", "released"}) {
		recorded := receive(order)
		testing.expect_value(t, recorded.name, name)
		testing.expect_value(t, recorded.message, nil)
		delete(recorded.message.? or_else "")
	}

	reopened := runtime_make(&options)
	defer mln_runtime.runtime_destroy(&reopened)
	testing.expect_value(t, region_count(&reopened), 1)
	wait(command(&reopened, mln_runtime.runtime_release))
}

@(test)
actor__resources__a_merge_takes_only_a_readable_database_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.FEATURE_SQLITE_CACHE, "a cache database") do return
	context.allocator = support.process_allocator()
	dir := temp_dir_make()
	defer temp_dir_destroy(&dir)
	side := temp_dir_path(&dir, "side.db")
	missing := temp_dir_path(&dir, "missing.db")
	{
		options := mln_engine.Context_Options {
			cache_path = side,
		}
		writer := runtime_make(&options)
		defer mln_runtime.runtime_destroy(&writer)
		offline := mln_runtime.runtime_offline(&writer)
		definition := region_definition("custom://style.json")
		created := wait(command(&offline, mln_runtime.offline_create_region, definition, metadata_of("side")))
		mln_engine.offline_region_destroy(&created)
		wait(command(&writer, mln_runtime.runtime_release))
	}

	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	offline := mln_runtime.runtime_offline(&runtime_)
	for path in ([?]string{missing, "", ":memory:", "file::memory:"}) {
		err := mln_runtime.offline_merge_regions(
			&offline,
			path,
			mln_runtime.reply_ignore([dynamic]mln_engine.Offline_Region),
		)
		expect_kind(t, err, .Invalid_Argument, path)
		expect_message(t, err, "readable database file")
	}
	testing.expect(t, !os.exists(missing))
	merged := wait(command(&offline, mln_runtime.offline_merge_regions, side))
	defer offline_regions_destroy(&merged)
	if testing.expectf(t, len(merged) == 1, "%v", merged) {
		testing.expect_value(t, string(merged[0].metadata[:]), "side")
	}
	regions := wait(command(&offline, mln_runtime.offline_regions))
	defer offline_regions_destroy(&regions)
	if testing.expect_value(t, len(regions), len(merged)) {
		for &region, i in regions {
			testing.expect(t, mln_engine.offline_region_equal(&merged[i], &region))
		}
	}
}

@(test)
actor__resources__an_offline_region_downloads_and_reports_its_progress :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.FEATURE_SQLITE_CACHE, "a cache database") do return
	if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server()
	defer httpmock.mock_server_destroy(server)
	httpmock.mock_server_mock(server, {method = "GET", path = "/style.json"}, {status = 200, body = EMPTY_STYLE})
	dir := temp_dir_make()
	defer temp_dir_destroy(&dir)
	options := online_options()
	defer mln_engine.context_options_destroy(&options)
	options.cache_path = temp_dir_path(&dir, "cache.db", context.allocator)
	runtime_ := runtime_make(&options)
	defer mln_runtime.runtime_destroy(&runtime_)
	log_ := event_log_install(&runtime_)
	defer event_log_destroy(&log_)
	offline := mln_runtime.runtime_offline(&runtime_)

	definition := region_definition(url_of(server, "/style.json"))
	region := wait(command(&offline, mln_runtime.offline_create_region, definition, metadata_of("one")))
	defer mln_engine.offline_region_destroy(&region)
	id := region.id
	{
		regions := wait(command(&offline, mln_runtime.offline_regions))
		defer offline_regions_destroy(&regions)
		testing.expectf(t, len(regions) == 1 && mln_engine.offline_region_equal(&regions[0], &region), "%v", regions)
		found, ok := wait(command(&offline, mln_runtime.offline_region, id)).?
		defer mln_engine.offline_region_destroy(&found)
		testing.expect(t, ok && mln_engine.offline_region_equal(&found, &region))
		_, other := wait(command(&offline, mln_runtime.offline_region, id + 1)).?
		testing.expect(t, !other)
	}
	// The metadata of the region `id` after `update`.
	updated_metadata :: proc(
		t: ^testing.T,
		offline: ^mln_runtime.Offline,
		id: i64,
		update: mln_runtime.Offline_Region_Update,
		expected: string,
		loc := #caller_location,
	) {
		updated := wait(command(offline, mln_runtime.offline_update_region, id, update), loc)
		defer mln_engine.offline_region_destroy(&updated)
		testing.expect_value(t, string(updated.metadata[:]), expected, loc = loc)
	}
	updated_metadata(t, &offline, id, {metadata = metadata_of("two")}, "two")
	updated_metadata(t, &offline, id, {}, "two")

	observe_all := mln_runtime.Offline_Region_Update {
		observed_events = mln_runtime.EVENT_MASK_ALL,
	}
	observe_err := mln_runtime.offline_update_region(
		&offline,
		id,
		observe_all,
		mln_runtime.reply_ignore(mln_engine.Offline_Region),
	)
	expect_kind(t, observe_err, .Invalid_Argument)
	started := wait(
		command(
			&offline,
			mln_runtime.offline_update_region,
			id,
			mln_runtime.Offline_Region_Update {
				observed_events = mln_runtime.EVENT_MASK_ALL_RUNTIME_EVENTS,
				download_state = .Active,
			},
		),
	)
	mln_engine.offline_region_destroy(&started)
	done := event_log_wait_for(&log_, proc(event: ^mln_runtime.Runtime_Event, env: ^i64) -> bool {
			changed, ok := &event.kind.(mln_runtime.Runtime_Event_Kind_Offline_Region_Status_Changed)
			return(
				ok &&
				changed.region_id == env^ &&
				mln_engine.offline_region_status_complete(&changed.status) &&
				changed.status.download_state == .Inactive \
			)
		}, &id)
	defer mln_runtime.runtime_event_destroy(&done, context.temp_allocator)
	testing.expect_value(t, done.source, mln_runtime.Event_Source(mln_runtime.Event_Source_Runtime{}))
	status := wait(command(&offline, mln_runtime.offline_region_status, id))
	testing.expect(t, mln_engine.offline_region_status_complete(&status))

	// The style came without caching headers, so it was stale on arrival,
	// and stays usable.
	expiry := wait(command(&offline, mln_runtime.offline_region_expiry, id))
	testing.expect(t, expiry.stale_after != nil)
	testing.expect_value(t, expiry.usable_offline_until, nil)
	testing.expect_value(t, expiry.stale_resource_count, 1)
	testing.expect_value(t, expiry.unusable_resource_count, 0)

	wait(command(&offline, mln_runtime.offline_invalidate_region, id))
	wait(command(&offline, mln_runtime.offline_delete_region, id))
	testing.expect_value(t, region_count(&runtime_), 0)
	expect_kind(t, wait_err(command(&offline, mln_runtime.offline_region_status, id)), .Not_Found)
	expect_kind(t, wait_err(command(&offline, mln_runtime.offline_region_expiry, id)), .Not_Found)
	expect_kind(t, wait_err(command(&offline, mln_runtime.offline_delete_region, id)), .Not_Found)
	updates := [?]mln_runtime.Offline_Region_Update {
		{},
		{observed_events = mln_runtime.Event_Mask{}},
		{metadata = metadata_of("")},
	}
	for update in updates {
		expect_kind(t, wait_err(command(&offline, mln_runtime.offline_update_region, id, update)), .Not_Found)
	}
	wait(command(&runtime_, mln_runtime.runtime_release))
}
