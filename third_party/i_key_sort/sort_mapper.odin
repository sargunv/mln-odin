package mln_third_party_i_key_sort

import "mln:support"

// One bin of a `Mapper`: while counting, `count` is its number of elements;
// once `mapper_init_indices` has run, `index` is the next free slot of the bin
// in the spread buffer, which ends one past the bin's last element.
@(private)
Chunk :: struct {
	index: int,
	count: int,
}

// Where each bin of a `Bin_Layout` lies in the spread buffer.
@(private)
Mapper :: struct {
	count:  int,
	chunks: [MAX_BINS_COUNT]Chunk,
}

// `count` empty bins.
@(private)
mapper_make :: proc(count: int) -> Mapper {
	assert(count <= MAX_BINS_COUNT)
	return {count = count}
}

@(private)
mapper_inc_bin_count :: proc(m: ^Mapper, chunk_index: int) {
	m.chunks[chunk_index].count += 1
}

@(private)
mapper_next_index :: proc(m: ^Mapper, chunk_index: int) -> int {
	chunk := &m.chunks[chunk_index]
	index := chunk.index
	chunk.index += 1
	return index
}

@(private)
mapper_init_indices :: proc(m: ^Mapper) {
	offset := 0
	for &chunk in m.chunks[:m.count] {
		chunk.index = offset
		offset += chunk.count
	}
}

// The bin's elements in the spread buffer, once every element is placed.
@(private)
chunk_as_range :: proc(chunk: ^Chunk) -> support.Range(int) {
	return {chunk.index - chunk.count, chunk.index}
}
