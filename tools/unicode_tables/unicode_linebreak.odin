package mln_tools_unicode_tables

// unicode-linebreak's tables (`third_party/unicode_linebreak`), as the crate's
// own generator, gen-tables, makes them: the Line_Break property of every code
// point from `LineBreak.txt`, in a code point trie, and the pair table: the
// rules of UAX #14 as a state machine. Each value in the table gives the next
// state and whether it's a forced or allowed break. To handle rules such as
//
//     B SP* ÷ A
//
// the extra state BSP is employed in the pair table friendly equivalent rules
//
//     (B | BSP) ÷ A, Treat (B | BSP) SP as if it were BSP, Treat BSP as if it were SP

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"

// The classes that the trie stores by their index here: the abbreviations that
// `LineBreak.txt` uses, and the names of the members of `Break_Class` in camel
// case.
@(private, rodata)
break_classes := [NUM_CLASSES][2]string {
	{"BK", "Mandatory"},
	{"CR", "CarriageReturn"},
	{"LF", "LineFeed"},
	{"CM", "CombiningMark"},
	{"NL", "NextLine"},
	{"SG", "Surrogate"},
	{"WJ", "WordJoiner"},
	{"ZW", "ZeroWidthSpace"},
	{"GL", "NonBreakingGlue"},
	{"SP", "Space"},
	{"ZWJ", "ZeroWidthJoiner"},
	{"B2", "BeforeAndAfter"},
	{"BA", "After"},
	{"BB", "Before"},
	{"HY", "Hyphen"},
	{"CB", "Contingent"},
	{"CL", "ClosePunctuation"},
	{"CP", "CloseParenthesis"},
	{"EX", "Exclamation"},
	{"IN", "Inseparable"},
	{"NS", "NonStarter"},
	{"OP", "OpenPunctuation"},
	{"QU", "Quotation"},
	{"IS", "InfixSeparator"},
	{"NU", "Numeric"},
	{"PO", "Postfix"},
	{"PR", "Prefix"},
	{"SY", "Symbol"},
	{"AI", "Ambiguous"},
	{"AL", "Alphabetic"},
	{"CJ", "ConditionalJapaneseStarter"},
	{"EB", "EmojiBase"},
	{"EM", "EmojiModifier"},
	{"H2", "HangulLvSyllable"},
	{"H3", "HangulLvtSyllable"},
	{"HL", "HebrewLetter"},
	{"ID", "Ideographic"},
	{"JL", "HangulLJamo"},
	{"JV", "HangulVJamo"},
	{"JT", "HangulTJamo"},
	{"RI", "RegionalIndicator"},
	{"SA", "ComplexContext"},
	{"XX", "Unknown"},
}

// The classes, in the order of break_classes, and the pair table's other states.
@(private = "file")
Break_State :: enum u8 {
	BK,
	CR,
	LF,
	CM,
	NL,
	SG,
	WJ,
	ZW,
	GL,
	SP,
	ZWJ,
	B2,
	BA,
	BB,
	HY,
	CB,
	CL,
	CP,
	EX,
	IN,
	NS,
	OP,
	QU,
	IS,
	NU,
	PO,
	PR,
	SY,
	AI,
	AL,
	CJ,
	EB,
	EM,
	H2,
	H3,
	HL,
	ID,
	JL,
	JV,
	JT,
	RI,
	SA,
	XX,
	// The end and the start of the text.
	EOT,
	SOT,
	// A class and the spaces after it.
	ZWSP,
	OPSP,
	QUSP,
	CLSP,
	CPSP,
	B2SP,
	// A Hebrew letter and the hyphen after it.
	HLHYBA,
	// Two regional indicators.
	RIRI,
}
#assert(len(Break_State) == NUM_STATES)

@(private)
NUM_CLASSES :: 43
// The number of classes plus the eot state.
@(private)
NUM_CLASSES_EOT :: NUM_CLASSES + 1
@(private)
NUM_STATES :: NUM_CLASSES + 10
#assert(NUM_STATES <= 0x3F) // too many states

// The first code point past the Basic Multilingual Plane (BMP). The package
// that reads the tables has the same layout constants as follow here.
@(private)
BMP_LIMIT :: 0x10000
// Shift size for getting index-3 table offset.
@(private)
SHIFT_3 :: 4
// Shift size for getting index-2 table offset.
@(private)
SHIFT_2 :: 5 + SHIFT_3
// Shift size for getting index-1 table offset.
@(private)
SHIFT_1 :: 5 + SHIFT_2
// Shift size for getting BMP block start.
@(private)
BMP_SHIFT :: 6
@(private)
INDEX_2_BLOCK_LENGTH :: 1 << (SHIFT_1 - SHIFT_2)
@(private)
INDEX_3_BLOCK_LENGTH :: 1 << (SHIFT_2 - SHIFT_3)
@(private)
SMALL_DATA_BLOCK_LENGTH :: 1 << SHIFT_3
@(private)
BMP_DATA_BLOCK_LENGTH :: 1 << BMP_SHIFT
@(private)
ALLOWED_BREAK_BIT :: 0x80
@(private)
MANDATORY_BREAK_BIT :: 0x40

@(private = "file")
UNICODE_LIMIT :: 0x110000
@(private = "file")
ASCII_LIMIT :: 0x80
@(private = "file")
SMALL_DATA_BLOCKS_PER_BMP_BLOCK :: 1 << (BMP_SHIFT - SHIFT_3)
// Number of code points per index-2 table entry.
@(private = "file")
CP_PER_INDEX_2_ENTRY :: 1 << SHIFT_2

