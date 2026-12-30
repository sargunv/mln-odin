package mln_examples_common

// The desktop and browser hosts render the same `App_Snapshot` and send
// edits to `App`. Each demo owns its controls, state and map behavior.

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

@(private = "file")
LOG_TARGET :: "mln_example::app"

// A style requested by the app. Hosts pass it to `app_load_style` in
// order with other requests, including changes to the projection.
Style_Load :: union #no_nil {
	Style_Load_Current,
	Style_Load_Catalog,
	Style_Load_Demo,
}

// The style of `App.style`.
Style_Load_Current :: struct {}

// The style of this name from `examples/styles.json` (e.g. `"liberty-3d"`). A constant.
Style_Load_Catalog :: distinct string

// A demo's own document.
Style_Load_Demo :: struct {
	json: string, // Owned.
	dark: bool,
}

// Whether a demo's own style is dark; not ok for a style of the catalog.
@(require_results)
style_load_demo_dark :: proc(self: ^Style_Load) -> (dark: bool, ok: bool) {
	demo := self.(Style_Load_Demo) or_return
	return demo.dark, true
}

// Host-level side effects emitted by the `app_*` procs.
//
// It holds no allocator: `host_request_destroy` takes that of what it owns. Each
// request of a list comes from the list's allocator.
Host_Request :: union #no_nil {
	Host_Request_Load_Style,
	Host_Request_Set_Projection,
	Host_Request_Set_Globe_Trackball,
	Host_Request_Set_Center_Anchored_Zoom,
	Host_Request_Sync_Opening_Hours_Clock,
	Host_Request_Fetch_Json,
}

// Load this style, with `app_load_style`.
Host_Request_Load_Style :: struct {
	load: Style_Load, // Owned.
}

// Override the map projection (nil reverts to the style's own). The name is a
// constant.
Host_Request_Set_Projection :: struct {
	name: Maybe(string),
}

// Emitted when globe trackball panning toggles (`false` = turntable, `true` = trackball)
// so hosts that mirror free-bearing state externally can stay in sync.
Host_Request_Set_Globe_Trackball :: distinct bool

// Toggle center-anchored zoom/rotation gestures (used while following a live puck).
Host_Request_Set_Center_Anchored_Zoom :: distinct bool

// Sync `Opening_Hours_Clock` to this Unix time across map + tile workers and
// invalidate `org.maplibre.mlnrs.plugin.is-open-now`.
Host_Request_Sync_Opening_Hours_Clock :: distinct i64

// Fetch a JSON document over HTTP(S) and feed the response back to `app_on_fetch_result`.
Host_Request_Fetch_Json :: struct {
	request_id: u64,
	url:        string, // Owned.
}

// Frees what `self` owns, which came from `allocator`.
host_request_destroy :: proc(self: ^Host_Request, allocator := context.allocator) {
	#partial switch v in self {
	case Host_Request_Load_Style:
		if demo, ok := v.load.(Style_Load_Demo); ok {
			delete(demo.json, allocator)
		}
	case Host_Request_Fetch_Json:
		delete(v.url, allocator)
	}
	self^ = {}
}

// Frees the list and each request, which came from the list's allocator.
host_requests_destroy :: proc(self: ^[dynamic]Host_Request) {
	support.destroy_all(self[:], host_request_destroy, self.allocator)
	delete(self^)
	self^ = {}
}

@(private)
Scene_State :: struct {
	popup:          Maybe(Map_Popup), // Owned.
	// A style was asked for and hasn't loaded.
	loading:        bool,
	// Where the camera goes once the style has loaded.
	pending_camera: Maybe(mln_engine.Camera_Update),
	// Next request ID allocated by `scene_fetch_json`.
	next_fetch_id:  u64,
}

// Access to the map and host requests during one interaction.
//
// Stack-built for one call of a hook: every pointer is Borrowed: valid until
// that call returns.
@(private)
Scene :: struct {
	map_:    ^mln_engine.Map `debug:"map"`,
	// What a request owns comes from this list's allocator.
	effects: ^[dynamic]Host_Request,
	state:   ^Scene_State,
}

// Takes ownership of `effect`, whose memory comes from `self.effects.allocator`.
@(private)
scene_emit :: proc(self: ^Scene, effect: Host_Request) {
	if _, ok := effect.(Host_Request_Load_Style); ok {
		self.state.loading = true
	}
	append(self.effects, effect)
}

// Copies `json_`.
@(private)
scene_load_json :: proc(self: ^Scene, json_: string, dark: bool) {
	demo := Style_Load_Demo{strings.clone(json_, self.effects.allocator), dark}
	scene_emit(self, Host_Request_Load_Style{demo})
}

// `key` is a constant.
@(private)
scene_load_catalog :: proc(self: ^Scene, key: string) {
	scene_emit(self, Host_Request_Load_Style{Style_Load_Catalog(key)})
}

