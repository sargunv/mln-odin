package mln_engine

import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The map's style loader: it fetches a style document, the sprites the
// document names and the descriptions of the style's sources, and parses
// the style document, the sprites and the descriptions that need it, and
// decodes image sources' images, on the thread pool.
//
// Requests and jobs answer into one inbox of `Style_Loader_Reply`s, from
// whichever thread sends the response or finishes the job. The map drains it
// in `map_process_events` and hands each reply to `style_loader_on_reply`,
// which returns what the map does as `Load_Event`s. Each reply carries the
// number of its load or request, so one that arrives after a later load or
// request replaced its own is dropped.
//
// The loader watches each version of the style (`style_loader_watch_sources`)
// and loads the description of each source whose instance or load
// (`mln_style.erased_source_load`) it hasn't seen, or, for a type whose
// description is in the style's world square, whose world it hasn't seen, as
// the source's type in the map's registry says
// (`erased_source_type_plan_load`). What a load finds goes back into the
// style as a `mln_style.Edit_Set_Source_Description`.

// A parsed style document, or why it didn't parse.
@(private)
Style_Result :: struct {
	value: ^mln_style.Shared_Style, // Strong; nil with an error.
	err:   mln_style.Error, // Owned; nil is success.
}

// What a request or a job of the loader answers.
//
// A reply owns its strings and errors, from the loader's allocator, its
// response, and its strong references; `style_loader_reply_destroy` frees one.
// Crosses threads.
@(private)
Style_Loader_Reply :: union #no_nil {
	Style_Loader_Reply_Style,
	Style_Loader_Reply_Style_Parsed,
	Style_Loader_Reply_Sprite,
	Style_Loader_Reply_Sprite_Parsed,
	Style_Loader_Reply_Source,
	Style_Loader_Reply_Source_Described,
}

// A response to the style document's request.
@(private)
Style_Loader_Reply_Style :: struct {
	load:     u64,
	response: Response, // Owned.
}

// A style document parsed on the pool, for the `parsing`th response to
// the load, or why it didn't.
@(private)
Style_Loader_Reply_Style_Parsed :: struct {
	load:    u64,
	parsing: u64,
	result:  Style_Result, // Owned.
}

// A response to a sprite's index or image request.
@(private)
Style_Loader_Reply_Sprite :: struct {
	id:       string, // Owned.
	load:     u64,
	part:     Sprite_Part,
	response: Response, // Owned.
}

// A sprite parsed, or why it didn't.
@(private)
Style_Loader_Reply_Sprite_Parsed :: struct {
	id:     string, // Owned.
	load:   u64,
	result: Style_Images_Result, // Owned.
}

// A response to a source's description request, the `fetch`th
// request of the loader.
@(private)
Style_Loader_Reply_Source :: struct {
	load:     Source_Load_Id, // Owned.
	fetch:    u64,
	response: Response, // Owned.
}

// What a source's fetched description data describes, for the
// `describing`th response to the load.
@(private)
Style_Loader_Reply_Source_Described :: struct {
	load:       Source_Load_Id, // Owned.
	describing: u64,
	result:     Described(mln_style.Erased_Description), // Owned.
}

// The strings and errors came from `allocator`, the loader's.
@(private)
style_loader_reply_destroy :: proc(self: ^Style_Loader_Reply, allocator := context.allocator) {
	switch &reply in self {
	case Style_Loader_Reply_Style:
		response_destroy(&reply.response)
	case Style_Loader_Reply_Style_Parsed:
		style_result_destroy(&reply.result, allocator)
	case Style_Loader_Reply_Sprite:
		delete(reply.id, allocator)
		response_destroy(&reply.response)
	case Style_Loader_Reply_Sprite_Parsed:
		delete(reply.id, allocator)
		style_images_result_destroy(&reply.result, allocator)
	case Style_Loader_Reply_Source:
		source_load_id_destroy(&reply.load)
		response_destroy(&reply.response)
	case Style_Loader_Reply_Source_Described:
		source_load_id_destroy(&reply.load)
		described_destroy(&reply.result, allocator)
	}
	self^ = {}
}

// A load of a source's description: the source's id and instance, and the
// load of its data (`mln_style.erased_source_load`).
//
// Compare two with `source_load_id_equal`; free one with
// `source_load_id_destroy`.
@(private)
Source_Load_Id :: struct {
	id:       ^support.Shared_String, // Strong.
	instance: mln_style.Source_Instance,
	load:     u64,
	// The style's world square that the description is in, for a type
	// whose description depends on it (`source_type_describes_in_world`):
	// a description in another world is another load.
	world:    Maybe(mln_style.World_Mapping), // Owned.
}

// A copy that shares the id. Free it with `source_load_id_destroy`.
@(private)
@(require_results)
source_load_id_clone :: proc(self: ^Source_Load_Id) -> Source_Load_Id {
	clone := self^
	clone.id = support.arc_clone(self.id)
	if world, ok := &self.world.?; ok {
		clone.world = mln_style.world_mapping_clone(world)
	}
	return clone
}

@(private)
source_load_id_destroy :: proc(self: ^Source_Load_Id) {
	support.arc_release(self.id)
	if world, ok := &self.world.?; ok {
		mln_style.world_mapping_destroy(world)
	}
	self^ = {}
}

// The ids compare by their text.
@(private)
@(require_results)
source_load_id_equal :: proc(a, b: ^Source_Load_Id) -> bool {
	a_world, a_some := a.world.?
	b_world, b_some := b.world.?
	return(
		support.shared_string_text(a.id) == support.shared_string_text(b.id) &&
		a.instance == b.instance &&
		a.load == b.load &&
		a_some == b_some &&
		(!a_some || mln_style.world_mapping_equal(a_world, b_world)) \
	)
}

// Which of a sprite's two resources a response is for.
@(private)
Sprite_Part :: enum {
	Json,
	Image,
}

// What the map does about a load, in the order the loader returns them.
//
// An event owns its strings and errors, from the allocator that the proc that
// returned it took, and its strong references; `load_event_destroy` frees one.
@(private)
Load_Event :: union #no_nil {
	// A load began.
	Load_Event_Loading,
	// A style document parsed, which replaces the style, with the faces
	// the map draws its text with.
	Load_Event_Parsed,
	// The style and its sprite requests are in place.
	Load_Event_Loaded,
	// The style document failed to load or parse.
	Load_Event_Failed,
	// A resource failed to load, which fails a pending still image.
	Load_Event_Resource_Error,
	Load_Event_Sprite_Requested,
	// A sprite's images, for the style.
	Load_Event_Sprite_Images,
	Load_Event_Sprite_Failed,
	// What a load of a source's description found, for the style as a
	// `mln_style.Edit_Set_Source_Description`. An error is already the
	// loader's last error.
	Load_Event_Source_Described,
}

