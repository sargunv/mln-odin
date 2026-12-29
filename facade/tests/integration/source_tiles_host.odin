#+test
package mln_facade_tests_integration

// A host of one map: a `Still_Map` of `SIZE` whose context's resource provider
// is the test's `Network`, and the map's tile events.

import "core:strings"
import "core:sync"
import "core:time"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"

@(private = "file")
SIZE :: mln_style.Size {
	width  = 64,
	height = 64,
}

// A request the provider saw.
@(private = "file")
Seen :: struct {
	resource: mln_engine.Resource, // Owned.
	// The request, until the test answers it.
	request:  Maybe(mln_rs.Resource_Request), // Owned.
}

@(private = "file")
seen_destroy :: proc(self: ^Seen) {
	mln_engine.resource_destroy(&self.resource)
	if request, ok := &self.request.?; ok {
		mln_engine.resource_request_destroy(request)
	}
	self^ = {}
}

// What a `Network` answers each request with at once; nil holds it
// for the test.
@(private = "file")
Answer :: support.Closure(proc(env: rawptr, resource: ^mln_engine.Resource) -> Maybe(mln_engine.Response))

// The map's network: a resource provider that records every request, and
// answers it as `network_answer_with` says or holds it until the test answers
// it.
//
// The host and the context's provider share it; release a reference with
// `support.arc_release`. Crosses threads.
@(private)
Network :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	seen:      [dynamic]Seen, // guarded by mutex. Owned, as are its items.
	answer:    Maybe(Answer), // guarded by mutex. Owned.
	// Ends the host's wait for a request.
	wake:      ^mln_engine.Event_Queue_Waker, // Strong.
}

// Takes ownership of `wake`, a strong reference. Returns memory from
// `allocator`, which the provider's threads also use; free it with
// `network_destroy`.
@(private = "file", require_results)
network_make :: proc(wake: ^mln_engine.Event_Queue_Waker, allocator := context.allocator) -> Network {
	return {seen = make([dynamic]Seen, allocator), wake = wake}
}

@(private = "file")
network_destroy :: proc(self: ^Network) {
	support.destroy_list(&self.seen, seen_destroy)
	if answer, ok := &self.answer.?; ok {
		support.closure_destroy(answer)
	}
	support.arc_release(self.wake)
}

// Takes ownership of `request`.
@(private = "file")
network_serve :: proc(self: ^Network, request: mln_rs.Resource_Request) {
	request := request
	if sync.guard(&self.mutex) {
		response: Maybe(mln_engine.Response)
		if answer, ok := self.answer.?; ok {
			response = answer.call(answer.env, &request.resource)
		}
		seen := Seen {
			resource = mln_engine.resource_clone(&request.resource, self.seen.allocator),
		}
		if answered, ok := response.?; ok {
			expect_ok(mln_engine.resource_request_respond(request, answered))
		} else {
			seen.request = request
		}
		append(&self.seen, seen)
	}
	self.wake.closure.call(self.wake.closure.env)
}

// Answers each request from now on with what `answer` gives it, or
// holds it when that's nil. Takes ownership of `answer`, which runs on the
// context's threads under the network's lock.
@(private)
network_answer_with :: proc(
	self: ^Network,
	answer: support.Closure(proc(env: rawptr, resource: ^mln_engine.Resource) -> Maybe(mln_engine.Response)),
) {
	network_replace_answer(self, Answer(answer))
}

when mln_engine.FEATURE_SQLITE_CACHE {
	// Holds each request from now on until the test answers it.
	@(private)
	network_hold :: proc(self: ^Network) {
		network_replace_answer(self, nil)
	}
}

// Takes ownership of `answer`, and drops the one before outside the lock.
@(private = "file")
network_replace_answer :: proc(self: ^Network, answer: Maybe(Answer)) {
	sync.mutex_lock(&self.mutex)
	before := self.answer
	self.answer = answer
	sync.mutex_unlock(&self.mutex)
	if replaced, ok := &before.?; ok {
		support.closure_destroy(replaced)
	}
}

// A request, and whether the map cancelled it while
// it waited for an answer.
@(private)
Seen_Request :: struct {
	resource:  mln_engine.Resource, // Owned.
	cancelled: bool,
}

// The requests for `url` so far, oldest first, each with whether the
// map cancelled it while it waited for an answer. Returns memory from
// `allocator`; free it with `network_requests_results_destroy`.
@(private, require_results)
network_requests :: proc(self: ^Network, url: string, allocator := context.allocator) -> [dynamic]Seen_Request {
	sync.guard(&self.mutex)
	of_url := make([dynamic]Seen_Request, allocator)
	for &seen in self.seen {
		if seen.resource.url != url {
			continue
		}
		cancelled := false
		if request, ok := &seen.request.?; ok {
			cancelled = mln_engine.resource_request_is_cancelled(request)
		}
		append(
			&of_url,
			Seen_Request{resource = mln_engine.resource_clone(&seen.resource, allocator), cancelled = cancelled},
		)
	}
	return of_url
}

@(private)
network_requests_results_destroy :: proc(results: ^[dynamic]Seen_Request) {
	for &result in results {
		mln_engine.resource_destroy(&result.resource)
	}
	delete(results^)
	results^ = nil
}

@(private, require_results)
network_count_for :: proc(self: ^Network, url: string) -> (count: int) {
	sync.guard(&self.mutex)
	for &seen in self.seen {
		if seen.resource.url == url {
			count += 1
		}
	}
	return count
}

