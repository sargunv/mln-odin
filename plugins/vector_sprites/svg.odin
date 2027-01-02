package mln_plugins_vector_sprites

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import kurbo "mln:third_party/kurbo"

// An SVG document, and how its elements draw.

// How many elements a document may draw, those that `use` repeats included, and how
// deep they may nest.
@(private = "file")
MAX_DRAWN :: 65_536
@(private = "file")
MAX_NESTING :: 160
// How many layers a document may take for opacity, clip paths and masks, and how many
// bytes of outlines it may draw.
@(private = "file")
MAX_LAYERS :: 1024
@(private = "file")
MAX_OUTLINES :: 16 * MAX_DOCUMENT_BYTES

// What it has is from the arena that `svg_parse` was given, and borrows the text.
@(private)
Svg_Document :: struct {
	xml:       Xml_Document,
	ids:       map[string]Xml_Id,
	rules:     []Css_Rule,
	// In pixels.
	size:      [2]f64,
	allocator: runtime.Allocator,
}

// Parses `text`. The result borrows it, and the rest is from `allocator`, an arena's.
// The error lives in temp memory.
@(private)
svg_parse :: proc(text: string, allocator: runtime.Allocator) -> (document: Svg_Document, err: mln_plugin.Error) {
	document.allocator = allocator
	document.xml = xml_parse(text, allocator) or_return
	document.ids = make(map[string]Xml_Id, allocator)
	rules := make([dynamic]Css_Rule, allocator)
	for &element, i in document.xml.elements {
		if id, ok := xml_attribute(&element, "id"); ok && id not_in document.ids {
			document.ids[id] = Xml_Id(i)
		}
		if element.name == "style" {
			css_parse(&rules, strings.concatenate(element.text[:], allocator), allocator)
		}
	}
	document.rules = rules[:]

	root := &document.xml.elements[0]
	view_box, has_view_box := parse_view_box(&document, root)
	// A missing size is that of the view box, and one alone keeps its shape.
	whole := view_box.size if has_view_box else {100, 100}
	given: [2]bool
	for name, axis in ([2]string{"width", "height"}) {
		if value, ok := xml_attribute(root, name); ok {
			document.size[axis], given[axis] = parse_length(value, whole[axis], DEFAULT_FONT_SIZE)
		}
		if !given[axis] {
			document.size[axis] = whole[axis]
		}
	}
	if has_view_box && given.x != given.y {
		if given.x {
			document.size.y = document.size.x * whole.y / whole.x
		} else {
			document.size.x = document.size.y * whole.x / whole.y
		}
	}
	if !(document.size.x > 0 && document.size.y > 0) {
		return {}, mln_plugin.error_invalid_argument("the SVG has an invalid size")
	}
	return document, nil
}

// Draws `document`, which `transform` brings to pixels, into `rgba`, `width` by
// `height` pixels of premultiplied RGBA that are zero.
//
// It draws paths, the basic shapes, groups, `use`, `symbol` and nested `svg`, filled
// and stroked, with colors and gradients, opacity, clip paths and masks, styled by
// attributes and by style sheets whose selectors name an element, its classes or its
// id. It leaves out text, images, patterns, markers, filters, animations and scripts.
@(private)
svg_render :: proc(document: ^Svg_Document, width, height: int, transform: kurbo.Affine, rgba: []u8) {
	r := Renderer {
		document = document,
		raster   = raster_make(width, height, document.allocator),
	}
	defer raster_destroy(&r.raster)
	canvas := canvas_make(width, height, document.allocator)
	style := STYLE_DEFAULT
	viewport := document.size
	transform := transform
	root := &document.xml.elements[0]
	if view_box, ok := parse_view_box(document, root); ok {
		aspect, _ := xml_attribute(root, "preserveAspectRatio")
		transform = kurbo.affine_mul(transform, view_box_transform(view_box, viewport, aspect))
		viewport = view_box.size
	}
	draw_element(&r, &canvas, 0, {style = style, transform = transform, viewport = viewport}, 0, .Root)
	for pixel, i in canvas.pixels {
		for channel, j in pixel {
			rgba[i * 4 + j] = support.saturating_cast(u8, channel * 255 + 0.5)
		}
	}
}

@(private = "file")
DEFAULT_FONT_SIZE :: 16

@(private = "file")
Paint_Server :: struct {
	id:       string,
	// What draws where there is no such gradient; nil for nothing.
	fallback: Maybe(Svg_Color),
}

// nil: none.
@(private = "file")
Svg_Paint :: union {
	Svg_Color,
	Paint_Server,
}

// The properties that an element's children inherit.
@(private = "file")
Style :: struct {
	color:          Svg_Color,
	font_size:      f64,
	visible:        bool,
	fill:           Svg_Paint,
	fill_opacity:   f64,
	fill_rule:      Fill_Rule,
	clip_rule:      Fill_Rule,
	stroke:         Svg_Paint,
	stroke_opacity: f64,
	stroke_style:   Stroke_Style,
}

