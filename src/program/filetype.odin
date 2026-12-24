// Layer: program -- a document's FILE TYPE: what it is, which is what drives its
// coloring, which views it is offered, what Format Document runs and what the
// status bar's language cell says.
//
// ONE PRODUCER, ONE TABLE (the design notes,
// known bug 6). The type is a FIELD, `doc.file_type`, resolved at a handful of
// events and then read. `doc_file_type` is the only reader and `doc_type_set` the
// only writer; FILE_TYPES (highlight.odin) is the one table every consumer reads
// a row of. Nothing outside this file looks at a document's extension to decide
// what it is -- filetypeseamtest holds that by source text.
//
// What it replaced: five extension lists, each consulted by its own consumer on
// every call -- the lexer table, the status cell's name table, the grid's four
// tabular extensions, the markdown extensions and the formatter lists -- which
// disagreed with each other and could never say anything about a
// `.txt`, because an extension was the only input any of them had.
//
// PRECEDENCE, implemented once in doc_type_resolve:
//   user choice > remembered choice > known extension > content sniff (generic
//   extensions only) > Plain.
//
// WHEN IT RUNS: open, reload, a path change (Save As), restore, the first paste
// into an empty untitled buffer, and an append to a file whose sniff had too
// little to go on. NEVER on an edit: a type that followed typing would flicker the
// status cell, the menu rows and the coloring, and every lexer change rebuilds
// the lex index (lex_index_valid compares lexers).
package main

import "core:strings"
import base "src:base"
import plat "src:platform"

File_Type :: enum u8 {
	Plain, // zero value: "Plain Text"; correct for doc_new and the pseudo-tabs
	Log,
	Csv,
	Tsv,
	Csv_Semicolon,
	Psv,
	Json,
	Xml,
	Html,
	Markdown,
	Yaml,
	Ini,
	Toml,
	Env,
	Config,
	Shell,
	Batch,
	PowerShell,
	C,
	Cpp,
	CSharp,
	Java,
	JavaScript,
	TypeScript,
	Go,
	Rust,
	Odin,
	Css,
	Sql,
	Python, // a built-in language DEFINITION (langs/python.lang), see langs.odin
	Sass, // name only, and formatter .None (audit: the CSS formatter flattened it)
	// Built-in language definitions (src/program/langs/*.lang, langs.odin): each a
	// row whose lexer is its slot's trampoline, written at startup.
	Dockerfile,
	Makefile,
	Registry,
	Jsonc,
	Diff,
	Iis_Log,
	Access_Log,
	Syslog,
	// Field wrap's vendor format (langs/angle-field-log.lang, the project notes).
	// Store keys are strings, so inserting a row moves no on-disk value.
	Angle_Field_Log,
	Lua,
	Ruby,
	Php,
	Kotlin,
	Swift,
	Vue,
	Svelte,
	Handlebars,
	// The user's `languages\*.lang`, one row per slot. An empty slot is a row with
	// no name, no key and no lexer, and the picker does not list it.
	User_00,
	User_01,
	User_02,
	User_03,
	User_04,
	User_05,
	User_06,
	User_07,
	User_08,
	User_09,
	User_10,
	User_11,
	User_12,
	User_13,
	User_14,
	User_15,
	User_16,
	User_17,
	User_18,
	User_19,
	User_20,
	User_21,
	User_22,
	User_23,
	User_24,
	User_25,
	User_26,
	User_27,
	User_28,
	User_29,
	User_30,
	User_31,
}

// Why a document has the type it has. Shown nowhere directly, but it decides what
// may happen next: a family default view applies only to Extension, Remembered and
// User (a guess never changes the view), learning a family default happens only
// from Extension, and a reload or append keeps a User/Remembered choice.
Type_Source :: enum u8 {
	Default, // nothing said anything: Plain
	Extension,
	Sniffed,
	Remembered,
	User,
}

Type_Info :: struct {
	name:            string, // the status cell and the picker, e.g. "CSV (semicolon)"
	key:             string, // stable token for filetypes.txt, e.g. "csv-semicolon"
	lexer:           Lexer_Proc,
	stateful:        bool, // false: state_in is never consulted, don't bother indexing
	resync_anchor:   string, // "" when stateful is false (never consulted)
	resync_validate: Resync_Validate_Proc, // nil: trust resync_anchor's last occurrence (see FILE_TYPES)
	delim:           u8, // 0 = not delimited; else the grid's AND the lexer's delimiter
	// Which reader the Ctrl+M views use: .None (no Split/Read), .Markdown, or .Html
	// (the HTML reader, html_view.odin). Read through doc_reader, the one place that
	// turns a type into a reader. .html, .htm and .xhtml (the Html row) have the HTML
	// reader since v0.134.0.
	reader:          Reader_Kind,
	formatter:       Format_Kind, // .None: Format Document falls back to the first-byte sniff
	sniffable:       bool, // content sniffing can produce it (asserted by filetypeseamtest)
	// What Toggle Line Comment (Ctrl+/) inserts and removes, "" when the language
	// has no line comment (the command then says so). A definition's row takes the
	// FIRST marker of its own `line_comment` list (langs_write_row), so the toggle
	// and the coloring agree about what a comment is.
	line_comment:    string,
}

