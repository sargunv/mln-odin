// Package mln_sys_sqlite3 has raw bindings to the system's SQLite. macOS ships
// one (`/usr/lib/libsqlite3.dylib`, in the dyld shared cache; the SDK links it
// through `libsqlite3.tbd`), and programs link it. Elsewhere `load` finds the
// library as the program runs, and the other procedures of the library work once
// it has succeeded. Only the entry points that `third_party/rusqlite`
// and its tests reach are bound, and none newer than SQLite 3.20.0
// (`sqlite3_prepare_v3`); `MIN_VERSION_NUMBER` records that floor. Procedures
// keep their C names without the `sqlite3_` prefix; constants keep theirs
// without `SQLITE_`, typed as enums and bit sets. The declarations follow the
// libsqlite3-sys crate 0.38.2.
package mln_sys_sqlite3

import "core:c"

// The oldest SQLite these bindings call into correctly: `sqlite3_prepare_v3`
// arrived in 3.20.0. Everything else bound here is older.
@(private)
MIN_VERSION_NUMBER :: 3_020_000

// The first SQLite that honours `Open_Flag.ExResCode`; older ones ignore it.
EXRESCODE_VERSION_NUMBER :: 3_037_000

Sqlite :: struct {} // opaque `sqlite3`
Stmt :: struct {} // opaque `sqlite3_stmt`
Mutex :: struct {} // opaque `sqlite3_mutex`

// `sqlite3_destructor_type`: SQLite calls it to free a bound value, or takes
// one of two sentinels. nil is SQLITE_STATIC: the caller keeps the bytes alive
// and unchanged until the statement is reset or rebound. A `proc "c" (p:
// rawptr)` converts to it; a pointer, because a proc can't be a constant.
Destructor :: distinct rawptr

// SQLITE_TRANSIENT, `(sqlite3_destructor_type)-1`: SQLite copies the bytes
// before the bind returns.
TRANSIENT :: Destructor(~uintptr(0))

