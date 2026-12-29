#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

at :: proc(secs: i64) -> Timestamp {
	return Timestamp(1000 + secs)
}

@(test)
storage__response__tests__a_stale_copy_is_usable_unless_it_must_revalidate :: proc(t: ^testing.T) {
	testkit.begin(t)
	now := at(0)
	stale := Caching {
		expires         = at(-10),
		must_revalidate = false,
	}
	must_revalidate := stale
	must_revalidate.must_revalidate = true
	default: Caching
	testing.expect(t, caching_is_fresh(&default, now) && caching_is_usable(&default, now))
	testing.expect(t, !caching_is_fresh(&stale, now) && caching_is_usable(&stale, now))
	testing.expect(t, !caching_is_usable(&must_revalidate, now))
	fresh := must_revalidate
	fresh.expires = at(10)
	testing.expect(t, caching_is_usable(&fresh, now))
	testing.expect_value(t, caching_usable_until(&stale), Maybe(Timestamp)(nil))
	testing.expect_value(t, caching_usable_until(&must_revalidate), Maybe(Timestamp)(at(-10)))
}

// Copying, comparing and destroying a response.
@(test)
port__storage__response__a_response_owns_its_etag_error_and_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_ := mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{1, 2, 3}))
	defer support.arc_release(bytes_)
	response := response_ok(support.arc_clone(bytes_))
	response.etag = strings.clone("snowfall", response.allocator)
	copied := response_clone(&response)
	testing.expect_value(t, support.arc_strong_count(bytes_), 3)
	testing.expect(t, response_equal(&response, &copied))
	response_destroy(&response)
	testing.expect_value(t, support.arc_strong_count(bytes_), 2)
	testing.expect(t, response_data(&copied) == bytes_)
	testing.expect_value(t, copied.etag, Maybe(string)("snowfall"))
	testing.expect(t, !response_equal(&response, &copied))
	response_destroy(&copied)
	response_destroy(&copied)
	testing.expect_value(t, support.arc_strong_count(bytes_), 1)
	testing.expect(t, response_is_no_content(&copied))

	failed := response_error(resource_error_with_retry_after(.Rate_Limit, "slow down", at(5)))
	defer response_destroy(&failed)
	again := response_clone(&failed)
	defer response_destroy(&again)
	error := response_error_ref(&again)
	if !testing.expect(t, error != nil && error != response_error_ref(&failed)) {
		return
	}
	testing.expect_value(t, error.reason, Reason.Rate_Limit)
	testing.expect_value(t, error.message, "slow down")
	testing.expect_value(t, error.retry_after, Maybe(Timestamp)(at(5)))
	testing.expect(t, response_equal(&failed, &again))
}

// Every path of the cache policy frees, keeps or hands on what it takes.
@(test)
port__storage__cache_policy__a_withheld_copy_comes_back_on_a_304 :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_ := mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{1, 2, 3}))
	defer support.arc_release(bytes_)
	cached :: proc(bytes_: Data, must_revalidate: bool) -> Response {
		response := response_ok(support.arc_clone(bytes_))
		response.etag = strings.clone("snowfall", response.allocator)
		response.modified = at(-20)
		response.caching = {
			expires         = at(-10),
			must_revalidate = must_revalidate,
		}
		return response
	}

	usable := evaluate_cached(cached(bytes_, false), at(0))
	defer cache_decision_destroy(&usable)
	use, is_use := &usable.(Cache_Decision_Use_And_Revalidate)
	if !testing.expect(t, is_use) {
		return
	}
	testing.expect(t, response_data(&use.response) == bytes_ && use.prior.withheld == nil)
	testing.expect_value(t, use.prior.etag, Maybe(string)("snowfall"))
	testing.expect_value(t, support.arc_strong_count(bytes_), 2)

	stale := evaluate_cached(cached(bytes_, true), at(0))
	withhold, is_withhold := &stale.(Cache_Decision_Withhold_And_Revalidate)
	if !testing.expect(t, is_withhold && withhold.prior.withheld == bytes_) {
		return
	}
	testing.expect_value(t, support.arc_strong_count(bytes_), 3)

	// Neither an error nor a stale copy without bytes can be used.
	misses := [?]Response{response_not_found("gone"), response_not_modified(), response_no_content()}
	misses[2].caching = {
		expires         = at(-10),
		must_revalidate = true,
	}
	for miss in misses {
		decision := evaluate_cached(miss, at(0))
		_, ok := decision.(Cache_Decision_Miss)
		testing.expect(t, ok)
		cache_decision_destroy(&decision)
	}

	prior := Maybe(Prior)(withhold.prior)
	stale = {}
	response := resolve_network_response(&prior, response_not_modified())
	testing.expect(t, response_data(&response) == bytes_)
	testing.expect_value(t, response.etag, Maybe(string)("snowfall"))
	testing.expect_value(t, response.modified, Maybe(Timestamp)(at(-20)))
	response_destroy(&response)
	next, ok := &prior.?
	if !testing.expect(t, ok) {
		return
	}
	defer prior_destroy(next)
	testing.expect(t, next.withheld == nil && next.caching == {})
	testing.expect_value(t, next.etag, Maybe(string)("snowfall"))
	testing.expect_value(t, support.arc_strong_count(bytes_), 2)
}

