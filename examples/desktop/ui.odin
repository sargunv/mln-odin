package mln_examples_desktop

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import textedit "core:text/edit"
import "core:time"
import "core:unicode/utf8"
import mln_engine "mln:engine"
import mln_example_common "mln:examples/common"
import mln_style "mln:style"
import "mln:support"
import "vendor:microui"

// Survey Ink UI over the map, on microui, mirroring the web shell:
// - top-left: compact Dock growing into a 2-tab floating Sheet (Showcases | Styles)
// - top-right: 1-click Projection icons, Tools popover (overlays, telemetry,
//   renderer, native network & cache), Camera popover (angles, free
//   bearing), Level of detail popover (zoom tolerance and shift, tile
//   overlays), Zoom +/-, and Compass
// - bottom-left: Renderer badge + adaptive performance telemetry strip
// - bottom-right: collapsible Attribution pill
// - floating anchored Map_Popup on tap inspect or showcase feature taps
//
// The second half of this file is the toolkit that the controls are made with,
// over `vendor:microui`.

// What the controls ask of the map, Lab, or native runtime.
//
// It holds no allocator: `action_destroy` takes that of what it owns.
@(private)
Action :: union #no_nil {
	Action_Zoom_In,
	Action_Zoom_Out,
	// Ease the bearing and pitch back to zero.
	Action_Reset_North,
	Action_Select_Style,
	Action_Set_Projection,
	Action_Select_Probe,
	Action_Set_Probe_Control,
	Action_Set_Camera_Control,
	Action_Set_Lod_Control,
	Action_Set_Tool,
	// Dismiss the anchored map popup.
	Action_Clear_Popup,
	Action_Set_Network,
	Action_Disable_Cache,
	// Reset the ambient cache database and reload.
	Action_Reset_Cache,
	Action_Set_Backend,
}

@(private)
Action_Zoom_In :: struct {}

@(private)
Action_Zoom_Out :: struct {}

@(private)
Action_Reset_North :: struct {}

// Load the catalog style at this index of `Shown.styles`.
@(private)
Action_Select_Style :: distinct int

// Override the map projection (`.Style` clears the override).
@(private)
Action_Set_Projection :: distinct mln_example_common.Projection_Override

// Switch the native network profile.
@(private)
Action_Set_Network :: distinct Network

// Whether the ambient SQLite cache is disabled.
@(private)
Action_Disable_Cache :: distinct bool

// Render with this backend from the next frame on.
@(private)
Action_Set_Backend :: distinct Kind

// Activate a showcase by ID, or nil to stop the active showcase.
@(private)
Action_Select_Probe :: struct {
	id: Maybe(string), // Owned.
}

// Update one control of the active showcase.
@(private)
Action_Set_Probe_Control :: struct {
	id:    string, // Owned.
	value: mln_example_common.Control_Value, // Owned.
}

// Update one control of the Camera popover.
@(private)
Action_Set_Camera_Control :: struct {
	id:    string, // Owned.
	value: mln_example_common.Control_Value, // Owned.
}

// Update one control of the Level of detail popover.
@(private)
Action_Set_Lod_Control :: struct {
	id:    string, // Owned.
	value: mln_example_common.Control_Value, // Owned.
}

// Toggle a developer tool (`label-boxes`, `inspect`).
@(private)
Action_Set_Tool :: struct {
	id: string, // A constant.
	on: bool,
}

@(private)
Action_Clear_Popup :: struct {}

@(private)
Action_Reset_Cache :: struct {}

// Frees the variant's fields, whose memory came from `allocator`.
@(private)
action_destroy :: proc(self: ^Action, allocator := context.allocator) {
	#partial switch &v in self {
	case Action_Select_Probe:
		if id, ok := v.id.?; ok {
			delete(id, allocator)
		}
	case Action_Set_Probe_Control:
		delete(v.id, allocator)
		mln_example_common.control_value_destroy(&v.value, allocator)
	case Action_Set_Camera_Control:
		delete(v.id, allocator)
		mln_example_common.control_value_destroy(&v.value, allocator)
	case Action_Set_Lod_Control:
		delete(v.id, allocator)
		mln_example_common.control_value_destroy(&v.value, allocator)
	}
	self^ = {}
}

// What the controls show, as of this frame. Built on the stack, and never
// stored: every pointer, slice and string is borrowed, valid for the frame.
@(private)
Shown :: struct {
	styles:                 []mln_example_common.Style_Entry,
	style:                  ^mln_example_common.Style_Entry,
	// Whether the active style (catalog or showcase-owned) uses a dark theme.
	dark:                   bool,
	// The loaded style's own name, for a custom URL or showcase style.
	style_name:             string,
	projection:             mln_example_common.Projection_Override,
	// Whether the style can be drawn in another projection: its own puts
	// its features on the Earth.
	projection_overridable: bool,
	camera:                 mln_example_common.Live_Camera,
	north_direction:        mln_style.North_Direction,
	// The sources' attributions, as HTML.
	attributions:           []string,
	// The backend the map renders with.
	backend:                Kind,
	// The backends to choose from: without a second, there is no choice to show.
	backends:               []Kind,
	// Native network throttling profile.
	network:                Network,
	// Whether the ambient disk cache is bypassed.
	cache_disabled:         bool,
	// Renderer adapter name and latest frame timing line.
	adapter:                string,
	frame_report:           string,
	// The box a box-zoom drag draws, corner to corner in logical pixels.
	box_zoom:               Maybe([2]mln_engine.Screen_Coordinate),
	// Current Showcase & Tools snapshot.
	lab:                    ^mln_example_common.Lab_Snapshot,
}

@(private)
Sheet_Tab :: enum {
	Showcases,
	Styles,
}

// The controls' own UI state.
//
// The default is `controls_default`, not the zero value. Free it with
// `controls_destroy`.
@(private)
Controls :: struct {
	sheet_open:       bool,
	tab:              Sheet_Tab,
	browsing_list:    bool,
	tools_open:       bool,
	camera_open:      bool,
	lod_open:         bool,
	perf_open:        bool,
	attribution_open: bool,
	// Per-control local search buffers: UTF-8 text that its text field edits
	// in place.
	search_buffers:   mln_style.Sorted_Map(string, [dynamic]u8), // Owned, as each key and text is.
}

// The controls as the window opens with them. Their buffers come from
// `allocator`; free them with `controls_destroy`.
@(private, require_results)
controls_default :: proc(allocator := context.allocator) -> Controls {
	return {
		// OSM requires attribution to be visible initially without interaction;
		// users can collapse it after load.
		attribution_open = true,
		search_buffers   = mln_style.sorted_map_make(
			string,
			[dynamic]u8,
			proc(key: ^string) {delete(key^)},
			proc(text: ^[dynamic]u8) {delete(text^)},
			allocator = allocator,
		),
	}
}

// Frees the search buffers.
@(private)
controls_destroy :: proc(self: ^Controls) {
	mln_style.sorted_map_destroy(&self.search_buffers)
	self^ = {}
}

@(private)
controls_open_lab :: proc(self: ^Controls) {
	self.sheet_open = true
	self.tab = .Showcases
	self.browsing_list = false
}

@(private)
controls_toggle_lab :: proc(self: ^Controls) {
	self.sheet_open = !self.sheet_open
}

@(private)
controls_toggle_perf :: proc(self: ^Controls) {
	self.perf_open = !self.perf_open
}

// Dismisses transient popovers on a normal primary click on the map
// (not on pans or right-click drags).
@(private)
controls_dismiss_popovers :: proc(self: ^Controls) {
	self.tools_open = false
	self.camera_open = false
	self.lod_open = false
}

// Which controls a rendered control belongs to, and so which action its
// changes become. Built on the stack, and never stored.
@(private = "file")
Control_Scope :: union #no_nil {
	Control_Scope_Probe,
	Control_Scope_Camera,
	Control_Scope_Lod,
}

// The active showcase, by ID.
@(private = "file")
Control_Scope_Probe :: distinct string // Borrowed: valid for the frame.

// The Camera popover.
@(private = "file")
Control_Scope_Camera :: struct {}

// The Level of detail popover.
@(private = "file")
Control_Scope_Lod :: struct {}

// The action that a change of the control `id` to `value` becomes. Copies
// `id`, and takes ownership of `value`, whose text comes from `allocator`.
// Returns memory from `allocator`; free it with `action_destroy`.
@(private = "file", require_results)
control_scope_action :: proc(
	self: Control_Scope,
	id: string,
	value: mln_example_common.Control_Value,
	allocator := context.allocator,
) -> Action {
	id_ := strings.clone(id, allocator)
	switch _ in self {
	case Control_Scope_Probe:
		return Action_Set_Probe_Control{id_, value}
	case Control_Scope_Camera:
		return Action_Set_Camera_Control{id_, value}
	case Control_Scope_Lod:
		return Action_Set_Lod_Control{id_, value}
	}
	return Action_Set_Probe_Control{id_, value}
}

// The prefix of the scope's controls' keys in `Controls.search_buffers`.
// Borrowed from `self`, or a constant.
@(private = "file", require_results)
control_scope_key :: proc(self: Control_Scope) -> string {
	switch id in self {
	case Control_Scope_Probe:
		return string(id)
	case Control_Scope_Camera:
		return "camera"
	case Control_Scope_Lod:
		return "lod"
	}
	return ""
}

@(private)
GUTTER :: f32(12.0)
@(private)
SHEET_WIDTH :: f32(336.0)
@(private)
TOOL_BTN :: f32(36.0)

// Survey Ink palette loaded from `examples/common/tokens.json`.
@(private)
Palette :: struct {
	paper:       Color32,
	well:        Color32,
	surface:     Color32,
	ink:         Color32,
	ink_muted:   Color32,
	rule:        Color32,
	accent:      Color32,
	accent_text: Color32,
	signal:      Color32,
	hover:       Color32,
	shadow:      Color32,
}

@(private = "file", require_results)
c32 :: proc(color: mln_example_common.Rgba) -> Color32 {
	return color32_from_rgba_unmultiplied(color.r, color.g, color.b, color.a)
}

@(private, require_results)
palette_make :: proc(dark: bool) -> Palette {
	p := mln_example_common.theme_tokens_for_dark(mln_example_common.tokens(), dark)
	return {
		// Nothing blurs what is behind a panel, so translucent paper lets
		// sharp map labels bleed through its text; keep the surfaces opaque.
		paper       = c32(mln_example_common.rgba_with_alpha(p.paper, 255)),
		well        = c32(p.well),
		surface     = c32(p.surface),
		ink         = c32(p.ink),
		ink_muted   = c32(p.ink_muted),
		rule        = c32(p.rule),
		accent      = c32(p.accent),
		accent_text = c32(p.accent_text),
		signal      = c32(p.signal),
		hover       = color32_from_white_alpha(18) if dark else color32_from_black_alpha(14),
		shadow      = color32_from_black_alpha(90) if dark else color32_from_black_alpha(28),
	}
}

// Colors what microui itself draws, which is the text field, its selection and
// the scroll bar, and the widgets of this file.
@(private)
palette_apply :: proc(self: ^Palette, ctx: ^Ui_Context, dark: bool) {
	field := color32_from_rgb(10, 10, 10) if dark else color32_from_rgb(255, 255, 255)
	colors := &ctx.mu.style.colors
	colors[.TEXT] = microui_color(self.ink)
	colors[.TITLE_TEXT] = microui_color(color32_gamma_multiply(self.ink, 0.6)) // A hint's.
	// microui paints a selected text like any other, so what is behind it must
	// leave `ink` legible.
	colors[.SELECTION_BG] = microui_color(color32_gamma_multiply(self.accent, 0.3))
	colors[.WINDOW_BG] = microui_color(self.paper)
	colors[.BORDER] = microui_color(self.rule)
	colors[.PANEL_BG] = {}
	colors[.BUTTON] = microui_color(self.well)
	colors[.BUTTON_HOVER] = microui_color(self.hover)
	colors[.BUTTON_FOCUS] = microui_color(self.accent)
	colors[.BASE] = microui_color(field)
	colors[.BASE_HOVER] = microui_color(field)
	colors[.BASE_FOCUS] = microui_color(field)
	colors[.SCROLL_BASE] = {}
	colors[.SCROLL_THUMB] = microui_color(color32_gamma_multiply(self.ink_muted, 0.5))

	gray :: proc(level: u8) -> Color32 {
		return color32_from_rgb(level, level, level)
	}
	ctx.visuals = {
		handle_strokes = {
			.Inactive = {1.0, gray(215 if dark else 60)},
			.Hovered = {1.5, gray(245 if dark else 0)},
			.Active = {2.0, gray(255 if dark else 0)},
		},
		field_strokes = {
			.Inactive = {},
			.Hovered = {1.0, gray(150 if dark else 105)},
			.Active = {1.0, self.accent_text},
		},
		tooltip_shadow = {offset = {6.0, 10.0}, blur = 8.0, color = color32_from_black_alpha(96 if dark else 25)},
	}
}

@(private, require_results)
palette_shell_frame :: proc(self: ^Palette) -> Frame {
	return {
		fill = self.paper,
		stroke = {1.0, self.rule},
		corner_radius = 12.0,
		shadow = {offset = {0.0, 4.0}, blur = 18.0, spread = 0.0, color = self.shadow},
	}
}

// Lays out the controls over the map and returns what the user asked for.
// Runs in a pass of `ctx` (`ui_context_begin_pass`). Returns memory from
// `allocator`: free each action with `action_destroy` and the list with
// `delete`.
@(private, require_results)
controls_show :: proc(self: ^Controls, ctx: ^Ui_Context, shown: ^Shown, allocator := context.allocator) -> []Action {
	palette := palette_make(shown.dark)
	palette_apply(&palette, ctx, shown.dark)
	actions := make([dynamic]Action, allocator)

	if corners, ok := shown.box_zoom.?; ok {
		paint_box_zoom(ctx, corners, &palette)
	}

	// Top-left: Dock + 2-tab Sheet (Showcases | Styles)
	{
		ui := area_begin(ctx, area_anchored(ctx, "dock_sheet", .Left_Top, {GUTTER, GUTTER}, .Foreground))
		defer area_end(ui)
		controls_dock_and_sheet(self, ui, shown, &palette, &actions)
	}

	// Top-right: 1-click Projection icons + Tools + Camera + Level of
	// detail + Zoom + Compass
	buttons: Instrument_Buttons
	{
		ui := area_begin(ctx, area_anchored(ctx, "instruments", .Right_Top, {-GUTTER, GUTTER}, .Foreground))
		defer area_end(ui)
		buttons = controls_instruments(self, ui, shown, &palette, &actions)
	}

	// The popovers, each just left of the button that opens it
	if self.tools_open {
		ui := area_begin(ctx, popover_area("tools_popover", buttons.tools))
		defer area_end(ui)
		controls_tools_popover(self, ui, shown, &palette, &actions)
	}
	if self.camera_open {
		ui := area_begin(ctx, popover_area("camera_popover", buttons.camera))
		defer area_end(ui)
		controls_camera_popover(self, ui, shown, &palette, &actions)
	}
	if self.lod_open {
		ui := area_begin(ctx, popover_area("lod_popover", buttons.lod))
		defer area_end(ui)
		controls_lod_popover(self, ui, shown, &palette, &actions)
	}

	// Bottom-left: Renderer badge + adaptive telemetry strip
	{
		ui := area_begin(ctx, area_anchored(ctx, "telemetry_strip", .Left_Bottom, {GUTTER, -GUTTER}, .Foreground))
		defer area_end(ui)
		controls_telemetry_strip(self, ui, shown, &palette, &actions)
	}

	// Bottom-right: Collapsible Attribution pill
	if len(shown.attributions) > 0 {
		ui := area_begin(ctx, area_anchored(ctx, "attribution", .Right_Bottom, {-GUTTER, -GUTTER}, .Foreground))
		defer area_end(ui)
		controls_attribution_pill(self, ui, shown, &palette)
	}

	// Anchored Map_Popup (tap inspect or showcase feature tap)
	popup, has_popup := &shown.lab.popup.?
	if has_popup {
		paint_map_popup(ctx, popup, &palette, &actions)
	}

	if .Escape in ctx.keys_pressed {
		if has_popup {
			append(&actions, Action_Clear_Popup{})
		} else if self.tools_open || self.camera_open || self.lod_open {
			controls_dismiss_popovers(self)
		} else {
			self.sheet_open = false
		}
	}

	return actions[:]
}

// Each `actions` of this file's procs gets the actions of what it lays out,
// whose memory comes from the list's allocator.
@(private = "file")
controls_dock_and_sheet :: proc(
	self: ^Controls,
	ui: ^Ui,
	shown: ^Shown,
	palette: ^Palette,
	actions: ^[dynamic]Action,
) {
	active, is_active := &shown.lab.active.?
	active_title := active.title if is_active else "Showcases"
	style_subtitle: string
	if is_active && active.owns_style {
		style_subtitle = active_title if shown.style_name == "" else shown.style_name
	} else if shown.style.name != "" {
		style_subtitle = shown.style.name
	} else if shown.style_name != "" {
		style_subtitle = shown.style_name
	} else {
		style_subtitle = "Custom style"
	}

	scroll_max := support.max_num(rect_height(ui.ctx.content_rect) - GUTTER * 2.0 - 156.0, 200.0)

	sheet := frame_begin(ui, palette_shell_frame(palette))
	defer frame_end(sheet)
	ui_set_width(sheet, SHEET_WIDTH)

	// Compact Dock row: left title block toggles the sheet; right buttons
	// (`×` stop showcase, chevron) stay separate siblings so outer click
	// handlers never swallow button clicks.
	{
		content := frame_begin(sheet, {inner_margin = {12.0, 8.0}})
		defer frame_end(content)
		ui_set_width(content, SHEET_WIDTH - 24.0)
		row := ui_horizontal(content)

		buttons_width := f32(60.0) if is_active else 30.0
		title_width := max(SHEET_WIDTH - 24.0 - buttons_width - 8.0, 120.0)
		title := ui_allocate_ui_begin(row, {title_width, 32.0}, {direction = .Top_Down})
		title.spacing.item_spacing.y = 1.0
		ui_label(title, {text = active_title, size = 13.5, color = palette.ink})
		ui_label(title, {text = style_subtitle, size = 11.0, color = palette.ink_muted})
		title_resp := ui_allocate_ui_end(title)
		title_resp = ui_interact(row, title_resp.rect, title_resp.id, .Click)
		title_resp = response_on_hover_cursor(title_resp, row, .Pointing_Hand)
		if title_resp.clicked {
			self.sheet_open = !self.sheet_open
		}

		buttons := ui_with_layout(row, {direction = .Right_To_Left, cross_align = .Center})
		buttons.spacing.item_spacing.x = 4.0
		if chevron_chip(buttons, self.sheet_open, palette).clicked {
			self.sheet_open = !self.sheet_open
		}
		if is_active &&
		   response_on_hover_text(icon_chip(buttons, "×", palette, false), buttons, "Stop showcase").clicked {
			append(actions, Action_Select_Probe{nil})
			self.browsing_list = false
		}
	}

	if !self.sheet_open {
		return
	}

	hairline_width(sheet, SHEET_WIDTH, palette.rule)

	// 2-tab bar: Showcases | Styles
	{
		content := frame_begin(sheet, {inner_margin = {12.0, 8.0}})
		defer frame_end(content)
		ui_set_width(content, SHEET_WIDTH - 24.0)
		current := "styles" if self.tab == .Styles else "showcases"
		if next, ok := segmented_bar(content, {{"showcases", "Showcases"}, {"styles", "Styles"}}, current, palette);
		   ok {
			self.tab = .Styles if next == "styles" else .Showcases
		}
	}

	// Scrollable sheet content with generous padding. It is as tall as its
	// contents up to `scroll_max` from the first expanded frame on, not as tall
	// as the collapsed area was.
	scroll := scroll_area_begin(sheet, "sheet-scroll", scroll_max)
	defer scroll_area_end(scroll)
	content := frame_begin(scroll, {inner_margin = {12.0, 6.0}})
	defer frame_end(content)
	ui_set_width(content, SHEET_WIDTH - 24.0)
	switch self.tab {
	case .Showcases:
		if is_active && !self.browsing_list {
			controls_showcase_detail(self, content, active, shown.camera, palette, actions)
		} else {
			controls_showcase_list(self, content, shown, palette, actions)
		}
	case .Styles:
		controls_style_list(content, shown, palette, actions)
	}
}