// Copies `url`.
@(private)
scene_fetch_json :: proc(self: ^Scene, url: string) -> u64 {
	request_id := self.state.next_fetch_id
	self.state.next_fetch_id += 1
	append(self.effects, Host_Request_Fetch_Json{request_id, strings.clone(url, self.effects.allocator)})
	return request_id
}

// The URL of the file `path` in the showcases' asset directory, in temp memory.
@(private, require_results)
scene_asset_url :: proc(self: ^Scene, path: string) -> string {
	return strings.concatenate({"asset://", path}, context.temp_allocator)
}

// Moves the camera, once the style that is loading has loaded.
@(private)
scene_camera :: proc(self: ^Scene, update: mln_engine.Camera_Update) {
	if self.state.loading {
		self.state.pending_camera = update
	} else {
		update := update
		mln_engine.map_update_camera(self.map_, &update)
	}
}

@(private)
scene_top_down :: proc(self: ^Scene, lat, lon, zoom: f64) {
	if center, err := mln_style.lat_lng_make(lat, lon); err == nil {
		scene_camera(self, {camera = {center = center, zoom = zoom, pitch = 0.0, bearing = 0.0}})
	}
}

@(private)
scene_ease_to :: proc(self: ^Scene, lat, lon, zoom, pitch, bearing: f64) {
	if center, err := mln_style.lat_lng_make(lat, lon); err == nil {
		scene_camera(
			self,
			{
				camera = {center = center, zoom = zoom, pitch = pitch, bearing = bearing, roll = 0.0},
				mode = .Ease,
				animation = mln_engine.Animation_Options{duration = 800 * time.Millisecond},
			},
		)
	}
}

// Takes ownership of `popup`, and frees the popup it replaces.
@(private)
scene_set_popup :: proc(self: ^Scene, popup: Maybe(Map_Popup)) {
	popup_clear(&self.state.popup)
	self.state.popup = popup
}

@(private)
scene_add_source_json :: proc(self: ^Scene, id, json_: string) {
	log_err(mln_engine.map_add_style_source_json(self.map_, id, json_))
}

@(private)
scene_remove_source :: proc(self: ^Scene, id: string) {
	log_err(mln_engine.map_remove_style_source(self.map_, id))
}

@(private)
scene_add_layer_json :: proc(self: ^Scene, json_: string, before: Maybe(string)) {
	log_err(mln_engine.map_add_style_layer_json(self.map_, json_, before))
}

@(private)
scene_add_layer_json_before_first :: proc(self: ^Scene, json_: string, candidates: []string) {
	edit, err := mln_engine.map_edit_loaded_style(self.map_)
	if err == nil {
		err = mln_style.style_add_layer_json(edit.style, json_, first_layer_of(edit.style, candidates))
	}
	log_err(err)
}

@(private)
scene_add_layer_json_before_labels :: proc(self: ^Scene, json_: string, candidates: []string) {
	edit, err := mln_engine.map_edit_loaded_style(self.map_)
	if err != nil {
		log_err(err)
		return
	}
	style := edit.style
	before := first_layer_of(style, candidates)
	if before == nil {
		layers := mln_style.style_layers(style)
		for layer in mln_style.style_layers_next(&layers) {
			if mln_style.layer_info(layer).name == "symbol" {
				// A copy: adding the layer moves the style's own.
				before = strings.clone(mln_style.layer_id(layer), context.temp_allocator)
				break
			}
		}
	}
	log_err(mln_style.style_add_layer_json(style, json_, before))
}

// The first of `candidates` that `style` has a layer of.
@(private = "file")
first_layer_of :: proc(style: ^mln_style.Style, candidates: []string) -> Maybe(string) {
	for id in candidates {
		if mln_style.style_layer(style, id) != nil {
			return id
		}
	}
	return nil
}

@(private)
scene_remove_layer :: proc(self: ^Scene, id: string) {
	log_err(mln_engine.map_remove_style_layer(self.map_, id))
}

@(private)
scene_set_layer_property :: proc(self: ^Scene, layer_id, property, value_json: string) {
	log_err(mln_engine.map_set_style_layer_property(self.map_, layer_id, property, value_json))
}

// Edits the loaded style with `edit`, which gets `data`.
@(private)
scene_edit_style :: proc(self: ^Scene, data: $T, edit: proc(style: ^mln_style.Style, data: T) -> mln_style.Error) {
	loaded, err := mln_engine.map_edit_loaded_style(self.map_)
	if err == nil {
		err = edit(loaded.style, data)
	}
	log_err(err)
}

@(private)
scene_set_root_property :: proc(self: ^Scene, property, value_json: string) {
	log_err(mln_engine.map_set_style_root_property(self.map_, property, value_json))
}

// Takes ownership of `image`.
@(private)
scene_set_style_image :: proc(self: ^Scene, image: mln_style.Style_Image) {
	log_err(mln_engine.map_set_style_image(self.map_, image))
}