@(private)
Load_Event_Loading :: struct {}

@(private)
Load_Event_Parsed :: struct {
	style:      ^mln_style.Shared_Style, // Strong.
	font_faces: ^Shared_Font_Faces, // Strong; may be nil.
}

@(private)
Load_Event_Loaded :: struct {}

@(private)
Load_Event_Failed :: struct {
	error: mln_style.Style_Load_Error, // Owned.
}

// Owned.
@(private)
Load_Event_Resource_Error :: distinct mln_style.Error

@(private)
Load_Event_Sprite_Requested :: struct {
	sprite: Maybe(mln_style.Sprite), // Owned.
}

@(private)
Load_Event_Sprite_Images :: struct {
	sprite: Maybe(mln_style.Sprite), // Owned.
	images: [dynamic]^mln_style.Style_Image, // Owned; each element is Strong.
}

@(private)
Load_Event_Sprite_Failed :: struct {
	sprite: Maybe(mln_style.Sprite), // Owned.
	error:  mln_style.Error, // Owned.
}

@(private)
Load_Event_Source_Described :: struct {
	load:   Source_Load_Id, // Owned.
	result: Described(mln_style.Erased_Description), // Owned.
}

// The strings and errors came from `allocator`.
@(private)
load_event_destroy :: proc(self: ^Load_Event, allocator := context.allocator) {
	switch &event in self {
	case Load_Event_Loading, Load_Event_Loaded:
	case Load_Event_Parsed:
		support.arc_release(event.style)
		support.arc_release(event.font_faces)
	case Load_Event_Failed:
		mln_style.style_load_error_destroy(&event.error, allocator)
	case Load_Event_Resource_Error:
		mln_style.error_destroy((^mln_style.Error)(&event), allocator)
	case Load_Event_Sprite_Requested:
		maybe_sprite_destroy(&event.sprite, allocator)
	case Load_Event_Sprite_Images:
		maybe_sprite_destroy(&event.sprite, allocator)
		for image in event.images {
			support.arc_release(image)
		}
		delete(event.images)
	case Load_Event_Sprite_Failed:
		maybe_sprite_destroy(&event.sprite, allocator)
		mln_style.error_destroy(&event.error, allocator)
	case Load_Event_Source_Described:
		source_load_id_destroy(&event.load)
		described_destroy(&event.result, allocator)
	}
	self^ = {}
}

// Where the load of a style source's description stands.
@(private = "file")
Source_Load :: struct {
	load:       Source_Load_Id, // Owned.
	// Held to keep the request running, as a file source that revalidates
	// answers again; destroying it cancels it.
	request:    Maybe(Request), // Owned.
	// The number of the request, which its responses carry.
	fetch:      u64,
	// Counts the responses whose data went to be described, so that a
	// description of older data doesn't replace a newer one's.
	describing: u64,
	// Whether the description loaded, or the source has nothing to load.
	loaded:     bool,
	// The last response was an error (`error_streak`).
	failing:    bool,
	// Whether the fetch is an image, which the loader decodes before the
	// source's type describes it.
	image:      bool,
}

// Cancels the request.
@(private = "file")
source_load_destroy :: proc(self: ^Source_Load) {
	source_load_id_destroy(&self.load)
	if request, ok := &self.request.?; ok {
		request_destroy(request)
	}
	self^ = {}
}

// A sprite of the parsed style, and where its load stands.
@(private = "file")
Sprite_Load :: struct {
	// nil for a style without a sprite.
	sprite:   Maybe(mln_style.Sprite), // Owned.
	// Which load this is, so a reply to an earlier load doesn't answer it.
	load:     u64,
	json:     Data, // Strong; may be nil.
	image:    Data, // Strong; may be nil.
	// Held to keep the requests running; destroying them cancels them.
	requests: [dynamic]Request, // Owned.
	// Whether the sprite loaded or failed for good. A style without a
	// sprite that has no file source never loads.
	loaded:   bool,
	// The last response to the JSON request, and to the image request, was
	// an error (`error_streak`).
	failing:  [Sprite_Part]bool,
}

// Cancels the requests. The sprite's strings came from `allocator`.
@(private = "file")
sprite_load_destroy :: proc(self: ^Sprite_Load, allocator := context.allocator) {
	maybe_sprite_destroy(&self.sprite, allocator)
	support.arc_release(self.json)
	support.arc_release(self.image)
	support.destroy_list(&self.requests, request_destroy)
	self^ = {}
}

// Loads a map's style document, its sprites and its sources' descriptions, as
// the top of the file says.
//
// "Loaded" has two meanings here. The document is loaded from the time a
// document parses until the next URL load begins: the map refuses edits of
// the loaded document meanwhile, since the parse that ends the load
// replaces the whole style. The sprites are loaded once each sprite of the
// parsed document loaded or failed for good, and a source once its
// description loaded or it has none to load; together they make the style
// loaded for a still image. A source whose load failed isn't loaded.
//
// Make one with `style_loader_make`; free it with `style_loader_destroy`.
@(private)
Style_Loader :: struct {
	file_source:         ^File_Source, // Strong; may be nil.
	jobs:                Task_Group, // Owned.
	replies:             Event_Queue(Style_Loader_Reply), // Owned.
	// The URL of the style document, or nil for a style loaded from
	// JSON or none at all.
	url:                 Maybe(string), // Owned.
	request:             Maybe(Request), // Owned.
	// Counts the loads, style documents and sprites alike, and the source
	// description requests.
	loads:               u64,
	// The load that the document request answers.
	style_load:          u64,
	// Counts the responses to the document request whose data went to parse,
	// so that an older parse finishing late doesn't replace a newer one.
	style_parsing:       u64,
	// Whether a response to the document request brought a style, which a
	// later response without content or not modified confirms.
	delivered:           bool,
	// The document request's last response was an error (`error_streak`).
	failing:             bool,
	// The parsed document's sprites.
	sprite_list:         [dynamic]mln_style.Sprite, // Owned.
	sprites:             [dynamic]Sprite_Load, // Owned.
	pixel_ratio:         f32,
	fallback_font_faces: ^Shared_Font_Faces, // Strong; may be nil.
	// The last error of the style's document, a sprite or a source, which
	// fails still images.
	last_error:          mln_style.Error, // Owned; may be nil.
	// A style document parsed, and no URL load began since.
	document_loaded:     bool,
	// The loads of the style's sources' descriptions, by source id. Each key
	// is borrowed: the text of its value's `load.id`.
	sources:             map[string]Source_Load, // Owned.
	// An edit changed the style since its document parsed, so a later
	// answer to the document's request doesn't replace it.
	edited:              bool,
	// What the loader's strings, errors, replies and jobs are from.
	allocator:           runtime.Allocator,
}

