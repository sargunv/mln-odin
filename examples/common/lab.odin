package mln_examples_common

// Schema-driven Showcase & Tools core of the Lab apps.
//
// Each showcase declares its controls through `Control_Kind`. Hosts render
// `Lab_Snapshot` generically and forward user actions back into `Lab`.

import "base:runtime"
import "core:math"
import "core:strings"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

@(private = "file")
LOG_TARGET :: "mln_example::lab"

// Host-level side effects emitted by the `lab_*` procs.
//
// It holds no allocator: `lab_effect_clone` and `lab_effect_destroy` take that
// of what it owns. Each effect of a list comes from the list's allocator.
Lab_Effect :: union #no_nil {
	Lab_Effect_Load_Style_Json,
	Lab_Effect_Load_Catalog_Style,
	Lab_Effect_Restore_Catalog_Style,
	// Move the map camera programmatically (`Camera_Change_Source.Command`).
	// Owned.
	^mln_engine.Camera_Update,
	Lab_Effect_Fit_Bounds,
	Lab_Effect_Set_Projection,
	Lab_Effect_Set_Globe_Trackball,
	Lab_Effect_Set_Center_Anchored_Zoom,
	Lab_Effect_Set_Opening_Hours_Clock,
	Lab_Effect_Query_Rendered_Features,
	Lab_Effect_Fetch_Json,
}

// Load a showcase-owned standalone style JSON.
Lab_Effect_Load_Style_Json :: struct {
	json: string, // Owned.
	dark: bool,
}

// Load the style of this name from `examples/styles.json` (e.g. `"liberty-3d"`). A constant.
Lab_Effect_Load_Catalog_Style :: distinct string

// Sync `Opening_Hours_Clock` to this Unix time across map + tile workers and
// invalidate `org.maplibre.mlnrs.plugin.is-open-now`.
Lab_Effect_Set_Opening_Hours_Clock :: distinct i64

// Restore the user's selected catalog style after leaving a style-owning showcase.
Lab_Effect_Restore_Catalog_Style :: struct {}

// Fit camera to geographic bounds with a margin, motion mode, and optional animation duration.
Lab_Effect_Fit_Bounds :: struct {
	bounds:      mln_style.Lat_Lng_Bounds,
	margin:      mln_engine.Edge_Insets,
	mode:        mln_engine.Camera_Update_Mode,
	duration_ms: Maybe(u64),
}

// Override the map projection (nil reverts to the style's own).
Lab_Effect_Set_Projection :: struct {
	name: Maybe(string), // Owned.
}

// Emitted when globe trackball panning toggles (`false` = turntable, `true` = trackball)
// so hosts that mirror free-bearing state externally can stay in sync.
Lab_Effect_Set_Globe_Trackball :: distinct bool

// Toggle center-anchored zoom/rotation gestures (used while following a live puck).
Lab_Effect_Set_Center_Anchored_Zoom :: distinct bool

// Run `map_query_rendered_features` and feed results back to `lab_on_query_result`.
Lab_Effect_Query_Rendered_Features :: struct {
	screen: mln_engine.Screen_Coordinate,
	layers: Maybe([dynamic]string), // Owned, as each string is.
}

// Fetch a JSON document over HTTP(S) and feed the response back to `lab_on_fetch_result`.
Lab_Effect_Fetch_Json :: struct {
	request_id: u64,
	url:        string, // Owned.
}

