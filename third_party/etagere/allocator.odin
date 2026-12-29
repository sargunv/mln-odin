package mln_third_party_etagere

import "base:intrinsics"
import "base:runtime"
import "core:fmt"

@(private = "file")
SHELF_SPLIT_THRESHOLD :: u16(8)
@(private = "file")
ITEM_SPLIT_THRESHOLD :: u16(8)
// An allocation can create up to two item slots (one for a new shelf and one
// for splitting the selected item), so keep that much headroom.
@(private = "file")
MAX_ITEMS :: int(max(u16)) - 2
// An allocation can create at most one shelf.
@(private = "file")
MAX_SHELVES :: int(max(u16)) - 1

@(private)
Shelf_Index :: distinct u16

@(private)
SHELF_INDEX_NONE :: Shelf_Index(max(u16))

@(private)
Item_Index :: distinct u16

@(private)
ITEM_INDEX_NONE :: Item_Index(max(u16))

@(private)
Shelf :: struct {
	x:                 u16,
	y:                 u16,
	height:            u16,
	prev:              Shelf_Index,
	next:              Shelf_Index,
	first_item:        Item_Index,
	first_unallocated: Item_Index,
	is_empty:          bool,
}

@(private)
Item :: struct {
	x:                u16,
	width:            u16,
	prev:             Item_Index,
	next:             Item_Index,
	prev_unallocated: Item_Index,
	next_unallocated: Item_Index,
	shelf:            Shelf_Index,
	allocated:        bool,
	generation:       u16,
}

// What was wrong with the call, in temp memory; `""` is success.
Error :: distinct string

// Note: if allocating is slow we can use the guillotiere trick of storing multiple lists of free
// rects (per shelf height) instead of iterating the shelves and items.

// A shelf-packing atlas allocator that tracks each allocation and coalesces
// empty shelves.
Atlas_Allocator :: struct {
	shelves:         [dynamic]Shelf, // Owned.
	items:           [dynamic]Item, // Owned.
	// The items and shelves in use: those not in the free lists.
	item_count:      int,
	shelf_count:     int,
	alignment:       Size,
	flip_xy:         bool,
	size:            Size,
	first_shelf:     Shelf_Index,
	free_items:      Item_Index,
	free_shelves:    Shelf_Index,
	shelf_width:     u16,
	allocated_space: i32,
	allocator:       runtime.Allocator,
}

// Create an atlas allocator with the given options.
//
// Returns memory from `allocator`; free with `atlas_allocator_destroy`. `err`
// is set, and the atlas zero, for a side that is not positive or exceeds
// `max(u16)`, an area past `max(i32)`, an alignment that is not positive, zero
// columns or columns narrower than the alignment.
atlas_allocator_with_options :: proc(
	size: Size,
	options: Allocator_Options,
	allocator := context.allocator,
) -> (
	atlas: Atlas_Allocator,
	err: Error,
) {
	shelf_alignment, width, height: i32
	if options.vertical_shelves {
		shelf_alignment, width, height = options.alignment.y, size.y, size.x
	} else {
		shelf_alignment, width, height = options.alignment.x, size.x, size.y
	}
	if options.num_columns == 0 {
		return {}, "attempt to divide by zero"
	}
	if width == min(i32) && options.num_columns == -1 {
		return {}, "attempt to divide with overflow"
	}
	shelf_width := width / options.num_columns
	if shelf_alignment == 0 {
		return {}, "attempt to calculate the remainder with a divisor of zero"
	}
	if shelf_width == min(i32) && shelf_alignment == -1 {
		return {}, "attempt to calculate the remainder with overflow"
	}
	shelf_width -= shelf_width % shelf_alignment

	atlas = Atlas_Allocator {
		shelves      = make([dynamic]Shelf, allocator),
		items        = make([dynamic]Item, allocator),
		size         = {width, height},
		alignment    = options.alignment,
		flip_xy      = options.vertical_shelves,
		first_shelf  = 0,
		free_items   = ITEM_INDEX_NONE,
		free_shelves = SHELF_INDEX_NONE,
		shelf_width  = u16(shelf_width), // truncating
		allocator    = allocator,
	}

	if err = atlas_allocator_init(&atlas); err != "" {
		atlas_allocator_destroy(&atlas)
		return {}, err
	}

	return atlas, ""
}

