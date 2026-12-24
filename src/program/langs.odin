// Layer: program -- LANGUAGE DEFINITIONS in the product: the built-ins embedded
// from src/program/langs/*.lang, the user's `languages\*.lang`, the slots that
// give each one a File_Type row, hot reload, and the role map.
//
// docs/languages.md is the user's reference; the design is
// the design notes.
//
// SLOTS. Lexer_Proc has no context pointer, and a lexer's IDENTITY is
// load-bearing (lex_index_valid compares it, doc_type_set restarts the index on
// a change, the markdown layout cache keys on it). So every slot has its own
// one-line trampoline -- lang_lex_NN calls base.lex_lang(&g_langs[NN].def, ...)
// -- whose address never changes: a reload swaps the definition BEHIND the
// pointer, and g_lang_gen tells the caches that it did. Slots 0..LANG_BUILTIN_N-1
// belong to the built-in definitions (each a named File_Type); the rest are the
// User_00..User_31 rows. A user file whose `id` is a built-in's REPLACES that
// built-in in its slot and drops back to it when the file
// goes away or stops parsing. Hand lexers cannot be replaced.
//
// WORKER SAFETY. A lex-index worker reads g_langs[k].def from its own thread.
// A reload therefore stops every index that could be reading a definition,
// swaps, bumps g_lang_gen, and restarts them (langs_load_all) -- the spec's
// stop / swap / restart order. Nothing else ever writes a slot.
package main

import "base:intrinsics"
import fmt "src:say"
import "core:slice"
import "core:strings"
import base "src:base"
import plat "src:platform"

LANG_USER_MAX :: 32

// The built-in definitions, in slot order. Each is its own File_Type row, keyed
// by its `id` (asserted at install) so filetypes.txt entries survive a rebuild.
// Python first: it had a row and no lexer since v0.13.0.
Lang_Builtin :: struct {
	id:   string,
	type: File_Type,
	src:  string,
}

