#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

Shared_Atomic_Bool :: struct {
	using arc:   support.Arc,
	atomic_bool: bool, // atomic
}

// Returns a strong reference.
online_source :: proc() -> ^Online_File_Source {
	return online_file_source_create(support.arc_create(network_status_make(), network_status_destroy))
}

// What the provider of
// `an_answer_inside_the_providers_call_arrives_after_the_call_returns`
// captures.
Answers_Inside :: struct {
	t:    ^testing.T,
	seen: ^Shared_Atomic_Bool, // Strong.
}

// A host that answers inside its provider's call, then records
// something, finds the record there once the requester has the answer.
@(test)
resources__tests__an_answer_inside_the_providers_call_arrives_after_the_call_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	arrived := support.arc_create(Shared_Atomic_Bool{})
	defer support.arc_release(arrived)
	hooks := support.arc_create(Resource_Hooks{}, resource_hooks_destroy)
	provider := support.closure_create(
		Answers_Inside{t, support.arc_clone(arrived)},
		proc(env: rawptr, request: Resource_Request) {
			captures := (^Answers_Inside)(env)
			testing.expect(captures.t, resource_request_respond(request, Response{}) == nil)
			testing.expect(
				captures.t,
				!sync.atomic_load_explicit(&captures.seen.atomic_bool, .Seq_Cst),
				"the answer arrived inside the call",
			)
		},
		proc(env: ^Answers_Inside) {
			support.arc_release(env.seen)
		},
	)
	resource_provider_destroy(resource_hooks_set_provider(hooks, resource_provider_from_closure(provider)))
	source := provider_file_source_create(online_source(), hooks)
	defer support.arc_release(source)
	// The responder delivers on the thread that sends the answer.
	request, responder := request_once(
		support.task_make(support.arc_clone(arrived), proc(delivered: ^^Shared_Atomic_Bool, response: Response) {
				response := response
				defer response_destroy(&response)
				sync.atomic_store_explicit(&delivered^.atomic_bool, true, .Seq_Cst)
			}, proc(delivered: ^^Shared_Atomic_Bool) {
				support.arc_release(delivered^)
			}),
	)
	defer request_destroy(&request)
	resource := resource_style("custom://inline")
	defer resource_destroy(&resource)
	file_source_load(&source.file_source, &resource, responder)
	testing.expect(t, sync.atomic_load_explicit(&arrived.atomic_bool, .Seq_Cst))
}

// Copies both strings.
owned_header :: proc(name, value: string) -> Http_Headers_Header {
	return {strings.clone(name), strings.clone(value)}
}

@(test)
resources__tests__managed_and_repeated_headers_are_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	headers := Http_Headers(
		slice.clone_to_dynamic(
			[]Http_Headers_Header {
				owned_header("X-Token", "a"),
				owned_header("Range", "bytes=0-1"),
				owned_header("x-token", "b"),
				owned_header("Host", "example.invalid"),
				owned_header("User-Agent", "MyApp/1.0"),
			},
		),
	)
	sanitized := sanitize_headers(headers)
	defer http_headers_destroy(&sanitized)
	expected := []Http_Headers_Header{{"X-Token", "b"}, {"User-Agent", "MyApp/1.0"}}
	testing.expectf(t, slice.equal(expected, sanitized[:]), "%v != %v", expected, sanitized[:])
}

// ---- What cancelling and destroying a request does.

Shared_Atomic_Usize :: struct {
	using arc:    support.Arc,
	atomic_usize: int, // atomic
}

load :: proc(count: ^Shared_Atomic_Usize) -> int {
	return sync.atomic_load_explicit(&count.atomic_usize, .Seq_Cst)
}

// A task that adds one to `count`, of which it holds a reference.
counting_task :: proc(count: ^Shared_Atomic_Usize) -> support.Job {
	return support.job_make(support.arc_clone(count), proc(count: ^^Shared_Atomic_Usize) {
		sync.atomic_add_explicit(&count^.atomic_usize, 1, .Seq_Cst)
	}, proc(count: ^^Shared_Atomic_Usize) {
		support.arc_release(count^)
	})
}

