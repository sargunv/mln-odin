#+test
#+private file
package mln_engine

import "core:slice"
// feature: memory-cache
@(require) import "core:strings"
// feature: memory-cache
@(require) import "core:testing"
// feature: memory-cache
@(require) import mln_style "mln:style"
// feature: memory-cache
@(require) import "mln:support"
// feature: memory-cache
@(require) import "mln:support/testkit"
import mln_wire "mln:wire"

// The resources and the responses that the helpers make live in temp memory,
// the caches and their answers are from `context.allocator`, so that a test
// sees their leaks.
//
// The helpers are outside the `when` below, where Odin rejects `pool`, which
// another file declares for the package.

pool :: proc() -> Pool {
	return pool_make(1)
}

// In temp memory.
resource :: proc(url: string) -> Resource {
	return resource_make(.Unknown, url, context.temp_allocator)
}

// In temp memory.
response :: proc(bytes_: []u8) -> Response {
	return response_ok(
		mln_wire.shared_bytes_create(slice.clone_to_dynamic(bytes_, context.temp_allocator), context.temp_allocator),
		context.temp_allocator,
	)
}

// Nil without data. Borrowed: valid while `res` is.
data :: proc(res: ^Response) -> Maybe(string) {
	bytes_ := response_data(res)
	return string(bytes_.bytes[:]) if bytes_ != nil else nil
}

