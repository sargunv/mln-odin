package mln_third_party_regex

// The error of parsing a pattern, and the text that every such error displays:
// the pattern with markers below the place where it is wrong.

import "core:fmt"
import "core:slice"
import "core:strings"

// An error of parsing a pattern; nil is no error.
//
// Both variants point at temp memory; keepers clone. Don't convert a nil
// `Ast_Error` or `Hir_Error` to a variant: the result isn't nil.
@(private)
Regex_Syntax_Error :: union {
	Regex_Syntax_Error_Parse,
	Regex_Syntax_Error_Translate,
}

// An error that occurred while translating concrete syntax into abstract
// syntax (AST).
@(private)
Regex_Syntax_Error_Parse :: distinct Ast_Error

// An error that occurred while translating abstract syntax into a high level
// intermediate representation (HIR).
@(private)
Regex_Syntax_Error_Translate :: distinct Hir_Error

// Writes the message that a user sees; nothing for nil.
@(private)
regex_syntax_error_format :: proc(b: ^strings.Builder, err: Regex_Syntax_Error) {
	switch x in err {
	case Regex_Syntax_Error_Parse:
		ast_error_format(b, Ast_Error(x))
	case Regex_Syntax_Error_Translate:
		hir_error_format(b, Hir_Error(x))
	}
}

@(private)
ast_error_format :: proc(b: ^strings.Builder, err: Ast_Error) {
	f := Formatter(Ast_Error_Kind) {
		pattern  = err.pattern,
		err      = &err.kind,
		span     = &err.span,
		aux_span = ast_error_auxiliary_span(err),
	}
	formatter_format(b, &f)
}

@(private)
hir_error_format :: proc(b: ^strings.Builder, err: Hir_Error) {
	f := Formatter(Hir_Error_Kind) {
		pattern = err.pattern,
		err     = &err.kind,
		span    = &err.span,
	}
	formatter_format(b, &f)
}

// A helper type for formatting nice error messages.
//
// This type is responsible for reporting regex parse errors in a nice human
// readable format. Most of its complexity is from interspersing notational
// markers pointing out the position where an error occurred.
//
// `E` is `Ast_Error_Kind` or `Hir_Error_Kind`.
@(private)
Formatter :: struct($E: typeid) {
	// The original regex pattern in which the error occurred.
	pattern:  string, // Borrowed: valid until the error's temp memory is freed.
	// The error kind.
	err:      ^E, // Borrowed: valid until the error's temp memory is freed.
	// The primary span of the error.
	span:     ^Ast_Span, // Borrowed: valid until the error's temp memory is freed.
	// An auxiliary span, or nil, in case the error needs to point to two
	// locations (e.g., when reporting a duplicate capture group name).
	aux_span: ^Ast_Span, // Borrowed: valid until the error's temp memory is freed.
}

// Writes the pattern, its markers and the message. Scratch memory comes from
// the temp allocator.
@(private)
formatter_format :: proc(b: ^strings.Builder, self: ^Formatter($E)) {
	spans := spans_from_formatter(self)
	strings.write_string(b, "regex parse error:\n")
	if strings.contains_rune(self.pattern, '\n') {
		divider := strings.repeat("~", 79, context.temp_allocator)

		fmt.sbprintf(b, "%s\n", divider)
		spans_notate(b, &spans)
		fmt.sbprintf(b, "%s\n", divider)
		// If we have error spans that cover multiple lines, then we just
		// note the line numbers.
		for span in spans.multi_line {
			fmt.sbprintf(
				b,
				"on line %d (column %d) through line %d (column %d)\n",
				span.start.line,
				span.start.column,
				span.end.line,
				span.end.column - 1,
			)
		}
	} else {
		spans_notate(b, &spans)
	}
	strings.write_string(b, "error: ")
	formatter_write_err(b, self)
}

// Writes the message of the error kind.
@(private = "file")
formatter_write_err :: proc(b: ^strings.Builder, self: ^Formatter($E)) {
	#assert(E == Ast_Error_Kind || E == Hir_Error_Kind)
	when E == Ast_Error_Kind {
		ast_error_kind_format(b, self.err)
	} else {
		hir_error_kind_format(b, self.err^)
	}
}

// This type represents an arbitrary number of error spans in a way that makes
// it convenient to notate the regex pattern. ("Notate" means "point out
// exactly where the error occurred in the regex pattern.")
//
// Technically, we can only ever have two spans given our current error
// structure. However, after toiling with a specific algorithm for handling
// two spans, it became obvious that an algorithm to handle an arbitrary
// number of spans was actually much simpler.
//
// Its lists live in the temp allocator.
@(private = "file")
Spans :: struct {
	// The original regex pattern string.
	pattern:           string, // Borrowed: valid until the formatter's error is freed.
	// The total width that should be used for line numbers. The width is
	// used for left padding the line numbers for alignment.
	//
	// A value of `0` means line numbers should not be displayed. That is,
	// the pattern is itself only one line.
	line_number_width: int,
	// All error spans that occur on a single line. This sequence always has
	// length equivalent to the number of lines in `pattern`, where the index
	// of the sequence represents a line number, starting at `0`. The spans
	// in each line are sorted in ascending order.
	by_line:           [][dynamic]Ast_Span, // Owned.
	// All error spans that occur over one or more lines. That is, the start
	// and end position of the span have different line numbers. The spans are
	// sorted in ascending order.
	multi_line:        [dynamic]Ast_Span, // Owned.
}

