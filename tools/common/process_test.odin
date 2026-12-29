#+test
#+private file
package mln_tools_common

import "core:testing"

import "mln:support/testkit"

@(test)
port__tools_common__a_command_gives_its_output_and_status :: proc(t: ^testing.T) {
	testkit.begin(t)
	status, output, err := command_output({command = {"sh", "-c", "echo hello; exit 3"}})
	defer delete(output)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, string(output), "hello\n")
	when ODIN_OS == .Windows {
		testing.expect_value(t, exit_status_text(status), "exit code: 3")
		testing.expect_value(t, exit_status_text(0xc000_0005), "exit code: 0xc0000005")
	} else {
		testing.expect_value(t, exit_status_text(status), "exit status: 3")

		status, err = command_status({command = {"sh", "-c", "kill -9 $$"}})
		testing.expect_value(t, err, nil)
		testing.expect_value(t, exit_status_text(status), "signal: 9 (SIGKILL)")
	}

	status, err = command_status({command = {"sh", "-c", "exit 0"}})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, status, 0)

	_, err = command_status({command = {"mln-no-such-command"}})
	testing.expect(t, err != nil, "the command is not there")
}

@(test)
port__tools_common__curl_quote_escapes_quotes_and_backslashes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, curl_quote(`a "b" \c`, context.temp_allocator), `a \"b\" \\c`)
}