// Returns memory from `allocator`; free it with `lab_effect_destroy`.
@(require_results)
lab_effect_clone :: proc(self: ^Lab_Effect, allocator := context.allocator) -> Lab_Effect {
	switch &v in self {
	case Lab_Effect_Load_Style_Json:
		return Lab_Effect_Load_Style_Json{strings.clone(v.json, allocator), v.dark}
	case ^mln_engine.Camera_Update:
		return new_clone(v^, allocator)
	case Lab_Effect_Set_Projection:
		projection: Lab_Effect_Set_Projection
		if name, ok := v.name.?; ok {
			projection.name = strings.clone(name, allocator)
		}
		return projection
	case Lab_Effect_Query_Rendered_Features:
		query := Lab_Effect_Query_Rendered_Features {
			screen = v.screen,
		}
		if layers, ok := v.layers.?; ok {
			copies := make([dynamic]string, 0, len(layers), allocator)
			for layer in layers {
				append(&copies, strings.clone(layer, allocator))
			}
			query.layers = copies
		}
		return query
	case Lab_Effect_Fetch_Json:
		return Lab_Effect_Fetch_Json{v.request_id, strings.clone(v.url, allocator)}
	case Lab_Effect_Load_Catalog_Style,
	     Lab_Effect_Restore_Catalog_Style,
	     Lab_Effect_Fit_Bounds,
	     Lab_Effect_Set_Globe_Trackball,
	     Lab_Effect_Set_Center_Anchored_Zoom,
	     Lab_Effect_Set_Opening_Hours_Clock:
		return self^
	}
	return {}
}

// Frees what `self` owns, which came from `allocator`.
lab_effect_destroy :: proc(self: ^Lab_Effect, allocator := context.allocator) {
	#partial switch &v in self {
	case Lab_Effect_Load_Style_Json:
		delete(v.json, allocator)
	case ^mln_engine.Camera_Update:
		free(v, allocator)
	case Lab_Effect_Set_Projection:
		if name, ok := v.name.?; ok {
			delete(name, allocator)
		}
	case Lab_Effect_Query_Rendered_Features:
		if layers, ok := v.layers.?; ok {
			for layer in layers {
				delete(layer, allocator)
			}
			delete(layers)
		}
	case Lab_Effect_Fetch_Json:
		delete(v.url, allocator)
	}
	self^ = {}
}

// Frees the list and each effect, which came from the list's allocator.
lab_effects_destroy :: proc(self: ^[dynamic]Lab_Effect) {
	support.destroy_all(self[:], lab_effect_destroy, self.allocator)
	delete(self^)
	self^ = {}
}

// Context passed into `Probe` hooks to mutate the live map and queue `Lab_Effect`s.
//
// Stack-built for one call of a hook: every pointer is Borrowed: valid until
// that call returns.
@(private)
Probe_Cx :: struct {
	map_:          ^mln_engine.Map `debug:"map"`,
	// What an effect owns comes from this list's allocator.
	effects:       ^[dynamic]Lab_Effect,
	popup:         ^Maybe(Map_Popup),
	next_fetch_id: ^u64,
}

// Takes ownership of `effect`, whose memory comes from `self.effects.allocator`.
@(private)
probe_cx_emit :: proc(self: ^Probe_Cx, effect: Lab_Effect) {
	append(self.effects, effect)
}

// Copies `url`.
@(private)
probe_cx_fetch_json :: proc(self: ^Probe_Cx, url: string) -> u64 {
	request_id := self.next_fetch_id^
	self.next_fetch_id^ += 1
	append(self.effects, Lab_Effect_Fetch_Json{request_id, strings.clone(url, self.effects.allocator)})
	return request_id
}

@(private)
probe_cx_camera :: proc(self: ^Probe_Cx, update: mln_engine.Camera_Update) {
	append(self.effects, new_clone(update, self.effects.allocator))
}

// Takes ownership of `popup`, and frees the popup it replaces.
@(private)
probe_cx_set_popup :: proc(self: ^Probe_Cx, popup: Maybe(Map_Popup)) {
	popup_clear(self.popup)
	self.popup^ = popup
}

@(private)
probe_cx_add_source_json :: proc(self: ^Probe_Cx, id, json_: string) {
	log_err(mln_engine.map_add_style_source_json(self.map_, id, json_))
}

@(private)
probe_cx_remove_source :: proc(self: ^Probe_Cx, id: string) {
	log_err(mln_engine.map_remove_style_source(self.map_, id))
}

@(private)
probe_cx_add_layer_json :: proc(self: ^Probe_Cx, json_: string, before: Maybe(string)) {
	log_err(mln_engine.map_add_style_layer_json(self.map_, json_, before))
}

@(private)
probe_cx_add_layer_json_before_first :: proc(self: ^Probe_Cx, json_: string, candidates: []string) {
	edit, err := mln_engine.map_edit_loaded_style(self.map_)
	if err == nil {
		err = mln_style.style_add_layer_json(edit.style, json_, first_layer_of(edit.style, candidates))
	}
	log_err(err)
}