// A request that a provider holds for the test, and the responses its
// requester got. Everything runs on the test's thread.
Loading :: struct {
	source:    ^Provider_File_Source, // Strong.
	request:   Request, // Owned.
	held:      Resource_Request, // Owned.
	responses: [dynamic]Response, // Owned.
}

loading_destroy :: proc(self: ^Loading) {
	resource_request_destroy(&self.held)
	request_destroy(&self.request)
	support.arc_release(self.source)
	support.destroy_list(&self.responses, response_destroy)
	self^ = {}
}

// Loads the style at `url` through `provider`, of which it takes ownership;
// nil is no provider. `loading` must stay at its address until it is destroyed.
loading_start :: proc(loading: ^Loading, url: string, provider: ^Resource_Provider) {
	hooks := support.arc_create(Resource_Hooks{}, resource_hooks_destroy)
	resource_provider_destroy(resource_hooks_set_provider(hooks, provider))
	loading.source = provider_file_source_create(online_source(), hooks)
	loading.responses = make([dynamic]Response)
	responder: Responder
	loading.request, responder = request_once(
		support.task_make(&loading.responses, proc(responses: ^^[dynamic]Response, response: Response) {
				append(responses^, response)
			}),
	)
	resource := resource_style(url)
	defer resource_destroy(&resource)
	file_source_load(&loading.source.file_source, &resource, responder)
}

// A provider that hands each request to `loading.held`.
holding_provider :: proc(loading: ^Loading) -> ^Resource_Provider {
	return resource_provider_from_closure(
		support.closure_create(loading, proc(env: rawptr, request: Resource_Request) {
				(^^Loading)(env)^.held = request
			}),
	)
}

// The one response so far is an error of `.Other` with `message`.
expect_failed :: proc(t: ^testing.T, loading: ^Loading, message: string, loc := #caller_location) {
	if !testing.expect_value(t, len(loading.responses), 1, loc) {
		return
	}
	error := response_error_ref(&loading.responses[0])
	if testing.expect(t, error != nil, loc = loc) {
		testing.expect_value(t, error.reason, Reason.Other, loc)
		testing.expect_value(t, error.message, message, loc)
	}
}

expect_error :: proc(
	t: ^testing.T,
	err: mln_style.Error,
	kind: mln_style.Error_Kind,
	message: string,
	loc := #caller_location,
) {
	if testing.expect(t, err != nil, loc = loc) {
		testing.expect_value(t, err.kind, kind, loc)
		testing.expect_value(t, err.message, message, loc)
	}
}

RELEASED :: "resource request was released without a response"

@(test)
port__resources__a_request_released_unanswered_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	cancels := support.arc_create(Shared_Atomic_Usize{})
	defer support.arc_release(cancels)
	loading: Loading
	defer loading_destroy(&loading)
	loading_start(&loading, "custom://released", holding_provider(&loading))
	testing.expect_value(t, len(loading.responses), 0)
	testing.expect_value(t, loading.held.resource.url, "custom://released")
	testing.expect(t, !resource_request_is_cancelled(&loading.held))
	testing.expect(t, resource_request_on_cancel(&loading.held, counting_task(cancels)) == nil)
	testing.expect_value(t, support.arc_strong_count(cancels), 2)
	resource_request_destroy(&loading.held)
	resource_request_destroy(&loading.held)
	expect_failed(t, &loading, RELEASED)
	// The answer discards the cancel callback, which a later cancellation
	// doesn't find.
	testing.expect_value(t, support.arc_strong_count(cancels), 1)
	request_destroy(&loading.request)
	testing.expect_value(t, load(cancels), 0)
}

@(test)
port__resources__a_request_released_inside_the_providers_call_fails_after_it_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captures :: struct {
		t:       ^testing.T,
		loading: ^Loading, // Borrowed: valid until the test returns.
	}
	loading: Loading
	defer loading_destroy(&loading)
	provider := support.closure_create(Captures{t, &loading}, proc(env: rawptr, request: Resource_Request) {
		captures := (^Captures)(env)
		request := request
		resource_request_destroy(&request)
		testing.expectf(captures.t, len(captures.loading.responses) == 0, "the answer arrived inside the call")
	})
	loading_start(&loading, "custom://released", resource_provider_from_closure(provider))
	expect_failed(t, &loading, RELEASED)
}

