package mln_tools_common

import "core:os"
import "core:strings"

// Runs `desc`'s command and waits for it to end.
@(require_results)
command_status :: proc(desc: os.Process_Desc) -> (status: Exit_Status, err: os.Error) {
	process := os.process_start(desc) or_return
	return wait_for_exit(process)
}

// Runs `desc`'s command and waits for it to end. `output` is what it wrote to
// standard output, from `allocator`; `desc.stdout` is ignored.
// `os.process_exec` captures standard error too.
@(require_results)
command_output :: proc(
	desc: os.Process_Desc,
	allocator := context.allocator,
) -> (
	status: Exit_Status,
	output: []u8,
	err: os.Error,
) {
	stdout_r, stdout_w := os.pipe() or_return
	defer os.close(stdout_r)
	desc := desc
	desc.stdout = stdout_w
	process, start_err := os.process_start(desc)
	// The read ends once the child, then the only writer, closes its end.
	os.close(stdout_w)
	if start_err != nil {
		return 0, nil, start_err
	}
	read_err, wait_err: os.Error
	output, read_err = os.read_entire_file(stdout_r, allocator)
	status, wait_err = wait_for_exit(process)
	if read_err == nil {
		read_err = wait_err
	}
	if read_err != nil {
		delete(output, allocator)
		return 0, nil, read_err
	}
	return status, output, nil
}

// `text` inside the double quotes of a curl configuration file. From
// `allocator`.
@(require_results)
curl_quote :: proc(text: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(text), allocator)
	for i in 0 ..< len(text) {
		if text[i] == '\\' || text[i] == '"' {
			strings.write_byte(&b, '\\')
		}
		strings.write_byte(&b, text[i])
	}
	return strings.to_string(b)
}
