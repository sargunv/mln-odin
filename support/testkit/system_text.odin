package mln_support_testkit

// What the system says of a file that isn't there, and of one in a directory that
// isn't, as errors print it.
when ODIN_OS == .Windows {
	MISSING_FILE_TEXT :: "The system cannot find the file specified. (os error 2)"
	MISSING_DIRECTORY_TEXT :: "The system cannot find the path specified. (os error 3)"
} else {
	MISSING_FILE_TEXT :: "No such file or directory (os error 2)"
	MISSING_DIRECTORY_TEXT :: MISSING_FILE_TEXT
}
