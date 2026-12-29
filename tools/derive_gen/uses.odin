package mln_tools_derive_gen

// Which generated declarations a file is written with: those that the tree names, each one with the
// ones it names itself.

import "core:odin/tokenizer"
import "core:os"
import "core:strings"

// A generated top-level declaration. `text` is a blank line, its comment and itself.
Generated :: struct {
	name: string, // "" for one that is written always, such as an `#assert`
	text: string,
	kept: bool,
}

// A generated file before the choice of its declarations.
Draft :: struct {
	out:          Out,
	path:         string,
	tags:         []string,
	header:       string,
	declarations: []Generated,
}

// The generated files of a package before the choice of their declarations.
Draft_Package :: struct {
	pkg:       ^Package,
	requested: bool, // whether the run writes them
	drafts:    [dynamic]Draft,
	existing:  [dynamic]string,
}

// A name that a package declares.
Name :: struct {
	dir, name: string,
}

// Starts the declaration `name` of a generated file ("" for one that is written always), with the blank
// line above it.
start_decl :: proc(o: ^Out, name: string) {
	append(&o.starts, Start{name, strings.builder_len(o.b)})
	ln(o, 0)
}

// The declarations written to `o` since it was made.
generated_declarations :: proc(o: ^Out) -> []Generated {
	text := strings.to_string(o.b)
	declarations := make([]Generated, len(o.starts))
	for start, i in o.starts {
		end := i + 1 < len(o.starts) ? o.starts[i + 1].offset : len(text)
		declarations[i] = {
			name = start.name,
			text = text[start.offset:end],
		}
	}
	return declarations
}

// Calls `found` for each name of `text` that may be a package's: `alias` is the name before its `.`, ""
// for a name without one. `alias` may be a value's name too, and `name` its field.
each_name :: proc(path, text: string, found: proc(alias, name: string, data: ^$D), data: ^D) {
	t: tokenizer.Tokenizer
	tokenizer.init(&t, text, path, proc(pos: tokenizer.Pos, format: string, args: ..any) {})
	before, last: tokenizer.Token
	for {
		token := tokenizer.scan(&t)
		if token.kind == .EOF {
			return
		}
		if token.kind == .Comment {
			continue
		}
		if token.kind == .Ident {
			if last.kind != .Period {
				found("", token.text, data)
			} else if before.kind == .Ident {
				found(before.text, token.text, data)
			}
		}
		before, last = last, token
	}
}

// The directory of the package that `path` names in an import of a file of `dir`; "" for one that is
// not of this tree.
import_dir :: proc(dir, root, path: string) -> string {
	if strings.has_prefix(path, "mln:") && root != "" {
		return join(root, path[len("mln:"):])
	}
	if strings.has_prefix(path, ".") {
		clean, _ := os.clean_path(join(dir, path), context.allocator)
		return clean
	}
	return ""
}

// Keeps the declarations that the hand-written files of `packages` name, and those that a kept one
// names; without `named_only` all of them.
keep_named :: proc(packages: []Draft_Package, named_only: bool) {
	Place :: struct {
		draft: ^Draft,
		index: int,
	}
	Walk :: struct {
		places:  map[Name][dynamic]Place,
		pending: [dynamic]Name,
		seen:    map[Name]bool,
		dir:     string,
		aliases: map[string]string, // of the file being read, to directories
	}
	walk: Walk
	found :: proc(alias, name: string, walk: ^Walk) {
		dir := walk.dir
		if alias != "" {
			dir = walk.aliases[alias] or_else ""
		}
		key := Name{dir, name}
		if dir == "" || key in walk.seen || key not_in walk.places {
			return
		}
		walk.seen[key] = true
		append(&walk.pending, key)
	}
	read_generated :: proc(walk: ^Walk, draft: ^Draft, index: int) {
		draft.declarations[index].kept = true
		walk.dir = draft.out.pkg.dir
		clear(&walk.aliases)
		for alias in draft.out.used {
			if path, _, ok := import_path(&draft.out, alias); ok {
				walk.aliases[alias] = import_dir(walk.dir, draft.out.pkg.root, path)
			}
		}
		each_name(draft.path, draft.declarations[index].text, found, walk)
	}
	for &p in packages {
		for &draft in p.drafts {
			for &declaration, i in draft.declarations {
				if !named_only {
					declaration.kept = true
					continue
				}
				if declaration.name == "" {
					continue
				}
				key := Name{p.pkg.dir, declaration.name}
				if key not_in walk.places {
					walk.places[key] = {}
				}
				append(&walk.places[key], Place{&draft, i})
			}
		}
	}
	if !named_only {
		return
	}
	for &p in packages {
		for &draft in p.drafts {
			for declaration, i in draft.declarations {
				if declaration.name == "" {
					read_generated(&walk, &draft, i)
				}
			}
		}
		for src in p.pkg.sources {
			walk.dir = p.pkg.dir
			clear(&walk.aliases)
			for imp in src.imports {
				walk.aliases[imp.alias] = import_dir(p.pkg.dir, p.pkg.root, imp.path)
			}
			each_name(src.path, src.src, found, &walk)
		}
	}
	for len(walk.pending) > 0 {
		key := pop(&walk.pending)
		for place in walk.places[key] {
			read_generated(&walk, place.draft, place.index)
		}
	}
}

// The files of a package, of the declarations that were kept. One that has none is not written.
write_drafts :: proc(p: ^Draft_Package) -> (outputs: []Output) {
	list: [dynamic]Output
	for &draft in p.drafts {
		body := strings.builder_make()
		aliases: map[string]bool
		for declaration in draft.declarations {
			if !declaration.kept {
				continue
			}
			strings.write_string(&body, declaration.text)
			each_name(draft.path, declaration.text, proc(alias, name: string, aliases: ^map[string]bool) {
					aliases[alias] = true
				}, &aliases)
		}
		if strings.builder_len(body) == 0 {
			continue
		}
		used: map[string]bool
		for alias in draft.out.used {
			if alias in aliases {
				used[alias] = true
			}
		}
		draft.out.used = used
		content := finish_file(&draft.out, draft.tags, draft.header, strings.to_string(body))
		append(&list, Output{draft.path, content})
	}
	return list[:]
}