@(private = "file")
controls_showcase_list :: proc(self: ^Controls, ui: ^Ui, shown: ^Shown, palette: ^Palette, actions: ^[dynamic]Action) {
	active, is_active := &shown.lab.active.?
	ui.spacing.item_spacing.y = 4.0
	inner_width := ui_available_width(ui)
	for &item in shown.lab.showcases {
		is_running := is_active && active.id == item.id
		prepared := frame_begin(
			ui,
			{
				fill = color32_gamma_multiply(palette.accent, 0.14) if is_running else COLOR32_TRANSPARENT,
				stroke = Stroke{1.0, palette.accent} if is_running else {},
				corner_radius = 8.0,
				inner_margin = {10.0, 8.0},
			},
		)
		{
			ui_set_width(prepared, support.max_num(inner_width - 20.0, 80.0))
			column := ui_vertical(prepared)
			column.spacing.item_spacing.y = 2.0
			ui_label(column, {text = item.title, size = 13.0, color = palette.accent if is_running else palette.ink})
			ui_label(column, {text = item.description, size = 11.5, color = palette.ink_muted})
		}
		rect := frame_allocate_space(prepared).rect
		resp := ui_interact(ui, rect, ui_make_id(ui, item.id), .Click)
		resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
		if resp.hovered && !is_running {
			prepared.frame.fill = palette.hover
		}
		frame_paint(prepared)
		if resp.clicked {
			self.browsing_list = false
			append(actions, Action_Select_Probe{strings.clone(item.id, actions.allocator)})
		}
	}
}

@(private = "file")
controls_showcase_detail :: proc(
	self: ^Controls,
	ui: ^Ui,
	probe: ^mln_example_common.Active_Probe_Snapshot,
	camera: mln_example_common.Live_Camera,
	palette: ^Palette,
	actions: ^[dynamic]Action,
) {
	{
		row := ui_horizontal(ui)
		back := ui_button(row, {text = {text = "< All showcases", size = 12.0, color = palette.ink_muted}})
		back = response_on_hover_cursor(back, row, .Pointing_Hand)
		if back.clicked {
			self.browsing_list = true
		}
		right := ui_with_layout(row, {direction = .Right_To_Left, cross_align = .Center})
		stop := ui_button(
			right,
			{
				text = {text = "Stop", size = 11.5, color = palette.ink_muted},
				stroke = {1.0, palette.rule},
				corner_radius = 6.0,
			},
		)
		stop = response_on_hover_cursor(stop, right, .Pointing_Hand)
		if stop.clicked {
			append(actions, Action_Select_Probe{nil})
			self.browsing_list = false
		}
	}

	ui_add_space(ui, 4.0)
	ui_label(ui, {text = probe.title, size = 16.0, color = palette.ink})
	ui_add_space(ui, 2.0)
	ui_label(ui, {text = probe.description, size = 12.0, color = palette.ink_muted})
	ui_add_space(ui, 10.0)
	hairline(ui, palette.rule)
	ui_add_space(ui, 10.0)

	for &control in probe.controls {
		controls_render_control(self, ui, Control_Scope_Probe(probe.id), &control, camera, palette, actions)
		ui_add_space(ui, 12.0)
	}
}

@(private = "file")
controls_render_control :: proc(
	self: ^Controls,
	ui: ^Ui,
	scope: Control_Scope,
	control: ^mln_example_common.Control,
	camera: mln_example_common.Live_Camera,
	palette: ^Palette,
	actions: ^[dynamic]Action,
) {
	switch &kind in control.kind {
	case mln_example_common.Control_Kind_Segmented:
		if control.label != "" {
			ui_label(ui, {text = control.label, size = 12.0, color = palette.ink_muted})
			ui_add_space(ui, 4.0)
		}
		pairs := make([dynamic]Segmented_Bar_Option, 0, len(kind.options), context.temp_allocator)
		for option in kind.options {
			append(&pairs, Segmented_Bar_Option{option.value, option.label})
		}
		if next, ok := segmented_bar(ui, pairs[:], kind.value, palette); ok {
			value := strings.clone(next, actions.allocator)
			append(actions, control_scope_action(scope, control.id, value, actions.allocator))
		}
	case mln_example_common.Control_Kind_Slider:
		current := kind.value
		if field, ok := kind.live.?; ok {
			current = live_camera_field(field, camera)
		}
		current = support.clamp_nan(current, kind.min, kind.max)
		formatted, ok := kind.display.?
		if !ok {
			decimals := 2 if kind.step < 0.1 else int(kind.step < 1.0)
			formatted = fmt.tprintf("%.*f%s", decimals, current, kind.unit)
		}

		{
			row := ui_horizontal(ui)
			ui_label(row, {text = control.label, size = 13.0, color = palette.ink})
			right := ui_with_layout(row, {direction = .Right_To_Left, cross_align = .Center})
			ui_label(right, {text = formatted, size = 11.5, monospace = true, color = palette.ink_muted})
		}
		ui_add_space(ui, 2.0)
		v := current
		ui.spacing.slider_width = support.max_num(ui_available_width(ui) - 8.0, 80.0)
		if ui_slider(ui, &v, kind.min, kind.max, kind.step).changed {
			append(actions, control_scope_action(scope, control.id, v, actions.allocator))
		}
	case mln_example_common.Control_Kind_Switch:
		checked := kind.value
		row := ui_horizontal(ui)
		ui_label(row, {text = control.label, size = 13.0, color = palette.ink})
		right := ui_with_layout(row, {direction = .Right_To_Left, cross_align = .Center})
		if pill_switch(right, &checked, palette).changed {
			append(actions, control_scope_action(scope, control.id, checked, actions.allocator))
		}
	case mln_example_common.Control_Kind_Swatches:
		ui_label(ui, {text = control.label, size = 12.0, color = palette.ink_muted})
		ui_add_space(ui, 4.0)
		content := frame_begin(ui, {inner_margin = {4.0, 3.0}})
		defer frame_end(content)
		swatches := ui_horizontal_wrapped(content)
		swatches.spacing.item_spacing = {8.0, 8.0}
		for hex in kind.presets {
			fill := color32_from_hex(hex) or_else palette.accent
			selected := support.eq_ignore_ascii_case(hex, kind.value)
			rect, resp := ui_allocate_exact_size(swatches, {26.0, 26.0}, .Click)
			resp = response_on_hover_cursor(resp, swatches, .Pointing_Hand)
			p := ui_painter(swatches)
			ui_painter_rect_filled(&p, rect, 6.0, fill)
			if selected {
				ui_painter_rect_stroke(&p, rect_expand(rect, 2.0), 8.0, {2.0, palette.accent}, .Outside)
			} else {
				ui_painter_rect_stroke(&p, rect, 6.0, {1.0, color32_from_black_alpha(45)}, .Inside)
			}
			if resp.clicked {
				value := strings.clone(hex, actions.allocator)
				append(actions, control_scope_action(scope, control.id, value, actions.allocator))
			}
		}
	case mln_example_common.Control_Kind_Search:
		if control.label != "" {
			ui_label(ui, {text = control.label, size = 12.0, color = palette.ink_muted})
			ui_add_space(ui, 4.0)
		}
		key := strings.concatenate({control_scope_key(scope), ":", control.id}, context.temp_allocator)
		Env :: struct {
			value:     string,
			allocator: runtime.Allocator,
		}
		env := Env{kind.value, self.search_buffers.allocator}
		buf := mln_style.sorted_map_get_or_insert_with(&self.search_buffers, key, proc(env: ^Env) -> [dynamic]u8 {
				text := make([dynamic]u8, 0, len(env.value), env.allocator)
				append(&text, env.value)
				return text
			}, &env)
		edit := ui_text_edit_singleline(ui, buf, kind.placeholder, ui_available_width(ui), {8.0, 6.0})
		if edit.changed {
			value := strings.clone(string(buf[:]), actions.allocator)
			append(actions, control_scope_action(scope, control.id, value, actions.allocator))
		}
	case mln_example_common.Control_Kind_Places:
		if control.label != "" {
			ui_label(ui, {text = control.label, size = 12.0, color = palette.ink_muted})
			ui_add_space(ui, 4.0)
		}
		list := frame_begin(
			ui,
			{fill = palette.surface, stroke = {1.0, palette.rule}, corner_radius = 8.0, inner_margin = {2.0, 2.0}},
		)
		defer frame_end(list)
		active, has_active := kind.active.?
		for &item, idx in kind.items {
			if idx > 0 {
				hairline(list, palette.rule)
			}
			selected := has_active && active == item.id
			content := frame_begin(
				list,
				{
					fill = color32_gamma_multiply(palette.accent, 0.12) if selected else COLOR32_TRANSPARENT,
					corner_radius = 6.0,
					inner_margin = {8.0, 6.0},
				},
			)
			ui_set_width(content, ui_available_width(content))
			{
				row := ui_horizontal(content)
				ui_label(row, {text = item.name, size = 13.0, color = palette.accent if selected else palette.ink})
				if subtitle, ok := item.subtitle.?; ok {
					right := ui_with_layout(row, {direction = .Right_To_Left, cross_align = .Center})
					ui_label(right, {text = subtitle, size = 11.0, color = palette.ink_muted})
				}
			}
			resp := frame_end(content)
			resp = ui_interact(list, resp.rect, resp.id, .Click)
			resp = response_on_hover_cursor(resp, list, .Pointing_Hand)
			if resp.clicked {
				value := strings.clone(item.id, actions.allocator)
				append(actions, control_scope_action(scope, control.id, value, actions.allocator))
			}
		}
	case mln_example_common.Control_Kind_Play:
		btn := Button {
			text = {text = kind.play_label, size = 13.0, color = palette.accent_text},
			fill = palette.accent,
			corner_radius = 8.0,
			min_size = {ui_available_width(ui), 34.0},
		}
		if kind.playing {
			btn.text.text = kind.pause_label
			btn.text.color = palette.ink
			btn.fill = palette.surface
			btn.stroke = {1.0, palette.rule}
		}
		if response_on_hover_cursor(ui_button(ui, btn), ui, .Pointing_Hand).clicked {
			value := mln_example_common.Control_Value_Trigger{}
			append(actions, control_scope_action(scope, control.id, value, actions.allocator))
		}
	case mln_example_common.Control_Kind_Stat:
		content := frame_begin(ui, {fill = palette.well, corner_radius = 8.0, inner_margin = {10.0, 7.0}})
		defer frame_end(content)
		ui_set_width(content, ui_available_width(content))
		ui_label(content, {text = kind.text, size = 11.5, color = palette.ink_muted})
	}
}

@(private = "file")
controls_style_list :: proc(ui: ^Ui, shown: ^Shown, palette: ^Palette, actions: ^[dynamic]Action) {
	active, is_active := &shown.lab.active.?
	owns_style := is_active && active.owns_style
	if owns_style {
		{
			content := frame_begin(ui, {fill = palette.well, corner_radius = 8.0, inner_margin = {10.0, 7.0}})
			defer frame_end(content)
			ui_set_width(content, ui_available_width(content))
			ui_label(
				content,
				{text = "Choosing a style ends the current showcase.", size = 11.5, color = palette.ink_muted},
			)
		}
		ui_add_space(ui, 8.0)
	}

	provider_counts := make(map[string]int, context.temp_allocator)
	for &s in shown.styles {
		provider_counts[s.provider] += 1
	}
	Group :: struct {
		heading: string,
		entries: [dynamic]int,
	}
	grouped := make([dynamic]Group, context.temp_allocator)
	styles: for &s, idx in shown.styles {
		heading := s.provider if provider_counts[s.provider] > 1 else "Other"
		for &group in grouped {
			if group.heading == heading {
				append(&group.entries, idx)
				continue styles
			}
		}
		entries := make([dynamic]int, context.temp_allocator)
		append(&entries, idx)
		append(&grouped, Group{heading, entries})
	}

	shown_key, has_shown_key := shown.style.key.?
	for group in grouped {
		ui_label(ui, {text = group.heading, size = 12.0, color = palette.ink_muted})
		ui_add_space(ui, 4.0)
		for idx in group.entries {
			entry := &shown.styles[idx]
			key, has_key := entry.key.?
			selected := !owns_style && has_key && has_shown_key && shown_key == key
			content := frame_begin(
				ui,
				{
					fill = color32_gamma_multiply(palette.accent, 0.14) if selected else palette.surface,
					stroke = {1.0, palette.accent if selected else palette.rule},
					corner_radius = 8.0,
					inner_margin = {10.0, 7.0},
				},
			)
			ui_set_width(content, ui_available_width(content))
			{
				row := ui_horizontal(content)
				dot := color32_from_rgb(30, 41, 59) if entry.dark else color32_from_rgb(226, 232, 240)
				r, _ := ui_allocate_exact_size(row, {10.0, 10.0}, .Hover)
				p := ui_painter(row)
				ui_painter_circle_filled(&p, rect_center(r), 4.5, dot)
				ui_painter_circle_stroke(&p, rect_center(r), 4.5, {1.0, palette.rule})
				ui_label(row, {text = entry.name, size = 13.0, color = palette.accent if selected else palette.ink})
			}
			resp := frame_end(content)
			resp = ui_interact(ui, resp.rect, resp.id, .Click)
			resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
			if resp.clicked {
				append(actions, Action_Select_Style(idx))
			}
			ui_add_space(ui, 4.0)
		}
		ui_add_space(ui, 6.0)
	}
}

@(private = "file", require_results)
controls_instruments :: proc(
	self: ^Controls,
	ui: ^Ui,
	shown: ^Shown,
	palette: ^Palette,
	actions: ^[dynamic]Action,
) -> Instrument_Buttons {
	ui_set_width(ui, TOOL_BTN + 8.0)
	ui.spacing.item_spacing.y = 8.0
	shell := palette_shell_frame(palette)
	shell.inner_margin = {4.0, 4.0}

	// 1-click Projection icons (Flat / Globe)
	{
		content := frame_begin(ui, shell)
		defer frame_end(content)
		ui_set_width(content, TOOL_BTN)
		content.spacing.item_spacing.y = 2.0
		// A style whose own projection puts its features nowhere on the
		// Earth, such as a floor plan's, draws only in its own.
		column := ui_add_enabled_ui(content, shown.projection_overridable)
		Projection_Choice :: struct {
			override_kind: mln_example_common.Projection_Override,
			tip:           string,
			icon:          Proj_Icon,
		}
		for choice in ([2]Projection_Choice{{.Flat, "Flat map", .Flat}, {.Globe, "Globe", .Globe}}) {
			selected := shown.projection_overridable && shown.projection == choice.override_kind
			button := projection_button(column, choice.icon, selected, palette)
			button = response_on_hover_text(button, column, choice.tip)
			button = response_on_disabled_hover_text(button, column, "This style's projection isn't of the Earth")
			if button.clicked {
				append(
					actions,
					Action_Set_Projection(
						choice.override_kind if !selected else mln_example_common.Projection_Override.Style,
					),
				)
			}
		}
	}

	// Tools, Camera and Level of detail buttons (an accent dot when any of
	// the popover's tools is on)
	tools := shown.lab.tools
	any_active :=
		tools.label_boxes || tools.inspect || self.perf_open || shown.network != .Online || shown.cache_disabled
	buttons: Instrument_Buttons
	{
		content := frame_begin(ui, shell)
		defer frame_end(content)
		ui_set_width(content, TOOL_BTN)
		content.spacing.item_spacing.y = 2.0
		tools_button := popover_button(content, "Tools", self.tools_open, any_active, palette, paint_sliders_glyph)
		if tools_button.clicked {
			self.tools_open = !self.tools_open
			self.camera_open, self.lod_open = false, false
		}
		hairline_width(content, TOOL_BTN, palette.rule)
		camera := popover_button(content, "Camera", self.camera_open, false, palette, paint_camera_glyph)
		if camera.clicked {
			self.camera_open = !self.camera_open
			self.tools_open, self.lod_open = false, false
		}
		hairline_width(content, TOOL_BTN, palette.rule)
		overlays := tools.tile_borders || tools.tile_colors
		lod := popover_button(content, "Level of detail", self.lod_open, overlays, palette, paint_tiles_glyph)
		if lod.clicked {
			self.lod_open = !self.lod_open
			self.tools_open, self.camera_open = false, false
		}
		buttons = {tools_button.rect, camera.rect, lod.rect}
	}

	// Zoom +/- and Compass
	{
		content := frame_begin(ui, shell)
		defer frame_end(content)
		ui_set_width(content, TOOL_BTN)
		content.spacing.item_spacing.y = 2.0
		if response_on_hover_text(square_text_button(content, "+", palette), content, "Zoom in").clicked {
			append(actions, Action_Zoom_In{})
		}
		hairline_width(content, TOOL_BTN, palette.rule)
		if response_on_hover_text(square_text_button(content, "−", palette), content, "Zoom out").clicked {
			append(actions, Action_Zoom_Out{})
		}
		hairline_width(content, TOOL_BTN, palette.rule)
		_, has_north := shown.north_direction.(f64)
		compass_tip := "Reset north" if has_north else "Reset orientation"
		compass := compass_button(content, shown.north_direction, shown.camera.bearing, palette)
		if response_on_hover_text(compass, content, compass_tip).clicked {
			append(actions, Action_Reset_North{})
		}
	}
	return buttons
}

@(private = "file")
controls_camera_popover :: proc(
	self: ^Controls,
	ui: ^Ui,
	shown: ^Shown,
	palette: ^Palette,
	actions: ^[dynamic]Action,
) {
	shell := palette_shell_frame(palette)
	shell.inner_margin = {12.0, 12.0}
	content := frame_begin(ui, shell)
	defer frame_end(content)
	ui_set_width(content, 256.0)
	for &control, idx in shown.lab.camera {
		if idx > 0 {
			ui_add_space(content, 12.0)
		}
		controls_render_control(self, content, Control_Scope_Camera{}, &control, shown.camera, palette, actions)
	}
}

@(private = "file")
controls_lod_popover :: proc(self: ^Controls, ui: ^Ui, shown: ^Shown, palette: ^Palette, actions: ^[dynamic]Action) {
	shell := palette_shell_frame(palette)
	shell.inner_margin = {12.0, 12.0}
	content := frame_begin(ui, shell)
	defer frame_end(content)
	ui_set_width(content, 256.0)
	for &control, idx in shown.lab.lod {
		if idx > 0 {
			ui_add_space(content, 12.0)
		}
		controls_render_control(self, content, Control_Scope_Lod{}, &control, shown.camera, palette, actions)
	}
}

@(private = "file")
controls_tools_popover :: proc(self: ^Controls, ui: ^Ui, shown: ^Shown, palette: ^Palette, actions: ^[dynamic]Action) {
	tools := shown.lab.tools
	shell := palette_shell_frame(palette)
	shell.inner_margin = {12.0, 12.0}
	content := frame_begin(ui, shell)
	defer frame_end(content)
	ui_set_width(content, 256.0)
	content.spacing.item_spacing.y = 10.0

	{
		cols := ui_columns_begin(content, 2)
		defer ui_columns_end(cols)
		if tool_tile(&cols[0], "Label boxes", tools.label_boxes, palette).clicked {
			append(actions, Action_Set_Tool{"label-boxes", !tools.label_boxes})
		}
		if tool_tile(&cols[1], "Inspect", tools.inspect, palette).clicked {
			append(actions, Action_Set_Tool{"inspect", !tools.inspect})
		}
	}

	{
		cols := ui_columns_begin(content, 2)
		defer ui_columns_end(cols)
		if tool_tile(&cols[0], "Performance", self.perf_open, palette).clicked {
			self.perf_open = !self.perf_open
		}
	}

	if len(shown.backends) > 1 {
		hairline(content, palette.rule)
		ui_label(content, {text = "Renderer", size = 12.0, color = palette.ink_muted})
		pairs := make([]Segmented_Bar_Option, len(shown.backends), context.temp_allocator)
		for kind, i in shown.backends {
			pairs[i] = {kind_name(kind), kind_name(kind)}
		}
		if chosen, ok := segmented_bar(content, pairs, kind_name(shown.backend), palette); ok {
			for kind in shown.backends {
				if kind_name(kind) == chosen {
					append(actions, Action_Set_Backend(kind))
					break
				}
			}
		}
	}

	hairline(content, palette.rule)
	ui_label(content, {text = "Network", size = 12.0, color = palette.ink_muted})
	net_pairs: [len(NETWORK_ALL)]Segmented_Bar_Option
	@(static, rodata)
	net_labels := [Network]string {
		.Online  = "On",
		.Fast4g  = "4G",
		.Slow4g  = "Slow",
		.Three_G = "3G",
		.Offline = "Off",
	}
	for network, i in NETWORK_ALL {
		net_pairs[i] = {network_key(network), net_labels[network]}
	}
	if chosen, ok := segmented_bar(content, net_pairs[:], network_key(shown.network), palette); ok {
		if net, err := network_parse(chosen); err == nil {
			append(actions, Action_Set_Network(net))
		}
	}

	bypass := shown.cache_disabled
	row := ui_horizontal(content)
	ui_label(row, {text = "Bypass cache", size = 12.5, color = palette.ink})
	right := ui_with_layout(row, {direction = .Right_To_Left, cross_align = .Center})
	clear_button := ui_button(
		right,
		{
			text = {text = "Clear", size = 11.5, color = palette.ink},
			fill = palette.surface,
			stroke = {1.0, palette.rule},
			corner_radius = 6.0,
		},
	)
	if response_on_hover_cursor(clear_button, right, .Pointing_Hand).clicked {
		append(actions, Action_Reset_Cache{})
	}
	if pill_switch(right, &bypass, palette).changed {
		append(actions, Action_Disable_Cache(bypass))
	}
}