// A loader that requests from `file_source`, if it isn't nil, and parses style
// documents and sprites and describes sources in a group of its own on `pool`,
// for `pixel_ratio`. Takes ownership of `file_source`, one strong reference.
// Returns memory from `allocator`, which the loader's jobs use on the pool's
// threads; free it with `style_loader_destroy`.
@(private)
@(require_results)
style_loader_make :: proc(
	file_source: ^File_Source,
	pool: ^Pool,
	pixel_ratio: f32,
	allocator := context.allocator,
) -> Style_Loader {
	return {
		file_source = file_source,
		jobs = task_group_make(pool, allocator),
		replies = event_queue_make(
			Style_Loader_Reply,
			proc(reply: ^Style_Loader_Reply) {style_loader_reply_destroy(reply)},
			allocator,
		),
		sprite_list = make([dynamic]mln_style.Sprite, allocator),
		sprites = make([dynamic]Sprite_Load, allocator),
		pixel_ratio = pixel_ratio,
		sources = make(map[string]Source_Load, allocator),
		allocator = allocator,
	}
}

// Cancels the requests and destroys the replies that no take handed out. Jobs
// still queued run and answer into a queue that nobody takes from.
@(private)
style_loader_destroy :: proc(self: ^Style_Loader) {
	file_source_release(self.file_source)
	task_group_destroy(&self.jobs)
	event_queue_destroy(&self.replies)
	style_loader_set_url(self, nil)
	style_loader_set_request(self, nil)
	style_loader_clear_sprite_list(self)
	delete(self.sprite_list)
	style_loader_clear_sprites(self)
	delete(self.sprites)
	support.arc_release(self.fallback_font_faces)
	style_loader_set_last_error(self, nil)
	for _, &entry in self.sources {
		source_load_destroy(&entry)
	}
	delete(self.sources)
	self^ = {}
}

@(private = "file")
@(require_results)
style_loader_next_load :: proc(self: ^Style_Loader) -> u64 {
	self.loads += 1
	return self.loads
}

// Takes the replies that arrived since the last call, oldest first. The
// caller owns the replies, whose contents are from the loader's allocator.
// Returns memory from `allocator`.
@(private)
@(require_results)
style_loader_take_replies :: proc(self: ^Style_Loader, allocator := context.allocator) -> []Style_Loader_Reply {
	replies := event_queue_take(&self.replies, allocator)
	return replies[:]
}

@(private)
@(require_results)
style_loader_has_replies :: proc(self: ^Style_Loader) -> bool {
	return !event_queue_is_empty(&self.replies)
}

// Sets the waker that runs, on any thread, when a reply arrives (nil removes
// it). Takes ownership of `waker`, one strong reference.
@(private)
style_loader_set_waker :: proc(self: ^Style_Loader, waker: ^Event_Queue_Waker) {
	event_queue_set_waker(&self.replies, waker)
}

// Loads the style document `json_`, parsed against `registry`, and
// cancels a URL load. The caller owns the events. Returns memory from
// `allocator`.
@(private)
@(require_results)
style_loader_load_json :: proc(
	self: ^Style_Loader,
	registry: ^mln_style.Style_Registry,
	json_: string,
	allocator := context.allocator,
) -> []Load_Event {
	events := make([dynamic]Load_Event, allocator)
	append(&events, Load_Event_Loading{})
	style_loader_set_request(self, nil)
	self.style_load = style_loader_next_load(self)
	style_loader_set_url(self, nil)
	style_loader_apply_parsed(self, style_result_from_json(registry, json_, self.allocator), &events)
	return events[:]
}

// Fetches the style document at `url`, which replaces the style when
// it arrives. The style stays meanwhile, but its document isn't loaded. The
// caller owns the events. Returns memory from `allocator`.
@(private)
@(require_results)
style_loader_load_url :: proc(self: ^Style_Loader, url: string, allocator := context.allocator) -> []Load_Event {
	// What the request's callback holds.
	Captures :: struct {
		replies: Event_Queue(Style_Loader_Reply), // Owned.
		load:    u64,
	}
	events := make([dynamic]Load_Event, allocator)
	if self.file_source == nil {
		message := strings.clone("Unable to find resource provider for style url.", allocator)
		append(&events, Load_Event_Failed{mln_style.Style_Load_Error_Load(message)})
		return events[:]
	}

	style_loader_set_last_error(self, nil)
	self.document_loaded = false
	style_loader_set_url(self, url)

	self.delivered = false
	self.failing = false
	load := style_loader_next_load(self)
	self.style_load = load
	resource := resource_style(url)
	defer resource_destroy(&resource)
	style_loader_set_request(
		self,
		file_source_ext_request(
			self.file_source,
			&resource,
			support.closure_create(
				Captures{event_queue_clone(&self.replies), load},
				proc(env: rawptr, response: Response) {
					captured := (^Captures)(env)
					event_queue_push(
						&captured.replies,
						Style_Loader_Reply_Style{load = captured.load, response = response},
					)
				},
				proc(env: ^Captures) {event_queue_destroy(&env.replies)},
				self.allocator,
			),
			self.allocator,
		),
	)
	append(&events, Load_Event_Loading{})
	return events[:]
}

// Handles a reply from the inbox for the map whose style is `style`,
// parsing a style document against its registry, and whose sources
// load through `registry`. Takes ownership of `reply`. The caller owns the
// events. Returns memory from `allocator`.
@(private)
@(require_results)
style_loader_on_reply :: proc(
	self: ^Style_Loader,
	registry: ^Registry,
	style: ^mln_style.Style,
	reply: Style_Loader_Reply,
	allocator := context.allocator,
) -> []Load_Event {
	reply := reply
	// What the arms below move out of the reply, they zero in it.
	defer style_loader_reply_destroy(&reply, self.allocator)
	events := make([dynamic]Load_Event, allocator)
	switch &r in reply {
	case Style_Loader_Reply_Style:
		style_loader_on_document_response(self, style.registry, r.load, &r.response, &events)
	case Style_Loader_Reply_Style_Parsed:
		if r.load != self.style_load || r.parsing != self.style_parsing || (self.edited && self.document_loaded) {
			return events[:]
		}
		result := r.result
		r.result = {}
		style_loader_apply_parsed(self, result, &events)
	case Style_Loader_Reply_Sprite:
		response := r.response
		r.response = {}
		style_loader_on_sprite_response(self, r.id, r.load, r.part, response, &events)
	case Style_Loader_Reply_Sprite_Parsed:
		entry := style_loader_sprite_load(self, r.id, r.load)
		if entry == nil {
			return events[:]
		}
		sprite := maybe_sprite_clone(&entry.sprite, allocator)
		if r.result.err == nil {
			entry.loaded = true
			images := r.result.value
			r.result.value = nil
			append(&events, Load_Event_Sprite_Images{sprite, images})
		} else {
			style_loader_sprite_failed(self, sprite, r.result.err, &events)
		}
	case Style_Loader_Reply_Source:
		load, response := r.load, r.response
		r.load, r.response = {}, {}
		style_loader_on_source_response(self, registry, style, load, r.fetch, response, &events)
	case Style_Loader_Reply_Source_Described:
		entry := style_loader_source_load_of(self, &r.load)
		if entry == nil || entry.describing != r.describing {
			return events[:]
		}
		if r.result.err == nil {
			entry.loaded = true
		} else {
			style_loader_set_last_error(self, r.result.err)
		}
		load, description := r.load, r.result.value
		r.load, r.result.value = {}, nil
		append(
			&events,
			Load_Event_Source_Described {
				load,
				{value = description, err = mln_style.error_clone(r.result.err, allocator)},
			},
		)
	}
	return events[:]
}

