package mln_engine

import "core:encoding/endian"
import "core:fmt"
import "core:slice"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The frames that cross between the map side and a worker
// instance (worker_worker_codec.odin), and how they are encoded.
//
// Every frame is one job's: a `Job_Run` to a worker, a `Job_Reply` back. It
// starts with the job's id as a fixed header, read without the shared tables,
// and has its body after it: a worker that can't decode a body replies
// `Job_Result_Failed` with the header's id, and the map side drops a stale reply
// after reading only its id.

// A frame as it crosses between instances: its bytes, and the byte arrays
// that travel beside them (`mln_wire.Payload`), which a host can transfer
// rather than copy.
//
// Free it with `encoded_destroy`. Crosses threads.
Encoded :: struct {
	bytes:    [dynamic]u8, // Owned.
	payloads: [dynamic]mln_wire.Payload, // Owned, with the payloads.
}

// Copies the bytes and clones the payloads (`mln_wire.payload_clone`). Returns
// memory from `allocator`; free it with `encoded_destroy`.
@(require_results)
encoded_clone :: proc(self: ^Encoded, allocator := context.allocator) -> Encoded {
	payloads := make([dynamic]mln_wire.Payload, 0, len(self.payloads), allocator)
	for &payload in self.payloads {
		append(&payloads, mln_wire.payload_clone(&payload, allocator))
	}
	return {bytes = slice.clone_to_dynamic(self.bytes[:], allocator), payloads = payloads}
}

encoded_destroy :: proc(self: ^Encoded) {
	delete(self.bytes)
	support.destroy_list(&self.payloads, mln_wire.payload_destroy)
	self^ = {}
}

// Whether the bytes are the same and the payloads equal
// (`mln_wire.payload_equal`).
@(require_results)
encoded_equal :: proc(a, b: ^Encoded) -> bool {
	if !slice.equal(a.bytes[:], b.bytes[:]) || len(a.payloads) != len(b.payloads) {
		return false
	}
	for &payload, i in a.payloads {
		mln_wire.payload_equal(&payload, &b.payloads[i]) or_return
	}
	return true
}

// A frame without payloads. Takes ownership of `bytes_`; the empty list of
// payloads has its allocator.
@(require_results)
encoded_from_dynamic :: proc(bytes_: [dynamic]u8) -> Encoded {
	return {bytes = bytes_, payloads = make([dynamic]mln_wire.Payload, bytes_.allocator)}
}

// The size of a tile `Job_Id` payload in a header.
@(private = "file")
TILE_JOB_ID_SIZE :: 8 + 1 + 1 + 4 + 4 + 8

// Appends a job frame's header: `id`.
@(private)
write_job_header :: proc(bytes_: ^[dynamic]u8, id: ^Job_Id) {
	switch job in id {
	case Job_Id_Tile:
		header: [TILE_JOB_ID_SIZE]u8
		endian.unchecked_put_u64le(header[0:8], u64(job.tile.source))
		header[8] = job.tile.id.overscaled_z
		header[9] = job.tile.id.canonical.z
		endian.unchecked_put_u32le(header[10:14], job.tile.id.canonical.x)
		endian.unchecked_put_u32le(header[14:18], job.tile.id.canonical.y)
		endian.unchecked_put_u64le(header[18:26], job.generation)
		append(bytes_, 0)
		append(bytes_, ..header[:])
	case u64:
		header: [8]u8
		endian.unchecked_put_u64le(header[:], job)
		append(bytes_, 1)
		append(bytes_, ..header[:])
	}
}

// Reads a job frame's header: its id, and the bytes after it, which are
// borrowed from `bytes_`.
@(private)
read_job_id :: proc(bytes_: []u8) -> (id: Job_Id, rest: []u8, ok: bool) {
	if len(bytes_) == 0 {
		return
	}
	tag, after := bytes_[0], bytes_[1:]
	switch tag {
	case 0:
		if len(after) < TILE_JOB_ID_SIZE {
			return
		}
		header := after[:TILE_JOB_ID_SIZE]
		canonical := mln_style.Canonical_Tile_ID {
			z = header[9],
			x = endian.unchecked_get_u32le(header[10:14]),
			y = endian.unchecked_get_u32le(header[14:18]),
		}
		tile_id, err := data_tile_id_try_make(header[8], canonical)
		if err != nil {
			return
		}
		job := Job_Id_Tile {
			tile = {source = Source_Key(endian.unchecked_get_u64le(header[0:8])), id = tile_id},
			generation = endian.unchecked_get_u64le(header[18:26]),
		}
		return job, after[TILE_JOB_ID_SIZE:], true
	case 1:
		if len(after) < 8 {
			return
		}
		return endian.unchecked_get_u64le(after[:8]), after[8:], true
	}
	return
}