@(private = "file")
controls_telemetry_strip :: proc(
	self: ^Controls,
	ui: ^Ui,
	shown: ^Shown,
	palette: ^Palette,
	actions: ^[dynamic]Action,
) {
	shell := palette_shell_frame(palette)
	shell.corner_radius = 10.0
	shell.inner_margin = {10.0, 6.0}
	content := frame_begin(ui, shell)
	defer frame_end(content)
	row := ui_horizontal(content)
	row.spacing.item_spacing.x = 8.0
	badge := ui_label(row, {text = kind_name(shown.backend), size = 12.0, color = palette.ink})
	badge = ui_interact(row, badge.rect, badge.id, .Click)
	badge = response_on_hover_cursor(badge, row, .Pointing_Hand)
	if badge.clicked && len(shown.backends) > 1 {
		append(actions, Action_Set_Backend(kind_next(shown.backend)))
	}
	if self.perf_open {
		if shown.frame_report != "" {
			ui_label(row, {text = "|", size = BODY_SIZE, color = palette.rule})
			ui_label(row, {text = shown.frame_report, size = 11.0, monospace = true, color = palette.ink})
		}
		if shown.adapter != "" {
			ui_label(row, {text = "|", size = BODY_SIZE, color = palette.rule})
			ui_label(row, {text = shown.adapter, size = 11.0, color = palette.ink_muted})
		}
	}
}

@(private = "file")
controls_attribution_pill :: proc(self: ^Controls, ui: ^Ui, shown: ^Shown, palette: ^Palette) {
	shell := palette_shell_frame(palette)
	shell.corner_radius = 10.0
	shell.inner_margin = {8.0, 5.0}
	content := frame_begin(ui, shell)
	defer frame_end(content)
	row := ui_horizontal(content)
	row.spacing.item_spacing.x = 6.0
	if self.attribution_open {
		render_attributions(row, shown.attributions, palette)
	}
	tip := "Hide attribution" if self.attribution_open else "Show attribution"
	if response_on_hover_text(icon_chip(row, "i", palette, self.attribution_open), row, tip).clicked {
		self.attribution_open = !self.attribution_open
	}
}

// Where the instrument column's popover buttons are, to anchor their popovers.
@(private = "file")
Instrument_Buttons :: struct {
	tools:  Rect,
	camera: Rect,
	lod:    Rect,
}

// The top-right corner of a popover beside `button`, left of the column.
@(private = "file", require_results)
popover_corner :: proc(button: Rect) -> [2]f32 {
	return {button.min.x - 14.0, button.min.y - 4.0}
}

// An instrument-column button that opens a popover, drawn with `glyph` in
// the given color, with an accent dot when `badge`.
@(private = "file", require_results)
popover_button :: proc(
	ui: ^Ui,
	tip: string,
	open: bool,
	badge: bool,
	palette: ^Palette,
	glyph: proc(p: ^Ui_Painter, center: [2]f32, fg: Color32),
) -> Response {
	rect, resp := ui_allocate_exact_size(ui, {TOOL_BTN, TOOL_BTN}, .Click)
	resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
	resp = response_on_hover_text(resp, ui, tip)
	fill := COLOR32_TRANSPARENT
	if open {
		fill = color32_gamma_multiply(palette.accent, 0.16)
	} else if resp.hovered {
		fill = palette.hover
	}
	p := ui_painter(ui)
	ui_painter_rect_filled(&p, rect, 8.0, fill)
	glyph(&p, rect_center(rect), palette.accent if open else palette.ink)
	if badge {
		ui_painter_circle_filled(&p, {rect.max.x - 6.0, rect.min.y + 6.0}, 3.0, palette.accent)
	}
	return resp
}

// Three horizontal slider lines with knobs.
@(private = "file")
paint_sliders_glyph :: proc(p: ^Ui_Painter, center: [2]f32, fg: Color32) {
	Line :: struct {
		dy:     f32,
		knob_x: f32,
	}
	for line in ([3]Line{{-5.0, -3.5}, {0.0, 3.5}, {5.0, -1.5}}) {
		y := center.y + line.dy
		ui_painter_line_segment(p, {{center.x - 7.5, y}, {center.x + 7.5, y}}, {1.5, fg})
		ui_painter_circle_filled(p, {center.x + line.knob_x, y}, 2.1, fg)
	}
}

// A camera body with a lens and a viewfinder hump.
@(private = "file")
paint_camera_glyph :: proc(p: ^Ui_Painter, center: [2]f32, fg: Color32) {
	stroke := Stroke{1.5, fg}
	body := rect_from_center_size({center.x, center.y + 1.0}, {16.0, 11.0})
	top := body.min.y
	ui_painter_rect_stroke(p, body, 2.0, stroke, .Middle)
	ui_painter_line_segment(p, {{center.x - 3.5, top}, {center.x - 2.0, top - 2.5}}, stroke)
	ui_painter_line_segment(p, {{center.x - 2.0, top - 2.5}, {center.x + 2.0, top - 2.5}}, stroke)
	ui_painter_line_segment(p, {{center.x + 2.0, top - 2.5}, {center.x + 3.5, top}}, stroke)
	ui_painter_circle_stroke(p, rect_center(body), 3.0, stroke)
}

// A tile split in four, with one quarter split again.
@(private = "file")
paint_tiles_glyph :: proc(p: ^Ui_Painter, center: [2]f32, fg: Color32) {
	stroke := Stroke{1.5, fg}
	tile := rect_from_center_size(center, {15.0, 15.0})
	ui_painter_rect_stroke(p, tile, 2.0, stroke, .Middle)
	ui_painter_line_segment(p, {{center.x, tile.min.y}, {center.x, tile.max.y}}, stroke)
	ui_painter_line_segment(p, {{tile.min.x, center.y}, {tile.max.x, center.y}}, stroke)
	quarter := [2]f32{center.x + 3.75, center.y - 3.75}
	thin := Stroke{1.0, fg}
	ui_painter_line_segment(p, {{quarter.x, tile.min.y}, {quarter.x, center.y}}, thin)
	ui_painter_line_segment(p, {{center.x, quarter.y}, {tile.max.x, quarter.y}}, thin)
}

@(private = "file", require_results)
live_camera_field :: proc(field: mln_example_common.Camera_Field, camera: mln_example_common.Live_Camera) -> f64 {
	switch field {
	case .Pitch:
		return camera.pitch
	case .Bearing:
		return support.rem_euclid(camera.bearing + 180.0, 360.0) - 180.0
	case .Roll:
		return camera.roll
	case .Fov:
		return camera.fov
	}
	return 0.0
}

@(private = "file")
paint_map_popup :: proc(
	ctx: ^Ui_Context,
	popup: ^mln_example_common.Map_Popup,
	palette: ^Palette,
	actions: ^[dynamic]Action,
) {
	viewport := ctx.content_rect
	width := f32(264.0)
	x := support.clamp_nan(f32(popup.screen_x), GUTTER, support.max_num(rect_width(viewport) - width - GUTTER, GUTTER))
	y := support.clamp_nan(f32(popup.screen_y) - 120.0, GUTTER, support.max_num(rect_height(viewport) - 160.0, GUTTER))
	ui := area_begin(ctx, {name = "map_popup", order = .Tooltip, pivot = .Left_Top, pos = {x, y}, constrain = true})
	defer area_end(ui)
	shell := palette_shell_frame(palette)
	shell.inner_margin = {12.0, 12.0}
	content := frame_begin(ui, shell)
	defer frame_end(content)
	ui_set_width(content, width - 24.0)
	{
		row := ui_horizontal(content)
		{
			column := ui_vertical(row)
			column.spacing.item_spacing.y = 1.0
			ui_label(column, {text = popup.title, size = 13.0, color = palette.ink})
			if popup.subtitle != "" {
				ui_label(column, {text = popup.subtitle, size = 11.0, color = palette.ink_muted})
			}
		}
		right := ui_with_layout(row, {direction = .Right_To_Left, cross_align = .Min})
		if icon_chip(right, "×", palette, false).clicked {
			append(actions, Action_Clear_Popup{})
		}
	}
	if len(popup.rows) > 0 {
		ui_add_space(content, 6.0)
		hairline(content, palette.rule)
		ui_add_space(content, 6.0)
		for popup_row in popup.rows {
			row := ui_horizontal(content)
			ui_label(row, {text = popup_row.name, size = 11.0, color = palette.ink_muted})
			right := ui_with_layout(row, {direction = .Right_To_Left, cross_align = .Center})
			ui_label(right, {text = popup_row.value, size = 11.0, monospace = true, color = palette.ink})
		}
	}
}

@(private = "file")
paint_box_zoom :: proc(ctx: ^Ui_Context, corners: [2]mln_engine.Screen_Coordinate, palette: ^Palette) {
	a, b := corners[0], corners[1]
	rect := rect_from_two_pos(([2]f32)(a), ([2]f32)(b))
	painter := ui_context_layer_painter(ctx, .Background)
	ui_painter_rect(&painter, rect, 0.0, color32_gamma_multiply(palette.accent, 0.16), {1.5, palette.accent}, .Inside)
}

// Whether `(x, y)`, in the window's points, is over a control layer above
// the background, as of the last pass. Any thread may call it.
@(private, require_results)
over_controls :: proc(ctx: ^Ui_Context, x, y: f32) -> bool {
	sync.guard(&ctx.mutex)
	area := area_state_at(ctx, {x, y})
	return area != nil && area.order != .Background
}

// ---------------------------------------------------------------------------
// The toolkit, whose names and behavior are those of the egui library: a
// `Ui_Context` takes the window's `Raw_Input` and gives a `Full_Output`, and
// between them a `Ui` places widgets one after another in a region.
//
// microui gives the identities, which area is in front, the scroll area, the
// text field, the clipping and the order of what is painted. Its own commands
// are only integer rectangles, text and icons, so what the widgets paint is a
// `Shape` in the context's list, which an icon command past microui's own
// icons names, and the end of a pass flattens the commands into shapes.
//
// Positions are in points, y down, and colors are premultiplied, microui's
// too.
//
// The controls work as egui's do, by the pointer and by the keyboard, except
// where that needs more of egui than they gain from it: a label's text can't
// be selected, a widget takes the pointer only right over it, a wheel's notch
// scrolls at once, a word ends where `core:text/edit` ends it, and the text is
// microui's bitmap font, whose widths are its own and which has a box for what
// is neither ASCII nor an ASCII letter with an accent.

// An sRGB color with premultiplied alpha, as red, green, blue and alpha.
@(private)
Color32 :: distinct [4]u8

@(private)
COLOR32_TRANSPARENT :: Color32{0, 0, 0, 0}

@(private, require_results)
color32_from_rgb :: proc(r, g, b: u8) -> Color32 {
	return {r, g, b, 255}
}

// Each channel is multiplied by `a` and rounded to the nearest.
@(private, require_results)
color32_from_rgba_unmultiplied :: proc(r, g, b, a: u8) -> Color32 {
	switch a {
	case 0:
		return COLOR32_TRANSPARENT
	case 255:
		return {r, g, b, 255}
	}
	return {channel_multiply(r, a), channel_multiply(g, a), channel_multiply(b, a), a}
}

@(private, require_results)
color32_from_white_alpha :: proc(a: u8) -> Color32 {
	return {a, a, a, a}
}

@(private, require_results)
color32_from_black_alpha :: proc(a: u8) -> Color32 {
	return {0, 0, 0, a}
}

// `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa`, whose alpha is not
// premultiplied; not ok for any other text.
@(private, require_results)
color32_from_hex :: proc(text: string) -> (color: Color32, ok: bool) {
	digits := strings.trim_prefix(text, "#")
	if len(digits) == len(text) {
		return {}, false
	}
	n: [8]u8
	if len(digits) > len(n) {
		return {}, false
	}
	for i in 0 ..< len(digits) {
		switch digit := digits[i]; digit {
		case '0' ..= '9':
			n[i] = digit - '0'
		case 'a' ..= 'f':
			n[i] = digit - 'a' + 10
		case 'A' ..= 'F':
			n[i] = digit - 'A' + 10
		case:
			return {}, false
		}
	}
	switch len(digits) {
	case 3:
		return color32_from_rgb(n[0] * 17, n[1] * 17, n[2] * 17), true
	case 4:
		return color32_from_rgba_unmultiplied(n[0] * 17, n[1] * 17, n[2] * 17, n[3] * 17), true
	case 6:
		return color32_from_rgb(n[0] << 4 | n[1], n[2] << 4 | n[3], n[4] << 4 | n[5]), true
	case 8:
		return color32_from_rgba_unmultiplied(n[0] << 4 | n[1], n[2] << 4 | n[3], n[4] << 4 | n[5], n[6] << 4 | n[7]),
			true
	}
	return {}, false
}

// Every channel, alpha included, times `factor`, which is 0 or more.
@(private, require_results)
color32_gamma_multiply :: proc(self: Color32, factor: f32) -> Color32 {
	result: Color32
	for channel, i in self {
		result[i] = support.saturating_cast(u8, f32(channel) * factor + 0.5)
	}
	return result
}

// `min` is the left top corner, `max` the right bottom one.
@(private)
Rect :: struct {
	min: [2]f32,
	max: [2]f32,
}

@(private, require_results)
rect_from_min_size :: proc(min_, size: [2]f32) -> Rect {
	return {min_, min_ + size}
}

@(private, require_results)
rect_from_center_size :: proc(center, size: [2]f32) -> Rect {
	return {center - size * 0.5, center + size * 0.5}
}

// The rectangle whose opposite corners are `a` and `b`.
@(private, require_results)
rect_from_two_pos :: proc(a, b: [2]f32) -> Rect {
	return {linalg.min(a, b), linalg.max(a, b)}
}

@(private, require_results)
rect_width :: proc(self: Rect) -> f32 {
	return self.max.x - self.min.x
}

@(private, require_results)
rect_height :: proc(self: Rect) -> f32 {
	return self.max.y - self.min.y
}

@(private, require_results)
rect_center :: proc(self: Rect) -> [2]f32 {
	return (self.min + self.max) * 0.5
}

// The rectangle grown by `amount` on every side.
@(private, require_results)
rect_expand :: proc(self: Rect, amount: f32) -> Rect {
	return {self.min - amount, self.max + amount}
}

// Whether `pos` is in the rectangle, its edges included.
@(private, require_results)
rect_contains :: proc(self: Rect, pos: [2]f32) -> bool {
	return self.min.x <= pos.x && pos.x <= self.max.x && self.min.y <= pos.y && pos.y <= self.max.y
}

// The smallest rectangle of whole points around `self`, for microui.
@(private = "file", require_results)
rect_to_microui :: proc(self: Rect) -> microui.Rect {
	left := microui_coordinate(math.floor(self.min.x))
	top := microui_coordinate(math.floor(self.min.y))
	right := microui_coordinate(math.ceil(self.max.x))
	bottom := microui_coordinate(math.ceil(self.max.y))
	return {left, top, max(right - left, 0), max(bottom - top, 0)}
}

@(private = "file", require_results)
rect_from_microui :: proc(rect: microui.Rect) -> Rect {
	return rect_from_min_size({f32(rect.x), f32(rect.y)}, {f32(rect.w), f32(rect.h)})
}

// A line's width and color. The zero value draws nothing.
@(private)
Stroke :: struct {
	width: f32,
	color: Color32,
}

// Where a rectangle's stroke is, from its edge.
@(private)
Stroke_Kind :: enum {
	Inside,
	Middle,
	Outside,
}

// What the controls paint.
@(private)
Shape :: union #no_nil {
	Shape_Noop,
	Shape_Rect,
	Shape_Circle,
	Shape_Line_Segment,
	Shape_Path,
	Shape_Text,
}

// Paints nothing: it holds the place of a background until what it goes
// behind is laid out.
@(private)
Shape_Noop :: struct {}

@(private)
Shape_Rect :: struct {
	rect:          Rect,
	corner_radius: f32,
	fill:          Color32,
	stroke:        Stroke,
	stroke_kind:   Stroke_Kind,
	// How wide the edge's blur is, as of a shadow: 0 is a sharp edge.
	blur_width:    f32,
}

@(private)
Shape_Circle :: struct {
	center: [2]f32,
	radius: f32,
	fill:   Color32,
	stroke: Stroke,
}

@(private)
Shape_Line_Segment :: struct {
	points: [2][2]f32,
	stroke: Stroke,
}

// A polyline, or a polygon when `closed`, which is convex if it has a `fill`.
@(private)
Shape_Path :: struct {
	points: [dynamic][2]f32, // Owned.
	closed: bool,
	fill:   Color32,
	stroke: Stroke,
}

// A text, laid out.
@(private)
Shape_Text :: struct {
	glyphs: [dynamic]Glyph, // Owned.
	color:  Color32,
}

// One character of a laid out text. A character that microui's font lacks
// (`©`, `·`, `×` and `−` are the ones the controls show) is painted as other
// shapes.
@(private)
Glyph :: struct {
	rect: Rect,
	// Its cell of `microui.default_atlas_alpha`, in texels.
	src:  microui.Rect,
}

// A shape, and the rectangle outside of which none of it shows.
@(private)
Clipped_Shape :: struct {
	clip_rect: microui.Rect,
	shape:     Shape, // Owned.
}

// Returns memory from `allocator`; free it with `clipped_shapes_destroy`.
@(private, require_results)
clipped_shapes_clone :: proc(shapes: []Clipped_Shape, allocator := context.allocator) -> [dynamic]Clipped_Shape {
	copies := make([dynamic]Clipped_Shape, 0, len(shapes), allocator)
	for &shape in shapes {
		append(&copies, Clipped_Shape{shape.clip_rect, shape_clone(&shape.shape, allocator)})
	}
	return copies
}

// Compares field by field, as `==` would compare the padding too.
@(private, require_results)
clipped_shapes_equal :: proc(a, b: []Clipped_Shape) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &shape, i in a {
		if shape.clip_rect != b[i].clip_rect || !shape_equal(&shape.shape, &b[i].shape) {
			return false
		}
	}
	return true
}

// Frees each shape's lists and the list, all of the list's allocator.
@(private)
clipped_shapes_destroy :: proc(self: ^[dynamic]Clipped_Shape) {
	for &shape in self {
		shape_destroy(&shape.shape)
	}
	delete(self^)
	self^ = nil
}

// A button of the pointer that the controls take.
@(private)
Pointer_Button :: enum {
	Primary,
	Secondary,
	Middle,
}

@(private)
Modifier :: enum u8 {
	Alt,
	Ctrl,
	Shift,
	Command,
}

// The modifier keys that are held.
@(private)
Modifiers :: distinct bit_set[Modifier;u8]

// A key that the text field or the controls take. Command with C, X or V comes as an `Event_Copy`, `Event_Cut` or
// `Event_Paste` instead.
@(private)
Key :: enum {
	Escape,
	Tab,
	Space,
	Backspace,
	Delete,
	Enter,
	Arrow_Left,
	Arrow_Right,
	Arrow_Up,
	Arrow_Down,
	Home,
	End,
	A,
}

// What the pointer and the keyboard did, as far as the controls take it.
@(private)
Event :: union #no_nil {
	Event_Pointer_Moved,
	Event_Pointer_Button,
	Event_Pointer_Gone,
	Event_Mouse_Wheel,
	Event_Key,
	Event_Text,
	Event_Copy,
	Event_Cut,
	Event_Paste,
}

// Where the pointer is now.
@(private)
Event_Pointer_Moved :: distinct [2]f32

@(private)
Event_Pointer_Button :: struct {
	pos:       [2]f32,
	button:    Pointer_Button,
	pressed:   bool,
	modifiers: Modifiers,
}

// The pointer left the window.
@(private)
Event_Pointer_Gone :: struct {}

// How far the wheel or the trackpad scrolled, in points: a positive y scrolls
// up, towards the start of the content.
@(private)
Event_Mouse_Wheel :: struct {
	delta:     [2]f32,
	modifiers: Modifiers,
}

// `pressed` again for each repeat of a held key.
@(private)
Event_Key :: struct {
	key:       Key,
	pressed:   bool,
	modifiers: Modifiers,
}

// Typed text, without control characters.
@(private)
Event_Text :: distinct string // Owned.

@(private)
Event_Copy :: struct {}

@(private)
Event_Cut :: struct {}

// The pasteboard's text.
@(private)
Event_Paste :: distinct string // Owned.

// What happened in the window since the last input, and the window's state.
//
// The default is `raw_input_default`, not the zero value. Its events and their
// text come from its `allocator`. Crosses threads.
@(private)
Raw_Input :: struct {
	// The window's area, with its left top corner at the origin; nil when it
	// is as it was.
	screen_rect:      Maybe(Rect),
	// The window's scale factor; nil is 1.
	pixels_per_point: Maybe(f32),
	// Seconds since any one epoch; nil: a refresh of the display after the
	// last.
	time:             Maybe(f64),
	modifiers:        Modifiers,
	// Whether the window has the keyboard.
	focused:          bool,
	events:           [dynamic]Event, // Owned, as the text of each is.
	allocator:        runtime.Allocator,
}

// A focused window without events. Free it with `raw_input_destroy`.
@(private, require_results)
raw_input_default :: proc(allocator := context.allocator) -> Raw_Input {
	return {focused = true, events = make([dynamic]Event, allocator), allocator = allocator}
}

