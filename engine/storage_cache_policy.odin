package mln_engine

@(require) import "core:fmt" // feature: sqlite-cache or memory-cache
import "core:strings"

// Shared HTTP cache-lookup policy and 304 revalidation rules: freshness,
// `must-revalidate` withholding, 304 validator merging, and storage
// eligibility.

when HAS_AMBIENT_CACHE {
	// URL key for non-tile resources, encoding `data_range` so PMTiles byte
	// ranges don't collide on the archive URL. Returns memory from
	// `allocator`.
	@(private, require_results)
	resource_url :: proc(resource: ^Resource, allocator := context.allocator) -> string {
		range, ok := resource.data_range.?
		if !ok {
			return strings.clone(resource.url, allocator)
		}
		sep := "&" if strings.contains(resource.url, "?") else "?"
		return fmt.aprintf("%s%s_mlnRange=%d-%d", resource.url, sep, range[0], range[1], allocator = allocator)
	}

	// Whether a cache file source (SQLite or memory) can answer `resource`.
	@(private, require_results)
	can_cache :: proc(resource: ^Resource) -> bool {
		return(
			loading_method_allows_cache(resource.loading_method) &&
			!strings.has_prefix(resource.url, ASSET_PROTOCOL) &&
			!strings.has_prefix(resource.url, FILE_PROTOCOL) \
		)
	}

	// Whether `response` for `resource` may be stored in an ambient cache.
	@(private, require_results)
	is_storable :: proc(resource: ^Resource, response: ^Response) -> bool {
		return(
			resource.storage_policy != .Volatile &&
			!response.no_store &&
			!response_is_error(response) &&
			!response_is_absent_tile(response) \
		)
	}
}

// What a caller should do with a response returned from a cache lookup. Free
// it with `cache_decision_destroy`, or take what a variant holds.
Cache_Decision :: union #no_nil {
	Cache_Decision_Use_And_Revalidate,
	Cache_Decision_Withhold_And_Revalidate,
	Cache_Decision_Miss,
}

// Deliver `response` immediately and revalidate at low priority using
// `prior` once stale.
Cache_Decision_Use_And_Revalidate :: struct {
	response: Response, // Owned.
	prior:    Prior, // Owned.
}

// Do not deliver yet (`must-revalidate` and stale): revalidate at regular
// priority carrying `prior` (including its withheld bytes).
Cache_Decision_Withhold_And_Revalidate :: struct {
	prior: Prior, // Owned.
}

// No usable cached copy (cache miss, error, or un-revalidatable empty
// copy): fetch from the network normally.
Cache_Decision_Miss :: struct {}

cache_decision_destroy :: proc(self: ^Cache_Decision) {
	switch &decision in self {
	case Cache_Decision_Use_And_Revalidate:
		response_destroy(&decision.response)
		prior_destroy(&decision.prior)
	case Cache_Decision_Withhold_And_Revalidate:
		prior_destroy(&decision.prior)
	case Cache_Decision_Miss:
	}
	self^ = {}
}

// Evaluates a cache lookup `response` at `now` under RFC 9111 caching rules.
// Takes ownership of `response`. A `prior`'s copies are from `allocator`; free
// the decision with `cache_decision_destroy`.
@(require_results)
evaluate_cached :: proc(response: Response, now: Timestamp, allocator := context.allocator) -> Cache_Decision {
	response := response
	switch _ in response.body {
	case Response_Body_Data, Response_Body_No_Content, Response_Body_Absent_Tile:
		if caching_is_usable(&response.caching, now) {
			prior := prior_from_response(&response, allocator)
			// The decision owns the response.
			return Cache_Decision_Use_And_Revalidate{response = response, prior = prior}
		}
		if response_data(&response) != nil {
			prior := prior_withholding(&response, allocator)
			response_destroy(&response)
			return Cache_Decision_Withhold_And_Revalidate{prior = prior}
		}
	case Response_Body_Not_Modified, Resource_Error:
	}
	response_destroy(&response)
	return Cache_Decision_Miss{}
}

// Merges a 304 Not Modified's missing validators (`modified`, `etag`) from
// `prior`, which can be nil, without replacing the body. Takes ownership of
// `response` and returns it; an `etag` it copies comes from the response's
// allocator, or from `allocator` when the response has none, which it then has.
@(require_results)
merge_not_modified_validators :: proc(prior: ^Prior, response: Response, allocator := context.allocator) -> Response {
	response := response
	if !response_is_not_modified(&response) {
		return response
	}
	if prior != nil {
		if response.modified == nil {
			response.modified = prior.modified
		}
		if etag, ok := prior.etag.?; ok && response.etag == nil {
			if response.allocator.procedure == nil {
				response.allocator = allocator
			}
			response.etag = strings.clone(etag, response.allocator)
		}
	}
	return response
}

// Restores any withheld `must-revalidate` body on 304 and advances `prior`
// from a non-error, already-merged network `response`. Takes ownership of
// `response` and returns it (see `merge_not_modified_validators`); the new
// `prior`, which replaces and frees the one before, is from `allocator`.
@(require_results)
resolve_network_response :: proc(
	prior: ^Maybe(Prior),
	response: Response,
	allocator := context.allocator,
) -> Response {
	response := response
	previous, _ := &prior.?
	response = merge_not_modified_validators(previous, response, allocator)
	if response_is_not_modified(&response) && previous != nil && previous.withheld != nil {
		response.body = Response_Body_Data(previous.withheld)
		previous.withheld = nil
	}
	next := prior_from_response(&response, allocator)
	if previous != nil {
		prior_destroy(previous)
	}
	prior^ = next
	return response
}