when FEATURE_MEMORY_CACHE {
	// The caller releases it.
	new_cache :: proc() -> ^Memory_Cache {
		pool_ := pool()
		defer pool_destroy(&pool_)
		return memory_cache_create(&pool_)
	}

	put :: proc(cache: ^Memory_Cache, resource: Resource, response: Response) {
		resource, response := resource, response
		cache_put(&cache.cache, &resource, &response)
	}

	// The cache's answer to `resource`, which the caller owns.
	get :: proc(cache: ^Memory_Cache, resource: Resource) -> Response {
		resource := resource
		return answer((^File_Source)(&cache.cache), &resource)
	}

	expect_stored :: proc(
		t: ^testing.T,
		cache: ^Memory_Cache,
		resource: Resource,
		want: string,
		loc := #caller_location,
	) {
		got := get(cache, resource)
		defer response_destroy(&got)
		testing.expect_value(t, data(&got), Maybe(string)(want), loc)
	}

	expect_error :: proc(t: ^testing.T, cache: ^Memory_Cache, resource: Resource, loc := #caller_location) {
		got := get(cache, resource)
		defer response_destroy(&got)
		testing.expect(t, response_is_error(&got), loc = loc)
	}

	expect_not_found :: proc(t: ^testing.T, res: ^Response, loc := #caller_location) {
		error := response_error_ref(res)
		if testing.expect(t, error != nil, "no error", loc = loc) {
			testing.expect_value(t, error.reason, Reason.Not_Found, loc)
		}
	}

	b :: proc(s: string) -> []u8 {
		return transmute([]u8)s
	}

	// In temp memory.
	etag :: proc(s: string) -> Maybe(string) {
		return strings.clone(s, context.temp_allocator)
	}

	@(test)
	storage__memory_cache__tests__a_stored_response_comes_back_with_its_metadata :: proc(t: ^testing.T) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)
		res := resource("https://example.com/a")
		stored := response(b("hello"))
		stored.etag = etag("\"v1\"")
		stored.modified = Timestamp(1234)
		stored.caching = Caching {
			expires         = Timestamp(5678),
			must_revalidate = true,
		}

		put(cache, res, stored)
		got := get(cache, res)
		defer response_destroy(&got)

		testing.expect_value(t, data(&got), Maybe(string)("hello"))
		testing.expect_value(t, got.etag, stored.etag)
		testing.expect_value(t, got.modified, stored.modified)
		testing.expect_value(t, got.caching, stored.caching)
	}

	@(test)
	storage__memory_cache__tests__a_miss_and_volatile_lookup_return_not_found :: proc(t: ^testing.T) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)
		miss := get(cache, resource("https://example.com/missing"))
		defer response_destroy(&miss)
		expect_not_found(t, &miss)

		res := resource("https://example.com/a")
		put(cache, res, response(b("stored")))
		res.storage_policy = .Volatile
		skipped := get(cache, res)
		defer response_destroy(&skipped)
		expect_not_found(t, &skipped)
	}

	@(test)
	storage__memory_cache__tests__volatile_errors_no_store_and_absent_tiles_are_not_stored :: proc(t: ^testing.T) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)

		volatile := resource("https://example.com/volatile")
		volatile.storage_policy = .Volatile
		put(cache, volatile, response(b("v")))
		volatile.storage_policy = .Permanent
		expect_error(t, cache, volatile)

		err_res := resource("https://example.com/err")
		put(cache, err_res, response_not_found("nope", context.temp_allocator))
		expect_error(t, cache, err_res)

		ns_res := resource("https://example.com/ns")
		ns := response(b("secret"))
		ns.no_store = true
		put(cache, ns_res, ns)
		expect_error(t, cache, ns_res)

		absent_res := resource("https://example.com/absent")
		put(cache, absent_res, response_absent_tile(context.temp_allocator))
		expect_error(t, cache, absent_res)
	}

	@(test)
	storage__memory_cache__tests__evicts_least_recently_used_entry_when_over_budget :: proc(t: ^testing.T) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)
		a_ := resource("https://example.com/a")
		b_ := resource("https://example.com/b")
		c_ := resource("https://example.com/c")
		key := cache_key_of(&a_)
		defer cache_key_destroy(&key)
		one := cache_key_size(&key) + 100 + ENTRY_OVERHEAD
		memory_cache_set_maximum_ambient_cache_size(cache, one * 2)

		ones, twos, threes: [100]u8
		slice.fill(ones[:], 1)
		slice.fill(twos[:], 2)
		slice.fill(threes[:], 3)
		put(cache, a_, response(ones[:]))
		put(cache, b_, response(twos[:]))
		// Touch `a` so `b` becomes least recently used.
		expect_stored(t, cache, a_, string(ones[:]))
		put(cache, c_, response(threes[:]))

		expect_stored(t, cache, a_, string(ones[:]))
		expect_error(t, cache, b_)
		expect_stored(t, cache, c_, string(threes[:]))
	}

	@(test)
	storage__memory_cache__tests__not_modified_refreshes_caching_and_validators_without_erasing_data :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)
		res := resource("https://example.com/a")
		stored := response(b("body"))
		stored.etag = etag("\"v1\"")
		stored.caching = Caching {
			expires         = Timestamp(10),
			must_revalidate = true,
		}
		put(cache, res, stored)

		renewal := response_not_modified(context.temp_allocator)
		renewal.etag = etag("\"v2\"")
		renewal.modified = Timestamp(50)
		renewal.caching = Caching {
			expires         = Timestamp(999),
			must_revalidate = false,
		}
		put(cache, res, renewal)

		got := get(cache, res)
		defer response_destroy(&got)
		testing.expect_value(t, data(&got), Maybe(string)("body"))
		testing.expect_value(t, got.caching, renewal.caching)
		testing.expect_value(t, got.etag, Maybe(string)("\"v2\""))
		testing.expect_value(t, got.modified, Maybe(Timestamp)(Timestamp(50)))

		// A 304 for an uncached key never creates an entry.
		missing := resource("https://example.com/unknown")
		put(cache, missing, renewal)
		expect_error(t, cache, missing)
	}

	// A 304 without validators keeps the entry's own.
	@(test)
	port__storage__memory_cache__a_304_without_validators_keeps_the_entrys :: proc(t: ^testing.T) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)
		res := resource("https://example.com/a")
		stored := response(b("body"))
		stored.etag = etag("\"v1\"")
		stored.modified = Timestamp(50)
		put(cache, res, stored)
		renewal := response_not_modified(context.temp_allocator)
		renewal.caching.must_revalidate = true
		put(cache, res, renewal)

		got := get(cache, res)
		defer response_destroy(&got)
		testing.expect_value(t, got.etag, Maybe(string)("\"v1\""))
		testing.expect_value(t, got.modified, Maybe(Timestamp)(Timestamp(50)))
		testing.expect(t, got.caching.must_revalidate)
	}

	// An entry counts its data, its key and its etag, and its overhead.
	@(test)
	port__storage__memory_cache__an_entry_counts_all_it_holds :: proc(t: ^testing.T) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)
		res := resource("https://example.com/a")
		stored := response(b("body"))
		stored.etag = etag("v1")
		size := u64(len("https://example.com/a") + len("body") + len("v1")) + 128
		memory_cache_set_maximum_ambient_cache_size(cache, size - 1)
		put(cache, res, stored)
		expect_error(t, cache, res)
		memory_cache_set_maximum_ambient_cache_size(cache, size)
		put(cache, res, stored)
		expect_stored(t, cache, res, "body")
	}

	@(test)
	storage__memory_cache__tests__invalidate_and_clear_update_stored_entries :: proc(t: ^testing.T) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)
		res := resource("https://example.com/a")
		stored := response(b("body"))
		stored.caching.expires = Timestamp(i64(now()) + 3600)
		put(cache, res, stored)

		memory_cache_invalidate_ambient_cache(cache)
		stale := get(cache, res)
		defer response_destroy(&stale)
		expires, ok := stale.caching.expires.?
		testing.expect(t, ok && expires <= now())

		memory_cache_clear_ambient_cache(cache)
		expect_error(t, cache, res)
	}

	@(test)
	storage__memory_cache__tests__a_zero_limit_disables_caching_and_evicts_existing_entries :: proc(t: ^testing.T) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)
		res := resource("https://example.com/a")
		put(cache, res, response(b("body")))
		memory_cache_set_maximum_ambient_cache_size(cache, 0)
		expect_error(t, cache, res)

		put(cache, res, response(b("body")))
		expect_error(t, cache, res)
	}

	@(test)
	storage__memory_cache__tests__tiles_and_byte_ranges_have_distinct_keys :: proc(t: ^testing.T) {
		testkit.begin(t)
		// In temp memory.
		tile :: proc(
			url_template: string,
			pixel_ratio: f32,
			x, y: u32,
			z: u8,
			addressing: Tile_Addressing,
			format: Tile_Format,
		) -> Resource {
			return resource_tile(url_template, pixel_ratio, x, y, z, addressing, format, .All, context.temp_allocator)
		}
		xyz := tile_addressing_from_scheme(.Xyz)

		cache := new_cache()
		defer support.arc_release(cache)
		tile_1x := tile("https://example.com/{z}/{x}/{y}.pbf", 1.0, 1, 2, 3, xyz, .Mvt)
		tile_2x := tile("https://example.com/{z}/{x}/{y}{ratio}.pbf", 2.0, 1, 2, 3, xyz, .Mvt)
		put(cache, tile_1x, response(b("1x")))
		put(cache, tile_2x, response(b("2x")))
		expect_stored(t, cache, tile_1x, "1x")
		expect_stored(t, cache, tile_2x, "2x")

		r1 := resource("https://example.com/archive.pmtiles")
		r1.data_range = [2]u64{0, 99}
		r2 := resource("https://example.com/archive.pmtiles")
		r2.data_range = [2]u64{100, 199}
		put(cache, r1, response(b("first")))
		put(cache, r2, response(b("second")))
		expect_stored(t, cache, r1, "first")
		expect_stored(t, cache, r2, "second")

		// Different negotiated formats and `{bbox}` projections stay separate.
		mvt := tile("https://example.com/{z}/{x}/{y}", 1.0, 0, 0, 0, xyz, .Mvt)
		mlt := tile("https://example.com/{z}/{x}/{y}", 1.0, 0, 0, 0, xyz, .Mlt)
		put(cache, mvt, response(b("mvt")))
		put(cache, mlt, response(b("mlt")))
		expect_stored(t, cache, mvt, "mvt")
		expect_stored(t, cache, mlt, "mlt")

		mercator_addressing := Tile_Addressing {
			scheme          = .Xyz,
			tile_matrix_set = mln_style.TILE_MATRIX_SET_WEB_MERCATOR,
		}
		identity_addressing := Tile_Addressing {
			scheme          = .Xyz,
			tile_matrix_set = mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-90.0, 90.0}, 180.0},
		}
		mercator := tile("https://example.com/?bbox={bbox}", 1.0, 1, 0, 1, mercator_addressing, .Image)
		identity := tile("https://example.com/?bbox={bbox}", 1.0, 1, 0, 1, identity_addressing, .Image)
		put(cache, mercator, response(b("mercator")))
		put(cache, identity, response(b("identity")))
		expect_stored(t, cache, mercator, "mercator")
		expect_stored(t, cache, identity, "identity")
	}

	@(test)
	storage__memory_cache__tests__can_request_matches_sqlite_database_rules :: proc(t: ^testing.T) {
		testkit.begin(t)
		cache := new_cache()
		defer support.arc_release(cache)
		source := (^File_Source)(&cache.cache)
		https := resource("https://example.com/a")
		asset := resource("asset://a")
		file := resource("file:///a")
		testing.expect(t, file_source_can_request(source, &https))
		testing.expect(t, !file_source_can_request(source, &asset))
		testing.expect(t, !file_source_can_request(source, &file))
		net_only := resource("https://example.com/a")
		net_only.loading_method = .Network_Only
		testing.expect(t, !file_source_can_request(source, &net_only))
	}
}