// Returns memory from `allocator`; free it with `raw_input_destroy`.
@(private, require_results)
raw_input_clone :: proc(self: ^Raw_Input, allocator := context.allocator) -> Raw_Input {
	copied := self^
	copied.allocator = allocator
	copied.events = make([dynamic]Event, 0, len(self.events), allocator)
	for event in self.events {
		append(&copied.events, event_clone(event, allocator))
	}
	return copied
}

// The input so far, whose events the caller owns: `self` keeps the window's
// scale, focus and modifiers for the next, and no events.
@(private, require_results)
raw_input_take :: proc(self: ^Raw_Input) -> Raw_Input {
	taken := self^
	self.screen_rect = nil
	self.events = make([dynamic]Event, self.allocator)
	return taken
}

// Adds `newer`, which happened after `self`: its events after `self`'s, and
// its window's state over `self`'s, but for a `screen_rect` it lacks. Takes
// ownership of `newer`, whose allocator may be another.
@(private)
raw_input_append :: proc(self: ^Raw_Input, newer: Raw_Input) {
	newer := newer
	if newer.screen_rect != nil {
		self.screen_rect = newer.screen_rect
	}
	self.pixels_per_point = newer.pixels_per_point
	self.time = newer.time
	self.modifiers = newer.modifiers
	self.focused = newer.focused
	if newer.allocator == self.allocator {
		append(&self.events, ..newer.events[:])
		clear(&newer.events)
	} else {
		for event in newer.events {
			append(&self.events, event_clone(event, self.allocator))
		}
	}
	raw_input_destroy(&newer)
}

// Drops the events and keeps the window's state, what a pass without new
// input starts from.
@(private)
raw_input_clear_events :: proc(self: ^Raw_Input) {
	for event in self.events {
		event_destroy(event, self.allocator)
	}
	clear(&self.events)
}

// Frees the events.
@(private)
raw_input_destroy :: proc(self: ^Raw_Input) {
	raw_input_clear_events(self)
	delete(self.events)
	self^ = {}
}

// A cursor that the controls ask for.
@(private)
Cursor_Icon :: enum {
	Default,
	Pointing_Hand,
	// Over a text field.
	Text,
}

// What a click or a key asks of the window's thread.
@(private)
Output_Command :: union #no_nil {
	Output_Command_Copy_Text,
	Output_Command_Open_Url,
}

// Put this text on the pasteboard.
@(private)
Output_Command_Copy_Text :: distinct string // Owned.

// Open this link in the browser.
@(private)
Output_Command_Open_Url :: distinct string // Owned.

// What the controls ask of the window after a pass. What it owns comes from its
// `allocator`. Crosses threads.
@(private)
Platform_Output :: struct {
	cursor_icon: Cursor_Icon,
	commands:    [dynamic]Output_Command, // Owned, as the text of each is.
	allocator:   runtime.Allocator,
}

// Frees the commands.
@(private)
platform_output_destroy :: proc(self: ^Platform_Output) {
	for command in self.commands {
		switch text in command {
		case Output_Command_Copy_Text:
			delete(string(text), self.allocator)
		case Output_Command_Open_Url:
			delete(string(text), self.allocator)
		}
	}
	delete(self.commands)
	self^ = {}
}

// What a pass of the controls made. It has no textures, as the one that text
// needs is microui's constant `default_atlas_alpha`.
//
// Free it with `full_output_destroy`; zero a field moved out of it.
@(private)
Full_Output :: struct {
	platform_output:  Platform_Output, // Owned.
	// In the order to paint them.
	shapes:           [dynamic]Clipped_Shape, // Owned.
	pixels_per_point: f32,
	// How soon the controls want another pass without input, as for a
	// tooltip's delay; `max(time.Duration)` when they don't.
	repaint_delay:    time.Duration,
	allocator:        runtime.Allocator,
}

// Frees the output and the shapes.
@(private)
full_output_destroy :: proc(self: ^Full_Output) {
	platform_output_destroy(&self.platform_output)
	clipped_shapes_destroy(&self.shapes)
	self^ = {}
}

// What the controls remember from pass to pass. Shared by strong
// `^Ui_Context`s.
//
// The render thread runs the passes, and only it touches what `mutex` doesn't
// guard. The window's thread asks what the pointer and the keyboard are over
// (`over_controls`, `ui_context_wants_keyboard_input`). Crosses threads.
@(private)
Ui_Context :: struct {
	using arc:          support.Arc,
	mu:                 ^microui.Context, // Owned.
	// The input of the pass that runs, or ran last.
	input:              Raw_Input, // Owned.
	// The window's area in points, and its scale, as the last input that had
	// them says.
	content_rect:       Rect,
	pixels_per_point:   f32,
	// Seconds, as `Raw_Input.time`.
	now:                f64,
	// Where the pointer is; nil outside the window.
	pointer:            Maybe([2]f32),
	// The keys that went down in this pass, repeats included.
	keys_pressed:       bit_set[Key],
	// What the pass painted, each named by an icon command of `mu`.
	shapes:             [dynamic]Clipped_Shape, // Owned.
	// The shapes of the layers behind the areas of each order.
	layers:             [Order][dynamic]int, // Owned.
	visuals:            Visuals,
	// What the pass asks of the window, and how soon it wants another.
	platform_output:    Platform_Output, // Owned.
	repaint_delay:      time.Duration,
	// The text that `Event_Paste` gave this pass, for microui's text field.
	pasted:             string, // Borrowed: valid for the pass, from `input`.
	// The part of a point that the wheel scrolled past microui's whole ones.
	scroll_rest:        f32,
	// The widget that the primary button went down on, until it goes up.
	pressed_id:         microui.Id,
	// Whether the button is down, and where and when it last went down, and
	// whether the pointer moved too far for a click since.
	primary_down:       bool,
	press_origin:       [2]f32,
	press_time:         f64,
	press_moved:        bool,
	// How many clicks in a row, up to 3, the last press is the last of.
	press_clicks:       int,
	// Whether it went down in this pass, and also up, as a click.
	pressed:            bool,
	pressed_click:      bool,
	// The widget that it went up from in this pass, down in an earlier one, and
	// whether that is a click.
	released_id:        microui.Id,
	released_click:     bool,
	// Whether any button clicked in this pass, on a widget or not.
	any_click:          bool,
	// When the pointer last moved, clicked and scrolled, which tooltips wait for.
	last_move_time:     f64,
	last_click_time:    f64,
	last_scroll_time:   f64,
	// When it clicked before that, and where it last did.
	click_time_before:  f64,
	last_click_pos:     [2]f32,
	// The widget whose tooltip showed last, in which pass and when, and whether
	// this pass has one.
	tooltip_id:         microui.Id,
	tooltip_frame:      microui.Frame_Index,
	tooltip_time:       f64,
	// When it opened, as `Area_State.opened_at`.
	tooltip_opened_at:  f64,
	tooltip_shown:      bool,
	// Which widget has the keyboard.
	focus:              Focus,
	// What a press in the text field selected, a word or all of it, which a drag
	// from it adds to; and when its text or its cursor last changed, from which
	// the cursor blinks.
	text_anchor:        [2]int,
	text_edit_time:     f64,
	// How often an area came to the front.
	raises:             i32,
	// The areas of the last pass, in the order they were laid out.
	mutex:              sync.Mutex,
	areas:              [dynamic]Area_State, // guarded by mutex
	// The last pass that ended.
	visible_frame:      microui.Frame_Index, // guarded by mutex
	// Whether a widget has the keyboard.
	wants_keyboard:     bool, // guarded by mutex
	contents_allocator: runtime.Allocator,
}

// The widget that has the keyboard, and what Tab, the arrows and Escape of a
// pass do about it. Every widget that takes the pointer can have it, in the
// order they are laid out.
@(private)
Focus :: struct {
	id:              microui.Id, // 0: none.
	// Which arrows are the widget's own.
	keeps:           bit_set[Focus_Axis],
	// The widget that had it when the pass began, and the one that gets it when
	// the next begins.
	previous:        microui.Id,
	next:            microui.Id,
	// Tab took it from the widget before: the next one gets it.
	give_to_next:    bool,
	last_interested: microui.Id,
	direction:       Focus_Direction,
	// The widgets of the pass that can have it.
	widgets:         [dynamic]Focus_Widget, // Owned.
}

@(private)
Focus_Axis :: enum {
	Horizontal,
	Vertical,
}

@(private)
Focus_Direction :: enum {
	None,
	Next,
	Previous,
	Up,
	Right,
	Down,
	Left,
}

@(private)
Focus_Widget :: struct {
	id:   microui.Id,
	rect: Rect,
}

// The colors that microui's style has no place for.
@(private)
Visuals :: struct {
	// The edges of a slider's handle, and of a text field.
	handle_strokes: [Widget_State]Stroke,
	field_strokes:  [Widget_State]Stroke,
	tooltip_shadow: Shadow,
}

// What the pointer or the keyboard does to a widget.
@(private)
Widget_State :: enum {
	Inactive,
	Hovered,
	Active,
}

// Where an area was in the last pass that laid it out.
@(private)
Area_State :: struct {
	name:         string, // A constant.
	order:        Order,
	rect:         Rect,
	// The pass that laid it out: an area that the last pass left out doesn't
	// take the pointer, but opens again with its size.
	frame:        microui.Frame_Index,
	// Whether it takes the pointer: not while the first pass measures it.
	interactable: bool,
	// The count of `Ui_Context.raises` when it last came to the front: the larger
	// is in front of the others of its order.
	raised:       i32,
	// When it opened, in the seconds of `Ui_Context.time_`: it fades in.
	opened_at:    f64,
}

// Returns a strong reference: share it with `support.arc_clone` and free it
// with `support.arc_release`. Any thread may free to `allocator`.
@(private, require_results)
ui_context_create :: proc(allocator := context.allocator) -> ^Ui_Context {
	self := support.arc_create(
		Ui_Context {
			mu = new(microui.Context, allocator),
			input = raw_input_default(allocator),
			// Until the window says.
			content_rect = {{0.0, 0.0}, {10000.0, 10000.0}},
			pixels_per_point = 1.0,
			shapes = make([dynamic]Clipped_Shape, allocator),
			repaint_delay = max(time.Duration),
			last_move_time = math.NEG_INF_F64,
			last_click_time = math.NEG_INF_F64,
			last_scroll_time = math.NEG_INF_F64,
			click_time_before = math.NEG_INF_F64,
			focus = {widgets = make([dynamic]Focus_Widget, allocator)},
			tooltip_time = math.NEG_INF_F64,
			areas = make([dynamic]Area_State, allocator),
			contents_allocator = allocator,
		},
		ui_context_destroy,
		allocator,
	)
	for &layer in self.layers {
		layer = make([dynamic]int, allocator)
	}
	mu := self.mu
	microui.init(mu, microui_set_clipboard, microui_get_clipboard, self)
	// Its undo steps would else come from no allocator.
	textedit.init(&mu.textbox_state, allocator, allocator)
	mu.text_width = microui_text_width
	mu.text_height = microui_text_height
	mu.style.padding = 0
	mu.style.spacing = 0
	mu.style.scrollbar_size = 6
	mu.style.thumb_size = 12
	microui.input_mouse_move(mu, -MICROUI_LIMIT, -MICROUI_LIMIT)
	return self
}

// Frees what the context owns.
@(private)
ui_context_destroy :: proc(self: ^Ui_Context) {
	if self.mu == nil {
		return
	}
	textedit.destroy(&self.mu.textbox_state)
	free(self.mu, self.contents_allocator)
	raw_input_destroy(&self.input)
	clipped_shapes_destroy(&self.shapes)
	for &layer in self.layers {
		delete(layer)
		layer = nil
	}
	platform_output_destroy(&self.platform_output)
	delete(self.focus.widgets)
	delete(self.areas)
}

// Begins a pass, in which the caller lays the controls out, with `input` as
// the input since the last pass. End it with `ui_context_end_pass`, whose
// output is in memory from `allocator`. Takes ownership of `input`.
@(private)
ui_context_begin_pass :: proc(self: ^Ui_Context, input: Raw_Input, allocator := context.allocator) {
	for &shape in self.shapes {
		shape_destroy(&shape.shape)
	}
	clear(&self.shapes)
	for &layer in self.layers {
		clear(&layer)
	}
	platform_output_destroy(&self.platform_output)
	self.platform_output = {
		commands  = make([dynamic]Output_Command, allocator),
		allocator = allocator,
	}
	self.repaint_delay = max(time.Duration)
	self.pasted = ""
	self.tooltip_shown = false
	raw_input_destroy(&self.input)
	self.input = input
	ui_context_take_input(self)
	focus_begin_pass(&self.focus, self.input.events[:])
	microui.begin(self.mu)
}

// Ends the pass that `ui_context_begin_pass` began. Returns memory from the
// allocator given there; free it with `full_output_destroy`.
@(private, require_results)
ui_context_end_pass :: proc(self: ^Ui_Context) -> Full_Output {
	mu := self.mu
	allocator := self.platform_output.allocator
	microui.end(mu)
	focus_end_pass(&self.focus)

	{
		sync.guard(&self.mutex)
		self.visible_frame = mu.frame
		self.wants_keyboard = self.focus.id != 0
	}
	output := Full_Output {
		platform_output  = self.platform_output,
		shapes           = ui_context_take_shapes(self, allocator),
		pixels_per_point = self.pixels_per_point,
		repaint_delay    = self.repaint_delay,
		allocator        = allocator,
	}
	self.platform_output = {}
	return output
}

// Whether a key that goes down is the controls', as one of them has the
// keyboard. Any thread may call it.
@(private, require_results)
ui_context_wants_keyboard_input :: proc(self: ^Ui_Context) -> bool {
	sync.guard(&self.mutex)
	return self.wants_keyboard
}

// Where the area `name` was in the last pass that laid it out; not ok when none
// did. Any thread may call it.
@(private, require_results)
ui_context_area_rect :: proc(self: ^Ui_Context, name: string) -> (rect: Rect, ok: bool) {
	sync.guard(&self.mutex)
	for area in self.areas {
		if area.name == name {
			return area.rect, true
		}
	}
	return {}, false
}

// How often `key` went down in this pass, repeats included.
@(private = "file", require_results)
ui_context_key_presses :: proc(self: ^Ui_Context, key: Key) -> int {
	count := 0
	for event in self.input.events {
		if e, ok := event.(Event_Key); ok && e.pressed && e.key == key {
			count += 1
		}
	}
	return count
}

// Asks for another pass in `delay`, or sooner.
@(private)
ui_context_request_repaint_after :: proc(self: ^Ui_Context, delay: time.Duration) {
	self.repaint_delay = min(self.repaint_delay, max(delay, 0))
}

// Paints in `order`, behind its areas, over the whole window.
@(private, require_results)
ui_context_layer_painter :: proc(self: ^Ui_Context, order: Order) -> Ui_Painter {
	return {ctx = self, order = order, in_layer = true, clip_rect = rect_to_microui(self.content_rect), opacity = 1.0}
}

// Which areas are in front of which. Nothing in the background takes the
// pointer.
@(private)
Order :: enum {
	Background,
	Foreground,
	Tooltip,
}

// The point of a rectangle that a position is of.
@(private)
Align2 :: enum {
	Left_Top,
	Right_Top,
	Left_Bottom,
	Right_Bottom,
	Center_Center,
}

// A floating part of the window, as large as what it holds was in the pass
// before.
@(private)
Area :: struct {
	name:      string, // A constant, unique among the areas.
	order:     Order,
	// The corner of the area that is at `pos`.
	pivot:     Align2,
	pos:       [2]f32,
	// Moves the area into the window where it would reach out of it.
	constrain: bool,
}

// The area whose corner `align` is `offset` from that corner of the window,
// kept inside it.
@(private, require_results)
area_anchored :: proc(ctx: ^Ui_Context, name: string, align: Align2, offset: [2]f32, order: Order) -> Area {
	window := ctx.content_rect
	corner := window.min + align2_factor(align) * (window.max - window.min)
	return {name = name, order = order, pivot = align, pos = corner + offset, constrain = true}
}

// Starts the area, whose contents go in the returned `Ui`, valid until
// `area_end`.
@(private, require_results)
area_begin :: proc(ctx: ^Ui_Context, area: Area) -> ^Ui {
	mu := ctx.mu
	window := ctx.content_rect
	// An area without a size yet is laid out unseen, to measure it.
	size := [2]f32{min(600.0, rect_width(window)), min(400.0, rect_height(window))}
	measuring := true
	raised: i32
	opened_at: f64
	{
		sync.guard(&ctx.mutex)
		state := area_state(ctx, area.name)
		if state == nil {
			append(
				&ctx.areas,
				Area_State{name = area.name, rect = {area.pos, area.pos}, frame = ctx.visible_frame - 1},
			)
			state = &ctx.areas[len(ctx.areas) - 1]
		} else {
			measuring = false
			size = state.rect.max - state.rect.min
		}
		if measuring || state.frame < ctx.visible_frame {
			ctx.raises += 1
			state.raised = ctx.raises
			state.opened_at = ctx.now
		}
		state.order = area.order
		state.interactable = !measuring
		state.frame = mu.frame
		raised = state.raised
		opened_at = state.opened_at
	}

	factor := align2_factor(area.pivot)
	rect := rect_from_min_size(area.pos - factor * size, size)
	if area.constrain {
		rect = rect_constrain(rect, window)
	}
	scale := ctx.pixels_per_point
	left_top := linalg.round(rect.min * scale) / scale
	rect = rect_from_min_size(left_top, size)

	container := microui.get_container(mu, area.name)
	container.rect = rect_to_microui(rect)
	container.zindex = i32(area.order) << AREA_ORDER_SHIFT + raised - AREA_ZINDEX_BASE
	microui.begin_window(mu, area.name, container.rect, {.NO_FRAME, .NO_TITLE, .NO_RESIZE, .NO_SCROLL, .NO_CLOSE})
	// Its contents may reach out of the size it had, but not out of the window.
	mu.clip_stack.items[mu.clip_stack.idx - 1] = {} if measuring else rect_to_microui(window)

	ui := new(Ui, context.temp_allocator)
	ui^ = {
		ctx = ctx,
		id = mu.id_stack.items[mu.id_stack.idx - 1],
		spacing = {item_spacing = {8.0, 3.0}, slider_width = 100.0},
		enabled = true,
		area = area,
		opacity = fade_in(ctx, opened_at),
	}
	ui.area.pos = left_top + factor * size
	ui_set_region(ui, rect, {direction = .Top_Down})
	return ui
}

@(private)
area_end :: proc(content: ^Ui) {
	ctx := content.ctx
	microui.end_window(ctx.mu)
	size := content.min_rect.max - content.min_rect.min
	changed: bool
	{
		sync.guard(&ctx.mutex)
		if state := area_state(ctx, content.area.name); state != nil {
			changed = !state.interactable || state.rect.max - state.rect.min != size
			state.rect = rect_from_min_size(content.area.pos - align2_factor(content.area.pivot) * size, size)
		}
	}
	if changed {
		// It is where its old size put it.
		ui_context_request_repaint_after(ctx, 0)
	}
}

// The direction in which a `Ui` places its widgets.
@(private)
Direction :: enum {
	Top_Down,
	Left_To_Right,
	Right_To_Left,
}

// Where a widget is across its `Ui`'s direction.
@(private)
Align :: enum {
	Min,
	Center,
	Max,
}

// How a `Ui` places its widgets.
@(private)
Layout :: struct {
	direction:   Direction,
	cross_align: Align,
	// Goes on in another row where a widget doesn't fit in one.
	wrap:        bool,
}

// The gaps between a `Ui`'s widgets, and how wide a slider is.
@(private)
Spacing :: struct {
	item_spacing: [2]f32,
	slider_width: f32,
}

// A region that widgets are placed in one after another. One lives in temp
// memory, from the proc that starts it (`area_begin`, `frame_begin`,
// `ui_horizontal`, ..) to the one that ends it, and only the innermost places
// widgets.
@(private)
Ui :: struct {
	ctx:       ^Ui_Context, // Borrowed: valid for the pass.
	parent:    ^Ui, // Borrowed: valid until this one ends; nil for an area's.
	layout:    Layout,
	spacing:   Spacing,
	// Whether its widgets take the pointer.
	enabled:   bool,
	// Where widgets may go: its size is a wish, which they may exceed.
	max_rect:  Rect,
	// What the widgets so far take.
	min_rect:  Rect,
	// The row or the column that the next widget goes in, from where it goes on
	// without end.
	cursor:    Rect,
	// What tells its widgets from those of others.
	id:        microui.Id,
	// How many widgets have an identity by their number.
	next_auto: int,
	// Of a `Ui` that `area_begin` started: `area.pos` is where its pivot is, and
	// `opacity` is how far the area has faded in.
	area:      Area,
	opacity:   f32,
	// Of one that `scroll_area_begin` started: the part of it that shows.
	view:      Rect,
	// Of one that `frame_begin` started: what `frame_paint` paints, and the
	// first of two shapes that keep its place behind the contents: the shadow
	// and the background.
	frame:     Frame,
	frame_at:  int,
}

// How far the contents are from the left and right sides, and from the top and
// the bottom.
@(private)
Margin :: struct {
	x: f32,
	y: f32,
}