@(private)
scene_remove_style_image :: proc(self: ^Scene, id: string) {
	log_err(mln_engine.map_remove_style_image(self.map_, id))
}

@(private)
scene_video_play :: proc(self: ^Scene, source_id: string) {
	player, err := mln_engine.map_video_player(self.map_, source_id)
	if err == nil {
		mln_engine.video_player_play(player)
	} else {
		log_err(err)
	}
}

@(private)
scene_video_pause :: proc(self: ^Scene, source_id: string) {
	player, err := mln_engine.map_video_player(self.map_, source_id)
	if err == nil {
		mln_engine.video_player_pause(player)
	} else {
		log_err(err)
	}
}

@(private)
scene_video_seek :: proc(self: ^Scene, source_id: string, position: time.Duration) {
	player, err := mln_engine.map_video_player(self.map_, source_id)
	if err == nil {
		mln_engine.video_player_seek(player, position)
	} else {
		log_err(err)
	}
}

// The generation and the time in seconds of the newest frame of the video
// source `source_id`; not ok when it has none with a time.
@(private, require_results)
scene_video_frame_time :: proc(self: ^Scene, source_id: string) -> (generation: u64, time_: f64, ok: bool) {
	newest := newest_video_frame(self.map_, source_id) or_return
	defer mln_engine.newest_destroy(&newest)
	seconds := newest.frame.time.? or_return
	// Not finite, or before the start.
	if !support.is_finite(seconds) || seconds < 0 {
		return
	}
	return newest.generation, seconds, true
}

@(private, require_results)
scene_video_frame_generation :: proc(self: ^Scene, source_id: string) -> u64 {
	newest, ok := newest_video_frame(self.map_, source_id)
	if !ok {
		return 0
	}
	defer mln_engine.newest_destroy(&newest)
	return newest.generation
}

// The newest frame of the video source `source_id`, if it has one. Free it
// with `mln_engine.newest_destroy`.
@(private = "file")
newest_video_frame :: proc(map_: ^mln_engine.Map, source_id: string) -> (newest: mln_engine.Newest, ok: bool) {
	source := mln_engine.map_source(map_, source_id)
	if source == nil {
		return {}, false
	}
	description := mln_style.erased_source_description(source.data)
	video := support.arc_erased_get(description, mln_engine.Video) or_return
	return mln_engine.frame_slot_newest(video.frames)
}

@(private, require_results)
scene_bearing_for_heading_at :: proc(
	self: ^Scene,
	lat_lng: ^mln_style.Lat_Lng,
	heading_deg: f64,
) -> (
	bearing: f64,
	ok: bool,
) {
	converter := mln_engine.map_view_converter(self.map_, context.temp_allocator)
	defer mln_engine.view_converter_destroy(&converter)
	return mln_engine.view_converter_bearing_for_heading_at(&converter, lat_lng, heading_deg)
}

// Logs the error of a map command that was rejected; nil is success.
@(private)
log_err :: proc(err: mln_style.Error) {
	if err != nil {
		support.log_event(.Debug, LOG_TARGET, "map command rejected", {"error", err.message})
	}
}

// The style a demo shows its scene over.
//
// Catalog demos can follow a different style picked by the user.
// Standalone demos supply their own document for the duration of the visit.
Base :: union #no_nil {
	Base_Current,
	Base_Catalog,
	Base_Standalone,
}

// Whatever style is shown.
Base_Current :: struct {}

// The style of this name from `examples/styles.json`. A constant.
Base_Catalog :: distinct string

Base_Standalone :: struct {}

// One self-contained interactive showcase, for one visit.
//
// An implementation embeds it as its first field, `demo`, and is made with
// `demo_create`. `demo_destroy` frees an owned `^Demo`, with the implementation's
// block.
@(private)
Demo :: struct {
	vtable:    ^Demo_VTable,
	// What the block is from, and what the implementation owns.
	allocator: runtime.Allocator,
}

// Moves `implementation` into a block from `allocator`, the one that what it owns
// is from; free it with `demo_destroy`.
@(private, require_results)
demo_create :: proc(implementation: $T, vtable: ^Demo_VTable, allocator: runtime.Allocator) -> ^Demo {
	#assert(offset_of(T, demo) == 0)
	block := new_clone(implementation, allocator)
	block.demo = {vtable, allocator}
	return &block.demo
}

