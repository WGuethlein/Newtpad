// Layer: program -- a document's FILE TYPE: what it is, which is what drives its
// colouring, which views it is offered, what Format Document runs and what the
// status bar's language cell says.
//
// ONE PRODUCER, ONE TABLE (docs/superpowers/specs/2026-12-09-file-type-design.md,
// known bug 6). The type is a FIELD, `doc.file_type`, resolved at a handful of
// events and then read. `doc_file_type` is the only reader and `doc_type_set` the
// only writer; FILE_TYPES (highlight.odin) is the one table every consumer reads
// a row of. Nothing outside this file looks at a document's extension to decide
// what it is -- filetypeseamtest holds that by source text.
//
// What it replaced: five extension lists, each consulted by its own consumer on
// every call -- the lexer table, the status cell's name table, the grid's four
// tabular extensions, the markdown extensions and the formatter lists -- which
// disagreed with each other (audit 09-12) and could never say anything about a
// `.txt`, because an extension was the only input any of them had.
//
// PRECEDENCE, implemented once in doc_type_resolve:
//   user choice > remembered choice > known extension > content sniff (generic
//   extensions only) > Plain.
//
// WHEN IT RUNS: open, reload, a path change (Save As), restore, the first paste
// into an empty untitled buffer, and an append to a file whose sniff had too
// little to go on. NEVER on an edit: a type that followed typing would flicker the
// status cell, the menu rows and the colouring, and every lexer change rebuilds
// the lex index (lex_index_valid compares lexers).
package main

import "core:strings"
import base "src:base"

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
	Python, // name only: no lexer fits
	Sass, // name only, and formatter .None (audit 05-02: the CSS formatter flattened it)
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
	markdown:        bool, // the Ctrl+M views fit it
	formatter:       Format_Kind, // .None: Format Document falls back to the first-byte sniff
	sniffable:       bool, // content sniffing can produce it (asserted by filetypeseamtest)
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
	{".vue", .Html},
	{".svelte", .Html},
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
	{".bat", .Batch},
	{".cmd", .Batch},
	{".ps1", .PowerShell},
	{".c", .C},
	{".h", .C},
	{".cpp", .Cpp},
	{".hpp", .Cpp},
	{".cc", .Cpp},
	{".cs", .CSharp},
	{".java", .Java},
	{".js", .JavaScript},
	{".ts", .TypeScript},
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
// resolve to no lexer: `.txt` is generic (a sniff may still colour one), and `.py`
// has a name and no grammar that fits it (see FILE_TYPES). lexcoveragetest
// asserts every extension in text_exts.txt has a lexer or is listed here.
DELIBERATELY_PLAIN_EXTS := []string{".txt", ".py"}

Ext_Strength :: enum u8 {
	Generic,
	Known,
}

// The type an extension names, or ok=false when it names none (unknown or
// generic). Also what a markdown fence's info string is resolved through, so a
// ```rust fence and a `.rs` file share one row.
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
file_type_for_path :: proc(path: string) -> (t: File_Type, strength: Ext_Strength) {
	if path == "" {return}
	name := path
	if s := strings.last_index_any(path, "\\/"); s >= 0 {name = path[s + 1:]}
	for b in BASENAME_TYPES {
		if strings.equal_fold(name, b.name) {return b.type, .Known}
	}
	if len(name) > 5 && strings.equal_fold(name[:5], ".env.") {return .Env, .Known}
	dot := strings.last_index_byte(name, '.')
	if dot <= 0 {return}
	ext := name[dot:]
	if ext_is_rotation(ext) {
		stem := name[:dot]
		d2 := strings.last_index_byte(stem, '.')
		if d2 <= 0 {return}
		ext = stem[d2:]
	}
	for g in GENERIC_EXTS {
		if strings.equal_fold(ext, g) {return}
	}
	if ft, ok := file_type_for_ext(ext); ok {return ft, .Known}
	return
}

// THE ONLY READER. A nil document (no tab) is Plain.
doc_file_type :: #force_inline proc(doc: ^Document) -> File_Type {return doc.file_type if doc != nil else .Plain}

doc_type_info :: proc(doc: ^Document) -> ^Type_Info {return &FILE_TYPES[doc_file_type(doc)]}

// The lexer for the document's type (nil when it has none), whether it carries
// state across lines, and the resync anchor and validator. See FILE_TYPES.
doc_lexer :: proc(doc: ^Document) -> (lexer: Lexer_Proc, stateful: bool, resync_anchor: string, resync_validate: Resync_Validate_Proc) {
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
}

// THE ONLY RESOLVER: decide the type from the precedence rule and hand it to
// doc_type_set. Called inside the constructors (doc_open, doc_from_content) and at
// the events the file header lists -- never on an edit.
doc_type_resolve :: proc(doc: ^Document, why: Resolve_Why) {
	if doc == nil || doc.kind != .Text {return}
	// 1. The user's answer (or a remembered one) stands, across a reload and an
	//    append. A Save As to an extension that names a DIFFERENT type drops it:
	//    `notes.txt` forced to CSV and saved as `notes.json` is JSON.
	if doc.type_src == .User || doc.type_src == .Remembered {
		if why != .Path_Changed {return}
		t, strength := file_type_for_path(doc.path)
		if strength != .Known || t == doc.file_type {return}
	}
	// 3. A known extension.
	t, strength := file_type_for_path(doc.path)
	if doc.path != "" && strength == .Known {
		doc_type_set(doc, t, .Extension)
		return
	}
	// 6. Nothing.
	doc_type_set(doc, .Plain, .Default)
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
	if doc.md_mode != .Off && !ni.markdown && doc.path != "" {
		doc.md_mode = .Off
		if block_active(doc) {block_clear(doc)}
	}
	return true
}

// Stop, clear and restart the background lex index for the document's current
// lexer. Only when one is RUNNING: a document whose index was never started (every
// document inside a constructor, before it is boxed) starts it lazily on
// activation, against whatever lexer it has by then.
lex_index_restart :: proc(doc: ^Document) {
	if doc.lex_idx.th == nil {return}
	lex_index_stop(doc)
	clear(&doc.lex_idx.line_starts)
	clear(&doc.lex_idx.states)
	clear(&doc.lex_idx.opens)
	doc.lex_idx.done = false
	doc.lex_idx.cancel = false
	doc.lex_idx.fault = false
	doc.lex_idx.scanned = 0
	lex_index_start(doc)
}

// Is the document delimited text the grid can show? An untitled buffer is allowed
// into any view -- you don't know what it will become. Read by doc_can_table.
doc_is_tabular :: proc(doc: ^Document) -> bool {
	return doc != nil && (doc.path == "" || FILE_TYPES[doc.file_type].delim != 0)
}

// Do the markdown views fit it? Untitled buffers, as above.
doc_is_markdownish :: proc(doc: ^Document) -> bool {
	return doc != nil && (doc.path == "" || FILE_TYPES[doc.file_type].markdown)
}

// The formatter Format Document runs: the TYPE's, and when the type has none, the
// first non-space byte of the buffer. The fallback is the original request --
// Wyatt asked for Format Document with a `.log` that is one enormous JSON line --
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