@(private = "file")
STYLE_DEFAULT :: Style {
	color = SVG_BLACK,
	font_size = DEFAULT_FONT_SIZE,
	visible = true,
	fill = SVG_BLACK,
	fill_opacity = 1,
	stroke_opacity = 1,
	stroke_style = {width = 1, miter_limit = 4},
}

@(private = "file")
Context :: struct {
	style:     Style,
	// To pixels.
	transform: kurbo.Affine,
	// The size that percentages are of.
	viewport:  [2]f64,
}

@(private = "file")
Renderer :: struct {
	document: ^Svg_Document,
	raster:   Raster,
	drawn:    int,
	layers:   int,
	outlines: int,
	// The clip paths and masks being drawn, which may not draw themselves.
	open:     [dynamic; 16]Xml_Id,
}

@(private = "file")
Draw_As :: enum {
	// The document's own `svg` element, whose size and view box are applied.
	Root,
	Normal,
	// What a `use` names: a `symbol` too, as a nested `svg`.
	Used,
	// A clip path's shape: its fill alone, by `clip-rule`, opaque.
	Clip,
}

@(private = "file")
View_Box :: struct {
	min:  [2]f64,
	size: [2]f64,
}

@(private = "file", require_results)
parse_view_box :: proc(document: ^Svg_Document, element: ^Xml_Element) -> (view_box: View_Box, ok: bool) {
	text := xml_attribute(element, "viewBox") or_return
	n := parse_numbers(text, document.allocator)
	if len(n) != 4 || !(n[2] > 0 && n[3] > 0) {
		return
	}
	return {{n[0], n[1]}, {n[2], n[3]}}, true
}

// Places `view_box` in a viewport of `size`, as `aspect`, a `preserveAspectRatio`,
// says.
@(private = "file", require_results)
view_box_transform :: proc(view_box: View_Box, size: [2]f64, aspect_ratio: string) -> kurbo.Affine {
	scale := size / view_box.size
	aspect := strings.trim_space(aspect_ratio)
	at: [2]f64
	if !strings.has_prefix(aspect, "none") {
		scale = max(scale.x, scale.y) if strings.has_suffix(aspect, "slice") else min(scale.x, scale.y)
		for names, axis in ([2][3]string{{"xMin", "xMid", "xMax"}, {"YMin", "YMid", "YMax"}}) {
			part: f64 = 0.5
			if strings.contains(aspect, names[0]) {
				part = 0
			} else if strings.contains(aspect, names[2]) {
				part = 1
			}
			at[axis] = (size[axis] - view_box.size[axis] * scale[axis]) * part
		}
	}
	return {scale.x, 0, 0, scale.y, at.x - view_box.min.x * scale.x, at.y - view_box.min.y * scale.y}
}

// The value of the property `name` that `element` has itself, from its declarations
// or its attribute.
@(private = "file", require_results)
property :: proc(element: ^Xml_Element, declarations: []Xml_Attribute, name: string) -> (value: string, ok: bool) {
	for declaration in declarations {
		if declaration.name == name {
			return declaration.value, true
		}
	}
	value = xml_attribute(element, name) or_return
	return strings.trim_space(value), true
}

// Parses a paint; `ok` is false for an invalid one, which changes nothing.
@(private = "file", require_results)
parse_paint :: proc(text: string, current: Svg_Color) -> (paint: Svg_Paint, ok: bool) {
	if text == "none" {
		return nil, true
	}
	if text == "currentColor" || text == "currentcolor" {
		return current, true
	}
	if id, rest, is_reference := parse_reference(text); is_reference {
		server := Paint_Server {
			id = id,
		}
		if rest == "currentColor" {
			server.fallback = current
		} else if color, has_color := parse_color(rest); has_color {
			server.fallback = color
		}
		return server, true
	}
	color, is_color := parse_color(text)
	return color, is_color
}