@(private)
probe_cx_add_layer_json_before_labels :: proc(self: ^Probe_Cx, json_: string, candidates: []string) {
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
probe_cx_remove_layer :: proc(self: ^Probe_Cx, id: string) {
	log_err(mln_engine.map_remove_style_layer(self.map_, id))
}

@(private)
probe_cx_set_layer_property :: proc(self: ^Probe_Cx, layer_id, property, value_json: string) {
	log_err(mln_engine.map_set_style_layer_property(self.map_, layer_id, property, value_json))
}

@(private)
probe_cx_set_root_property :: proc(self: ^Probe_Cx, property, value_json: string) {
	log_err(mln_engine.map_set_style_root_property(self.map_, property, value_json))
}

// Takes ownership of `image`.
@(private)
probe_cx_set_style_image :: proc(self: ^Probe_Cx, image: mln_style.Style_Image) {
	log_err(mln_engine.map_set_style_image(self.map_, image))
}

@(private)
probe_cx_remove_style_image :: proc(self: ^Probe_Cx, id: string) {
	log_err(mln_engine.map_remove_style_image(self.map_, id))
}

@(private)
probe_cx_video_play :: proc(self: ^Probe_Cx, source_id: string) {
	player, err := mln_engine.map_video_player(self.map_, source_id)
	if err == nil {
		mln_engine.video_player_play(player)
	} else {
		log_err(err)
	}
}

@(private)
probe_cx_video_pause :: proc(self: ^Probe_Cx, source_id: string) {
	player, err := mln_engine.map_video_player(self.map_, source_id)
	if err == nil {
		mln_engine.video_player_pause(player)
	} else {
		log_err(err)
	}
}

@(private)
probe_cx_video_seek :: proc(self: ^Probe_Cx, source_id: string, position: time.Duration) {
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
probe_cx_video_frame_time :: proc(self: ^Probe_Cx, source_id: string) -> (generation: u64, time_: f64, ok: bool) {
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
probe_cx_video_frame_generation :: proc(self: ^Probe_Cx, source_id: string) -> u64 {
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
probe_cx_bearing_for_heading_at :: proc(
	self: ^Probe_Cx,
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

// One self-contained interactive showcase.
//
// An implementation embeds it as the field `probe`. `probe_destroy` frees an
// owned `^Probe`, with the implementation's block. Crosses threads.
@(private)
Probe :: struct {
	vtable: ^Probe_VTable,
}

// The procs `probe_*` call these and document them. A nil slot does nothing and
// returns false. `meta`, `controls`, `activate`, `on_control` and `destroy` are
// never nil.
@(private)
Probe_VTable :: struct {
	meta:             proc(self: ^Probe) -> Probe_Meta,
	controls:         proc(self: ^Probe, host: ^Host_State, allocator: runtime.Allocator) -> []Control,
	activate:         proc(self: ^Probe, cx: ^Probe_Cx),
	on_style_loaded:  proc(self: ^Probe, cx: ^Probe_Cx),
	on_control:       proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx),
	on_tap:           proc(self: ^Probe, tap: Tap_Event, cx: ^Probe_Cx),
	on_query_result:  proc(self: ^Probe, tap: Tap_Event, hits: []Query_Hit, cx: ^Probe_Cx),
	on_fetch_result:  proc(self: ^Probe, request_id: u64, body: string, err: Maybe(string), cx: ^Probe_Cx) -> bool,
	needs_tick:       proc(self: ^Probe) -> bool,
	tick:             proc(self: ^Probe, dt_ms: f64, cx: ^Probe_Cx) -> bool,
	on_camera_change: proc(self: ^Probe, change: mln_engine.Camera_Change, cx: ^Probe_Cx) -> bool,
	deactivate:       proc(self: ^Probe, cx: ^Probe_Cx),
	// Frees the implementation and its block.
	destroy:          proc(self: ^Probe),
}

@(private, require_results)
probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return self.vtable.meta(self)
}

// All of it is from `allocator`, an arena or temp memory: no part of it is freed
// on its own.
@(private, require_results)
probe_controls :: proc(self: ^Probe, host: ^Host_State, allocator := context.allocator) -> []Control {
	return self.vtable.controls(self, host, allocator)
}

// Called when the showcase becomes active.
@(private)
probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self.vtable.activate(self, cx)
}

// Called whenever a style finishes loading while this showcase is active.
@(private)
probe_on_style_loaded :: proc(self: ^Probe, cx: ^Probe_Cx) {
	if self.vtable.on_style_loaded != nil {
		self.vtable.on_style_loaded(self, cx)
	}
}

// Called when the user changes one of this showcase's controls. The text of
// `value` is borrowed for the call: a showcase that keeps it copies it.
@(private)
probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self.vtable.on_control(self, id, value, cx)
}

// Called when the user taps the map and `needs_tap` of `probe_meta` is true.
@(private)
probe_on_tap :: proc(self: ^Probe, tap: Tap_Event, cx: ^Probe_Cx) {
	if self.vtable.on_tap != nil {
		self.vtable.on_tap(self, tap, cx)
	}
}

// Called when a `Lab_Effect_Query_Rendered_Features` initiated by this showcase finishes.
@(private)
probe_on_query_result :: proc(self: ^Probe, tap: Tap_Event, hits: []Query_Hit, cx: ^Probe_Cx) {
	if self.vtable.on_query_result != nil {
		self.vtable.on_query_result(self, tap, hits, cx)
	}
}

// Called when a `Lab_Effect_Fetch_Json` initiated by this showcase finishes:
// with the response's `body`, or, when `err` is not nil, with why it failed.
// Both are borrowed for the call. Returns `true` if UI controls changed.
@(private)
probe_on_fetch_result :: proc(self: ^Probe, request_id: u64, body: string, err: Maybe(string), cx: ^Probe_Cx) -> bool {
	return self.vtable.on_fetch_result != nil && self.vtable.on_fetch_result(self, request_id, body, err, cx)
}

// Returns true while this showcase wants periodic `probe_tick` calls.
@(private, require_results)
probe_needs_tick :: proc(self: ^Probe) -> bool {
	return self.vtable.needs_tick != nil && self.vtable.needs_tick(self)
}

// Periodic update for animated showcases. Returns `true` if UI controls changed.
@(private)
probe_tick :: proc(self: ^Probe, dt_ms: f64, cx: ^Probe_Cx) -> bool {
	return self.vtable.tick != nil && self.vtable.tick(self, dt_ms, cx)
}

// Called when the map reports a camera change (e.g. a user pan gesture).
// Returns `true` if UI controls changed.
@(private)
probe_on_camera_change :: proc(self: ^Probe, change: mln_engine.Camera_Change, cx: ^Probe_Cx) -> bool {
	return self.vtable.on_camera_change != nil && self.vtable.on_camera_change(self, change, cx)
}

// Called when switching away from this showcase.
@(private)
probe_deactivate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	if self.vtable.deactivate != nil {
		self.vtable.deactivate(self, cx)
	}
}

