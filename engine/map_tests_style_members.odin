#+test
#+private file
package mln_engine

// Extension members that an app registers: a map's style reads and edits them,
// a layer's renderer gets a change to its members, and a layer's update reads
// the root's members of the frame's style.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

Theme :: distinct string // Owned.

// The text came from `context.allocator`.
theme_destroy :: proc(self: ^Theme) {
	delete(string(self^))
	self^ = {}
}

Group :: distinct string // Owned.

// The text came from `context.allocator`.
group_destroy :: proc(self: ^Group) {
	delete(string(self^))
	self^ = {}
}

theme_member := mln_style.member_root(
	Theme,
	"test:theme",
	proc(value: ^mln_style.Convertible, _: ^mln_style.Functions) -> (Theme, Maybe(mln_style.Convertible_Error)) {
		name, ok := mln_style.convertible_to_string(value)
		if !ok {
			return {}, mln_style.convertible_error_make("expected a theme's name", context.temp_allocator)
		}
		return Theme(name), nil
	},
	theme_destroy,
)

group_member := mln_style.member_layer(
	Group,
	"test:group",
	proc(value: ^mln_style.Convertible, _: ^mln_style.Functions) -> (Group, Maybe(mln_style.Convertible_Error)) {
		name, ok := mln_style.convertible_to_string(value)
		if !ok {
			return {}, mln_style.convertible_error_make("expected a group's name", context.temp_allocator)
		}
		return Group(name), nil
	},
	group_destroy,
)

// What a `test.seen` layer's hooks last read: its group in its
// evaluation, and the root's theme in its update.
Seen :: struct {
	using arc:          support.Arc,
	group_mutex:        sync.Mutex,
	group:              Maybe(string), // guarded by group_mutex. Owned.
	theme_mutex:        sync.Mutex,
	theme:              Maybe(string), // guarded by theme_mutex. Owned.
	contents_allocator: runtime.Allocator,
}

// A strong reference from `allocator`, which the texts also come from; release
// it with `support.arc_release`.
@(require_results)
seen_create :: proc(allocator := context.allocator) -> ^Seen {
	return support.arc_create(Seen{contents_allocator = allocator}, seen_destroy, allocator)
}

seen_destroy :: proc(self: ^Seen) {
	delete(self.group.? or_else "", self.contents_allocator)
	delete(self.theme.? or_else "", self.contents_allocator)
}

// Stores a copy of `value` in `slot`, a text of `self`.
store_text :: proc(self: ^Seen, mutex: ^sync.Mutex, slot: ^Maybe(string), value: Maybe(string)) {
	sync.mutex_guard(mutex)
	delete(slot.? or_else "", self.contents_allocator)
	slot^ = nil
	if text, ok := value.?; ok {
		slot^ = strings.clone(text, self.contents_allocator)
	}
}

// A copy in temp memory.
@(require_results)
load_text :: proc(mutex: ^sync.Mutex, slot: ^Maybe(string)) -> Maybe(string) {
	sync.mutex_guard(mutex)
	text, ok := slot.?
	if !ok {
		return nil
	}
	return strings.clone(text, context.temp_allocator)
}

// The style half of `test.seen` layers.
Seeing :: struct {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         ^Seen, // Strong.
}

SEEING_INFO :: mln_style.Layer_Type_Info {
	name      = "test.seen",
	source    = .None,
	from_json = false,
}

// Not written after start.
seeing_style_layer_type := mln_style.Style_Layer_Type_Type(Seeing) {
	INFO = SEEING_INFO,
	clone_extra = proc(extra: ^^Seen, allocator := context.allocator) -> ^Seen {return support.arc_clone(extra^)},
	destroy_extra = proc(extra: ^^Seen, allocator := context.allocator) {
		support.arc_release(extra^)
		extra^ = nil
	},
}

Seeing_Layer :: ^Seen // Strong.

seeing_layer_make :: proc(values: ^Layer_Values(Seeing), allocator: runtime.Allocator) -> Seeing_Layer {
	return support.arc_clone(values.style.extra)
}