// What the generated file holds.
@(private)
Linebreak_Tables :: struct {
	// `BREAK_PROP_TRIE_HIGH_START`, `break_prop_trie_index` and `_data`.
	trie:       Cp_Trie,
	// `pair_table`.
	pair_table: Pair_Table,
}

@(private)
Pair_Table :: [NUM_STATES][NUM_CLASSES_EOT]u8

// The text of `third_party/unicode_linebreak/tables_generated.odin`, from the
// text of `LineBreak.txt`. Returns memory from `context.allocator`; error text
// is in temp memory.
unicode_linebreak_tables :: proc(line_break: string) -> (out: string, err: Maybe(string)) {
	version := ucd_version(line_break, "LineBreak", UNICODE_LINEBREAK_VERSION, "unicode-linebreak's") or_return
	tables := linebreak_tables_build(line_break) or_return
	return linebreak_tables_write(&tables, version), nil
}

@(private)
linebreak_tables_build :: proc(line_break: string) -> (tables: Linebreak_Tables, err: Maybe(string)) {
	tables.pair_table = pair_table_make()
	builder := linebreak_trie_builder(line_break) or_return
	tables.trie = cp_trie_builder_build(&builder) or_return
	return tables, nil
}

// The trie builder holding the Line_Break property of each code point, before
// compaction.
@(private)
linebreak_trie_builder :: proc(line_break: string) -> (builder: Cp_Trie_Builder, err: Maybe(string)) {
	ID :: u8(Break_State.ID)
	// All code points, assigned and unassigned, that are not listed explicitly
	// are given the value "XX".
	builder = cp_trie_builder_make(u8(Break_State.XX))
	// The unassigned code points in the following blocks default to "ID".
	cp_trie_builder_set_range(&builder, 0x3400, 0x4DBF + 1, ID) or_return
	cp_trie_builder_set_range(&builder, 0x4E00, 0x9FFF + 1, ID) or_return
	cp_trie_builder_set_range(&builder, 0xF900, 0xFAFF + 1, ID) or_return
	// All undesignated code points in Planes 2 and 3, whether inside or outside
	// of allocated blocks, default to "ID".
	cp_trie_builder_set_range(&builder, 0x20000, 0x2FFFD + 1, ID) or_return
	cp_trie_builder_set_range(&builder, 0x30000, 0x3FFFD + 1, ID) or_return
	// All unassigned code points in the following Plane 1 range, whether inside
	// or outside of allocated blocks, also default to "ID".
	cp_trie_builder_set_range(&builder, 0x1F000, 0x1FAFF + 1, ID) or_return
	cp_trie_builder_set_range(&builder, 0x1FC00, 0x1FFFD + 1, ID) or_return
	// The unassigned code points in the following block default to "PR".
	cp_trie_builder_set_range(&builder, 0x20A0, 0x20CF + 1, u8(Break_State.PR)) or_return

	rest := line_break
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "#") || line == "" {
			continue
		}
		start, end, class := line_break_row(line) or_return
		cp_trie_builder_set_range(&builder, start, end + 1, class) or_return
	}
	return builder, nil
}

// A `LineBreak.txt` row: `<start>[..<end>];<class>`, with code points of at
// least 4 hex digits and a class of 2 or 3 word characters. The rest of the
// line is ignored.
@(private)
line_break_row :: proc(line: string) -> (start, end: u32, class: u8, err: Maybe(string)) {
	malformed :: proc(line: string) -> string {
		b := strings.builder_make(context.temp_allocator)
		write_debug_str(&b, line)
		strings.write_string(&b, " isn't a LineBreak.txt row")
		return strings.to_string(b)
	}
	hex_run :: proc(s: string) -> int {
		n := 0
		for n < len(s) && (s[n] >= '0' && s[n] <= '9' || s[n] >= 'a' && s[n] <= 'f' || s[n] >= 'A' && s[n] <= 'F') {
			n += 1
		}
		return n
	}
	rest := line
	n := hex_run(rest)
	if n < 4 {
		return 0, 0, 0, malformed(line)
	}
	start = code_point(rest[:n]) or_return
	end = start
	rest = rest[n:]
	if strings.has_prefix(rest, "..") {
		n = hex_run(rest[2:])
		if n < 4 {
			return 0, 0, 0, malformed(line)
		}
		end = code_point(rest[2:][:n]) or_return
		rest = rest[2 + n:]
	}
	if !strings.has_prefix(rest, ";") {
		return 0, 0, 0, malformed(line)
	}
	rest = rest[1:]
	n = 0
	for n < len(rest) &&
	    n < 3 &&
	    (rest[n] == '_' ||
			    rest[n] >= '0' && rest[n] <= '9' ||
			    rest[n] >= 'a' && rest[n] <= 'z' ||
			    rest[n] >= 'A' && rest[n] <= 'Z') {
		n += 1
	}
	if n < 2 {
		return 0, 0, 0, malformed(line)
	}
	name := rest[:n]
	for c, i in break_classes {
		if c[0] == name {
			return start, end, u8(i), nil
		}
	}
	b := strings.builder_make(context.temp_allocator)
	write_debug_str(&b, name)
	strings.write_string(&b, " isn't a line break class")
	return 0, 0, 0, strings.to_string(b)
}

// A pattern of classes or states in a rule. A rule without the pattern, or
// `ALL`, means every index the pattern's place allows: every state as the
// first of a pair, every class and eot as the second.
@(private = "file")
Pattern :: struct {
	kind:   enum {
		All,
		// `X`, `(X | Y)`.
		Some,
		// `[^X Y]`.
		All_But,
	},
	states: []Break_State,
}