// Frees the implementation and its block. Nil is allowed.
@(private)
probe_destroy :: proc(self: ^Probe) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// Top-level Showcase & Tools controller owned by both web and desktop hosts.
//
// Make it with `lab_make`, never from the zero value, and free it with
// `lab_destroy`. The procs that report side effects return a
// `[dynamic]Lab_Effect` from their `allocator`: free each effect with
// `lab_effect_destroy` and that allocator, then the list with `delete`.
Lab :: struct {
	probes:         []^Probe, // Owned, as each probe is.
	active:         Maybe(int),
	tools:          Tool_State,
	lod:            Lod_State,
	camera:         Camera_Panel_State,
	host:           Host_State,
	popup:          Maybe(Map_Popup), // Owned.
	last_tap:       Maybe(Tap_Event),
	// Camera update deferred until a restored catalog style finishes loading
	// (e.g. leaving a custom planar projection for Mercator). Its box is from
	// `allocator`: an effect's box is from its list's, so a move between the two
	// makes a new box.
	pending_camera: ^mln_engine.Camera_Update, // Owned; nil: None.
	// Next request ID allocated by `probe_cx_fetch_json`.
	next_fetch_id:  u64,
	// Incremented whenever UI-visible state changes so hosts can diff cheaply.
	revision:       u64,
	allocator:      runtime.Allocator,
}