// The style of `element` in a parent of the style `inherited`.
@(private = "file", require_results)
element_style :: proc(
	document: ^Svg_Document,
	element: ^Xml_Element,
	declarations: []Xml_Attribute,
	inherited: ^Style,
	viewport: [2]f64,
) -> Style {
	// The value of `name`, unless it inherits.
	own :: proc(element: ^Xml_Element, declarations: []Xml_Attribute, name: string) -> (value: string, ok: bool) {
		value = property(element, declarations, name) or_return
		return value, value != "" && value != "inherit"
	}
	style := inherited^
	if value, ok := own(element, declarations, "color"); ok {
		if color, valid := parse_color(value); valid {
			style.color = color
		}
	}
	if value, ok := own(element, declarations, "font-size"); ok {
		if size, valid := parse_length(value, style.font_size, style.font_size); valid && size > 0 {
			style.font_size = size
		}
	}
	if value, ok := own(element, declarations, "visibility"); ok {
		style.visible = value == "visible"
	}
	if value, ok := own(element, declarations, "fill"); ok {
		if paint, valid := parse_paint(value, style.color); valid {
			style.fill = paint
		}
	}
	if value, ok := own(element, declarations, "stroke"); ok {
		if paint, valid := parse_paint(value, style.color); valid {
			style.stroke = paint
		}
	}
	if value, ok := own(element, declarations, "fill-opacity"); ok {
		style.fill_opacity = parse_fraction(value) or_else style.fill_opacity
	}
	if value, ok := own(element, declarations, "stroke-opacity"); ok {
		style.stroke_opacity = parse_fraction(value) or_else style.stroke_opacity
	}
	if value, ok := own(element, declarations, "fill-rule"); ok {
		style.fill_rule = .Even_Odd if value == "evenodd" else .Non_Zero
	}
	if value, ok := own(element, declarations, "clip-rule"); ok {
		style.clip_rule = .Even_Odd if value == "evenodd" else .Non_Zero
	}
	stroke := &style.stroke_style
	diagonal := viewport_diagonal(viewport)
	if value, ok := own(element, declarations, "stroke-width"); ok {
		if width, valid := parse_length(value, diagonal, style.font_size); valid && width >= 0 {
			stroke.width = width
		}
	}
	if value, ok := own(element, declarations, "stroke-linecap"); ok {
		switch value {
		case "round":
			stroke.cap = .Round
		case "square":
			stroke.cap = .Square
		case:
			stroke.cap = .Butt
		}
	}
	if value, ok := own(element, declarations, "stroke-linejoin"); ok {
		switch value {
		case "round":
			stroke.join = .Round
		case "bevel":
			stroke.join = .Bevel
		case:
			stroke.join = .Miter
		}
	}
	if value, ok := own(element, declarations, "stroke-miterlimit"); ok {
		if limit, valid := parse_length(value, 0, 0); valid && limit >= 1 {
			stroke.miter_limit = limit
		}
	}
	if value, ok := own(element, declarations, "stroke-dashoffset"); ok {
		stroke.dash_offset = parse_length(value, diagonal, style.font_size) or_else 0
	}
	if value, ok := own(element, declarations, "stroke-dasharray"); ok {
		dashes := make([dynamic]f64, document.allocator)
		rest := value
		whole: f64
		for {
			dash := take_length(&rest, diagonal, style.font_size) or_break
			append(&dashes, max(dash, 0))
			whole += max(dash, 0)
			skip_comma(&rest)
		}
		if len(dashes) % 2 == 1 {
			append(&dashes, ..slice.clone(dashes[:], document.allocator))
		}
		stroke.dashes = dashes[:] if whole > 0 && support.is_finite(whole) else nil
	}
	return style
}

@(private = "file", require_results)
viewport_diagonal :: proc(viewport: [2]f64) -> f64 {
	return math.sqrt((viewport.x * viewport.x + viewport.y * viewport.y) / 2)
}

// The elements that `property`, a `clip-path`, `mask` or `href`, names.
@(private = "file", require_results)
referenced :: proc(document: ^Svg_Document, id: string, kind: string) -> (found: Xml_Id, ok: bool) {
	found = document.ids[id] or_return
	return found, kind == "" || document.xml.elements[found].name == kind
}

// Draws the element `id` and what is in it onto `canvas`.
@(private = "file")
draw_element :: proc(r: ^Renderer, canvas: ^Canvas, id: Xml_Id, parent: Context, depth: int, as: Draw_As) {
	document := r.document
	element := &document.xml.elements[id]
	is_group := false
	switch element.name {
	case "g", "a", "svg", "use", "switch":
		is_group = true
	case "symbol":
		is_group = as == .Used
		if !is_group {
			return
		}
	case "path", "rect", "circle", "ellipse", "line", "polyline", "polygon":
	case:
		// What only others refer to, or what this leaves out.
		return
	}
	r.drawn += 1
	if r.drawn > MAX_DRAWN || depth > MAX_NESTING {
		return
	}
	declarations := element_declarations(document.rules, element, document.allocator)
	if display, ok := property(element, declarations, "display"); ok && display == "none" {
		return
	}
	cx := parent
	cx.style = element_style(document, element, declarations, &cx.style, cx.viewport)
	if text, ok := property(element, declarations, "transform"); ok {
		transform, _ := parse_transform(text, document.allocator)
		cx.transform = kurbo.affine_mul(cx.transform, transform)
	}
	if !transform_is_regular(cx.transform) {
		return
	}

	opacity: f64 = 1
	if text, ok := property(element, declarations, "opacity"); ok {
		opacity = parse_fraction(text) or_else 1
	}
	if opacity == 0 {
		return
	}
	clip, mask := XML_NONE, XML_NONE
	if text, ok := property(element, declarations, "clip-path"); ok {
		if name, _, is_reference := parse_reference(text); is_reference {
			clip = referenced(document, name, "clipPath") or_else XML_NONE
		}
	}
	if text, ok := property(element, declarations, "mask"); ok && as != .Clip {
		if name, _, is_reference := parse_reference(text); is_reference {
			mask = referenced(document, name, "mask") or_else XML_NONE
		}
	}
	if as == .Clip {
		opacity = 1
	}
	if opacity == 1 && clip == XML_NONE && mask == XML_NONE {
		draw_contents(r, canvas, id, &cx, depth, as, is_group)
		return
	}

	// The element as a whole, on a layer of its own.
	r.layers += 1
	if r.layers > MAX_LAYERS {
		return
	}
	layer := canvas_make(canvas.width, canvas.height, context.allocator)
	defer canvas_destroy(&layer)
	draw_contents(r, &layer, id, &cx, depth, as, is_group)
	coverage := make([]f32, len(layer.pixels), context.allocator)
	defer delete(coverage, context.allocator)
	slice.fill(coverage, f32(opacity))
	if clip != XML_NONE {
		cut(r, coverage, clip, &cx, depth, element_bounds(r, id, &cx), false)
	}
	if mask != XML_NONE {
		cut(r, coverage, mask, &cx, depth, element_bounds(r, id, &cx), true)
	}
	canvas_draw_layer(canvas, &layer, coverage)
}

