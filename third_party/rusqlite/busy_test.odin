#+test
#+private file
package mln_third_party_rusqlite

// Tests of busy.odin: locks across two connections to one file.

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"

import "mln:support/testkit"
import "mln:sys/platform"
import "mln:sys/sqlite3"

open_pair :: proc(t: ^testing.T) -> (a, b: Connection) {
	path := testing_join(testkit.temp_dir(t), "busy.db")
	err: Error
	a, err = connection_open(path)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, connection_execute_batch(&a, TESTING_SCHEMA), nil)
	b, err = connection_open(path)
	testing.expect_value(t, err, nil)
	return
}

@(test)
port__busy__a_second_writer_fails_busy_without_a_timeout :: proc(t: ^testing.T) {
	testkit.begin(t)
	a, b := open_pair(t)
	defer connection_destroy(&a)
	defer connection_destroy(&b)
	testing.expect_value(t, connection_busy_timeout(&b, 0), nil)

	testing.expect_value(
		t,
		connection_execute_batch(&a, "BEGIN IMMEDIATE TRANSACTION; INSERT INTO t (i) VALUES (1)"),
		nil,
	)
	err := connection_execute_batch(&b, "BEGIN IMMEDIATE TRANSACTION")
	testing.expect_value(t, testing_code(err), sqlite3.Result.BUSY)
	testing.expect_value(t, testing_error_text(err), "database is locked")
	testing.expect(t, connection_is_autocommit(&b))

	// A reader sees the last commit meanwhile.
	count, cerr := testing_one(&b, i64, "SELECT COUNT(*) FROM t")
	testing.expect_value(t, cerr, nil)
	testing.expect_value(t, count, 0)

	testing.expect_value(t, connection_execute_batch(&a, "COMMIT TRANSACTION"), nil)
	testing.expect_value(
		t,
		connection_execute_batch(&b, "BEGIN IMMEDIATE TRANSACTION; INSERT INTO t (i) VALUES (2); COMMIT"),
		nil,
	)
	count, cerr = testing_one(&a, i64, "SELECT COUNT(*) FROM t")
	testing.expect_value(t, count, 2)
}

Writer :: struct {
	conn:    ^Connection,
	ctx:     runtime.Context,
	started: sync.One_Shot_Event,
	code:    sqlite3.Result, // the write's result code
	failed:  bool,
}

writer_run :: proc "c" (arg: rawptr) -> rawptr {
	w := (^Writer)(arg)
	context = w.ctx
	// Error text lives in temp memory: give this thread its own.
	scratch: [4096]u8
	arena: mem.Arena
	mem.arena_init(&arena, scratch[:])
	context.temp_allocator = mem.arena_allocator(&arena)

	sync.one_shot_event_signal(&w.started)
	err := connection_execute_batch(
		w.conn,
		"BEGIN IMMEDIATE TRANSACTION; INSERT INTO t (i) VALUES (2); COMMIT TRANSACTION",
	)
	w.failed = err != nil
	w.code = testing_code(err)
	return nil
}

@(test)
port__busy__a_timeout_waits_for_another_threads_commit :: proc(t: ^testing.T) {
	testkit.begin(t)
	a, b := open_pair(t)
	defer connection_destroy(&a)
	defer connection_destroy(&b)
	testing.expect_value(t, connection_busy_timeout(&b, 60 * time.Second), nil)

	testing.expect_value(
		t,
		connection_execute_batch(&a, "BEGIN IMMEDIATE TRANSACTION; INSERT INTO t (i) VALUES (1)"),
		nil,
	)
	w := Writer {
		conn = &b,
		ctx  = context,
	}
	thread, started := platform.thread_start(1024 * 1024, writer_run, &w)
	testing.expect_value(t, started, platform.NO_ERROR)
	// The writer now waits on `a`'s lock (or, if it is slow to start, finds
	// it released): either way its write succeeds once `a` commits.
	sync.one_shot_event_wait(&w.started)
	testing.expect_value(t, connection_execute_batch(&a, "COMMIT TRANSACTION"), nil)
	testing.expect_value(t, platform.thread_join(thread), platform.NO_ERROR)

	testing.expect(t, !w.failed)
	testing.expect_value(t, w.code, sqlite3.Result.OK)
	count, cerr := testing_one(&a, i64, "SELECT COUNT(*) FROM t")
	testing.expect_value(t, cerr, nil)
	testing.expect_value(t, count, 2)
}

@(test)
port__busy__rejects_a_timeout_past_i32_milliseconds :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)
	// The engine's timeout: `i32::MAX` milliseconds.
	testing.expect_value(t, connection_busy_timeout(&conn, time.Duration(max(i32)) * time.Millisecond), nil)
	big := connection_busy_timeout(&conn, (time.Duration(max(i32)) + 1) * time.Millisecond)
	testing.expect_value(t, testing_code(big), sqlite3.Result.MISUSE)
	testing.expect_value(t, testing_error_text(big), "too big")
	testing.expect_value(t, testing_code(connection_busy_timeout(&conn, -time.Millisecond)), sqlite3.Result.MISUSE)
}