// Returns memory from `allocator`; free it with `lab_destroy`.
@(require_results)
lab_make :: proc(allocator := context.allocator) -> Lab {
	return Lab {
		probes = all_probes(allocator),
		lod = LOD_STATE_DEFAULT,
		camera = CAMERA_PANEL_STATE_DEFAULT,
		host = HOST_STATE_DEFAULT,
		next_fetch_id = 1,
		revision = 1,
		allocator = allocator,
	}
}

lab_destroy :: proc(self: ^Lab) {
	for probe in self.probes {
		probe_destroy(probe)
	}
	delete(self.probes, self.allocator)
	popup_clear(&self.popup)
	free(self.pending_camera, self.allocator)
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

// The active showcase, or nil.
@(private = "file")
lab_active_probe :: proc(self: ^Lab) -> ^Probe {
	if index, ok := self.active.?; ok && index < len(self.probes) {
		return self.probes[index]
	}
	return nil
}

@(private = "file")
lab_probe_cx :: proc(self: ^Lab, map_: ^mln_engine.Map, effects: ^[dynamic]Lab_Effect) -> Probe_Cx {
	return Probe_Cx{map_ = map_, effects = effects, popup = &self.popup, next_fetch_id = &self.next_fetch_id}
}

// Defers `update`, instead of one deferred before, to the next style load.
@(private = "file")
lab_defer_camera :: proc(self: ^Lab, update: mln_engine.Camera_Update) {
	free(self.pending_camera, self.allocator)
	self.pending_camera = new_clone(update, self.allocator)
}

// ID of the active showcase, if any. A constant.
@(require_results)
lab_active_probe_id :: proc(self: ^Lab) -> Maybe(string) {
	probe := lab_active_probe(self)
	if probe == nil {
		return nil
	}
	return probe_meta(probe).id
}

// Whether the active showcase owns the style document (vs patching the catalog style).
@(require_results)
lab_active_owns_style :: proc(self: ^Lab) -> bool {
	probe := lab_active_probe(self)
	return probe != nil && probe_meta(probe).owns_style
}

// Whether any showcase wants periodic `lab_tick` calls right now.
@(require_results)
lab_needs_tick :: proc(self: ^Lab) -> bool {
	probe := lab_active_probe(self)
	return probe != nil && probe_needs_tick(probe)
}

// Synchronizes the Camera popover's limits and elasticity controls from
// the map's live `mln_engine.Camera_Settings`.
lab_sync_camera_settings :: proc(self: ^Lab, settings: ^mln_engine.Camera_Settings) {
	if camera_panel_state_sync_bounds(&self.camera, settings) {
		self.revision += 1
	}
}

// Updates the live camera without bumping snapshot revision on every drag
// frame; bumps revision only when `true-width` shows a scale readout that
// visibly changed.
lab_set_live_camera :: proc(self: ^Lab, camera: Live_Camera) {
	prev_zoom_tenth := support.saturating_cast(i32, math.round(self.host.camera.zoom * 10.0))
	next_zoom_tenth := support.saturating_cast(i32, math.round(camera.zoom * 10.0))
	prev_lat_deg := support.saturating_cast(i32, math.round(self.host.camera.latitude))
	next_lat_deg := support.saturating_cast(i32, math.round(camera.latitude))
	self.host.camera = camera
	if (prev_zoom_tenth != next_zoom_tenth || prev_lat_deg != next_lat_deg) &&
	   lab_active_probe_id(self) == "true-width" {
		self.revision += 1
	}
}

// A tap or showcase popup stays pinned until dismissed.
@(require_results)
lab_can_hover :: proc(self: ^Lab) -> bool {
	return self.tools.inspect && self.popup == nil
}

// Dismisses the anchored map popup.
lab_clear_popup :: proc(self: ^Lab) {
	if popup_clear(&self.popup) {
		self.revision += 1
	}
}

// Returns a snapshot of the Showcase & Tools UI for rendering or JSON serialization.
// All of it is from `allocator`, an arena or temp memory, or a constant, and no
// part of it is freed on its own.
@(require_results)
lab_snapshot :: proc(self: ^Lab, allocator := context.allocator) -> Lab_Snapshot {
	snapshot := Lab_Snapshot {
		showcases = make([dynamic]Probe_List_Item, 0, len(self.probes), allocator),
	}
	for probe in self.probes {
		meta := probe_meta(probe)
		append(
			&snapshot.showcases,
			Probe_List_Item{id = meta.id, title = meta.title, icon = meta.icon, description = meta.description},
		)
	}
	if probe := lab_active_probe(self); probe != nil {
		meta := probe_meta(probe)
		snapshot.active = Active_Probe_Snapshot {
			id          = meta.id,
			title       = meta.title,
			icon        = meta.icon,
			description = meta.description,
			controls    = probe_controls(probe, &self.host, allocator),
			needs_tap   = meta.needs_tap,
			owns_style  = meta.owns_style,
		}
	}
	snapshot.camera = camera_panel_state_controls(&self.camera, &self.host, allocator)
	snapshot.lod = lod_state_controls(self.lod, self.tools, allocator)
	snapshot.tools = self.tools
	if popup, ok := &self.popup.?; ok {
		snapshot.popup = map_popup_clone(popup, allocator)
	}
	return snapshot
}

// Activates the showcase with `id`, or stops the active showcase for nil.
lab_select_probe :: proc(
	self: ^Lab,
	id: Maybe(string),
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	next: Maybe(int)
	if target, ok := id.?; ok {
		for probe, i in self.probes {
			if probe_meta(probe).id == target {
				next = i
				break
			}
		}
	}
	effects := make([dynamic]Lab_Effect, allocator)
	if next == self.active {
		return effects
	}
	prev_owned_style := lab_active_owns_style(self)
	popup_clear(&self.popup)
	free(self.pending_camera, self.allocator)
	self.pending_camera = nil
	deactivate_effects := make([dynamic]Lab_Effect, allocator)
	defer delete(deactivate_effects)
	prev := lab_active_probe(self)
	self.active = nil
	if prev != nil {
		cx := lab_probe_cx(self, map_, &deactivate_effects)
		probe_deactivate(prev, &cx)
	}

	self.active = next
	next_owns_style := lab_active_owns_style(self)
	if prev_owned_style && !next_owns_style {
		// Defer deactivate camera jumps until the catalog style's projection
		// replaces the outgoing showcase's custom projection (e.g. planar).
		for &effect in deactivate_effects {
			if update, ok := effect.(^mln_engine.Camera_Update); ok {
				if self.active == nil {
					lab_defer_camera(self, update^)
				}
				lab_effect_destroy(&effect, allocator)
			} else {
				append(&effects, effect)
			}
		}
		append(&effects, Lab_Effect_Restore_Catalog_Style{})
	} else {
		append(&effects, ..deactivate_effects[:])
	}

	if probe := lab_active_probe(self); probe != nil {
		activate_effects := make([dynamic]Lab_Effect, allocator)
		defer delete(activate_effects)
		cx := lab_probe_cx(self, map_, &activate_effects)
		probe_activate(probe, &cx)
		if prev_owned_style && !next_owns_style {
			for &effect in activate_effects {
				if update, ok := effect.(^mln_engine.Camera_Update); ok {
					lab_defer_camera(self, update^)
					lab_effect_destroy(&effect, allocator)
				} else {
					append(&effects, effect)
				}
			}
		} else {
			append(&effects, ..activate_effects[:])
		}
	}

	self.revision += 1
	return effects
}

// Stops a style-owning showcase because the host is loading a different
// style directly. Drops the outgoing showcase's
// `Lab_Effect_Restore_Catalog_Style` and deactivate camera reset, and
// optionally defers `next_camera` until the replacement style loads (so a
// planar showcase projection cannot clamp it).
lab_dismiss_style_probe :: proc(
	self: ^Lab,
	map_: ^mln_engine.Map,
	next_camera: Maybe(mln_engine.Camera_Update),
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	effects := make([dynamic]Lab_Effect, allocator)
	popup_clear(&self.popup)
	free(self.pending_camera, self.allocator)
	self.pending_camera = nil
	if update, ok := next_camera.?; ok {
		lab_defer_camera(self, update)
	}
	deactivate_effects := make([dynamic]Lab_Effect, allocator)
	defer delete(deactivate_effects)
	prev := lab_active_probe(self)
	self.active = nil
	if prev != nil {
		cx := lab_probe_cx(self, map_, &deactivate_effects)
		probe_deactivate(prev, &cx)
	}
	for &effect in deactivate_effects {
		#partial switch _ in effect {
		case ^mln_engine.Camera_Update, Lab_Effect_Restore_Catalog_Style:
			lab_effect_destroy(&effect, allocator)
		case:
			append(&effects, effect)
		}
	}
	self.revision += 1
	return effects
}