@(private = "file", require_results)
transform_is_regular :: proc(t: kurbo.Affine) -> bool {
	determinant := t[0] * t[3] - t[1] * t[2]
	return support.is_finite(determinant) && abs(determinant) > 1e-12
}

// Multiplies `coverage` by a clip path or a mask of an element drawn in `cx`, whose
// shape has `bounds`.
@(private = "file")
cut :: proc(r: ^Renderer, coverage: []f32, id: Xml_Id, cx: ^Context, depth: int, bounds: kurbo.Rect, luminance: bool) {
	document := r.document
	r.layers += 1
	if slice.contains(r.open[:], id) || len(r.open) == cap(r.open) || r.layers > MAX_LAYERS {
		// It refers to itself, for one.
		return
	}
	append(&r.open, id)
	defer pop(&r.open)
	element := &document.xml.elements[id]
	inner := Context {
		style     = STYLE_DEFAULT,
		transform = cx.transform,
		viewport  = cx.viewport,
	}
	units_name := "maskContentUnits" if luminance else "clipPathUnits"
	if units, _ := xml_attribute(element, units_name); units == "objectBoundingBox" {
		inner.transform = kurbo.affine_mul(inner.transform, box_transform(bounds))
	}
	if text, ok := xml_attribute(element, "transform"); ok && !luminance {
		transform, _ := parse_transform(text, document.allocator)
		inner.transform = kurbo.affine_mul(inner.transform, transform)
	}
	declarations := element_declarations(document.rules, element, document.allocator)
	inner.style = element_style(document, element, declarations, &inner.style, inner.viewport)

	width, height := r.raster.width, r.raster.height
	layer := canvas_make(width, height, context.allocator)
	defer canvas_destroy(&layer)
	if transform_is_regular(inner.transform) {
		for child := element.first_child; child != XML_NONE; child = document.xml.elements[child].next_sibling {
			draw_element(r, &layer, child, inner, depth + 1, .Normal if luminance else .Clip)
		}
	}
	region: []f32
	defer delete(region, context.allocator)
	if luminance {
		region = mask_region(r, element, cx, bounds)
	}
	for &value, i in coverage {
		pixel := layer.pixels[i]
		if luminance {
			value *= (0.2125 * pixel.r + 0.7154 * pixel.g + 0.0721 * pixel.b) * region[i]
		} else {
			value *= pixel.a
		}
	}
	// A clip path and a mask may have one of their own.
	for name in ([2]string{"clip-path", "mask"}) {
		text := property(element, declarations, name) or_continue
		other, _ := parse_reference(text) or_continue
		kind := "clipPath" if name == "clip-path" else "mask"
		if found, ok := referenced(document, other, kind); ok {
			cut(r, coverage, found, cx, depth + 1, bounds, name == "mask")
		}
	}
}

// The coverage of the rectangle that a mask is in. Returns memory from
// `context.allocator`.
@(private = "file", require_results)
mask_region :: proc(r: ^Renderer, element: ^Xml_Element, cx: ^Context, bounds: kurbo.Rect) -> []f32 {
	units, _ := xml_attribute(element, "maskUnits")
	in_user_space := units == "userSpaceOnUse"
	defaults := [4]string{"-10%", "-10%", "120%", "120%"}
	values: [4]f64
	for name, i in ([4]string{"x", "y", "width", "height"}) {
		whole := cx.viewport[i % 2] if in_user_space else 1
		text, ok := xml_attribute(element, name)
		if !ok {
			text = defaults[i]
		}
		values[i] = parse_length(text, whole, cx.style.font_size) or_else 0
	}
	transform := cx.transform
	if !in_user_space {
		transform = kurbo.affine_mul(transform, box_transform(bounds))
	}
	region := make([]f32, r.raster.width * r.raster.height, context.allocator)
	path := kurbo.bez_path_make(context.allocator)
	defer kurbo.bez_path_destroy(&path)
	path_rect(&path, values[0], values[1], values[2], values[3], {})
	raster_path(&r.raster, &path, transform, .Non_Zero)
	runs := raster_runs(&r.raster)
	for run in raster_runs_next(&runs) {
		for coverage, i in run.coverage {
			region[run.y * r.raster.width + run.x + i] = coverage
		}
	}
	return region
}

