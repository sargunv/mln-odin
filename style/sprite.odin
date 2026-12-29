package mln_style

import "core:strings"

// A sprite that a style names: its id, and the URL its images and index
// load from.
//
// Its strings come from one allocator, which `sprite_clone` and
// `sprite_destroy` take.
Sprite :: struct {
	id:         string, // Owned.
	sprite_url: string, // Owned.
}

// Copies `id` and `sprite_url`. Returns memory from `allocator`; free with
// `sprite_destroy`.
@(require_results)
sprite_make :: proc(id: string, sprite_url: string, allocator := context.allocator) -> Sprite {
	return Sprite{id = strings.clone(id, allocator), sprite_url = strings.clone(sprite_url, allocator)}
}

// Returns memory from `allocator`; free with `sprite_destroy`.
@(require_results)
sprite_clone :: proc(s: ^Sprite, allocator := context.allocator) -> Sprite {
	return sprite_make(s.id, s.sprite_url, allocator)
}

// Frees the strings, which came from `allocator`.
sprite_destroy :: proc(s: ^Sprite, allocator := context.allocator) {
	delete(s.id, allocator)
	delete(s.sprite_url, allocator)
	s^ = {}
}

@(require_results)
sprite_equal :: proc(a, b: ^Sprite) -> bool {
	return a.id == b.id && a.sprite_url == b.sprite_url
}
