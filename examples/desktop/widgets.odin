package mln_examples_desktop

import "base:runtime"
import "core:math"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Reusable UI primitives and attribution rendering for the desktop shell.

@(private)
hairline :: proc(ui: ^Ui, color: Color32) {
	hairline_width(ui, ui_available_width(ui), color)
}

@(private)
hairline_width :: proc(ui: ^Ui, width: f32, color: Color32) {
	rect, _ := ui_allocate_exact_size(ui, {support.max_num(width, 1.0), 1.0}, .Hover)
	painter := ui_painter(ui)
	y := rect_center(rect).y
	ui_painter_line_segment(&painter, {{rect.min.x, y}, {rect.max.x, y}}, {1.0, color})
}

@(private, require_results)
chevron_chip :: proc(ui: ^Ui, up: bool, palette: ^Palette) -> Response {
	rect, resp := ui_allocate_exact_size(ui, {26.0, 26.0}, .Click)
	resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
	painter := ui_painter(ui)
	if resp.hovered {
		ui_painter_rect_filled(&painter, rect, 6.0, palette.hover)
	}
	center := rect_center(rect)
	dy := f32(-2.2) if up else 2.2
	stroke := Stroke{1.6, palette.ink_muted}
	ui_painter_line_segment(&painter, {{center.x - 4.5, center.y - dy}, {center.x, center.y + dy}}, stroke)
	ui_painter_line_segment(&painter, {{center.x, center.y + dy}, {center.x + 4.5, center.y - dy}}, stroke)
	return resp
}

@(private, require_results)
icon_chip :: proc(ui: ^Ui, label: string, palette: ^Palette, active: bool) -> Response {
	rect, resp := ui_allocate_exact_size(ui, {26.0, 26.0}, .Click)
	resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
	fill := COLOR32_TRANSPARENT
	if active {
		fill = color32_gamma_multiply(palette.accent, 0.15)
	} else if resp.hovered {
		fill = palette.hover
	}
	painter := ui_painter(ui)
	ui_painter_rect_filled(&painter, rect, 6.0, fill)
	ui_painter_text(
		&painter,
		rect_center(rect),
		.Center_Center,
		{text = label, size = 13.0, color = palette.accent if active else palette.ink_muted},
	)
	return resp
}

// A segment's value and its label.
@(private)
Segmented_Bar_Option :: struct {
	value: string, // Borrowed: valid for the call, and as long as the caller uses the picked value.
	label: string, // Borrowed: valid for the call.
}

// Returns the value of the segment that was picked, borrowed from `options`.
@(private, require_results)
segmented_bar :: proc(
	ui: ^Ui,
	options: []Segmented_Bar_Option,
	current: string,
	palette: ^Palette,
) -> (
	picked: string,
	ok: bool,
) {
	content := frame_begin(ui, {fill = palette.well, corner_radius = 8.0, inner_margin = {3.0, 3.0}})
	defer frame_end(content)
	cols := ui_columns_begin(content, max(len(options), 1))
	defer ui_columns_end(cols)
	for option, i in options {
		selected := option.value == current
		if segment_pill(&cols[i], option.label, selected, palette).clicked && !selected {
			picked, ok = option.value, true
		}
	}
	return
}

@(private, require_results)
segment_pill :: proc(ui: ^Ui, label: string, selected: bool, palette: ^Palette) -> Response {
	rect, resp := ui_allocate_exact_size(ui, {ui_available_width(ui), 28.0}, .Click)
	resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
	fill := COLOR32_TRANSPARENT
	if selected {
		fill = palette.surface
	} else if resp.hovered {
		fill = palette.hover
	}
	painter := ui_painter(ui)
	ui_painter_rect_filled(&painter, rect, 6.0, fill)
	if selected {
		ui_painter_rect_stroke(&painter, rect, 6.0, {1.0, palette.rule}, .Inside)
	}
	ui_painter_text(
		&painter,
		rect_center(rect),
		.Center_Center,
		{text = label, size = 12.0, color = palette.ink if selected else palette.ink_muted},
	)
	return resp
}

@(private, require_results)
pill_switch :: proc(ui: ^Ui, checked: ^bool, palette: ^Palette) -> Response {
	rect, resp := ui_allocate_exact_size(ui, {36.0, 20.0}, .Click)
	resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
	if resp.clicked {
		checked^ = !checked^
		resp.changed = true
	}
	painter := ui_painter(ui)
	ui_painter_rect_filled(&painter, rect, 10.0, palette.accent if checked^ else palette.well)
	knob_x := rect.max.x - 10.0 if checked^ else rect.min.x + 10.0
	ui_painter_circle_filled(&painter, {knob_x, rect_center(rect).y}, 7.5, palette.surface)
	return resp
}