// Maps the unit square to `bounds`.
@(private = "file", require_results)
box_transform :: proc(bounds: kurbo.Rect) -> kurbo.Affine {
	return {bounds.x1 - bounds.x0, 0, 0, bounds.y1 - bounds.y0, bounds.x0, bounds.y0}
}

// The bounds of an element's shape in its own units, those of a group as of what is in
// it.
@(private = "file", require_results)
element_bounds :: proc(r: ^Renderer, id: Xml_Id, cx: ^Context) -> kurbo.Rect {
	bounds := kurbo.Rect{math.INF_F64, math.INF_F64, math.NEG_INF_F64, math.NEG_INF_F64}
	// Adds the bounds of the element, whose units `transform` maps to the outer ones.
	add :: proc(r: ^Renderer, id: Xml_Id, cx: ^Context, transform: kurbo.Affine, depth: int, bounds: ^kurbo.Rect) {
		document := r.document
		element := &document.xml.elements[id]
		if path, ok := element_path(r, element, cx); ok {
			for &el in path.elements {
				el = kurbo.affine_apply_el(transform, el)
			}
			if len(path.elements) > 0 {
				box := path_bounds(&path)
				bounds.x0, bounds.y0 = min(bounds.x0, box.x0), min(bounds.y0, box.y0)
				bounds.x1, bounds.y1 = max(bounds.x1, box.x1), max(bounds.y1, box.y1)
			}
			return
		}
		if element.name != "g" && element.name != "a" && element.name != "svg" || depth > MAX_NESTING {
			return
		}
		for child := element.first_child; child != XML_NONE; child = document.xml.elements[child].next_sibling {
			inner := transform
			if text, has_transform := xml_attribute(&document.xml.elements[child], "transform"); has_transform {
				own, _ := parse_transform(text, document.allocator)
				inner = kurbo.affine_mul(transform, own)
			}
			add(r, child, cx, inner, depth + 1, bounds)
		}
	}
	add(r, id, cx, kurbo.AFFINE_IDENTITY, 0, &bounds)
	return bounds if bounds.x0 <= bounds.x1 else {}
}

// Draws the element without what applies to it as a whole.
@(private = "file")
draw_contents :: proc(
	r: ^Renderer,
	canvas: ^Canvas,
	id: Xml_Id,
	cx: ^Context,
	depth: int,
	as: Draw_As,
	is_group: bool,
) {
	document := r.document
	element := &document.xml.elements[id]
	if !is_group {
		if path, ok := element_path(r, element, cx); ok {
			draw_path(r, canvas, &path, cx, as)
		}
		return
	}
	length :: proc(element: ^Xml_Element, cx: ^Context, name: string, axis: int) -> (length: f64, ok: bool) {
		text := xml_attribute(element, name) or_return
		return parse_length(text, cx.viewport[axis], cx.style.font_size)
	}
	children_as := as if as == .Clip else .Normal
	if element.name == "use" {
		href := strings.trim_space(xml_attribute(element, "href") or_else "")
		if !strings.has_prefix(href, "#") {
			return
		}
		target := referenced(document, href[1:], "") or_else XML_NONE
		if target == XML_NONE {
			return
		}
		// An element in itself would draw without end, but for the limits.
		for at := id; at != XML_NONE; at = document.xml.elements[at].parent {
			if at == target {
				return
			}
		}
		x := length(element, cx, "x", 0) or_else 0
		y := length(element, cx, "y", 1) or_else 0
		inner := cx^
		inner.transform = kurbo.affine_mul(inner.transform, kurbo.affine_translate({x, y}))
		used := &document.xml.elements[target]
		if used.name == "symbol" || used.name == "svg" {
			size: [2]f64
			size.x = length(element, cx, "width", 0) or_else (length(used, cx, "width", 0) or_else cx.viewport.x)
			size.y = length(element, cx, "height", 1) or_else (length(used, cx, "height", 1) or_else cx.viewport.y)
			if !enter_viewport(document, used, &inner, size) {
				return
			}
			draw_element(r, canvas, target, inner, depth + 1, .Used)
			return
		}
		draw_element(r, canvas, target, inner, depth + 1, children_as)
		return
	}
	inner := cx^
	if element.name == "svg" && as == .Normal {
		x := length(element, cx, "x", 0) or_else 0
		y := length(element, cx, "y", 1) or_else 0
		inner.transform = kurbo.affine_mul(inner.transform, kurbo.affine_translate({x, y}))
		size: [2]f64
		size.x = length(element, cx, "width", 0) or_else cx.viewport.x
		size.y = length(element, cx, "height", 1) or_else cx.viewport.y
		if !enter_viewport(document, element, &inner, size) {
			return
		}
	}
	for child := element.first_child; child != XML_NONE; child = document.xml.elements[child].next_sibling {
		drawn := r.drawn
		draw_element(r, canvas, child, inner, depth + 1, children_as)
		if element.name == "switch" && r.drawn != drawn {
			break
		}
	}
}