// Forwards a control change to the active showcase. The text of `value` is
// borrowed for the call.
lab_set_control :: proc(
	self: ^Lab,
	id: string,
	value: Control_Value,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	effects := make([dynamic]Lab_Effect, allocator)
	if probe := lab_active_probe(self); probe != nil {
		cx := lab_probe_cx(self, map_, &effects)
		probe_on_control(probe, id, value, &cx)
		self.revision += 1
	}
	return effects
}

// Applies a change to one of the snapshot's camera popover controls. The text
// of `value` is borrowed for the call.
lab_set_camera_control :: proc(
	self: ^Lab,
	id: string,
	value: Control_Value,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	changed, effects := camera_panel_state_on_control(&self.camera, id, value, map_, allocator)
	if changed {
		self.revision += 1
	}
	return effects
}

// Applies a change to one of the snapshot's level-of-detail controls.
lab_set_lod_control :: proc(
	self: ^Lab,
	id: string,
	value: ^Control_Value,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	switch v in value {
	case bool:
		if name, ok := tool(id); ok {
			return lab_set_tool(self, name, v, map_, allocator)
		}
	case f64:
		if lod_state_set(&self.lod, id, v, map_) {
			self.revision += 1
		}
	case string:
		if id == "preset" && lod_state_set_preset(&self.lod, v, map_) {
			self.revision += 1
		}
	case Control_Value_Trigger:
	}
	return make([dynamic]Lab_Effect, allocator)
}