@(private = "file")
Rule_Kind :: enum {
	// `A '÷' B`.
	Allowed,
	// `A '!' B`.
	Mandatory,
	// `A '×' B`.
	Prohibited,
	// `Treat X B* as if it were X where X = A`.
	Treat_X,
	// `Treat A B as if it were C`.
	Treat_Pair,
	// `Treat A as if it were C`.
	Treat,
}

@(private = "file")
Rule :: struct {
	kind:          Rule_Kind,
	first, second: Pattern,
	class:         Break_State,
}

@(private = "file")
ALL :: Pattern {
	kind = .All,
}

@(private = "file")
some :: proc(states: ..Break_State) -> Pattern {
	return {kind = .Some, states = slice.clone(states)}
}

@(private = "file")
all_but :: proc(states: ..Break_State) -> Pattern {
	return {kind = .All_But, states = slice.clone(states)}
}

// The indices `p` stands for where its place allows `0 ..< limit`, in
// increasing order (`Some` in its own order), in temp memory.
@(private = "file")
pattern_indices :: proc(p: Pattern, limit: int) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	switch p.kind {
	case .Some:
		for state in p.states {
			append(&out, int(state))
		}
	case .All, .All_But:
		for i in 0 ..< limit {
			if p.kind == .All_But && slice.contains(p.states, Break_State(i)) {
				continue
			}
			append(&out, i)
		}
	}
	return out[:]
}