// Has `cx` be that of what is in `element`, a viewport of `size`; false for one that
// shows nothing.
@(private = "file", require_results)
enter_viewport :: proc(document: ^Svg_Document, element: ^Xml_Element, cx: ^Context, size: [2]f64) -> bool {
	if !(size.x > 0 && size.y > 0) {
		return false
	}
	cx.viewport = size
	if view_box, ok := parse_view_box(document, element); ok {
		aspect, _ := xml_attribute(element, "preserveAspectRatio")
		cx.transform = kurbo.affine_mul(cx.transform, view_box_transform(view_box, size, aspect))
		cx.viewport = view_box.size
	}
	return true
}

// The outline of a path or basic shape; `ok` is false for another element, or a shape
// without a size.
@(private = "file", require_results)
element_path :: proc(r: ^Renderer, element: ^Xml_Element, cx: ^Context) -> (path: kurbo.Bez_Path, ok: bool) {
	length :: proc(element: ^Xml_Element, cx: ^Context, name: string, whole: f64) -> (length: f64, ok: bool) {
		text := xml_attribute(element, name) or_return
		return parse_length(text, whole, cx.style.font_size)
	}
	document := r.document
	diagonal := viewport_diagonal(cx.viewport)
	w, h := cx.viewport.x, cx.viewport.y
	switch element.name {
	case "path":
		data := xml_attribute(element, "d") or_return
		r.outlines += len(data)
		if r.outlines > MAX_OUTLINES {
			return
		}
		return path_parse(data, document.allocator), true
	case "rect":
		x, _ := length(element, cx, "x", w)
		y, _ := length(element, cx, "y", h)
		width, _ := length(element, cx, "width", w)
		height, _ := length(element, cx, "height", h)
		if !(width > 0 && height > 0) {
			return
		}
		rx, has_rx := length(element, cx, "rx", w)
		ry, has_ry := length(element, cx, "ry", h)
		if !has_rx || rx < 0 {
			rx = max(ry, 0)
		}
		if !has_ry || ry < 0 {
			ry = rx
		}
		path = kurbo.bez_path_make(document.allocator)
		path_rect(&path, x, y, width, height, {min(rx, width / 2), min(ry, height / 2)})
	case "circle":
		cx_, _ := length(element, cx, "cx", w)
		cy, _ := length(element, cx, "cy", h)
		radius, _ := length(element, cx, "r", diagonal)
		if !(radius > 0) {
			return
		}
		path = kurbo.bez_path_make(document.allocator)
		path_ellipse(&path, {cx_, cy}, radius)
	case "ellipse":
		cx_, _ := length(element, cx, "cx", w)
		cy, _ := length(element, cx, "cy", h)
		rx, has_rx := length(element, cx, "rx", w)
		ry, has_ry := length(element, cx, "ry", h)
		if !has_rx {
			rx = ry
		}
		if !has_ry {
			ry = rx
		}
		if !(rx > 0 && ry > 0) {
			return
		}
		path = kurbo.bez_path_make(document.allocator)
		path_ellipse(&path, {cx_, cy}, {rx, ry})
	case "line":
		x1, _ := length(element, cx, "x1", w)
		y1, _ := length(element, cx, "y1", h)
		x2, _ := length(element, cx, "x2", w)
		y2, _ := length(element, cx, "y2", h)
		path = kurbo.bez_path_make(document.allocator)
		kurbo.bez_path_move_to(&path, {x1, y1})
		kurbo.bez_path_line_to(&path, {x2, y2})
	case "polyline", "polygon":
		data := xml_attribute(element, "points") or_return
		r.outlines += len(data)
		if r.outlines > MAX_OUTLINES {
			return
		}
		points := parse_numbers(data, document.allocator)
		if len(points) < 4 {
			return
		}
		path = kurbo.bez_path_make(document.allocator)
		kurbo.bez_path_move_to(&path, {points[0], points[1]})
		for i := 2; i + 1 < len(points); i += 2 {
			kurbo.bez_path_line_to(&path, {points[i], points[i + 1]})
		}
		if element.name == "polygon" {
			kurbo.bez_path_close_path(&path)
		}
	case:
		return
	}
	return path, true
}