// Keeps a level-of-detail preset that follows the view at what `map_`
// shows now. Hosts call it each frame.
lab_sync_lod :: proc(self: ^Lab, map_: ^mln_engine.Map) {
	if lod_state_follow_view(&self.lod, map_) {
		self.revision += 1
	}
}

// Toggles one of the developer tools (`tile-borders`, `tile-colors`,
// `label-boxes`, `inspect`).
lab_set_tool :: proc(
	self: ^Lab,
	id: string,
	on: bool,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	changed := false
	switch id {
	case "tile-borders":
		changed = self.tools.tile_borders != on
		self.tools.tile_borders = on
	case "tile-colors":
		changed = self.tools.tile_colors != on
		self.tools.tile_colors = on
	case "label-boxes":
		changed = self.tools.label_boxes != on
		self.tools.label_boxes = on
	case "inspect":
		changed = self.tools.inspect != on
		self.tools.inspect = on
		if changed && !on {
			popup_clear(&self.popup)
		}
	}
	if changed {
		apply_tool_overlays(map_, self.tools)
		self.revision += 1
	}
	return make([dynamic]Lab_Effect, allocator)
}

// Must be called whenever a style finishes loading (`mln_engine.Map_Event_Style_Loaded`).
lab_on_style_loaded :: proc(self: ^Lab, map_: ^mln_engine.Map, allocator := context.allocator) -> [dynamic]Lab_Effect {
	effects := make([dynamic]Lab_Effect, allocator)
	if update := self.pending_camera; update != nil {
		self.pending_camera = nil
		append(&effects, new_clone(update^, allocator))
		free(update, self.allocator)
	}
	if probe := lab_active_probe(self); probe != nil {
		cx := lab_probe_cx(self, map_, &effects)
		probe_on_style_loaded(probe, &cx)
	}
	apply_tool_overlays(map_, self.tools)
	return effects
}