// A shadow behind a rectangle.
@(private)
Shadow :: struct {
	offset: [2]f32,
	blur:   f32,
	spread: f32,
	color:  Color32,
}

// The shadow of `rect`.
@(private = "file", require_results)
shadow_shape :: proc(shadow: Shadow, rect: Rect, corner_radius: f32) -> Shape_Rect {
	return {
		rect = rect_expand({rect.min + shadow.offset, rect.max + shadow.offset}, shadow.spread),
		corner_radius = corner_radius + shadow.spread,
		fill = shadow.color,
		blur_width = shadow.blur,
	}
}

// A background around what it holds. The zero value paints nothing.
@(private)
Frame :: struct {
	inner_margin:  Margin,
	fill:          Color32,
	stroke:        Stroke,
	corner_radius: f32,
	shadow:        Shadow,
}

// Starts a frame, whose contents go in the returned `Ui`, valid until
// `frame_end`. What `content.frame` is when `frame_paint` runs is what is
// painted.
@(private, require_results)
frame_begin :: proc(ui: ^Ui, frame: Frame) -> ^Ui {
	painter := ui_painter(ui)
	frame_at := ui_painter_add(&painter, Shape_Noop{}) // The shadow.
	ui_painter_add(&painter, Shape_Noop{})
	outer := ui_available_rect(ui)
	margin := [2]f32{frame.inner_margin.x, frame.inner_margin.y} + frame.stroke.width
	inner := Rect{outer.min + margin, outer.max - margin}
	inner.max = linalg.max(inner.max, inner.min)
	content := ui_child(ui, inner, ui.layout)
	content.frame = frame
	content.frame_at = frame_at
	return content
}

// Places the frame, as large as its contents, in the `Ui` it is in. The
// response only has the rectangle and an identity.
@(private)
frame_allocate_space :: proc(content: ^Ui) -> Response {
	rect := ui_advance_after_rect(content.parent, frame_outer_rect(content))
	return {rect = rect, id = content.id, enabled = content.parent.enabled}
}

// Paints the shadow, the fill and the stroke, behind the contents.
@(private)
frame_paint :: proc(content: ^Ui) {
	frame := content.frame
	rect := frame_outer_rect(content)
	painter := ui_painter(content.parent)
	if frame.shadow != {} {
		ui_painter_set(&painter, content.frame_at, shadow_shape(frame.shadow, rect, frame.corner_radius))
	}
	if frame.fill != COLOR32_TRANSPARENT || frame.stroke != {} {
		ui_painter_set(
			&painter,
			content.frame_at + 1,
			Shape_Rect {
				rect = rect,
				corner_radius = frame.corner_radius,
				fill = frame.fill,
				stroke = frame.stroke,
				stroke_kind = .Inside,
			},
		)
	}
}

// Paints and places the frame: `frame_paint` and `frame_allocate_space`.
@(private)
frame_end :: proc(content: ^Ui) -> Response {
	frame_paint(content)
	return frame_allocate_space(content)
}

// Starts a column that scrolls when its contents are taller than
// `max_height`, and is only as tall as they are when they aren't; the contents
// go in the returned `Ui`, valid until `scroll_area_end`. `name` tells it from
// the others of its area.
@(private, require_results)
scroll_area_begin :: proc(ui: ^Ui, name: string, max_height: f32) -> ^Ui {
	mu := ui.ctx.mu
	available := ui_available_rect(ui)
	view := rect_from_min_size(available.min, {rect_width(available), support.max_num(max_height, 0.0)})
	microui.layout_set_next(mu, rect_to_microui(view), false)
	// The bar only shows to a pointer over the column, or that took it
	// from there.
	thumb := mu.style.colors[.SCROLL_THUMB]
	if !ui_pointer_over(ui, view) && !(ui.ctx.primary_down && rect_contains(view, ui.ctx.press_origin)) {
		mu.style.colors[.SCROLL_THUMB] = {}
	}
	microui.begin_panel(mu, name, {.NO_FRAME})
	mu.style.colors[.SCROLL_THUMB] = thumb
	scroll := f32(microui.get_current_container(mu).scroll.y)
	content := ui_child(
		ui,
		rect_from_min_size({view.min.x, view.min.y - scroll}, {rect_width(view), math.INF_F32}),
		{direction = .Top_Down},
	)
	content.view = view
	return content
}

@(private)
scroll_area_end :: proc(content: ^Ui) {
	mu := content.ctx.mu
	height := max(content.min_rect.max.y - content.max_rect.min.y, 0.0)
	width := content.min_rect.max.x - content.max_rect.min.x
	layout := microui.get_layout(mu)
	layout.max = {layout.body.x, layout.body.y + microui_coordinate(math.ceil(height))}
	microui.end_panel(mu)
	view := content.view
	ui_advance_after_rect(
		content.parent,
		rect_from_min_size(view.min, {max(rect_width(view), width), min(height, rect_height(view))}),
	)
}

// Ends a `Ui` that `ui_horizontal` and the like started, and places it in its
// parent. They run it at the end of the block that calls them.
@(private)
ui_end :: proc(child: ^Ui) {
	ui_advance_after_rect(child.parent, child.min_rect)
}

// A row: `{row := ui_horizontal(ui); ui_label(row, ..)}`.
@(private, require_results, deferred_out = ui_end)
ui_horizontal :: proc(ui: ^Ui) -> ^Ui {
	return ui_row(ui, false)
}

// Rows, each as many widgets as fit.
@(private, require_results, deferred_out = ui_end)
ui_horizontal_wrapped :: proc(ui: ^Ui) -> ^Ui {
	return ui_row(ui, true)
}

// A column.
@(private, require_results, deferred_out = ui_end)
ui_vertical :: proc(ui: ^Ui) -> ^Ui {
	return ui_child(ui, ui_available_rect(ui), {direction = .Top_Down})
}

// The rest of the row or the column, laid out by `layout`.
@(private, require_results, deferred_out = ui_end)
ui_with_layout :: proc(ui: ^Ui, layout: Layout) -> ^Ui {
	return ui_child(ui, ui_available_rect(ui), layout)
}

// Widgets that take the pointer only when `enabled`, and else are dim.
@(private, require_results, deferred_out = ui_end)
ui_add_enabled_ui :: proc(ui: ^Ui, enabled: bool) -> ^Ui {
	child := ui_child(ui, ui_available_rect(ui), ui.layout)
	child.enabled &&= enabled
	return child
}

// `count` columns of one width beside each other, valid until
// `ui_columns_end`.
@(private, require_results)
ui_columns_begin :: proc(ui: ^Ui, count: int) -> []Ui {
	columns := make([]Ui, max(count, 1), context.temp_allocator)
	gaps := ui.spacing.item_spacing.x * f32(len(columns) - 1)
	width := max((ui_available_width(ui) - gaps) / f32(len(columns)), 0.0)
	for &column, i in columns {
		x := ui.cursor.min.x + f32(i) * (width + ui.spacing.item_spacing.x)
		rect := Rect{{x, ui.cursor.min.y}, {x + width, ui.max_rect.max.y}}
		column = ui_child(ui, rect, {direction = .Top_Down})^
		ui_set_width(&column, width)
	}
	return columns
}

@(private)
ui_columns_end :: proc(columns: []Ui) {
	if len(columns) == 0 {
		return
	}
	ui := columns[0].parent
	size: [2]f32
	for column in columns {
		size.x = max(size.x, rect_width(column.min_rect))
		size.y = max(size.y, rect_height(column.min_rect))
	}
	size.x = size.x * f32(len(columns)) + ui.spacing.item_spacing.x * f32(len(columns) - 1)
	size.x = max(size.x, ui_available_width(ui))
	ui_advance_after_rect(ui, rect_from_min_size(ui.cursor.min, size))
}

// Starts a part of at least `size`, laid out by `layout`; `ui_allocate_ui_end`
// places it in its parent.
@(private, require_results)
ui_allocate_ui_begin :: proc(ui: ^Ui, size: [2]f32, layout: Layout) -> ^Ui {
	frame := ui_next_frame(ui, size)
	return ui_child(ui, layout_align_within(ui.layout, size, frame), layout)
}

// The response only has the rectangle and an identity.
@(private)
ui_allocate_ui_end :: proc(content: ^Ui) -> Response {
	ui_end(content)
	return {rect = content.min_rect, id = content.id, enabled = content.parent.enabled}
}

// How wide the next widget may be.
@(private, require_results)
ui_available_width :: proc(ui: ^Ui) -> f32 {
	if ui.layout.wrap && ui.layout.direction != .Top_Down {
		return rect_width(ui.max_rect)
	}
	return rect_width(layout_available(ui.layout, ui.cursor, ui.max_rect))
}

// Makes `ui` exactly this wide.
@(private)
ui_set_width :: proc(ui: ^Ui, width: f32) {
	if width > 0.0 {
		rect := ui_next_widget_space(ui, {width, 0.0})
		ui.min_rect = rect_include_x(ui.min_rect, rect.min.x, rect.max.x)
		ui.max_rect = rect_include_x(ui.max_rect, rect.min.x, rect.max.x)
		ui.cursor = rect_include_x(ui.cursor, rect.min.x, rect.max.x)
	}
	rect := ui_next_widget_space(ui, {max(width, 0.0), 0.0})
	ui.max_rect.min.x = rect.min.x
	ui.max_rect.max.x = rect.max.x
	ui.max_rect = rect_union(ui.max_rect, ui.min_rect) // Not less than what is there.
	ui.cursor.min.x = ui.max_rect.min.x
	ui.cursor.max.x = ui.max_rect.max.x
}

@(private)
ui_add_space :: proc(ui: ^Ui, amount: f32) {
	switch ui.layout.direction {
	case .Left_To_Right:
		ui.cursor.min.x += amount
		x := ui.cursor.min.x
		ui.min_rect = rect_include_x(ui.min_rect, x, x)
		ui.max_rect = rect_include_x(ui.max_rect, x, x)
	case .Right_To_Left:
		ui.cursor.max.x -= amount
		x := ui.cursor.max.x
		ui.min_rect = rect_include_x(ui.min_rect, x, x)
		ui.max_rect = rect_include_x(ui.max_rect, x, x)
	case .Top_Down:
		ui.cursor.min.y += amount
		y := ui.cursor.min.y
		ui.min_rect = rect_include_y(ui.min_rect, y, y)
		ui.max_rect = rect_include_y(ui.max_rect, y, y)
	}
}

// What a widget takes of the pointer.
@(private)
Sense :: enum {
	Hover,
	Click,
	Drag,
}

// What the pointer and the keyboard did to a widget in this pass.
@(private)
Response :: struct {
	rect:    Rect,
	id:      microui.Id,
	// Whether the widget takes the pointer at all.
	enabled: bool,
	// The pointer is over it, and over nothing in front of it.
	hovered: bool,
	// It has the keyboard.
	focused: bool,
	// The primary button went down and up on it, or Space or Enter went down
	// while it has the keyboard.
	clicked: bool,
	// It changed the value it edits.
	changed: bool,
}

// Places a widget of `size`, whose identity is its number in `ui`.
@(private)
ui_allocate_exact_size :: proc(ui: ^Ui, size: [2]f32, sense: Sense) -> (rect: Rect, response: Response) {
	frame := ui_next_frame(ui, size)
	rect = layout_align_within(ui.layout, size, frame)
	ui_advance_after_rects(ui, frame, rect)
	return rect, ui_interact(ui, rect, ui_next_id(ui), sense)
}

// What the pointer and the keyboard do in `rect`, which something already
// placed takes.
@(private, require_results)
ui_interact :: proc(ui: ^Ui, rect: Rect, id: microui.Id, sense: Sense) -> Response {
	ctx := ui.ctx
	response := Response {
		rect    = rect,
		id      = id,
		enabled = ui.enabled,
	}
	if ui.enabled && sense != .Hover {
		focus_interested(&ctx.focus, id, rect)
	} else if ctx.focus.id == id {
		ctx.focus.id = 0
	}
	if !ui.enabled {
		return response
	}
	response.focused = ctx.focus.id == id
	by_key := response.focused && ctx.keys_pressed & {.Space, .Enter} != {}
	if ui_pointer_over(ui, rect) {
		// While the button is down, only what it went down on is hovered.
		response.hovered = ctx.pressed_id == 0 || ctx.pressed_id == id
		if response.hovered && sense != .Hover && ctx.pressed {
			ctx.pressed_id = id
		}
		response.clicked =
			response.hovered &&
			sense == .Click &&
			(ctx.released_id == id && ctx.released_click || ctx.pressed_id == id && ctx.pressed_click)
	}
	response.clicked ||= by_key && sense == .Click
	if response.focused && ctx.any_click && !response.hovered {
		ctx.focus.id = 0
		response.focused = false
	}
	return response
}

// The identity `name` in `ui`.
@(private, require_results)
ui_make_id :: proc(ui: ^Ui, name: string) -> microui.Id {
	return ui_hash_id(ui, transmute([]u8)name)
}

@(private, require_results)
response_on_hover_cursor :: proc(self: Response, ui: ^Ui, cursor: Cursor_Icon) -> Response {
	if self.hovered {
		ui.ctx.platform_output.cursor_icon = cursor
	}
	return self
}

// Shows `text` by the pointer once it has rested on the widget.
@(private, require_results)
response_on_hover_text :: proc(self: Response, ui: ^Ui, text: string) -> Response {
	if self.enabled && self.hovered {
		tooltip_show(self, ui, text)
	}
	return self
}

// `response_on_hover_text` for a widget that isn't enabled.
@(private, require_results)
response_on_disabled_hover_text :: proc(self: Response, ui: ^Ui, text: string) -> Response {
	if !self.enabled && ui_pointer_over(ui, self.rect) {
		tooltip_show(self, ui, text)
	}
	return self
}

// A text and how it looks. All of it is microui's one font, scaled to `size`,
// and `monospace` gives every character one width.
@(private)
Rich_Text :: struct {
	text:      string, // Borrowed: valid for the call.
	// Points.
	size:      f32,
	monospace: bool,
	color:     Color32,
}

// How wide `text` is on one line, and how tall the line is.
@(private, require_results)
rich_text_size :: proc(text: Rich_Text) -> [2]f32 {
	width: f32
	for character in text.text {
		width += character_advance(character_layout(character), text)
	}
	// Rounded up: a text must fit where its own size puts it.
	return {math.ceil(width * UI_GRID) / UI_GRID, rich_text_row_height(text.size)}
}

// `text` broken where it doesn't fit in the width that `ui` has left, but on
// one line in a row that doesn't wrap.
@(private)
ui_label :: proc(ui: ^Ui, text: Rich_Text) -> Response {
	return ui_text(ui, text, .Hover)
}

// A label that opens `url` when it is clicked.
@(private)
ui_hyperlink_to :: proc(ui: ^Ui, text: Rich_Text, url: string) -> Response {
	response := response_on_hover_cursor(ui_text(ui, text, .Click), ui, .Pointing_Hand)
	if response.hovered || response.focused {
		painter := ui_painter(ui)
		y := response.rect.max.y - 1.0
		points := [2][2]f32{{response.rect.min.x, y}, {response.rect.max.x, y}}
		ui_painter_line_segment(&painter, points, {1.0, style_color(ui.ctx, .BUTTON_FOCUS)})
	}
	if response.clicked {
		output := &ui.ctx.platform_output
		append(&output.commands, Output_Command_Open_Url(strings.clone(url, output.allocator)))
	}
	return response
}

// A button.
@(private)
Button :: struct {
	text:          Rich_Text,
	fill:          Color32,
	stroke:        Stroke,
	corner_radius: f32,
	// At least this large, with its text in the middle.
	min_size:      [2]f32,
}

@(private)
ui_button :: proc(ui: ^Ui, button: Button) -> Response {
	text_size := rich_text_size(button.text)
	size := [2]f32 {
		max(text_size.x + 2.0 * BUTTON_PADDING.x, button.min_size.x),
		max(text_size.y + 2.0 * BUTTON_PADDING.y, button.min_size.y, INTERACT_HEIGHT),
	}
	rect, response := ui_allocate_exact_size(ui, size, .Click)
	painter := ui_painter(ui)
	if button.fill != COLOR32_TRANSPARENT || button.stroke != {} {
		ui_painter_rect(&painter, rect, button.corner_radius, button.fill, button.stroke, .Inside)
	}
	ui_painter_text(&painter, rect_center(rect), .Center_Center, button.text)
	return response
}

// A slider of `ui.spacing.slider_width` from `low` to `high`, without its
// value. Only a drag, a click or an arrow while it has the keyboard changes
// `value`, to a multiple of `step` from `low` near a round number; a `value`
// between two steps stays as it is.
@(private)
ui_slider :: proc(ui: ^Ui, value: ^f64, low, high, step: f64) -> Response {
	HANDLE_RADIUS :: f32(8.0)
	HANDLE_HALF_WIDTH :: HANDLE_RADIUS * 0.75
	RAIL_RADIUS :: f32(4.0)

	ctx := ui.ctx
	rect, response := ui_allocate_exact_size(ui, {ui.spacing.slider_width, INTERACT_HEIGHT}, .Drag)
	left := rect.min.x + HANDLE_HALF_WIDTH
	track := max(rect.max.x - HANDLE_HALF_WIDTH - left, 0.0)

	Track :: struct {
		length:          f32,
		low, high, step: f64,
	}
	set :: proc(value: ^f64, wanted: f64, track: Track, response: ^Response) {
		next := support.clamp_nan(wanted, track.low, track.high)
		if track.step > 0.0 {
			next = track.low + math.round((next - track.low) / track.step) * track.step
		}
		response.changed ||= next != value^
		value^ = next
	}
	// The value nearest to `x` points along the track, or a rounder one that is
	// as far as `aim_radius` from it.
	value_near :: proc(x, aim_radius: f32, track: Track) -> f64 {
		return best_in_range(
			slider_value_at(x - aim_radius, track.length, track.low, track.high),
			slider_value_at(x + aim_radius, track.length, track.low, track.high),
		)
	}
	// An empty range is in the middle.
	position :: proc(value: f64, track: Track) -> f32 {
		if track.high <= track.low {
			return 0.5
		}
		return f32(clamp((value - track.low) / (track.high - track.low), 0.0, 1.0))
	}

	line := Track{track, low, high, step}
	// A click within one pass isn't a drag.
	held := ui.enabled && (ctx.pressed_id == response.id && ctx.primary_down || ctx.released_id == response.id)
	if pointer, ok := ctx.pointer.?; ok && held {
		// As far as a pixel off the pointer, to find a round value there.
		set(value, value_near(pointer.x - left, 1.0 / ctx.pixels_per_point, line), line, &response)
	}
	if response.focused {
		ctx.focus.keeps = {.Horizontal}
		steps := ui_context_key_presses(ctx, .Arrow_Right) - ui_context_key_presses(ctx, .Arrow_Left)
		if steps != 0 {
			next := value^ + f64(steps) * step
			if step <= 0.0 {
				// A point along the track each, within which `value` isn't.
				next = value_near(position(value^, line) * track + f32(steps), 0.49, line)
			}
			set(value, next, line, &response)
		}
	}

	painter := ui_painter(ui)
	center := rect_center(rect)
	rail := Rect{{rect.min.x, center.y - RAIL_RADIUS}, {rect.max.x, center.y + RAIL_RADIUS}}
	ui_painter_rect_filled(&painter, rail, WIDGET_CORNER_RADIUS, style_color(ctx, .BUTTON))
	handle := rect_from_center_size(
		{left + position(value^, line) * track, center.y},
		{2.0 * HANDLE_HALF_WIDTH, 2.0 * HANDLE_RADIUS},
	)
	state := Widget_State.Inactive
	fill := style_color(ctx, .BUTTON)
	if held || response.focused {
		state, fill = .Active, style_color(ctx, .BUTTON_FOCUS)
	} else if response.hovered {
		state, fill = .Hovered, style_color(ctx, .BUTTON_HOVER)
	}
	ui_painter_rect(&painter, handle, WIDGET_CORNER_RADIUS, fill, ctx.visuals.handle_strokes[state], .Inside)
	return response
}