// The procs `demo_*` call these and document them. A nil slot does nothing and
// returns false. `ui` is never nil.
@(private)
Demo_VTable :: struct {
	ui:               proc(self: ^Demo, ui: ^Ui),
	open:             proc(self: ^Demo, cx: ^Scene),
	setup:            proc(self: ^Demo, cx: ^Scene),
	close:            proc(self: ^Demo, cx: ^Scene),
	on_tap:           proc(self: ^Demo, tap: Tap_Event, cx: ^Scene),
	popup:            proc(
		self: ^Demo,
		tap: Tap_Event,
		hit: ^Query_Hit,
		allocator: runtime.Allocator,
	) -> (
		popup: Map_Popup,
		ok: bool,
	),
	on_fetch_result:  proc(self: ^Demo, request_id: u64, body: string, err: Maybe(string), cx: ^Scene) -> bool,
	needs_tick:       proc(self: ^Demo) -> bool,
	tick:             proc(self: ^Demo, dt_ms: f64, cx: ^Scene) -> bool,
	on_camera_change: proc(self: ^Demo, change: mln_engine.Camera_Change, cx: ^Scene) -> bool,
	// Frees what the implementation owns, but not its block.
	destroy:          proc(self: ^Demo),
	// The layers whose features a tap picks for `popup`.
	pick_layers:      []string,
	// Whether the controls show the live camera.
	tracks_camera:    bool,
}

// Describes the demo's controls, or answers the edit of one of them.
@(private)
demo_ui :: proc(self: ^Demo, ui: ^Ui) {
	self.vtable.ui(self, ui)
}

// Once per visit. Camera commands wait for the requested style.
@(private)
demo_open :: proc(self: ^Demo, cx: ^Scene) {
	if self.vtable.open != nil {
		self.vtable.open(self, cx)
	}
}

// Once for each base style, after terrain and projection have been applied.
@(private)
demo_setup :: proc(self: ^Demo, cx: ^Scene) {
	if self.vtable.setup != nil {
		self.vtable.setup(self, cx)
	}
}

// Called when switching away from this showcase.
@(private)
demo_close :: proc(self: ^Demo, cx: ^Scene) {
	if self.vtable.close != nil {
		self.vtable.close(self, cx)
	}
}

// Called when the user taps the map.
@(private)
demo_on_tap :: proc(self: ^Demo, tap: Tap_Event, cx: ^Scene) {
	if self.vtable.on_tap != nil {
		self.vtable.on_tap(self, tap, cx)
	}
}

// The popup of `hit`, a feature of one of the `pick_layers`; not ok for none.
// Returns memory from `allocator`; free it with `map_popup_destroy`.
@(private, require_results)
demo_popup :: proc(
	self: ^Demo,
	tap: Tap_Event,
	hit: ^Query_Hit,
	allocator := context.allocator,
) -> (
	popup: Map_Popup,
	ok: bool,
) {
	if self.vtable.popup == nil {
		return {}, false
	}
	return self.vtable.popup(self, tap, hit, allocator)
}

// Called when a `Host_Request_Fetch_Json` initiated by this showcase finishes:
// with the response's `body`, or, when `err` is not nil, with why it failed.
// Both are borrowed for the call. Returns `true` if UI controls changed.
@(private)
demo_on_fetch_result :: proc(self: ^Demo, request_id: u64, body: string, err: Maybe(string), cx: ^Scene) -> bool {
	return self.vtable.on_fetch_result != nil && self.vtable.on_fetch_result(self, request_id, body, err, cx)
}

// Returns true while this showcase wants periodic `demo_tick` calls.
@(private, require_results)
demo_needs_tick :: proc(self: ^Demo) -> bool {
	return self.vtable.needs_tick != nil && self.vtable.needs_tick(self)
}

// Periodic update for animated showcases. Returns `true` if UI controls changed.
@(private)
demo_tick :: proc(self: ^Demo, dt_ms: f64, cx: ^Scene) -> bool {
	return self.vtable.tick != nil && self.vtable.tick(self, dt_ms, cx)
}

// Called when the map reports a camera change (e.g. a user pan gesture).
// Returns `true` if UI controls changed.
@(private)
demo_on_camera_change :: proc(self: ^Demo, change: mln_engine.Camera_Change, cx: ^Scene) -> bool {
	return self.vtable.on_camera_change != nil && self.vtable.on_camera_change(self, change, cx)
}

// Frees the implementation and its block. Nil is allowed.
@(private)
demo_destroy :: proc(self: ^Demo) {
	if self == nil {
		return
	}
	allocator := self.allocator
	if self.vtable.destroy != nil {
		self.vtable.destroy(self)
	}
	free(self, allocator)
}

// A showcase of the gallery.
@(private)
Entry :: struct {
	info:   Demo_Info,
	// The showcase as a visit starts it, from `allocator`; free it with
	// `demo_destroy`.
	create: proc(allocator: runtime.Allocator) -> ^Demo,
}

@(private)
Visit :: struct {
	info: Demo_Info,
	demo: ^Demo, // Owned.
}