// The oldest held request for `url`, and what it asks for, both the caller's.
@(private = "file", require_results)
network_take_held :: proc(
	self: ^Network,
	url: string,
) -> (
	resource: mln_engine.Resource,
	request: mln_rs.Resource_Request,
	ok: bool,
) {
	sync.guard(&self.mutex)
	for &seen in self.seen {
		if seen.resource.url != url {
			continue
		}
		held := seen.request.? or_continue
		seen.request = nil
		return mln_engine.resource_clone(&seen.resource), held, true
	}
	return
}

// A host's map and its network. `&host` is also a `^Still_Map`. A movable
// value; free it with `host_destroy`.
@(private)
Host :: struct {
	using still: Still_Map, // Owned.
	network:     ^Network, // Strong.
	// How many of the events `host_actions` has read.
	read:        int,
}

@(private)
host_destroy :: proc(self: ^Host) {
	still_map_destroy(&self.still)
	support.arc_release(self.network)
	self^ = {}
}

// A map in `mode` over a context of the built-ins, whose style is
// `style`. Free it with `host_destroy`.
@(private, require_results)
host_make :: proc(mode: mln_engine.Map_Mode, style: string) -> Host {
	options := still_options_default()
	options.map_.fade_duration = time.Duration(0)
	options.size = SIZE
	options.mode = mode
	context_options: mln_rs.Context_Options
	context_, err := mln_rs.context_(&context_options)
	expect_ok(err)
	still := still_map_on(context_, options)
	network := support.arc_create(network_make(still_map_waker(&still)), network_destroy)
	provider := support.closure_create(
		support.arc_clone(network),
		proc(env: rawptr, request: mln_rs.Resource_Request) {
			network_serve((^^Network)(env)^, request)
		},
		proc(env: ^^Network) {
			support.arc_release(env^)
		},
	)
	mln_engine.context_set_resource_provider(&still.context_, mln_engine.resource_provider_from_closure(provider))
	still_map_load_json(&still, style)
	return {still = still, network = network, read = 0}
}

// Waits until the map has requested `url` `count` times.
@(private)
host_wait_for :: proc(self: ^Host, url: string, count: int) {
	still_map_pump(&self.still)
	for network_count_for(self.network, url) < count {
		still_map_wait_woken(&self.still)
		still_map_pump(&self.still)
	}
}

// Answers the oldest held request for `url` with `response`, once the
// map has made one. Returns what it asked for, which the caller frees with
// `mln_engine.resource_destroy`. Takes ownership of `response`.
@(private, require_results)
host_answer :: proc(self: ^Host, url: string, response: mln_engine.Response) -> mln_engine.Resource {
	for {
		still_map_pump(&self.still)
		if resource, request, held := network_take_held(self.network, url); held {
			expect_ok(mln_engine.resource_request_respond(request, response))
			return resource
		}
		still_map_wait_woken(&self.still)
	}
}

// `host_answer` for a caller that ignores what the request asked for.
@(private)
host_answer_only :: proc(self: ^Host, url: string, response: mln_engine.Response) {
	resource := host_answer(self, url, response)
	mln_engine.resource_destroy(&resource)
}

// Moves the map's center to `longitude` on the equator, at `zoom`.
@(private)
host_move_to :: proc(self: ^Host, longitude: f64, zoom: f64) {
	camera := mln_engine.Camera_Options {
		zoom = zoom,
	}
	if center, err := mln_style.lat_lng_make(0.0, longitude); err == nil {
		camera.center = center
	}
	still_map_jump(&self.still, camera)
}

// What tile `id`'s loads went through, as the map reported since the
// last call. In memory from `allocator`.
@(private, require_results)
host_actions :: proc(
	self: ^Host,
	id: mln_engine.Overscaled_Tile_ID,
	allocator := context.temp_allocator,
) -> []mln_engine.Tile_Operation {
	still_map_pump(&self.still)
	target := mln_engine.overscaled_tile_id_data_id(id)
	actions := make([dynamic]mln_engine.Tile_Operation, allocator)
	for event in self.events[self.read:] {
		if action, ok := event.(mln_engine.Map_Event_Tile_Action); ok && action.id == target {
			append(&actions, action.op)
		}
	}
	self.read = len(self.events)
	return actions[:]
}

// Waits until the map's style has the data of its source `id`.
@(private)
host_wait_for_data :: proc(self: ^Host, id: string) {
	for {
		still_map_pump(&self.still)
		source := mln_style.style_source(&self.still.map_.style.style, id)
		if source != nil && mln_style.erased_source_description(source.data) != nil {
			return
		}
		still_map_wait_woken(&self.still)
	}
}

// The RGBA pixel at `x`, `y` of the last frame.
@(private, require_results)
host_pixel :: proc(self: ^Host, x, y: u32) -> [4]u8 {
	image := still_map_image(&self.still)
	defer mln_style.bitmap_image_destroy(&image)
	return pixel(&image, x, y)
}

// How many features of `source`, or of its source layer `layer`, the
// map loaded.
@(private, require_results)
host_features :: proc(self: ^Host, source: string, layer: Maybe(string)) -> int {
	layers: Maybe([dynamic]string)
	if name, ok := layer.?; ok {
		list := make([dynamic]string)
		append(&list, strings.clone(name))
		layers = list
	}
	options := mln_engine.source_query_options_make(layers, nil)
	defer mln_engine.source_query_options_destroy(&options)
	features := still_map_query_source(&self.still, source, &options)
	defer tile_features_destroy(&features)
	return len(features)
}