// Extension (leading dot, matched case-insensitively) -> type. A file whose
// extension is here is KNOWN, and a known extension is never overruled by the
// content sniff: a broken `.json` gets JSON's error message, not "don't know".
EXT_TYPES := [?]struct {
	ext:  string,
	type: File_Type,
}{
	{".log", .Log},
	{".csv", .Csv},
	{".tsv", .Tsv},
	{".tab", .Tsv},
	{".psv", .Psv},
	{".json", .Json},
	// JSON Lines: lex_json is line-local, so it is exactly right for one object
	// per line (user-coloring spec rank 2).
	{".jsonl", .Json},
	{".ndjson", .Json},
	{".xml", .Xml},
	{".svg", .Xml},
	{".xaml", .Xml},
	{".xsd", .Xml},
	{".xsl", .Xml},
	{".xslt", .Xml},
	{".plist", .Xml},
	{".csproj", .Xml},
	{".props", .Xml},
	{".targets", .Xml},
	{".resx", .Xml},
	{".html", .Html},
	{".htm", .Html},
	{".xhtml", .Html},
	{".md", .Markdown},
	{".markdown", .Markdown},
	{".mkd", .Markdown},
	{".mdown", .Markdown},
	{".mdwn", .Markdown},
	{".mdtext", .Markdown},
	{".mdx", .Markdown},
	{".mtext", .Markdown},
	{".yaml", .Yaml},
	{".yml", .Yaml},
	{".ini", .Ini},
	{".toml", .Toml},
	{".env", .Env},
	{".cfg", .Config},
	{".conf", .Config},
	{".gitignore", .Config},
	{".sh", .Shell},
	{".bash", .Shell},
	{".zsh", .Shell},
	{".bat", .Batch},
	{".cmd", .Batch},
	{".ps1", .PowerShell},
	{".psm1", .PowerShell},
	{".psd1", .PowerShell},
	{".c", .C},
	{".h", .C},
	{".cpp", .Cpp},
	{".hpp", .Cpp},
	{".cc", .Cpp},
	{".cs", .CSharp},
	{".java", .Java},
	{".js", .JavaScript},
	{".mjs", .JavaScript},
	{".cjs", .JavaScript},
	{".jsx", .JavaScript}, // JSX tags are not colored (spec rank 11)
	{".ts", .TypeScript},
	{".tsx", .TypeScript},
	{".go", .Go},
	{".rs", .Rust},
	{".odin", .Odin},
	{".css", .Css},
	{".scss", .Css},
	{".sql", .Sql},
	{".py", .Python},
	{".sass", .Sass},
}

// Whole file names that are a type by name: a dotfile has no extension.
// `.env.local`, `.env.production` and friends are Env too (file_type_for_path).
BASENAME_TYPES := [?]struct {
	name: string,
	type: File_Type,
}{{".gitignore", .Config}, {".env", .Env}}

// Extensions that say nothing about the content. These, and any extension not in
// EXT_TYPES, are GENERIC: the type comes from the content sniff.
GENERIC_EXTS := []string{"", ".txt", ".text", ".dat", ".out", ".tmp", ".bak", ".old", ".orig"}

// The complete, EXPLICIT list of extensions in text_exts.txt that deliberately
// resolve to no lexer: `.txt` is generic (a sniff may still color one), and `.py`
// has a name and no grammar that fits it (see FILE_TYPES). lexcoveragetest
// asserts every extension in text_exts.txt has a lexer or is listed here.
DELIBERATELY_PLAIN_EXTS := []string{".txt"}

Ext_Strength :: enum u8 {
	Generic,
	Known,
}

// The type an extension names, or ok=false when it names none (unknown or
// generic). Also what a markdown fence's info string is resolved through, so a
// ```rust fence and a `.rs` file share one row.
@(optimization_mode = "favor_size")
file_type_for_ext :: proc(ext: string) -> (t: File_Type, ok: bool) {
	if ext == "" {return}
	for e in EXT_TYPES {
		if strings.equal_fold(ext, e.ext) {return e.type, true}
	}
	return
}

// Is the extension a rotation suffix -- `.1`, `.20261209`, `.2026-12-09` -- that
// hides the real one? `app.log.1` is a log.
@(private = "file")
ext_is_rotation :: proc(ext: string) -> bool {
	if len(ext) < 2 {return false}
	digits := 0
	for i in 1 ..< len(ext) {
		c := ext[i]
		if c >= '0' && c <= '9' {digits += 1;continue}
		if c == '-' && i > 1 {continue}
		return false
	}
	return digits == len(ext) - 1 || (digits == 8 && len(ext) == 11) // .2026-12-09
}