// Must be called when the user single-taps the map canvas.
lab_on_tap :: proc(
	self: ^Lab,
	tap: Tap_Event,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	effects := make([dynamic]Lab_Effect, allocator)
	self.last_tap = tap
	handled_by_probe := false
	if probe := lab_active_probe(self); probe != nil && probe_meta(probe).needs_tap {
		cx := lab_probe_cx(self, map_, &effects)
		probe_on_tap(probe, tap, &cx)
		handled_by_probe = true
		self.revision += 1
	}
	if self.tools.inspect {
		append(&effects, Lab_Effect_Query_Rendered_Features{screen = tap.screen})
	} else if !handled_by_probe && popup_clear(&self.popup) {
		self.revision += 1
	}
	return effects
}

// Delivers the result of a `Lab_Effect_Query_Rendered_Features` back into the Lab.
lab_on_query_result :: proc(
	self: ^Lab,
	screen: mln_engine.Screen_Coordinate,
	hits: []Query_Hit,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	tap := Tap_Event {
		screen = screen,
	}
	if last, ok := self.last_tap.?; ok && last.screen == screen {
		tap = last
	}
	effects := make([dynamic]Lab_Effect, allocator)
	probe_set_popup := false
	if probe := lab_active_probe(self); probe != nil && probe_meta(probe).needs_tap {
		before: Maybe(Map_Popup)
		if popup, ok := &self.popup.?; ok {
			before = map_popup_clone(popup, context.temp_allocator)
		}
		cx := lab_probe_cx(self, map_, &effects)
		probe_on_query_result(probe, tap, hits, &cx)
		if popup, ok := &self.popup.?; ok {
			old, had := &before.?
			probe_set_popup = !had || !map_popup_equal(popup, old)
		}
	}
	if self.tools.inspect && !probe_set_popup {
		first: ^Query_Hit
		more := 0
		for &hit in hits {
			if is_tool_overlay_layer(hit.layer) {
				continue
			}
			if first == nil {
				first = &hit
			} else {
				more += 1
			}
		}
		popup_clear(&self.popup)
		self.popup = popup_from_hits(tap, first, more, self.allocator)
	}
	self.revision += 1
	return effects
}

// Delivers the result of a `Lab_Effect_Fetch_Json` back into the Lab: the
// response's `body`, or, when `err` is not nil, why it failed. Both are
// borrowed for the call.
lab_on_fetch_result :: proc(
	self: ^Lab,
	request_id: u64,
	body: string,
	err: Maybe(string),
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	effects := make([dynamic]Lab_Effect, allocator)
	if probe := lab_active_probe(self); probe != nil {
		cx := lab_probe_cx(self, map_, &effects)
		if probe_on_fetch_result(probe, request_id, body, err, &cx) {
			self.revision += 1
		}
	}
	return effects
}

// Periodic tick for animated showcases (call only while `lab_needs_tick` is true).
lab_tick :: proc(
	self: ^Lab,
	dt_ms: f64,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	effects := make([dynamic]Lab_Effect, allocator)
	if probe := lab_active_probe(self); probe != nil && probe_needs_tick(probe) {
		cx := lab_probe_cx(self, map_, &effects)
		if probe_tick(probe, dt_ms, &cx) {
			self.revision += 1
		}
	}
	return effects
}

// Forwards a map camera-change notification so active showcases can react
// to user gestures (such as disengaging Follow mode on a pan).
lab_on_camera_change :: proc(
	self: ^Lab,
	change: mln_engine.Camera_Change,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> [dynamic]Lab_Effect {
	effects := make([dynamic]Lab_Effect, allocator)
	if probe := lab_active_probe(self); probe != nil {
		cx := lab_probe_cx(self, map_, &effects)
		if probe_on_camera_change(probe, change, &cx) {
			self.revision += 1
		}
	}
	return effects
}

// Updates gesture anchor options for normal browsing (`center_anchored = false`)
// or live-location following (`center_anchored = true`), preserving any other
// recognizer settings.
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
@(require_results)
gesture_options_for_follow :: proc(center_anchored: bool) -> mln_engine.Gesture_Options {
	options := mln_engine.GESTURE_OPTIONS_DEFAULT
	apply_follow_anchors(&options, center_anchored)
	return options
}
