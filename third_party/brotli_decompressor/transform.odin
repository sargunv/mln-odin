package mln_third_party_brotli_decompressor

// What a reference into the dictionary makes of a word: `prefix`, the word
// without its first `omit_first` and last `omit_last` bytes, and `suffix`.
@(private)
Transform :: struct {
	prefix:     string,
	omit_first: int,
	omit_last:  int,
	uppercase:  Uppercase,
	suffix:     string,
}

// Which of a word's letters a `Transform` makes uppercase.
@(private)
Uppercase :: enum u8 {
	None,
	First,
	All,
}

// The most bytes that `word_transform` writes: the longest prefix, word and
// suffix.
@(private)
MAX_TRANSFORMED_LENGTH :: 5 + MAX_WORD_LENGTH + 8

// Writes `word` as `transform` changes it to the start of `dst`, and returns
// the length, which can be 0. `dst` needs `MAX_TRANSFORMED_LENGTH` bytes.
@(private)
word_transform :: proc(dst: []u8, word: []u8, transform: Transform) -> int {
	size := copy(dst, transform.prefix)
	first := min(transform.omit_first, len(word))
	last := max(len(word) - transform.omit_last, first)
	body := dst[size:][:last - first]
	size += copy(body, word[first:last])
	switch transform.uppercase {
	case .None:
	case .First:
		uppercase_letter(body)
	case .All:
		for rest := body; len(rest) > 0; {
			rest = rest[uppercase_letter(rest):]
		}
	}
	return size + copy(dst[size:], transform.suffix)
}

// Changes the case of the letter that `text` begins with and returns the
// letter's length. It is a model that suits the scripts of two bytes a letter;
// of three bytes, the change is arbitrary. A letter that `text` cuts short
// stays as it is.
@(private = "file")
uppercase_letter :: proc(text: []u8) -> int {
	switch first := text[0]; {
	case first < 0xc0:
		if 'a' <= first && first <= 'z' {
			text[0] ~= 32
		}
		return 1
	case first < 0xe0:
		if len(text) > 1 {
			text[1] ~= 32
		}
		return min(2, len(text))
	}
	if len(text) > 2 {
		text[2] ~= 5
	}
	return min(3, len(text))
}

@(private, rodata)
transforms := [121]Transform {
	{},
	{suffix = " "},
	{prefix = " ", suffix = " "},
	{omit_first = 1},
	{uppercase = .First, suffix = " "},
	{suffix = " the "},
	{prefix = " "},
	{prefix = "s ", suffix = " "},
	{suffix = " of "},
	{uppercase = .First},
	{suffix = " and "},
	{omit_first = 2},
	{omit_last = 1},
	{prefix = ", ", suffix = " "},
	{suffix = ", "},
	{prefix = " ", uppercase = .First, suffix = " "},
	{suffix = " in "},
	{suffix = " to "},
	{prefix = "e ", suffix = " "},
	{suffix = "\""},
	{suffix = "."},
	{suffix = "\">"},
	{suffix = "\n"},
	{omit_last = 3},
	{suffix = "]"},
	{suffix = " for "},
	{omit_first = 3},
	{omit_last = 2},
	{suffix = " a "},
	{suffix = " that "},
	{prefix = " ", uppercase = .First},
	{suffix = ". "},
	{prefix = "."},
	{prefix = " ", suffix = ", "},
	{omit_first = 4},
	{suffix = " with "},
	{suffix = "'"},
	{suffix = " from "},
	{suffix = " by "},
	{omit_first = 5},
	{omit_first = 6},
	{prefix = " the "},
	{omit_last = 4},
	{suffix = ". The "},
	{uppercase = .All},
	{suffix = " on "},
	{suffix = " as "},
	{suffix = " is "},
	{omit_last = 7},
	{omit_last = 1, suffix = "ing "},
	{suffix = "\n\t"},
	{suffix = ":"},
	{prefix = " ", suffix = ". "},
	{suffix = "ed "},
	{omit_first = 9},
	{omit_first = 7},
	{omit_last = 6},
	{suffix = "("},
	{uppercase = .First, suffix = ", "},
	{omit_last = 8},
	{suffix = " at "},
	{suffix = "ly "},
	{prefix = " the ", suffix = " of "},
	{omit_last = 5},
	{omit_last = 9},
	{prefix = " ", uppercase = .First, suffix = ", "},
	{uppercase = .First, suffix = "\""},
	{prefix = ".", suffix = "("},
	{uppercase = .All, suffix = " "},
	{uppercase = .First, suffix = "\">"},
	{suffix = "=\""},
	{prefix = " ", suffix = "."},
	{prefix = ".com/"},
	{prefix = " the ", suffix = " of the "},
	{uppercase = .First, suffix = "'"},
	{suffix = ". This "},
	{suffix = ","},
	{prefix = ".", suffix = " "},
	{uppercase = .First, suffix = "("},
	{uppercase = .First, suffix = "."},
	{suffix = " not "},
	{prefix = " ", suffix = "=\""},
	{suffix = "er "},
	{prefix = " ", uppercase = .All, suffix = " "},
	{suffix = "al "},
	{prefix = " ", uppercase = .All},
	{suffix = "='"},
	{uppercase = .All, suffix = "\""},
	{uppercase = .First, suffix = ". "},
	{prefix = " ", suffix = "("},
	{suffix = "ful "},
	{prefix = " ", uppercase = .First, suffix = ". "},
	{suffix = "ive "},
	{suffix = "less "},
	{uppercase = .All, suffix = "'"},
	{suffix = "est "},
	{prefix = " ", uppercase = .First, suffix = "."},
	{uppercase = .All, suffix = "\">"},
	{prefix = " ", suffix = "='"},
	{uppercase = .First, suffix = ","},
	{suffix = "ize "},
	{uppercase = .All, suffix = "."},
	{prefix = "\u00a0"},
	{prefix = " ", suffix = ","},
	{uppercase = .First, suffix = "=\""},
	{uppercase = .All, suffix = "=\""},
	{suffix = "ous "},
	{uppercase = .All, suffix = ", "},
	{uppercase = .First, suffix = "='"},
	{prefix = " ", uppercase = .First, suffix = ","},
	{prefix = " ", uppercase = .All, suffix = "=\""},
	{prefix = " ", uppercase = .All, suffix = ", "},
	{uppercase = .All, suffix = ","},
	{uppercase = .All, suffix = "("},
	{uppercase = .All, suffix = ". "},
	{prefix = " ", uppercase = .All, suffix = "."},
	{uppercase = .All, suffix = "='"},
	{prefix = " ", uppercase = .All, suffix = ". "},
	{prefix = " ", uppercase = .First, suffix = "=\""},
	{prefix = " ", uppercase = .All, suffix = "='"},
	{prefix = " ", uppercase = .First, suffix = "='"},
}