// Shared application state for the native and browser hosts.
//
// Make it with `app_make` or `app_with_style`, never from the zero value, and
// free it with `app_destroy`. Hosts read `style` and `revision`; the rest is the
// app's. The procs that report side effects return a list of requests from their
// `allocator`: free it with `host_requests_destroy`.
App :: struct {
	active:         Maybe(Visit),
	tools:          Tool_State,
	lod:            Lod_State,
	camera:         Camera_Panel_State,
	live_camera:    Live_Camera,
	scene:          Scene_State,
	// The user's catalog or custom style, retained while a demo owns the map.
	style:          Style_Entry, // Owned.
	// The view of that style, while a demo owns the map.
	catalog_camera: Maybe(mln_engine.Camera_Update),
	// Incremented whenever UI-visible state changes so hosts can diff cheaply.
	revision:       u64,
	// The identity of `active`.
	visit:          u32,
	last_frame_ms:  Maybe(f64),
	allocator:      runtime.Allocator,
}

// An app that starts with the catalog's default style. Returns memory from
// `allocator`; free it with `app_destroy`.
@(require_results)
app_make :: proc(allocator := context.allocator) -> App {
	return app_with_style(style_entry_clone(default_style(), allocator), allocator)
}

// An app that starts with `style`, which it takes ownership of. Returns memory
// from `allocator`; free it with `app_destroy`.
@(require_results)
app_with_style :: proc(style: Style_Entry, allocator := context.allocator) -> App {
	return App {
		style = style,
		lod = LOD_STATE_DEFAULT,
		camera = CAMERA_PANEL_STATE_DEFAULT,
		live_camera = LIVE_CAMERA_DEFAULT,
		scene = {next_fetch_id = 1},
		revision = 1,
		allocator = allocator,
	}
}

app_destroy :: proc(self: ^App) {
	if active, ok := self.active.?; ok {
		demo_destroy(active.demo)
	}
	popup_clear(&self.scene.popup)
	style_entry_destroy(&self.style)
	self^ = {}
}

// Frees the popup, if there is one, and returns whether there was.
@(private = "file")
popup_clear :: proc(popup: ^Maybe(Map_Popup)) -> bool {
	if open, ok := &popup.?; ok {
		map_popup_destroy(open)
		popup^ = nil
		return true
	}
	return false
}

// ID of the active showcase, if any. A constant.
@(require_results)
app_active_demo_id :: proc(self: ^App) -> Maybe(string) {
	if active, ok := self.active.?; ok {
		return active.info.id
	}
	return nil
}

// Whether the active showcase supplies the style document.
@(private = "file", require_results)
app_active_owns_style :: proc(self: ^App) -> bool {
	active := self.active.? or_return
	_, standalone := active.info.base.(Base_Standalone)
	return standalone
}

// Whether the active showcase wants frames right now.
@(require_results)
app_needs_tick :: proc(self: ^App) -> bool {
	active := self.active.? or_return
	return !self.scene.loading && demo_needs_tick(active.demo)
}

// Synchronizes the Camera popover's limits and elasticity controls from
// the map's live `mln_engine.Camera_Settings`.
app_sync_camera_settings :: proc(self: ^App, settings: ^mln_engine.Camera_Settings) {
	if camera_panel_state_sync_bounds(&self.camera, settings) {
		self.revision += 1
	}
}

// Updates the live camera, which changes what the UI shows only while the active
// showcase reads it.
app_set_live_camera :: proc(self: ^App, camera: Live_Camera) {
	if active, ok := self.active.?; ok && active.demo.vtable.tracks_camera && self.live_camera != camera {
		self.revision += 1
	}
	self.live_camera = camera
}

// A tap or showcase popup stays pinned until dismissed.
@(require_results)
app_can_hover :: proc(self: ^App) -> bool {
	return self.tools.inspect && self.scene.popup == nil
}

// Dismisses the anchored map popup.
app_clear_popup :: proc(self: ^App) {
	if popup_clear(&self.scene.popup) {
		self.revision += 1
	}
}

// Its lists are from `allocator`, an arena or temp memory.
@(require_results)
app_gallery :: proc(allocator := context.allocator) -> Gallery {
	list := styles()
	showcases := make([]Demo_Info, len(gallery), allocator)
	for entry, i in gallery {
		showcases[i] = entry.info
	}
	groups := make([dynamic]Style_Group, allocator)
	for &style in list {
		key := style.key.? or_continue
		alone := true
		for &other in list {
			if &other != &style && other.provider == style.provider {
				alone = false
				break
			}
		}
		heading := "Other" if alone else style.provider
		group: ^Style_Group
		for &candidate in groups {
			if candidate.heading == heading {
				group = &candidate
				break
			}
		}
		if group == nil {
			append(&groups, Style_Group{heading = heading, keys = make([dynamic]string, allocator)})
			group = &groups[len(groups) - 1]
		}
		append(&group.keys, key)
	}
	instruments := make([]Instrument_Item, len(Instrument), allocator)
	for instrument, i in Instrument {
		label: string
		switch instrument {
		case .Tools:
			label = "Tools"
		case .Camera:
			label = "Camera"
		case .Lod:
			label = "Level of detail"
		}
		instruments[i] = {instrument, label}
	}
	return Gallery{showcases = showcases, style_groups = groups[:], instruments = instruments}
}

