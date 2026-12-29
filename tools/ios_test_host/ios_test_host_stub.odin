#+build !darwin, darwin:default
package mln_tools_ios_test_host

import "core:fmt"
import "core:os"

// Ends the process: only iOS runs the app.
@(private)
app_run :: proc() -> ! {
	fmt.eprintln("ios-test-host: only iOS runs it")
	os.exit(127)
}

when ODIN_OS != .Darwin {
	@(private)
	main :: proc() {
		app_run()
	}
}