// The non-tailorable and tailorable rules of UAX #14 (Unicode 15.0) as the pair
// table encodes them, in the order of gen-tables.
@(private = "file")
pair_table_rules :: proc() -> []Rule {
	rules := make([dynamic]Rule)
	op :: proc(rules: ^[dynamic]Rule, first: Pattern, kind: Rule_Kind, second: Pattern) {
		append(rules, Rule{kind = kind, first = first, second = second})
	}
	treat :: proc(rules: ^[dynamic]Rule, first: Pattern, class: Break_State) {
		append(rules, Rule{kind = .Treat, first = first, class = class})
	}
	treat_pair :: proc(rules: ^[dynamic]Rule, first, second: Pattern, class: Break_State) {
		append(rules, Rule{kind = .Treat_Pair, first = first, second = second, class = class})
	}
	r := &rules
	// Non-tailorable Line Breaking Rules
	// LB1 Assign a line breaking class to each code point of the input. Resolve
	// AI, CB, CJ, SA, SG, and XX into other line breaking classes depending on
	// criteria outside the scope of this algorithm.
	treat(r, some(.AI, .SG, .XX, .SA), .AL)
	treat(r, some(.CJ), .NS)
	// Start and end of text:
	op(r, some(.SOT), .Prohibited, ALL) // LB2 Never break at the start of text.
	op(r, ALL, .Mandatory, some(.EOT)) // LB3 Always break at the end of text.
	// Mandatory breaks:
	op(r, some(.BK), .Mandatory, ALL) // LB4 Always break after hard line breaks.
	// LB5 Treat CR followed by LF, as well as CR, LF, and NL as hard line breaks.
	op(r, some(.CR), .Prohibited, some(.LF))
	op(r, some(.CR), .Mandatory, ALL)
	op(r, some(.LF), .Mandatory, ALL)
	op(r, some(.NL), .Mandatory, ALL)
	op(r, ALL, .Prohibited, some(.BK, .CR, .LF, .NL)) // LB6 Do not break before hard line breaks.
	// Explicit breaks and non-breaks:
	// LB7 Do not break before spaces or zero width space.
	op(r, ALL, .Prohibited, some(.SP))
	op(r, ALL, .Prohibited, some(.ZW))
	// LB8 Break before any character following a zero-width space, even if one
	// or more spaces intervene.
	op(r, some(.ZW, .ZWSP), .Allowed, ALL)
	treat_pair(r, some(.ZW, .ZWSP), some(.SP), .ZWSP)
	treat(r, some(.ZWSP), .SP)
	// ZWJ '×', // XXX Handled explicitly // LB8a Do not break after a zero width joiner.
	// Combining marks:
	// LB9 Do not break a combining character sequence; treat it as if it has the
	// line breaking class of the base character in all of the following rules.
	// Treat ZWJ as if it were CM.
	append(
		r,
		Rule {
			kind = .Treat_X,
			first = all_but(.BK, .CR, .LF, .NL, .SP, .ZW, .SOT, .EOT, .ZWSP, .OPSP, .QUSP, .CLSP, .CPSP, .B2SP),
			second = some(.CM, .ZWJ),
		},
	)
	treat(r, some(.CM, .ZWJ), .AL) // LB10 Treat any remaining combining mark or ZWJ as AL.
	// Word joiner:
	// LB11 Do not break before or after Word joiner and related characters.
	op(r, ALL, .Prohibited, some(.WJ))
	op(r, some(.WJ), .Prohibited, ALL)
	// Non-breaking characters:
	op(r, some(.GL), .Prohibited, ALL) // LB12 Do not break after NBSP and related characters.

	// Tailorable Line Breaking Rules
	// LB12a Do not break before NBSP and related characters, except after spaces
	// and hyphens.
	op(r, all_but(.SP, .BA, .HY, .SOT, .EOT, .ZWSP, .OPSP, .QUSP, .CLSP, .CPSP, .B2SP), .Prohibited, some(.GL))
	// LB13 Do not break before ‘]’ or ‘!’ or ‘;’ or ‘/’, even after spaces.
	op(r, ALL, .Prohibited, some(.CL))
	op(r, ALL, .Prohibited, some(.CP))
	op(r, ALL, .Prohibited, some(.EX))
	op(r, ALL, .Prohibited, some(.IS))
	op(r, ALL, .Prohibited, some(.SY))
	// LB14 Do not break after ‘[’, even after spaces. (gen-tables' third rule
	// here treats ZWSP, not OPSP, as SP; the tables keep it.)
	op(r, some(.OP, .OPSP), .Prohibited, ALL)
	treat_pair(r, some(.OP, .OPSP), some(.SP), .OPSP)
	treat(r, some(.ZWSP), .SP)
	// LB15 Do not break within ‘”[’, even with intervening spaces.
	op(r, some(.QU, .QUSP), .Prohibited, some(.OP))
	treat_pair(r, some(.QU, .QUSP), some(.SP), .QUSP)
	treat(r, some(.QUSP), .SP)
	// LB16 Do not break between closing punctuation and a nonstarter (lb=NS),
	// even with intervening spaces.
	op(r, some(.CL, .CLSP, .CP, .CPSP), .Prohibited, some(.NS))
	treat_pair(r, some(.CL, .CLSP), some(.SP), .CLSP)
	treat(r, some(.CLSP), .SP)
	treat_pair(r, some(.CP, .CPSP), some(.SP), .CPSP)
	treat(r, some(.CPSP), .SP)
	// LB17 Do not break within ‘——’, even with intervening spaces.
	op(r, some(.B2, .B2SP), .Prohibited, some(.B2))
	treat_pair(r, some(.B2, .B2SP), some(.SP), .B2SP)
	treat(r, some(.B2SP), .SP)
	// Spaces:
	op(r, some(.SP), .Allowed, ALL) // LB18 Break after spaces.
	// Special case rules:
	// LB19 Do not break before or after quotation marks, such as ‘”’.
	op(r, ALL, .Prohibited, some(.QU))
	op(r, some(.QU), .Prohibited, ALL)
	// LB20 Break before and after unresolved CB.
	op(r, ALL, .Allowed, some(.CB))
	op(r, some(.CB), .Allowed, ALL)
	// LB21 Do not break before hyphen-minus, other hyphens, fixed-width spaces,
	// small kana, and other non-starters, or after acute accents.
	op(r, ALL, .Prohibited, some(.BA))
	op(r, ALL, .Prohibited, some(.HY))
	op(r, ALL, .Prohibited, some(.NS))
	op(r, some(.BB), .Prohibited, ALL)
	// LB21a Don't break after Hebrew + Hyphen. // XXX Use a single state,
	// HLHYBA, for HLHY and HLBA
	op(r, some(.HLHYBA), .Prohibited, ALL)
	treat_pair(r, some(.HL), some(.HY, .BA), .HLHYBA)
	treat(r, some(.HLHYBA), .HY)
	op(r, some(.SY), .Prohibited, some(.HL)) // LB21b Don’t break between Solidus and Hebrew letters.
	op(r, ALL, .Prohibited, some(.IN)) // LB22 Do not break before ellipses.
	// Numbers:
	// LB23 Do not break between digits and letters.
	op(r, some(.AL, .HL), .Prohibited, some(.NU))
	op(r, some(.NU), .Prohibited, some(.AL, .HL))
	// LB23a Do not break between numeric prefixes and ideographs, or between
	// ideographs and numeric postfixes.
	op(r, some(.PR), .Prohibited, some(.ID, .EB, .EM))
	op(r, some(.ID, .EB, .EM), .Prohibited, some(.PO))
	// LB24 Do not break between numeric prefix/postfix and letters, or between
	// letters and prefix/postfix.
	op(r, some(.PR, .PO), .Prohibited, some(.AL, .HL))
	op(r, some(.AL, .HL), .Prohibited, some(.PR, .PO))
	// LB25 Do not break between the following pairs of classes relevant to
	// numbers:
	op(r, some(.CL), .Prohibited, some(.PO))
	op(r, some(.CP), .Prohibited, some(.PO))
	op(r, some(.CL), .Prohibited, some(.PR))
	op(r, some(.CP), .Prohibited, some(.PR))
	op(r, some(.NU), .Prohibited, some(.PO))
	op(r, some(.NU), .Prohibited, some(.PR))
	op(r, some(.PO), .Prohibited, some(.OP))
	op(r, some(.PO), .Prohibited, some(.NU))
	op(r, some(.PR), .Prohibited, some(.OP))
	op(r, some(.PR), .Prohibited, some(.NU))
	op(r, some(.HY), .Prohibited, some(.NU))
	op(r, some(.IS), .Prohibited, some(.NU))
	op(r, some(.NU), .Prohibited, some(.NU))
	op(r, some(.SY), .Prohibited, some(.NU))
	// Korean syllable blocks
	// LB26 Do not break a Korean syllable.
	op(r, some(.JL), .Prohibited, some(.JL, .JV, .H2, .H3))
	op(r, some(.JV, .H2), .Prohibited, some(.JV, .JT))
	op(r, some(.JT, .H3), .Prohibited, some(.JT))
	// LB27 Treat a Korean Syllable Block the same as ID.
	op(r, some(.JL, .JV, .JT, .H2, .H3), .Prohibited, some(.PO))
	op(r, some(.PR), .Prohibited, some(.JL, .JV, .JT, .H2, .H3))
	// Finally, join alphabetic letters into words and break everything else.
	op(r, some(.AL, .HL), .Prohibited, some(.AL, .HL)) // LB28 Do not break between alphabetics (“at”).
	// LB29 Do not break between numeric punctuation and alphabetics (“e.g.”).
	op(r, some(.IS), .Prohibited, some(.AL, .HL))
	// LB30 Do not break between letters, numbers, or ordinary symbols and
	// opening or closing parentheses.
	op(r, some(.AL, .HL, .NU), .Prohibited, some(.OP))
	op(r, some(.CP), .Prohibited, some(.AL, .HL, .NU))
	// LB30a Break between two regional indicator symbols if and only if there
	// are an even number of regional indicators preceding the position of the
	// break.
	op(r, some(.RI), .Prohibited, some(.RI))
	treat_pair(r, some(.RI), some(.RI), .RIRI)
	treat(r, some(.RIRI), .RI)
	op(r, some(.EB), .Prohibited, some(.EM)) // LB30b Do not break between an emoji base and an emoji modifier.
	// LB31 Break everywhere else.
	op(r, ALL, .Allowed, ALL)
	op(r, ALL, .Allowed, ALL)
	return rules[:]
}