@(test)
port__resources__a_cancelled_request_runs_its_callback_and_answers_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	cancels := support.arc_create(Shared_Atomic_Usize{})
	defer support.arc_release(cancels)
	loading: Loading
	defer loading_destroy(&loading)
	loading_start(&loading, "custom://cancelled", holding_provider(&loading))
	testing.expect(t, resource_request_on_cancel(&loading.held, counting_task(cancels)) == nil)
	expect_error(
		t,
		resource_request_on_cancel(&loading.held, counting_task(cancels)),
		.Invalid_State,
		"the request has a cancel callback already",
	)
	testing.expect_value(t, support.arc_strong_count(cancels), 2)

	request_destroy(&loading.request)
	testing.expect_value(t, load(cancels), 1)
	testing.expect_value(t, support.arc_strong_count(cancels), 1)
	testing.expect(t, resource_request_is_cancelled(&loading.held))
	expect_error(
		t,
		resource_request_on_cancel(&loading.held, counting_task(cancels)),
		.Cancelled,
		"the library cancelled the request",
	)
	testing.expect_value(t, load(cancels), 1)
	testing.expect_value(t, support.arc_strong_count(cancels), 1)

	// Releasing it answers nobody.
	resource_request_destroy(&loading.held)
	testing.expect_value(t, len(loading.responses), 0)
}

@(test)
port__resources__a_cancelled_request_refuses_its_answer :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		loading: Loading
		defer loading_destroy(&loading)
		loading_start(&loading, "custom://cancelled", holding_provider(&loading))
		request_destroy(&loading.request)
		held := loading.held
		loading.held = {}
		// The refused response is freed with the request.
		response := response_error(resource_error_make(.Other, "too late"))
		err := resource_request_respond(held, response)
		expect_error(t, err, .Invalid_State, "the library cancelled the request")
		testing.expect_value(t, len(loading.responses), 0)
	}
	{
		loading: Loading
		defer loading_destroy(&loading)
		loading_start(&loading, "custom://cancelled", holding_provider(&loading))
		request_destroy(&loading.request)
		held := loading.held
		loading.held = {}
		err := resource_request_pass_through(held)
		expect_error(t, err, .Invalid_State, "the library cancelled the request")
		testing.expect_value(t, len(loading.responses), 0)
	}
}

// Without a transform, a URL of another scheme fails at once, whether no
// provider is set or the provider hands it back, with a message that names it
// without credentials.
@(test)
port__resources__an_unsupported_scheme_fails_without_showing_credentials :: proc(t: ^testing.T) {
	testkit.begin(t)
	URL :: "custom://user:secret@host/style.json?key=1#top"
	{
		loading: Loading
		defer loading_destroy(&loading)
		loading_start(&loading, URL, nil)
		expect_failed(
			t,
			&loading,
			`unsupported URL scheme "custom" for network request "custom://host/style.json"; register a resource ` +
			`provider with mln_runtime_set_resource_provider() or Runtime::set_resource_provider to serve this scheme`,
		)
	}
	{
		loading: Loading
		defer loading_destroy(&loading)
		loading_start(&loading, URL, holding_provider(&loading))
		held := loading.held
		loading.held = {}
		testing.expect(t, resource_request_pass_through(held) == nil)
		expect_failed(
			t,
			&loading,
			`unsupported URL scheme "custom" for network request "custom://host/style.json"; the registered ` +
			`resource provider declined this request; update it to serve this scheme`,
		)
	}
}