// Returns a snapshot of the app's UI for rendering or JSON serialization.
// All of it is from `allocator`, an arena or temp memory, or a constant, and no
// part of it is freed on its own.
@(require_results)
app_snapshot :: proc(self: ^App, allocator := context.allocator) -> App_Snapshot {
	snapshot := App_Snapshot {
		lod_settings = self.lod,
		tools        = self.tools,
	}
	if active, ok := self.active.?; ok {
		ui := ui_describe(self.live_camera, allocator)
		demo_ui(active.demo, &ui)
		snapshot.active = Active_Demo_Snapshot {
			id         = active.info.id,
			controls   = ui.rows[:],
			visit      = self.visit,
			owns_style = app_active_owns_style(self),
		}
	}
	tools := ui_describe(self.live_camera, allocator)
	tool_state_ui(&self.tools, &tools)
	snapshot.tool_controls = tools.rows[:]
	camera := ui_describe(self.live_camera, allocator)
	camera_panel_state_ui(&self.camera, &camera)
	snapshot.camera = camera.rows[:]
	lod := ui_describe(self.live_camera, allocator)
	lod_state_ui(&self.lod, &lod, &self.tools)
	snapshot.lod = lod.rows[:]
	if popup, ok := &self.scene.popup.?; ok {
		snapshot.popup = map_popup_clone(popup, allocator)
	}
	return snapshot
}

@(private = "file", require_results)
app_scene :: proc(self: ^App, map_: ^mln_engine.Map, effects: ^[dynamic]Host_Request) -> Scene {
	return Scene{map_ = map_, effects = effects, state = &self.scene}
}

// Closes the active showcase, if any.
@(private = "file")
app_leave :: proc(self: ^App, map_: ^mln_engine.Map, effects: ^[dynamic]Host_Request) {
	popup_clear(&self.scene.popup)
	self.scene.pending_camera = nil
	self.last_frame_ms = nil
	self.visit += 1
	self.revision += 1
	if active, ok := self.active.?; ok {
		cx := app_scene(self, map_, effects)
		demo_close(active.demo, &cx)
		demo_destroy(active.demo)
		self.active = nil
	}
}

// Opens the showcase with `id`, or closes the active showcase for nil. Does
// nothing for an unknown `id`.
app_select_demo :: proc(
	self: ^App,
	id: Maybe(string),
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	effects := make([dynamic]Host_Request, allocator)
	next: ^Entry
	if target, ok := id.?; ok {
		for &entry in gallery {
			if entry.info.id == target {
				next = &entry
				break
			}
		}
		if next == nil {
			return effects
		}
	}
	restore := app_active_owns_style(self)
	app_leave(self, map_, &effects)
	base := next.info.base if next != nil else Base(Base_Current{})
	_, standalone := base.(Base_Standalone)
	if !restore && standalone {
		self.catalog_camera = mln_engine.Camera_Update {
			camera = mln_engine.camera_options_from_camera(mln_engine.map_camera(map_)),
		}
	}
	if restore && !standalone {
		self.scene.pending_camera = self.catalog_camera
		self.catalog_camera = nil
	}
	if next != nil {
		self.active = Visit{next.info, next.create(self.allocator)}
	}
	cx := app_scene(self, map_, &effects)
	switch v in base {
	case Base_Catalog:
		scene_load_catalog(&cx, string(v))
	case Base_Current:
		if restore {
			scene_emit(&cx, Host_Request_Load_Style{Style_Load_Current{}})
		}
	case Base_Standalone:
	}
	if active, ok := self.active.?; ok {
		demo_open(active.demo, &cx)
		if !self.scene.loading && !standalone {
			demo_setup(active.demo, &cx)
		}
	}
	return effects
}

// Shows `style`, which it takes ownership of. Picking a style keeps overlays
// running. A standalone scene gives way to the picked style's camera, or the view
// saved when the scene opened.
app_pick_style :: proc(
	self: ^App,
	style: Style_Entry,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	effects := make([dynamic]Host_Request, allocator)
	if app_active_owns_style(self) {
		app_leave(self, map_, &effects)
	}
	self.scene.pending_camera = self.catalog_camera
	self.catalog_camera = nil
	if camera, ok := style.camera.?; ok {
		self.scene.pending_camera = mln_engine.Camera_Update {
			camera = style_camera_options(camera),
		}
	}
	style_entry_destroy(&self.style)
	self.style = style
	cx := app_scene(self, map_, &effects)
	scene_emit(&cx, Host_Request_Load_Style{Style_Load_Current{}})
	return effects
}