// The pair table that the rules give. They apply from the last to the first, so
// that an earlier rule overrides a later one.
@(private)
pair_table_make :: proc() -> (table: Pair_Table) {
	for &row in table {
		for &x, i in row {
			x = u8(i)
		}
	}
	rules := pair_table_rules()
	#reverse for rule in rules {
		class := int(rule.class)
		switch rule.kind {
		case .Allowed, .Mandatory, .Prohibited:
			for i in pattern_indices(rule.first, NUM_STATES) {
				for j in pattern_indices(rule.second, NUM_CLASSES_EOT) {
					cell := &table[i][j]
					#partial switch rule.kind {
					case .Mandatory:
						cell^ |= ALLOWED_BREAK_BIT | MANDATORY_BREAK_BIT
					case .Allowed:
						cell^ |= ALLOWED_BREAK_BIT
					case .Prohibited:
						cell^ &~= ALLOWED_BREAK_BIT | MANDATORY_BREAK_BIT
					}
				}
			}
		case .Treat_X:
			for i in pattern_indices(rule.first, NUM_STATES) {
				for j in pattern_indices(rule.second, NUM_CLASSES_EOT) {
					table[i][j] = u8(i)
				}
			}
		case .Treat_Pair:
			for i in pattern_indices(rule.first, NUM_STATES) {
				for j in pattern_indices(rule.second, NUM_CLASSES_EOT) {
					table[i][j] = u8(class)
				}
			}
		case .Treat:
			indices := pattern_indices(rule.first, NUM_STATES)
			for j in indices {
				if j >= NUM_CLASSES_EOT {
					continue
				}
				for &row in table {
					row[j] = row[class]
				}
			}
			for i in indices {
				table[i] = table[class]
			}
		}
	}
	return table
}

// An index-3 entry of the trie: a small block of one value, or one stored in
// `data`.
@(private)
Index :: union #no_nil {
	Index_All_Same,
	Index_Mixed,
}

@(private)
Index_All_Same :: struct {
	value: u8,
}

@(private)
Index_Mixed :: struct {
	data_block: u32,
}

// Builds a code point trie of classes, as ICU's [Code Point
// Tries](https://icu.unicode.org/design/struct/utrie).
@(private)
Cp_Trie_Builder :: struct {
	// Index-3 table.
	index:         [dynamic]Index,
	data:          [dynamic]u8,
	initial_value: u8,
}

// A built trie.
@(private)
Cp_Trie :: struct {
	high_start: u32,
	index:      [dynamic]u16,
	data:       [dynamic]u8,
}

@(private)
cp_trie_builder_make :: proc(initial_value: u8) -> Cp_Trie_Builder {
	return {
		index = make([dynamic]Index, 0, UNICODE_LIMIT >> SHIFT_3),
		data = make([dynamic]u8),
		initial_value = initial_value,
	}
}

// Truncates the index to `n` entries, or extends it with blocks of the initial
// value.
@(private = "file")
index_resize :: proc(b: ^Cp_Trie_Builder, n: int) {
	old := len(b.index)
	resize(&b.index, n)
	for i in old ..< n {
		b.index[i] = Index_All_Same{b.initial_value}
	}
}

// Sets `[start, end)` to `value`.
@(private)
cp_trie_builder_set_range :: proc(b: ^Cp_Trie_Builder, start, end: u32, value: u8) -> (err: Maybe(string)) {
	start := start
	if start >= end {
		return // Empty range
	}
	// gen-tables compares `end` with the number of index entries, not of code
	// points, and resizes (which may shrink the index) whenever `end` exceeds
	// it; the tables depend on it.
	if int(end) > len(b.index) {
		// Round up to CP_PER_INDEX_2_ENTRY boundary to simplify compaction
		c := (end + CP_PER_INDEX_2_ENTRY - 1) & ~u32(CP_PER_INDEX_2_ENTRY - 1)
		index_resize(b, int(c >> SHIFT_3))
	}

	// Set partial block at [start, next block boundary)
	block_start := start & ~u32(SMALL_DATA_BLOCK_LENGTH - 1)
	if start > block_start {
		block := int(cp_trie_builder_data_block(b, start) or_return)
		from := block + int(start & (SMALL_DATA_BLOCK_LENGTH - 1))
		if end < block_start + SMALL_DATA_BLOCK_LENGTH {
			slice.fill(b.data[from:][:(end - start) & (SMALL_DATA_BLOCK_LENGTH - 1)], value)
			return
		}
		slice.fill(b.data[from:block + SMALL_DATA_BLOCK_LENGTH], value)
		start = block_start + SMALL_DATA_BLOCK_LENGTH
	}

	// Fill all full blocks
	for start < (end & ~u32(SMALL_DATA_BLOCK_LENGTH - 1)) {
		switch &x in b.index[start >> SHIFT_3] {
		case Index_All_Same:
			x.value = value
		case Index_Mixed:
			slice.fill(b.data[x.data_block:][:SMALL_DATA_BLOCK_LENGTH], value)
		}
		start += SMALL_DATA_BLOCK_LENGTH
	}

	// Set partial block at [last block boundary..end)
	rest := end & (SMALL_DATA_BLOCK_LENGTH - 1)
	if rest > 0 {
		block := cp_trie_builder_data_block(b, start) or_return
		slice.fill(b.data[block:][:rest], value)
	}
	return
}