// Create an atlas allocator with default options.
//
// Returns memory from `allocator`; free with `atlas_allocator_destroy`. Fails
// as `atlas_allocator_with_options` does.
atlas_allocator_make :: proc(size: Size, allocator := context.allocator) -> (atlas: Atlas_Allocator, err: Error) {
	return atlas_allocator_with_options(size, DEFAULT_OPTIONS, allocator)
}

atlas_allocator_destroy :: proc(self: ^Atlas_Allocator) {
	delete(self.shelves)
	delete(self.items)
	self^ = {}
}

@(private)
atlas_allocator_init :: proc(self: ^Atlas_Allocator) -> Error {
	if self.size.x <= 0 {
		return "assertion failed: self.size.width > 0"
	}
	if self.size.y <= 0 {
		return "assertion failed: self.size.height > 0"
	}
	if self.size.x > i32(max(u16)) {
		return "assertion failed: self.size.width <= core::u16::MAX as i32"
	}
	if self.size.y > i32(max(u16)) {
		return "assertion failed: self.size.height <= core::u16::MAX as i32"
	}
	if _, overflow := intrinsics.overflow_mul(self.size.x, self.size.y); overflow {
		return "The area of the atlas must fit in a i32 value"
	}

	if self.alignment.x <= 0 {
		return "assertion failed: self.alignment.width > 0"
	}
	if self.alignment.y <= 0 {
		return "assertion failed: self.alignment.height > 0"
	}

	clear(&self.shelves)
	clear(&self.items)

	if self.shelf_width == 0 {
		return "attempt to divide by zero"
	}
	num_columns := u16(self.size.x) / self.shelf_width

	prev := SHELF_INDEX_NONE
	for i in u16(0) ..< num_columns {
		first_item := Item_Index(len(self.items)) // truncating
		x := i * self.shelf_width
		current := Shelf_Index(i)
		next := Shelf_Index(i + 1) if i + 1 < num_columns else SHELF_INDEX_NONE

		append(
			&self.shelves,
			Shelf {
				x = x,
				y = 0,
				height = u16(self.size.y),
				prev = prev,
				next = next,
				is_empty = true,
				first_item = first_item,
				first_unallocated = first_item,
			},
		)

		append(
			&self.items,
			Item {
				x = x,
				width = self.shelf_width,
				prev = ITEM_INDEX_NONE,
				next = ITEM_INDEX_NONE,
				prev_unallocated = ITEM_INDEX_NONE,
				next_unallocated = ITEM_INDEX_NONE,
				shelf = current,
				generation = 1,
			},
		)

		prev = current
	}

	self.item_count = int(num_columns)
	self.shelf_count = int(num_columns)
	self.first_shelf = 0
	self.free_items = ITEM_INDEX_NONE
	self.free_shelves = SHELF_INDEX_NONE
	self.allocated_space = 0
	return ""
}

