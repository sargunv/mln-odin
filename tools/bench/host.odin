package mln_tools_bench

// What the sessions measuring on one machine share: a lock that keeps timed
// rounds apart from every other measurement, and the machine's load.
//
// Counts hold up while other processes run, so runs that judge only counts
// share the lock and overlap freely. Times don't: timed rounds take the
// lock alone, and wait for the measurements under way to finish. The lock
// covers only measurements of `mln-bench`. Builds and tests of other
// sessions still load the machine, which the load average shows.

import "core:fmt"
import "core:os"
@(require) import "core:strconv"
@(require) import "core:strings"
@(require) import "core:sys/linux"
@(require) import "core:sys/posix"
@(require) import win32 "core:sys/windows"

import "mln:support"
@(require) import "mln:sys/darwin"
import mln_bench_workload "mln:tools/bench/workload"
import common "mln:tools/common"

// Takes the lock that every measuring `mln-bench` of the user holds: alone
// if `timed`, shared with other untimed measurements otherwise. Waits, and
// says so, while a measurement that excludes this one runs.
//
// The lock is held until the caller closes the file with `os.close`, or until
// the process ends however it ends. The error text lives in temp memory.
@(private, require_results)
measuring :: proc(timed: bool) -> (lock_file: ^os.File, err: Maybe(string)) {
	dir := mln_bench_workload.user_cache(context.temp_allocator) or_return
	common.path_error(dir, common.make_directories(dir)) or_return
	path := support.path_join(dir, "bench.lock", context.temp_allocator)
	file, open_err := os.open(path, {.Write, .Create}, os.Permissions_Read_Write_All)
	common.path_error(path, open_err) or_return
	if flock(file, exclusive = timed, wait = false) != nil {
		if timed {
			fmt.eprintln("mln-bench: waiting for the machine's other benchmark runs to finish, to time alone")
		} else {
			fmt.eprintln("mln-bench: waiting for another session's timed rounds to finish")
		}
		if lock_err := flock(file, exclusive = timed, wait = true); lock_err != nil {
			_ = os.close(file)
			return nil, common.path_error(path, lock_err)
		}
	}
	return file, nil
}

// Locks `file` with `flock(2)`, or `LockFileEx` on Windows, for one holder if `exclusive`, else shared;
// closing the file unlocks it. Without `wait`, an error where another holds the
// lock.
@(private, require_results)
flock :: proc(file: ^os.File, exclusive, wait: bool) -> os.Error {
	when ODIN_OS == .Darwin {
		operation: darwin.flock_operations = {.EX} if exclusive else {.SH}
		if !wait {
			operation += {.NB}
		}
		if darwin.flock(posix.FD(os.fd(file)), operation) != 0 {
			return os.Platform_Error(posix.errno())
		}
		return nil
	} else when ODIN_OS == .Linux {
		operation: linux.FLock_Op = {.EX} if exclusive else {.SH}
		if !wait {
			operation += {.NB}
		}
		if errno := linux.flock(linux.Fd(os.fd(file)), operation); errno != .NONE {
			return os.Platform_Error(errno)
		}
		return nil
	} else when ODIN_OS == .Windows {
		flags: win32.DWORD = win32.LOCKFILE_EXCLUSIVE_LOCK if exclusive else 0
		if !wait {
			flags |= win32.LOCKFILE_FAIL_IMMEDIATELY
		}
		from_start: win32.OVERLAPPED
		if !win32.LockFileEx(win32.HANDLE(os.fd(file)), flags, 0, max(u32), max(u32), &from_start) {
			return os.Platform_Error(win32.GetLastError())
		}
		return nil
	} else {
		return .Unsupported
	}
}

// The machine's load average over the last minute, where the system keeps
// one: the processes running or waiting to run, this one's among them.
@(private, require_results)
load_average :: proc() -> (average: f64, ok: bool) {
	when ODIN_OS == .Darwin {
		if darwin.getloadavg(&average, 1) == 1 {
			return average, true
		}
	} else when ODIN_OS == .Linux {
		// `0.52 0.58 0.59 2/1138 27104`: over one, five and fifteen minutes.
		if text, err := os.read_entire_file("/proc/loadavg", context.temp_allocator); err == nil {
			first, _, _ := strings.partition(string(text), " ")
			return strconv.parse_f64(first)
		}
	}
	return 0, false
}

// The load average above which times aren't tested, unless `--max-load`
// names another: a quarter of the machine's cores busy with other work, and
// at least one and a half.
@(private, require_results)
default_max_load :: proc() -> f64 {
	cores := max(os.get_processor_core_count(), 1)
	return support.max_num(f64(cores) / 4.0, 1.5)
}