// Reads a job frame's header: its id, and the bytes it takes, which are borrowed
// from `bytes_`.
@(private)
job_header :: proc(bytes_: []u8) -> (id: Job_Id, header: []u8, ok: bool) {
	rest: []u8
	id, rest = read_job_id(bytes_) or_return
	return id, bytes_[:len(bytes_) - len(rest)], true
}

// Appends a reply's header: the job's id and how long its stages took.
@(private)
write_reply_header :: proc(bytes_: ^[dynamic]u8, id: ^Job_Id, times: ^Job_Times) {
	micros :: proc(duration: time.Duration) -> u32 {
		return u32(clamp(i64(duration / time.Microsecond), 0, i64(max(u32))))
	}
	write_job_header(bytes_, id)
	stages: [8]u8
	endian.unchecked_put_u32le(stages[0:4], micros(times.discover))
	endian.unchecked_put_u32le(stages[4:8], micros(times.build))
	append(bytes_, ..stages[:])
}

// Reads a reply's header: the job's id, its times, and the body after
// them, which is borrowed from `bytes_`.
@(private)
read_reply_header :: proc(bytes_: []u8) -> (id: Job_Id, times: Job_Times, rest: []u8, ok: bool) {
	id, rest = read_job_id(bytes_) or_return
	if len(rest) < 8 {
		return
	}
	duration :: proc(micros: []u8) -> time.Duration {
		return time.Duration(endian.unchecked_get_u32le(micros)) * time.Microsecond
	}
	times = {
		discover = duration(rest[0:4]),
		build    = duration(rest[4:8]),
	}
	return id, times, rest[8:], true
}

// Appends `value`, encoded in `context_`, which is borrowed for the call. Fails
// for a value that can't be written, which leaves `bytes_` without memory; the
// error's text lives in temp memory.
@(private)
append_encoded :: proc(bytes_: ^[dynamic]u8, value: ^$T, context_: mln_wire.Context) -> (err: Maybe(string)) {
	w := mln_wire.writer_from_bytes(bytes_^)
	w.context_ = context_
	bytes_^ = {}
	wire_write(value, &w)
	allocator := w.allocator if w.allocator.procedure != nil else context.allocator
	written, write_err := mln_wire.writer_finish(w)
	if error, failed := write_err.?; failed {
		err = fmt.tprintf("can't encode: %s", error)
		delete(error, allocator)
		return err
	}
	bytes_^ = written
	return nil
}

// Decodes a value at the start of `bytes_`; returns it and the bytes after
// it, which are borrowed from `bytes_`. What the value owns comes from
// `allocator`; on an error there is none, and the error's text lives in
// temp memory.
@(private)
take :: proc($T: typeid, bytes_: []u8, allocator := context.allocator) -> (value: T, rest: []u8, err: Maybe(string)) {
	context.allocator = allocator // `wire_read`'s
	r := mln_wire.Reader {
		bytes = bytes_,
	}
	read, ok := wire_read(T, &r)
	if !ok {
		return {}, nil, fmt.tprintf("malformed: %s", string(mln_wire.reader_error(&r)))
	}
	return read, r.bytes, nil
}

// Decodes a value that fills `bytes_`, in `context_`, which is borrowed for the
// call. What the value owns comes from `context.allocator`. The error's text
// lives in temp memory; when bytes are left after the value, `value` is the
// value read, which the caller destroys, and otherwise zero.
@(private)
envelope_decode :: proc($T: typeid, bytes_: []u8, context_: mln_wire.Context) -> (value: T, err: Maybe(string)) {
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = context_,
	}
	read, ok := wire_read(T, &r)
	if !ok {
		return {}, fmt.tprintf("malformed: %s", string(mln_wire.reader_error(&r)))
	}
	if rest := r.bytes; len(rest) != 0 {
		return read, fmt.tprintf("malformed: %d bytes after the end", len(rest))
	}
	return read, nil
}