// The data block of the small block that holds `c`, which it allocates (as
// mixed) if the block is uniform.
@(private = "file")
cp_trie_builder_data_block :: proc(b: ^Cp_Trie_Builder, c_: u32) -> (block: u32, err: Maybe(string)) {
	i := int(c_ >> SHIFT_3)
	if x, ok := b.index[i].(Index_Mixed); ok {
		return x.data_block, nil // Already allocated
	}

	// gen-tables tests `i < BMP_LIMIT << SHIFT_3` (not `>>`), which every
	// index meets: each allocation is a BMP-sized block, for the small blocks
	// of its aligned group. The tables depend on it.
	block_len, first_small_block, small_blocks: int
	if i < BMP_LIMIT << SHIFT_3 {
		first_small_block = i & ~int(SMALL_DATA_BLOCKS_PER_BMP_BLOCK - 1)
		block_len = BMP_DATA_BLOCK_LENGTH
		small_blocks = SMALL_DATA_BLOCKS_PER_BMP_BLOCK
	} else {
		first_small_block = i
		block_len = SMALL_DATA_BLOCK_LENGTH
		small_blocks = 1
	}
	// Allocate a new data block
	new_block := u32(len(b.data))
	for _ in 0 ..< block_len {
		append(&b.data, b.initial_value)
	}
	for k in 0 ..< small_blocks {
		j := first_small_block + k
		prev, ok := b.index[j].(Index_All_Same)
		if !ok {
			return 0, fmt.tprintf("the small block at U+%04X is mixed, but its group's first isn't", j << SHIFT_3)
		}
		small := new_block + u32(k) * SMALL_DATA_BLOCK_LENGTH
		slice.fill(b.data[small:][:SMALL_DATA_BLOCK_LENGTH], prev.value)
		b.index[j] = Index_Mixed{small}
	}
	return new_block + SMALL_DATA_BLOCK_LENGTH * u32(i - first_small_block), nil
}

@(private)
cp_trie_builder_get :: proc(b: ^Cp_Trie_Builder, c_: u32) -> u8 {
	switch x in b.index[c_ >> SHIFT_3] {
	case Index_All_Same:
		return x.value
	case Index_Mixed:
		return b.data[x.data_block + (c_ & (SMALL_DATA_BLOCK_LENGTH - 1))]
	}
	return 0
}

// Compacts the data by
//
// * removing blocks identical to earlier ones
// * overlapping each block as much as possible with the previously written one
@(private = "file")
cp_trie_builder_compact_data :: proc(b: ^Cp_Trie_Builder) -> (err: Maybe(string)) {
	new_data := make([dynamic]u8, 0, len(b.data))
	// Always store ASCII data linearly at start
	for c in 0 ..< u32(ASCII_LIMIT) {
		append(&new_data, cp_trie_builder_get(b, c))
	}
	for k in 0 ..< (ASCII_LIMIT >> SHIFT_3) / SMALL_DATA_BLOCKS_PER_BMP_BLOCK {
		b.index[k * SMALL_DATA_BLOCKS_PER_BMP_BLOCK] = Index_Mixed{u32(BMP_DATA_BLOCK_LENGTH * k)}
	}

	block_len := BMP_DATA_BLOCK_LENGTH
	uniform_blocks := make(map[u8]int)
	block_index := block_index_make(u8, block_len)
	inc := SMALL_DATA_BLOCKS_PER_BMP_BLOCK
	i := ASCII_LIMIT >> SHIFT_3
	for i < len(b.index) {
		if i == BMP_LIMIT >> SHIFT_3 {
			block_len = SMALL_DATA_BLOCK_LENGTH
			inc = 1
			block_index_clear(&block_index, block_len)
			block_index_extend(&block_index, new_data[:])
		}

		old_index := b.index[i]
		switch x in b.index[i] {
		case Index_All_Same:
			// Check if all of fast-range data block's blocks have all same or
			// turn into mixed
			for j in i + 1 ..< i + inc {
				y, ok := b.index[j].(Index_All_Same)
				if !ok || y.value != x.value {
					// Turn into mixed block
					old_index = Index_Mixed{cp_trie_builder_data_block(b, u32(i) << SHIFT_3) or_return}
					break
				}
			}
		case Index_Mixed:
			// Check if really mixed
			block := b.data[x.data_block:][:block_len]
			if slice.all_of(block, block[0]) {
				old_index = Index_All_Same{block[0]}
			}
		}

		new_index: u32
		switch x in old_index {
		case Index_All_Same:
			// Is there another uniform block with the same value?
			if j, found := uniform_blocks[x.value]; found {
				mixed, ok := b.index[j].(Index_Mixed)
				if !ok {
					return fmt.tprintf("the uniform block at index %d isn't compacted", j)
				}
				new_index = mixed.data_block
			} else {
				uniform_blocks[x.value] = i
				block := make([]u8, block_len, context.temp_allocator)
				slice.fill(block, x.value)
				if n, found_block := block_index_find_block(&block_index, new_data[:], block); found_block {
					new_index = n
				} else {
					overlap := 0
					for overlap < block_len - 1 &&
					    overlap < len(new_data) &&
					    new_data[len(new_data) - 1 - overlap] == x.value {
						overlap += 1
					}
					new_index = u32(len(new_data) - overlap)
					for _ in 0 ..< block_len - overlap {
						append(&new_data, x.value)
					}
					block_index_extend(&block_index, new_data[:])
				}
			}
		case Index_Mixed:
			block := b.data[x.data_block:][:block_len]
			if n, found := block_index_find_block(&block_index, new_data[:], block); found {
				new_index = n
			} else {
				overlap := overlap(new_data[:], block)
				new_index = u32(len(new_data) - overlap)
				append(&new_data, ..block[overlap:])
				block_index_extend(&block_index, new_data[:])
			}
		}
		b.index[i] = Index_Mixed{new_index}
		i += inc
	}

	delete(b.data)
	b.data = new_data
	return
}