// Allocate a rectangle in the atlas.
//
// `ok` is false when the size is empty or does not fit, when the atlas has as
// many items or shelves as their indices can tell apart, and for an atlas whose
// options left it no shelf (a negative `num_columns`).
atlas_allocator_allocate :: proc(self: ^Atlas_Allocator, size: Size) -> (allocation: Allocation, ok: bool) {
	size := size
	if size.x <= 0 || size.y <= 0 || size.x > i32(max(u16)) || size.y > i32(max(u16)) {
		return {}, false
	}
	if self.item_count >= MAX_ITEMS || self.shelf_count >= MAX_SHELVES {
		return {}, false
	}

	adjust_size(self.alignment.x, &size.x)
	adjust_size(self.alignment.y, &size.y)

	width_i32, height_i32 := convert_coordinates(self.flip_xy, size.x, size.y)

	if width_i32 > i32(self.shelf_width) || height_i32 > self.size.y {
		return {}, false
	}

	height_i32 = shelf_height(height_i32, self.size.y)

	width := u16(width_i32)
	height := u16(height_i32)

	// Shelves that are taller than this threshold are not considered unless
	// they are empty (since they can be split vertically) or if we haven't
	// found a good candidate.
	bad_fit_threshold := intrinsics.saturating_add(height, height / 2)
	selected_shelf_height := max(u16)
	selected_shelf := SHELF_INDEX_NONE
	selected_item := ITEM_INDEX_NONE
	shelf_idx := self.first_shelf
	if shelf_idx != SHELF_INDEX_NONE && int(shelf_idx) >= len(self.shelves) {
		// The atlas has no shelf.
		return {}, false
	}
	for shelf_idx != SHELF_INDEX_NONE {
		shelf := &self.shelves[shelf_idx]

		if shelf.height < height || shelf.height >= selected_shelf_height {
			shelf_idx = shelf.next
			continue
		}

		bad_fit := !shelf.is_empty && shelf.height > bad_fit_threshold
		if bad_fit && selected_shelf != SHELF_INDEX_NONE {
			// Poor fit. We can't split this shelf vertically and there's a lot
			// of wasted vertical space. Only consider this one if we haven't
			// found any other candidate so far. This takes the first bad fit
			// instead of searching for the "best bad" fit, which is simple,
			// fast and hopefully good enough.
			shelf_idx = shelf.next
			continue
		}

		item_idx := shelf.first_unallocated
		for item_idx != ITEM_INDEX_NONE {
			item := &self.items[item_idx]
			if !item.allocated && item.width >= width {
				break
			}

			item_idx = item.next_unallocated
		}

		if item_idx != ITEM_INDEX_NONE {
			selected_shelf = shelf_idx
			selected_item = item_idx
			if !bad_fit {
				// Only set the selected height for good fits to avoid
				// situations where a tall used shelf is selected over
				// a taller empty shelf.
				selected_shelf_height = shelf.height
			}

			if shelf.height == height {
				// Perfect fit, stop searching.
				break
			}
		}

		shelf_idx = shelf.next
	}

	if selected_shelf == SHELF_INDEX_NONE {
		return {}, false
	}

	shelf := self.shelves[selected_shelf]
	if shelf.is_empty {
		self.shelves[selected_shelf].is_empty = false
	}

	// `height + SHELF_SPLIT_THRESHOLD` may wrap.
	if shelf.is_empty && shelf.height > height + SHELF_SPLIT_THRESHOLD {
		// Split the empty shelf into one of the desired size and a new
		// empty one with a single empty item.

		new_shelf_idx := atlas_allocator_add_shelf(
			self,
			Shelf {
				x = shelf.x,
				y = shelf.y + height,
				height = shelf.height - height,
				prev = selected_shelf,
				next = shelf.next,
				first_item = ITEM_INDEX_NONE,
				first_unallocated = ITEM_INDEX_NONE,
				is_empty = true,
			},
		)

		new_item_idx := atlas_allocator_add_item(
			self,
			Item {
				x = shelf.x,
				width = self.shelf_width,
				prev = ITEM_INDEX_NONE,
				next = ITEM_INDEX_NONE,
				prev_unallocated = ITEM_INDEX_NONE,
				next_unallocated = ITEM_INDEX_NONE,
				shelf = new_shelf_idx,
				generation = 1,
			},
		)

		self.shelves[new_shelf_idx].first_item = new_item_idx
		self.shelves[new_shelf_idx].first_unallocated = new_item_idx

		next := self.shelves[selected_shelf].next
		self.shelves[selected_shelf].height = height
		self.shelves[selected_shelf].next = new_shelf_idx

		if next != SHELF_INDEX_NONE {
			self.shelves[next].prev = new_shelf_idx
		}
	} else {
		height = shelf.height
	}

	item := self.items[selected_item]

	if item.width - width > ITEM_SPLIT_THRESHOLD {

		new_item_idx := atlas_allocator_add_item(
			self,
			Item {
				x = item.x + width,
				width = item.width - width,
				prev = selected_item,
				next = item.next,
				prev_unallocated = item.prev_unallocated,
				next_unallocated = item.next_unallocated,
				shelf = item.shelf,
				generation = 1,
			},
		)

		self.items[selected_item].width = width
		self.items[selected_item].next = new_item_idx

		if item.next != ITEM_INDEX_NONE {
			self.items[item.next].prev = new_item_idx
		}

		// Replace the item in the "unallocated" list.
		selected := &self.shelves[selected_shelf]
		if selected.first_unallocated == selected_item {
			selected.first_unallocated = new_item_idx
		}
		if item.prev_unallocated != ITEM_INDEX_NONE {
			self.items[item.prev_unallocated].next_unallocated = new_item_idx
		}
		if item.next_unallocated != ITEM_INDEX_NONE {
			self.items[item.next_unallocated].prev_unallocated = new_item_idx
		}
	} else {
		// Remove the item from the "unallocated" list.
		selected := &self.shelves[selected_shelf]
		if selected.first_unallocated == selected_item {
			selected.first_unallocated = item.next_unallocated
		}
		if item.prev_unallocated != ITEM_INDEX_NONE {
			self.items[item.prev_unallocated].next_unallocated = item.next_unallocated
		}
		if item.next_unallocated != ITEM_INDEX_NONE {
			self.items[item.next_unallocated].prev_unallocated = item.prev_unallocated
		}

		width = item.width
	}

	self.items[selected_item].allocated = true
	generation := self.items[selected_item].generation

	x0 := item.x
	y0 := shelf.y
	x1 := x0 + width
	y1 := y0 + height

	rx0, ry0 := convert_coordinates(self.flip_xy, i32(x0), i32(y0))
	rx1, ry1 := convert_coordinates(self.flip_xy, i32(x1), i32(y1))

	rectangle := Rectangle {
		min = {rx0, ry0},
		max = {rx1, ry1},
	}
	self.allocated_space += box2_d_area(rectangle)

	return {id = alloc_id_make(u16(selected_item), generation), rectangle = rectangle}, true
}