// Loads the description of each source of `style` whose load the
// loader hasn't seen, through its type in `registry`, and forgets the
// loads of the sources `style` lacks. Returns the edits that give
// sources the descriptions their types know without a fetch, for the
// map to make before it publishes `style`. The caller owns the edits, from
// `allocator` (`mln_style.edit_destroy`).
@(private)
@(require_results)
style_loader_watch_sources :: proc(
	self: ^Style_Loader,
	registry: ^Registry,
	style: ^mln_style.Style,
	allocator := context.allocator,
) -> []mln_style.Edit {
	// What a source request's callback holds.
	Captures :: struct {
		replies: Event_Queue(Style_Loader_Reply), // Owned.
		load:    Source_Load_Id, // Owned.
		fetch:   u64,
	}
	sources := style.sources
	forgotten := make([dynamic]string, context.temp_allocator)
	for id, &entry in self.sources {
		source := mln_style.source_list_get(sources, id)
		if source == nil || source.instance != entry.load.instance {
			append(&forgotten, id)
		}
	}
	for id in forgotten {
		_, entry := delete_key(&self.sources, id)
		source_load_destroy(&entry)
	}
	world := mln_style.style_world(style)
	defer mln_style.world_mapping_destroy(&world)
	edits := make([dynamic]mln_style.Edit, allocator)
	it := mln_style.source_list_iter(sources)
	for source in mln_style.source_list_iter_next(&it) {
		info := mln_style.source_info(source)
		source_type := registry_source_type(registry, info.name)
		load := Source_Load_Id {
			id       = support.shared_string_create(mln_style.source_id(source), self.allocator),
			instance = source.instance,
			load     = mln_style.erased_source_load(source.data),
		}
		defer source_load_id_destroy(&load)
		if source_type != nil && erased_source_type_describes_in_world(source_type) {
			load.world = mln_style.world_mapping_clone(&world)
		}
		if style_loader_source_load_of(self, &load) != nil {
			continue
		}
		entry := Source_Load {
			load   = source_load_id_clone(&load),
			loaded = true,
		}
		plan: Source_Loading_Load(mln_style.Erased_Description)
		if source_type != nil {
			plan = erased_source_type_plan_load(source_type, source, self.allocator)
		}
		defer source_loading_load_destroy(&plan, proc(description: ^mln_style.Erased_Description) {
				support.arc_release(description^)
				description^ = nil
			}, self.allocator)
		switch &p in plan {
		case Source_Loading_Load_Done:
		case mln_style.Erased_Description:
			description := p
			p = nil
			append(
				&edits,
				mln_style.Edit_Set_Source_Description {
					id = strings.clone(mln_style.source_id(source), allocator),
					instance = load.instance,
					load = load.load,
					description = description,
				},
			)
		case Source_Loading_Load_Describe:
			if source_type != nil {
				entry.loaded = false
				entry.describing = 1
				style_loader_describe(self, source_type, source, &world, source_load_id_clone(&load), 1, nil)
			}
		case Fetch:
			entry.loaded = false
			resource: Resource
			switch url in p {
			case Fetch_Source:
				resource = resource_source(string(url))
			case Fetch_Image:
				entry.image = true
				resource = resource_image(string(url))
			}
			defer resource_destroy(&resource)
			if self.file_source != nil {
				fetch := style_loader_next_load(self)
				entry.fetch = fetch
				entry.request = file_source_ext_request(
					self.file_source,
					&resource,
					support.closure_create(
						Captures{event_queue_clone(&self.replies), source_load_id_clone(&load), fetch},
						proc(env: rawptr, response: Response) {
							captured := (^Captures)(env)
							event_queue_push(
								&captured.replies,
								Style_Loader_Reply_Source {
									load = source_load_id_clone(&captured.load),
									fetch = captured.fetch,
									response = response,
								},
							)
						},
						proc(captured: ^Captures) {
							event_queue_destroy(&captured.replies)
							source_load_id_destroy(&captured.load)
						},
						self.allocator,
					),
					self.allocator,
				)
			}
		}
		// The key is the text of the entry's own id, so the entry it replaces
		// goes with its key.
		id := support.shared_string_text(entry.load.id)
		_, previous := delete_key(&self.sources, id)
		self.sources[id] = entry
		source_load_destroy(&previous)
	}
	return edits[:]
}