// A replaced provider goes back to the caller, and the hooks free the one they
// still have, each once.
@(test)
port__resources__a_replaced_provider_is_the_callers_to_drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	counting_provider :: proc(drops: ^Shared_Atomic_Usize) -> ^Resource_Provider {
		return resource_provider_from_closure(
			support.closure_create(support.arc_clone(drops), proc(env: rawptr, request: Resource_Request) {
					request := request
					resource_request_destroy(&request)
				}, proc(env: ^^Shared_Atomic_Usize) {
					drops := env^
					sync.atomic_add_explicit(&drops.atomic_usize, 1, .Seq_Cst)
					support.arc_release(drops)
				}),
		)
	}
	drops := support.arc_create(Shared_Atomic_Usize{})
	defer support.arc_release(drops)
	hooks := support.arc_create(Resource_Hooks{}, resource_hooks_destroy)
	first := counting_provider(drops)
	testing.expect(t, resource_hooks_set_provider(hooks, first) == nil)
	testing.expect(t, resource_hooks_set_provider(hooks, counting_provider(drops)) == first)
	testing.expect_value(t, load(drops), 0)
	resource_provider_destroy(first)
	testing.expect_value(t, load(drops), 1)
	support.arc_release(hooks)
	testing.expect_value(t, load(drops), 2)
}

// Header names compare without the case of ASCII letters: a letter that only
// Unicode folds to an ASCII one is another name.
@(test)
port__resources__a_managed_header_matches_in_any_ascii_letter_case :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, is_managed_http_header("te"))
	testing.expect(t, is_managed_http_header("Keep-Alive"))
	testing.expect(t, is_managed_http_header("UPGRADE"))
	testing.expect(t, !is_managed_http_header("User-Agent"))
	testing.expect(t, !is_managed_http_header(""))
	testing.expect(t, !is_managed_http_header("\u212Aeep-alive"))
}

// What the library's own loading was asked for by `Watched`'s source.
Watched_Online :: struct {
	using online: Online_File_Source,
	// The urls it was asked to load, in order. Owned.
	loaded:       [dynamic]string,
	// What it says of itself.
	answers:      bool,
}

@(rodata)
watched_online_vtable := File_Source_VTable {
	load = proc(self: ^File_Source, resource: ^Resource, responder: Responder) {
		online := container_of(self, Online_File_Source, "file_source")
		append(&(^Watched_Online)(online).loaded, strings.clone(resource.url))
		responder := responder
		response := response_not_modified()
		responder_send(&responder, response)
		responder_destroy(&responder)
	},
	can_request = proc(self: ^File_Source, resource: ^Resource) -> bool {
		online := container_of(self, Online_File_Source, "file_source")
		return (^Watched_Online)(online).answers
	},
	supports_cache_only = proc(self: ^File_Source) -> bool {
		online := container_of(self, Online_File_Source, "file_source")
		return (^Watched_Online)(online).answers
	},
}

// A provider that serves the styles, and passes a request through.
Styles_Only :: struct {
	resource_provider: Resource_Provider,
	served:            int,
}

@(rodata)
styles_only_vtable := Resource_Provider_VTable {
	serves = proc(self: ^Resource_Provider, kind: Kind, url: string) -> bool {
		return kind == .Style
	},
	request = proc(self: ^Resource_Provider, request: Resource_Request) {
		container_of(self, Styles_Only, "resource_provider").served += 1
		_ = resource_request_pass_through(request)
	},
}

// A provider's source over an online file source that only takes note of what it
// is asked. It must stay at its address, and isn't freed by its counts.
Watched :: struct {
	online:   Watched_Online,
	provider: Styles_Only,
	hooks:    ^Resource_Hooks, // Strong.
	source:   ^Provider_File_Source, // Strong.
}

watched_start :: proc(self: ^Watched) {
	self.online.loaded = make([dynamic]string)
	self.online.arc = support.Arc {
		strong = 2,
		weak   = 1,
	}
	self.online.file_source = {
		owner  = &self.online.arc,
		vtable = &watched_online_vtable,
	}
	self.provider.resource_provider.vtable = &styles_only_vtable
	self.hooks = support.arc_create(Resource_Hooks{}, resource_hooks_destroy)
	self.source = provider_file_source_create(&self.online, support.arc_clone(self.hooks))
}

watched_destroy :: proc(self: ^Watched) {
	support.arc_release(self.source)
	support.arc_release(self.hooks)
	for url in self.online.loaded {
		delete(url)
	}
	delete(self.online.loaded)
}

