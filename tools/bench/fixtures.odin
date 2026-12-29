package mln_tools_bench

// The installation of the fixture snapshot that `fixtures.json` names
// (`mln_bench_workload.Manifest`), in a cache that every checkout of the user
// shares.
//
// Installing fills a temporary directory beside it, checks every file, and
// renames the directory into place, so an installed directory is always
// complete and nothing writes to it afterwards. Sessions that install at once
// each fill their own directory, and the first rename wins.

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"

import "mln:support"
import mln_bench_workload "mln:tools/bench/workload"
import common "mln:tools/common"

// The most downloads in flight at once.
@(private = "file")
PARALLEL_DOWNLOADS :: 8

// Where a snapshot's files come from.
@(private)
Fixtures_Origin :: union #no_nil {
	// The manifest's base URL, through curl.
	Fixtures_Origin_Url,
	Fixtures_Origin_Directory,
}

// A directory laid out as the base URL is, such as one that
// `tools/bench_snapshot` staged.
@(private)
Fixtures_Origin_Directory :: distinct string // Borrowed: valid for the installation.

@(private)
Fixtures_Origin_Url :: struct {}

// Installs `manifest`'s snapshot in `root` from `origin`, unless it's there,
// and returns its directory, from `allocator`. The error text lives in temp
// memory.
@(private, require_results)
install :: proc(
	manifest: ^mln_bench_workload.Manifest,
	root: string,
	origin: ^Fixtures_Origin,
) -> (
	dir: string,
	err: Maybe(string),
) {
	target := support.path_join(root, manifest.hash, context.temp_allocator)
	if os.is_directory(target) {
		return strings.clone(target), nil
	}
	common.path_error(root, common.make_directories(root)) or_return
	partial, partial_err := os.make_directory_temp(
		root,
		fmt.tprintf(".%s-*", manifest.hash[:16]),
		context.temp_allocator,
	)
	common.path_error(root, partial_err) or_return
	// Removed on every way out but the rename, which leaves nothing there.
	defer _ = os.remove_all(partial)
	switch from in origin {
	case Fixtures_Origin_Url:
		download(manifest, partial) or_return
	case Fixtures_Origin_Directory:
		copy_(manifest, string(from), partial) or_return
	}
	for &file in manifest.files {
		check(&file, support.path_join(partial, file.path, context.temp_allocator)) or_return
	}
	// Where the directory is there, another installation got there first; its
	// files are the same.
	if rename_err := os.rename(partial, target); rename_err != nil && !os.is_directory(target) {
		return "", common.path_error(target, rename_err)
	}
	return strings.clone(target), nil
}

// A new file, closed, which the caller removes. The path and the error text
// live in temp memory.
@(private, require_results)
temp_file_create :: proc() -> (path: string, err: Maybe(string)) {
	WHAT :: "a temporary file"
	file, file_err := os.create_temp_file("", "mln-bench-*")
	common.path_error(WHAT, file_err) or_return
	path = strings.clone(os.name(file), context.temp_allocator)
	return path, common.path_error(WHAT, os.close(file))
}

// The error text lives in temp memory.
@(private = "file", require_results)
copy_ :: proc(manifest: ^mln_bench_workload.Manifest, from, to: string) -> (err: Maybe(string)) {
	for file in manifest.files {
		source := support.path_join(from, file.path, context.temp_allocator)
		target := support.path_join(to, file.path, context.temp_allocator)
		common.make_parent_directory(target) or_return
		common.path_error(source, os.copy_file(target, source)) or_return
	}
	return nil
}

// Downloads every file with curl, which every system the benchmarks run on
// has, so that the harness links no HTTP or TLS stack. The error text lives in
// temp memory.
@(private = "file", require_results)
download :: proc(manifest: ^mln_bench_workload.Manifest, to: string) -> (err: Maybe(string)) {
	config := strings.builder_make(context.temp_allocator)
	for file in manifest.files {
		url := strings.builder_make(context.temp_allocator)
		strings.write_string(&url, manifest.base_url)
		for segment, i in strings.split(file.path, "/", context.temp_allocator) {
			if i > 0 {
				strings.write_byte(&url, '/')
			}
			strings.write_string(&url, encode_segment(segment))
		}
		output := support.path_join(to, file.path, context.temp_allocator)
		common.make_parent_directory(output) or_return
		output_text := support.string_from_utf8_lossy(transmute([]u8)output, context.temp_allocator)
		fmt.sbprintf(
			&config,
			"url = \"%s\"\noutput = \"%s\"\n",
			common.curl_quote(strings.to_string(url)),
			common.curl_quote(output_text),
		)
	}
	config_file := temp_file_create() or_return
	defer _ = os.remove(config_file)
	common.path_error("curl's configuration", os.write_entire_file(config_file, strings.to_string(config))) or_return
	fmt.eprintfln("mln-bench: downloading %d files from %s", len(manifest.files), manifest.base_url)
	status, status_err := common.command_status(
		{
			command = {
				"curl",
				"--parallel",
				"--parallel-max",
				fmt.tprint(PARALLEL_DOWNLOADS),
				"--fail",
				"--silent",
				"--show-error",
				"--location",
				"--retry",
				"3",
				"--user-agent",
				"mln-rs-bench-fixtures",
				"--config",
				config_file,
			},
			stdout = os.stdout,
			stderr = os.stderr,
		},
	)
	common.path_error("curl", status_err) or_return
	if status == 0 {
		return nil
	}
	return fmt.tprintf(
		"downloading the snapshot from %s failed (%s)",
		manifest.base_url,
		common.exit_status_text(status),
	)
}

// Checks that the file at `path` is `file`. The error text lives in temp
// memory.
@(private = "file", require_results)
check :: proc(file: ^mln_bench_workload.File, path: string) -> (err: Maybe(string)) {
	reader, open_err := os.open(path)
	common.path_error(file.path, open_err) or_return
	defer os.close(reader)
	hasher: sha2.Context_256
	sha2.init_256(&hasher)
	size: u64
	buffer := make([]u8, 1 << 16)
	defer delete(buffer)
	for {
		read, read_err := os.read(reader, buffer)
		if read_err != nil && read_err != .EOF {
			return common.path_error(file.path, read_err)
		}
		if read == 0 {
			break
		}
		size += u64(read)
		sha2.update(&hasher, buffer[:read])
	}
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&hasher, digest[:])
	sha256 := string(hex.encode(digest[:], context.temp_allocator))
	if size != file.size || sha256 != file.sha256 {
		return fmt.tprintf(
			"%s has %d bytes with SHA-256 %s, but the manifest says %d bytes with SHA-256 %s",
			file.path,
			size,
			sha256,
			file.size,
			file.sha256,
		)
	}
	return nil
}

// `segment` as one segment of a URL's path.
@(private, require_results)
encode_segment :: proc(segment: string) -> string {
	encoded := strings.builder_make()
	for i in 0 ..< len(segment) {
		byte_ := segment[i]
		if support.is_ascii_alphanumeric(byte_) || strings.index_byte("-._~@", byte_) >= 0 {
			strings.write_byte(&encoded, byte_)
		} else {
			fmt.sbprintf(&encoded, "%%%02X", byte_)
		}
	}
	return strings.to_string(encoded)
}