// The type a path's NAME implies, and whether that is Known or Generic.
//
// The basename is checked first (dotfiles), then the extension after one
// rotation suffix is stripped. An empty path, a dotfile with no rule, an unknown
// extension and a GENERIC_EXTS one are all Generic: the content decides.
@(optimization_mode = "favor_size")
file_type_for_path :: proc(path: string) -> (t: File_Type, strength: Ext_Strength) {
	if path == "" {return}
	name := path
	if s := strings.last_index_any(path, "\\/"); s >= 0 {name = path[s + 1:]}
	// A language definition's `filenames` / `extensions` come first: a user's
	// definition may claim a built-in extension, and the
	// built-in DATA definitions claim their own (`Dockerfile`, `.py`).
	{
		ext := ""
		if dot := base.find_last_byte(name, '.'); dot > 0 {ext = name[dot:]}
		if lt, lok := langs_claim_path(name, ext); lok {return lt, .Known}
	}
	for b in BASENAME_TYPES {
		if strings.equal_fold(name, b.name) {return b.type, .Known}
	}
	if len(name) > 5 && strings.equal_fold(name[:5], ".env.") {return .Env, .Known}
	dot := base.find_last_byte(name, '.')
	if dot <= 0 {return}
	ext := name[dot:]
	if ext_is_rotation(ext) {
		stem := name[:dot]
		d2 := base.find_last_byte(stem, '.')
		if d2 <= 0 {return}
		ext = stem[d2:]
	}
	for g in GENERIC_EXTS {
		if strings.equal_fold(ext, g) {return}
	}
	if ft, ok := file_type_for_ext(ext); ok {return ft, .Known}
	return
}

// Is this file a page by its name? For a tab whose file is not read yet (tab_later.odin),
// which has no type until then.
file_named_html :: proc(path: string) -> bool {
	t, _ := file_type_for_path(path)
	return t == .Html
}

// THE ONLY READER. A nil document (no tab) is Plain.
doc_file_type :: #force_inline proc(doc: ^Document) -> File_Type {return doc.file_type if doc != nil else .Plain}

@(optimization_mode = "favor_size")
doc_type_info :: #force_no_inline proc(doc: ^Document) -> ^Type_Info {return &FILE_TYPES[doc_file_type(doc)]}

// The lexer for the document's type (nil when it has none), whether it carries
// state across lines, and the resync anchor and validator. See FILE_TYPES.
doc_lexer :: proc(doc: ^Document) -> (lexer: Lexer_Proc, stateful: bool, resync_anchor: string, resync_validate: Resync_Validate_Proc) {
	langs_ensure()
	info := doc_type_info(doc)
	return info.lexer, info.stateful, info.resync_anchor, info.resync_validate
}

Resolve_Why :: enum u8 {
	Open,
	Reload,
	Path_Changed,
	Appended,
	Pasted_Into_Empty,
	Restored,
	// The language definitions were reloaded (langs.odin): a claim or a [detect]
	// may now say something different. Unattended, like a reload.
	Langs_Changed,
}

