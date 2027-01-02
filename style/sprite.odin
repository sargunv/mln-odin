package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"

// A named asset in a plugin sprite collection. Its strings come from the
// collection's allocator.
Sprite_Asset :: struct {
	url:     Maybe(string), // Owned.
	// The asset's other members and the collection's options that it has no
	// member for, as a JSON object.
	options: string, // Owned.
}

// Frees the strings, which came from `allocator`.
sprite_asset_destroy :: proc(self: ^Sprite_Asset, allocator := context.allocator) {
	delete(self.url.? or_else "", allocator)
	delete(self.options, allocator)
	self^ = {}
}

// An on-demand collection backed by a registered sprite provider plugin.
//
// Shared by the clones of its `Sprite`: made by `support.arc_create(..,
// sprite_collection_destroy, allocator)`. It doesn't change. Crosses threads.
Sprite_Collection :: struct {
	using arc:          support.Arc,
	// The plugin's sprite type.
	kind:               string, // Owned.
	// A URL with `{name}` for the images that `assets` lacks.
	template:           Maybe(string), // Owned.
	// The collection's options, a JSON object, for those images; empty without a
	// template.
	template_options:   string, // Owned.
	assets:             map[string]Sprite_Asset, // Owned, keys and values.
	contents_allocator: runtime.Allocator, // Its strings'.
}

// Leaves the zero value but for `arc`.
sprite_collection_destroy :: proc(self: ^Sprite_Collection) {
	allocator := self.contents_allocator
	delete(self.kind, allocator)
	delete(self.template.? or_else "", allocator)
	delete(self.template_options, allocator)
	for name, &asset in self.assets {
		sprite_asset_destroy(&asset, allocator)
		delete(name, allocator)
	}
	delete(self.assets)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(private = "file", require_results)
sprite_collection_equal :: proc(a, b: ^Sprite_Collection) -> bool {
	if a == b {
		return true
	}
	if a.kind != b.kind || a.template != b.template || a.template_options != b.template_options {
		return false
	}
	if len(a.assets) != len(b.assets) {
		return false
	}
	for name, asset in a.assets {
		if other, ok := b.assets[name]; !ok || asset != other {
			return false
		}
	}
	return true
}

// A collection of icons, each a text that a font face of the style draws
// (experimental).
//
// Shared by the clones of its `Sprite`: made by `support.arc_create(..,
// sprite_font_destroy, allocator)`. It doesn't change. Crosses threads.
Sprite_Font :: struct {
	using arc:          support.Arc,
	// The name of the style's font faces that draw the texts.
	family:             string, // Owned.
	// The texts of the images, by their names, or empty where each name is
	// itself the text that its image shows.
	assets:             map[string]string, // Owned, keys and values.
	contents_allocator: runtime.Allocator, // Its strings'.
}

// Leaves the zero value but for `arc`.
sprite_font_destroy :: proc(self: ^Sprite_Font) {
	allocator := self.contents_allocator
	delete(self.family, allocator)
	for name, text in self.assets {
		delete(text, allocator)
		delete(name, allocator)
	}
	delete(self.assets)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// The text of the image `name`; `ok` is false for one that the collection lacks.
// Borrowed from `self` or `name`.
@(require_results)
sprite_font_text :: proc(self: ^Sprite_Font, name: string) -> (text: string, ok: bool) {
	if len(self.assets) != 0 {
		return self.assets[name]
	}
	return name, sprite_font_is_valid_text(name)
}

// Whether `text` can be an icon: one line of 1 to 256 bytes.
@(require_results)
sprite_font_is_valid_text :: proc(text: string) -> bool {
	return text != "" && len(text) <= 256 && !strings.contains_any(text, "\r\n")
}

@(private = "file", require_results)
sprite_font_equal :: proc(a, b: ^Sprite_Font) -> bool {
	if a == b {
		return true
	}
	if a.family != b.family || len(a.assets) != len(b.assets) {
		return false
	}
	for name, text in a.assets {
		if other, ok := b.assets[name]; !ok || text != other {
			return false
		}
	}
	return true
}

// How a sprite's images load: the URL of a sprite sheet, whose index and image
// are `<url>.json` and `<url>.png`, or a collection of a plugin or of a font,
// which makes an image when a layer uses it.
Sprite_Source :: union #no_nil {
	string, // Owned.
	^Sprite_Collection, // Strong.
	^Sprite_Font, // Strong.
}

// A sprite that a style names: its id and how its images load.
//
// Its strings come from one allocator, which `sprite_clone` and
// `sprite_destroy` take.
Sprite :: struct {
	id:     string, // Owned.
	source: Sprite_Source, // Owned.
}

// A sprite sheet. Copies `id` and `sheet_url`. Returns memory from
// `allocator`; free with `sprite_destroy`.
@(require_results)
sprite_make :: proc(id: string, sheet_url: string, allocator := context.allocator) -> Sprite {
	return Sprite{id = strings.clone(id, allocator), source = strings.clone(sheet_url, allocator)}
}

// Returns memory from `allocator`; free with `sprite_destroy`.
@(require_results)
sprite_clone :: proc(s: ^Sprite, allocator := context.allocator) -> Sprite {
	source: Sprite_Source
	switch from in s.source {
	case string:
		source = strings.clone(from, allocator)
	case ^Sprite_Collection:
		source = support.arc_clone(from)
	case ^Sprite_Font:
		source = support.arc_clone(from)
	}
	return Sprite{id = strings.clone(s.id, allocator), source = source}
}

// Frees the strings, which came from `allocator`.
sprite_destroy :: proc(s: ^Sprite, allocator := context.allocator) {
	delete(s.id, allocator)
	switch source in s.source {
	case string:
		delete(source, allocator)
	case ^Sprite_Collection:
		support.arc_release(source)
	case ^Sprite_Font:
		support.arc_release(source)
	}
	s^ = {}
}

@(require_results)
sprite_equal :: proc(a, b: ^Sprite) -> bool {
	if a.id != b.id {
		return false
	}
	switch source in a.source {
	case string:
		other, ok := b.source.(string)
		return ok && source == other
	case ^Sprite_Collection:
		other, ok := b.source.(^Sprite_Collection)
		return ok && sprite_collection_equal(source, other)
	case ^Sprite_Font:
		other, ok := b.source.(^Sprite_Font)
		return ok && sprite_font_equal(source, other)
	}
	return false
}
