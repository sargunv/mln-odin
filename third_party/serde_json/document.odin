package mln_third_party_serde_json

import "base:runtime"
import "core:mem"

// A JSON text for reading once and dropping (the style parser's tree): a string
// without escapes aliases the text, and an object keeps every member as
// written, a key named twice included (`object_get` finds the last). The tree
// lives in an arena that `document_destroy` frees at once; never
// `value_destroy` it.
Document :: struct {
	// Borrowed: valid until `document_destroy`, and while the text lives.
	root:      Value,
	arena:     ^mem.Dynamic_Arena, // Owned.
	allocator: runtime.Allocator,
}

// Reads `text` into `doc`, with `from_str`'s grammar, limits and errors. `text`
// must outlive `doc`. The arena's blocks, and the reader's scratch, come from
// `allocator`. On error `doc` holds nothing. Free it with `document_destroy`.
document_parse :: proc(doc: ^Document, text: string, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator // the reader's scratch
	document_destroy(doc)
	arena := new(mem.Dynamic_Arena, allocator)
	// A tree takes several times its text: one block for a small text, and no
	// more than the text can fill.
	block_size := clamp(8 * len(text), 1024, mem.DYNAMIC_ARENA_BLOCK_SIZE_DEFAULT)
	mem.dynamic_arena_init(arena, allocator, allocator, block_size)
	doc.arena = arena
	doc.allocator = allocator
	doc.root, err = parse(text, true, mem.dynamic_arena_allocator(arena))
	if err != nil {
		document_destroy(doc)
	}
	return err
}

// Frees `doc`'s tree.
document_destroy :: proc(doc: ^Document) {
	if doc.arena == nil {
		return
	}
	mem.dynamic_arena_destroy(doc.arena)
	free(doc.arena, doc.allocator)
	doc^ = {}
}