// THE ONLY RESOLVER: decide the type from the precedence rule and hand it to
// doc_type_set. Called inside the constructors (doc_open, doc_from_content) and at
// the events the file header lists -- never on an edit.
//
// `fresh` (Pasted_Into_Empty only): the tab was never typed in. Only then may the
// content be called Markdown, and `md` reports that it was, so the caller can say
// so.
@(optimization_mode = "favor_size")
doc_type_resolve :: proc(doc: ^Document, why: Resolve_Why, fresh := false) -> (md: bool) {
	when NEWTPAD_TESTS && HTML_VIEW {doc_type_resolve_count += 1} // htmlshadowtest: the shadow never resolves
	if doc == nil || doc.kind != .Text {return}
	// A careful start (start_watch.odin): everything is plain text, unless the user says.
	if start_careful() && doc.type_src != .User {
		doc_type_set(doc, .Plain, .Default)
		return
	}
	// 1. The user's answer (or a remembered one) stands, across a reload and an
	//    append. A Save As to an extension that names a DIFFERENT type drops it:
	//    `notes.txt` forced to CSV and saved as `notes.json` is JSON.
	if doc.type_src == .User || doc.type_src == .Remembered {
		if why != .Path_Changed {return}
		t, strength := file_type_for_path(doc.path)
		if strength != .Known || t == doc.file_type {
			// The answer moves with the file: remembered under its new name too.
			// A failed write costs only the memory, never this session's type.
			_ = type_memory_set(doc.path, doc.file_type)
			return
		}
	}
	// 2. A choice remembered for this path, from an earlier session.
	if doc.path != "" && why != .Appended && why != .Pasted_Into_Empty {
		if rt, ok := type_memory_lookup(doc.path); ok {
			doc_type_set(doc, rt, .Remembered)
			return
		}
	}
	// 3. A known extension. Sniffing never overrules one.
	t, strength := file_type_for_path(doc.path)
	if doc.path != "" && strength == .Known {
		// A log FORMAT is a kind of log: `.log` names the family, and a
		// definition the USER wrote may say which member. A refinement, not a
		// guess about the family, so it is recorded as Sniffed and never changes
		// a view (logs have none). The built-in formats (IIS, access log, syslog)
		// are NOT asked: side by side with the Log lexer they lost its level and
		// number colors and outranked rules.txt,
		// so they are a Set File Type choice, never a silent re-type.
		if t == .Log && why != .Appended {
			if lt, lok := langs_detect(doc, user_only = true); lok {
				doc_type_set(doc, lt, .Sniffed)
				return
			}
		}
		doc_type_set(doc, t, .Extension)
		return
	}
	// 4. A generic name: the content decides -- but only at the events that may
	//    change the answer, and an append only while the last look had too little
	//    to go on (doc_type_append_resniffs).
	if why == .Appended && !doc_type_append_resniffs(doc) {return}
	// Once: an untitled buffer still at its default whose last look saw nothing.
	if why == .Pasted_Into_Empty && (doc.path != "" || doc.type_src != .Default || doc.type_sniff.lines > 0) {return}
	prev_src := doc.type_src
	r := doc_type_sniff(doc)
	doc.type_sniff = r
	st, decided := file_type_from_sniff(r)
	// A definition's [detect] outranks the built-in sniffers:
	// a user who wrote a log format for their `.txt` logs means it. A content
	// that is already a Log is refined only by the user's definitions, as `.log`
	// is above.
	if lt, lok := langs_detect(doc, user_only = decided && st == .Log); lok {st, decided = lt, true}
	// Markdown, the one type sniff_type never names: only at the first paste into
	// an untitled tab nobody has typed in, only when nothing above decided, and
	// only on two distinct strong marks (base.sniff_markdown). Recorded as
	// Sniffed like any content verdict: it is not learned, enters no view, and
	// File Type... overrides it.
	if !decided && why == .Pasted_Into_Empty && fresh && doc_type_markdown_sniff(doc) {
		st, decided, md = .Markdown, true, true
	}
	unattended := why == .Reload || why == .Appended || why == .Path_Changed || why == .Langs_Changed
	if !decided {st = .Plain}
	if unattended && prev_src == .Sniffed {
		// 5. A look with too little to go on keeps the decision it would overturn.
		//    "Too little" is the sniffer's own `undecided` (a long-lined sample),
		//    AND a whole file shorter than base.SNIFF_MIN_RECORDS lines that says
		//    nothing: a CSV caught half-rewritten, a log just truncated to empty by
		//    rotation. Both are WHOLE, so the sniffer cannot call them undecided --
		//    it saw everything there was -- but what it saw is a moment, not the
		//    file, and the first version dropped a sniffed CSV to Plain Text there
		//    and threw the grid away with it.
		if !decided && (r.undecided || r.lines < base.SNIFF_MIN_RECORDS) {return}
		// 6. A GUESS NEVER CHANGES THE VIEW. A re-sniff that would make the view
		//    on screen impossible -- the grid on a type with no delimiter, a
		//    markdown view on a type that is not markdown -- keeps the type the
		//    view was opened on. The user chose the grid; a reload is not the user.
		//    Only a type that the user or the file's name gives may take a view
		//    away (doc_type_set, from doc_type_set_user and a Save As).
		if doc_type_view_blocks(doc, st) {return}
	}
	if decided {
		doc_type_set(doc, st, .Sniffed)
		return
	}
	// 7. Nothing.
	doc_type_set(doc, .Plain, .Default)
	return
}

// Would the view `doc` is showing be impossible under type `t`? Untitled buffers
// allow every view, so never.
@(optimization_mode = "favor_size")
doc_type_view_blocks :: proc(doc: ^Document, t: File_Type) -> bool {
	if doc.path == "" {return false}
	info := &FILE_TYPES[t]
	return (doc.table && info.delim == 0) || (doc.md_mode != .Off && info.reader == .None)
}

// The user's answer: Set File Type. It outranks everything until they pick
// "Detect from content" (doc_type_detect), and it is remembered for the file's
// path. `remembered` is false only when that write failed -- the type still
// applies for this session, and the caller says so.
@(optimization_mode = "favor_size")
doc_type_set_user :: proc(doc: ^Document, t: File_Type) -> (remembered: bool) {
	if doc == nil || doc.kind != .Text {return true}
	doc_type_set(doc, t, .User)
	if doc.path == "" {return true} // nothing to key it on
	return type_memory_set(doc.path, t)
}