// The bounds of a path, by its curves and not their control points.
@(private = "file", require_results)
path_bounds :: proc(path: ^kurbo.Bez_Path) -> kurbo.Rect {
	lower := [2]f64{math.INF_F64, math.INF_F64}
	upper := -lower
	include :: proc(lower, upper: ^[2]f64, p: [2]f64) {
		lower^ = {min(lower.x, p.x), min(lower.y, p.y)}
		upper^ = {max(upper.x, p.x), max(upper.y, p.y)}
	}
	// A cubic curve turns where its derivative is zero, for each axis.
	include_cubic :: proc(lower, upper: ^[2]f64, c_: [4][2]f64) {
		include(lower, upper, c_[3])
		for axis in 0 ..< 2 {
			a := -c_[0][axis] + 3 * c_[1][axis] - 3 * c_[2][axis] + c_[3][axis]
			b := 2 * (c_[0][axis] - 2 * c_[1][axis] + c_[2][axis])
			d := c_[1][axis] - c_[0][axis]
			roots: [2]f64
			if abs(a) < 1e-12 {
				roots = -d / b if b != 0 else 0
			} else {
				square := b * b - 4 * a * d
				if square < 0 {
					continue
				}
				root := math.sqrt(square)
				roots = {(-b + root) / (2 * a), (-b - root) / (2 * a)}
			}
			for t in roots {
				if t > 0 && t < 1 {
					s := 1 - t
					include(
						lower,
						upper,
						s * s * s * c_[0] + 3 * s * s * t * c_[1] + 3 * s * t * t * c_[2] + t * t * t * c_[3],
					)
				}
			}
		}
	}
	at, start: [2]f64
	for element in path.elements {
		switch el in element {
		case kurbo.Move_To:
			at, start = el.p, el.p
			include(&lower, &upper, at)
		case kurbo.Line_To:
			at = el.p
			include(&lower, &upper, at)
		case kurbo.Quad_To:
			c1, c2 := at + (el.p1 - at) * 2 / 3, el.p2 + (el.p1 - el.p2) * 2 / 3
			include_cubic(&lower, &upper, {at, c1, c2, el.p2})
			at = el.p2
		case kurbo.Curve_To:
			include_cubic(&lower, &upper, {at, el.p1, el.p2, el.p3})
			at = el.p3
		case kurbo.Close_Path:
			at = start
		}
	}
	return {lower.x, lower.y, upper.x, upper.y}
}

// Fills `path` and strokes it.
@(private = "file")
draw_path :: proc(r: ^Renderer, canvas: ^Canvas, path: ^kurbo.Bez_Path, cx: ^Context, as: Draw_As) {
	style := &cx.style
	if !style.visible || len(path.elements) == 0 {
		return
	}
	if as == .Clip {
		raster_path(&r.raster, path, cx.transform, style.clip_rule)
		canvas_draw(canvas, &r.raster, Brush(Svg_Color(1)), 1)
		return
	}
	bounds := path_bounds(path)
	if brush, ok := paint_brush(r.document, style.fill, cx, bounds); ok {
		raster_path(&r.raster, path, cx.transform, style.fill_rule)
		canvas_draw(canvas, &r.raster, brush, style.fill_opacity)
	}
	if style.stroke_style.width <= 0 {
		return
	}
	if brush, ok := paint_brush(r.document, style.stroke, cx, bounds); ok {
		t := cx.transform
		scale := math.sqrt(abs(t[0] * t[3] - t[1] * t[2]))
		outline := path_stroke(path, &style.stroke_style, scale, context.allocator)
		defer kurbo.bez_path_destroy(&outline)
		raster_path(&r.raster, &outline, cx.transform, .Non_Zero)
		canvas_draw(canvas, &r.raster, brush, style.stroke_opacity)
	}
}

// What `paint` draws a shape of `bounds` with; `ok` is false for nothing.
@(private = "file", require_results)
paint_brush :: proc(
	document: ^Svg_Document,
	paint: Svg_Paint,
	cx: ^Context,
	bounds: kurbo.Rect,
) -> (
	brush: Brush,
	ok: bool,
) {
	switch value in paint {
	case Svg_Color:
		return value, true
	case Paint_Server:
		id, found := referenced(document, value.id, "")
		if found {
			brush, ok = gradient_brush(document, id, cx, bounds)
			if ok {
				return
			}
		}
		if color, has_color := value.fallback.?; has_color && !found {
			return color, true
		}
	}
	return
}