seeing_layer_destroy :: proc(self: ^Seeing_Layer) {
	support.arc_release(self^)
	self^ = nil
}

seeing_layer_evaluate :: proc(self: ^Seeing_Layer, cx: Evaluate_Cx(Seeing)) -> Evaluation {
	group := mln_style.members_get(&cx.values.style.members, &group_member)
	store_text(self^, &self^.group_mutex, &self^.group, string(group^) if group != nil else nil)
	return EVALUATION_TRANSLUCENT
}

seeing_layer_update :: proc(self: ^Seeing_Layer, cx: ^Render_Layer_Update_Cx(Seeing), _tiles: []Frame_Tile(No_Tiles)) {
	theme := mln_style.members_get(cx.parameters.update_parameters.style.style.members, &theme_member)
	store_text(self^, &self^.theme_mutex, &self^.theme, string(theme^) if theme != nil else nil)
}

seeing_layer_type := Layer_Type(Seeing_Layer, Seeing, No_Tiles, struct {}) {
	style    = &seeing_style_layer_type,
	new      = seeing_layer_make,
	evaluate = seeing_layer_evaluate,
	update   = seeing_layer_update,
	destroy  = seeing_layer_destroy,
}

STYLE :: `{"version":8,"test:theme":"night","sources":{},"layers":[]}`
SIZE :: mln_style.Size {
	width  = 16,
	height = 16,
}

// A continuous map of the style with a `test.seen` layer, the renderer
// that draws its updates, and what the layer saw.
Session :: struct {
	map_:     Map `debug:"map"`, // Owned.
	renderer: Renderer, // Owned.
	gpu:      Fake_Gpu, // Owned.
	target:   mln_gfx.Offscreen_Target,
	updates:  Update_Reader, // Owned.
	drawn:    u64,
	seen:     ^Seen, // Strong.
	_pool:    Pool, // Owned.
}

// Fails the test `t` with the error, if there is one.
unwrap :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// As `unwrap`, of a registration.
unwrap_register :: proc(t: ^testing.T, err: mln_style.Register_Error, loc := #caller_location) {
	testing.expectf(t, err == nil, "%v", err, loc = loc)
}

// Free it with `session_destroy`.
@(require_results)
session_make :: proc(t: ^testing.T) -> Session {
	builder := registry_builder_make()
	unwrap_register(t, mln_style.register_builtin_functions(&builder.functions))
	unwrap_register(t, registry_builder_add_layer_type(&builder, &seeing_layer_type))
	unwrap_register(t, registry_builder_add_member(&builder, &theme_member))
	unwrap_register(t, registry_builder_add_member(&builder, &group_member))
	duplicate := registry_builder_add_member(&builder, &group_member)
	testing.expectf(
		t,
		mln_style.register_error_equal(duplicate, mln_style.Register_Error_Duplicate("layer member test:group")),
		"%v",
		duplicate,
	)
	registry := registry_builder_build(builder)

	pool_ := map_tests_pool()
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	options.size = SIZE
	map_, map_err := map_make(options, support.arc_clone(registry), &pool_)
	unwrap(t, map_err)
	map_tests_hold_clock(&map_)
	gpu := fake_gpu_default()
	renderer := renderer_make(
		&gpu.gpu,
		1.0,
		Local_Glyphs{},
		registry,
		support.arc_closure_from_proc(proc(_: rawptr) {}),
		&pool_,
	)
	renderer_set_event_queue(&renderer, map_renderer_events(&map_))
	map_load_style_json(&map_, STYLE)
	seen := seen_create()
	style := mln_style.layer_style_create(&seeing_style_layer_type, strings.clone("seen"), strings.clone(""))
	style.extra = support.arc_clone(seen)
	{
		edit := map_edit_style(&map_)
		layer := mln_style.layer_from_style(&style.erased_layer_style, edit.style.registry)
		unwrap(t, mln_style.style_add_layer(edit.style, layer, nil))
	}
	updates := map_update_reader(&map_)
	return {
		map_ = map_,
		renderer = renderer,
		gpu = gpu,
		target = mln_gfx.offscreen_target_make({SIZE.width, SIZE.height}),
		updates = updates,
		drawn = 0,
		seen = seen,
		_pool = pool_,
	}
}

