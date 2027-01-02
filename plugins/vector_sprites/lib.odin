// The `svg` sprite type, `Svg`: still images of SVG documents for a style's sprite
// collections. An asset is a `url`, or an `inline` document or `data:` URI.
//
// A worker draws a document at the density that it is asked for, up to 8 pixels for
// each of its own and 1024 a side. With the option `size`, the longer side of the
// image has that many logical pixels, whatever the document's own size is. What of SVG
// it draws is in `svg_render`'s comment. A document loads nothing else.
//
// It is built solely on the plugin SDK, so it registers alike on an in-process
// registry and over the C plugin ABI.
package mln_plugins_vector_sprites

import "base:runtime"
import "core:unicode/utf8"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import kurbo "mln:third_party/kurbo"
import serde_json "mln:third_party/serde_json"

// The largest document, in bytes.
@(private)
MAX_DOCUMENT_BYTES :: 1024 * 1024

// The most pixels that a side of an image has.
@(private)
MAX_SIDE :: 1024

// The plugin, which has no state.
Svg :: struct {}

// Not written after start.
svg_type := mln_plugin.Sprite_Plugin_Type(Svg, struct {}) {
	name    = "svg",
	prepare = svg_prepare,
}

// Registers the sprite type `svg`.
register :: proc(registrar: ^mln_plugin.Plugin_Registrar) -> mln_plugin.Error {
	return mln_plugin.plugin_registrar_add_sprite_plugin(registrar, Svg{}, &svg_type)
}

@(private = "file")
svg_prepare :: proc(
	_plugin: ^Svg,
	request: ^mln_plugin.Sprite_Request,
	allocator: runtime.Allocator,
) -> (
	prepared: mln_plugin.Prepared_Sprite,
	err: mln_plugin.Error,
) {
	options := read_options(request.options) or_return
	inline, has_inline := options.inline.?
	data, has_file := request.data.?
	if has_inline == has_file {
		return {}, mln_plugin.error_invalid_argument("expected one SVG URL or inline document")
	}
	source := inline if has_inline else string(data)
	if len(source) > MAX_DOCUMENT_BYTES {
		return {}, mln_plugin.error_invalid_argument("SVG exceeds 1 MiB")
	}
	if len(source) >= 5 && support.eq_ignore_ascii_case(source[:5], "data:") {
		source = data_url_document(source) or_return
	}
	if !utf8.valid_string(source) {
		return {}, mln_plugin.error_invalid_argument("the SVG isn't UTF-8")
	}

	target, has_target := options.size.?
	if has_target && !(target >= 1 && target <= MAX_SIDE) {
		return {}, mln_plugin.error_invalid_argument("SVG size outside 1..=1024 pixels")
	}

	// Everything but the pixels is the document's, and goes with it.
	arena: runtime.Arena
	defer runtime.arena_destroy(&arena)
	document := svg_parse(source, runtime.arena_allocator(&arena)) or_return
	size := [2]f32{f32(document.size.x), f32(document.size.y)}
	fit: f32 = 1
	sides := size
	if has_target {
		fit = target / max(size.x, size.y)
		sides = {target, size.y * fit} if size.x >= size.y else {size.x * fit, target}
	}
	width := support.saturating_cast(u32, support.ceil(sides.x))
	height := support.saturating_cast(u32, support.ceil(sides.y))
	if width == 0 || height == 0 || width > MAX_SIDE || height > MAX_SIDE {
		return {}, mln_plugin.error_invalid_argument("SVG dimensions outside 1..=1024 pixels")
	}
	// Fewer samples for a large document, which keeps the logical size of the icon.
	ratio := clamp(support.saturating_cast(u32, support.ceil(request.density)), 1, 8)
	ratio = min(ratio, MAX_SIDE / max(width, height))
	info := mln_plugin.Style_Image_Info {
		width       = width * ratio,
		height      = height * ratio,
		pixel_ratio = f32(ratio),
	}
	rgba := make([]u8, int(info.width) * int(info.height) * 4, allocator)
	scale := fit * f32(ratio)
	offset: [2]f32
	if has_target {
		// In the middle of the pixels that its sides were rounded up to.
		offset.x = support.max_num((f32(info.width) - size.x * scale) * 0.5, 0)
		offset.y = support.max_num((f32(info.height) - size.y * scale) * 0.5, 0)
	}
	transform := kurbo.Affine{f64(scale), 0, 0, f64(scale), f64(offset.x), f64(offset.y)}
	svg_render(&document, int(info.width), int(info.height), transform, rgba)
	return mln_plugin.Prepared_Sprite_Pixels{info = info, rgba = rgba}, nil
}

// What an asset's options can have.
@(private = "file")
Options :: struct {
	inline: Maybe(string), // Borrowed: valid as long as temp memory.
	size:   Maybe(f32),
}

@(private = "file")
read_options :: proc(text: string) -> (options: Options, err: mln_plugin.Error) {
	value, json_err := serde_json.from_str(text, context.temp_allocator)
	if json_err != nil {
		return {}, mln_plugin.error_invalid_argument("the sprite's options aren't JSON")
	}
	if member, ok := serde_json.value_get(value, "inline"); ok && !serde_json.value_is_null(member) {
		inline, is_string := serde_json.value_as_str(member)
		if !is_string {
			return {}, mln_plugin.error_invalid_argument("expected a string as the inline SVG")
		}
		options.inline = inline
	}
	if member, ok := serde_json.value_get(value, "size"); ok && !serde_json.value_is_null(member) {
		size, is_number := serde_json.value_as_f64(member)
		if !is_number {
			return {}, mln_plugin.error_invalid_argument("expected a number as the SVG's size")
		}
		options.size = f32(size)
	}
	return options, nil
}