// Start a document load. A demo's inline style never replaces the
// catalog entry used for restoration or inherits its terrain.
app_load_style :: proc(self: ^App, load: ^Style_Load, map_: ^mln_engine.Map) {
	self.scene.loading = true
	err: mln_style.Style_Load_Error
	if demo, ok := load.(Style_Load_Demo); ok {
		err = mln_engine.map_set_style_json(map_, demo.json)
	} else {
		if key, is_catalog := load.(Style_Load_Catalog); is_catalog {
			style_entry_destroy(&self.style)
			self.style = style_for(string(key), self.allocator)
		}
		switch source in self.style.source {
		case Style_Source_Url:
			mln_engine.map_set_style_url(map_, string(source))
		case Style_Source_Json:
			err = mln_engine.map_set_style_json(map_, string(source))
		}
	}
	if err != nil {
		app_style_failed(self)
		b := strings.builder_make(context.temp_allocator)
		mln_style.style_load_error_format(&b, err)
		support.log_event(.Error, LOG_TARGET, "Failed to load style", {"error", strings.to_string(b)})
	}
}

// Must be called when the style that `app_load_style` asked for can't be loaded.
app_style_failed :: proc(self: ^App) {
	self.scene.loading = false
	self.scene.pending_camera = nil
}

// Has the style that is loading open at `camera`, instead of at its own view.
app_override_camera :: proc(self: ^App, camera: mln_engine.Camera_Update) {
	self.scene.pending_camera = camera
}

// Must be called whenever a style finishes loading (`mln_engine.Map_Event_Style_Loaded`),
// with the projection that the host overrides the style's with, if any.
app_finish_style :: proc(
	self: ^App,
	map_: ^mln_engine.Map,
	projection: Maybe(string),
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	// A previous document's event can still be queued when the host
	// starts loading a replacement.
	if !map_.loader.document_loaded {
		return make([dynamic]Host_Request, allocator)
	}
	if terrain, ok := &self.style.terrain.?; ok && !app_active_owns_style(self) {
		log_err(add_terrain(map_, terrain))
	}
	if projection != nil {
		log_err(set_projection(map_, projection))
	}
	return app_on_style_loaded(self, map_, allocator)
}

@(private)
app_on_style_loaded :: proc(
	self: ^App,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	effects := make([dynamic]Host_Request, allocator)
	self.scene.loading = false
	if update, ok := self.scene.pending_camera.?; ok {
		self.scene.pending_camera = nil
		mln_engine.map_update_camera(map_, &update)
	}
	if active, ok := self.active.?; ok {
		cx := app_scene(self, map_, &effects)
		demo_setup(active.demo, &cx)
		self.revision += 1
	}
	apply_tool_overlays(map_, self.tools)
	return effects
}

// Applies one edit of a control, whose texts are borrowed for the call. Only the
// controls currently offered by its panel accept edits.
app_edit :: proc(
	self: ^App,
	edit: Control_Edit,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	effects := make([dynamic]Host_Request, allocator)
	cx := app_scene(self, map_, &effects)
	ui := ui_edit(self.live_camera, edit.id, edit.value, &cx)
	switch panel in edit.panel {
	case Panel_Demo:
		active, ok := self.active.?
		if !ok || u32(panel) != self.visit {
			return effects
		}
		demo_ui(active.demo, &ui)
	case Panel_Tools:
		tool_state_ui(&self.tools, &ui)
	case Panel_Camera:
		camera_panel_state_ui(&self.camera, &ui)
	case Panel_Lod:
		lod_state_ui(&self.lod, &ui, &self.tools)
	}
	self.revision += 1
	return effects
}

// Restore a shared view independently of the currently visible panels.
app_restore_view :: proc(self: ^App, tools: Tool_State, lod: Lod_State, map_: ^mln_engine.Map) {
	self.tools = tools
	self.lod = lod
	lod_state_apply(&self.lod, map_)
	if !self.scene.loading {
		apply_tool_overlays(map_, tools)
	}
	self.revision += 1
}

// Keeps a level-of-detail preset that follows the view at what `map_`
// shows now. Hosts call it each frame.
app_sync_lod :: proc(self: ^App, map_: ^mln_engine.Map) {
	if lod_state_follow_view(&self.lod, map_) {
		self.revision += 1
	}
}

// Must be called when the user single-taps the map canvas.
app_on_tap :: proc(
	self: ^App,
	tap: Tap_Event,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	effects := make([dynamic]Host_Request, allocator)
	popup_clear(&self.scene.popup)
	self.revision += 1
	layers: []string
	active, is_active := self.active.?
	if is_active {
		cx := app_scene(self, map_, &effects)
		demo_on_tap(active.demo, tap, &cx)
		layers = active.demo.vtable.pick_layers
	}
	if len(layers) == 0 && !self.tools.inspect {
		return effects
	}
	context.allocator = context.temp_allocator
	options := mln_engine.rendered_query_options_make(nil, nil)
	if !self.tools.inspect {
		ids := make([dynamic]string)
		append(&ids, ..layers)
		options.layer_ids = ids
	}
	geometry := mln_engine.Rendered_Query_Geometry(tap.screen)
	features, err := mln_engine.map_query_rendered_features(map_, &geometry, &options, self.allocator)
	if err != nil {
		return effects
	}
	defer support.destroy_list(&features, mln_engine.tile_feature_destroy)
	if is_active {
		for &feature in features {
			if !slice.contains(layers, feature.layer) {
				continue
			}
			hit := query_hit_from_feature(&feature)
			if popup, ok := demo_popup(active.demo, tap, &hit, self.allocator); ok {
				self.scene.popup = popup
			}
			break
		}
	}
	if self.tools.inspect && self.scene.popup == nil {
		first: ^Query_Hit
		more := 0
		if inspection, ok := inspection_from_features(features[:]); ok {
			first = new_clone(inspection.first)
			more = inspection.more
		}
		self.scene.popup = popup_from_hits(tap, first, more, self.allocator)
	}
	return effects
}