LANG_BUILTINS := [?]Lang_Builtin {
	{"python", .Python, #load("langs/python.lang", string)},
	{"dockerfile", .Dockerfile, #load("langs/dockerfile.lang", string)},
	{"makefile", .Makefile, #load("langs/makefile.lang", string)},
	{"reg", .Registry, #load("langs/reg.lang", string)},
	{"jsonc", .Jsonc, #load("langs/jsonc.lang", string)},
	{"diff", .Diff, #load("langs/diff.lang", string)},
	{"iis-log", .Iis_Log, #load("langs/iis-log.lang", string)},
	{"access-log", .Access_Log, #load("langs/access-log.lang", string)},
	{"syslog", .Syslog, #load("langs/syslog.lang", string)},
	{"angle-field-log", .Angle_Field_Log, #load("langs/angle-field-log.lang", string)},
	{"lua", .Lua, #load("langs/lua.lang", string)},
	{"ruby", .Ruby, #load("langs/ruby.lang", string)},
	{"php", .Php, #load("langs/php.lang", string)},
	{"kotlin", .Kotlin, #load("langs/kotlin.lang", string)},
	{"swift", .Swift, #load("langs/swift.lang", string)},
	{"vue", .Vue, #load("langs/vue.lang", string)},
	{"svelte", .Svelte, #load("langs/svelte.lang", string)},
	{"handlebars", .Handlebars, #load("langs/handlebars.lang", string)},
}
LANG_BUILTIN_N :: 18
LANG_SLOTS :: LANG_BUILTIN_N + LANG_USER_MAX
#assert(len(LANG_BUILTINS) == LANG_BUILTIN_N)
#assert(int(File_Type.User_31) - int(File_Type.User_00) + 1 == LANG_USER_MAX)

// The roles a definition may name: every FOREGROUND role. The
// order is this table's, and a token's `role` indexes it -- base never sees a
// Color_Role. Every other role is a fill and is refused by name.
LANG_FG_ROLES := [?]Color_Role {
	.Syn_Keyword,
	.Syn_String,
	.Syn_Number,
	.Syn_Comment,
	.Syn_Type,
	.Syn_Punct,
	.Syn_Json_Key,
	.Syn_Xml_Tag,
	.Syn_Xml_Attr,
	.Text_Primary,
	.Text_Secondary,
	.Text_Muted,
	.Text_Dim,
	.Text_Bright,
	.Accent,
	.Link,
	.Warning,
	.Danger,
	.Success,
	.Md_Heading,
	.Md_Code,
	.Md_Italic,
	.Md_Quote,
	.Bookmark,
	// 6du: appended, so every earlier index (a token's `role`) is unchanged.
	.Syn_Function,
	.Syn_Operator,
	.Syn_Important,
}

@(private = "file")
g_lang_role_names: struct {
	fg, fill: [dynamic]string,
	ready:    bool,
}

@(optimization_mode = "favor_size")
lang_roles :: proc() -> base.Lang_Roles {
	r := &g_lang_role_names
	if !r.ready {
		r.ready = true
		for c in LANG_FG_ROLES {append(&r.fg, fmt.aprintf("%v", c))}
		outer: for c in Color_Role {
			for f in LANG_FG_ROLES {if f == c {continue outer}}
			append(&r.fill, fmt.aprintf("%v", c))
		}
	}
	return base.Lang_Roles{r.fg[:], r.fill[:]}
}

Lang_Slot :: struct {
	def:          base.Lang_Def,
	loaded:       bool,
	user:         bool, // the definition came from the languages folder
	file:         string, // that file's name (heap), for notices
	key:          string, // FILE_TYPES key (heap): the id for a built-in, lang:<id> for a user row
	type:         File_Type,
	budget_noted: bool,
}

g_langs: [LANG_SLOTS]Lang_Slot
// Bumped on every reload: joins the markdown layout-cache key (md_theme_gen),
// because a fence's lexer keeps its pointer while its definition changes.
g_lang_gen: u64
@(private = "file")
g_langs_ready: bool

// The type of slot `k`.
lang_slot_type :: proc(k: int) -> File_Type {
	if k < LANG_BUILTIN_N {return LANG_BUILTINS[k].type}
	return File_Type(int(File_Type.User_00) + (k - LANG_BUILTIN_N))
}

// The slot behind File_Type `t`, or -1.
lang_slot_of :: proc(t: File_Type) -> int {
	if t >= .User_00 && t <= .User_31 {return LANG_BUILTIN_N + int(t) - int(File_Type.User_00)}
	for b, k in LANG_BUILTINS {if b.type == t {return k}}
	return -1
}

// Install the built-ins once, before anything reads FILE_TYPES' language rows or
// resolves a type. Cheap after the first call; called lazily from every entry
// point that might be first (startup, the resolver, the test modes).
@(optimization_mode = "favor_size")
langs_ensure :: proc() {
	if g_langs_ready {return}
	g_langs_ready = true
	for b, k in LANG_BUILTINS {
		s := &g_langs[k]
		s.type = b.type
		if !langs_install_builtin(k) {
			base.log_error("built-in language %s did not load -- a build defect", b.id)
		}
	}
	for k in LANG_BUILTIN_N ..< LANG_SLOTS {g_langs[k].type = lang_slot_type(k)}
}

@(private = "file")
@(optimization_mode = "favor_size")
langs_install_builtin :: proc(k: int) -> bool {
	b := LANG_BUILTINS[k]
	d, errs, _, ok := base.lang_parse(b.src, lang_roles())
	if !ok {
		for e in errs {base.log_error("langs/%s.lang:%d: %s", b.id, e.line, e.msg)}
		return false
	}
	assert(d.id == b.id, "a built-in definition's id must be its table id")
	langs_put(k, d, false, "")
	return true
}

// Put definition `d` in slot `k` (freeing what was there) and write its row.
@(private = "file")
@(optimization_mode = "favor_size")
langs_put :: proc(k: int, d: base.Lang_Def, user: bool, file: string) {
	s := &g_langs[k]
	if s.loaded {base.lang_destroy(&s.def)}
	delete(s.file)
	delete(s.key)
	s.def = d
	s.loaded = true
	s.user = user
	s.file = strings.clone(file)
	s.key = strings.clone(d.id) if k < LANG_BUILTIN_N else strings.concatenate({"lang:", d.id})
	s.budget_noted = false
	langs_write_row(k)
}

@(private = "file")
langs_clear :: proc(k: int) {
	s := &g_langs[k]
	if s.loaded {base.lang_destroy(&s.def)}
	delete(s.file)
	delete(s.key)
	t := s.type
	s^ = {}
	s.type = t
	langs_write_row(k)
}

// FILE_TYPES[t] from slot k. An empty user slot is a row with no name, no key and
// no lexer, which the picker skips.
@(private = "file")
@(optimization_mode = "favor_size")
langs_write_row :: proc(k: int) {
	s := &g_langs[k]
	row := &FILE_TYPES[s.type]
	if !s.loaded {
		if k >= LANG_BUILTIN_N {row^ = {}}
		// The marker string belonged to the definition just destroyed.
		row.line_comment = ""
		return
	}
	row.name = s.def.name
	row.key = s.key
	row.lexer = LANG_LEXERS[k]
	row.stateful = s.def.stateful
	row.resync_anchor = s.def.anchor if s.def.stateful else ""
	row.resync_validate = LANG_VALIDATORS[k] if s.def.stateful else nil
	row.sniffable = s.def.has_first_line || s.def.has_sample_line || len(s.def.shebangs) > 0 || row.sniffable
	// Toggle Line Comment's token: the definition's first `line_comment` marker
	// (docs/languages.md). None -> "", and the command refuses with a notice.
	row.line_comment = s.def.line_comments[0] if s.def.n_lc > 0 else ""
}

// --- claims: names, extensions, fences, content -----------------------------------

// A definition's claim on a file NAME (whole basename, then extension), user
// definitions first. These outrank the built-in extension table (owner decision
// D2: a user may claim `.log`); filetype.odin's file_type_for_path asks this first.
langs_claim_path :: proc(name, ext: string) -> (File_Type, bool) {
	langs_ensure()
	for pass in 0 ..< 2 {
		for k in 0 ..< LANG_SLOTS {
			s := &g_langs[k]
			if !s.loaded || s.user != (pass == 0) {continue}
			for f in s.def.filenames {if strings.equal_fold(f, name) {return s.type, true}}
			if ext == "" {continue}
			for e in s.def.extensions {if strings.equal_fold(e, ext) {return s.type, true}}
		}
	}
	return .Plain, false
}

// The lexer a markdown fence's info string names through a definition's `fence`
// list, or nil.
langs_fence_lexer :: proc(tag: string) -> Lexer_Proc {
	langs_ensure()
	for pass in 0 ..< 2 {
		for k in 0 ..< LANG_SLOTS {
			s := &g_langs[k]
			if !s.loaded || s.user != (pass == 0) {continue}
			for f in s.def.fences {if strings.equal_fold(f, tag) {return LANG_LEXERS[k]}}
		}
	}
	return nil
}

// How many times langs_detect has looked at a document (for filetypeseamtest:
// an append to a decided document must cost none).
langs_detect_calls: int

// [detect] over a document's head: the first definition (user first, then
// built-in, each in slot order) whose shebang / first_line / sample_line holds.
// ONE step budget (base.LANG_DETECT_STEPS) is shared by every definition asked,
// so the cost of a resolve does not grow with the number of definitions loaded.
// `user_only` skips the built-ins: a log is refined only by a definition the
// user wrote (doc_type_resolve).
@(optimization_mode = "favor_size")
langs_detect :: proc(doc: ^Document, user_only := false) -> (File_Type, bool) {
	langs_ensure()
	langs_detect_calls += 1
	n := min(base.SNIFF_TYPE_BYTES, doc.pt.length)
	if n == 0 {return .Plain, false}
	buf := make([]u8, n, context.temp_allocator)
	got := base.pt_read(&doc.pt, 0, buf)
	steps := 0
	for pass in 0 ..< (1 if user_only else 2) {
		for k in 0 ..< LANG_SLOTS {
			s := &g_langs[k]
			if !s.loaded || s.user != (pass == 0) {continue}
			if base.lang_detect(&s.def, buf[:got], &steps) {return s.type, true}
		}
	}
	return .Plain, false
}

// --- the folder --------------------------------------------------------------------

// %APPDATA%\Newtpad\languages, under the session ROOT so NEWTPAD_SESSION_DIR
// redirects it and a torn-off window shares it. No side effects.
@(optimization_mode = "favor_size")
langs_dir :: proc() -> (string, bool) {
	dir, ok := session_root()
	if !ok {return "", false}
	return fmt.tprintf("%s%clanguages", dir, '\\'), true
}

langs_dir_ensure :: proc() -> (string, bool) {
	dir, ok := langs_dir()
	if !ok {return "", false}
	plat.dir_create(dir)
	return dir, true
}

Langs_Report :: struct {
	loaded, failed, skipped: int,
	first_error:             string, // "file.lang:14: message" (temp)
	warnings:                int,
}

// Load (or reload) every definition: the built-ins, then up to LANG_USER_MAX
// `*.lang` files from the folder, sorted by name. Each file is all-or-nothing.
// `app` may be nil (tests); when given, its documents' indexes are stopped and
// restarted around the swap and their types re-resolved.
@(optimization_mode = "favor_size")
langs_load_all :: proc(app: ^App) -> (rep: Langs_Report) {
	langs_ensure()
	roles := lang_roles()

	Parsed :: struct {
		file: string,
		def:  base.Lang_Def,
	}
	parsed := make([dynamic]Parsed, context.temp_allocator)
	failed := make([dynamic]string, context.temp_allocator) // file names that did not load
	if dir, ok := langs_dir(); ok {
		if infos, read := plat.folder_entries(dir); read {
			names := make([dynamic]string, context.temp_allocator)
			for info in infos {
				if !info.plain || !strings.has_suffix(strings.to_lower(info.name, context.temp_allocator), ".lang") {continue}
				append(&names, info.name)
			}
			slice.sort(names[:])
			for name, i in names {
				if i >= LANG_USER_MAX {
					rep.skipped += 1
					base.log_error("languages\\%s: skipped -- at most %d language files are loaded", name, LANG_USER_MAX)
					continue
				}
				path := fmt.tprintf("%s%c%s", dir, '\\', name)
				// Stat first: a 2 GB file renamed .lang is refused without being read
				// into memory (lang_parse would refuse it too, after the read).
				if st := plat.file_stamp(path); st.ok && st.size > base.LANG_FILE_MAX {
					rep.failed += 1
					append(&failed, name)
					langs_fail(&rep, name, 0, fmt.tprintf("the file is larger than %d KB", base.LANG_FILE_MAX / 1024))
					continue
				}
				data, rok := plat.file_read_all(path, context.temp_allocator)
				if !rok {
					rep.failed += 1
					langs_fail(&rep, name, 0, "could not be read")
					continue
				}
				d, errs, warns, ok := base.lang_parse(string(data), roles)
				for w in warns {base.log_info("languages\\%s:%d: warning: %s", name, w.line, w.msg)}
				rep.warnings += len(warns)
				if !ok {
					rep.failed += 1
					append(&failed, name)
					for e, j in errs {
						if j == 0 {langs_fail(&rep, name, e.line, e.msg)} else {base.log_error("languages\\%s:%d: %s", name, e.line, e.msg)}
					}
					continue
				}
				dup := false
				for p in parsed {if p.def.id == d.id {dup = true}}
				if dup {
					rep.failed += 1
					langs_fail(&rep, name, 0, fmt.tprintf("id \"%s\" is already used by another file -- this language was not loaded", d.id))
					base.lang_destroy(&d)
					continue
				}
				append(&parsed, Parsed{name, d})
			}
		}
	}

	// Who goes where. A built-in id replaces the built-in; a user id keeps the
	// user slot it had; a new one takes the first free user slot.
	target := make([]int, len(parsed), context.temp_allocator)
	taken: [LANG_SLOTS]bool
	// A file that fails to parse KEEPS the version that last loaded from it: a
	// half-typed edit must not decolor every tab using it while the user is
	// still typing (the notice names the line; the fix reloads).
	keep: [LANG_SLOTS]bool
	for k in 0 ..< LANG_SLOTS {
		s := &g_langs[k]
		if !s.loaded || !s.user {continue}
		for f in failed {
			if strings.equal_fold(f, s.file) {
				keep[k] = true
				taken[k] = true
			}
		}
	}
	for &p, i in parsed {
		target[i] = -1
		for b, k in LANG_BUILTINS {if b.id == p.def.id {target[i] = k}}
		if target[i] < 0 {
			for k in LANG_BUILTIN_N ..< LANG_SLOTS {
				if g_langs[k].loaded && g_langs[k].def.id == p.def.id {target[i] = k}
			}
		}
		if target[i] >= 0 {
			if keep[target[i]] {
				// Another file now carries the id a broken file held: the new one wins.
				keep[target[i]] = false
			}
			taken[target[i]] = true
		}
	}
	// A new id takes the first user slot nothing in THIS load claimed. (A slot
	// whose id went away is free again: its documents fall back to Plain Text.)
	for _, i in parsed {
		if target[i] >= 0 {continue}
		for k in LANG_BUILTIN_N ..< LANG_SLOTS {
			if taken[k] {continue}
			target[i] = k
			taken[k] = true
			break
		}
	}

	// Stop every index that can be reading a definition: the swap below frees
	// what a worker would be reading.
	if app != nil {
		for d in app.docs {
			if d != nil && lang_slot_of(d.file_type) >= 0 {lex_index_stop(d)}
		}
	}

	// Swap.
	for k in 0 ..< LANG_SLOTS {
		idx := -1
		for i in 0 ..< len(parsed) {if target[i] == k {idx = i}}
		if idx >= 0 {
			langs_put(k, parsed[idx].def, true, parsed[idx].file)
			rep.loaded += 1
		} else if keep[k] {
			// The broken file's previous version stays.
		} else if k < LANG_BUILTIN_N {
			if g_langs[k].user || !g_langs[k].loaded {langs_install_builtin(k)}
		} else if g_langs[k].loaded {
			langs_clear(k)
		}
	}
	g_lang_gen += 1

	if app != nil {
		// Restart them all against the new definitions: the lexer POINTER did not
		// change, so lex_index_valid cannot see that the states are stale -- every
		// one is rebuilt, including those whose definition only now has state.
		for d in app.docs {
			if d != nil && lang_slot_of(d.file_type) >= 0 {lex_index_restart_stopped(d)}
		}
		for d in app.docs {
			if d == nil || d.kind != .Text || d.later != nil {continue} // decided when its text is there
			// A document whose row has just emptied falls back to Plain Text.
			if lang_slot_of(d.file_type) >= 0 && FILE_TYPES[d.file_type].name == "" {doc_type_set(d, .Plain, .Default)}
			doc_type_resolve(d, .Langs_Changed)
		}
	}
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
langs_fail :: proc(rep: ^Langs_Report, file: string, line: int, msg: string) {
	where_ := fmt.tprintf("%s:%d", file, line) if line > 0 else file
	base.log_error("languages\\%s: %s", where_, msg)
	if rep.first_error == "" {rep.first_error = fmt.tprintf("%s: %s", where_, msg)}
}

// Restart an index that langs_load_all stopped. lex_index_restart wants a live
// thread or a line index to decide the document is activated; after a stop the
// lex thread is gone, so ask the line index alone.
@(private = "file")
lex_index_restart_stopped :: proc(doc: ^Document) {
	if doc.idx.th == nil {return}
	lex_index_restart(doc)
}

// At exit, after every document (and so every lex worker) is gone.
langs_destroy :: proc() {
	for k in 0 ..< LANG_SLOTS {
		s := &g_langs[k]
		if s.loaded {base.lang_destroy(&s.def)}
		delete(s.file)
		delete(s.key)
		t := s.type
		s^ = {}
		s.type = t
		if k >= LANG_BUILTIN_N {FILE_TYPES[t] = {}} else {FILE_TYPES[t].lexer = nil}
	}
	g_langs_ready = false
}

// Startup: load, and say once if anything did not.
langs_startup :: proc(app: ^App) {
	rep := langs_load_all(nil)
	if rep.failed > 0 {
		app_note(app, fmt.tprintf("%d language file%s not loaded. To see why, open Settings > Advanced > Logs.", rep.failed, "" if rep.failed == 1 else "s"), .Error)
	} else if rep.skipped > 0 {
		app_note(app, fmt.tprintf("%d language file%s skipped. At most %d are loaded.", rep.skipped, "" if rep.skipped == 1 else "s", LANG_USER_MAX))
	}
}

// Saving a `.lang` in the languages folder (inside Newtpad, or seen by the
// watcher) reloads every definition: the try-it loop. The first error is named
// with its file and line; the rest go to the log.
@(optimization_mode = "favor_size")
langs_reload_if_active :: proc(app: ^App, path: string) -> bool {
	dir, ok := langs_dir()
	if !ok || path == "" {return false}
	if !strings.has_suffix(strings.to_lower(path, context.temp_allocator), ".lang") {return false}
	norm :: proc(s: string) -> string {
		fwd, _ := strings.replace_all(s, "/", "\\", context.temp_allocator)
		return strings.to_lower(fwd, context.temp_allocator)
	}
	p := norm(path)
	sl := base.find_last_byte(p, '\\')
	if sl < 0 || p[:sl] != norm(dir) {return false}
	rep := langs_load_all(app)
	if app != nil {
		if rep.failed > 0 {
			// "not loaded" was wrong on a reload: a file that stops parsing keeps
			// its last good version (seen live on 2026-12-09, the first time the
			// driver saved a broken definition).
			app_note(app, fmt.tprintf("%s. It was not applied, and its last good version stays in use.", rep.first_error), .Error)
		} else if rep.warnings > 0 {
			app_note(app, fmt.tprintf("Languages reloaded with %d warning%s. To see why, open Settings > Advanced > Logs.", rep.warnings, "" if rep.warnings == 1 else "s"))
		} else {
			app_note(app, fmt.tprintf("Languages reloaded: %d user definition%s.", rep.loaded, "" if rep.loaded == 1 else "s"), .Success)
		}
	}
	return true
}

// Once per frame: the first time a definition's [[match]] rules run out of
// steps, say so once (Shape A: a cut-off the user cannot see is a confident
// wrong answer). The rule named is the one that spent the most steps.
langs_frame :: proc(app: ^App) {
	for &s in g_langs {
		if !s.loaded || s.budget_noted {continue}
		if intrinsics.atomic_load(&s.def.budget_hits) == 0 {continue}
		s.budget_noted = true
		hot := intrinsics.atomic_load(&s.def.hot_rule)
		line := 0
		if hot >= 0 && hot < len(s.def.matches) {line = s.def.matches[hot].line}
		file := s.file if s.file != "" else fmt.tprintf("%s.lang", s.def.id)
		if hot == base.LANG_HOT_FIELDS {
			// Field wrap's split (fields.odin): a line it gave up on word-wraps.
			app_note(app, fmt.tprintf("%s:%d: the [fields] pattern is too slow for some lines. Those lines are not field-wrapped.", file, s.def.fields_line))
			continue
		}
		app_note(app, fmt.tprintf("%s:%d: a [[match]] rule is too slow for some lines. Those lines are drawn partly uncolored.", file, line))
	}
}

// Open Languages Folder: create it, seed example.lang when it holds no
// definition, open it.
@(optimization_mode = "favor_size")
langs_open_folder :: proc(app: ^App) -> bool {
	dir, ok := langs_dir_ensure()
	if !ok {return false}
	has := false
	if infos, read := plat.folder_entries(dir); read {
		for info in infos {if strings.has_suffix(strings.to_lower(info.name, context.temp_allocator), ".lang") {has = true}}
	}
	if !has {
		ex := fmt.tprintf("%s%cexample.lang", dir, '\\')
		_ = plat.file_write_atomic(ex, transmute([]u8)string(LANG_EXAMPLE))
	}
	return plat.shell_open_folder(dir)
}

// The seed: the Toy definition, commented, plus the log sketch commented out and
// the rules nobody can guess. Parsed by langstest so it can never ship broken.
LANG_EXAMPLE :: #load("langs/example.lang", string)

// --- trampolines (one per slot; identity is load-bearing, see the header) -------------
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_00 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[0].def, line, state_in, out)}
@(private = "file")
lang_valid_00 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[0].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_01 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[1].def, line, state_in, out)}
@(private = "file")
lang_valid_01 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[1].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_02 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[2].def, line, state_in, out)}
@(private = "file")
lang_valid_02 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[2].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_03 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[3].def, line, state_in, out)}
@(private = "file")
lang_valid_03 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[3].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_04 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[4].def, line, state_in, out)}
@(private = "file")
lang_valid_04 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[4].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_05 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[5].def, line, state_in, out)}
@(private = "file")
lang_valid_05 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[5].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_06 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[6].def, line, state_in, out)}
@(private = "file")
lang_valid_06 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[6].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_07 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[7].def, line, state_in, out)}
@(private = "file")
lang_valid_07 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[7].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_08 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[8].def, line, state_in, out)}
@(private = "file")
lang_valid_08 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[8].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_09 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[9].def, line, state_in, out)}
@(private = "file")
lang_valid_09 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[9].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_10 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[10].def, line, state_in, out)}
@(private = "file")
lang_valid_10 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[10].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_11 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[11].def, line, state_in, out)}
@(private = "file")
lang_valid_11 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[11].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_12 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[12].def, line, state_in, out)}
@(private = "file")
lang_valid_12 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[12].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_13 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[13].def, line, state_in, out)}
@(private = "file")
lang_valid_13 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[13].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_14 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[14].def, line, state_in, out)}
@(private = "file")
lang_valid_14 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[14].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_15 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[15].def, line, state_in, out)}
@(private = "file")
lang_valid_15 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[15].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_16 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[16].def, line, state_in, out)}
@(private = "file")
lang_valid_16 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[16].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_17 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[17].def, line, state_in, out)}
@(private = "file")
lang_valid_17 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[17].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_18 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[18].def, line, state_in, out)}
@(private = "file")
lang_valid_18 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[18].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_19 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[19].def, line, state_in, out)}
@(private = "file")
lang_valid_19 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[19].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_20 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[20].def, line, state_in, out)}
@(private = "file")
lang_valid_20 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[20].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_21 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[21].def, line, state_in, out)}
@(private = "file")
lang_valid_21 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[21].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_22 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[22].def, line, state_in, out)}
@(private = "file")
lang_valid_22 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[22].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_23 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[23].def, line, state_in, out)}
@(private = "file")
lang_valid_23 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[23].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_24 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[24].def, line, state_in, out)}
@(private = "file")
lang_valid_24 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[24].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_25 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[25].def, line, state_in, out)}
@(private = "file")
lang_valid_25 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[25].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_26 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[26].def, line, state_in, out)}
@(private = "file")
lang_valid_26 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[26].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_27 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[27].def, line, state_in, out)}
@(private = "file")
lang_valid_27 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[27].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_28 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[28].def, line, state_in, out)}
@(private = "file")
lang_valid_28 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[28].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_29 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[29].def, line, state_in, out)}
@(private = "file")
lang_valid_29 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[29].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_30 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[30].def, line, state_in, out)}
@(private = "file")
lang_valid_30 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[30].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_31 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[31].def, line, state_in, out)}
@(private = "file")
lang_valid_31 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[31].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_32 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[32].def, line, state_in, out)}
@(private = "file")
lang_valid_32 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[32].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_33 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[33].def, line, state_in, out)}
@(private = "file")
lang_valid_33 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[33].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_34 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[34].def, line, state_in, out)}
@(private = "file")
lang_valid_34 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[34].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_35 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[35].def, line, state_in, out)}
@(private = "file")
lang_valid_35 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[35].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_36 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[36].def, line, state_in, out)}
@(private = "file")
lang_valid_36 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[36].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_37 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[37].def, line, state_in, out)}
@(private = "file")
lang_valid_37 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[37].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_38 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[38].def, line, state_in, out)}
@(private = "file")
lang_valid_38 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[38].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_39 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[39].def, line, state_in, out)}
@(private = "file")
lang_valid_39 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[39].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_40 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[40].def, line, state_in, out)}
@(private = "file")
lang_valid_40 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[40].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_41 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[41].def, line, state_in, out)}
@(private = "file")
lang_valid_41 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[41].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_42 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[42].def, line, state_in, out)}
@(private = "file")
lang_valid_42 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[42].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_43 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[43].def, line, state_in, out)}
@(private = "file")
lang_valid_43 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[43].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_44 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[44].def, line, state_in, out)}
@(private = "file")
lang_valid_44 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[44].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_45 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[45].def, line, state_in, out)}
@(private = "file")
lang_valid_45 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[45].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_46 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[46].def, line, state_in, out)}
@(private = "file")
lang_valid_46 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[46].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_47 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[47].def, line, state_in, out)}
@(private = "file")
lang_valid_47 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[47].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_48 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[48].def, line, state_in, out)}
@(private = "file")
lang_valid_48 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[48].def, line, candidate_end)}
@(private = "file")
@(optimization_mode = "favor_size")
lang_lex_49 :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {return base.lex_lang(&g_langs[49].def, line, state_in, out)}
@(private = "file")
lang_valid_49 :: proc(line: []u8, candidate_end: int) -> bool {return base.lang_resync_valid(&g_langs[49].def, line, candidate_end)}

