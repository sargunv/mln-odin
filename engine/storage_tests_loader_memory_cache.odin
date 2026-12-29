#+test
#+private file
package mln_engine

// feature: memory-cache
@(require) import "core:testing"
// feature: memory-cache
@(require) import "mln:support"
// feature: memory-cache
@(require) import "mln:support/testkit"

// The loader over a `Memory_Cache` and a simulated network.
//
// The network runs on the test's thread, so what lives across its turns is
// from `context.allocator`.

when FEATURE_MEMORY_CACHE {
	STYLE_URL :: "http://example.invalid/style.json"

	// The route of a server whose every answer is fresh for a minute.
	fresh_for_a_minute :: proc(_: rawptr, _: ^Resource) -> Network_Reply {
		return network_reply_header(network_reply_ok("v1"), "Cache-Control", "max-age=60")
	}

	// Free it with `cache_end`, after the loader over it.
	new_cache :: proc() -> ^Memory_Cache {
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		return memory_cache_create(&pool_)
	}

	// Waits for the cache's lookups, then releases the test's reference to it,
	// the last. A lookup holds the loader's sources for a moment after it
	// answered; were they released there last, the pool would end without a
	// join, and its thread would free the test's memory after the test.
	cache_end :: proc(cache: ^Memory_Cache) {
		task_group_wait(&cache.answers)
		support.arc_release(cache)
	}

	// A loader over the source of `network` and over `cache`. Shares `cache`;
	// the caller releases the loader.
	loader_over :: proc(network: ^Network, cache: ^Memory_Cache) -> ^Loader {
		online := file_source_retain(&network.source.file_source)
		pool_ := storage_tests_pool()
		defer pool_destroy(&pool_)
		builder_ := loader_builder(&pool_)
		builder_ = loader_builder_network(builder_, online)
		builder_ = loader_builder_database(builder_, cache_retain(&cache.cache))
		return loader_builder_build(builder_)
	}

	// The caller owns the answer.
	first_answer :: proc(network: ^Network, loader: ^Loader, resource: ^Resource) -> Response {
		answers := network_answers(network, &loader.file_source, resource, 1)
		defer delete(answers)
		return pop_front(&answers)
	}

	// Requests `resource` and waits for its first answer.
	ask :: proc(network: ^Network, loader: ^Loader, resource: ^Resource) {
		res := first_answer(network, loader, resource)
		response_destroy(&res)
	}

	expect_data :: proc(t: ^testing.T, res: ^Response, want: string, loc := #caller_location) {
		data := response_data(res)
		if testing.expect(t, data != nil, "no data", loc = loc) {
			testing.expect_value(t, string(data.bytes[:]), want, loc)
		}
	}

	@(test)
	storage__tests__loader_memory_cache__a_fresh_response_is_served_from_the_cache_without_the_network :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		network := network_serving({call = fresh_for_a_minute})
		defer network_destroy(&network)
		cache := new_cache()
		defer cache_end(cache)
		loader := loader_over(&network, cache)
		defer support.arc_release(loader)
		style := resource_make(.Style, STYLE_URL)
		defer resource_destroy(&style)

		first := first_answer(&network, loader, &style)
		defer response_destroy(&first)
		second := first_answer(&network, loader, &style)
		defer response_destroy(&second)

		expect_data(t, &first, "v1")
		expect_data(t, &second, "v1")
		requested := server_requested(network.server)
		if testing.expect_value(t, len(requested), 1) {
			testing.expect_value(t, requested[0], STYLE_URL)
		}
	}

	@(test)
	storage__tests__loader_memory_cache__a_volatile_resource_is_fetched_from_the_network_every_time :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		network := network_serving({call = fresh_for_a_minute})
		defer network_destroy(&network)
		cache := new_cache()
		defer cache_end(cache)
		loader := loader_over(&network, cache)
		defer support.arc_release(loader)
		style := resource_make(.Style, STYLE_URL)
		defer resource_destroy(&style)
		style.storage_policy = .Volatile

		ask(&network, loader, &style)
		ask(&network, loader, &style)

		requested := server_requested(network.server)
		testing.expect_value(t, len(requested), 2)
	}

	@(test)
	storage__tests__loader_memory_cache__a_copy_that_must_revalidate_is_sent_with_its_etag_and_kept_on_a_304 :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		// The etag of the requester's own copy, or nil. Borrowed: valid while
		// `resource` is.
		prior_etag :: proc(resource: ^Resource) -> Maybe(string) {
			if prior, ok := resource.prior.?; ok {
				return prior.etag
			}
			return nil
		}
		network := network_serving({
			call = proc(_: rawptr, resource: ^Resource) -> Network_Reply {
				if prior_etag(resource) == Maybe(string)("v1") {
					return network_reply_header(network_reply_status(304), "Cache-Control", "no-cache")
				} else {
					return network_reply_header(
						network_reply_header(network_reply_ok("v1"), "ETag", "v1"),
						"Cache-Control",
						"no-cache",
					)
				}
			},
		})
		defer network_destroy(&network)
		cache := new_cache()
		defer cache_end(cache)
		loader := loader_over(&network, cache)
		defer support.arc_release(loader)
		style := resource_make(.Style, STYLE_URL)
		defer resource_destroy(&style)

		first := first_answer(&network, loader, &style)
		defer response_destroy(&first)
		revalidated := first_answer(&network, loader, &style)
		defer response_destroy(&revalidated)

		expect_data(t, &first, "v1")
		expect_data(t, &revalidated, "v1")
		requests := server_requested_resources(network.server)
		defer stub_file_source_resources_destroy(&requests)
		if testing.expect_value(t, len(requests), 2) {
			testing.expect_value(t, prior_etag(&requests[0]), nil)
			testing.expect_value(t, prior_etag(&requests[1]), Maybe(string)("v1"))
		}
	}

	@(test)
	storage__tests__loader_memory_cache__a_cache_only_request_fails_with_not_found_until_the_network_has_answered :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		network := network_serving({call = fresh_for_a_minute})
		defer network_destroy(&network)
		cache := new_cache()
		defer cache_end(cache)
		loader := loader_over(&network, cache)
		defer support.arc_release(loader)
		style := resource_make(.Style, STYLE_URL)
		defer resource_destroy(&style)
		cache_only := resource_with_tile_data(.Style, STYLE_URL, nil, .Cache_Only)
		defer resource_destroy(&cache_only)

		before := answer(&loader.file_source, &cache_only)
		defer response_destroy(&before)
		ask(&network, loader, &style)
		after := answer(&loader.file_source, &cache_only)
		defer response_destroy(&after)

		error := response_error_ref(&before)
		if testing.expect(t, error != nil) {
			testing.expect_value(t, error.reason, Reason.Not_Found)
		}
		testing.expect(t, !response_is_error(&after))
		expect_data(t, &after, "v1")
		requested := server_requested(network.server)
		testing.expect_value(t, len(requested), 1)
	}

	@(test)
	storage__tests__loader_memory_cache__a_cache_of_size_zero_sends_every_request_to_the_network :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		network := network_serving({call = fresh_for_a_minute})
		defer network_destroy(&network)
		cache := new_cache()
		defer cache_end(cache)
		memory_cache_set_maximum_ambient_cache_size(cache, 0)
		loader := loader_over(&network, cache)
		defer support.arc_release(loader)
		style := resource_make(.Style, STYLE_URL)
		defer resource_destroy(&style)

		ask(&network, loader, &style)
		ask(&network, loader, &style)

		requested := server_requested(network.server)
		testing.expect_value(t, len(requested), 2)
	}
}
