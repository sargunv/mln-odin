package mln_tools_bench_snapshot

// Downloads, through curl: at most `PARALLEL` requests at once, each
// response kept in a download directory so that building the snapshot again
// fetches only what it lacks.

import "core:fmt"
import "core:os"
import "core:strings"

import "mln:support"
import common "mln:tools/common"

// The most requests in flight at once, to be polite to the servers.
@(private = "file")
PARALLEL :: 8

// The User-Agent of every request: the tool, and nothing about who runs it.
@(private = "file")
USER_AGENT :: "mln-rs-bench-fixtures"

// One file to download.
@(private)
Download :: struct {
	url:  string,
	// Where the response goes.
	path: string,
}

// What a download found.
@(private)
Found :: enum {
	// The response is at the download's path; it may be empty.
	Body,
	// The server has nothing at the URL (404).
	Missing,
}

// Fetches every download whose path doesn't exist yet, and says what each
// found. A 204 response gives an empty file, and a 404 is `Found.Missing`,
// remembered with a `.missing` file next to the path. Any other response or
// a failed transfer fails the whole fetch.
//
// The error text lives in temp memory.
@(private)
fetch :: proc(downloads: []^Download) -> (found: []Found, err: Maybe(string)) {
	pending := make([dynamic]^Download)
	for download in downloads {
		marker := missing_marker(download)
		if !os.exists(download.path) && !os.exists(marker) {
			append(&pending, download)
		}
	}
	if len(pending) > 0 {
		fmt.eprintfln("mln-bench-snapshot: downloading %d files", len(pending))
		run_curl(pending[:]) or_return
	}
	list := make([dynamic]Found, 0, len(downloads))
	for download in downloads {
		append(&list, Found.Body if os.exists(download.path) else Found.Missing)
	}
	return list[:], nil
}

// The path of the file that remembers that `download`'s URL was not found.
@(private = "file")
missing_marker :: proc(download: ^Download) -> string {
	// A download's path ends in its file's name.
	return strings.concatenate({download.path, ".missing"})
}

// The path curl writes `path_`'s response to before it is kept.
@(private = "file")
partial :: proc(path_: string) -> string {
	return strings.concatenate({path_, ".part"})
}

// Runs one curl for every pending download, and keeps or remembers each
// response. The error text lives in temp memory.
@(private = "file")
run_curl :: proc(pending: []^Download) -> Maybe(string) {
	config := strings.builder_make()
	for download in pending {
		directory, _ := os.split_path(download.path)
		common.path_error(directory, common.make_directories(directory)) or_return
		output := partial(download.path)
		fmt.sbprintf(
			&config,
			"url = \"%s\"\noutput = \"%s\"\n",
			common.curl_quote(download.url),
			common.curl_quote(output),
		)
	}
	config_file, temp_err := os.create_temp_file("", "mln-bench-snapshot-*")
	if temp_err != nil {
		return common.path_error("a temporary file", temp_err)
	}
	config_path := strings.clone(os.name(config_file))
	defer _ = os.remove(config_path)
	_, write_err := os.write_string(config_file, strings.to_string(config))
	os.close(config_file)
	if write_err != nil {
		return common.path_error("curl's configuration", write_err)
	}
	_, stdout, curl_err := common.command_output(
		{
			command = {
				"curl",
				"--parallel",
				"--parallel-max",
				fmt.tprint(PARALLEL),
				"--silent",
				"--show-error",
				"--location",
				"--compressed",
				"--retry",
				"3",
				"--user-agent",
				USER_AGENT,
				"--write-out",
				`%{response_code} %{url}\n`,
				"--config",
				config_path,
			},
			stderr = os.stderr,
		},
	)
	if curl_err != nil {
		return common.path_error("curl", curl_err)
	}
	if _, ok := support.utf8_validate(stdout); !ok {
		return "curl's output isn't UTF-8"
	}
	// The response codes by URL.
	codes := make(map[string]string)
	rest := string(stdout)
	for line in strings.split_lines_iterator(&rest) {
		code, separator, url := strings.partition(line, " ")
		if separator != "" {
			codes[url] = code
		}
	}
	failures := make([dynamic]string)
	for download in pending {
		output := partial(download.path)
		code, responded := codes[download.url]
		switch code {
		case "200":
			common.path_error(download.path, os.rename(output, download.path)) or_return
		case "204":
			common.path_error(download.path, os.write_entire_file(download.path, []u8{})) or_return
		case "404":
			marker := missing_marker(download)
			common.path_error(download.path, os.write_entire_file(marker, []u8{})) or_return
		case:
			append(&failures, strings.concatenate({download.url, " (", code if responded else "no response", ")"}))
		}
		// A response that wasn't kept, such as a 404's page.
		_ = os.remove(output)
	}
	if len(failures) == 0 {
		return nil
	}
	return fmt.tprintf(
		"%d downloads failed:\n  %s",
		len(failures),
		strings.join(failures[:], "\n  ", context.temp_allocator),
	)
}

// `segment` as one segment of a URL's path.
@(private)
encode_segment :: proc(segment: string) -> string {
	b := strings.builder_make(0, len(segment))
	for i in 0 ..< len(segment) {
		switch segment[i] {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '.', '_', '~':
			strings.write_byte(&b, segment[i])
		case:
			fmt.sbprintf(&b, "%%%02X", segment[i])
		}
	}
	return strings.to_string(b)
}
