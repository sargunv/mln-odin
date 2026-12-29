package mln_engine

// A panic is a bug in the library. It ends the process, since Odin doesn't
// unwind; `catch` marks the work that would fail alone, with the panic's
// message, if it did.

// Runs `work`. `err` is for the message of a panic that ended it; a panic ends
// the process, so it is always nil.
//
// The state that `work` changed may be half-changed after a panic, so the
// caller must not rely on it, such as by failing what owns it.
catch :: proc {
	catch_plain,
	catch_data,
	catch_proc,
	catch_proc_data,
}

catch_plain :: proc(work: proc() -> $R) -> (value: R, err: Maybe(string)) {
	return work(), nil
}

// `work` gets `data`.
catch_data :: proc(work: proc(data: $T) -> $R, data: T) -> (value: R, err: Maybe(string)) {
	return work(data), nil
}

// `work` has no result.
catch_proc :: proc(work: proc()) -> (err: Maybe(string)) {
	work()
	return nil
}

catch_proc_data :: proc(work: proc(data: $T), data: T) -> (err: Maybe(string)) {
	work(data)
	return nil
}