LANG_LEXERS := [LANG_SLOTS]Lexer_Proc {
	lang_lex_00,
	lang_lex_01,
	lang_lex_02,
	lang_lex_03,
	lang_lex_04,
	lang_lex_05,
	lang_lex_06,
	lang_lex_07,
	lang_lex_08,
	lang_lex_09,
	lang_lex_10,
	lang_lex_11,
	lang_lex_12,
	lang_lex_13,
	lang_lex_14,
	lang_lex_15,
	lang_lex_16,
	lang_lex_17,
	lang_lex_18,
	lang_lex_19,
	lang_lex_20,
	lang_lex_21,
	lang_lex_22,
	lang_lex_23,
	lang_lex_24,
	lang_lex_25,
	lang_lex_26,
	lang_lex_27,
	lang_lex_28,
	lang_lex_29,
	lang_lex_30,
	lang_lex_31,
	lang_lex_32,
	lang_lex_33,
	lang_lex_34,
	lang_lex_35,
	lang_lex_36,
	lang_lex_37,
	lang_lex_38,
	lang_lex_39,
	lang_lex_40,
	lang_lex_41,
	lang_lex_42,
	lang_lex_43,
	lang_lex_44,
	lang_lex_45,
	lang_lex_46,
	lang_lex_47,
	lang_lex_48,
	lang_lex_49,
}