// "Detect from content": forget the user's answer -- here and in the store --
// and resolve as if opening.
@(optimization_mode = "favor_size")
doc_type_detect :: proc(doc: ^Document) -> (remembered: bool) {
	if doc == nil || doc.kind != .Text {return true}
	remembered = true
	if doc.path != "" {remembered = type_memory_set(doc.path, nil)}
	doc.type_src = .Default
	doc.type_sniff = {}
	doc_type_resolve(doc, .Open)
	return
}

// Did someone NAME this type -- the file's extension, the user, or the user's
// remembered choice -- rather than the content suggest it? Views that act on
// their own (the learned grid/preview defaults, and learning them) key on this.
doc_type_is_named :: proc(doc: ^Document) -> bool {
	return doc.type_src == .Extension || doc.type_src == .User || doc.type_src == .Remembered
}

// Should an append re-run the sniff? Only on a generic-named file whose last
// verdict was "nothing" from a sample that was the WHOLE file and too short to
// judge (fewer than base.SNIFF_MIN_RECORDS lines) -- an empty log that starts
// filling. Once the sample is long enough, or the file outgrows the sniff window
// (its head no longer changes on append), the decision has landed and stays.
doc_type_append_resniffs :: proc(doc: ^Document) -> bool {
	return doc.type_src == .Default && !doc.type_sniff.undecided && doc.type_sniff.lines < base.SNIFF_MIN_RECORDS
}

// The content verdict on the document's first base.SNIFF_TYPE_BYTES. Read through
// pt_read, which a file source can refuse (zero-filled, pt.fault), and over the
// DECODED buffer: a BOM is already gone and UTF-16 already transcoded. A
// multi-GB file costs exactly what a 64 KiB one does.
@(optimization_mode = "favor_size")
doc_type_sniff :: proc(doc: ^Document) -> base.Sniff_Result {
	n := min(base.SNIFF_TYPE_BYTES, doc.pt.length)
	buf := make([]u8, n)
	defer delete(buf)
	got := base.pt_read(&doc.pt, 0, buf)
	return base.sniff_type(buf[:got], doc.pt.length <= base.SNIFF_TYPE_BYTES)
}

// Does the head read as Markdown (base.sniff_markdown's two-mark rule)? The same
// bounded, decoded read as doc_type_sniff.
@(optimization_mode = "favor_size")
doc_type_markdown_sniff :: proc(doc: ^Document) -> bool {
	n := min(base.SNIFF_TYPE_BYTES, doc.pt.length)
	buf := make([]u8, n)
	defer delete(buf)
	got := base.pt_read(&doc.pt, 0, buf)
	return card(base.sniff_markdown(buf[:got], doc.pt.length <= base.SNIFF_TYPE_BYTES)) >= base.SNIFF_MD_MIN_MARKS
}

// The type a content verdict names, or ok=false for Unknown.
@(optimization_mode = "favor_size")
file_type_from_sniff :: proc(r: base.Sniff_Result) -> (t: File_Type, ok: bool) {
	switch r.kind {
	case .Unknown:
		return .Plain, false
	case .Delimited:
		switch r.delim {
		case ',':
			return .Csv, true
		case '\t':
			return .Tsv, true
		case ';':
			return .Csv_Semicolon, true
		case '|':
			return .Psv, true
		}
		return .Plain, false
	case .Log:
		return .Log, true
	case .Json:
		return .Json, true
	case .Xml:
		return .Xml, true
	case .Html:
		return .Html, true
	case .Yaml:
		return .Yaml, true
	case .Ini:
		return .Ini, true
	case .Shell:
		return .Shell, true
	case .PowerShell:
		return .PowerShell, true
	case .Python:
		return .Python, true
	case .Batch:
		return .Batch, true
	case .JavaScript:
		return .JavaScript, true
	}
	return .Plain, false
}

// THE ONLY WRITER. Every consequence of a type changing lives here, because this
// is the only place it can change:
//   - a different lexer restarts the background lex index (lex_index_valid would
//     otherwise reject the old one forever -- the registered HIGH pattern);
//   - a grid on a type that is no longer delimited is left (an untitled buffer
//     keeps "any view allowed"); a grid whose delimiter changed is re-delimited,
//     with its sort, filter and fitted widths dropped, since every one of them
//     names columns of the old split;
//   - a markdown view on a type that is no longer markdown is turned off.
// Views are never ENTERED here: choosing CSV offers Ctrl+T, it does not press it.
@(optimization_mode = "favor_size")
doc_type_set :: proc(doc: ^Document, t: File_Type, src: Type_Source) -> (changed: bool) {
	old := doc.file_type
	doc.type_src = src
	if old == t {return false}
	doc.file_type = t
	ni := &FILE_TYPES[t]
	if FILE_TYPES[old].lexer != ni.lexer {lex_index_restart(doc)}
	if doc.table {
		if ni.delim == 0 {
			if doc.path != "" {leave_table_view(doc)}
		} else if ni.delim != doc.table_delim {
			table_edit_settle(doc)
			doc.table_delim = ni.delim
			table_view_reset(doc)
			clear(&doc.table_widths)
			table_user_widths_clear(doc)
		}
	}
	if doc.md_mode != .Off && ni.reader == .None && doc.path != "" {
		doc.md_mode = .Off
		if block_active(doc) {block_clear(doc)}
	}
	// The HTML reader's state belongs to the Html reader only.
	if doc.html != nil && ni.reader != .Html {html_view_free(doc)}
	return true
}