// A text field of one line, which edits the UTF-8 text `buffer` with microui's
// `textbox_raw`. An empty one shows `hint`.
@(private)
ui_text_edit_singleline :: proc(
	ui: ^Ui,
	buffer: ^[dynamic]u8,
	hint: string,
	desired_width: f32,
	margin: Margin,
) -> Response {
	ctx := ui.ctx
	mu := ctx.mu
	font := new(Rich_Text, context.temp_allocator)
	font^ = {
		size  = BODY_SIZE,
		color = style_color(ctx, .TITLE_TEXT),
	}
	width := min(max(desired_width, 24.0) + 2.0 * margin.x, max(ui_available_width(ui), 0.0))
	size := [2]f32{width, rich_text_row_height(font.size) + 2.0 * margin.y}
	rect, response := ui_allocate_exact_size(ui, size, .Click)
	response = response_on_hover_cursor(response, ui, .Text)
	// Its Space and Enter are no clicks.
	response.clicked &&= ctx.released_click || ctx.pressed_click
	painter := ui_painter(ui)
	background := ui_painter_add(&painter, Shape_Noop{})
	before := strings.clone(string(buffer[:]), context.temp_allocator)

	old_font, old_padding := mu.style.font, mu.style.padding
	mu.style.font = microui.Font(font)
	mu.style.padding = microui_coordinate(margin.x)
	if ctx.pressed && response.hovered {
		// microui only learns what is under the pointer while no button is
		// down, and this one came with the move to it.
		mu.hover_id = response.id
	}
	text_box_input(ctx, buffer, response.id, rect_to_microui(rect))
	mu.style.font, mu.style.padding = old_font, old_padding

	response.focused = ctx.focus.id == response.id
	state := Widget_State.Inactive
	if response.focused {
		state = .Active
	} else if response.hovered {
		state = .Hovered
	}
	ui_painter_set(
		&painter,
		background,
		Shape_Rect {
			rect = rect,
			corner_radius = WIDGET_CORNER_RADIUS,
			fill = style_color(ctx, .BASE),
			stroke = ctx.visuals.field_strokes[state],
			stroke_kind = .Inside,
		},
	)
	if len(buffer) == 0 {
		font.text = hint
		ui_painter_text(&painter, rect.min + {margin.x, margin.y}, .Left_Top, font^)
	}
	response.changed = string(buffer[:]) != before
	return response
}

// Paints in one area, or in a layer behind them, over what is already there.
@(private)
Ui_Painter :: struct {
	ctx:       ^Ui_Context, // Borrowed: valid for the pass.
	order:     Order,
	// Whether it paints behind the areas of `order`.
	in_layer:  bool,
	clip_rect: microui.Rect,
	// What the colors are multiplied by: less than 1 where nothing is enabled,
	// and in an area that fades in.
	opacity:   f32,
}

@(private, require_results)
ui_painter :: proc(ui: ^Ui) -> Ui_Painter {
	root := ui_root(ui)
	return {
		ctx = ui.ctx,
		order = root.area.order,
		clip_rect = microui.get_clip_rect(ui.ctx.mu),
		opacity = root.opacity * (1.0 if ui.enabled else DISABLED_OPACITY),
	}
}

// Paints `shape`, and returns where it is in the context's list, for
// `ui_painter_set`. Takes ownership of `shape`, whose lists come from the
// context's `contents_allocator`.
@(private)
ui_painter_add :: proc(self: ^Ui_Painter, shape: Shape) -> int {
	ctx := self.ctx
	index := len(ctx.shapes)
	append(&ctx.shapes, Clipped_Shape{self.clip_rect, shape_fade(shape, self.opacity)})
	if self.clip_rect.w <= 0 || self.clip_rect.h <= 0 {
		return index
	}
	if self.in_layer {
		append(&ctx.layers[self.order], index)
	} else if ctx.mu.command_list.idx < microui.COMMAND_LIST_SIZE - COMMAND_LIST_RESERVE {
		command := microui.push_command(ctx.mu, microui.Command_Icon)
		command.id = microui.Icon(SHAPE_ICON_BASE + index)
	}
	return index
}

// Paints `shape` in the place of the one at `index`. Takes ownership of
// `shape`, as `ui_painter_add`.
@(private)
ui_painter_set :: proc(self: ^Ui_Painter, index: int, shape: Shape) {
	slot := &self.ctx.shapes[index]
	shape_destroy(&slot.shape)
	slot.shape = shape_fade(shape, self.opacity)
}

@(private)
ui_painter_rect :: proc(
	self: ^Ui_Painter,
	rect: Rect,
	corner_radius: f32,
	fill: Color32,
	stroke: Stroke,
	stroke_kind: Stroke_Kind,
) {
	ui_painter_add(
		self,
		Shape_Rect {
			rect = rect,
			corner_radius = corner_radius,
			fill = fill,
			stroke = stroke,
			stroke_kind = stroke_kind,
		},
	)
}

@(private)
ui_painter_rect_filled :: proc(self: ^Ui_Painter, rect: Rect, corner_radius: f32, fill: Color32) {
	ui_painter_rect(self, rect, corner_radius, fill, {}, .Inside)
}

@(private)
ui_painter_rect_stroke :: proc(
	self: ^Ui_Painter,
	rect: Rect,
	corner_radius: f32,
	stroke: Stroke,
	stroke_kind: Stroke_Kind,
) {
	ui_painter_rect(self, rect, corner_radius, COLOR32_TRANSPARENT, stroke, stroke_kind)
}

@(private)
ui_painter_line_segment :: proc(self: ^Ui_Painter, points: [2][2]f32, stroke: Stroke) {
	ui_painter_add(self, Shape_Line_Segment{points, stroke})
}

// A line through copies of `points`.
@(private)
ui_painter_line :: proc(self: ^Ui_Painter, points: [][2]f32, stroke: Stroke) {
	ui_painter_add(self, Shape_Path{points = points_clone(points, self.ctx.contents_allocator), stroke = stroke})
}

// The convex polygon of copies of `points`.
@(private)
ui_painter_convex_polygon :: proc(self: ^Ui_Painter, points: [][2]f32, fill: Color32, stroke: Stroke) {
	ui_painter_add(
		self,
		Shape_Path {
			points = points_clone(points, self.ctx.contents_allocator),
			closed = true,
			fill = fill,
			stroke = stroke,
		},
	)
}

@(private)
ui_painter_circle_filled :: proc(self: ^Ui_Painter, center: [2]f32, radius: f32, fill: Color32) {
	ui_painter_add(self, Shape_Circle{center = center, radius = radius, fill = fill})
}

@(private)
ui_painter_circle_stroke :: proc(self: ^Ui_Painter, center: [2]f32, radius: f32, stroke: Stroke) {
	ui_painter_add(self, Shape_Circle{center = center, radius = radius, stroke = stroke})
}

// `text` on one line, whose corner or middle `align` is at `pos`; returns
// where it is.
@(private)
ui_painter_text :: proc(self: ^Ui_Painter, pos: [2]f32, align: Align2, text: Rich_Text) -> Rect {
	size := rich_text_size(text)
	rect := rect_from_min_size(pos - align2_factor(align) * size, size)
	for shape in rich_text_shapes(text, rect.min, self.ctx.pixels_per_point, self.ctx.contents_allocator) {
		ui_painter_add(self, shape)
	}
	return rect
}

// microui's `Context.text_width` and `text_height`, for its own text field.
// `font` is the `^Rich_Text` whose size the text has, nil for microui's.
@(private = "file", require_results)
microui_text_width :: proc(font: microui.Font, text: string) -> i32 {
	style := Rich_Text {
		size = ATLAS_FONT_SIZE,
	}
	if font != nil {
		style = (^Rich_Text)(font)^
	}
	style.text = text
	return microui_coordinate(math.round(rich_text_size(style).x))
}

@(private = "file", require_results)
microui_text_height :: proc(font: microui.Font) -> i32 {
	size := ATLAS_FONT_SIZE if font == nil else (^Rich_Text)(font).size
	return microui_coordinate(rich_text_row_height(size))
}

// microui's clipboard, whose `user_data` is the `^Ui_Context`: a copy becomes
// an `Output_Command_Copy_Text`, and a paste reads the text of the pass's
// `Event_Paste`.
@(private = "file")
microui_set_clipboard :: proc(user_data: rawptr, text: string) -> (ok: bool) {
	if text == "" {
		return false
	}
	output := &(^Ui_Context)(user_data).platform_output
	append(&output.commands, Output_Command_Copy_Text(strings.clone(text, output.allocator)))
	return true
}

@(private = "file")
microui_get_clipboard :: proc(user_data: rawptr) -> (text: string, ok: bool) {
	text = (^Ui_Context)(user_data).pasted
	return text, text != ""
}

// How dim what isn't enabled is.
@(private = "file")
DISABLED_OPACITY :: f32(0.5)

// The size of a text that says none, the least height of what takes the
// pointer, and how far a button's text is from its edges.
@(private = "file")
BODY_SIZE :: f32(13.0)
@(private = "file")
INTERACT_HEIGHT :: f32(20.0)
// The corners of a slider, a text field and a tooltip.
@(private = "file")
WIDGET_CORNER_RADIUS :: f32(6.0)
@(private = "file")
BUTTON_PADDING :: [2]f32{8.0, 2.0}

// Layout rounds to a multiple of 1 / `UI_GRID` points, so that adding sizes up
// gives the same positions in every pass.
@(private = "file")
UI_GRID :: f32(32.0)

// How long the pointer rests on a widget before its tooltip shows, how soon
// after another's one shows at once, in seconds, and how far it is from it.
@(private = "file")
TOOLTIP_DELAY :: 0.5
@(private = "file")
TOOLTIP_GRACE_TIME :: 0.2
@(private = "file")
TOOLTIP_GAP :: f32(4.0)
@(private = "file")
TOOLTIP_WIDTH :: f32(500.0)

// How long an area takes to fade in, in seconds.
@(private = "file")
FADE_IN_TIME :: f32(0.2)

// A press that moved farther, in points, or took longer, in seconds, is not a
// click.
@(private = "file")
MAX_CLICK_DISTANCE :: f32(6.0)
@(private = "file")
MAX_CLICK_DURATION :: 0.8
// Clicks this soon after one another, in seconds, select a word, then the line.
@(private = "file")
MAX_DOUBLE_CLICK_DELAY :: 0.3

// How long the text cursor shows, and how long it then doesn't, in seconds.
@(private = "file")
CURSOR_BLINK_TIME :: 0.5

// The largest coordinate of microui's, that of its `unclipped_rect`.
@(private = "file")
MICROUI_LIMIT :: 0x1000000

// The icon of the first of `Ui_Context.shapes`: the ids below are microui's.
@(private = "file")
SHAPE_ICON_BASE :: 16

// What the shapes leave of microui's command list, which has no room for more
// without a panic, for the commands of its windows and of the text field.
@(private = "file")
COMMAND_LIST_RESERVE :: 16 * 1024

// An area's `zindex` is its order above the bits of `Area_State.raised`, below
// 0, where microui brings nothing to the front by itself. A tooltip's is above
// them all.
@(private = "file")
AREA_ORDER_SHIFT :: 28
@(private = "file")
AREA_ZINDEX_BASE :: 1 << 30
@(private = "file")
TOOLTIP_ZINDEX :: -1

// The size at which a texel of the atlas is a point, the rows of its cells that
// have ink, and the advance of its widest digit.
@(private = "file")
ATLAS_FONT_SIZE :: f32(12.0)
@(private = "file")
ATLAS_TOP :: 2
@(private = "file")
ATLAS_ROWS :: 14
// A line's height by its text's size: that of the font that the controls'
// layout was made for, a little less than the atlas's.
@(private = "file")
ROW_HEIGHT :: f32(1.15)
@(private = "file")
ATLAS_MONOSPACE :: f32(7.0)

@(private = "file", require_results)
channel_multiply :: proc(channel, alpha: u8) -> u8 {
	return u8((u32(channel) * u32(alpha) + 127) / 255)
}

@(private = "file", require_results)
microui_color :: proc(color: Color32) -> microui.Color {
	return {color.r, color.g, color.b, color.a}
}

@(private = "file", require_results)
microui_coordinate :: proc(x: f32) -> i32 {
	return clamp(support.saturating_cast(i32, x), -MICROUI_LIMIT, MICROUI_LIMIT)
}

// A color of `palette_apply`.
@(private = "file", require_results)
style_color :: proc(ctx: ^Ui_Context, id: microui.Color_Type) -> Color32 {
	color := ctx.mu.style.colors[id]
	return {color.r, color.g, color.b, color.a}
}

// The smallest rectangle around both.
@(private = "file", require_results)
rect_union :: proc(a, b: Rect) -> Rect {
	return {linalg.min(a.min, b.min), linalg.max(a.max, b.max)}
}

@(private = "file", require_results)
rect_include_x :: proc(rect: Rect, a, b: f32) -> Rect {
	return {{min(rect.min.x, a, b), rect.min.y}, {max(rect.max.x, a, b), rect.max.y}}
}

@(private = "file", require_results)
rect_include_y :: proc(rect: Rect, a, b: f32) -> Rect {
	return {{rect.min.x, min(rect.min.y, a, b)}, {rect.max.x, max(rect.max.y, a, b)}}
}

// `rect` moved into `area`; what is larger stays over all of it.
@(private = "file", require_results)
rect_constrain :: proc(rect, area: Rect) -> Rect {
	size := rect.max - rect.min
	pos := rect.min
	for &x, i in pos {
		excess := max(size[i] - (area.max[i] - area.min[i]), 0.0)
		x = max(min(x, area.max[i] + excess - size[i]), area.min[i] - excess)
	}
	return rect_round(rect_from_min_size(pos, size))
}

// `rect` with its corners on the grid of the layout.
@(private = "file", require_results)
rect_round :: proc(rect: Rect) -> Rect {
	return {linalg.round(rect.min * UI_GRID) / UI_GRID, linalg.round(rect.max * UI_GRID) / UI_GRID}
}

// How far along a size each corner is, from its left top.
@(private = "file", require_results)
align2_factor :: proc(align: Align2) -> [2]f32 {
	switch align {
	case .Left_Top:
		return {0.0, 0.0}
	case .Right_Top:
		return {1.0, 0.0}
	case .Left_Bottom:
		return {0.0, 1.0}
	case .Right_Bottom:
		return {1.0, 1.0}
	case .Center_Center:
		return {0.5, 0.5}
	}
	return {}
}

@(private = "file", require_results)
points_clone :: proc(points: [][2]f32, allocator: runtime.Allocator) -> [dynamic][2]f32 {
	copies := make([dynamic][2]f32, 0, len(points), allocator)
	append(&copies, ..points)
	return copies
}

@(private = "file", require_results)
shape_clone :: proc(shape: ^Shape, allocator: runtime.Allocator) -> Shape {
	#partial switch &s in shape {
	case Shape_Path:
		copied := s
		copied.points = points_clone(s.points[:], allocator)
		return copied
	case Shape_Text:
		glyphs := make([dynamic]Glyph, 0, len(s.glyphs), allocator)
		append(&glyphs, ..s.glyphs[:])
		return Shape_Text{glyphs, s.color}
	}
	return shape^
}

@(private = "file")
shape_destroy :: proc(shape: ^Shape) {
	#partial switch &s in shape {
	case Shape_Path:
		delete(s.points)
	case Shape_Text:
		delete(s.glyphs)
	}
	shape^ = Shape_Noop{}
}

@(private = "file", require_results)
shape_equal :: proc(a, b: ^Shape) -> bool {
	stroke_equal :: proc(a, b: Stroke) -> bool {
		return a.width == b.width && a.color == b.color
	}
	switch &x in a {
	case Shape_Noop:
		_, ok := b.(Shape_Noop)
		return ok
	case Shape_Rect:
		y, ok := &b.(Shape_Rect)
		return(
			ok &&
			x.rect == y.rect &&
			x.corner_radius == y.corner_radius &&
			x.fill == y.fill &&
			stroke_equal(x.stroke, y.stroke) &&
			x.stroke_kind == y.stroke_kind &&
			x.blur_width == y.blur_width \
		)
	case Shape_Circle:
		y, ok := &b.(Shape_Circle)
		return(
			ok &&
			x.center == y.center &&
			x.radius == y.radius &&
			x.fill == y.fill &&
			stroke_equal(x.stroke, y.stroke) \
		)
	case Shape_Line_Segment:
		y, ok := &b.(Shape_Line_Segment)
		return ok && x.points == y.points && stroke_equal(x.stroke, y.stroke)
	case Shape_Path:
		y, ok := &b.(Shape_Path)
		return(
			ok &&
			slice.equal(x.points[:], y.points[:]) &&
			x.closed == y.closed &&
			x.fill == y.fill &&
			stroke_equal(x.stroke, y.stroke) \
		)
	case Shape_Text:
		y, ok := &b.(Shape_Text)
		return ok && slice.equal(x.glyphs[:], y.glyphs[:]) && x.color == y.color
	}
	return false
}

// `shape` with its colors times `opacity`. Takes ownership of `shape`, and
// returns its lists.
@(private = "file", require_results)
shape_fade :: proc(shape: Shape, opacity: f32) -> Shape {
	shape := shape
	if opacity == 1.0 {
		return shape
	}
	switch &s in shape {
	case Shape_Noop:
	case Shape_Rect:
		s.fill = color32_gamma_multiply(s.fill, opacity)
		s.stroke.color = color32_gamma_multiply(s.stroke.color, opacity)
	case Shape_Circle:
		s.fill = color32_gamma_multiply(s.fill, opacity)
		s.stroke.color = color32_gamma_multiply(s.stroke.color, opacity)
	case Shape_Line_Segment:
		s.stroke.color = color32_gamma_multiply(s.stroke.color, opacity)
	case Shape_Path:
		s.fill = color32_gamma_multiply(s.fill, opacity)
		s.stroke.color = color32_gamma_multiply(s.stroke.color, opacity)
	case Shape_Text:
		s.color = color32_gamma_multiply(s.color, opacity)
	}
	return shape
}

@(private = "file", require_results)
event_clone :: proc(event: Event, allocator: runtime.Allocator) -> Event {
	#partial switch text in event {
	case Event_Text:
		return Event_Text(strings.clone(string(text), allocator))
	case Event_Paste:
		return Event_Paste(strings.clone(string(text), allocator))
	}
	return event
}

@(private = "file")
event_destroy :: proc(event: Event, allocator: runtime.Allocator) {
	#partial switch text in event {
	case Event_Text:
		delete(string(text), allocator)
	case Event_Paste:
		delete(string(text), allocator)
	}
}

// The state of the area `name`, nil when no pass laid it out. The caller holds
// `mutex`; the state is valid as long.
@(private = "file", require_results)
area_state :: proc(ctx: ^Ui_Context, name: string) -> ^Area_State {
	for &area in ctx.areas {
		if area.name == name {
			return &area
		}
	}
	return nil
}

// The area in front at `pos`, as of the last pass, nil when none is there. The
// caller holds `mutex`; the state is valid as long.
@(private = "file", require_results)
area_state_at :: proc(ctx: ^Ui_Context, pos: [2]f32) -> ^Area_State {
	top: ^Area_State
	for &area in ctx.areas {
		if area.frame < ctx.visible_frame || !area.interactable || !rect_contains(area.rect, pos) {
			continue
		}
		if top == nil || area.order > top.order || area.order == top.order && area.raised > top.raised {
			top = &area
		}
	}
	return top
}

// An area that `button` of the instrument column opens.
@(private = "file", require_results)
popover_area :: proc(name: string, button: Rect) -> Area {
	return {name = name, order = .Tooltip, pivot = .Right_Top, pos = popover_corner(button), constrain = true}
}

// Takes what the input of the pass that starts says, and passes the pointer and
// the wheel on to microui. The text field takes the keys from `input`.
@(private = "file")
ui_context_take_input :: proc(self: ^Ui_Context) {
	@(static, rodata)
	mouse_buttons := [Pointer_Button]microui.Mouse {
		.Primary   = .LEFT,
		.Secondary = .RIGHT,
		.Middle    = .MIDDLE,
	}

	mu := self.mu
	if rect, ok := self.input.screen_rect.?; ok {
		self.content_rect = rect
	}
	scale := self.input.pixels_per_point.? or_else 1.0
	self.pixels_per_point = scale if scale > 0.0 else 1.0
	self.now = self.input.time.? or_else self.now + 1.0 / 60.0

	self.keys_pressed = {}
	self.pressed = false
	self.pressed_click = false
	self.released_id = 0
	self.released_click = false
	self.any_click = false
	if !self.primary_down {
		self.pressed_id = 0
	}

	raise := false
	for event in self.input.events {
		#partial switch e in event {
		case Event_Pointer_Moved:
			ui_context_move_pointer(self, ([2]f32)(e))
			self.last_move_time = self.now
		case Event_Pointer_Button:
			ui_context_move_pointer(self, e.pos)
			button := mouse_buttons[e.button]
			if e.pressed {
				microui.input_mouse_down(mu, mu.mouse_pos.x, mu.mouse_pos.y, button)
				raise = true
			} else {
				microui.input_mouse_up(mu, mu.mouse_pos.x, mu.mouse_pos.y, button)
			}
			if e.button == .Primary {
				ui_context_press_primary(self, e.pos, e.pressed)
			} else if !e.pressed {
				ui_context_click(self, e.pos)
			}
		case Event_Pointer_Gone:
			self.pointer = nil
			microui.input_mouse_move(mu, -MICROUI_LIMIT, -MICROUI_LIMIT)
		case Event_Mouse_Wheel:
			self.scroll_rest -= e.delta.y
			whole := math.trunc(self.scroll_rest)
			self.scroll_rest -= whole
			microui.input_scroll(mu, 0, microui_coordinate(whole))
			self.last_scroll_time = self.now
		case Event_Key:
			if e.pressed {
				self.keys_pressed += {e.key}
			}
		}
	}
	if len(self.input.events) > 0 {
		// What was laid out before what the events changed is out of date.
		ui_context_request_repaint_after(self, 0)
	}

	// microui would take the pointer's area from the pass before, but a press can
	// come with the move to it.
	mu.next_hover_root = nil
	if pos, ok := self.pointer.?; ok {
		sync.guard(&self.mutex)
		if area := area_state_at(self, pos); area != nil {
			if raise {
				self.raises += 1
				area.raised = self.raises
			}
			mu.next_hover_root = microui.get_container(mu, area.name)
		}
	}
}