// Loads `resource`, which it takes ownership of, and returns its responses,
// which the caller frees.
watched_load :: proc(self: ^Watched, resource: Resource) -> (response: Response) {
	resource := resource
	defer resource_destroy(&resource)
	request, responder := request_once(support.task_make(&response, proc(answer: ^^Response, response: Response) {
			answer^^ = response
		}))
	defer request_destroy(&request)
	file_source_load(&self.source.file_source, &resource, responder)
	return response
}

// The provider gets the requests that it serves and that may go to the network;
// the library loads the others, and those handed back to it.
@(test)
port__resources__the_library_loads_what_the_provider_doesnt_serve :: proc(t: ^testing.T) {
	testkit.begin(t)
	watched: Watched
	watched_start(&watched)
	defer watched_destroy(&watched)
	load :: proc(t: ^testing.T, watched: ^Watched, resource: Resource, served: int, loc := #caller_location) {
		loaded := len(watched.online.loaded)
		response := watched_load(watched, resource)
		defer response_destroy(&response)
		testing.expect(t, response_is_not_modified(&response), loc = loc)
		testing.expect_value(t, watched.provider.served, served, loc)
		testing.expect_value(t, len(watched.online.loaded), loaded + 1, loc)
	}
	load(t, &watched, resource_style("https://example.com/none"), 0)
	testing.expect(t, resource_hooks_set_provider(watched.hooks, &watched.provider.resource_provider) == nil)
	load(t, &watched, resource_style("https://example.com/style"), 1)
	load(t, &watched, resource_source("https://example.com/source"), 1)
	cached := resource_style("https://example.com/cached")
	cached.loading_method = .Cache_Only
	load(t, &watched, cached, 1)
	testing.expect(
		t,
		slice.equal(
			watched.online.loaded[:],
			[]string {
				"https://example.com/none",
				"https://example.com/style",
				"https://example.com/source",
				"https://example.com/cached",
			},
		),
	)

	// The source can request what its provider serves, or else what the
	// library can.
	style := resource_style("https://example.com/style")
	defer resource_destroy(&style)
	other := resource_source("https://example.com/source")
	defer resource_destroy(&other)
	source := &watched.source.file_source
	testing.expect(t, file_source_can_request(source, &style))
	testing.expect(t, !file_source_can_request(source, &other))
	style.loading_method = .Cache_Only
	testing.expect(t, !file_source_can_request(source, &style))
	testing.expect(t, !file_source_supports_cache_only(source))
	watched.online.answers = true
	testing.expect(t, file_source_can_request(source, &other))
	testing.expect(t, file_source_supports_cache_only(source))
	testing.expect(t, resource_hooks_set_provider(watched.hooks, nil) == &watched.provider.resource_provider)
}