// Describes the data of a response to the description request of
// `style`'s source, on the thread pool if the source's type asks for
// it. A failed response fails the load at once. Takes ownership of `load` and
// `res`.
@(private = "file")
style_loader_on_source_response :: proc(
	self: ^Style_Loader,
	registry: ^Registry,
	style: ^mln_style.Style,
	load: Source_Load_Id,
	fetch: u64,
	res: Response,
	events: ^[dynamic]Load_Event,
) {
	load, res := load, res
	defer source_load_id_destroy(&load)
	defer response_destroy(&res)
	entry := style_loader_source_load_of(self, &load)
	if entry == nil || entry.fetch != fetch {
		return
	}
	source := mln_style.style_source(style, support.shared_string_text(load.id))
	if source == nil || source.instance != load.instance {
		return
	}
	if request_error, ok := error_streak(&entry.failing, &res); !ok {
		if request_error != nil {
			error := mln_style.error_failed(request_error.message)
			style_loader_set_last_error(self, error)
			append(events, Load_Event_Source_Described{load, {err = mln_style.error_clone(error, events.allocator)}})
			load = {}
		}
		return
	}
	if response_is_not_modified(&res) {
		return
	}
	info := mln_style.source_info(source)
	source_type := registry_source_type(registry, info.name)
	if source_type == nil {
		return
	}
	// nil for a response without data.
	data := support.arc_clone(response_data(&res))
	entry.describing += 1
	describing := entry.describing
	if entry.image {
		// What the job on the pool holds.
		Captures :: struct {
			data:      Data, // Strong; may be nil.
			describe:  Describe_Image_Job, // Owned.
			respond:   support.Task(Described(mln_style.Erased_Description)), // Owned.
			allocator: runtime.Allocator,
		}
		respond := style_loader_respond_described(self, load, describing)
		load = {}
		describe := erased_source_type_describe_image_job(source_type, source, self.allocator)
		task_group_spawn(
			&self.jobs,
			support.job_make(Captures{data, describe, respond, self.allocator}, proc(captured: ^Captures) {
					context.allocator = captured.allocator
					data, describe, respond := captured.data, captured.describe, captured.respond
					captured.data, captured.describe, captured.respond = nil, {}, {}
					describe_image(data, describe, respond)
				}, proc(captured: ^Captures) {
					support.arc_release(captured.data)
					support.task_discard(&captured.describe)
					support.task_discard(&captured.respond)
				}, self.allocator),
		)
		return
	}
	world := mln_style.style_world(style)
	defer mln_style.world_mapping_destroy(&world)
	style_loader_describe(self, source_type, source, &world, load, describing, data)
	load = {}
}

// Describes `data`, which can be nil, the `describing`th data of `source`'s
// load `load`, in the style's world square `world`, through its type: on the
// thread pool if the type asks for it. Takes ownership of `load` and of `data`,
// one strong reference.
@(private = "file")
style_loader_describe :: proc(
	self: ^Style_Loader,
	source_type: ^Erased_Source_Type,
	source: ^mln_style.Source,
	world: ^mln_style.World_Mapping,
	load: Source_Load_Id,
	describing: u64,
	data: Data,
) {
	// What the job on the pool holds.
	Captures :: struct {
		job:     Describe_Job, // Owned.
		respond: support.Task(Described(mln_style.Erased_Description)), // Owned.
	}
	respond := style_loader_respond_described(self, load, describing)
	job := erased_source_type_describe_job(source_type, source, world, data, self.allocator)
	if erased_source_type_describes_in_background(source_type) {
		task_group_spawn(&self.jobs, support.job_make(Captures{job, respond}, proc(captured: ^Captures) {
					respond := captured.respond
					captured.respond = {}
					support.task_run(&captured.job, respond)
				}, proc(captured: ^Captures) {
					support.task_discard(&captured.job)
					support.task_discard(&captured.respond)
				}, self.allocator))
	} else {
		support.task_run(&job, respond)
	}
}

@(private = "file")
style_loader_on_document_response :: proc(
	self: ^Style_Loader,
	registry: ^mln_style.Style_Registry,
	load: u64,
	res: ^Response,
	events: ^[dynamic]Load_Event,
) {
	// A later answer doesn't replace a loaded style that an edit changed.
	if load != self.style_load || (self.edited && self.document_loaded) {
		return
	}
	// An error fails the load only if no earlier response brought a
	// style.
	if request_error, ok := error_streak(&self.failing, res); !ok {
		if request_error != nil {
			message := strings.concatenate({"loading style failed: ", request_error.message}, events.allocator)
			support.log_event(.Error, LOG_TARGET_SETUP, "Loading the style failed", {"error", request_error.message})
			error := mln_style.error_failed(request_error.message)
			if !self.delivered {
				style_loader_set_last_error(self, error)
				append(events, Load_Event_Failed{mln_style.Style_Load_Error_Load(message)})
			} else {
				delete(message, events.allocator)
			}
			append(events, Load_Event_Resource_Error(mln_style.error_clone(error, events.allocator)))
		}
		return
	}
	// A response without content or not modified confirms the style an
	// earlier response brought. Without one, the load has no style, so
	// it fails.
	switch body in res.body {
	case Response_Body_No_Content, Response_Body_Not_Modified, Response_Body_Absent_Tile:
		if !self.delivered {
			text :=
				"the style request returned not modified, but no earlier response delivered the style" if response_is_not_modified(res) else "the style request returned no content"
			message := strings.concatenate({"loading style failed: ", text}, events.allocator)
			support.log_event(.Error, LOG_TARGET_SETUP, "Loading the style failed", {"error", support.Str(text)})
			error := mln_style.error_failed(text)
			style_loader_set_last_error(self, error)
			append(events, Load_Event_Failed{mln_style.Style_Load_Error_Load(message)})
			append(events, Load_Event_Resource_Error(mln_style.error_clone(error, events.allocator)))
		}
	case Response_Body_Data:
		// What the job on the pool holds.
		Captures :: struct {
			data:      Data, // Strong.
			registry:  ^mln_style.Style_Registry, // Strong.
			replies:   Event_Queue(Style_Loader_Reply), // Owned.
			load:      u64,
			parsing:   u64,
			allocator: runtime.Allocator,
		}
		self.delivered = true
		self.style_parsing += 1
		captures := Captures {
			data      = support.arc_clone(Data(body)),
			registry  = support.arc_clone(registry),
			replies   = event_queue_clone(&self.replies),
			load      = load,
			parsing   = self.style_parsing,
			allocator = self.allocator,
		}
		task_group_spawn(&self.jobs, support.job_make(captures, proc(captured: ^Captures) {
					json_ := support.string_from_utf8_lossy(captured.data.bytes[:])
					event_queue_push(
						&captured.replies,
						Style_Loader_Reply_Style_Parsed {
							load = captured.load,
							parsing = captured.parsing,
							result = style_result_from_json(captured.registry, json_, captured.allocator),
						},
					)
				}, proc(captured: ^Captures) {
					support.arc_release(captured.data)
					support.arc_release(captured.registry)
					event_queue_destroy(&captured.replies)
				}, self.allocator))
	case Resource_Error:
	}
}