// The gradient of the element `id`, which takes the attributes and stops that it lacks
// from the gradient that its `href` names.
@(private = "file", require_results)
gradient_brush :: proc(
	document: ^Svg_Document,
	id: Xml_Id,
	cx: ^Context,
	bounds: kurbo.Rect,
) -> (
	brush: Brush,
	ok: bool,
) {
	kind := document.xml.elements[id].name
	if kind != "linearGradient" && kind != "radialGradient" {
		return
	}
	chain := make([dynamic]^Xml_Element, document.allocator)
	for at := id; len(chain) < 16; {
		element := &document.xml.elements[at]
		if element.name != "linearGradient" && element.name != "radialGradient" {
			break
		}
		append(&chain, element)
		href := strings.trim_space(xml_attribute(element, "href") or_else "")
		if !strings.has_prefix(href, "#") {
			break
		}
		at = document.ids[href[1:]] or_break
	}
	attribute :: proc(chain: []^Xml_Element, name: string) -> (value: string, ok: bool) {
		for element in chain {
			if value, ok = xml_attribute(element, name); ok {
				return
			}
		}
		return
	}

	stops := make([dynamic]Gradient_Stop, document.allocator)
	for element in chain {
		for child := element.first_child; child != XML_NONE; child = document.xml.elements[child].next_sibling {
			stop := &document.xml.elements[child]
			if stop.name != "stop" {
				continue
			}
			declarations := element_declarations(document.rules, stop, document.allocator)
			offset := parse_fraction(xml_attribute(stop, "offset") or_else "0") or_else 0
			color := SVG_BLACK
			if text, has_color := property(stop, declarations, "stop-color"); has_color {
				if text == "currentColor" {
					color = cx.style.color
				} else {
					color = parse_color(text) or_else SVG_BLACK
				}
			}
			if text, has_opacity := property(stop, declarations, "stop-opacity"); has_opacity {
				color.a *= parse_fraction(text) or_else 1
			}
			if len(stops) > 0 {
				offset = max(offset, stops[len(stops) - 1].offset)
			}
			append(&stops, Gradient_Stop{offset, color})
		}
		if len(stops) > 0 {
			break
		}
	}
	if len(stops) == 0 {
		return
	}
	if len(stops) == 1 {
		return stops[0].color, true
	}

	units, _ := attribute(chain[:], "gradientUnits")
	in_user_space := units == "userSpaceOnUse"
	transform := cx.transform
	if !in_user_space {
		if !(bounds.x1 > bounds.x0 && bounds.y1 > bounds.y0) {
			// A box without an area has no units.
			return
		}
		transform = kurbo.affine_mul(transform, box_transform(bounds))
	}
	if text, has_transform := attribute(chain[:], "gradientTransform"); has_transform {
		own := parse_transform(text, document.allocator) or_return
		transform = kurbo.affine_mul(transform, own)
	}
	if !transform_is_regular(transform) {
		return
	}
	gradient := Gradient {
		stops   = stops[:],
		inverse = affine_inverse(transform),
	}
	if spread, has_spread := attribute(chain[:], "spreadMethod"); has_spread {
		switch spread {
		case "reflect":
			gradient.spread = .Reflect
		case "repeat":
			gradient.spread = .Repeat
		}
	}
	// The coordinate `name`, of the axis 0 or 1, or a length for 2.
	coordinate :: proc(
		chain: []^Xml_Element,
		cx: ^Context,
		in_user_space: bool,
		name, default: string,
		axis: int,
	) -> f64 {
		whole: f64 = 1
		if in_user_space {
			whole = viewport_diagonal(cx.viewport) if axis == 2 else cx.viewport[axis]
		}
		text, ok := attribute(chain, name)
		if !ok {
			text = default
		}
		return parse_length(text, whole, cx.style.font_size) or_else 0
	}
	if kind == "linearGradient" {
		gradient.start = {
			coordinate(chain[:], cx, in_user_space, "x1", "0%", 0),
			coordinate(chain[:], cx, in_user_space, "y1", "0%", 1),
		}
		gradient.end = {
			coordinate(chain[:], cx, in_user_space, "x2", "100%", 0),
			coordinate(chain[:], cx, in_user_space, "y2", "0%", 1),
		}
		if gradient.start == gradient.end {
			return stops[len(stops) - 1].color, true
		}
		return gradient, true
	}
	gradient.is_radial = true
	gradient.end = {
		coordinate(chain[:], cx, in_user_space, "cx", "50%", 0),
		coordinate(chain[:], cx, in_user_space, "cy", "50%", 1),
	}
	gradient.radius = coordinate(chain[:], cx, in_user_space, "r", "50%", 2)
	gradient.start = gradient.end
	if _, has_fx := attribute(chain[:], "fx"); has_fx {
		gradient.start.x = coordinate(chain[:], cx, in_user_space, "fx", "", 0)
	}
	if _, has_fy := attribute(chain[:], "fy"); has_fy {
		gradient.start.y = coordinate(chain[:], cx, in_user_space, "fy", "", 1)
	}
	if !(gradient.radius > 0) {
		return stops[len(stops) - 1].color, true
	}
	return gradient, true
}

@(private = "file", require_results)
affine_inverse :: proc(t: kurbo.Affine) -> kurbo.Affine {
	d := t[0] * t[3] - t[1] * t[2]
	return {t[3] / d, -t[1] / d, -t[2] / d, t[0] / d, (t[2] * t[5] - t[3] * t[4]) / d, (t[1] * t[4] - t[0] * t[5]) / d}
}