// Stop, clear and restart the background lex index for the document's current
// lexer. Only for a document that has been ACTIVATED (its line index started --
// app_activate starts both): one inside a constructor, before it is boxed,
// starts lazily on activation against whatever lexer it has by then. An
// activated document whose old lexer was stateless has no index running, and
// still needs one started for a stateful new lexer -- the seam test caught
// exactly that (.txt -> Markdown left the index unbuilt).
//
// Only over an UNEDITED buffer. The worker scans `doc.original` and stamps the
// current revision, so starting it after an edit would publish states for text
// the buffer no longer holds as valid; an edited document resyncs, as it
// already does after any edit.
lex_index_restart :: proc(doc: ^Document) {
	if doc.idx.th == nil && doc.lex_idx.th == nil {return}
	lex_index_stop(doc)
	clear(&doc.lex_idx.line_starts)
	clear(&doc.lex_idx.states)
	clear(&doc.lex_idx.opens)
	doc.lex_idx.done = false
	doc.lex_idx.cancel = false
	doc.lex_idx.fault = false
	doc.lex_idx.scanned = 0
	if base.pt_is_original(&doc.pt) {lex_index_start(doc)}
}

// Is the document delimited text the grid can show? An untitled buffer is allowed
// into any view -- you don't know what it will become. Read by doc_can_table.
@(optimization_mode = "favor_size")
doc_is_tabular :: proc(doc: ^Document) -> bool {
	return doc != nil && (doc.path == "" || FILE_TYPES[doc.file_type].delim != 0)
}

Reader_Kind :: enum u8 {
	None,
	Markdown,
	Html,
}

// THE ONE place a type becomes a reader. An untitled
// buffer whose row has none reads as Markdown: you don't know what it will become.
@(optimization_mode = "favor_size")
doc_reader :: proc(doc: ^Document) -> Reader_Kind {
	if doc == nil {return .None}
	r := FILE_TYPES[doc.file_type].reader
	if r == .None && doc.path == "" {
		// ...but not a page, which v0.143.15 showed as one: Markdown would show its source.
		if !HTML_VIEW && doc.file_type == .Html {return .None}
		return .Markdown
	}
	return r
}

// Do the markdown views fit it? Untitled buffers, as above.
doc_is_markdownish :: proc(doc: ^Document) -> bool {
	return doc_reader(doc) != .None
}

// The formatter Format Document runs: the TYPE's, and when the type has none, the
// first non-space byte of the buffer. The fallback is the original request --
// the owner asked for Format Document with a `.log` that is one enormous JSON line --
// and it covers a scratch buffer pasted from a terminal.
//
// The type wins over content, so a `.json` whose first byte is junk still gets the
// JSON formatter and therefore the JSON error message pointing at the byte that is
// wrong.
//
// CSS has no distinctive first character, so it is reached by type only. HTML and
// XML both begin with '<' and the fallback cannot tell them apart; guessing toward
// .Xml for an HTML file is the dangerous direction (xml_format will lay out a
// `<div>` full of `<span>`s and change what the page renders), so the fallback
// picks .Xml only for an untyped blob of tags, where the XML rules are correct for
// XML and merely conservative for anything else.
@(optimization_mode = "favor_size")
format_kind_for :: proc(doc: ^Document) -> Format_Kind {
	if doc == nil || doc.kind != .Text {return .None}
	if f := FILE_TYPES[doc.file_type].formatter; f != .None {return f}
	// Content, from the first non-space byte. A bounded read: the answer is one
	// character and a multi-GB file must not be walked to find it.
	buf: [64]u8
	n := base.pt_read(&doc.pt, 0, buf[:min(len(buf), doc.pt.length)])
	for i in 0 ..< n {
		switch buf[i] {
		case ' ', '\t', '\r', '\n':
			continue
		case '{', '[':
			return .Json
		case '<':
			return .Xml
		case:
			return .None
		}
	}
	return .None
}