LANG_VALIDATORS := [LANG_SLOTS]Resync_Validate_Proc {
	lang_valid_00,
	lang_valid_01,
	lang_valid_02,
	lang_valid_03,
	lang_valid_04,
	lang_valid_05,
	lang_valid_06,
	lang_valid_07,
	lang_valid_08,
	lang_valid_09,
	lang_valid_10,
	lang_valid_11,
	lang_valid_12,
	lang_valid_13,
	lang_valid_14,
	lang_valid_15,
	lang_valid_16,
	lang_valid_17,
	lang_valid_18,
	lang_valid_19,
	lang_valid_20,
	lang_valid_21,
	lang_valid_22,
	lang_valid_23,
	lang_valid_24,
	lang_valid_25,
	lang_valid_26,
	lang_valid_27,
	lang_valid_28,
	lang_valid_29,
	lang_valid_30,
	lang_valid_31,
	lang_valid_32,
	lang_valid_33,
	lang_valid_34,
	lang_valid_35,
	lang_valid_36,
	lang_valid_37,
	lang_valid_38,
	lang_valid_39,
	lang_valid_40,
	lang_valid_41,
	lang_valid_42,
	lang_valid_43,
	lang_valid_44,
	lang_valid_45,
	lang_valid_46,
	lang_valid_47,
	lang_valid_48,
	lang_valid_49,
}