// Applies the result of parsing a style document and requests its sprites.
// Takes ownership of `result`.
@(private = "file")
style_loader_apply_parsed :: proc(self: ^Style_Loader, result: Style_Result, events: ^[dynamic]Load_Event) {
	result := result
	defer style_result_destroy(&result, self.allocator)
	if error := result.err; error != nil {
		message := strings.concatenate({"Failed to parse style: ", error.message}, events.allocator)
		support.log_event(.Error, LOG_TARGET_PARSE_STYLE, "Failed to parse the style", {"error", error.message})
		// A document that fails to parse leaves a loaded style as it
		// is, its error with it.
		if !self.document_loaded {
			style_loader_set_last_error(self, error)
		}
		append(events, Load_Event_Failed{mln_style.Style_Load_Error_Parse(message)})
		append(events, Load_Event_Resource_Error(mln_style.error_clone(error, events.allocator)))
		return
	}
	parsed := &result.value.style
	// The document's sprites and sources load anew, so an error of the
	// load so far, as of a request that failed before its retry brought
	// this document, is past.
	style_loader_set_last_error(self, nil)
	self.document_loaded = true
	self.edited = false
	style_loader_clear_sprites(self)
	style_loader_clear_sprite_list(self)
	for &sprite in mln_style.style_sprites(parsed) {
		// The images of a plugin's collection load when a layer uses them.
		if _, is_sheet := sprite.source.(string); is_sheet {
			append(&self.sprite_list, mln_style.sprite_clone(&sprite, self.allocator))
		}
	}
	sprite_events := make([dynamic]Load_Event, events.allocator)
	defer delete(sprite_events)
	if self.file_source == nil {
		append(&self.sprites, sprite_load_make(nil, 0, self.allocator))
		style_loader_sprite_failed(
			self,
			nil,
			mln_style.error_failed("Unable to find resource provider for sprite url."),
			&sprite_events,
		)
	} else if len(self.sprite_list) == 0 {
		// A style without a sprite loads as one with an empty sprite.
		entry := sprite_load_make(nil, 0, self.allocator)
		entry.loaded = true
		append(&self.sprites, entry)
		append(&sprite_events, Load_Event_Sprite_Images{nil, make([dynamic]^mln_style.Style_Image, events.allocator)})
	} else {
		for &sprite in self.sprite_list {
			style_loader_request_sprite(self, mln_style.sprite_clone(&sprite, self.allocator), &sprite_events)
		}
	}
	// The map publishes the parsed style once it knows where its sprites
	// stand.
	style_faces := parsed.font_faces
	font_faces := style_font_faces(
		&style_faces.font_faces if style_faces != nil else nil,
		&self.fallback_font_faces.font_faces if self.fallback_font_faces != nil else nil,
		self.allocator,
	)
	append(events, Load_Event_Parsed{result.value, font_faces})
	result.value = nil
	append(events, ..sprite_events[:])
	append(events, Load_Event_Loaded{})
}

// Requests `sprite`'s index and image, replacing an earlier load of it. Takes
// ownership of `sprite`, whose strings are from the loader's allocator.
@(private = "file")
style_loader_request_sprite :: proc(self: ^Style_Loader, sprite: mln_style.Sprite, events: ^[dynamic]Load_Event) {
	// What a request's callback holds.
	Captures :: struct {
		replies:   Event_Queue(Style_Loader_Reply), // Owned.
		id:        string, // Owned.
		load:      u64,
		part:      Sprite_Part,
		allocator: runtime.Allocator,
	}
	// Takes ownership of `resource`.
	request :: proc(self: ^Style_Loader, id: string, load: u64, part: Sprite_Part, resource: Resource) -> Request {
		resource := resource
		defer resource_destroy(&resource)
		captures := Captures {
			replies   = event_queue_clone(&self.replies),
			id        = strings.clone(id, self.allocator),
			load      = load,
			part      = part,
			allocator = self.allocator,
		}
		callback := support.closure_create(captures, proc(env: rawptr, response: Response) {
				captured := (^Captures)(env)
				event_queue_push(
					&captured.replies,
					Style_Loader_Reply_Sprite {
						id = strings.clone(captured.id, captured.allocator),
						load = captured.load,
						part = captured.part,
						response = response,
					},
				)
			}, proc(captured: ^Captures) {
				event_queue_destroy(&captured.replies)
				delete(captured.id, captured.allocator)
			}, self.allocator)
		return file_source_ext_request(self.file_source, &resource, callback, self.allocator)
	}

	sprite := sprite
	sheet_url, is_sheet := sprite.source.(string)
	if self.file_source == nil || !is_sheet {
		mln_style.sprite_destroy(&sprite, self.allocator)
		return
	}
	append(events, Load_Event_Sprite_Requested{mln_style.sprite_clone(&sprite, events.allocator)})

	load := style_loader_next_load(self)
	entry := sprite_load_make(sprite, load, self.allocator)
	append(&entry.requests, request(self, sprite.id, load, .Json, resource_sprite_json(sheet_url, self.pixel_ratio)))
	append(&entry.requests, request(self, sprite.id, load, .Image, resource_sprite_image(sheet_url, self.pixel_ratio)))
	for &other in self.sprites {
		if sprite_load_id(&other) == sprite_load_id(&entry) {
			// This cancels the earlier load's requests.
			sprite_load_destroy(&other, self.allocator)
			other = entry
			return
		}
	}
	append(&self.sprites, entry)
}

// The load `load` of the sprite `id`, or nil. Borrowed: valid until the
// loader's sprites change.
@(private = "file")
@(require_results)
style_loader_sprite_load :: proc(self: ^Style_Loader, id: string, load: u64) -> ^Sprite_Load {
	for &entry in self.sprites {
		if sprite_load_id(&entry) == id && entry.load == load {
			return &entry
		}
	}
	return nil
}