@(private = "file")
cp_trie_builder_compact_index :: proc(b: ^Cp_Trie_Builder) -> (index16: [dynamic]u16, err: Maybe(string)) {
	fast_index_len := BMP_LIMIT >> BMP_SHIFT
	index2_capacity := (len(b.index) - (BMP_LIMIT >> SHIFT_3)) >> (SHIFT_2 - SHIFT_3)
	index1_len := (index2_capacity + INDEX_2_BLOCK_LENGTH - 1) >> (SHIFT_1 - SHIFT_2)
	index1_end := fast_index_len + index1_len
	index16 = make([dynamic]u16, 0, index1_end + index2_capacity)
	block_index := block_index_make(u16, INDEX_3_BLOCK_LENGTH)

	fast_index := b.index[:BMP_LIMIT >> SHIFT_3]
	small_index := b.index[BMP_LIMIT >> SHIFT_3:]
	// Condense fast index table
	for k := 0; k < len(fast_index); k += SMALL_DATA_BLOCKS_PER_BMP_BLOCK {
		mixed, ok := fast_index[k].(Index_Mixed)
		if !ok {
			return index16, fmt.tprintf("the BMP block at U+%04X isn't compacted", k << SHIFT_3)
		}
		append(&index16, u16(mixed.data_block))
	}
	assert(len(index16) == fast_index_len)
	block_index_extend(&block_index, index16[:])

	for _ in 0 ..< index1_len {
		append(&index16, 0) // Reserve space for index-1 table
	}
	block_index_skip(&block_index, index1_len)

	// Compact the index-3 table and write uncompacted index-2 table
	index2 := make([dynamic]u16)
	block := make([]u16, INDEX_3_BLOCK_LENGTH)
	for start := 0; start + INDEX_3_BLOCK_LENGTH <= len(small_index); start += INDEX_3_BLOCK_LENGTH {
		ored: u32
		for x, k in small_index[start:][:INDEX_3_BLOCK_LENGTH] {
			mixed, ok := x.(Index_Mixed)
			if !ok {
				return index16, fmt.tprintf(
					"the block at U+%04X isn't compacted",
					(BMP_LIMIT >> SHIFT_3 + start + k) << SHIFT_3,
				)
			}
			ored |= mixed.data_block
			block[k] = u16(mixed.data_block)
		}
		if ored > 0xffff {
			return index16, "an index-3 block has data indices that exceed 16 bits"
		}
		if n, found := block_index_find_block(&block_index, index16[:], block); found {
			append(&index2, u16(n))
		} else {
			overlap := overlap(index16[index1_end:], block)
			i3 := u16(len(index16) - overlap)
			append(&index16, ..block[overlap:])
			block_index_extend(&block_index, index16[:])
			append(&index2, i3)
		}
	}

	// Compact the index-2 table and write the index-1 table
	#assert(INDEX_2_BLOCK_LENGTH == INDEX_3_BLOCK_LENGTH) // cannot reuse block index
	for i := 0; i * INDEX_2_BLOCK_LENGTH < len(index2); i += 1 {
		chunk := index2[i * INDEX_2_BLOCK_LENGTH:][:min(INDEX_2_BLOCK_LENGTH, len(index2) - i * INDEX_2_BLOCK_LENGTH)]
		i2: u16
		if n, found := block_index_find_block(&block_index, index16[:], chunk); found {
			i2 = u16(n)
		} else {
			overlap := overlap(index16[index1_end:], chunk)
			i2 = u16(len(index16) - overlap)
			append(&index16, ..chunk[overlap:])
			block_index_extend(&block_index, index16[:])
		}
		index16[fast_index_len + i] = i2
	}
	return index16, nil
}

@(private)
cp_trie_builder_build :: proc(b: ^Cp_Trie_Builder) -> (trie: Cp_Trie, err: Maybe(string)) {
	if len(b.index) < BMP_LIMIT >> SHIFT_3 {
		index_resize(b, BMP_LIMIT >> SHIFT_3)
	}
	cp_trie_builder_compact_data(b) or_return
	// The index past the last entry that differs from the last one, when the
	// last is a block of the initial value; else the index's end.
	end := len(b.index)
	if last, ok := b.index[len(b.index) - 1].(Index_Mixed); ok {
		block := b.data[last.data_block:][:SMALL_DATA_BLOCK_LENGTH]
		if slice.all_of(block, b.initial_value) {
			end = -1
			#reverse for x, k in b.index {
				if x != b.index[len(b.index) - 1] {
					end = k + 1
					break
				}
			}
			if end < 0 {
				return trie, "every index entry is the last one"
			}
		}
	}
	c := ((u32(end) << SHIFT_3) + CP_PER_INDEX_2_ENTRY - 1) & ~u32(CP_PER_INDEX_2_ENTRY - 1)
	trie.high_start = max(c, BMP_LIMIT)
	if int(trie.high_start >> SHIFT_3) < len(b.index) {
		resize(&b.index, int(trie.high_start >> SHIFT_3))
	}
	trie.index = cp_trie_builder_compact_index(b) or_return
	trie.data = b.data
	return trie, nil
}

