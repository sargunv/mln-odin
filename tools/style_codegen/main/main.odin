// `style-codegen --spec <v8.json> --out <style> [--check]` writes (or with
// `--check` compares) the generated style code.
//
// `mise run gen` regenerates the checked-in files.
package mln_tools_style_codegen_main

import "core:flags"
import "core:fmt"
import "core:os"

import "mln:support"
import common "mln:tools/common"
import style_codegen "mln:tools/style_codegen"

@(private = "file")
Options :: struct {
	spec:  string `args:"required" usage:"The style spec, v8.json."`,
	out:   string `args:"required" usage:"The directory of the package mln_style."`,
	check: bool `usage:"Write nothing; list the outdated files and fail if there are any."`,
}

// Exits with status 0 once the files are written (or, with `--check`, when none
// is outdated), 1 when a file cannot be read or written, the spec is bad or a
// file is outdated, and 2 on a usage error.
//
// The process exits with its memory.
@(private)
main :: proc() {
	context.allocator = support.process_allocator()
	options: Options
	if err := flags.parse(&options, os.args[1:], .Unix); err != nil {
		flags.print_errors(Options, err, "style-codegen", .Unix)
		_, asked := err.(flags.Help_Request)
		os.exit(0 if asked else 2)
	}
	spec_text, spec_err := common.read_text(options.spec)
	if message, failed := spec_err.?; failed {
		fmt.eprintfln("%s: %s", options.spec, message)
		os.exit(1)
	}
	if options.check {
		stale, err := style_codegen.check(spec_text, options.out)
		if message, failed := err.?; failed {
			fmt.eprintln(message)
			os.exit(1)
		}
		for path in stale {
			fmt.eprintfln("* outdated: %s", support.path_join(options.out, path))
		}
		os.exit(0 if len(stale) == 0 else 1)
	}
	files, err := style_codegen.generate(spec_text)
	if message, failed := err.?; failed {
		fmt.eprintln(message)
		os.exit(1)
	}
	for file in files {
		path := support.path_join(options.out, file.path)
		if existing, existing_err := common.read_text(path); existing_err == nil && existing == file.content {
			fmt.eprintfln("* Skipping file '%s' because it is up-to-date", path)
			continue
		}
		if message, failed := common.make_parent_directory(path).?; failed {
			fmt.eprintln(message)
			os.exit(1)
		}
		write_err := os.write_entire_file(path, file.content, os.Permissions_Read_Write_All)
		if message, failed := common.path_error(path, write_err).?; failed {
			fmt.eprintln(message)
			os.exit(1)
		}
		fmt.eprintfln("* Updating outdated file '%s'", path)
	}
	os.exit(0)
}