// Takes ownership of `res`.
@(private = "file")
style_loader_on_sprite_response :: proc(
	self: ^Style_Loader,
	id: string,
	load: u64,
	part: Sprite_Part,
	res: Response,
	events: ^[dynamic]Load_Event,
) {
	res := res
	defer response_destroy(&res)
	entry := style_loader_sprite_load(self, id, load)
	if entry == nil {
		return
	}
	if error, ok := error_streak(&entry.failing[part], &res); !ok {
		if error != nil {
			sprite := maybe_sprite_clone(&entry.sprite, events.allocator)
			style_loader_sprite_failed(self, sprite, mln_style.error_failed(error.message), events)
		}
		return
	}
	if response_is_not_modified(&res) {
		return
	}
	// Only parse again for new data.
	value: Data
	switch body in res.body {
	case Response_Body_Data:
		value = support.arc_clone(Data(body))
	case Response_Body_No_Content:
		value = mln_wire.shared_bytes_create(make([dynamic]u8, self.allocator), self.allocator)
	case Response_Body_Absent_Tile, Response_Body_Not_Modified, Resource_Error:
	}
	previous: Data
	switch part {
	case .Json:
		previous, entry.json = entry.json, value
	case .Image:
		previous, entry.image = entry.image, value
	}
	support.arc_release(previous)
	if entry.image == nil || entry.json == nil {
		return
	}

	// Where the job answers.
	Respond :: struct {
		replies:   Event_Queue(Style_Loader_Reply), // Owned.
		id:        string, // Owned.
		load:      u64,
		allocator: runtime.Allocator,
	}
	// What the job on the pool holds.
	Captures :: struct {
		job_id:    string, // Owned.
		image:     Data, // Strong.
		json_:     Data, // Strong.
		respond:   support.Task(Style_Images_Result), // Owned.
		allocator: runtime.Allocator,
	}
	respond := support.task_make(
		Respond{event_queue_clone(&self.replies), strings.clone(id, self.allocator), load, self.allocator},
		proc(captured: ^Respond, result: Style_Images_Result) {
			id := captured.id
			captured.id = ""
			event_queue_push(
				&captured.replies,
				Style_Loader_Reply_Sprite_Parsed{id = id, load = captured.load, result = result},
			)
		},
		proc(captured: ^Respond) {
			event_queue_destroy(&captured.replies)
			delete(captured.id, captured.allocator)
		},
		self.allocator,
	)
	// The image decodes through the decoder, which may answer after
	// the job returns (the browser's).
	captures := Captures {
		job_id    = strings.clone(id, self.allocator),
		image     = support.arc_clone(entry.image),
		json_     = support.arc_clone(entry.json),
		respond   = respond,
		allocator = self.allocator,
	}
	task_group_spawn(&self.jobs, support.job_make(captures, proc(captured: ^Captures) {
				moved := captured^
				captured^ = {}
				load_sprite(moved.job_id, moved.image, moved.json_, moved.respond, moved.allocator)
			}, proc(captured: ^Captures) {
				delete(captured.job_id, captured.allocator)
				support.arc_release(captured.image)
				support.arc_release(captured.json_)
				support.task_discard(&captured.respond)
			}, self.allocator))
}

// Records that `sprite` failed with `error`, which counts as loaded
// for a sprite the document names. Takes ownership of `sprite`; copies
// `error`.
@(private = "file")
style_loader_sprite_failed :: proc(
	self: ^Style_Loader,
	sprite: Maybe(mln_style.Sprite),
	error: mln_style.Error,
	events: ^[dynamic]Load_Event,
) {
	sprite := sprite
	style_loader_set_last_error(self, error)
	support.log_event(.Error, LOG_TARGET_STYLE, "Failed to load the sprite", {"error", error.message})
	named, ok := &sprite.?
	id := named.id if ok else DEFAULT_SPRITE
	for &entry in self.sprites {
		if sprite_load_id(&entry) == id {
			entry.loaded = ok
			break
		}
	}
	append(events, Load_Event_Resource_Error(mln_style.error_clone(error, events.allocator)))
	append(events, Load_Event_Sprite_Failed{sprite, mln_style.error_clone(error, events.allocator)})
}

// Sets the pixel ratio that sprites load for. Where that picks the
// sprites' other resolution, the loader loads them again; the style
// keeps its images until the new ones arrive. The caller owns the events.
// Returns memory from `allocator`.
@(private)
@(require_results)
style_loader_set_pixel_ratio :: proc(
	self: ^Style_Loader,
	pixel_ratio: f32,
	allocator := context.allocator,
) -> []Load_Event {
	before := resource_sprite_json("", self.pixel_ratio)
	defer resource_destroy(&before)
	self.pixel_ratio = pixel_ratio
	events := make([dynamic]Load_Event, allocator)
	after := resource_sprite_json("", pixel_ratio)
	defer resource_destroy(&after)
	if after.url == before.url {
		return events[:]
	}
	for &sprite in self.sprite_list {
		style_loader_request_sprite(self, mln_style.sprite_clone(&sprite, self.allocator), &events)
	}
	return events[:]
}

// Sets the font faces that every font stack falls back to after the style's
// own, for the documents that parse from now on. Takes ownership of `faces`,
// one strong reference or nil.
@(private)
style_loader_set_fallback_font_faces :: proc(self: ^Style_Loader, faces: ^Shared_Font_Faces) {
	previous := self.fallback_font_faces
	self.fallback_font_faces = faces
	support.arc_release(previous)
}

// Whether every sprite of the parsed document loaded or failed for
// good. False before a document parsed.
@(private)
@(require_results)
style_loader_sprites_loaded :: proc(self: ^Style_Loader) -> bool {
	for entry in self.sprites {
		if !entry.loaded {
			return false
		}
	}
	return len(self.sprites) != 0
}

// Whether each source of `style` loaded its description, or has none to
// load.
@(private)
@(require_results)
style_loader_sources_loaded :: proc(self: ^Style_Loader, style: ^mln_style.Style) -> bool {
	it := mln_style.source_list_iter(style.sources)
	for source in mln_style.source_list_iter_next(&it) {
		if !style_loader_source_loaded(self, mln_style.source_id(source)) {
			return false
		}
	}
	return true
}

// Whether the source `id` loaded its description, or has none to load.
@(private)
@(require_results)
style_loader_source_loaded :: proc(self: ^Style_Loader, id: string) -> bool {
	entry := &self.sources[id]
	return entry != nil && entry.loaded
}

// Whether a URL's style document is requested, which its answer may
// yet load.
@(private)
@(require_results)
style_loader_document_requested :: proc(self: ^Style_Loader) -> bool {
	return self.request != nil
}

// Records that an edit changed the style since its document parsed.
@(private)
style_loader_edited :: proc(self: ^Style_Loader) {
	self.edited = true
}

when ODIN_TEST {
	// Queues `response` as a later answer to the style document's request,
	// as a file source that revalidates the style answers again. Takes
	// ownership of `response`.
	@(private)
	style_loader_push_style_response :: proc(self: ^Style_Loader, response: Response) {
		event_queue_push(&self.replies, Style_Loader_Reply_Style{load = self.style_load, response = response})
	}

	// Queues `reply` into the loader's inbox. Takes ownership of `reply`.
	@(private)
	style_loader_push_reply :: proc(self: ^Style_Loader, reply: Style_Loader_Reply) {
		event_queue_push(&self.replies, reply)
	}

	// Waits for every background job of the loader to finish.
	@(private)
	style_loader_wait_jobs :: proc(self: ^Style_Loader) {
		// The wait fails only on a task of the pool, which would wait for
		// itself.
		waited := task_group_wait(&self.jobs)
		assert(waited, "a task group was waited on from a task of its pool")
	}
}

// Follows a request's streak of errors in `failing`, so that each streak
// reports once: `ok` is false when `res` is an error, and `error` is that
// error only for the first of a streak, else nil. Borrowed: valid while `res`
// lives.
@(private = "file")
error_streak :: proc(failing: ^bool, res: ^Response) -> (error: Resource_Error, ok: bool) {
	error = response_error_ref(res)
	if error == nil {
		failing^ = false
		return nil, true
	}
	was_failing := failing^
	failing^ = true
	return nil if was_failing else error, false
}