// Deallocate a rectangle in the atlas.
//
// An id that is out of range, not allocated or of another generation is an
// error, and changes nothing.
atlas_allocator_deallocate :: proc(self: ^Atlas_Allocator, id: Alloc_Id) -> Error {
	item_idx := Item_Index(u16(id))

	if int(item_idx) >= len(self.items) {
		return Error(
			fmt.tprintf("index out of bounds: the len is %d but the index is %d", len(self.items), int(item_idx)),
		)
	}
	entry := self.items[item_idx]
	prev, next, width := entry.prev, entry.next, entry.width
	allocated, shelf, generation := entry.allocated, entry.shelf, entry.generation
	if !allocated {
		return "assertion failed: allocated"
	}
	if generation != alloc_id_generation(id) {
		return Error(
			fmt.tprintf(
				"assertion `left == right` failed: Invalid AllocId\n  left: %d\n right: %d",
				generation,
				alloc_id_generation(id),
			),
		)
	}

	self.items[item_idx].allocated = false
	self.allocated_space -= i32(width) * i32(self.shelves[shelf].height)

	if next != ITEM_INDEX_NONE && !self.items[next].allocated {
		// Merge the next item into this one.

		next_next := self.items[next].next
		next_width := self.items[next].width
		// Remove next from the "unallocated" list.
		next_unallocated := self.items[next].next_unallocated
		prev_unallocated := self.items[next].prev_unallocated
		if self.shelves[shelf].first_unallocated == next {
			self.shelves[shelf].first_unallocated = next_unallocated
		}
		if prev_unallocated != ITEM_INDEX_NONE {
			self.items[prev_unallocated].next_unallocated = next_unallocated
		}
		if next_unallocated != ITEM_INDEX_NONE {
			self.items[next_unallocated].prev_unallocated = prev_unallocated
		}

		self.items[item_idx].next = next_next
		self.items[item_idx].width += next_width
		width = self.items[item_idx].width

		if next_next != ITEM_INDEX_NONE {
			self.items[next_next].prev = item_idx
		}

		// Add next to the free list.
		atlas_allocator_remove_item(self, next)

		next = next_next
	}

	if prev != ITEM_INDEX_NONE && !self.items[prev].allocated {
		// Merge the item into the previous one.
		// No need to add the item_idx to the "unallocated" list since it
		// is getting merged into an already unallocated item.

		self.items[prev].next = next
		self.items[prev].width += width

		if next != ITEM_INDEX_NONE {
			self.items[next].prev = prev
		}

		// Add item_idx to the free list.
		atlas_allocator_remove_item(self, item_idx)

		prev = self.items[prev].prev
	} else {
		// Insert item_idx in the "unallocated" list.
		first := self.shelves[shelf].first_unallocated
		if first != ITEM_INDEX_NONE {
			self.items[first].prev_unallocated = item_idx
		}
		self.items[item_idx].next_unallocated = first
		self.items[item_idx].prev_unallocated = ITEM_INDEX_NONE
		self.shelves[shelf].first_unallocated = item_idx
	}

	if prev == ITEM_INDEX_NONE && next == ITEM_INDEX_NONE {
		// The shelf is now empty.
		self.shelves[shelf].is_empty = true

		// Only attempt to merge shelves on the same column.
		x := self.shelves[shelf].x

		next_shelf := self.shelves[shelf].next
		if next_shelf != SHELF_INDEX_NONE && self.shelves[next_shelf].is_empty && self.shelves[next_shelf].x == x {
			// Merge the next shelf into this one.

			next_next := self.shelves[next_shelf].next
			next_height := self.shelves[next_shelf].height

			self.shelves[shelf].next = next_next
			self.shelves[shelf].height += next_height

			if next_next != SHELF_INDEX_NONE {
				self.shelves[next_next].prev = shelf
			}

			// Add next to the free list.
			atlas_allocator_remove_shelf(self, next_shelf)
		}

		prev_shelf := self.shelves[shelf].prev
		if prev_shelf != SHELF_INDEX_NONE && self.shelves[prev_shelf].is_empty && self.shelves[prev_shelf].x == x {
			// Merge the shelf into the previous one.

			after := self.shelves[shelf].next
			self.shelves[prev_shelf].next = after
			self.shelves[prev_shelf].height += self.shelves[shelf].height

			if after != SHELF_INDEX_NONE {
				self.shelves[after].prev = prev_shelf
			}

			// Add the shelf to the free list.
			atlas_allocator_remove_shelf(self, shelf)
		}
	}

	return ""
}