@(private = "file")
ui_context_move_pointer :: proc(self: ^Ui_Context, pos: [2]f32) {
	self.pointer = pos
	if self.primary_down && linalg.distance(pos, self.press_origin) > MAX_CLICK_DISTANCE {
		self.press_moved = true
	}
	microui.input_mouse_move(self.mu, microui_coordinate(math.floor(pos.x)), microui_coordinate(math.floor(pos.y)))
}

@(private = "file")
ui_context_click :: proc(self: ^Ui_Context, pos: [2]f32) {
	self.any_click = true
	self.click_time_before = self.last_click_time
	self.last_click_time = self.now
	self.last_click_pos = pos
}

@(private = "file")
ui_context_press_primary :: proc(self: ^Ui_Context, pos: [2]f32, pressed: bool) {
	if pressed {
		self.press_clicks = 1
		if self.now - self.last_click_time < MAX_DOUBLE_CLICK_DELAY &&
		   linalg.distance(pos, self.last_click_pos) < MAX_CLICK_DISTANCE {
			triple := self.last_click_time - self.click_time_before < MAX_DOUBLE_CLICK_DELAY
			self.press_clicks = 3 if triple else 2
		}
		self.primary_down = true
		self.press_origin = pos
		self.press_time = self.now
		self.press_moved = false
		self.pressed = true
		self.pressed_click = false
		self.pressed_id = 0
		return
	}
	if !self.primary_down {
		return
	}
	self.primary_down = false
	is_click := !self.press_moved && self.now - self.press_time <= MAX_CLICK_DURATION
	if is_click {
		ui_context_click(self, pos)
	}
	if self.pressed {
		// What it went down on is only known once that is laid out.
		self.pressed_click = is_click
	} else {
		self.released_id = self.pressed_id
		self.released_click = is_click
		self.pressed_id = 0
	}
}

// Takes what the keys of the pass that starts ask for.
@(private = "file")
focus_begin_pass :: proc(self: ^Focus, events: []Event) {
	self.previous = self.id
	if self.next != 0 {
		self.id = self.next
		self.next = 0
		self.keeps = {}
	}
	keeps := self.keeps if self.id != 0 else {}
	self.direction = .None
	for event in events {
		key := event.(Event_Key) or_continue
		if !key.pressed {
			continue
		}
		if key.key == .Tab && key.modifiers == {.Shift} {
			self.direction = .Previous
		}
		if key.modifiers != {} {
			continue
		}
		#partial switch key.key {
		case .Tab:
			self.direction = .Next
		case .Escape:
			self.id = 0
			self.direction = .None
		case .Arrow_Up:
			self.direction = .Up if .Vertical not_in keeps else self.direction
		case .Arrow_Down:
			self.direction = .Down if .Vertical not_in keeps else self.direction
		case .Arrow_Left:
			self.direction = .Left if .Horizontal not_in keeps else self.direction
		case .Arrow_Right:
			self.direction = .Right if .Horizontal not_in keeps else self.direction
		}
	}
	clear(&self.widgets)
}

// Lets the widget `id` have the keyboard, in the order of the layout.
@(private = "file")
focus_interested :: proc(self: ^Focus, id: microui.Id, rect: Rect) {
	if self.give_to_next && self.previous != id {
		focus_request(self, id)
		self.give_to_next = false
	} else if self.id == id {
		#partial switch self.direction {
		case .Next:
			self.id = 0
			self.give_to_next = true
			self.direction = .None
		case .Previous:
			self.next = self.last_interested
			self.direction = .None
		}
	} else if self.id == 0 && !self.give_to_next {
		// No widget has it: Tab starts with the first, and Shift and Tab with the
		// last.
		#partial switch self.direction {
		case .Next:
			focus_request(self, id)
			self.direction = .None
		case .Previous:
			focus_request(self, self.last_interested)
			self.direction = .None
		}
	}
	self.last_interested = id
	append(&self.widgets, Focus_Widget{id, rect})
}

@(private = "file")
focus_request :: proc(self: ^Focus, id: microui.Id) {
	if self.id != id {
		self.id = id
		self.keeps = {}
	}
}

// Moves the keyboard where an arrow says, and takes it from a widget that is
// gone.
@(private = "file")
focus_end_pass :: proc(self: ^Focus) {
	if found := focus_find_in_direction(self); found != 0 {
		focus_request(self, found)
	}
	if self.id != 0 && self.previous == self.id {
		for widget in self.widgets {
			if widget.id == self.id {
				return
			}
		}
		self.id = 0
	}
}

// The nearest widget within 45 degrees of the arrow of the pass, from the one
// that has the keyboard; 0 for none.
@(private = "file", require_results)
focus_find_in_direction :: proc(self: ^Focus) -> microui.Id {
	// How far the range `a` is after the range `b`; 0 when they overlap by half
	// of the shorter.
	range_diff :: proc(a, b: [2]f32) -> f32 {
		overlap := min(a[1], b[1]) - max(a[0], b[0])
		if overlap >= 0.5 * min(a[1] - a[0], b[1] - b[0]) {
			return 0.0
		}
		return (a[0] + a[1]) / 2.0 - (b[0] + b[1]) / 2.0
	}

	direction: [2]f32
	switch self.direction {
	case .Up:
		direction = {0.0, -1.0}
	case .Right:
		direction = {1.0, 0.0}
	case .Down:
		direction = {0.0, 1.0}
	case .Left:
		direction = {-1.0, 0.0}
	case .None, .Next, .Previous:
		return 0
	}
	current: Maybe(Rect)
	for widget in self.widgets {
		if widget.id == self.id {
			current = widget.rect
		}
	}
	from, ok := current.?
	if !ok {
		return 0
	}
	best: microui.Id
	best_score := math.INF_F32
	for widget in self.widgets {
		if widget.id == self.id {
			continue
		}
		to := widget.rect
		offset := [2]f32 {
			range_diff({to.min.x, to.max.x}, {from.min.x, from.max.x}),
			range_diff({to.min.y, to.max.y}, {from.min.y, from.max.y}),
		}
		cosine := linalg.dot(linalg.normalize0(offset), direction)
		if cosine < math.sqrt(f32(0.5)) {
			continue
		}
		if score := linalg.length(offset) / (cosine * cosine); score < best_score {
			best_score = score
			best = widget.id
		}
	}
	return best
}

// What the pass painted, in the order to paint it. Returns memory from
// `allocator`; free it with `clipped_shapes_destroy`.
@(private = "file", require_results)
ui_context_take_shapes :: proc(self: ^Ui_Context, allocator: runtime.Allocator) -> [dynamic]Clipped_Shape {
	take :: proc(self: ^Ui_Context, out: ^[dynamic]Clipped_Shape, index: int) {
		shape := &self.shapes[index]
		if _, ok := shape.shape.(Shape_Noop); ok {
			return
		}
		if out.allocator == self.contents_allocator {
			append(out, shape^)
			shape.shape = Shape_Noop{}
		} else {
			append(out, Clipped_Shape{shape.clip_rect, shape_clone(&shape.shape, out.allocator)})
		}
	}

	mu := self.mu
	window := rect_to_microui(self.content_rect)
	shapes := make([dynamic]Clipped_Shape, 0, len(self.shapes), allocator)
	layers := self.layers
	next_layer := 0
	for container in mu.root_list.items[:mu.root_list.idx] {
		order := int(container.zindex + AREA_ZINDEX_BASE) >> AREA_ORDER_SHIFT
		for ; next_layer < len(layers) && next_layer <= order; next_layer += 1 {
			for index in layers[Order(next_layer)] {
				take(self, &shapes, index)
			}
		}
		clip := window
		command := (^microui.Command)(uintptr(container.head) + size_of(microui.Command_Jump))
		for command != container.tail {
			next := (^microui.Command)(uintptr(command) + uintptr(command.size))
			switch c in command.variant {
			case ^microui.Command_Jump:
				// Over the commands of a window in this one.
				next = (^microui.Command)(c.dst)
			case ^microui.Command_Clip:
				clip = microui.intersect_rects(c.rect, window)
			case ^microui.Command_Rect:
				color := Color32{c.color.r, c.color.g, c.color.b, c.color.a}
				append(&shapes, Clipped_Shape{clip, Shape_Rect{rect = rect_from_microui(c.rect), fill = color}})
			case ^microui.Command_Text:
				text := Rich_Text {
					size = ATLAS_FONT_SIZE,
				}
				if c.font != nil {
					text = (^Rich_Text)(c.font)^
				}
				text.text = c.str
				text.color = {c.color.r, c.color.g, c.color.b, c.color.a}
				pos := ([2]f32)(c.pos)
				for shape in rich_text_shapes(text, pos, self.pixels_per_point, allocator) {
					append(&shapes, Clipped_Shape{clip, shape})
				}
			case ^microui.Command_Icon:
				if int(c.id) >= SHAPE_ICON_BASE {
					take(self, &shapes, int(c.id) - SHAPE_ICON_BASE)
				}
			}
			command = next
		}
	}
	for ; next_layer < len(layers); next_layer += 1 {
		for index in layers[Order(next_layer)] {
			take(self, &shapes, index)
		}
	}
	return shapes
}

// The size `size` along and across the direction of `layout`, in `outer`: in
// its middle along, and as `cross_align` says across.
@(private = "file", require_results)
layout_align_within :: proc(layout: Layout, size: [2]f32, outer: Rect) -> Rect {
	aligns := [2]Align{.Center, layout.cross_align}
	if layout.direction == .Top_Down {
		aligns = {layout.cross_align, .Center}
	}
	return rect_align_within(aligns, size, outer)
}

@(private = "file", require_results)
rect_align_within :: proc(aligns: [2]Align, size: [2]f32, outer: Rect) -> Rect {
	pos: [2]f32
	for align, i in aligns {
		switch align {
		case .Min:
			pos[i] = outer.min[i]
		case .Center:
			pos[i] = (outer.min[i] + outer.max[i]) * 0.5 - size[i] * 0.5
		case .Max:
			pos[i] = outer.max[i] - size[i]
		}
	}
	return rect_round(rect_from_min_size(pos, size))
}

// What a region has left in its row or column.
@(private = "file", require_results)
layout_available :: proc(layout: Layout, cursor, max_rect: Rect) -> Rect {
	available := max_rect
	switch layout.direction {
	case .Left_To_Right:
		available.min.x = cursor.min.x
		available.max.x = max(available.max.x, cursor.min.x)
		available.max.y = max(available.max.y, available.min.y)
	case .Right_To_Left:
		available.max.x = cursor.max.x
		available.min.x = min(available.min.x, cursor.max.x)
		available.max.y = max(available.max.y, available.min.y)
	case .Top_Down:
		available.min.y = cursor.min.y
		available.max.y = max(available.max.y, cursor.min.y)
		available.max.x = max(available.max.x, available.min.x)
	}
	for i in 0 ..< 2 {
		low := max(available.min[i], cursor.min[i])
		high := min(available.max[i], cursor.max[i])
		if high < low {
			low = (low + high) * 0.5
			high = low
		}
		available.min[i], available.max[i] = low, high
	}
	return available
}

// The part of the row or column that a widget of `size` goes in.
@(private = "file", require_results)
layout_next_frame :: proc(layout: Layout, cursor, max_rect: Rect, size: [2]f32) -> Rect {
	available := layout_available(layout, cursor, max_rect)
	size := size
	if layout.cross_align == .Center {
		// All of the row's height, or of the column's width.
		across := cursor if layout.wrap else available
		if layout.direction == .Top_Down {
			size.x = max(size.x, rect_width(across))
		} else {
			size.y = max(size.y, rect_height(across))
		}
	}
	aligns: [2]Align
	switch layout.direction {
	case .Left_To_Right:
		aligns = {.Min, layout.cross_align}
	case .Right_To_Left:
		aligns = {.Max, layout.cross_align}
	case .Top_Down:
		aligns = {layout.cross_align, .Min}
	}
	frame := rect_align_within(aligns, size, available)
	if layout.direction != .Top_Down && frame.min.y < cursor.min.y {
		// Too tall for the row, which grows down.
		down := cursor.min.y - frame.min.y
		frame.min.y += down
		frame.max.y += down
	}
	return rect_round(frame)
}

// Starts `ui`'s region at the start of `max_rect`.
@(private = "file")
ui_set_region :: proc(ui: ^Ui, max_rect: Rect, layout: Layout) {
	ui.layout = layout
	ui.max_rect = max_rect
	ui.cursor = max_rect
	switch layout.direction {
	case .Left_To_Right:
		ui.cursor.max.x = math.INF_F32
	case .Right_To_Left:
		ui.cursor.min.x = -math.INF_F32
	case .Top_Down:
		ui.cursor.max.y = math.INF_F32
	}
	start := rect_center(ui_next_widget_space(ui, {}))
	ui.min_rect = {start, start}
}

// The `Ui` that `ui` is in, or is, that `area_begin` started.
@(private = "file", require_results)
ui_root :: proc(ui: ^Ui) -> ^Ui {
	root := ui
	for root.parent != nil {
		root = root.parent
	}
	return root
}

@(private = "file", require_results)
ui_hash_id :: proc(ui: ^Ui, key: []u8) -> microui.Id {
	mu := ui.ctx.mu
	microui.push(&mu.id_stack, ui.id)
	defer microui.pop(&mu.id_stack)
	return microui.get_id(mu, key)
}

// The identity of the next widget or part of `ui`: its number in it.
@(private = "file", require_results)
ui_next_id :: proc(ui: ^Ui) -> microui.Id {
	number := u64(ui.next_auto)
	ui.next_auto += 1
	return ui_hash_id(ui, mem.any_to_bytes(number))
}

// A part of `ui` in `max_rect`, laid out by `layout`.
@(private = "file", require_results)
ui_child :: proc(ui: ^Ui, max_rect: Rect, layout: Layout) -> ^Ui {
	child := new(Ui, context.temp_allocator)
	child^ = {
		ctx     = ui.ctx,
		parent  = ui,
		id      = ui_next_id(ui),
		spacing = ui.spacing,
		enabled = ui.enabled,
	}
	ui_set_region(child, max_rect, layout)
	// A part can't have the keyboard: one that is made to be clicked
	// afterwards, as the dock's title is, gets it for one pass.
	if ui.ctx.focus.id == child.id {
		ui.ctx.focus.id = 0
	}
	return child
}

// A row in the direction that `ui` starts from.
@(private = "file", require_results)
ui_row :: proc(ui: ^Ui, wrap: bool) -> ^Ui {
	to_left :=
		ui.layout.direction == .Right_To_Left || ui.layout.direction == .Top_Down && ui.layout.cross_align == .Max
	layout := Layout {
		direction   = .Right_To_Left if to_left else .Left_To_Right,
		cross_align = .Center,
		wrap        = wrap,
	}
	return ui_allocate_ui_begin(ui, {rect_width(ui_available_rect(ui)), INTERACT_HEIGHT}, layout)
}

// What `ui` has left in its row or column, on the grid of the layout.
@(private = "file", require_results)
ui_available_rect :: proc(ui: ^Ui) -> Rect {
	return rect_round(layout_available(ui.layout, ui.cursor, ui.max_rect))
}

// The part that the next widget, of `size`, goes in: in another row where it
// doesn't fit in this one.
@(private = "file", require_results)
ui_next_frame :: proc(ui: ^Ui, size: [2]f32) -> Rect {
	cursor, max_rect := ui.cursor, ui.max_rect
	if ui.layout.wrap && size.x > rect_width(layout_available(ui.layout, cursor, max_rect)) {
		height := max(rect_height(cursor), size.y)
		top := ui.min_rect.max.y + ui.spacing.item_spacing.y
		if ui.layout.direction == .Left_To_Right && max_rect.min.x < cursor.min.x {
			cursor = {{max_rect.min.x, top}, {math.INF_F32, top + height}}
			max_rect.max.y = max(max_rect.max.y, cursor.max.y)
		} else if ui.layout.direction == .Right_To_Left && cursor.max.x < max_rect.max.x {
			cursor = {{-math.INF_F32, top}, {max_rect.max.x, top + height}}
			max_rect.max.y = max(max_rect.max.y, cursor.max.y)
		}
	}
	return layout_next_frame(ui.layout, cursor, max_rect, size)
}

// Where a widget of `size` would go in this row or column.
@(private = "file", require_results)
ui_next_widget_space :: proc(ui: ^Ui, size: [2]f32) -> Rect {
	return layout_align_within(ui.layout, size, layout_next_frame(ui.layout, ui.cursor, ui.max_rect, size))
}

// Goes on after a widget at `widget`, which `ui_next_frame` gave `frame`.
@(private = "file")
ui_advance_after_rects :: proc(ui: ^Ui, frame, widget: Rect) {
	cursor := &ui.cursor
	if ui.layout.wrap {
		inner := rect_expand(frame, -1.0)
		same_row :=
			cursor.min.x <= inner.max.x &&
			inner.min.x <= cursor.max.x &&
			cursor.min.y <= inner.max.y &&
			inner.min.y <= cursor.max.y
		if same_row {
			cursor^ = rect_union(cursor^, frame)
		} else {
			cursor^ = {{-math.INF_F32, frame.min.y}, {math.INF_F32, frame.max.y}}
		}
	} else if ui.layout.direction == .Top_Down {
		cursor^ = rect_include_x(cursor^, frame.min.x, frame.max.x)
	} else {
		cursor^ = rect_include_y(cursor^, frame.min.y, frame.max.y)
	}
	switch ui.layout.direction {
	case .Left_To_Right:
		cursor.min.x = widget.max.x + ui.spacing.item_spacing.x
	case .Right_To_Left:
		cursor.max.x = widget.min.x - ui.spacing.item_spacing.x
	case .Top_Down:
		cursor.min.y = widget.max.y + ui.spacing.item_spacing.y
	}
	ui.min_rect = rect_union(ui.min_rect, frame)
	ui.max_rect = rect_union(ui.max_rect, frame)
}

// Goes on after something that was laid out at `rect`, which it returns on the
// grid of the layout.
@(private = "file")
ui_advance_after_rect :: proc(ui: ^Ui, rect: Rect) -> Rect {
	rounded := rect_round(rect)
	ui_advance_after_rects(ui, rounded, rounded)
	return rounded
}

// Where the frame is: its contents, margin and stroke.
@(private = "file", require_results)
frame_outer_rect :: proc(content: ^Ui) -> Rect {
	margin := [2]f32{content.frame.inner_margin.x, content.frame.inner_margin.y} + content.frame.stroke.width
	return {content.min_rect.min - margin, content.min_rect.max + margin}
}

// Whether the pointer is over `rect`, and over no area in front of `ui`'s.
@(private = "file", require_results)
ui_pointer_over :: proc(ui: ^Ui, rect: Rect) -> bool {
	pos, inside := ui.ctx.pointer.?
	return inside && rect_contains(rect, pos) && microui.mouse_over(ui.ctx.mu, rect_to_microui(rect))
}

// The opacity of what opened at `opened_at`, which asks for another pass until
// it is 1.
@(private = "file", require_results)
fade_in :: proc(ctx: ^Ui_Context, opened_at: f64) -> f32 {
	age := f32(ctx.now - opened_at) + 0.5 / 60.0
	t := clamp(age / FADE_IN_TIME, 0.0, 1.0)
	opacity := -(t * (t - 2.0))
	if opacity < 1.0 {
		ui_context_request_repaint_after(ctx, 0)
	}
	return opacity
}