// The class of `c_` in `trie`, read as `third_party/unicode_linebreak` reads
// the generated tables.
@(private)
cp_trie_get :: proc(trie: ^Cp_Trie, c_: u32) -> u8 {
	BMP_INDEX_LENGTH :: BMP_LIMIT >> BMP_SHIFT
	OMITTED_BMP_INDEX_1_LENGTH :: BMP_LIMIT >> SHIFT_1
	if c_ < BMP_LIMIT {
		data_block := trie.index[c_ >> BMP_SHIFT]
		return trie.data[data_block + u16(c_ & (BMP_DATA_BLOCK_LENGTH - 1))]
	}
	if c_ >= trie.high_start {
		return u8(Break_State.XX)
	}
	i1 := c_ >> SHIFT_1
	i2 :=
		trie.index[i1 + BMP_INDEX_LENGTH - OMITTED_BMP_INDEX_1_LENGTH] +
		u16((c_ >> SHIFT_2) & (INDEX_2_BLOCK_LENGTH - 1))
	i3_block := trie.index[i2]
	i3_pos := u16((c_ >> SHIFT_3) & (INDEX_3_BLOCK_LENGTH - 1))
	data_block := trie.index[i3_block + i3_pos]
	return trie.data[data_block + u16(c_ & (SMALL_DATA_BLOCK_LENGTH - 1))]
}

// The length of the longest proper prefix of `b` that is a suffix of `a`,
// shorter than both.
@(private)
overlap :: proc(a, b: []$T) -> int {
	for n := min(len(a), len(b)) - 1; n >= 1; n -= 1 {
		if slice.equal(a[len(a) - n:], b[:n]) {
			return n
		}
	}
	return 0
}

// The start of the first window of `block_len` items of the data written so far
// that equals a block. Each distinct window keeps the first start it was seen
// at.
@(private)
Block_Index :: struct($T: typeid) {
	// Each window's items, as bytes, and its first start.
	set:       map[string]u32,
	block_len: int,
	prev_end:  int,
}

@(private)
block_index_make :: proc($T: typeid, block_len: int) -> Block_Index(T) {
	return {set = make(map[string]u32), block_len = block_len}
}

@(private)
block_index_clear :: proc(bi: ^Block_Index($T), new_block_len: int) {
	clear(&bi.set)
	bi.block_len = new_block_len
	bi.prev_end = 0
}

@(private)
block_index_skip :: proc(bi: ^Block_Index($T), n: int) {
	bi.prev_end += n + bi.block_len - 1
}

// Adds the windows of `data` that end past the data the index has seen.
@(private)
block_index_extend :: proc(bi: ^Block_Index($T), data: []T) {
	start := max(bi.prev_end + 1 - bi.block_len, 0)
	if len(data) <= start {
		return
	}
	for i := start; i + bi.block_len <= len(data); i += 1 {
		key := string(mem.slice_to_bytes(data[i:][:bi.block_len]))
		if key not_in bi.set {
			bi.set[strings.clone(key)] = u32(i)
		}
	}
	bi.prev_end = len(data)
}

@(private)
block_index_find_block :: proc(bi: ^Block_Index($T), data: []T, block: []T) -> (start: u32, found: bool) {
	return bi.set[string(mem.slice_to_bytes(block))]
}

// The Odin text of `tables`.
@(private)
linebreak_tables_write :: proc(tables: ^Linebreak_Tables, version: string) -> string {
	b := strings.builder_make()
	fmt.sbprintf(
		&b,
		"// Generated by tools/unicode_tables from the Unicode Character Database's\n" +
		"// LineBreak-%s.txt. Do not edit.\n" +
		"package mln_third_party_unicode_linebreak\n" +
		"\n" +
		"@(private)\n" +
		"BREAK_PROP_TRIE_HIGH_START: u32 : %d\n" +
		"\n" +
		"@(private, rodata)\n" +
		"break_prop_trie_index := [%d]u16{{\n",
		version,
		tables.trie.high_start,
		len(tables.trie.index),
	)
	lines: Packed_Lines
	for v in tables.trie.index {
		packed_lines_add(&lines, &b, fmt.tprintf("%d", v))
	}
	packed_lines_end(&lines, &b)
	fmt.sbprintf(&b, "}}\n\n@(private, rodata)\nbreak_prop_trie_data := [%d]Break_Class{{\n", len(tables.trie.data))
	members: [NUM_CLASSES]string
	for c, i in break_classes {
		members[i] = ada_case(c[1])
	}
	for v in tables.trie.data {
		packed_lines_add(&lines, &b, fmt.tprintf(".%s", members[v]))
	}
	packed_lines_end(&lines, &b)
	fmt.sbprintf(&b, "}}\n\n@(private, rodata)\npair_table := [%d][%d]u8{{\n", NUM_STATES, NUM_CLASSES_EOT)
	for row in tables.pair_table {
		strings.write_string(&b, "\t{")
		for x, j in row {
			fmt.sbprintf(&b, "%s%d", "" if j == 0 else ", ", x)
		}
		strings.write_string(&b, "},\n")
	}
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}
