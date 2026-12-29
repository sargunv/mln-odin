// Package mln_sys_darwin binds what the library calls of macOS that the
// packages bundled with Odin (`core:sys/posix`, `core:sys/darwin`,
// `vendor:darwin`) lack or bind unusably. Names are those of the C headers.
// Each file has the declarations of one framework; on other systems the package
// declares nothing.
//
// This file is libSystem's: thread QoS, names and ids, the host clock and the
// main-thread check, and for the benchmarks a process's counters, the load
// average, re-execution without ASLR, `sysctlbyname` and file locks.
package mln_sys_darwin

import "core:c"
import CF "core:sys/darwin/CoreFoundation"
import "core:sys/posix"

foreign import libsystem "system:System"

// `qos_class_t`: how soon the scheduler runs a thread.
qos_class_t :: CF.qos_class_t

// `struct rusage_info_v4`, filled by `proc_pid_rusage(pid, .V4, &info)` of
// core:sys/darwin.
rusage_info_v4 :: struct {
	ri_uuid:                          [16]u8,
	ri_user_time:                     u64,
	ri_system_time:                   u64,
	ri_pkg_idle_wkups:                u64,
	ri_interrupt_wkups:               u64,
	ri_pageins:                       u64,
	ri_wired_size:                    u64,
	ri_resident_size:                 u64,
	ri_phys_footprint:                u64,
	ri_proc_start_abstime:            u64,
	ri_proc_exit_abstime:             u64,
	ri_child_user_time:               u64,
	ri_child_system_time:             u64,
	ri_child_pkg_idle_wkups:          u64,
	ri_child_interrupt_wkups:         u64,
	ri_child_pageins:                 u64,
	ri_child_elapsed_abstime:         u64,
	ri_diskio_bytesread:              u64,
	ri_diskio_byteswritten:           u64,
	ri_cpu_time_qos_default:          u64,
	ri_cpu_time_qos_maintenance:      u64,
	ri_cpu_time_qos_background:       u64,
	ri_cpu_time_qos_utility:          u64,
	ri_cpu_time_qos_legacy:           u64,
	ri_cpu_time_qos_user_initiated:   u64,
	ri_cpu_time_qos_user_interactive: u64,
	ri_billed_system_time:            u64,
	ri_serviced_system_time:          u64,
	ri_logical_writes:                u64,
	ri_lifetime_max_phys_footprint:   u64,
	ri_instructions:                  u64,
	ri_cycles:                        u64,
	ri_billed_energy:                 u64,
	ri_serviced_energy:               u64,
	ri_interval_max_phys_footprint:   u64,
	ri_runnable_time:                 u64,
}
#assert(size_of(rusage_info_v4) == 296)
#assert(offset_of(rusage_info_v4, ri_instructions) == 248)

// `posix_spawnattr_t` on Darwin: an opaque pointer that
// `posix_spawnattr_init` allocates. Pass `&attr` as core:sys/posix's
// `posix_spawn` `attrp`.
posix_spawnattr_t :: distinct rawptr

// `posix_spawnattr_setflags` flag: replace the calling process, as `execve`
// does, rather than starting a child.
POSIX_SPAWN_SETEXEC :: c.short(0x0040)

// `flock` operations (`LOCK_*`), as bit indices.
flock_operation :: enum c.int {
	SH = 0, // 0x01, shared
	EX = 1, // 0x02, exclusive
	NB = 2, // 0x04, fail with EWOULDBLOCK instead of waiting
	UN = 3, // 0x08, unlock
}
flock_operations :: bit_set[flock_operation;c.int]

@(default_calling_convention = "c")
foreign libsystem {
	// Sets the calling thread's QoS class; 0 on success.
	pthread_set_qos_class_self_np :: proc(qos_class: qos_class_t, relative_priority: c.int) -> c.int ---
	// Reads `thread`'s QoS class; 0 on success.
	pthread_get_qos_class_np :: proc(thread: posix.pthread_t, qos_class: ^qos_class_t, relative_priority: ^c.int) -> c.int ---
	// Names the calling thread (at most 63 bytes).
	pthread_setname_np :: proc(name: cstring) -> posix.Errno ---
	// Writes the system-wide id of `thread`, or of the calling one for nil, to
	// `thread_id`: what `sync.current_thread_id()` returns on that thread.
	pthread_threadid_np :: proc(thread: posix.pthread_t, thread_id: ^u64) -> posix.Errno ---
	// 1 on the process's main thread, else 0.
	pthread_main_np :: proc() -> c.int ---
	// The host clock in mach time units, which `itemTimeForMachAbsoluteTime:`
	// maps.
	mach_absolute_time :: proc() -> u64 ---

	posix_spawnattr_init :: proc(attr: ^posix_spawnattr_t) -> posix.Errno ---
	posix_spawnattr_destroy :: proc(attr: ^posix_spawnattr_t) -> posix.Errno ---
	posix_spawnattr_setflags :: proc(attr: ^posix_spawnattr_t, flags: c.short) -> posix.Errno ---

	// The system's load averages over 1, 5 and 15 minutes, `nelem` of them;
	// returns how many it wrote, or -1.
	getloadavg :: proc(loadavg: [^]f64, nelem: c.int) -> c.int ---
	// Reads (and with `newp`, writes) the value `name`. With a nil `oldp`,
	// `oldlenp` receives the value's size. 0 on success.
	sysctlbyname :: proc(name: cstring, oldp: rawptr, oldlenp: ^c.size_t, newp: rawptr, newlen: c.size_t) -> c.int ---
	// Applies or removes an advisory lock on the open file `fd`; 0 on
	// success, else -1 with errno set.
	flock :: proc(fd: posix.FD, operation: flock_operations) -> c.int ---
}