// --- Remembered choices ----------------------------------------------------------
//
// A user's Set File Type, remembered per file in `filetypes.txt` beside the
// session (session_root, so it honors NEWTPAD_SESSION_DIR and is SHARED by a
// torn-off window's process rather than split per window). Its own file, not a
// session field: the session format is not bumped by this feature.
//
//   newtpad-filetypes 1
//   <key> <path...>
//
// Most recently SET first; the path is last because it may hold spaces (the
// session.txt convention), and the type is stored by FILE_TYPES[t].key, never by
// enum integer, so reordering File_Type cannot retype anyone's files.
//
// THE CACHE RULE: the in-memory copy is good only while the FILE is unchanged.
// Every lookup (open, reload, restore) and every set first compares the file's
// stamp with the one it was read at, and reads it again when they differ -- so a
// choice made in another window is honored here at the next open, not at the
// next restart. A set re-reads unconditionally, applies its one change, moves the
// entry to the front, evicts past TYPE_MEMORY_MAX (oldest set first) and writes
// atomically (plat.file_write_atomic: a temp file and a rename, never a torn
// file). Two windows setting at the same instant can still race between one's
// read and its rename; the loser's ONE entry is lost and nothing is corrupted,
// which typememtest drives with two stores alternating in one process.
// TOLERANT: an unreadable or corrupt file is an empty store; an unknown type key
// drops only its line; a NEWER format version is ignored on read and never
// overwritten (the write refuses, so an older build cannot destroy it).
//
// KEYED BY IDENTITY, then compared case-insensitively ('/' and '\' alike): the
// path goes through plat.path_identity first, so `\\?\C:\x.txt`,
// `C:\PROGRA~1\x.txt` and the long spelling are one entry. A file moved outside
// Newtpad loses its entry and is sniffed again. Paths are STORED in identity form,
// so reading the file back needs only the fold.
TYPE_MEMORY_MAX :: 512
TYPE_MEMORY_HEADER :: "newtpad-filetypes 1"

Type_Memory_Entry :: struct {
	key:  string, // type_memory_fold(identity), heap
	path: string, // identity form, heap
	type: File_Type,
	// A `lang:<id>` key no loaded definition answers to (heap; "" otherwise): kept
	// VERBATIM, so a definition that is broken for a while -- or a file not yet
	// in the folder -- does not erase every choice made with it at the next write.
	// It resolves again the moment the definition loads.
	raw:  string,
}

// One store: the parsed file and the stamp it was parsed at. The product has one,
// g_type_memory; typememtest makes two over one file to play two windows.
Type_Memory :: struct {
	entries: [dynamic]Type_Memory_Entry,
	stamp:   plat.File_Stamp, // the file's stamp when `entries` was read
	read:    bool,
	file:    string, // "" = session_root()'s filetypes.txt; a test names its own (not owned)
}

@(private = "file")
g_type_memory: Type_Memory

// The comparison key: identity form, separators unified, ASCII case folded. NTFS
// names are case-insensitive, and a path typed with the other case is the same
// file.
type_memory_key :: proc(path: string, allocator := context.temp_allocator) -> string {
	return type_memory_fold(plat.path_identity(path), allocator)
}

@(private = "file")
@(optimization_mode = "favor_size")
type_memory_fold :: proc(path: string, allocator := context.temp_allocator) -> string {
	b := make([]u8, len(path), allocator)
	if len(b) != len(path) {return ""} // no memory: a key that no file has
	for i in 0 ..< len(path) {
		c := path[i]
		if c == '/' {c = '\\'}
		if c >= 'A' && c <= 'Z' {c += 32}
		b[i] = c
	}
	return string(b)
}

// Where the product's store lives. A headless test mode run without
// NEWTPAD_SESSION_DIR has NO store: statusbartest once wrote a "fixture.txt" entry
// into the user's real filetypes.txt through doc_type_set_user, and refusing here
// is what makes that class impossible rather than merely fixed once.
type_memory_file :: proc() -> (string, bool) {
	when NEWTPAD_TESTS {
		if headless_store_refused() {return "", false}
	}
	dir, ok := session_root()
	if !ok {return "", false}
	return strings.concatenate({dir, "\\filetypes.txt"}, context.temp_allocator), true
}

@(private = "file")
type_memory_path :: proc(m: ^Type_Memory) -> (string, bool) {
	if m.file != "" {return m.file, true}
	return type_memory_file()
}

@(private = "file")
@(optimization_mode = "favor_size")
type_memory_free :: proc(list: ^[dynamic]Type_Memory_Entry) {
	for e in list {
		delete(e.key)
		delete(e.path)
		delete(e.raw)
	}
	clear(list)
}