// Decodes `data`, an image source's fetched image, and describes the image with
// `describe`, answering through `respond`: at once or, where the platform
// decodes images asynchronously (the browser), later. Takes ownership of
// `data`, one strong reference, `describe` and `respond`, and runs or discards
// both tasks once. Without data (nil), it answers with an error.
@(private = "file")
describe_image :: proc(
	data: Data,
	describe: Describe_Image_Job,
	respond: support.Task(Described(mln_style.Erased_Description)),
) {
	// Where the decoder answers.
	Captures :: struct {
		describe: Describe_Image_Job, // Owned.
		respond:  support.Task(Described(mln_style.Erased_Description)), // Owned.
	}
	describe, respond := describe, respond
	if data == nil {
		support.task_run(
			&respond,
			Described(mln_style.Erased_Description){err = mln_style.error_failed("unexpectedly empty image url")},
		)
		support.task_discard(&describe)
		return
	}
	decode_source(
		data.bytes[:],
		support.task_make(Captures{describe, respond}, proc(captured: ^Captures, result: Decode_Result) {
				if result.err != nil {
					support.task_discard(&captured.describe)
					support.task_run(
						&captured.respond,
						Described(mln_style.Erased_Description){err = mln_style.error_failed(result.err.message)},
					)
					return
				}
				call := Describe_Image_Job_Call {
					image = result.value,
				}
				support.task_run(&captured.describe, &call)
				support.task_run(&captured.respond, call.described)
			}, proc(captured: ^Captures) {
				support.task_discard(&captured.describe)
				support.task_discard(&captured.respond)
			}),
	)
	support.arc_release(data)
}

// The id a style without a sprite loads under.
@(private = "file")
DEFAULT_SPRITE :: "default"

// Takes ownership of `sprite`. Returns memory from `allocator`, which
// `sprite`'s strings are from; free it with `sprite_load_destroy`.
@(private = "file")
@(require_results)
sprite_load_make :: proc(sprite: Maybe(mln_style.Sprite), load: u64, allocator := context.allocator) -> Sprite_Load {
	return {sprite = sprite, load = load, requests = make([dynamic]Request, allocator)}
}

// Borrowed: valid while `self` lives.
@(private = "file")
@(require_results)
sprite_load_id :: proc(self: ^Sprite_Load) -> string {
	sprite, ok := &self.sprite.?
	return sprite.id if ok else DEFAULT_SPRITE
}

// Parses the style document `json_` against `registry`. Returns memory from
// `allocator`; free it with `style_result_destroy`.
@(private = "file")
@(require_results)
style_result_from_json :: proc(
	registry: ^mln_style.Style_Registry,
	json_: string,
	allocator: runtime.Allocator,
) -> Style_Result {
	style, err := mln_style.style_from_json(registry, json_, allocator)
	if err != nil {
		return {err = mln_style.error_clone(err, allocator)}
	}
	return {value = mln_style.shared_style_create(style, allocator)}
}

// The error came from `allocator`.
@(private = "file")
style_result_destroy :: proc(self: ^Style_Result, allocator: runtime.Allocator) {
	support.arc_release(self.value)
	mln_style.error_destroy(&self.err, allocator)
	self^ = {}
}

// For a `Described` that owns its error, which came from `allocator`.
@(private = "file")
described_destroy :: proc(self: ^Described(mln_style.Erased_Description), allocator: runtime.Allocator) {
	support.arc_release(self.value.? or_else nil)
	mln_style.error_destroy(&self.err, allocator)
	self^ = {}
}

// Keeps a copy of `error`, or none for nil.
@(private = "file")
style_loader_set_last_error :: proc(self: ^Style_Loader, error: mln_style.Error) {
	mln_style.error_destroy(&self.last_error, self.allocator)
	self.last_error = mln_style.error_clone(error, self.allocator)
}

// Keeps a copy of `url`.
@(private = "file")
style_loader_set_url :: proc(self: ^Style_Loader, url: Maybe(string)) {
	if previous, ok := self.url.?; ok {
		delete(previous, self.allocator)
	}
	self.url = nil
	if text, ok := url.?; ok {
		self.url = strings.clone(text, self.allocator)
	}
}

// Cancels the request before it. Takes ownership of `request`.
@(private = "file")
style_loader_set_request :: proc(self: ^Style_Loader, request: Maybe(Request)) {
	previous := self.request
	self.request = request
	if old, ok := &previous.?; ok {
		request_destroy(old)
	}
}

// Cancels the sprites' requests.
@(private = "file")
style_loader_clear_sprites :: proc(self: ^Style_Loader) {
	support.destroy_all(self.sprites[:], sprite_load_destroy, self.allocator)
	clear(&self.sprites)
}

// Forgets the parsed document's sprites, keeping the list's memory.
@(private = "file")
style_loader_clear_sprite_list :: proc(self: ^Style_Loader) {
	support.destroy_all(self.sprite_list[:], mln_style.sprite_destroy, self.allocator)
	clear(&self.sprite_list)
}

// Where `load` stands, or nil once another load replaced it. Borrowed: valid
// until the loader's sources change.
@(private = "file")
@(require_results)
style_loader_source_load_of :: proc(self: ^Style_Loader, load: ^Source_Load_Id) -> ^Source_Load {
	entry := &self.sources[support.shared_string_text(load.id)]
	return entry if entry != nil && source_load_id_equal(&entry.load, load) else nil
}

// Where a job hands what it described. Takes ownership of `load`.
@(private = "file")
@(require_results)
style_loader_respond_described :: proc(
	self: ^Style_Loader,
	load: Source_Load_Id,
	describing: u64,
) -> support.Task(Described(mln_style.Erased_Description)) {
	Captures :: struct {
		replies:    Event_Queue(Style_Loader_Reply), // Owned.
		load:       Source_Load_Id, // Owned.
		describing: u64,
		allocator:  runtime.Allocator,
	}
	return support.task_make(
		Captures{event_queue_clone(&self.replies), load, describing, self.allocator},
		proc(captured: ^Captures, result: Described(mln_style.Erased_Description)) {
			moved := captured.load
			captured.load = {}
			event_queue_push(
				&captured.replies,
				Style_Loader_Reply_Source_Described {
					load = moved,
					describing = captured.describing,
					result = {value = result.value, err = mln_style.error_clone(result.err, captured.allocator)},
				},
			)
		},
		proc(captured: ^Captures) {
			event_queue_destroy(&captured.replies)
			source_load_id_destroy(&captured.load)
		},
		self.allocator,
	)
}