// Draws the map's latest update, unless it was drawn. Returns whether
// there was one to draw.
session_render_update :: proc(self: ^Session, t: ^testing.T, loc := #caller_location) -> bool {
	map_process_events(&self.map_)
	update, ok := update_reader_latest(&self.updates)
	if !ok {
		return false
	}
	defer update_destroy(&update)
	if update.generation == self.drawn {
		return false
	}
	self.drawn = update.generation
	gpu := &self.gpu.gpu
	if frame, updated := renderer_update(&self.renderer, gpu, update.parameters); updated {
		image, begun := mln_gfx.frame_target_begin_frame(&self.target.frame_target, gpu)
		if !begun {
			testing.fail_now(t, "the frame's image", loc)
		}
		drawn := renderer_render(&self.renderer, gpu, &image, frame)
		handoff, handoff_err := mln_gfx.frame_target_end_frame(&self.target.frame_target, gpu)
		renderer_finish_frame(&self.renderer, gpu, drawn, handoff, handoff_err)
	}
	return true
}

// Tears the target down first.
session_destroy :: proc(self: ^Session) {
	if self.target.frame_target.vtable == nil {
		return
	}
	mln_gfx.frame_target_tear_down(&self.target.frame_target, &self.gpu.gpu)
	map_destroy(&self.map_)
	renderer_destroy(&self.renderer)
	fake_gpu_destroy(&self.gpu)
	update_reader_destroy(&self.updates)
	support.arc_release(self.seen)
	pool_destroy(&self._pool)
	self^ = {}
}

// As `load_text`.
@(require_results)
seen_group :: proc(self: ^Session) -> Maybe(string) {
	return load_text(&self.seen.group_mutex, &self.seen.group)
}

// As `load_text`.
@(require_results)
seen_theme :: proc(self: ^Session) -> Maybe(string) {
	return load_text(&self.seen.theme_mutex, &self.seen.theme)
}

set_group :: proc(t: ^testing.T, self: ^Session, json_: string, loc := #caller_location) {
	edit := map_edit_style(&self.map_)
	unwrap(t, mln_style.style_set_layer_property_json(edit.style, "seen", "test:group", json_), loc)
}

set_theme :: proc(t: ^testing.T, self: ^Session, json_: string, loc := #caller_location) {
	edit := map_edit_style(&self.map_)
	unwrap(t, mln_style.style_set_root_property_json(edit.style, "test:theme", json_), loc)
}

@(test)
map__tests__style_members__a_change_to_a_layers_members_reaches_its_renderer :: proc(t: ^testing.T) {
	testkit.begin(t)
	session := session_make(t)
	defer session_destroy(&session)
	testing.expect(t, session_render_update(&session, t))
	testing.expect_value(t, seen_group(&session), nil)

	set_group(t, &session, `"top"`)
	testing.expect(t, session_render_update(&session, t), "the edit brings a frame")
	testing.expect_value(t, seen_group(&session), Maybe(string)("top"))

	set_group(t, &session, "null")
	testing.expect(t, session_render_update(&session, t))
	testing.expect_value(t, seen_group(&session), nil)
}

@(test)
map__tests__style_members__a_layers_update_reads_the_root_members_of_the_frames_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	session := session_make(t)
	defer session_destroy(&session)
	testing.expect(t, session_render_update(&session, t))
	testing.expect_value(t, seen_theme(&session), Maybe(string)("night"))

	set_theme(t, &session, `"day"`)
	testing.expect(t, session_render_update(&session, t), "the edit brings a frame")
	testing.expect_value(t, seen_theme(&session), Maybe(string)("day"))

	set_theme(t, &session, "null")
	testing.expect(t, session_render_update(&session, t))
	testing.expect_value(t, seen_theme(&session), nil)
}