@(private, require_results)
tool_tile :: proc(ui: ^Ui, label: string, active: bool, palette: ^Palette) -> Response {
	rect, resp := ui_allocate_exact_size(ui, {ui_available_width(ui), 34.0}, .Click)
	resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
	fill := palette.surface
	if active {
		fill = color32_gamma_multiply(palette.accent, 0.14)
	} else if resp.hovered {
		fill = palette.hover
	}
	painter := ui_painter(ui)
	stroke := Stroke{1.0, palette.accent if active else palette.rule}
	ui_painter_rect(&painter, rect, 8.0, fill, stroke, .Inside)
	ui_painter_text(
		&painter,
		rect_center(rect),
		.Center_Center,
		{text = label, size = 12.0, color = palette.accent if active else palette.ink},
	)
	return resp
}

@(private)
Proj_Icon :: enum {
	Flat,
	Globe,
}

@(private, require_results)
projection_button :: proc(ui: ^Ui, icon: Proj_Icon, selected: bool, palette: ^Palette) -> Response {
	rect, resp := ui_allocate_exact_size(ui, {TOOL_BTN, TOOL_BTN}, .Click)
	resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
	fill, fg := COLOR32_TRANSPARENT, palette.ink_muted
	if selected {
		fill, fg = palette.accent, palette.accent_text
	} else if resp.hovered {
		fill, fg = palette.hover, palette.ink
	}
	painter := ui_painter(ui)
	p := &painter
	ui_painter_rect_filled(p, rect, 8.0, fill)
	center := rect_center(rect)
	stroke := Stroke{1.5, fg}
	switch icon {
	case .Flat:
		r := rect_from_center_size(center, {15.0, 11.0})
		ui_painter_rect_stroke(p, r, 2.0, stroke, .Middle)
		ui_painter_line_segment(p, {{center.x - 2.5, r.min.y}, {center.x - 2.5, r.max.y}}, stroke)
		ui_painter_line_segment(p, {{center.x + 2.5, r.min.y}, {center.x + 2.5, r.max.y}}, stroke)
	case .Globe:
		ui_painter_circle_stroke(p, center, 7.5, stroke)
		ui_painter_line_segment(p, {{center.x - 7.5, center.y}, {center.x + 7.5, center.y}}, stroke)
		// Curved meridian ellipse so it reads clearly as a globe.
		meridian_l, meridian_r: [11][2]f32
		for i in 0 ..= 10 {
			t := -math.PI / 2 + math.PI * (f32(i) / 10.0)
			sin, cos := support.sin_cos(t)
			meridian_l[i] = {center.x - 3.6 * cos, center.y + 7.5 * sin}
			meridian_r[i] = {center.x + 3.6 * cos, center.y + 7.5 * sin}
		}
		ui_painter_line(p, meridian_l[:], {1.2, fg})
		ui_painter_line(p, meridian_r[:], {1.2, fg})
	}
	return resp
}

@(private, require_results)
square_text_button :: proc(ui: ^Ui, label: string, palette: ^Palette) -> Response {
	rect, resp := ui_allocate_exact_size(ui, {TOOL_BTN, TOOL_BTN}, .Click)
	resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
	painter := ui_painter(ui)
	if resp.hovered {
		ui_painter_rect_filled(&painter, rect, 8.0, palette.hover)
	}
	ui_painter_text(&painter, rect_center(rect), .Center_Center, {text = label, size = 16.0, color = palette.ink})
	return resp
}

@(private, require_results)
compass_button :: proc(
	ui: ^Ui,
	north_direction: mln_style.North_Direction,
	bearing_deg: f64,
	palette: ^Palette,
) -> Response {
	// A needle's half, from the middle to its tip `length` up and turned by
	// `angle`.
	needle :: proc(p: ^Ui_Painter, center: [2]f32, angle, half_width, length: f32, fill: Color32) {
		sin, cos := support.sin_cos(angle)
		points := [3][2]f32{{0.0, -length}, {half_width, 0.0}, {-half_width, 0.0}}
		for &v in points {
			v = {center.x + v.x * cos - v.y * sin, center.y + v.x * sin + v.y * cos}
		}
		ui_painter_convex_polygon(p, points[:], fill, {})
	}

	rect, resp := ui_allocate_exact_size(ui, {TOOL_BTN, TOOL_BTN}, .Click)
	resp = response_on_hover_cursor(resp, ui, .Pointing_Hand)
	painter := ui_painter(ui)
	if resp.hovered {
		ui_painter_rect_filled(&painter, rect, 8.0, palette.hover)
	}
	center := rect_center(rect)
	switch direction in north_direction {
	case f64:
		angle := f32(math.to_radians(direction))
		needle(&painter, center, angle, 3.6, 9.0, palette.signal)
		needle(&painter, center, angle, 3.6, -9.0, palette.ink_muted)
	case mln_style.Pole:
		ui_painter_circle_stroke(&painter, center, 7.0, {1.5, palette.ink_muted})
		ui_painter_circle_filled(&painter, center, 2.8, palette.signal)
	case mln_style.North_Direction_Unavailable:
		angle := f32(math.to_radians(-bearing_deg))
		needle(&painter, center, angle, 3.2, 8.0, palette.ink_muted)
		needle(&painter, center, angle, 3.2, -8.0, palette.rule)
	}
	return resp
}

