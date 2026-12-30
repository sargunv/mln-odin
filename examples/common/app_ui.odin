package mln_examples_common

// A panel is evaluated either to describe its current rows or to deliver one
// edit. Only the edited row gets a scene, so building a snapshot cannot change
// the map.

import "base:runtime"
import "core:strings"
import "mln:support"

// One evaluation of a panel: make it with `ui_describe` or `ui_edit`, pass it to
// the panel, and read `rows` of one that describes.
//
// Each `ui_*` proc of a control describes its row, or, when the edit is one of
// its row and changes what it shows, returns the scene to answer it in; else
// nil. A control's `id` and `label` are constants, and so are the keys and labels
// of its options.
@(private)
Ui :: struct {
	camera: Live_Camera,
	// What the panel shows, with what its rows own, from its allocator, an arena or
	// temp memory.
	rows:   [dynamic]Control,
	// Where the edit is answered; nil while the rows are described.
	scene:  ^Scene, // Borrowed.
	// The control the edit is of, and its new value.
	target: string, // Borrowed.
	value:  Control_Value, // Borrowed.
}

@(private, require_results)
ui_describe :: proc(camera: Live_Camera, allocator: runtime.Allocator) -> Ui {
	return Ui{camera = camera, rows = make([dynamic]Control, allocator)}
}

@(private, require_results)
ui_edit :: proc(camera: Live_Camera, id: string, value: Control_Value, scene: ^Scene) -> Ui {
	return Ui{camera = camera, scene = scene, target = id, value = value}
}

@(private = "file")
ui_row :: proc(self: ^Ui, id, label: string, kind: Control_Kind) {
	append(&self.rows, Control{id = id, label = label, kind = kind})
}

// The edit's value: not ok when it is of another control than `id`, or of
// another type.
@(private = "file", require_results)
ui_edited :: proc(self: ^Ui, id: string, $T: typeid) -> (value: T, ok: bool) {
	if self.scene == nil || self.target != id {
		return {}, false
	}
	return self.value.(T)
}

// `text`, for a row that outlives it.
@(private = "file", require_results)
ui_text :: proc(self: ^Ui, text: string) -> string {
	return strings.clone(text, self.rows.allocator)
}

// Copies `text`.
@(private)
ui_stat :: proc(self: ^Ui, id, text: string) {
	if self.scene == nil {
		ui_row(self, id, "", Control_Kind_Stat{text = ui_text(self, text)})
	}
}

@(private)
ui_switch :: proc(self: ^Ui, id, label: string, current: ^bool) -> ^Scene {
	if self.scene == nil {
		ui_row(self, id, label, Control_Kind_Switch{value = current^})
		return nil
	}
	if on, ok := ui_edited(self, id, bool); ok && on != current^ {
		current^ = on
		return self.scene
	}
	return nil
}

// A button that plays or pauses. With a scene, `next` is whether it plays from
// now on.
@(private)
ui_play :: proc(self: ^Ui, id, play, pause: string, playing: bool) -> (next: bool, cx: ^Scene) {
	if self.scene == nil {
		ui_row(self, id, "", Control_Kind_Play{playing = playing, play_label = play, pause_label = pause})
		return playing, nil
	}
	if _, ok := ui_edited(self, id, Control_Value_Trigger); ok {
		return !playing, self.scene
	}
	return playing, nil
}

// `unit` is a constant.
@(private)
ui_slider :: proc(self: ^Ui, id, label: string, current: ^f64, min_, max_, step: f64, unit: string) -> ^Scene {
	if self.scene == nil {
		ui_row(
			self,
			id,
			label,
			Control_Kind_Slider{value = current^, min = min_, max = max_, step = step, unit = unit},
		)
		return nil
	}
	value, ok := ui_number(self, id, min_, max_)
	if !ok {
		return nil
	}
	current^ = value
	return self.scene
}

