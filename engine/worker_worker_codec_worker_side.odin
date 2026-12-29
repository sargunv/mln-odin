package mln_engine

import "core:slice"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// A worker instance's side of the worker codec (worker_worker_codec.odin):
// decodes the jobs the map side sends and encodes their replies.

// A worker instance's side of its jobs. Free it with `worker_codec_destroy`.
@(private)
Worker_Codec :: struct {
	// The values the map side defined, by key.
	tables:   Tables, // Owned.
	registry: ^Registry, // Strong.
}

// Takes ownership of a strong reference to `registry`. Returns memory from
// `allocator`; free it with `worker_codec_destroy`.
@(private, require_results)
worker_codec_make :: proc(registry: ^Registry, allocator := context.allocator) -> Worker_Codec {
	return {tables = tables_make(.Copies, allocator), registry = registry}
}

@(private)
worker_codec_destroy :: proc(self: ^Worker_Codec) {
	tables_destroy(&self.tables)
	support.arc_release(self.registry)
	self^ = {}
}

// Decodes a job's body, whose payloads are `payloads`: forgets what the
// map side lists as gone, then reads the job. Fails for a job that names
// a registration this side's registry lacks.
//
// Takes ownership of `payloads`. Returns memory from `allocator`; free the job
// with `job_destroy`. The error's text lives in temp memory.
@(private)
worker_codec_decode_job :: proc(
	self: ^Worker_Codec,
	body: []u8,
	payloads: [dynamic]mln_wire.Payload,
	allocator := context.allocator,
) -> (
	job: Job,
	err: Maybe(string),
) {
	context.allocator = allocator
	payloads_ := mln_wire.payloads_from_dynamic(payloads)
	defer mln_wire.payloads_destroy(&payloads_)
	forget, rest := take([][]u64, body, context.temp_allocator) or_return
	tables_forget(&self.tables, forget)
	parts := frame_parts(&payloads_, &self.tables, self.registry)
	job, err = envelope_decode(Job, rest, parts[:])
	if err != nil {
		job_destroy(&job)
		return {}, err
	}
	return job, nil
}

// Encodes `reply`, which it borrows, with how long its stages took, its arrays as
// payloads. A result that can't cross becomes `Job_Result_Failed`. Returns memory
// from `allocator`; free it with `encoded_destroy`.
@(private, require_results)
worker_codec_encode_reply :: proc(
	self: ^Worker_Codec,
	reply: ^Job_Reply,
	times: ^Job_Times,
	allocator := context.allocator,
) -> Encoded {
	context.allocator = allocator
	encode :: proc(tables: ^Tables, head: []u8, result: ^Job_Result) -> (encoded: Encoded, err: Maybe(string)) {
		bytes_ := slice.clone_to_dynamic(head)
		payloads := mln_wire.payloads_make()
		parts := frame_parts(&payloads, tables, nil)
		err = append_encoded(&bytes_, result, parts[:])
		tables_settle(tables, err == nil)
		if err != nil {
			mln_wire.payloads_destroy(&payloads)
			return {}, err
		}
		return {bytes = bytes_, payloads = mln_wire.payloads_into_list(payloads)}, nil
	}

	head := make([dynamic]u8)
	defer delete(head)
	write_reply_header(&head, &reply.id, times)
	encoded, err := encode(&self.tables, head[:], &reply.result)
	if failure, failed := err.?; failed {
		result := job_result_failed(mln_style.error_failed(failure))
		defer job_result_destroy(&result)
		// The empty frame if that fails too.
		encoded, _ = encode(&self.tables, head[:], &result)
	}
	return encoded
}