@(private)
render_attributions :: proc(ui: ^Ui, entries: []string, palette: ^Palette) {
	rendered_texts := make([dynamic]string, context.temp_allocator)
	next_entry: for entry in entries {
		items := parse_attribution_pieces(entry, context.temp_allocator)
		plain := strings.builder_make(context.temp_allocator)
		for item in items {
			strings.write_string(&plain, item.text)
		}
		trimmed := support.trim(strings.to_string(plain))
		if trimmed == "" {
			continue
		}
		for seen in rendered_texts {
			if strings.contains(seen, trimmed) {
				continue next_entry
			}
		}
		if len(rendered_texts) > 0 {
			ui_label(ui, {text = "·", size = 11.0, color = palette.ink_muted})
		}
		append(&rendered_texts, trimmed)
		for item in items {
			t := support.trim(item.text)
			if t == "" {
				continue
			}
			text := Rich_Text {
				text  = t,
				size  = 11.0,
				color = palette.ink_muted,
			}
			if url, ok := item.url.?; ok {
				ui_hyperlink_to(ui, text, url)
			} else {
				ui_label(ui, text)
			}
		}
	}
}

// A piece of an attribution: its text, and the link it is of, if of one.
@(private)
Attribution_Piece :: struct {
	text: string, // Owned.
	url:  Maybe(string), // Owned.
}

// Returns memory from `allocator`: each piece's strings and the list, which
// `render_attributions` leaves to temp memory.
@(private, require_results)
parse_attribution_pieces :: proc(html: string, allocator := context.allocator) -> []Attribution_Piece {
	text_of :: proc(html: string, allocator: runtime.Allocator) -> string {
		return decode_entities(strip_tags(html, context.temp_allocator), allocator)
	}

	out := make([dynamic]Attribution_Piece, allocator)
	rest := html
	for {
		start := strings.index(rest, "<a ")
		if start < 0 {
			break
		}
		if before := text_of(rest[:start], context.temp_allocator); support.trim(before) != "" {
			append(&out, Attribution_Piece{strings.clone(before, allocator), nil})
		}
		rest = rest[start:]
		tag_end := strings.index_byte(rest, '>')
		if tag_end < 0 {
			break
		}
		href, has_href := extract_href(rest[:tag_end], context.temp_allocator)
		has_href &&= strings.has_prefix(href, "http://") || strings.has_prefix(href, "https://")
		rest = rest[tag_end + 1:]
		close := strings.index(rest, "</a>")
		if close < 0 {
			break
		}
		if label := text_of(rest[:close], context.temp_allocator); support.trim(label) != "" {
			piece := Attribution_Piece {
				text = strings.clone(label, allocator),
			}
			if has_href {
				piece.url = strings.clone(href, allocator)
			}
			append(&out, piece)
		}
		rest = rest[close + len("</a>"):]
	}
	if tail := text_of(rest, context.temp_allocator); support.trim(tail) != "" {
		append(&out, Attribution_Piece{strings.clone(tail, allocator), nil})
	}
	return out[:]
}

// Returns memory from `allocator`.
@(private = "file", require_results)
extract_href :: proc(tag: string, allocator := context.allocator) -> (href: string, ok: bool) {
	HREF :: "href="
	idx := strings.index(tag, HREF)
	if idx < 0 || idx + len(HREF) == len(tag) {
		return "", false
	}
	after := tag[idx + len(HREF):]
	if quote := after[0]; quote == '"' || quote == '\'' {
		inner := after[1:]
		end := strings.index_byte(inner, quote)
		if end < 0 {
			return "", false
		}
		return strings.clone(inner[:end], allocator), true
	}
	end := len(after)
	for ch, i in after {
		if support.is_whitespace(ch) {
			end = i
			break
		}
	}
	return strings.clone(after[:end], allocator), true
}

// Returns memory from `allocator`.
@(private = "file", require_results)
strip_tags :: proc(s: string, allocator := context.allocator) -> string {
	out := make([dynamic]u8, 0, len(s), allocator)
	in_tag := false
	for ch in transmute([]u8)s {
		switch ch {
		case '<':
			in_tag = true
		case '>':
			in_tag = false
		case:
			if !in_tag {
				append(&out, ch)
			}
		}
	}
	return string(out[:])
}

// Returns memory from `allocator`.
@(private = "file", require_results)
decode_entities :: proc(text: string, allocator := context.allocator) -> string {
	text := text
	for entity in ([7][2]string{{"&copy;", "©"}, {"&#169;", "©"}, {"&nbsp;", " "}, {"&lt;", "<"}, {"&gt;", ">"}, {"&quot;", "\""}, {"&amp;", "&"}}) {
		text, _ = strings.replace_all(text, entity[0], entity[1], context.temp_allocator)
	}
	return strings.clone(text, allocator)
}