// Builds a sequence of spans from a formatter, in temp memory.
@(private = "file")
spans_from_formatter :: proc(fmter: ^Formatter($E)) -> Spans {
	line_count := str_lines_count(fmter.pattern)
	// If the pattern ends with a `\n` literal, then our line count is
	// off by one, since a span can occur immediately after the last `\n`,
	// which is consider to be an additional line.
	if strings.has_suffix(fmter.pattern, "\n") {
		line_count += 1
	}
	spans := Spans {
		pattern           = fmter.pattern,
		line_number_width = 0 if line_count <= 1 else len(fmt.tprintf("%d", line_count)),
		by_line           = make([][dynamic]Ast_Span, line_count, context.temp_allocator),
		multi_line        = make([dynamic]Ast_Span, context.temp_allocator),
	}
	for &line in spans.by_line {
		line = make([dynamic]Ast_Span, context.temp_allocator)
	}
	spans_add(&spans, fmter.span^)
	if fmter.aux_span != nil {
		spans_add(&spans, fmter.aux_span^)
	}
	return spans
}

// Add the given span to this sequence, putting it in the right place.
@(private = "file")
spans_add :: proc(self: ^Spans, span: Ast_Span) {
	span := span
	list := &self.multi_line
	if ast_span_is_one_line(&span) {
		i := span.start.line - 1 // because lines are 1-indexed
		// The spans of an error always lie within the pattern's lines.
		if i < 0 || i >= len(self.by_line) {
			return
		}
		list = &self.by_line[i]
	}
	// This is grossly inefficient since we sort after each add, but right
	// now, we only ever add two spans at most.
	append(list, span)
	slice.sort_by_cmp(list[:], ast_span_cmp)
}

// Writes the lines of the pattern, each followed by carets (`^`) pointing at
// its span locations. This only applies to spans that occur within a single
// line.
@(private = "file")
spans_notate :: proc(b: ^strings.Builder, self: ^Spans) {
	rest := self.pattern
	for i := 0;; i += 1 {
		line := str_lines_next(&rest) or_break
		if self.line_number_width > 0 {
			fmt.sbprintf(b, "%*d: ", self.line_number_width, i + 1)
		} else {
			strings.write_string(b, "    ")
		}
		strings.write_string(b, line)
		strings.write_byte(b, '\n')
		spans_notate_line(b, self, i)
	}
}

// Writes the line of `^` markers that goes below the line indexed at `i`
// (zero-based), padded to match its line number; nothing if there are no spans
// for it.
@(private = "file")
spans_notate_line :: proc(b: ^strings.Builder, self: ^Spans, i: int) {
	if i >= len(self.by_line) || len(self.by_line[i]) == 0 {
		return
	}
	for _ in 0 ..< spans_line_number_padding(self) {
		strings.write_byte(b, ' ')
	}
	pos := 0
	for span in self.by_line[i] {
		for _ in pos ..< (span.start.column - 1) {
			strings.write_byte(b, ' ')
			pos += 1
		}
		for _ in 0 ..< max(1, span.end.column - span.start.column) {
			strings.write_byte(b, '^')
			pos += 1
		}
	}
	strings.write_byte(b, '\n')
}

// Return the line number padding beginning at the start of each line of
// the pattern.
//
// If the pattern is only one line, then this returns a fixed padding
// for visual indentation.
@(private = "file")
spans_line_number_padding :: proc(self: ^Spans) -> int {
	return 4 if self.line_number_width == 0 else 2 + self.line_number_width
}

// The next line of `rest`, split at `\n` with one `\r` before it removed; a
// final line ending yields no empty line, and a `\r` at the very end stays.
@(private = "file")
str_lines_next :: proc(rest: ^string) -> (line: string, ok: bool) {
	if len(rest^) == 0 {
		return "", false
	}
	if i := strings.index_byte(rest^, '\n'); i >= 0 {
		line = rest[:i]
		rest^ = rest[i + 1:]
		line = strings.trim_suffix(line, "\r")
	} else {
		line = rest^
		rest^ = ""
	}
	return line, true
}

@(private = "file")
str_lines_count :: proc(s: string) -> int {
	rest := s
	count := 0
	for _ in str_lines_next(&rest) {
		count += 1
	}
	return count
}