// Delivers the result of a `Host_Request_Fetch_Json` back into the app: the
// response's `body`, or, when `err` is not nil, why it failed. Both are
// borrowed for the call.
app_on_fetch_result :: proc(
	self: ^App,
	request_id: u64,
	body: string,
	err: Maybe(string),
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	effects := make([dynamic]Host_Request, allocator)
	if active, ok := self.active.?; ok {
		cx := app_scene(self, map_, &effects)
		if demo_on_fetch_result(active.demo, request_id, body, err, &cx) {
			self.revision += 1
		}
	}
	return effects
}

// Advance the active animation using the host's monotonic frame clock.
// A suspended tab or window should resume without a large step.
app_frame :: proc(
	self: ^App,
	now_ms: f64,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	if !app_needs_tick(self) {
		self.last_frame_ms = nil
		return make([dynamic]Host_Request, allocator)
	}
	previous, ok := self.last_frame_ms.?
	self.last_frame_ms = now_ms
	dt_ms := support.clamp_nan(now_ms - previous, 0.0, 100.0)
	if !ok || dt_ms == 0.0 {
		return make([dynamic]Host_Request, allocator)
	}
	return app_tick(self, dt_ms, map_, allocator)
}

@(private)
app_tick :: proc(
	self: ^App,
	dt_ms: f64,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	effects := make([dynamic]Host_Request, allocator)
	if active, ok := self.active.?; ok {
		cx := app_scene(self, map_, &effects)
		if demo_tick(active.demo, dt_ms, &cx) {
			self.revision += 1
		}
	}
	return effects
}

// Forwards a map camera-change notification so active showcases can react
// to user gestures (such as disengaging Follow mode on a pan).
app_on_camera_change :: proc(
	self: ^App,
	change: mln_engine.Camera_Change,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Host_Request {
	effects := make([dynamic]Host_Request, allocator)
	if active, ok := self.active.?; ok {
		cx := app_scene(self, map_, &effects)
		if demo_on_camera_change(active.demo, change, &cx) {
			self.revision += 1
		}
	}
	return effects
}

// Updates gesture anchor options for normal browsing (`on = false`) or
// live-location following (`on = true`), preserving any other recognizer
// settings.
set_follow :: proc(gestures: ^mln_engine.Gesture_Recognizer(mln_engine.Map), on: bool) {
	options := gestures.options
	apply_follow_anchors(&options, on)
	_ = mln_engine.gesture_recognizer_set_options(gestures, options)
}

@(private)
apply_follow_anchors :: proc(options: ^mln_engine.Gesture_Options, center_anchored: bool) {
	defaults := mln_engine.GESTURE_OPTIONS_DEFAULT
	if center_anchored {
		options.gestures.pinch.zoom_anchor = .Camera_Center
		options.gestures.pinch.rotate_anchor = .Camera_Center
		options.gestures.double_tap.anchor = .Camera_Center
		options.gestures.two_finger_tap.anchor = .Camera_Center
		options.gestures.tap_drag.anchor = .Camera_Center
		options.gestures.drag.rotate_anchor = .Camera_Center
	} else {
		options.gestures.pinch.zoom_anchor = defaults.gestures.pinch.zoom_anchor
		options.gestures.pinch.rotate_anchor = defaults.gestures.pinch.rotate_anchor
		options.gestures.double_tap.anchor = defaults.gestures.double_tap.anchor
		options.gestures.two_finger_tap.anchor = defaults.gestures.two_finger_tap.anchor
		options.gestures.tap_drag.anchor = defaults.gestures.tap_drag.anchor
		options.gestures.drag.rotate_anchor = defaults.gestures.drag.rotate_anchor
	}
}

// Builds `mln_engine.Gesture_Options` for normal browsing (`center_anchored = false`)
// or live-location following (`center_anchored = true`).
@(private, require_results)
gesture_options_for_follow :: proc(center_anchored: bool) -> mln_engine.Gesture_Options {
	options := mln_engine.GESTURE_OPTIONS_DEFAULT
	apply_follow_anchors(&options, center_anchored)
	return options
}