// Shows `text` by the widget of `response`, which the pointer is over, once the
// pointer has rested there.
@(private = "file")
tooltip_show :: proc(response: Response, ui: ^Ui, text: string) {
	ctx := ui.ctx
	mu := ctx.mu
	since_scroll := ctx.now - ctx.last_scroll_time
	if ctx.tooltip_shown || since_scroll < TOOLTIP_DELAY {
		return
	}
	since_move, since_click := ctx.now - ctx.last_move_time, ctx.now - ctx.last_click_time
	if since_click < since_move + 0.1 {
		// What was clicked needs no tooltip until the pointer moves again.
		return
	}
	open := ctx.tooltip_id == response.id && ctx.tooltip_frame == mu.frame - 1
	if !open {
		if ctx.now - ctx.tooltip_time >= TOOLTIP_GRACE_TIME {
			if delay := TOOLTIP_DELAY - min(since_scroll, since_move, since_click); delay > 0.0 {
				if remaining, ok := support.duration_try_from_secs_f64(delay); ok {
					ui_context_request_repaint_after(ctx, remaining)
				}
				return
			}
		}
		if ctx.primary_down && ctx.press_moved {
			return
		}
		ctx.tooltip_opened_at = ctx.now
	}
	ctx.tooltip_shown = true
	ctx.tooltip_id = response.id
	ctx.tooltip_frame = mu.frame
	ctx.tooltip_time = ctx.now
	if !open {
		// It is laid out for a pass before it shows.
		ui_context_request_repaint_after(ctx, 0)
		return
	}

	MARGIN :: f32(6.0) + 1.0 // And the stroke.
	rich_text := Rich_Text {
		text  = text,
		size  = BODY_SIZE,
		color = style_color(ctx, .TEXT),
	}
	lines := rich_text_lines(rich_text, TOOLTIP_WIDTH)
	size := rich_text_lines_size(rich_text, lines) + 2.0 * MARGIN
	window := ctx.content_rect
	pos := [2]f32{response.rect.min.x, response.rect.max.y + TOOLTIP_GAP}
	if pos.y + size.y > window.max.y {
		pos.y = response.rect.min.y - TOOLTIP_GAP - size.y
	}
	rect := rect_constrain(rect_from_min_size(pos, size), window)

	// One window, whichever area's widget it is of.
	microui.push(&mu.id_stack, 0)
	defer microui.pop(&mu.id_stack)
	container := microui.get_container(mu, "!tooltip")
	container.rect = rect_to_microui(rect)
	container.zindex = TOOLTIP_ZINDEX
	microui.begin_window(mu, "!tooltip", container.rect, {.NO_FRAME, .NO_TITLE, .NO_RESIZE, .NO_SCROLL, .NO_CLOSE})
	defer microui.end_window(mu)
	painter := Ui_Painter {
		ctx       = ctx,
		order     = .Tooltip,
		clip_rect = rect_to_microui(window),
		opacity   = fade_in(ctx, ctx.tooltip_opened_at),
	}
	ui_painter_add(&painter, shadow_shape(ctx.visuals.tooltip_shadow, rect, WIDGET_CORNER_RADIUS))
	background, border := style_color(ctx, .WINDOW_BG), style_color(ctx, .BORDER)
	ui_painter_rect(&painter, rect, WIDGET_CORNER_RADIUS, background, {1.0, border}, .Inside)
	ui_painter_lines(&painter, rect_expand(rect, -MARGIN), rich_text, lines, .Min)
}

// The shapes of a character that microui's font lacks.
@(private = "file")
Drawn_Character :: enum {
	None,
	Copyright,
	Middle_Dot,
	Times,
	Dash,
	Degree,
	Ellipsis,
}

// How a character is painted: by its cell of the atlas, or as other shapes.
@(private = "file")
Character_Layout :: struct {
	src:   microui.Rect,
	// Texels.
	width: f32,
	drawn: Drawn_Character,
}

@(private = "file", require_results)
character_layout :: proc(character: rune) -> Character_Layout {
	// U+00C0 to U+00FF, without their accents.
	latin_1_letters := "AAAAAAACEEEEIIIIDNOOOOOxOUUUUYPsaaaaaaaceeeeiiiidnooooo/ouuuuypy"

	cell := character
	switch character {
	case '©':
		return {width = 11.0, drawn = .Copyright}
	case '·':
		return {width = 3.0, drawn = .Middle_Dot}
	case '×':
		return {width = 8.0, drawn = .Times}
	case '−', '–':
		return {width = 7.0, drawn = .Dash}
	case '—':
		return {width = 11.0, drawn = .Dash}
	case '°':
		return {width = 5.0, drawn = .Degree}
	case '…':
		return {width = 9.0, drawn = .Ellipsis}
	case '‘', '’':
		cell = '\''
	case '“', '”':
		cell = '"'
	case ' ', '\t', '\u00a0', '\u202f':
		// The atlas's is too narrow to tell words apart at small sizes.
		return {width = 3.5}
	case 0 ..< ' ':
		return {}
	case '\u00c0' ..= '\u00ff':
		cell = rune(latin_1_letters[character - '\u00c0'])
	}
	if cell > 126 {
		cell = 127 // The atlas's box.
	}
	src := microui.default_atlas[microui.DEFAULT_ATLAS_FONT + int(cell)]
	return {src = {src.x, src.y + ATLAS_TOP, src.w, ATLAS_ROWS}, width = f32(src.w)}
}

// How far the next character is.
@(private = "file", require_results)
character_advance :: proc(layout: Character_Layout, text: Rich_Text) -> f32 {
	if layout.width == 0.0 {
		return 0.0
	}
	width := ATLAS_MONOSPACE if text.monospace else layout.width
	return width * text.size / ATLAS_FONT_SIZE
}

// How tall a line is, in whole points.
@(private = "file", require_results)
rich_text_row_height :: proc(size: f32) -> f32 {
	return math.round(size * ROW_HEIGHT)
}

// `text` on one line from `pos`. Returns a list of temp memory, of shapes whose
// memory comes from `allocator`.
@(private = "file", require_results)
rich_text_shapes :: proc(
	text: Rich_Text,
	pos: [2]f32,
	pixels_per_point: f32,
	allocator: runtime.Allocator,
) -> []Shape {
	snap :: proc(x, pixels_per_point: f32) -> f32 {
		return math.round(x * pixels_per_point) / pixels_per_point
	}

	shapes := make([dynamic]Shape, context.temp_allocator)
	glyphs := make([dynamic]Glyph, 0, len(text.text), allocator)
	scale := text.size / ATLAS_FONT_SIZE
	y := snap(pos.y, pixels_per_point)
	x := pos.x
	for character in text.text {
		layout := character_layout(character)
		advance := character_advance(layout, text)
		width := min(layout.width * scale, advance)
		left := x + (advance - width) * 0.5
		x += advance
		if width == 0.0 || layout.drawn == .None && layout.src.w == 0 {
			continue // A space, or a control character.
		}
		if layout.drawn != .None {
			append_drawn_character(&shapes, layout.drawn, {left, y}, width, scale, text, allocator)
			continue
		}
		rect := rect_from_min_size({snap(left, pixels_per_point), y}, {width, ATLAS_ROWS * scale})
		append(&glyphs, Glyph{rect, layout.src})
	}
	if len(glyphs) > 0 {
		append(&shapes, Shape_Text{glyphs, text.color})
	} else {
		delete(glyphs)
	}
	return shapes[:]
}

// Adds the shapes of a character `width` wide from `pos`, whose units are
// texels of the atlas times `scale`.
@(private = "file")
append_drawn_character :: proc(
	shapes: ^[dynamic]Shape,
	drawn: Drawn_Character,
	pos: [2]f32,
	width, scale: f32,
	text: Rich_Text,
	allocator: runtime.Allocator,
) {
	// Halfway up a capital letter.
	MIDDLE :: f32(7.0)

	stroke := Stroke{1.1 * scale, text.color}
	center := pos + {width * 0.5, MIDDLE * scale}
	switch drawn {
	case .None:
	case .Copyright:
		append(shapes, Shape_Circle{center = center, radius = 4.7 * scale, stroke = {0.9 * scale, text.color}})
		// The arc of a `c`, open to the right.
		points := make([dynamic][2]f32, 0, 13, allocator)
		for i in 0 ..= 12 {
			sin, cos := support.sin_cos(math.PI * (0.25 + 1.5 * f32(i) / 12.0))
			append(&points, center + [2]f32{cos, sin} * 2.1 * scale)
		}
		append(shapes, Shape_Path{points = points, stroke = {0.9 * scale, text.color}})
	case .Middle_Dot:
		append(shapes, Shape_Circle{center = center, radius = 1.1 * scale, fill = text.color})
	case .Times:
		arm := 2.6 * scale
		append(shapes, Shape_Line_Segment{{center - arm, center + arm}, stroke})
		append(shapes, Shape_Line_Segment{{center + {-arm, arm}, center + {arm, -arm}}, stroke})
	case .Dash:
		half := width * 0.5 - 0.7 * scale
		append(shapes, Shape_Line_Segment{{center - {half, 0.0}, center + {half, 0.0}}, stroke})
	case .Degree:
		append(shapes, Shape_Circle{center = {center.x, pos.y + 4.0 * scale}, radius = 1.6 * scale, stroke = stroke})
	case .Ellipsis:
		for i in -1 ..= 1 {
			dot := [2]f32{center.x + f32(i) * width / 3.0, pos.y + 10.3 * scale}
			append(shapes, Shape_Circle{center = dot, radius = 0.8 * scale, fill = text.color})
		}
	}
}

// `text` broken where it is wider than `width`: after a space where there is
// one, and else before the character that doesn't fit. Returns temp memory, of
// slices of the text.
@(private = "file", require_results)
rich_text_lines :: proc(text: Rich_Text, width: f32) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	s := text.text
	start, word := 0, 0
	line_width, word_width: f32 // Up to `i`, and from `word` to it.
	for character, i in s {
		if character == '\n' {
			append(&lines, s[start:i])
			start, word = i + 1, i + 1
			line_width, word_width = 0.0, 0.0
			continue
		}
		advance := character_advance(character_layout(character), text)
		is_space := character == ' ' || character == '\t'
		if !is_space && i > start && line_width + advance > width + 0.5 / UI_GRID {
			if word > start {
				append(&lines, strings.trim_right(s[start:word], " \t"))
				start = word
				line_width = word_width
			} else {
				append(&lines, s[start:i])
				start, word = i, i
				line_width, word_width = 0.0, 0.0
			}
		}
		line_width += advance
		word_width += advance
		if is_space {
			word = i + 1
			word_width = 0.0
		}
	}
	append(&lines, s[start:])
	return lines[:]
}

@(private = "file", require_results)
rich_text_lines_size :: proc(text: Rich_Text, lines: []string) -> [2]f32 {
	line := text
	size: [2]f32
	for s in lines {
		line.text = s
		line_size := rich_text_size(line)
		size.x = max(size.x, line_size.x)
		size.y += line_size.y
	}
	return size
}

// Paints each of `lines` in its row of `rect`, at `align` of its width.
@(private = "file")
ui_painter_lines :: proc(painter: ^Ui_Painter, rect: Rect, text: Rich_Text, lines: []string, align: Align) {
	line := text
	y := rect.min.y
	for s in lines {
		line.text = s
		size := rich_text_size(line)
		x := rect.min.x
		switch align {
		case .Min:
		case .Center:
			x += (rect_width(rect) - size.x) * 0.5
		case .Max:
			x = rect.max.x - size.x
		}
		ui_painter_text(painter, {x, y}, .Left_Top, line)
		y += size.y
	}
}

@(private = "file", require_results)
ui_text :: proc(ui: ^Ui, text: Rich_Text, sense: Sense) -> Response {
	wraps := ui.layout.wrap || ui.layout.direction == .Top_Down
	lines := rich_text_lines(text, ui_available_width(ui) if wraps else math.INF_F32)
	rect, response := ui_allocate_exact_size(ui, rich_text_lines_size(text, lines), sense)
	align := Align.Min
	switch ui.layout.direction {
	case .Left_To_Right:
	case .Right_To_Left:
		align = .Max
	case .Top_Down:
		align = ui.layout.cross_align
	}
	painter := ui_painter(ui)
	ui_painter_lines(&painter, rect, text, lines, align)
	return response
}

// The value `x` points along a slider's track `track` long.
@(private = "file", require_results)
slider_value_at :: proc(x, track: f32, low, high: f64) -> f64 {
	if x <= 0.0 {
		return low
	}
	if x >= track {
		return high
	}
	return math.lerp(low, high, f64(x / track))
}

// The number from `low` to `high` with the fewest decimal digits: 1 of 0.83 to
// 1.354.
@(private = "file", require_results)
best_in_range :: proc(low, high: f64) -> f64 {
	DIGITS :: 16

	// The digits of `v`, the last at the end.
	decimal_digits :: proc(v: f64) -> (digits: [DIGITS]u8) {
		rest := support.saturating_cast(u64, math.round(v))
		#reverse for &digit in digits {
			digit = u8(rest % 10)
			rest /= 10
		}
		return digits
	}

	if math.is_nan(low) {
		return high
	}
	if math.is_nan(high) {
		return low
	}
	if high < low {
		return best_in_range(high, low)
	}
	if low == high {
		return low
	}
	if low <= 0.0 && 0.0 <= high {
		return 0.0
	}
	if low < 0.0 {
		return -best_in_range(-high, -low)
	}
	if math.is_inf(high) {
		return low
	}

	low_exponent, high_exponent := support.log10(low), support.log10(high)
	if math.floor(low_exponent) != math.floor(high_exponent) {
		// Of different orders of magnitude: the power of ten in the middle.
		return support.powi(f64(10.0), support.saturating_cast(i32, math.round((low_exponent + high_exponent) / 2.0)))
	}
	if math.round(low_exponent) == low_exponent {
		return math.pow(10.0, low_exponent)
	}
	if math.round(high_exponent) == high_exponent {
		return math.pow(10.0, high_exponent)
	}

	// The digits that both have, then the roundest that is between them, then
	// zeros: 12500 of 12345 to 12780.
	scale := support.powi(f64(10.0), DIGITS - support.saturating_cast(i32, math.floor(high_exponent)) - 1)
	low_digits, high_digits := decimal_digits(low * scale), decimal_digits(high * scale)
	digits: u64
	for i in 0 ..< DIGITS {
		digit := low_digits[i]
		differs := digit != high_digits[i]
		if differs {
			for rest in low_digits[i + 1:] {
				if rest != 0 {
					digit += 1 // This one is below `low`.
					break
				}
			}
			if 0 < digit && digit <= 5 && 5 <= high_digits[i] {
				digit = 5
			} else if digit != 0 {
				digit = (digit + high_digits[i]) / 2
			}
		}
		digits = digits * 10 + u64(digit)
		if differs {
			for _ in i + 1 ..< DIGITS {
				digits *= 10
			}
			return f64(digits) / scale
		}
	}
	return low // They are the same up to the last digit.
}

// Runs microui's text field `id` over `buffer`: once for the pointer, and when
// it has the keyboard, once more for each key and text of the input in turn,
// as microui takes them all as if they came at once. The keyboard is where
// `ctx.focus` says, which a press in the field and Enter change.
@(private = "file")
text_box_input :: proc(ctx: ^Ui_Context, buffer: ^[dynamic]u8, id: microui.Id, rect: microui.Rect) {
	Text_Box :: struct {
		mu:     ^microui.Context,
		buffer: ^[dynamic]u8,
		id:     microui.Id,
		rect:   microui.Rect,
		// The commands before its own, which every run paints anew.
		start:  i32,
	}
	run :: proc(self: ^Text_Box, down: microui.Key_Set = {}, pressed: microui.Key_Set = {}, text := "") {
		mu := self.mu
		// microui edits in place, and drops what there is no room for.
		reserve(self.buffer, len(self.buffer) + len(text) + 1)
		length := len(self.buffer)
		mu.command_list.idx = self.start
		mu.key_down_bits, mu.key_pressed_bits = down, pressed
		microui.input_text(mu, text)
		microui.textbox_raw(mu, raw_data(self.buffer^)[:cap(self.buffer)], &length, self.id, self.rect, {.NO_FRAME})
		strings.builder_reset(&mu.text_input)
		mu.key_down_bits, mu.key_pressed_bits = {}, {}
		non_zero_resize(self.buffer, length)
	}

	mu := ctx.mu
	state := &mu.textbox_state
	box := Text_Box{mu, buffer, id, rect, mu.command_list.idx}
	if ctx.focus.id == id {
		microui.set_focus(mu, id)
		if state.id != u64(id) {
			// microui starts a field it doesn't know at its start.
			state.id = u64(id)
			state.selection = len(buffer)
		}
	} else if mu.focus_id == id {
		microui.set_focus(mu, 0)
	}
	selection := state.selection
	length := len(buffer)

	mouse_down, mouse_pressed := mu.mouse_down_bits, mu.mouse_pressed_bits
	held := ctx.pressed_id == id
	if !held {
		// microui would take the keyboard away for a press elsewhere, and a drag
		// from there would move the cursor.
		mu.mouse_down_bits, mu.mouse_pressed_bits = {}, {}
	} else if ctx.pressed {
		// It puts the cursor where the button is down, and this one can be up
		// again.
		mu.mouse_down_bits += {.LEFT}
	}
	shift := .Shift in ctx.input.modifiers
	run(&box, {.SHIFT} if shift else {})
	mu.mouse_down_bits, mu.mouse_pressed_bits = {}, {}
	defer mu.mouse_down_bits, mu.mouse_pressed_bits = mouse_down, mouse_pressed
	if held && mu.focus_id == id && ctx.press_clicks > 1 && !shift {
		// The cursor is at the pointer: select what is there with what the press
		// selected.
		at := state.selection[0]
		unit := [2]int{0, len(buffer)} if ctx.press_clicks == 3 else word_at(state, buffer, at)
		if ctx.pressed {
			ctx.text_anchor = unit
		}
		anchor := ctx.text_anchor
		if at < anchor[0] {
			state.selection = {unit[0], anchor[1]}
		} else if at > anchor[1] {
			state.selection = {unit[1], anchor[0]}
		} else {
			state.selection = {anchor[1], anchor[0]}
		}
		run(&box)
	}

	for event in ctx.input.events {
		if mu.focus_id != id {
			break
		}
		#partial switch e in event {
		case Event_Text:
			text := string(e)
			for len(text) > 0 {
				// As much as microui stores of an input, in whole characters.
				n := min(len(text), microui.MAX_TEXT_STORE)
				for n < len(text) && n > 0 && !utf8.rune_start(text[n]) {
					n -= 1
				}
				if n == 0 {
					break
				}
				run(&box, text = text[:n])
				text = text[n:]
			}
		case Event_Copy:
			run(&box, {.CTRL}, {.C})
		case Event_Cut:
			run(&box, {.CTRL}, {.X})
		case Event_Paste:
			line := transmute([]u8)strings.clone(string(e), context.temp_allocator)
			for &b in line {
				if b == '\n' || b == '\r' {
					b = ' '
				}
			}
			ctx.pasted = string(line)
			reserve(buffer, len(buffer) + len(line) + 1)
			run(&box, {.CTRL}, {.V})
		case Event_Key:
			if !e.pressed {
				continue
			}
			shift := microui.Key_Set{.SHIFT} if .Shift in e.modifiers else {}
			by_word := microui.Key_Set{.CTRL} if .Alt in e.modifiers || .Ctrl in e.modifiers else {}
			to_end := .Command in e.modifiers
			has_selection := mu.textbox_state.selection[0] != mu.textbox_state.selection[1]
			#partial switch e.key {
			case .Enter:
				run(&box, {}, {.RETURN})
			case .Backspace:
				if to_end && !has_selection {
					run(&box, {.SHIFT}, {.HOME})
				}
				run(&box, {} if to_end else by_word, {.BACKSPACE})
			case .Delete:
				if to_end && !has_selection {
					run(&box, {.SHIFT}, {.END})
				}
				run(&box, {} if to_end else by_word, {.DELETE})
			case .Arrow_Left:
				run(&box, shift if to_end else shift + by_word, {.HOME if to_end else .LEFT})
			case .Arrow_Right:
				run(&box, shift if to_end else shift + by_word, {.END if to_end else .RIGHT})
			case .Home, .Arrow_Up:
				run(&box, shift, {.HOME})
			case .End, .Arrow_Down:
				run(&box, shift, {.END})
			case .A:
				if .Command in e.modifiers {
					run(&box, {.CTRL}, {.A})
				} else if .Ctrl in e.modifiers {
					run(&box, shift, {.HOME})
				}
			}
		}
	}

	if mu.focus_id != id {
		if ctx.focus.id == id {
			ctx.focus.id = 0
		}
		return
	}
	focus_request(&ctx.focus, id)
	ctx.focus.keeps = {.Horizontal, .Vertical}
	clicked := ctx.released_click && ctx.released_id == id
	if held || clicked || state.selection != selection || len(buffer) != length {
		ctx.text_edit_time = ctx.now
	}
	text_box_blink_cursor(ctx, box.start)
}

// Hides the cursor of the text field whose commands are from `start` on, or
// widens microui's: it blinks from when the field last changed, while the
// window has the keyboard.
@(private = "file")
text_box_blink_cursor :: proc(ctx: ^Ui_Context, start: i32) {
	list := &ctx.mu.command_list
	last: ^microui.Command
	for at := start; at < list.idx; at += last.size {
		last = (^microui.Command)(&list.items[at])
	}
	if last == nil {
		return
	}
	cursor, ok := last.variant.(^microui.Command_Rect)
	if !ok || cursor.rect.w != 1 {
		return // It is where nothing shows.
	}
	cycle := math.mod(ctx.now - ctx.text_edit_time, 2.0 * CURSOR_BLINK_TIME)
	shows := cycle < CURSOR_BLINK_TIME
	if ctx.input.focused {
		rest := (CURSOR_BLINK_TIME if shows else 2.0 * CURSOR_BLINK_TIME) - cycle
		ui_context_request_repaint_after(ctx, time.Duration(rest * f64(time.Second)))
	}
	if shows && ctx.input.focused {
		cursor.rect.x -= 1
		cursor.rect.w = 2
	} else {
		list.idx -= last.size
	}
}

// From where to where the word at the byte `at` of `buffer` goes; from `at` to
// itself between two spaces.
@(private = "file", require_results)
word_at :: proc(state: ^textedit.State, buffer: ^[dynamic]u8, at: int) -> [2]int {
	text := strings.Builder{buffer^}
	state.builder = &text
	defer state.builder = nil
	state.selection = at
	return {textedit.translate_position(state, .Word_Start), textedit.translate_position(state, .Word_End)}
}