// Copying, comparing and destroying what a resource transform answers, and the
// options.
@(test)
port__storage__resource_transform__a_clone_owns_its_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	header := Http_Headers_Header{"X-Snow", "deep"}
	lent := slice.clone_to_dynamic([]Http_Headers_Header{header}, context.temp_allocator)
	transformed := Transformed {
		url     = "http://example.com",
		headers = lent,
	}
	copied := transformed_clone(&transformed)
	testing.expect(t, transformed_equal(&transformed, &copied))
	transformed_destroy(&copied)
	transformed_destroy(&copied)
	testing.expect(t, !transformed_equal(&transformed, &copied))

	default := RESOURCE_OPTIONS_DEFAULT
	options := resource_options_clone(&default)
	testing.expect(t, resource_options_equal(&default, &options))
	resource_options_destroy(&options)
	resource_options_destroy(&options)
	testing.expect(t, !resource_options_equal(&default, &options))
}

@(test)
port__storage__response__a_copy_is_stale_from_its_expiry_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	caching := Caching {
		expires         = at(10),
		must_revalidate = true,
	}
	testing.expect(t, caching_is_fresh(&caching, at(9)) && caching_is_usable(&caching, at(9)))
	testing.expect(t, !caching_is_fresh(&caching, at(10)) && !caching_is_usable(&caching, at(10)))
}

@(test)
port__storage__response__only_what_may_pass_is_requested_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, .Other, Reason.Other)
	for reason in Reason {
		retries := reason == .Server || reason == .Connection || reason == .Rate_Limit
		testing.expect_value(t, reason_retries(reason), retries)
	}
}

// Copies and comparisons of a response cover every field, and each constructor
// makes its body.
@(test)
port__storage__response__equality_and_clones_cover_every_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_of :: proc(byte_: u8) -> Data {
		return mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{1, byte_}))
	}
	responses := [?]Response {
		response_no_content(),
		response_ok(bytes_of(2)),
		response_ok(bytes_of(3)),
		response_absent_tile(),
		response_not_modified(),
		response_not_found("a"),
		response_not_found("b"),
		response_error(resource_error_make(.Other, "a")),
		response_error(resource_error_with_retry_after(.Not_Found, "a", at(1))),
		response_no_content(),
		response_no_content(),
		response_no_content(),
		response_no_content(),
		response_no_content(),
	}
	responses[9].modified = at(0)
	responses[10].etag = strings.clone("a")
	responses[11].caching.must_revalidate = true
	responses[12].no_store = true
	responses[13].total_size = u64(0)
	defer for &response in responses {
		response_destroy(&response)
	}
	for &response, i in responses {
		copied := response_clone(&response)
		defer response_destroy(&copied)
		for &other, j in responses {
			testing.expectf(t, response_equal(&copied, &other) == (i == j), "%d and %d", i, j)
		}
	}
	same := response_ok(bytes_of(2))
	defer response_destroy(&same)
	testing.expect(t, response_equal(&same, &responses[1]))
	testing.expect(t, response_is_absent_tile(&responses[3]) && !response_is_absent_tile(&responses[4]))
	testing.expect(t, response_is_not_modified(&responses[4]) && !response_is_not_modified(&responses[3]))
	testing.expect(t, response_is_error(&responses[5]) && response_error_ref(&responses[5]).reason == .Not_Found)
	b := strings.builder_make(context.temp_allocator)
	resource_error_format(&b, response_error_ref(&responses[6]))
	resource_error_format(&b, nil)
	testing.expect_value(t, strings.to_string(b), "b")
}

