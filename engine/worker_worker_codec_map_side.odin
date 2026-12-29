package mln_engine

import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The map side of the worker codec (worker_worker_codec.odin), for one worker
// instance: encodes the jobs for that instance and decodes their replies.

// The map side of one worker instance's jobs. Free it with `map_codec_destroy`.
@(private)
Map_Codec :: struct {
	// The keys of what the instance has of this side's: source styles,
	// layers, their properties and expressions, and sets of images.
	tables:   Tables, // Owned.
	registry: ^Registry, // Strong.
}

// The map side of a new instance, whose jobs name `registry`'s
// registrations. Takes ownership of a strong reference to `registry`. Returns
// memory from `allocator`; free it with `map_codec_destroy`.
@(private, require_results)
map_codec_make :: proc(registry: ^Registry, allocator := context.allocator) -> Map_Codec {
	return {tables = tables_make(.Origin, allocator), registry = registry}
}

@(private)
map_codec_destroy :: proc(self: ^Map_Codec) {
	tables_destroy(&self.tables)
	support.arc_release(self.registry)
	self^ = {}
}

// The frame of `run`, which it borrows: its header, then the keys of the shared
// values that are gone on this side, then the job, its large arrays (tile
// data) as payloads. Fails for what can't cross, which then defines
// nothing.
//
// Returns memory from `allocator`; free it with `encoded_destroy`. The error's
// text lives in temp memory.
@(private)
map_codec_encode_run :: proc(
	self: ^Map_Codec,
	run: ^Job_Run,
	allocator := context.allocator,
) -> (
	request: Encoded,
	err: Maybe(string),
) {
	context.allocator = allocator
	job := make([dynamic]u8)
	defer delete(job)
	payloads := mln_wire.payloads_make()
	defer mln_wire.payloads_destroy(&payloads)
	parts := frame_parts(&payloads, &self.tables, nil)
	err = append_encoded(&job, &run.job, parts[:])
	tables_settle(&self.tables, err == nil)
	if err != nil {
		return {}, err
	}
	// After the job, which keeps alive what it defines.
	forget := tables_forget_dead(&self.tables, context.temp_allocator)
	bytes_ := make([dynamic]u8)
	write_job_header(&bytes_, &run.id)
	append_encoded(&bytes_, &forget, nil) or_return
	append(&bytes_, ..job[:])
	written := payloads
	payloads = {}
	return {bytes = bytes_, payloads = mln_wire.payloads_into_list(written)}, nil
}

// The result in a reply's `body`, whose payloads are `payloads`. A body
// this side can't decode becomes `Job_Result_Failed`. Takes ownership of
// `payloads`. Returns memory from `allocator`; free it with `job_result_destroy`.
@(private, require_results)
map_codec_decode_result :: proc(
	self: ^Map_Codec,
	body: []u8,
	payloads: [dynamic]mln_wire.Payload,
	allocator := context.allocator,
) -> Job_Result {
	context.allocator = allocator
	payloads_ := mln_wire.payloads_from_dynamic(payloads)
	defer mln_wire.payloads_destroy(&payloads_)
	parts := frame_parts(&payloads_, &self.tables, self.registry)
	result, err := envelope_decode(Job_Result, body, parts[:])
	if error, failed := err.?; failed {
		job_result_destroy(&result)
		return job_result_failed(mln_style.error_failedf("a tile worker's reply: %s", error))
	}
	return result
}
