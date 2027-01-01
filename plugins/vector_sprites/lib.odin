// The `svg` sprite type, `Svg`: still images of SVG documents for a style's sprite
// collections. An asset is a `url`, or an `inline` document or `data:` URI.
//
// A worker draws a document at the density that it is asked for, up to 8 pixels for
// each of its own and 1024 a side. What of SVG it draws is in `svg_render`'s comment.
// A document loads nothing else.
//
// It is built solely on the plugin SDK, so it registers alike on an in-process
// registry and over the C plugin ABI.
package mln_plugins_vector_sprites

import "base:runtime"
import "core:unicode/utf8"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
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
	inline, has_inline := inline_document(request.options) or_return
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

	// Everything but the pixels is the document's, and goes with it.
	arena: runtime.Arena
	defer runtime.arena_destroy(&arena)
	document := svg_parse(source, runtime.arena_allocator(&arena)) or_return
	width := support.saturating_cast(u32, support.ceil(document.size.x))
	height := support.saturating_cast(u32, support.ceil(document.size.y))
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
	svg_render(&document, int(info.width), int(info.height), f64(ratio), rgba)
	return mln_plugin.Prepared_Sprite_Pixels{info = info, rgba = rgba}, nil
}

// The `inline` member of an asset's options, in temp memory.
@(private = "file")
inline_document :: proc(options: string) -> (document: string, ok: bool, err: mln_plugin.Error) {
	value, json_err := serde_json.from_str(options, context.temp_allocator)
	if json_err != nil {
		return "", false, mln_plugin.error_invalid_argument("the sprite's options aren't JSON")
	}
	member, has_member := serde_json.value_get(value, "inline")
	if !has_member || serde_json.value_is_null(member) {
		return "", false, nil
	}
	text, is_string := serde_json.value_as_str(member)
	if !is_string {
		return "", false, mln_plugin.error_invalid_argument("expected a string as the inline SVG")
	}
	return text, true, nil
}