when HAS_AMBIENT_CACHE {
	@(test)
	port__storage__cache_policy__what_a_cache_answers_and_stores :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			url:    string,
			method: Loading_Method,
			can:    bool,
			key:    string,
		}
		cases := []Case {
			{"http://a/b", .All, true, "http://a/b?_mlnRange=5-9"},
			{"http://a/b?c", .Cache_Only, true, "http://a/b?c&_mlnRange=5-9"},
			{"http://a/b", .Network_Only, false, "http://a/b?_mlnRange=5-9"},
			{"asset://b", .All, false, "asset://b?_mlnRange=5-9"},
			{"file://b", .All, false, "file://b?_mlnRange=5-9"},
		}
		for c in cases {
			resource := resource_source(c.url)
			defer resource_destroy(&resource)
			resource.loading_method = c.method
			testing.expectf(t, can_cache(&resource) == c.can, "%v", c)
			testing.expect_value(t, resource_url(&resource, context.temp_allocator), c.url)
			resource.data_range = [2]u64{5, 9}
			testing.expect_value(t, resource_url(&resource, context.temp_allocator), c.key)
		}

		resource := resource_source("http://a/b")
		defer resource_destroy(&resource)
		responses := [?]Response {
			response_no_content(),
			response_not_modified(),
			response_no_content(),
			response_absent_tile(),
			response_not_found("gone"),
		}
		responses[2].no_store = true
		storable := [?]bool{true, true, false, false, false}
		for &response, i in responses {
			defer response_destroy(&response)
			testing.expectf(t, is_storable(&resource, &response) == storable[i], "%d", i)
		}
		response := response_no_content()
		resource.storage_policy = .Volatile
		testing.expect(t, !is_storable(&resource, &response))
	}
}

// A 304 keeps the validators it has; any other response takes none, and
// replaces the prior copy, whose withheld bytes nothing confirms.
@(test)
port__storage__cache_policy__validators_fill_in_a_304_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_ := mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{1, 2, 3}))
	defer support.arc_release(bytes_)
	cached := response_ok(support.arc_clone(bytes_))
	defer response_destroy(&cached)
	cached.etag = strings.clone("old", cached.allocator)
	cached.modified = at(-20)

	prior := Maybe(Prior)(prior_withholding(&cached))
	testing.expect_value(t, support.arc_strong_count(bytes_), 3)
	response := response_not_modified()
	response.etag = strings.clone("new", response.allocator)
	response.modified = at(-1)
	response = resolve_network_response(&prior, response)
	testing.expect(t, response_data(&response) == bytes_)
	testing.expect_value(t, response.etag, Maybe(string)("new"))
	testing.expect_value(t, response.modified, Maybe(Timestamp)(at(-1)))
	response_destroy(&response)

	if previous, ok := &prior.?; testing.expect(t, ok) {
		testing.expect_value(t, previous.etag, Maybe(string)("new"))
		prior_destroy(previous)
	}
	prior = prior_withholding(&cached)
	response = resolve_network_response(&prior, response_no_content())
	testing.expect(t, response_is_no_content(&response))
	testing.expect(t, response.etag == nil && response.modified == nil)
	response_destroy(&response)
	testing.expect_value(t, support.arc_strong_count(bytes_), 2)
	if previous, ok := &prior.?; testing.expect(t, ok) {
		testing.expect(t, previous.etag == nil && previous.modified == nil && previous.withheld == nil)
		prior_destroy(previous)
	}

	// Without a prior copy, a 304 stays one.
	prior = nil
	response = resolve_network_response(&prior, response_not_modified())
	defer response_destroy(&response)
	testing.expect(t, response_is_not_modified(&response) && prior != nil)

	// A fresh answer without bytes is usable too.
	decision := evaluate_cached(response_absent_tile(), at(0))
	defer cache_decision_destroy(&decision)
	use, ok := &decision.(Cache_Decision_Use_And_Revalidate)
	testing.expect(t, ok && response_is_absent_tile(&use.response))
}

// Equal answers have the same URL and headers.
@(test)
port__storage__resource_transform__equality_covers_the_url_and_the_headers :: proc(t: ^testing.T) {
	testkit.begin(t)
	transformed :: proc(url: Maybe(string), headers: ..Http_Headers_Header) -> Transformed {
		return {url = url, headers = slice.clone_to_dynamic(headers, context.temp_allocator)}
	}
	all := [?]Transformed {
		transformed("a", {"b", "c"}),
		transformed("b", {"b", "c"}),
		transformed(nil, {"b", "c"}),
		transformed("a", {"b", "d"}),
		transformed("a", {"c", "c"}),
		transformed("a"),
	}
	for &a, i in all {
		for &b, j in all {
			testing.expectf(t, transformed_equal(&a, &b) == (i == j), "%d and %d", i, j)
		}
	}
}