// Parse `path` into `out` (heap strings). newer=true: a format this build does
// not know, which the caller must leave alone.
@(private = "file")
@(optimization_mode = "favor_size")
type_memory_read :: proc(path: string, out: ^[dynamic]Type_Memory_Entry) -> (newer: bool) {
	data, rok := plat.file_read_all(path, context.temp_allocator)
	if !rok {return false}
	text := string(data)
	first := true
	for line in strings.split_lines_iterator(&text) {
		l := strings.trim_right(line, "\r")
		if first {
			first = false
			if l == TYPE_MEMORY_HEADER {continue}
			if strings.has_prefix(l, "newtpad-filetypes ") {return true}
			return false // not ours, or corrupt: an empty store
		}
		sp := base.find_byte(l, ' ')
		if sp <= 0 || sp == len(l) - 1 {continue}
		key, p := l[:sp], l[sp + 1:]
		t, known := file_type_from_key(key)
		keep_raw := !known && strings.has_prefix(key, "lang:")
		if !known && !keep_raw {continue}
		k := type_memory_fold(p, context.temp_allocator)
		dup := false
		for e in out {if e.key == k {dup = true}}
		if dup || len(out) >= TYPE_MEMORY_MAX {continue}
		append(out, Type_Memory_Entry{strings.clone(k), strings.clone(p), t, strings.clone(key) if keep_raw else ""})
	}
	return false
}

@(optimization_mode = "favor_size")
file_type_from_key :: proc(key: string) -> (File_Type, bool) {
	langs_ensure()
	if key == "" {return .Plain, false}
	for info, t in FILE_TYPES {
		if info.key == key {return t, true}
	}
	return .Plain, false
}

// Bring `m` up to the file: read it when never read, or when its stamp moved.
@(private = "file")
type_memory_sync :: proc(m: ^Type_Memory) {
	file, ok := type_memory_path(m)
	if !ok {
		if !m.read {m.read = true} // no store: an empty one, read once
		return
	}
	st := plat.file_stamp(file)
	if m.read && st == m.stamp {return}
	type_memory_free(&m.entries)
	type_memory_read(file, &m.entries)
	m.stamp, m.read = st, true
}

// Forget the in-memory copy; the next lookup reads the file again. Tests.
type_memory_reset :: proc() {type_memory_drop(&g_type_memory)}

type_memory_drop :: proc(m: ^Type_Memory) {
	type_memory_free(&m.entries)
	delete(m.entries)
	m.entries = nil
	m.read = false
	m.stamp = {}
}

type_memory_lookup :: proc(path: string) -> (File_Type, bool) {return type_memory_lookup_in(&g_type_memory, path)}

type_memory_lookup_in :: proc(m: ^Type_Memory, path: string) -> (File_Type, bool) {
	if path == "" {return .Plain, false}
	type_memory_sync(m)
	k := type_memory_key(path)
	for e in m.entries {
		if e.key != k {continue}
		if e.raw != "" {return file_type_from_key(e.raw)} // a definition not loaded right now
		return e.type, true
	}
	return .Plain, false
}

// Remember `t` for `path` (nil forgets it). Re-reads the file first, so another
// window's entries survive. Returns false when the store could not be written --
// the caller's type still applies for this session.
@(optimization_mode = "favor_size")
type_memory_set :: proc(path: string, t: Maybe(File_Type)) -> bool {return type_memory_set_in(&g_type_memory, path, t)}

type_memory_set_in :: proc(m: ^Type_Memory, path: string, t: Maybe(File_Type)) -> bool {
	if path == "" {return true}
	file, ok := type_memory_path(m)
	if !ok {return false}
	fresh := make([dynamic]Type_Memory_Entry)
	defer {type_memory_free(&fresh);delete(fresh)}
	st := plat.file_stamp(file)
	if type_memory_read(file, &fresh) {return false} // a newer build's file: leave it be
	id := plat.path_identity(path)
	k := type_memory_fold(id)
	for e, i in fresh {
		if e.key == k {
			delete(e.key)
			delete(e.path)
			delete(e.raw)
			ordered_remove(&fresh, i)
			break
		}
	}
	if nt, has := t.?; has {
		inject_at(&fresh, 0, Type_Memory_Entry{strings.clone(k), strings.clone(id), nt, ""})
	}
	for len(fresh) > TYPE_MEMORY_MAX {
		last := pop(&fresh)
		delete(last.key)
		delete(last.path)
		delete(last.raw)
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, TYPE_MEMORY_HEADER)
	strings.write_byte(&b, '\n')
	for e in fresh {
		strings.write_string(&b, e.raw if e.raw != "" else FILE_TYPES[e.type].key)
		strings.write_byte(&b, ' ')
		strings.write_string(&b, e.path)
		strings.write_byte(&b, '\n')
	}
	wrote := plat.file_write_atomic(file, transmute([]u8)strings.to_string(b))
	// The in-memory copy takes the change whether or not the write landed, so a
	// failed write still honors the choice for this session. Its stamp is the
	// file's as it now stands when the write landed (so the next lookup does not
	// re-read our own write), and the pre-read one when it did not (so a later
	// change by anyone else is still noticed).
	type_memory_free(&m.entries)
	for e in fresh {append(&m.entries, Type_Memory_Entry{strings.clone(e.key), strings.clone(e.path), e.type, strings.clone(e.raw) if e.raw != "" else ""})}
	m.stamp = plat.file_stamp(file) if wrote else st
	m.read = true
	return wrote
}