// A slider at the live camera's `field`, in degrees.
@(private)
ui_live_slider :: proc(
	self: ^Ui,
	id, label: string,
	field: Camera_Field,
	min_, max_: f64,
) -> (
	value: f64,
	cx: ^Scene,
) {
	if self.scene == nil {
		current: f64
		switch field {
		case .Pitch:
			current = self.camera.pitch
		case .Bearing:
			current = self.camera.bearing
		case .Roll:
			current = self.camera.roll
		case .Fov:
			current = self.camera.fov
		}
		ui_row(
			self,
			id,
			label,
			Control_Kind_Slider{value = current, min = min_, max = max_, step = 1.0, unit = "°", live = field},
		)
		return
	}
	number, ok := ui_number(self, id, min_, max_)
	return number, self.scene if ok else nil
}

// A slider with a text of its own for its value. Copies `display`.
@(private)
ui_slider_display :: proc(
	self: ^Ui,
	id, label: string,
	current: f64,
	min_, max_, step: f64,
	display: string,
) -> (
	value: f64,
	cx: ^Scene,
) {
	if self.scene == nil {
		ui_row(
			self,
			id,
			label,
			Control_Kind_Slider {
				value = current,
				min = min_,
				max = max_,
				step = step,
				display = ui_text(self, display),
			},
		)
		return
	}
	number, ok := ui_number(self, id, min_, max_)
	return number, self.scene if ok else nil
}

// The edit's number, within the slider's range.
@(private = "file", require_results)
ui_number :: proc(self: ^Ui, id: string, min_, max_: f64) -> (value: f64, ok: bool) {
	number := ui_edited(self, id, f64) or_return
	return support.min_num(support.max_num(number, min_), max_), support.is_finite(number)
}

// Copies `current`. The text it returns is borrowed: valid as long as the edit.
@(private)
ui_search :: proc(self: ^Ui, id, label, current, placeholder: string) -> (value: string, cx: ^Scene) {
	if self.scene == nil {
		ui_row(self, id, label, Control_Kind_Search{value = ui_text(self, current), placeholder = placeholder})
		return
	}
	text, ok := ui_edited(self, id, string)
	return text, self.scene if ok else nil
}

// The destinations `items`, of which `active` is the one shown now. Copies both.
// An edit is one of `items`: the id it returns is `items`'s own.
@(private)
ui_places :: proc(
	self: ^Ui,
	id, label: string,
	items: []Place_Item,
	active: Maybe(string),
) -> (
	place: string,
	cx: ^Scene,
) {
	if self.scene == nil {
		kind := Control_Kind_Places {
			items = make([]Place_Item, len(items), self.rows.allocator),
		}
		for item, i in items {
			kind.items[i] = {
				id   = ui_text(self, item.id),
				name = ui_text(self, item.name),
			}
			if subtitle, ok := item.subtitle.?; ok {
				kind.items[i].subtitle = ui_text(self, subtitle)
			}
		}
		if text, ok := active.?; ok {
			kind.active = ui_text(self, text)
		}
		ui_row(self, id, label, kind)
		return
	}
	target, ok := ui_edited(self, id, string)
	if !ok {
		return
	}
	for item in items {
		if item.id == target {
			return item.id, self.scene
		}
	}
	return
}

// An option of `ui_select`: the value the app uses, its key and its label.
@(private)
Ui_Option :: struct($T: typeid) {
	value: T,
	key:   string,
	label: string,
}

@(private)
ui_select :: proc(self: ^Ui, id, label: string, current: ^$T, options: []Ui_Option(T)) -> ^Scene {
	if self.scene == nil {
		kind := Control_Kind_Segmented {
			options = make([]Segment_Option, len(options), self.rows.allocator),
		}
		for option, i in options {
			kind.options[i] = {
				value = option.key,
				label = option.label,
			}
			if option.value == current^ && kind.value == "" {
				kind.value = option.key
			}
		}
		ui_row(self, id, label, kind)
		return nil
	}
	key := ui_edited(self, id, string) or_else ""
	for option in options {
		if option.key == key {
			if option.value == current^ {
				return nil
			}
			current^ = option.value
			return self.scene
		}
	}
	return nil
}

// A choice whose key is also the value stored by the demo: `options` are the keys
// and their labels. `current` is one of the keys.
@(private)
ui_choice :: proc(self: ^Ui, id, label: string, current: ^string, options: [][2]string) -> ^Scene {
	choices := make([]Ui_Option(string), len(options), context.temp_allocator)
	for option, i in options {
		choices[i] = {option[0], option[0], option[1]}
	}
	return ui_select(self, id, label, current, choices)
}
