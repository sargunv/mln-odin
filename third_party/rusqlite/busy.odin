package mln_third_party_rusqlite

import "core:c"
import "core:time"

import "mln:sys/sqlite3"

// Sets how long a statement waits for another connection's lock before it fails
// with BUSY, in whole milliseconds; 0 fails at once. A duration of more than
// `max(i32)` milliseconds, or a negative one, fails with MISUSE ("too big").
connection_busy_timeout :: proc(conn: ^Connection, timeout: time.Duration) -> Error {
	ms := i64(timeout / time.Millisecond)
	if timeout < 0 || ms > i64(max(i32)) {
		return Error_Sqlite_Failure{.MISUSE, "too big"}
	}
	return decode_result(conn.db, sqlite3.busy_timeout(conn.db, c.int(ms)))
}
