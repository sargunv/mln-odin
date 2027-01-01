#+test
#+private file
package mln_engine

// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:slice"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:sync"
// feature: sqlite-cache
@(require) import "core:testing"
// feature: sqlite-cache
@(require) import "core:time"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:support/testkit"
// feature: sqlite-cache
@(require) import mln_wire "mln:wire"

// The loader over its cache database and the network: what it answers from
// the cache, when it asks the network, and in what order the requester
// hears the answers. The network is an online file source over the
// simulated network (storage_tests_network.odin), whose server answers with
// real status codes and headers, and whose clock moves only when a test moves
// it.
//
// The network runs on the test's thread, so what lives across its turns is
// from `context.allocator`, and temp memory holds only text that is copied at
// once.

when HAS_CACHE_DATABASE {
	// The URL of `path` on the simulated server. In temp memory.
	url :: proc(path: string) -> string {
		return fmt.tprintf("http://example.invalid%s", path)
	}

	// 2015-01-01 00:00:00 UTC, when `/revalidate-modified` last changed.
	JAN_1_2015 :: Timestamp(1_420_070_400)

	// 2014-12-01 00:00:00 UTC.
	DEC_1_2014 :: Timestamp(1_417_392_000)

	// How often the routes that count answered.
	Routes :: struct {
		cached:  u32, // atomic
		etagged: u32, // atomic
	}

	// The server's routes, by path:
	// - `/test`: "Hello World!", without caching headers;
	// - `/load/<n>`: "Request <n>";
	// - `/cache`: "Response <n>" for the n-th request, fresh for 30 seconds;
	// - `/revalidate-same`: "Response" with an `ETag` that must be revalidated,
	//   and a 304 to a revalidation of that `ETag`, fresh for a minute and
	//   then to be revalidated;
	// - `/revalidate-modified`: the same with `Last-Modified`;
	// - `/revalidate-etag`: "Response <n>" and a new `ETag` each time, which
	//   must be revalidated.
	//
	// The caller owns the closure.
	routes :: proc() -> support.Closure(proc(env: rawptr, resource: ^Resource) -> Network_Reply) {
		return support.closure_create(
			Routes{},
			proc(env: rawptr, resource: ^Resource) -> Network_Reply {
				SERVER :: "http://example.invalid"
				routes := (^Routes)(env)
				path := resource.url[len(SERVER):] if strings.has_prefix(resource.url, SERVER) else ""
				revalidated :: proc() -> Network_Reply {
					return network_reply_header(
						network_reply_status(304),
						"Cache-Control",
						"max-age=60, must-revalidate",
					)
				}
				prior: ^Prior
				if resource.prior != nil {
					prior = &resource.prior.?
				}
				switch path {
				case "/test":
					return network_reply_ok("Hello World!")
				case "/cache":
					n := sync.atomic_add_explicit(&routes.cached, 1, .Seq_Cst) + 1
					return network_reply_header(
						network_reply_ok(fmt.tprintf("Response %d", n)),
						"Cache-Control",
						"max-age=30",
					)
				case "/revalidate-same":
					if prior != nil && prior.etag == Maybe(string)("snowfall") {
						return revalidated()
					}
					return network_reply_header(
						network_reply_header(network_reply_ok("Response"), "ETag", "snowfall"),
						"Cache-Control",
						"must-revalidate",
					)
				case "/revalidate-modified":
					// A request sends `If-Modified-Since` only when it has no ETag.
					if prior != nil && prior.etag == nil {
						if modified, ok := prior.modified.?; ok && modified >= JAN_1_2015 {
							return revalidated()
						}
					}
					// Without `no-cache`, `Last-Modified` would give it a heuristic
					// lifetime.
					return network_reply_header(
						network_reply_header(
							network_reply_ok("Response"),
							"Last-Modified",
							rfc1123(JAN_1_2015, context.temp_allocator),
						),
						"Cache-Control",
						"no-cache",
					)
				case "/revalidate-etag":
					n := sync.atomic_add_explicit(&routes.etagged, 1, .Seq_Cst) + 1
					return network_reply_header(
						network_reply_header(
							network_reply_ok(fmt.tprintf("Response %d", n)),
							"ETag",
							fmt.tprintf("response-%d", n),
						),
						"Cache-Control",
						"must-revalidate",
					)
				}
				LOAD :: "/load/"
				if strings.has_prefix(path, LOAD) {
					return network_reply_ok(fmt.tprintf("Request %s", path[len(LOAD):]))
				}
				return network_reply_status(404)
			},
		)
	}

	// A loader over an in-memory database and a simulated network.
	Sources :: struct {
		loader:   ^Loader, // Strong.
		database: ^Database_File_Source, // Strong.
		network:  Network, // Owned.
	}

	// The flush between the loader and the database. The database's thread
	// holds the loader's own sources for a moment after it answered a request;
	// were they released there last, the database would end without a join, and
	// its thread would free the test's memory after the test.
	sources_destroy :: proc(self: ^Sources) {
		support.arc_release(self.loader)
		database_file_source_flush(self.database)
		support.arc_release(self.database)
		network_destroy(&self.network)
		self^ = {}
	}

	// Sources whose server answers by `routes`. Free them with
	// `sources_destroy`.
	sources_make :: proc() -> Sources {
		return sources_serving(network_serving(routes()))
	}

	// Takes ownership of `network`.
	sources_serving :: proc(network: Network) -> Sources {
		online := file_source_retain(&network.source.file_source)
		database := database_file_source_create(":memory:")
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		builder_ := loader_builder(&pool_)
		builder_ = loader_builder_network(builder_, online)
		builder_ = loader_builder_database(builder_, cache_retain(&database.cache))
		loader := loader_builder_build(builder_)
		return {loader, database, network}
	}

	// The first `count` answers to `resource`. Free them with
	// `answers_destroy`.
	sources_answers :: proc(self: ^Sources, resource: ^Resource, count: int) -> [dynamic]Response {
		return network_answers(&self.network, &self.loader.file_source, resource, count)
	}

	// The first answer to `resource`. The caller owns it.
	sources_answer :: proc(self: ^Sources, resource: ^Resource) -> Response {
		answers := sources_answers(self, resource, 1)
		defer answers_destroy(&answers)
		return pop_front(&answers)
	}

	// The first `count` answers to a request of `url`, with `cached` in the
	// cache. Free them with `answers_destroy`.
	sources_answers_with_cached :: proc(
		self: ^Sources,
		url: string,
		cached: ^Response,
		count: int,
	) -> [dynamic]Response {
		resource := resource_make(.Unknown, url)
		defer resource_destroy(&resource)
		// The database stores it before it reads for the request.
		cache_put(&self.database.cache, &resource, cached)
		return sources_answers(self, &resource, count)
	}

	answers_destroy :: proc(answers: ^[dynamic]Response) {
		support.destroy_all(answers[:], response_destroy)
		delete(answers^)
		answers^ = nil
	}

	// Borrowed: valid while `res` is.
	data :: proc(res: ^Response, loc := #caller_location) -> string {
		bytes_ := response_data(res)
		assert(bytes_ != nil, "data", loc)
		return string(bytes_.bytes[:])
	}

	// A strong reference.
	bytes_ :: proc(s: string) -> Data {
		return mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)s))
	}

	hours_from_now :: proc(hours: i64) -> Timestamp {
		return Timestamp(i64(now()) + hours * 3600)
	}

	// The caller owns it.
	cached_value :: proc(expires: Timestamp) -> Response {
		response := response_ok(bytes_("Cached value"))
		response.caching.expires = expires
		return response
	}

	// Whether `res` came without caching headers: stale at once.
	stale_at_once :: proc(res: ^Response) -> bool {
		expires, ok := res.caching.expires.?
		return ok && expires <= now()
	}

	// Checks that `res` is no error and that its data is `want`.
	expect_ok_data :: proc(t: ^testing.T, res: ^Response, want: string, loc := #caller_location) {
		if testing.expectf(t, response_error_ref(res) == nil, "%v", res^, loc = loc) {
			testing.expect_value(t, data(res), want, loc)
		}
	}

	// Checks and takes what the server was asked for.
	expect_requested :: proc(t: ^testing.T, self: ^Sources, want: []string, loc := #caller_location) {
		requested := server_requested(self.network.server)
		testing.expectf(t, slice.equal(requested, want), "requested %v, not %v", requested, want, loc = loc)
	}

	@(test)
	storage__tests__loader__a_cached_response_answers_a_later_request_unless_it_is_volatile :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			policy: Storage_Policy,
			cached: bool,
		}
		cases := []Case{{.Permanent, true}, {.Volatile, false}}
		for c_ in cases {
			sources := sources_make()
			defer sources_destroy(&sources)
			resource := resource_make(.Unknown, url("/cache"))
			defer resource_destroy(&resource)
			resource.storage_policy = c_.policy

			first := sources_answer(&sources, &resource)
			defer response_destroy(&first)
			expect_ok_data(t, &first, "Response 1")
			testing.expect(t, first.caching.expires != nil && !first.caching.must_revalidate)
			// The server would answer "Response 2".
			second := sources_answer(&sources, &resource)
			defer response_destroy(&second)
			testing.expectf(t, (data(&first) == data(&second)) == c_.cached, "%v", c_.policy)
			if c_.cached {
				testing.expect_value(t, second.caching, first.caching)
				testing.expect_value(t, second.modified, first.modified)
				testing.expect_value(t, second.etag, first.etag)
			}
		}
	}

	// A copy that must revalidate goes to the requester once the server
	// confirms it, and the 304 that revalidates it again when it expires comes
	// as not modified.
	@(test)
	storage__tests__loader__a_copy_that_must_revalidate_waits_for_the_server :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			path:     string,
			// The validators of the copy.
			modified: Maybe(Timestamp),
			etag:     Maybe(string),
		}
		check :: proc(t: ^testing.T, c_: Case, res: ^Response, loc := #caller_location) {
			testing.expectf(t, !response_is_error(res), "%s", c_.path, loc = loc)
			testing.expectf(t, res.caching.must_revalidate, "%s", c_.path, loc = loc)
			testing.expectf(t, res.modified == c_.modified, "%s: %v", c_.path, res.modified, loc = loc)
			testing.expectf(t, res.etag == c_.etag, "%s: %v", c_.path, res.etag, loc = loc)
		}
		cases := []Case{{"/revalidate-same", nil, "snowfall"}, {"/revalidate-modified", JAN_1_2015, nil}}
		for c_ in cases {
			sources := sources_make()
			defer sources_destroy(&sources)
			resource := resource_make(.Unknown, url(c_.path))
			defer resource_destroy(&resource)

			first := sources_answer(&sources, &resource)
			defer response_destroy(&first)
			check(t, c_, &first)
			testing.expectf(t, stale_at_once(&first) && !response_is_not_modified(&first), "%s", c_.path)
			testing.expect_value(t, data(&first), "Response")

			request, answers := network_request_from(&sources.network, &sources.loader.file_source, &resource)
			defer support.arc_release(answers)
			network_run_until(&sources.network, answers, 1)
			// The server's 304 says max-age=60.
			network_advance(&sources.network, 60 * time.Second)
			network_run_until(&sources.network, answers, 2)
			request_destroy(&request)
			sync.mutex_lock(&answers.mutex)
			defer sync.mutex_unlock(&answers.mutex)
			check(t, c_, &answers.responses[0])
			testing.expectf(
				t,
				!response_is_not_modified(&answers.responses[0]),
				"the requester's first sight of it: %s",
				c_.path,
			)
			testing.expect_value(t, data(&answers.responses[0]), "Response")
			check(t, c_, &answers.responses[1])
			testing.expectf(
				t,
				response_is_not_modified(&answers.responses[1]) && response_data(&answers.responses[1]) == nil,
				"%s",
				c_.path,
			)
			testing.expectf(t, answers.responses[1].caching.expires != nil, "%s", c_.path)
		}
	}

	@(test)
	storage__tests__loader__a_copy_whose_etag_changed_is_replaced :: proc(t: ^testing.T) {
		testkit.begin(t)
		sources := sources_make()
		defer sources_destroy(&sources)
		resource := resource_make(.Unknown, url("/revalidate-etag"))
		defer resource_destroy(&resource)
		for n in 1 ..= 2 {
			res := sources_answer(&sources, &resource)
			defer response_destroy(&res)
			testing.expect(t, !response_is_error(&res))
			testing.expect_value(t, data(&res), fmt.tprintf("Response %d", n))
			testing.expect_value(t, res.etag, Maybe(string)(fmt.tprintf("response-%d", n)))
			testing.expect(t, stale_at_once(&res) && res.caching.must_revalidate)
		}
	}

	// A request made again while the cancelled one still waits for the cache
	// is answered once.
	@(test)
	storage__tests__loader__a_request_made_again_after_a_cancel_is_answered :: proc(t: ^testing.T) {
		testkit.begin(t)
		sources := sources_make()
		defer sources_destroy(&sources)
		resource := resource_make(.Unknown, url("/test"))
		defer resource_destroy(&resource)
		cancelled, not_answered := network_request_from(&sources.network, &sources.loader.file_source, &resource)
		defer support.arc_release(not_answered)
		request_destroy(&cancelled)

		res := sources_answer(&sources, &resource)
		defer response_destroy(&res)
		expect_ok_data(t, &res, "Hello World!")
		testing.expect(t, stale_at_once(&res))
		sync.mutex_lock(&not_answered.mutex)
		defer sync.mutex_unlock(&not_answered.mutex)
		testing.expect_value(t, len(not_answered.responses), 0)
	}

	@(test)
	storage__tests__loader__a_cache_only_request_returns_the_copy_fresh_or_stale :: proc(t: ^testing.T) {
		testkit.begin(t)
		for expires in ([]Timestamp{hours_from_now(1), hours_from_now(-1)}) {
			sources := sources_make()
			defer sources_destroy(&sources)
			resource := resource_with_tile_data(.Unknown, url("/test"), nil, .Cache_Only)
			defer resource_destroy(&resource)
			cached := cached_value(expires)
			defer response_destroy(&cached)
			cache_put(&sources.database.cache, &resource, &cached)

			res := answer(&sources.loader.file_source, &resource)
			defer response_destroy(&res)
			expect_ok_data(t, &res, "Cached value")
			testing.expect_value(t, res.caching.expires, Maybe(Timestamp)(expires))
		}

		sources := sources_make()
		defer sources_destroy(&sources)
		resource := resource_with_tile_data(.Unknown, url("/test"), nil, .Cache_Only)
		defer resource_destroy(&resource)
		res := answer(&sources.loader.file_source, &resource)
		defer response_destroy(&res)
		error := response_error_ref(&res)
		if testing.expect(t, error != nil, "an error") {
			testing.expect_value(t, error.reason, Reason.Not_Found)
			testing.expect_value(t, error.message, "Not found in offline database")
		}
		testing.expect(t, response_data(&res) == nil)
	}

	// A network-only request asks the server with the validators it carries,
	// and never answers from the cache.
	@(test)
	storage__tests__loader__a_network_only_request_skips_the_cache :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			path:           string,
			prior_etag:     Maybe(string),
			prior_modified: Maybe(Timestamp),
			not_modified:   bool,
		}
		cases := []Case {
			{path = "/revalidate-same", prior_etag = "snowfall", prior_modified = nil, not_modified = true},
			{path = "/revalidate-same", prior_etag = "sunshine", prior_modified = nil, not_modified = false},
			{path = "/revalidate-same", prior_etag = nil, prior_modified = nil, not_modified = false},
			{path = "/revalidate-modified", prior_etag = nil, prior_modified = JAN_1_2015, not_modified = true},
			{path = "/revalidate-modified", prior_etag = nil, prior_modified = DEC_1_2014, not_modified = false},
		}
		for c_ in cases {
			sources := sources_make()
			defer sources_destroy(&sources)
			resource := resource_make(.Unknown, url(c_.path))
			defer resource_destroy(&resource)
			resource.loading_method = .Network_Only
			if c_.prior_etag != nil || c_.prior_modified != nil {
				prior := Prior {
					modified  = c_.prior_modified,
					caching   = {},
					withheld  = nil,
					allocator = context.allocator,
				}
				if etag, ok := c_.prior_etag.?; ok {
					prior.etag = strings.clone(etag)
				}
				resource.prior = prior
			}
			cached := cached_value(hours_from_now(1))
			defer response_destroy(&cached)
			cache_put(&sources.database.cache, &resource, &cached)
			// The 304 says max-age=60, counted from no earlier than the request.
			requested := now()

			res := sources_answer(&sources, &resource)
			defer response_destroy(&res)
			testing.expectf(t, !response_is_error(&res), "%v", c_)
			testing.expectf(t, response_is_not_modified(&res) == c_.not_modified, "%v", c_)
			testing.expectf(t, res.caching.must_revalidate, "%v", c_)
			if c_.not_modified {
				testing.expectf(t, response_data(&res) == nil, "%v", c_)
				expires, ok := res.caching.expires.?
				least := Timestamp(i64(requested) + 60)
				testing.expectf(t, ok && least <= expires, "%v", c_)
			} else {
				testing.expectf(t, data(&res) == "Response", "%v", c_)
				testing.expectf(t, stale_at_once(&res), "%v", c_)
			}
		}
	}

	@(test)
	storage__tests__loader__the_resource_transform_rewrites_urls_until_cleared :: proc(t: ^testing.T) {
		testkit.begin(t)
		sources := sources_make()
		defer sources_destroy(&sources)
		target := strings.clone(url("/test"))
		defer delete(target)
		// `target` outlives the transform, which the second call releases.
		transform := support.arc_closure_create(
			target,
			proc(env: rawptr, _: Kind, url: string, finished: Finished_Callback) {
				finished := finished
				changes: Transformed
				if url == "localhost://test" {
					changes.url = strings.clone((^string)(env)^)
					changes.allocator = context.allocator
				}
				support.task_run(&finished, Transform_Result{value = changes})
			},
		)
		online_file_source_set_resource_transform(sources.network.source, transform)
		{
			resource := resource_make(.Unknown, "localhost://test")
			defer resource_destroy(&resource)
			res := sources_answer(&sources, &resource)
			defer response_destroy(&res)
			expect_ok_data(t, &res, "Hello World!")
			expect_requested(t, &sources, {target})
		}

		online_file_source_set_resource_transform(sources.network.source, nil)
		resource := resource_make(.Unknown, target)
		defer resource_destroy(&resource)
		res := sources_answer(&sources, &resource)
		defer response_destroy(&res)
		expect_ok_data(t, &res, "Hello World!")
	}

	// A cache-only request returns a stale copy that must revalidate, which the
	// requester may not use; a network-only request that carries it
	// revalidates it, and returns the requester's own copy.
	@(test)
	storage__tests__loader__a_stale_copy_that_must_revalidate_is_revalidated_with_the_server :: proc(t: ^testing.T) {
		testkit.begin(t)
		sources := sources_make()
		defer sources_destroy(&sources)
		resource := resource_make(.Unknown, url("/revalidate-same"))
		defer resource_destroy(&resource)
		resource.loading_method = .Cache_Only
		cached := cached_value(DEC_1_2014)
		defer response_destroy(&cached)
		cached.modified = DEC_1_2014
		cached.caching.must_revalidate = true
		cached.etag = strings.clone("snowfall")
		cache_put(&sources.database.cache, &resource, &cached)

		stored := answer(&sources.loader.file_source, &resource)
		defer response_destroy(&stored)
		testing.expect(t, !response_is_error(&stored))
		testing.expect(t, !caching_is_usable(&stored.caching, now()) && !response_is_not_modified(&stored))
		testing.expect_value(t, data(&stored), "Cached value")
		testing.expect_value(t, stored.caching, cached.caching)
		testing.expect_value(t, stored.modified, cached.modified)
		testing.expect_value(t, stored.etag, cached.etag)

		resource.loading_method = .Network_Only
		prior := Prior {
			modified = stored.modified,
			caching = {expires = stored.caching.expires, must_revalidate = false},
			// Not what the cache holds: the loader doesn't read the cache again.
			withheld = bytes_("Prior value"),
			allocator = context.allocator,
		}
		if etag, ok := stored.etag.?; ok {
			prior.etag = strings.clone(etag)
		}
		resource.prior = prior
		res := sources_answer(&sources, &resource)
		defer response_destroy(&res)
		testing.expect(t, !response_is_error(&res))
		// The requester sees the data for the first time from this request.
		testing.expect(t, !response_is_not_modified(&res))
		testing.expect_value(t, data(&res), "Prior value")
		expires, ok := res.caching.expires.?
		testing.expect(t, ok && now() <= expires && res.caching.must_revalidate)
		testing.expect_value(t, res.modified, Maybe(Timestamp)(DEC_1_2014))
		testing.expect_value(t, res.etag, Maybe(string)("snowfall"))
	}

	// Requests that revalidate cached copies, which the requester gets while
	// they revalidate, wait behind requests for new resources.
	@(test)
	storage__tests__loader__revalidating_a_cached_copy_waits_behind_new_resources :: proc(t: ^testing.T) {
		testkit.begin(t)
		sources := sources_make()
		defer sources_destroy(&sources)
		// The caller owns it.
		load :: proc(n: int) -> Resource {
			return resource_with_tile_data(.Unknown, url(fmt.tprintf("/load/%d", n)), nil, .All)
		}
		for n in ([]int{3, 4}) {
			response := response_ok(bytes_(fmt.tprintf("Cached Request %d", n)))
			defer response_destroy(&response)
			response.caching.expires = hours_from_now(-1)
			resource := load(n)
			defer resource_destroy(&resource)
			cache_put(&sources.database.cache, &resource, &response)
		}
		online_file_source_set_maximum_concurrent_requests(sources.network.source, 1)

		Pending_Load :: struct {
			request: Request, // Owned.
			answers: Answers, // Strong.
		}
		order := [5]int{0, 1, 3, 4, 2}
		requests: [5]Pending_Load
		defer for &pending in requests {
			request_destroy(&pending.request)
			support.arc_release(pending.answers)
		}
		for n, i in order {
			resource := load(n)
			defer resource_destroy(&resource)
			request, answers := network_request_from(&sources.network, &sources.loader.file_source, &resource)
			requests[i] = {request, answers}
		}
		// Every request reaches the network before it runs: the loader sends a
		// request to the network once the database has answered it.
		paused := database_file_source_pause(sources.database)
		paused_destroy(&paused)
		for n, i in order {
			network_run_until(&sources.network, requests[i].answers, 2 if n == 3 || n == 4 else 1)
		}

		cached: [dynamic]string
		defer delete(cached)
		defer for text in cached {
			delete(text)
		}
		for pending in requests {
			sync.mutex_lock(&pending.answers.mutex)
			defer sync.mutex_unlock(&pending.answers.mutex)
			for &res in pending.answers.responses {
				if text := data(&res); strings.has_prefix(text, "Cached") {
					append(&cached, strings.clone(text))
				}
			}
		}
		testing.expectf(
			t,
			slice.equal(cached[:], []string{"Cached Request 3", "Cached Request 4"}),
			"cached: %v",
			cached,
		)
		expected: [5]string
		for &expected_url, n in expected {
			expected_url = url(fmt.tprintf("/load/%d", n))
		}
		expect_requested(t, &sources, expected[:])
	}

	// A cached copy goes to the requester once: the network's 304 that
	// revalidates it comes as not modified.
	@(test)
	storage__tests__loader__a_revalidated_copy_is_not_delivered_twice :: proc(t: ^testing.T) {
		testkit.begin(t)
		cached := response_ok(bytes_("data"))
		defer response_destroy(&cached)
		cached.etag = strings.clone("snowfall")
		sources := sources_make()
		defer sources_destroy(&sources)
		answers := sources_answers_with_cached(&sources, url("/revalidate-same"), &cached, 2)
		defer answers_destroy(&answers)
		if !testing.expect_value(t, len(answers), 2) {
			return
		}

		for &res in answers {
			testing.expect(t, response_error_ref(&res) == nil)
			testing.expect_value(t, res.modified, nil)
			testing.expect_value(t, res.etag, Maybe(string)("snowfall"))
		}
		testing.expect_value(t, data(&answers[0]), "data")
		testing.expect(t, !response_is_not_modified(&answers[0]))
		testing.expect(t, response_is_not_modified(&answers[1]) && response_data(&answers[1]) == nil)
	}

	@(test)
	storage__tests__loader__a_request_no_source_accepts_is_unsupported :: proc(t: ^testing.T) {
		testkit.begin(t)
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		loader := loader_builder_build(loader_builder(&pool_))
		defer support.arc_release(loader)
		resource := resource_with_tile_data(.Unknown, "http://example.com/x.json", nil, .All)
		defer resource_destroy(&resource)
		res := answer(&loader.file_source, &resource)
		defer response_destroy(&res)
		error := response_error_ref(&res)
		if testing.expect(t, error != nil) {
			testing.expect_value(t, error.message, "Unsupported resource request.")
		}
	}

	// A copy of `response`, which the caller owns, that must revalidate.
	must_revalidate :: proc(response: ^Response) -> Response {
		changed := response_clone(response)
		changed.caching.must_revalidate = true
		return changed
	}

	// A stale copy goes to the requester at once, and the network's answer
	// follows; one that must revalidate waits for the network.
	@(test)
	storage__tests__loader__a_stale_copy_shows_while_it_revalidates_unless_it_must_revalidate :: proc(t: ^testing.T) {
		testkit.begin(t)
		stale := cached_value(hours_from_now(-1))
		defer response_destroy(&stale)
		{
			sources := sources_make()
			defer sources_destroy(&sources)
			answers := sources_answers_with_cached(&sources, url("/test"), &stale, 2)
			defer answers_destroy(&answers)
			testing.expect_value(t, data(&answers[0]), "Cached value")
			testing.expect_value(t, data(&answers[1]), "Hello World!")
		}

		stale_must_revalidate := must_revalidate(&stale)
		defer response_destroy(&stale_must_revalidate)
		sources := sources_make()
		defer sources_destroy(&sources)
		answers := sources_answers_with_cached(&sources, url("/test"), &stale_must_revalidate, 1)
		defer answers_destroy(&answers)
		testing.expect_value(t, data(&answers[0]), "Hello World!")
	}

	// When the server can't be reached, the requester keeps the stale copy it
	// was shown, and hears of the failure; a copy that must revalidate isn't
	// delivered.
	@(test)
	storage__tests__loader__a_stale_copy_shows_when_the_server_cant_be_reached :: proc(t: ^testing.T) {
		testkit.begin(t)
		unreachable_sources :: proc() -> Sources {
			return sources_serving(network_serving({
					call = proc(_: rawptr, _: ^Resource) -> Network_Reply {
						return Network_Reply_Refused{}
					},
				}))
		}
		expect_connection_error :: proc(t: ^testing.T, res: ^Response, loc := #caller_location) {
			error := response_error_ref(res)
			if testing.expect(t, error != nil, "an error", loc = loc) {
				testing.expect_value(t, error.reason, Reason.Connection, loc)
			}
		}
		stale := cached_value(hours_from_now(-1))
		defer response_destroy(&stale)
		{
			sources := unreachable_sources()
			defer sources_destroy(&sources)
			answers := sources_answers_with_cached(&sources, url("/test"), &stale, 2)
			defer answers_destroy(&answers)
			testing.expect_value(t, data(&answers[0]), "Cached value")
			expect_connection_error(t, &answers[1])
		}

		stale_must_revalidate := must_revalidate(&stale)
		defer response_destroy(&stale_must_revalidate)
		sources := unreachable_sources()
		defer sources_destroy(&sources)
		answers := sources_answers_with_cached(&sources, url("/test"), &stale_must_revalidate, 1)
		defer answers_destroy(&answers)
		expect_connection_error(t, &answers[0])
	}

	// A builder that builds nothing releases what it was given, and so does a
	// loader, with its last reference.
	@(test)
	port__storage__loader__a_builder_and_a_loader_release_their_sources :: proc(t: ^testing.T) {
		testkit.begin(t)
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		network := stub_file_source_create(.Manual)
		defer support.arc_release(network)
		database := database_file_source_create(":memory:")
		defer support.arc_release(database)

		given :: proc(pool_: ^Pool, network: ^Stub_File_Source, database: ^Database_File_Source) -> Loader_Builder {
			builder_ := loader_builder(pool_)
			builder_ = loader_builder_asset_path(builder_, "assets")
			builder_ = loader_builder_network(builder_, file_source_retain(&network.file_source))
			return loader_builder_database(builder_, cache_retain(&database.cache))
		}
		builder_ := given(&pool_, network, database)
		testing.expect_value(t, support.arc_strong_count(network), 2)
		testing.expect_value(t, support.arc_strong_count(database), 2)
		loader_builder_destroy(&builder_)
		loader_builder_destroy(&builder_)
		testing.expect_value(t, support.arc_strong_count(network), 1)
		testing.expect_value(t, support.arc_strong_count(database), 1)

		loader := loader_builder_build(given(&pool_, network, database))
		support.arc_release(loader)
		testing.expect_value(t, support.arc_strong_count(network), 1)
		testing.expect_value(t, support.arc_strong_count(database), 1)
	}

	// Requests `resource` of `loader`, and keeps the answers. The caller frees
	// the request and releases the answers.
	Kept_Answers :: struct {
		using arc: support.Arc,
		responses: [dynamic]Response, // Owned.
	}

	request_kept :: proc(loader: ^Loader, resource: ^Resource) -> (request: Request, kept: ^Kept_Answers) {
		kept = support.arc_create(Kept_Answers{responses = make([dynamic]Response)}, proc(self: ^Kept_Answers) {
			answers_destroy(&self.responses)
		})
		callback := support.closure_create(support.arc_clone(kept), proc(env: rawptr, response: Response) {
			append(&(^^Kept_Answers)(env)^.responses, response)
		}, proc(env: ^^Kept_Answers) {
			support.arc_release(env^)
		})
		return file_source_ext_request(&loader.file_source, resource, callback), kept
	}

	// A loader without a cache delivers the requester's own withheld copy once,
	// on the first 304, and the request's end cancels the network's. A request
	// without such a copy goes to the network as it is.
	@(test)
	port__storage__loader__a_withheld_copy_is_delivered_once_without_a_cache :: proc(t: ^testing.T) {
		testkit.begin(t)
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		network := stub_file_source_create(.Manual)
		defer support.arc_release(network)
		loader := loader_builder_build(
			loader_builder_network(loader_builder(&pool_), file_source_retain(&network.file_source)),
		)
		defer support.arc_release(loader)
		for withheld in ([]bool{true, false}) {
			resource := resource_make(.Unknown, "http://example.com/a")
			defer resource_destroy(&resource)
			resource.prior = Prior {
				etag      = strings.clone("v1"),
				withheld  = bytes_("Prior value") if withheld else nil,
				allocator = context.allocator,
			}
			request, kept := request_kept(loader, &resource)
			defer support.arc_release(kept)
			sub, responder, ok := stub_file_source_take_newest(network)
			defer resource_destroy(&sub)
			defer responder_destroy(&responder)
			if !testing.expect(t, ok) {
				continue
			}
			testing.expect_value(t, sub.url, resource.url)
			testing.expect_value(t, sub.priority, Resource_Priority.Regular)
			for _ in 0 ..< 2 {
				responder_send(&responder, response_not_modified())
			}
			if testing.expect_value(t, len(kept.responses), 2) {
				if withheld {
					testing.expect_value(t, data(&kept.responses[0]), "Prior value")
				} else {
					testing.expect(t, response_is_not_modified(&kept.responses[0]))
				}
				testing.expect(t, response_is_not_modified(&kept.responses[1]))
				// With the validators of the copy it renews.
				expected := Maybe(string)("v1") if withheld else nil
				testing.expect_value(t, kept.responses[1].etag, expected)
			}
			testing.expect(t, !responder_is_cancelled(&responder))
			request_destroy(&request)
			testing.expect(t, responder_is_cancelled(&responder))
		}
	}

	when FEATURE_PMTILES {
		// A loader reads an archive through its own sources, though not an archive
		// inside another.
		@(test)
		port__storage__loader__an_archive_loads_through_the_loaders_sources :: proc(t: ^testing.T) {
			testkit.begin(t)
			pool_ := pool_local() // Its tasks run on this thread, when told to.
			defer pool_destroy(&pool_)
			network := stub_file_source_create(.Manual)
			defer support.arc_release(network)
			loader := loader_builder_build(
				loader_builder_network(loader_builder(&pool_), file_source_retain(&network.file_source)),
			)
			defer support.arc_release(loader)
			resource := resource_make(.Source, "pmtiles://http://example.com/a")
			defer resource_destroy(&resource)
			{
				request, kept := request_kept(loader, &resource)
				defer support.arc_release(kept)
				defer request_destroy(&request)
				pool_run_all(&pool_)
				waiting := stub_file_source_held(network)
				defer stub_file_source_resources_destroy(&waiting)
				if testing.expect_value(t, len(waiting), 1) {
					testing.expect_value(t, waiting[0].url, "http://example.com/a")
					testing.expect_value(t, waiting[0].data_range, Maybe([2]u64)([2]u64{0, 16_383}))
				}
			}
			nested := resource_make(.Source, "pmtiles://pmtiles://http://example.com/a")
			defer resource_destroy(&nested)
			request, kept := request_kept(loader, &nested)
			defer support.arc_release(kept)
			defer request_destroy(&request)
			pool_run_all(&pool_)
			waiting := stub_file_source_held(network)
			defer stub_file_source_resources_destroy(&waiting)
			// The network, which takes every URL here, is asked for it as it is.
			if testing.expect_value(t, len(waiting), 1) {
				testing.expect_value(t, waiting[0].url, "pmtiles://http://example.com/a")
			}
		}
	} else {
		// No file source of a build without `pmtiles` knows an archive's URL, so the
		// network is asked for it as it is.
		@(test)
		port__storage__loader__a_build_without_pmtiles_reads_no_archive :: proc(t: ^testing.T) {
			testkit.begin(t)
			pool_ := pool_local()
			defer pool_destroy(&pool_)
			network := stub_file_source_create(.Manual)
			defer support.arc_release(network)
			loader := loader_builder_build(
				loader_builder_network(loader_builder(&pool_), file_source_retain(&network.file_source)),
			)
			defer support.arc_release(loader)
			resource := resource_make(.Source, "pmtiles://http://example.com/a")
			defer resource_destroy(&resource)
			request, kept := request_kept(loader, &resource)
			defer support.arc_release(kept)
			defer request_destroy(&request)
			pool_run_all(&pool_)
			waiting := stub_file_source_held(network)
			defer stub_file_source_resources_destroy(&waiting)
			if testing.expect_value(t, len(waiting), 1) {
				testing.expect_value(t, waiting[0].url, "pmtiles://http://example.com/a")
				testing.expect_value(t, waiting[0].data_range, nil)
			}
		}
	}

	// A request whose loader goes while its cache still reads gets no answer,
	// and asks the network nothing.
	@(test)
	port__storage__loader__a_loader_gone_before_the_cache_answers_asks_nothing :: proc(t: ^testing.T) {
		testkit.begin(t)
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		network := stub_file_source_create(.Manual)
		defer support.arc_release(network)
		database := database_file_source_create(":memory:")
		defer support.arc_release(database)
		builder_ := loader_builder_network(loader_builder(&pool_), file_source_retain(&network.file_source))
		loader := loader_builder_build(loader_builder_database(builder_, cache_retain(&database.cache)))
		paused := database_file_source_pause(database)
		resource := resource_make(.Unknown, "http://example.com/a")
		defer resource_destroy(&resource)
		request, kept := request_kept(loader, &resource)
		defer support.arc_release(kept)
		defer request_destroy(&request)
		support.arc_release(loader)
		paused_destroy(&paused)
		database_file_source_flush(database)
		testing.expect_value(t, len(kept.responses), 0)
		waiting := stub_file_source_held(network)
		defer stub_file_source_resources_destroy(&waiting)
		testing.expect_value(t, len(waiting), 0)
	}

	// What the loader asks the network of a copy in the cache: with the copy's
	// validators, at low priority once the requester has the copy, and holding
	// the bytes back, at the request's own priority, for one that must
	// revalidate.
	@(test)
	port__storage__loader__a_revalidation_carries_the_cached_copy :: proc(t: ^testing.T) {
		testkit.begin(t)
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		network := stub_file_source_create(.Manual)
		defer support.arc_release(network)
		database := database_file_source_create(":memory:")
		defer support.arc_release(database)
		builder_ := loader_builder_network(loader_builder(&pool_), file_source_retain(&network.file_source))
		loader := loader_builder_build(loader_builder_database(builder_, cache_retain(&database.cache)))
		defer support.arc_release(loader)
		for must in ([]bool{false, true}) {
			resource := resource_make(.Unknown, fmt.tprintf("http://example.com/%v", must))
			defer resource_destroy(&resource)
			cached := cached_value(hours_from_now(-1))
			defer response_destroy(&cached)
			cached.etag = strings.clone("v1")
			cached.caching.must_revalidate = must
			cache_put(&database.cache, &resource, &cached)
			request, kept := request_kept(loader, &resource)
			defer support.arc_release(kept)
			defer request_destroy(&request)
			database_file_source_flush(database)
			testing.expect_value(t, len(kept.responses), 0 if must else 1)
			sub, responder, ok := stub_file_source_take_newest(network)
			defer resource_destroy(&sub)
			defer responder_destroy(&responder)
			if !testing.expect(t, ok) {
				continue
			}
			testing.expect_value(t, sub.priority, Resource_Priority.Regular if must else Resource_Priority.Low)
			prior, has_prior := sub.prior.?
			testing.expect(t, has_prior)
			testing.expect_value(t, prior.etag, Maybe(string)("v1"))
			testing.expect_value(t, prior.caching, cached.caching)
			testing.expect_value(t, prior.withheld != nil, must)
		}
	}

	// With a cache but no network, a loader answers with the copy it may show,
	// else as a cache miss.
	@(test)
	port__storage__loader__a_loader_without_a_network_answers_from_its_cache :: proc(t: ^testing.T) {
		testkit.begin(t)
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		database := database_file_source_create(":memory:")
		defer support.arc_release(database)
		bare := loader_builder_build(loader_builder(&pool_))
		defer support.arc_release(bare)
		testing.expect(t, !file_source_supports_cache_only(&bare.file_source))
		loader := loader_builder_build(loader_builder_database(loader_builder(&pool_), cache_retain(&database.cache)))
		defer support.arc_release(loader)
		testing.expect(t, file_source_supports_cache_only(&loader.file_source))
		for must in ([]bool{false, true}) {
			resource := resource_make(.Unknown, fmt.tprintf("http://example.com/%v", must))
			defer resource_destroy(&resource)
			cached := cached_value(hours_from_now(-1))
			defer response_destroy(&cached)
			cached.caching.must_revalidate = must
			cache_put(&database.cache, &resource, &cached)
			request, kept := request_kept(loader, &resource)
			defer support.arc_release(kept)
			defer request_destroy(&request)
			database_file_source_flush(database)
			if !testing.expect_value(t, len(kept.responses), 1) {
				continue
			}
			if must {
				error := response_error_ref(&kept.responses[0])
				testing.expect(t, error != nil && error.reason == .Not_Found)
			} else {
				testing.expect_value(t, data(&kept.responses[0]), "Cached value")
			}
		}
	}

	// A requester that has enough with the stale copy ends its request from the
	// callback, and the network is asked nothing.
	@(test)
	port__storage__loader__a_request_ended_by_its_cached_answer_asks_nothing :: proc(t: ^testing.T) {
		testkit.begin(t)
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		network := stub_file_source_create(.Manual)
		defer support.arc_release(network)
		database := database_file_source_create(":memory:")
		defer support.arc_release(database)
		builder_ := loader_builder_network(loader_builder(&pool_), file_source_retain(&network.file_source))
		loader := loader_builder_build(loader_builder_database(builder_, cache_retain(&database.cache)))
		defer support.arc_release(loader)
		resource := resource_make(.Unknown, "http://example.com/a")
		defer resource_destroy(&resource)
		cached := cached_value(hours_from_now(-1))
		defer response_destroy(&cached)
		cache_put(&database.cache, &resource, &cached)

		Own_Request :: struct {
			request: Request, // Owned.
			answers: int,
		}
		own: Own_Request
		// The request is there before the database's thread answers.
		paused := database_file_source_pause(database)
		own.request = file_source_ext_request(
			&loader.file_source,
			&resource,
			support.closure_create(&own, proc(env: rawptr, response: Response) {
					response := response
					response_destroy(&response)
					own := (^^Own_Request)(env)^
					own.answers += 1
					request_destroy(&own.request)
				}),
		)
		paused_destroy(&paused)
		database_file_source_flush(database)
		testing.expect_value(t, own.answers, 1)
		waiting := stub_file_source_held(network)
		defer stub_file_source_resources_destroy(&waiting)
		testing.expect_value(t, len(waiting), 0)
		cancelled := stub_file_source_cancelled(network)
		defer stub_file_source_resources_destroy(&cancelled)
		testing.expect_value(t, len(cancelled), 0)
	}
}