// Result codes: the primary codes, then the extended codes, which carry their
// primary code in the low byte. With extended result codes on, every call
// returns the extended code.
Result :: enum c.int {
	OK                      = 0,
	ERROR                   = 1,
	INTERNAL                = 2,
	PERM                    = 3,
	ABORT                   = 4,
	BUSY                    = 5,
	LOCKED                  = 6,
	NOMEM                   = 7,
	READONLY                = 8,
	INTERRUPT               = 9,
	IOERR                   = 10,
	CORRUPT                 = 11,
	NOTFOUND                = 12,
	FULL                    = 13,
	CANTOPEN                = 14,
	PROTOCOL                = 15,
	EMPTY                   = 16,
	SCHEMA                  = 17,
	TOOBIG                  = 18,
	CONSTRAINT              = 19,
	MISMATCH                = 20,
	MISUSE                  = 21,
	NOLFS                   = 22,
	AUTH                    = 23,
	FORMAT                  = 24,
	RANGE                   = 25,
	NOTADB                  = 26,
	NOTICE                  = 27,
	WARNING                 = 28,
	ROW                     = 100,
	DONE                    = 101,
	ERROR_MISSING_COLLSEQ   = ERROR | (1 << 8),
	ERROR_RETRY             = ERROR | (2 << 8),
	ERROR_SNAPSHOT          = ERROR | (3 << 8),
	IOERR_READ              = IOERR | (1 << 8),
	IOERR_SHORT_READ        = IOERR | (2 << 8),
	IOERR_WRITE             = IOERR | (3 << 8),
	IOERR_FSYNC             = IOERR | (4 << 8),
	IOERR_DIR_FSYNC         = IOERR | (5 << 8),
	IOERR_TRUNCATE          = IOERR | (6 << 8),
	IOERR_FSTAT             = IOERR | (7 << 8),
	IOERR_UNLOCK            = IOERR | (8 << 8),
	IOERR_RDLOCK            = IOERR | (9 << 8),
	IOERR_DELETE            = IOERR | (10 << 8),
	IOERR_BLOCKED           = IOERR | (11 << 8),
	IOERR_NOMEM             = IOERR | (12 << 8),
	IOERR_ACCESS            = IOERR | (13 << 8),
	IOERR_CHECKRESERVEDLOCK = IOERR | (14 << 8),
	IOERR_LOCK              = IOERR | (15 << 8),
	IOERR_CLOSE             = IOERR | (16 << 8),
	IOERR_DIR_CLOSE         = IOERR | (17 << 8),
	IOERR_SHMOPEN           = IOERR | (18 << 8),
	IOERR_SHMSIZE           = IOERR | (19 << 8),
	IOERR_SHMLOCK           = IOERR | (20 << 8),
	IOERR_SHMMAP            = IOERR | (21 << 8),
	IOERR_SEEK              = IOERR | (22 << 8),
	IOERR_DELETE_NOENT      = IOERR | (23 << 8),
	IOERR_MMAP              = IOERR | (24 << 8),
	IOERR_GETTEMPPATH       = IOERR | (25 << 8),
	IOERR_CONVPATH          = IOERR | (26 << 8),
	IOERR_VNODE             = IOERR | (27 << 8),
	IOERR_AUTH              = IOERR | (28 << 8),
	IOERR_BEGIN_ATOMIC      = IOERR | (29 << 8),
	IOERR_COMMIT_ATOMIC     = IOERR | (30 << 8),
	IOERR_ROLLBACK_ATOMIC   = IOERR | (31 << 8),
	IOERR_DATA              = IOERR | (32 << 8),
	IOERR_CORRUPTFS         = IOERR | (33 << 8),
	IOERR_IN_PAGE           = IOERR | (34 << 8),
	LOCKED_SHAREDCACHE      = LOCKED | (1 << 8),
	LOCKED_VTAB             = LOCKED | (2 << 8),
	BUSY_RECOVERY           = BUSY | (1 << 8),
	BUSY_SNAPSHOT           = BUSY | (2 << 8),
	BUSY_TIMEOUT            = BUSY | (3 << 8),
	CANTOPEN_NOTEMPDIR      = CANTOPEN | (1 << 8),
	CANTOPEN_ISDIR          = CANTOPEN | (2 << 8),
	CANTOPEN_FULLPATH       = CANTOPEN | (3 << 8),
	CANTOPEN_CONVPATH       = CANTOPEN | (4 << 8),
	CANTOPEN_DIRTYWAL       = CANTOPEN | (5 << 8),
	CANTOPEN_SYMLINK        = CANTOPEN | (6 << 8),
	CORRUPT_VTAB            = CORRUPT | (1 << 8),
	CORRUPT_SEQUENCE        = CORRUPT | (2 << 8),
	CORRUPT_INDEX           = CORRUPT | (3 << 8),
	READONLY_RECOVERY       = READONLY | (1 << 8),
	READONLY_CANTLOCK       = READONLY | (2 << 8),
	READONLY_ROLLBACK       = READONLY | (3 << 8),
	READONLY_DBMOVED        = READONLY | (4 << 8),
	READONLY_CANTINIT       = READONLY | (5 << 8),
	READONLY_DIRECTORY      = READONLY | (6 << 8),
	ABORT_ROLLBACK          = ABORT | (2 << 8),
	CONSTRAINT_CHECK        = CONSTRAINT | (1 << 8),
	CONSTRAINT_COMMITHOOK   = CONSTRAINT | (2 << 8),
	CONSTRAINT_FOREIGNKEY   = CONSTRAINT | (3 << 8),
	CONSTRAINT_FUNCTION     = CONSTRAINT | (4 << 8),
	CONSTRAINT_NOTNULL      = CONSTRAINT | (5 << 8),
	CONSTRAINT_PRIMARYKEY   = CONSTRAINT | (6 << 8),
	CONSTRAINT_TRIGGER      = CONSTRAINT | (7 << 8),
	CONSTRAINT_UNIQUE       = CONSTRAINT | (8 << 8),
	CONSTRAINT_VTAB         = CONSTRAINT | (9 << 8),
	CONSTRAINT_ROWID        = CONSTRAINT | (10 << 8),
	CONSTRAINT_PINNED       = CONSTRAINT | (11 << 8),
	CONSTRAINT_DATATYPE     = CONSTRAINT | (12 << 8),
	NOTICE_RECOVER_WAL      = NOTICE | (1 << 8),
	NOTICE_RECOVER_ROLLBACK = NOTICE | (2 << 8),
	WARNING_AUTOINDEX       = WARNING | (1 << 8),
	AUTH_USER               = AUTH | (1 << 8),
}

// The primary result code of an extended one: its low byte.
primary :: #force_inline proc "contextless" (r: Result) -> Result {
	return Result(c.int(r) & 0xff)
}

// SQLITE_OPEN_* flags of `open_v2`, as bit indices.
Open_Flag :: enum c.int {
	Read_Only     = 0, // 0x00000001
	Read_Write    = 1, // 0x00000002
	Create        = 2, // 0x00000004
	URI           = 6, // 0x00000040
	Memory        = 7, // 0x00000080
	No_Mutex      = 15, // 0x00008000
	Full_Mutex    = 16, // 0x00010000
	Shared_Cache  = 17, // 0x00020000
	Private_Cache = 18, // 0x00040000
	No_Follow     = 24, // 0x01000000
	ExResCode     = 25, // 0x02000000, 3.37.0; older versions ignore it
}
Open_Flags :: bit_set[Open_Flag;c.int]

// SQLITE_PREPARE_* flags of `prepare_v3`, as bit indices.
Prepare_Flag :: enum c.uint {
	Persistent = 0, // 0x01
	Normalize  = 1, // 0x02, a no-op since 3.22.0
	No_Vtab    = 2, // 0x04
}
Prepare_Flags :: bit_set[Prepare_Flag;c.uint]

// The fundamental datatypes, as `column_type` reports them.
Datatype :: enum c.int {
	INTEGER = 1,
	FLOAT   = 2,
	TEXT    = 3,
	BLOB    = 4,
	NULL    = 5,
}

UTF8: u8 : 1 // SQLITE_UTF8, the encoding argument of `bind_text64`

// SQLITE_MUTEX_FAST, the kind argument of `mutex_alloc`.
MUTEX_FAST :: 0