// A URL whose scheme the library can't load fails at once, but goes to the
// online file source once a transform could rewrite it, as one that has no
// scheme does.
@(test)
port__resources__a_url_of_another_scheme_waits_for_a_transform :: proc(t: ^testing.T) {
	testkit.begin(t)
	watched: Watched
	watched_start(&watched)
	defer watched_destroy(&watched)
	message :: proc(watched: ^Watched, url: string) -> string {
		response := watched_load(watched, resource_source(url))
		defer response_destroy(&response)
		error := response_error_ref(&response)
		return "" if error == nil else strings.clone(error.message, context.temp_allocator)
	}
	for url in ([]string{"HTTP://example.com/a", "httpS://example.com/a", "no-scheme/a", "1ftp://example.com/a", "a_b://example.com/a", "://example.com/a", ""}) {
		testing.expect_value(t, message(&watched, url), "")
	}
	testing.expect_value(t, len(watched.online.loaded), 7)

	ADVICE ::
		"register a resource provider with mln_runtime_set_resource_provider() or " +
		"Runtime::set_resource_provider to serve this scheme"
	DECLINED :: "the registered resource provider declined this request; update it to serve this scheme"
	redacted :: proc(t: ^testing.T, watched: ^Watched, url, scheme, shown, advice: string, loc := #caller_location) {
		want := strings.concatenate(
			{`unsupported URL scheme "`, scheme, `" for network request "`, shown, `"; `, advice},
			context.temp_allocator,
		)
		testing.expect_value(t, message(watched, url), want, loc)
	}
	redacted(t, &watched, "a+b-c.9://h/p", "a+b-c.9", "a+b-c.9://h/p", ADVICE)
	redacted(t, &watched, "s3:key@v?x", "s3", "s3:key@v", ADVICE)
	redacted(t, &watched, "s3://u:p@h@bucket#u@v", "s3", "s3://bucket", ADVICE)
	redacted(t, &watched, "s3://bucket/a@b", "s3", "s3://bucket/a@b", ADVICE)
	testing.expect_value(t, len(watched.online.loaded), 7)
	resource_hooks_set_provider(watched.hooks, &watched.provider.resource_provider)
	redacted(t, &watched, "s3://bucket/a", "s3", "s3://bucket/a", DECLINED)
	// The provider isn't asked for what must come from the cache.
	cached := resource_source("s3://bucket/a")
	cached.loading_method = .Cache_Only
	response := watched_load(&watched, cached)
	defer response_destroy(&response)
	error := response_error_ref(&response)
	testing.expect(t, error != nil && strings.has_suffix(error.message, ADVICE))
	resource_hooks_set_provider(watched.hooks, nil)

	watched.hooks.transform = support.arc_closure_from_proc(
		proc(env: rawptr, kind: Kind, url: string, finished: Finished_Callback) {
			finished := finished
			support.task_discard(&finished)
		},
	)
	testing.expect_value(t, message(&watched, "s3://bucket/a"), "")
	testing.expect_value(t, len(watched.online.loaded), 8)
}

// A provider that confirms the cache's copy needn't repeat its validators: the
// 304 gets them from the request's `prior`.
@(test)
port__resources__a_confirmed_copy_keeps_its_validators :: proc(t: ^testing.T) {
	testkit.begin(t)
	watched: Watched
	watched_start(&watched)
	defer watched_destroy(&watched)
	provider := resource_provider_from_closure({
		call = proc(env: rawptr, request: Resource_Request) {
			_ = resource_request_respond(request, response_not_modified())
		},
	})
	testing.expect(t, resource_hooks_set_provider(watched.hooks, provider) == nil)
	resource := resource_style("custom://confirmed")
	resource.prior = Prior {
		etag      = strings.clone(`"v1"`),
		modified  = Timestamp(1_420_070_400),
		allocator = context.allocator,
	}
	response := watched_load(&watched, resource)
	defer response_destroy(&response)
	testing.expect(t, response_is_not_modified(&response))
	testing.expect_value(t, response.etag, `"v1"`)
	testing.expect_value(t, response.modified, Timestamp(1_420_070_400))
	testing.expect_value(t, len(watched.online.loaded), 0)
}

@(test)
port__resources__a_request_prints_its_kind_and_url :: proc(t: ^testing.T) {
	testkit.begin(t)
	loading: Loading
	defer loading_destroy(&loading)
	loading_start(&loading, `custom://a"b`, holding_provider(&loading))
	b := strings.builder_make(context.temp_allocator)
	resource_request_debug_format(&b, &loading.held)
	testing.expect_value(t, strings.to_string(b), `ResourceRequest { kind: Style, url: "custom://a\"b", .. }`)
}

// A removed header is logged by its name, never its value, and the headers that
// stay keep their order and the latest of their values.
@(test)
port__resources__a_dropped_header_is_logged_by_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	headers := make(Http_Headers)
	append(&headers, owned_header("B", "1"), owned_header("Upgrade", "secret"), owned_header("A", "2"))
	append(&headers, owned_header("b", "3"), owned_header("a", "4"), owned_header("c", ""))
	sanitized := sanitize_headers(headers)
	defer http_headers_destroy(&sanitized)
	testing.expectf(t, slice.equal(sanitized[:], {{"B", "3"}, {"A", "4"}, {"c", ""}}), "%v", sanitized[:])
	warning := "A resource transform can't set a managed header name=Upgrade"
	testing.expect_value(t, log_capture_count(&log, .Warn, LOG_TARGET_HTTP_REQUEST, warning), 1)
	testing.expect_value(t, log_capture_unchecked_count(&log), 0)
}
