package mln_gfx

// Staging memory that the copies of buffer and texture writes read: pages
// that a batch's writes take room in, reused once the batch finishes.

// The size of a page. A larger write takes memory of its own, which goes
// once its batch finishes.
@(private)
STAGING_PAGE :: u64(2 << 20)

// The finished pages kept for later batches. The rest go, so a burst of
// writes doesn't keep its memory.
@(private = "file")
KEPT :: 2

@(private = "file")
Page :: struct($M: typeid) {
	memory: M,
	size:   u64,
	// The bytes taken by the batch that `serial` names.
	taken:  u64,
	// The last batch whose writes took room in the page.
	serial: u64,
}

// A backend's staging memory `M`, by the serial of the batch of GPU work
// that reads it. Batches finish in the order of their serials.
Staging_Pages :: struct($M: typeid) {
	// The pages, the last the one the latest write took room in.
	pages: [dynamic]Page(M), // Owned.
}

// No pages. Returns memory from `allocator`; free with
// `staging_pages_destroy`.
@(require_results)
staging_pages_make :: proc($M: typeid, allocator := context.allocator) -> Staging_Pages(M) {
	return Staging_Pages(M){pages = make([dynamic]Page(M), allocator)}
}

// Frees the list of pages, not their memory: `staging_pages_free` hands that
// out first.
staging_pages_destroy :: proc(self: ^Staging_Pages($M)) {
	delete(self.pages)
	self^ = {}
}

// Room for `size` bytes, at a multiple of `alignment`, for the batch
// `serial`, once the batches up to `completed` have finished: memory
// and the offset in it. `new_` makes memory of the size it's given; it is
// called at most once, and
// a failure of it, any `err` but nil, is the call's. The memory is borrowed:
// valid until the pages change.
staging_pages_take :: proc(
	self: ^Staging_Pages($M),
	serial: u64,
	completed: u64,
	size: u64,
	alignment: u64,
	new_: proc(size: u64, data: $D) -> (memory: M, err: $E),
	data: D,
) -> (
	memory: ^M,
	offset: u64,
	err: E,
) {
	last_fits := false
	if len(self.pages) > 0 {
		last := &self.pages[len(self.pages) - 1]
		last_fits = last.serial == serial && next_multiple_of(last.taken, alignment) + size <= last.size
	}
	if !last_fits {
		// Only standard pages, so that later batches don't keep a larger
		// write's memory from `trim`.
		reusable := -1
		for page, index in self.pages {
			if page.serial <= completed && page.size == STAGING_PAGE && size <= STAGING_PAGE {
				reusable = index
				break
			}
		}
		page: Page(M)
		if reusable >= 0 {
			page = self.pages[reusable]
			unordered_remove(&self.pages, reusable)
			page.taken = 0
			page.serial = serial
		} else {
			page_size := max(size, STAGING_PAGE)
			made, made_err := new_(page_size, data)
			if made_err != nil {
				return nil, 0, made_err
			}
			page = Page(M) {
				memory = made,
				size   = page_size,
				taken  = 0,
				serial = serial,
			}
		}
		append(&self.pages, page)
	}
	page := &self.pages[len(self.pages) - 1]
	offset = next_multiple_of(page.taken, alignment)
	page.taken = offset + size
	return &page.memory, offset, {}
}

// Gives `free_` the memory of the batches up to `completed` past what
// later batches reuse. `free_` takes ownership of each memory.
staging_pages_trim :: proc {
	staging_pages_trim_plain,
	staging_pages_trim_data,
}

staging_pages_trim_plain :: proc(self: ^Staging_Pages($M), completed: u64, free_: proc(memory: M)) {
	staging_pages_trim_data(self, completed, proc(memory: M, free_: proc(memory: M)) {free_(memory)}, free_)
}

staging_pages_trim_data :: proc(self: ^Staging_Pages($M), completed: u64, free_: proc(memory: M, data: $D), data: D) {
	// In order, and the pages that stay keep theirs.
	kept := 0
	write := 0
	for read in 0 ..< len(self.pages) {
		page := self.pages[read]
		if page.serial <= completed {
			if page.size != STAGING_PAGE || kept == KEPT {
				free_(page.memory, data)
				continue
			}
			kept += 1
		}
		self.pages[write] = page
		write += 1
	}
	resize(&self.pages, write)
}

// Gives `free_` every page, once no batch reads them. `free_` takes
// ownership of each memory.
staging_pages_free :: proc {
	staging_pages_free_plain,
	staging_pages_free_data,
}

staging_pages_free_plain :: proc(self: ^Staging_Pages($M), free_: proc(memory: M)) {
	staging_pages_free_data(self, proc(memory: M, free_: proc(memory: M)) {free_(memory)}, free_)
}

staging_pages_free_data :: proc(self: ^Staging_Pages($M), free_: proc(memory: M, data: $D), data: D) {
	for page in self.pages {
		free_(page.memory, data)
	}
	clear(&self.pages)
}

// The least multiple of `alignment` at or after `x`. An `alignment` of 0 aligns
// nothing.
@(private = "file")
next_multiple_of :: proc(x: u64, alignment: u64) -> u64 {
	if alignment == 0 {
		return x
	}
	rem := x % alignment
	return x if rem == 0 else x + (alignment - rem)
}