@(private = "file")
atlas_allocator_remove_item :: proc(self: ^Atlas_Allocator, idx: Item_Index) {
	self.item_count -= 1
	self.items[idx].next = self.free_items
	self.free_items = idx
}

@(private = "file")
atlas_allocator_remove_shelf :: proc(self: ^Atlas_Allocator, idx: Shelf_Index) {
	self.shelf_count -= 1

	// Remove the shelf's item.
	atlas_allocator_remove_item(self, self.shelves[idx].first_item)

	self.shelves[idx].next = self.free_shelves
	self.free_shelves = idx
}

@(private = "file")
atlas_allocator_add_item :: proc(self: ^Atlas_Allocator, item: Item) -> Item_Index {
	item := item
	self.item_count += 1

	if self.free_items != ITEM_INDEX_NONE {
		idx := self.free_items
		item.generation = self.items[idx].generation + 1
		self.free_items = self.items[idx].next
		self.items[idx] = item

		return idx
	}

	idx := Item_Index(len(self.items)) // fits: see MAX_ITEMS
	append(&self.items, item)

	return idx
}

@(private = "file")
atlas_allocator_add_shelf :: proc(self: ^Atlas_Allocator, shelf: Shelf) -> Shelf_Index {
	self.shelf_count += 1

	if self.free_shelves != SHELF_INDEX_NONE {
		idx := self.free_shelves
		self.free_shelves = self.shelves[idx].next
		self.shelves[idx] = shelf

		return idx
	}

	idx := Shelf_Index(len(self.shelves)) // fits: see MAX_SHELVES
	append(&self.shelves, shelf)

	return idx
}

@(private = "file")
adjust_size :: proc(alignment: i32, size: ^i32) {
	rem := size^ % alignment
	if rem > 0 {
		size^ += alignment - rem
	}
}

@(private = "file")
convert_coordinates :: proc(flip_xy: bool, x: i32, y: i32) -> (i32, i32) {
	if flip_xy {
		return y, x
	}
	return x, y
}

@(private = "file")
shelf_height :: proc(size: i32, atlas_height: i32) -> i32 {
	alignment := shelf_alignment(size)
	rem := size % alignment
	if rem == 0 {
		return size
	}
	aligned := size + alignment - rem
	return aligned if aligned <= atlas_height else size
}

// The multiple that a shelf's height is rounded up to.
@(private = "file")
shelf_alignment :: proc(size: i32) -> i32 {
	switch size {
	case 0 ..= 31:
		return 8
	case 32 ..= 127:
		return 16
	case 128 ..= 511:
		return 32
	}
	return 64
}
