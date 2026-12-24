// Layer: program — dispatch from a document's file TYPE (filetype.odin) to a
// base-layer lexer through FILE_TYPES below, and the map from a lexer's
// Token_Kind to this layer's Color_Role.
//
// Both tables are DATA — an extension list, an indexed switch that is really
// just a lookup table — never a decision tree that grows a branch per lexer.
// See the project rules "commands declared once" rule for [Command_Id]Command; the
// same shape applies here, just without the #assert-on-length machinery
// (there is no fixed "one entry per lexer" invariant to violate the way
// there is for commands).
//
// base must never import this file, or anything above base — lex.odin's
// header comment carries the actual rule; this file is where the mapping
// that rule exists to protect actually lives.
package main

import "core:slice"
import base "src:base"
import plat "src:platform"

// Every lexer in the table speaks this shape: a line's raw bytes plus the
// Lex_State the previous line ended in, producing tokens plus the state THIS
// line ends in. Task 3 added the state parameter/result — lex_log and
// lex_json (line-local, Task 1/2) never look at state_in and always return
// .Normal, via the two adapters below, so neither file was rewritten to grow
// a state it doesn't have. lex_xml (base/lex_xml.odin) is the first real
// consumer: its signature already matches this exactly, so it needs no
// adapter of its own.
Lexer_Proc :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State)

@(private = "file")
lex_log_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_log(line, out), .Normal
}

@(private = "file")
lex_json_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_json(line, out), .Normal
}

// A resync candidate's validity check: given the single physical line that
// contains it and the offset just past the anchor within that line, is the
// state right after that offset trustworthy as .Normal? nil means "trust the
// anchor unconditionally" (XML's historical behavior — sound for "-->" only
// because Lex_State has nothing else it could be there; see EXT_LEXERS's
// comment). See base.lex_c_resync_valid for why the C-family entries below
// need this and XML doesn't.
Resync_Validate_Proc :: proc(line: []u8, candidate_end: int) -> bool

// Task 4: one grammar (base.lex_c), eleven keyword sets. Each extension gets
// its own tiny pair of adapters — one binding the keyword set to lex_c's
// Lexer_Proc shape, one binding it to lex_c_resync_valid's — mirroring
// lex_log_adapt/lex_json_adapt's existing shape exactly. See lex_c.odin's
// header and its per-language keyword tables (C_KW, CPP_KW, ...) for what
// each language actually gets and where each keyword list came from.
@(private = "file")
lex_c_c_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.C_KW, out)
}
@(private = "file")
lex_c_c_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.C_KW, line, candidate_end)}

@(private = "file")
lex_c_cpp_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.CPP_KW, out)
}
@(private = "file")
lex_c_cpp_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.CPP_KW, line, candidate_end)}

@(private = "file")
lex_c_cs_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.CS_KW, out)
}
@(private = "file")
lex_c_cs_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.CS_KW, line, candidate_end)}

@(private = "file")
lex_c_java_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.JAVA_KW, out)
}
@(private = "file")
lex_c_java_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.JAVA_KW, line, candidate_end)}

@(private = "file")
lex_c_js_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.JS_KW, out)
}
@(private = "file")
lex_c_js_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.JS_KW, line, candidate_end)}

@(private = "file")
lex_c_ts_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.TS_KW, out)
}
@(private = "file")
lex_c_ts_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.TS_KW, line, candidate_end)}

@(private = "file")
lex_c_go_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.GO_KW, out)
}
@(private = "file")
lex_c_go_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.GO_KW, line, candidate_end)}

@(private = "file")
lex_c_rust_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.RUST_KW, out)
}
@(private = "file")
lex_c_rust_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.RUST_KW, line, candidate_end)}

@(private = "file")
lex_c_odin_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.ODIN_KW, out)
}
@(private = "file")
lex_c_odin_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.ODIN_KW, line, candidate_end)}

// Task 5: .css and .sql fold into the SAME C-family grammar as the eleven
// languages above -- one more Keyword_Set each (base.CSS_KW/base.SQL_KW),
// not a new lexer. See those tables' own comments (lex_c.odin) for exactly
// what each fold gets right and the disclosed imprecisions each accepts.
@(private = "file")
lex_c_css_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.CSS_KW, out)
}
@(private = "file")
lex_c_css_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.CSS_KW, line, candidate_end)}

@(private = "file")
lex_c_sql_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_c(line, state_in, &base.SQL_KW, out)
}
@(private = "file")
lex_c_sql_valid :: proc(line: []u8, candidate_end: int) -> bool {return base.lex_c_resync_valid(&base.SQL_KW, line, candidate_end)}

// Task 5: the delimited-values lexer (base.lex_delimited) parameterized on
// the delimiter byte -- one tiny adapter per extension, same shape as the
// C-family adapters above. Line-local (see base/lex_delimited.odin's
// header), so no *_valid wrapper is needed -- these are registered
// stateful=false below, same as lex_log/lex_json.
@(private = "file")
lex_delimited_csv_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_delimited(line, ',', out), .Normal
}
@(private = "file")
lex_delimited_tsv_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_delimited(line, '\t', out), .Normal
}
// The other two delimiters the sniffer and the grid know (2026-12-09 file types):
// a `;` export, and `.psv`, which had a grid and no coloring until FILE_TYPES
// put both on one row.
@(private = "file")
lex_delimited_ssv_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_delimited(line, ';', out), .Normal
}
@(private = "file")
lex_delimited_psv_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_delimited(line, '|', out), .Normal
}

// Task 5: base.lex_config is already line-local with the (line, out) -> n
// shape lex_log/lex_json use -- one shared adapter for all five extensions
// it covers (.ini .cfg .conf .env .gitignore). base.lex_yaml, by contrast,
// already matches Lexer_Proc's shape exactly (state_in/state_out, same as
// base.lex_xml) and needs no adapter at all -- see EXT_LEXERS below.
@(private = "file")
lex_config_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_config(line, out), .Normal
}

// 6du: INI and TOML are lex_config's tokens with Prism's classes laid over
// them (base/lex_prism.odin), as the fences Obsidian colors are. .env and
// .conf have no Prism grammar there, so they keep lex_config alone.
@(private = "file")
lex_ini_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_ini(line, out), .Normal
}
@(private = "file")
lex_toml_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_toml(line, out), .Normal
}

// Task 5: the shell lexer (base.lex_shell) parameterized on a per-dialect
// base.Shell_Set -- one adapter per extension, mirroring the C-family shape
// exactly. Only PowerShell (.ps1) carries real state (its <# #> block
// comment); bash and batch's Shell_Set never produces anything but .Normal
// (Shell_Set.block_comment is false for both), so they are registered
// stateful=false below even though they share this same adapter shape.
@(private = "file")
lex_shell_sh_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_shell(line, state_in, &base.BASH_SH, out)
}
@(private = "file")
lex_shell_bat_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_shell(line, state_in, &base.BATCH, out)
}
@(private = "file")
lex_shell_ps1_adapt :: proc(line: []u8, state_in: base.Lex_State, out: []base.Token) -> (n: int, state_out: base.Lex_State) {
	return base.lex_shell(line, state_in, &base.POWERSHELL, out)
}
@(private = "file")
lex_shell_ps1_valid :: proc(line: []u8, candidate_end: int) -> bool {
	return base.lex_shell_resync_valid(&base.POWERSHELL, line, candidate_end)
}

// THE ONE TYPE TABLE.
// One row per File_Type (filetype.odin): its name, its lexer and resync
// registration, whether it is delimited (and by what), whether the markdown views
// fit it, and which formatter Format Document runs. Before this table those were
// five lists keyed on the extension -- EXT_LEXERS here, LANG_NAMES for the status
// cell, doc_is_tabular's four extensions, MARKDOWN_EXTS, and format_kind_for's
// formatter lists -- and they disagreed: `.tab` had a grid and no
// coloring, `.svg` a formatter and no coloring, six markdown extensions a
// preview and no lexer until a guard was added to make two of the lists agree.
// A column on one row cannot disagree with another column on the same row.
//
// An enumerated array, so a File_Type with no row is a compile error, and every
// consumer reads `FILE_TYPES[doc_file_type(doc)]` -- never the path.
//
// The lexer columns keep EXT_LEXERS's rules, unchanged:
//
// `resync_anchor` is the byte marker whose end position is unambiguously .Normal
// (used to seed the bounded resync, program/lex_index.odin, before it starts
// lexing forward), and `resync_validate`, when a bare textual match on that marker
// is NOT enough on its own, confirms a candidate occurrence before trusting it.
//
// "-->" is safe for XML/HTML with resync_validate left nil (trust the last
// occurrence unconditionally) because comments don't nest AND Lex_State has
// no In_Tag/In_Attr_String: `<a href="x-->y">` really is .Normal wherever
// "-->" lands, so there is nothing for a validator to catch.
//
// `*/` is NOT unambiguously .Normal for the C-family rows -- `char *s = "*/";`
// and `// */` both put it at a position that is inside a string or a line
// comment -- so every one of them registers base.lex_c_resync_valid (via its own
// tiny per-language wrapper above) as resync_validate. lex_resync_state
// (lex_index.odin) walks candidate occurrences from the last backward and uses
// the first one the validator accepts.
//
// Two rows whose resync_validate ALWAYS rejects rather than approximating an
// anchor that doesn't exist for their grammar:
//
//   - Markdown's "```" fence marker TOGGLES state (the SAME bytes open and
//     close it) -- see base.lex_markdown_resync_valid's comment.
//   - YAML's block scalar ends based on the FOLLOWING line's indentation
//     relative to an arbitrarily-distant key, which Resync_Validate_Proc's
//     one-line signature cannot express at all -- see
//     base.lex_yaml_resync_valid's comment.
//
// Both are still stateful=true (so the small-file background index, which never
// consults resync_anchor, stays exactly correct); only a huge/file-backed file of
// either kind always cap-hits to .Normal on resync.
//
// Python and Sass are rows with a NAME and nothing else: Python has no lexer that
// honestly fits its grammar (significant indentation, triple-quoted strings), and
// Sass's indented syntax is not CSS -- sending a `.sass` to the CSS formatter
// flattened the file, which is why its formatter is .None.
FILE_TYPES := [File_Type]Type_Info {
	.Plain         = {name = "Plain Text", key = "plain"},
	.Log           = {name = "Log", key = "log", lexer = lex_log_adapt, sniffable = true},
	.Csv           = {name = "CSV", key = "csv", lexer = lex_delimited_csv_adapt, delim = ',', sniffable = true},
	.Tsv           = {name = "TSV", key = "tsv", lexer = lex_delimited_tsv_adapt, delim = '\t', sniffable = true},
	.Csv_Semicolon = {name = "CSV (semicolon)", key = "csv-semicolon", lexer = lex_delimited_ssv_adapt, delim = ';', sniffable = true},
	.Psv           = {name = "PSV", key = "psv", lexer = lex_delimited_psv_adapt, delim = '|', sniffable = true},
	.Json          = {name = "JSON", key = "json", lexer = lex_json_adapt, formatter = .Json, sniffable = true},
	.Xml           = {name = "XML", key = "xml", lexer = base.lex_xml, stateful = true, resync_anchor = "-->", formatter = .Xml, sniffable = true},
	.Html          = {name = "HTML", key = "html", lexer = base.lex_xml, stateful = true, resync_anchor = "-->", formatter = .Html, sniffable = true, reader = .Html when HTML_VIEW else .None},
	.Markdown      = {name = "Markdown", key = "markdown", lexer = base.lex_markdown, stateful = true, resync_anchor = "```", resync_validate = base.lex_markdown_resync_valid, reader = .Markdown},
	.Yaml          = {name = "YAML", key = "yaml", lexer = base.lex_yaml, stateful = true, resync_anchor = "\n", resync_validate = base.lex_yaml_resync_valid, sniffable = true, line_comment = "#"},
	.Ini           = {name = "INI", key = "ini", lexer = lex_ini_adapt, sniffable = true, line_comment = ";"},
	.Toml          = {name = "TOML", key = "toml", lexer = lex_toml_adapt, line_comment = "#"},
	.Env           = {name = "Env", key = "env", lexer = lex_config_adapt, line_comment = "#"},
	.Config        = {name = "Config", key = "config", lexer = lex_config_adapt, line_comment = "#"},
	.Shell         = {name = "Shell", key = "shell", lexer = lex_shell_sh_adapt, sniffable = true, line_comment = "#"},
	.Batch         = {name = "Batch", key = "batch", lexer = lex_shell_bat_adapt, sniffable = true, line_comment = "REM"},
	.PowerShell    = {name = "PowerShell", key = "powershell", lexer = lex_shell_ps1_adapt, stateful = true, resync_anchor = "#>", resync_validate = lex_shell_ps1_valid, sniffable = true, line_comment = "#"},
	.C             = {name = "C", key = "c", lexer = lex_c_c_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_c_valid, line_comment = "//"},
	.Cpp           = {name = "C++", key = "cpp", lexer = lex_c_cpp_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_cpp_valid, line_comment = "//"},
	.CSharp        = {name = "C#", key = "csharp", lexer = lex_c_cs_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_cs_valid, line_comment = "//"},
	.Java          = {name = "Java", key = "java", lexer = lex_c_java_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_java_valid, line_comment = "//"},
	.JavaScript    = {name = "JavaScript", key = "javascript", lexer = lex_c_js_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_js_valid, sniffable = true, line_comment = "//"},
	.TypeScript    = {name = "TypeScript", key = "typescript", lexer = lex_c_ts_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_ts_valid, line_comment = "//"},
	.Go            = {name = "Go", key = "go", lexer = lex_c_go_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_go_valid, line_comment = "//"},
	.Rust          = {name = "Rust", key = "rust", lexer = lex_c_rust_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_rust_valid, line_comment = "//"},
	.Odin          = {name = "Odin", key = "odin", lexer = lex_c_odin_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_odin_valid, line_comment = "//"},
	.Css           = {name = "CSS", key = "css", lexer = lex_c_css_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_css_valid, formatter = .Css},
	.Sql           = {name = "SQL", key = "sql", lexer = lex_c_sql_adapt, stateful = true, resync_anchor = "*/", resync_validate = lex_c_sql_valid, line_comment = "--"},
	.Sass          = {name = "Sass", key = "sass"},
	// Language DEFINITIONS (langs.odin). Name and key here so the rows read right
	// before langs_ensure runs; the lexer, state and resync columns are written
	// from the definition at install (langs_write_row), and the key is asserted
	// to be the definition's id.
	.Python        = {name = "Python", key = "python", sniffable = true},
	.Dockerfile    = {name = "Dockerfile", key = "dockerfile"},
	.Makefile      = {name = "Makefile", key = "makefile"},
	.Registry      = {name = "Registry", key = "reg"},
	.Jsonc         = {name = "JSON with Comments", key = "jsonc"},
	.Diff          = {name = "Diff", key = "diff"},
	.Iis_Log       = {name = "IIS Log", key = "iis-log", sniffable = true},
	.Access_Log    = {name = "Access Log", key = "access-log", sniffable = true},
	.Syslog        = {name = "Syslog", key = "syslog", sniffable = true},
	.Angle_Field_Log = {name = "Angle-Field Log", key = "angle-field-log", sniffable = true},
	.Lua           = {name = "Lua", key = "lua"},
	.Ruby          = {name = "Ruby", key = "ruby"},
	.Php           = {name = "PHP", key = "php"},
	.Kotlin        = {name = "Kotlin", key = "kotlin"},
	.Swift         = {name = "Swift", key = "swift"},
	.Vue           = {name = "Vue", key = "vue"},
	.Svelte        = {name = "Svelte", key = "svelte"},
	.Handlebars    = {name = "Handlebars", key = "handlebars"},
	.User_00 ..= .User_31 = {},
}

// A stateful row with no resync_anchor is an undetectable bail: doc_draw's
// bootstrap and the filter view both call lex_resync_state with whatever anchor
// doc_lexer hands back, and lex_resync_state's own `len(anchor) == 0` guard
// returns `.Normal, false` silently -- not a crash, just every row of that type
// mis-coloring the moment state matters, with nothing to point at why.
//
// The other check EXT_LEXERS needed -- that every markdown extension also had the
// markdown lexer -- is gone: preview availability is now a column on the same row
// as the lexer, so the two cannot drift.
//
// The predicate is separate from the reporting so lexcoveragetest can assert it
// as an ordinary check line (FILE_TYPES is a runtime array of composite
// literals, and Odin has no compile-time loop to fold it with).
file_types_ok :: proc() -> (ok: bool, offender: string) {
	for info in FILE_TYPES {
		if info.stateful && info.resync_anchor == "" {return false, info.name}
		if info.stateful && info.lexer == nil {return false, info.name}
	}
	return true, ""
}

// Run the check and make its failure VISIBLE: called from diag_init once the log
// sink is live, so the line lands in %APPDATA%\Newtpad\logs\newtpad.log. The
// panic stays: a mis-built table is a programming error, the debug build should
// still stop loudly on it, and the crash handler folds the logged line into the
// report.
file_types_check :: proc() {
	if ok, offender := file_types_ok(); !ok {
		base.log_error("FILE_TYPES: stateful row %q has no resync_anchor or no lexer -- its rows will silently mis-color", offender)
		panic("FILE_TYPES: a stateful lexer must register a resync_anchor")
	}
}

// Token_Kind -> Color_Role. Data, not branching logic: every kind a lexer can
// produce maps to exactly one of the nine Syn_* roles theme.odin declared for
// this batch. A total enumerated array, not a #partial switch: Odin rejects
// an incomplete keyed enumerated-array composite literal at compile time
// (see theme.odin's Theme/#assert comment, and command_table's identical
// reasoning), so a Token_Kind a later task adds and forgets to map here is a
// build error, not a silent fallthrough. `.None` still needs an entry
// because the array is total over the whole enum, but it never actually
// reaches g_theme[...] — highlight_row_spans filters `.None` out before this
// map is consulted — so its value here is unreachable, not meaningful.
// The mapping, for callers outside this file. The table stays file-private so it
// keeps exactly one definition -- the font page draws a syntax-colored sample and
// needs the same answer the editor gives, and a second copy of nine rows is a
// second thing to forget when a Token_Kind is added.
token_kind_role :: proc(k: base.Token_Kind) -> Color_Role {return TOKEN_KIND_ROLE[k]}

// The EXTENDED table (6du): Prism's classes onto the theme's roles, for a theme
// that sets the extended roles (theme_extended: the Obsidian themes). Several
// Prism classes share a role wherever Obsidian gives them one color -- the
// full map is the project notes' table.
@(private = "file")
TOKEN_KIND_ROLE := [base.Token_Kind]Color_Role {
	.None      = .Syn_Punct, // unreachable -- see comment above
	.Keyword   = .Syn_Keyword,
	.String    = .Syn_String,
	.Number    = .Syn_Number, // Prism number AND boolean: --code-value
	.Comment   = .Syn_Comment,
	.Type      = .Syn_Type, // Prism class-name: --code-function in Obsidian
	.Punct     = .Syn_Punct,
	.Json_Key  = .Syn_Json_Key,
	.Xml_Tag   = .Syn_Xml_Tag,
	.Xml_Attr  = .Syn_Xml_Attr,
	.Function  = .Syn_Function, // was Syn_Xml_Attr, borrowed until 6du
	.Param     = .Syn_Json_Key, // Prism parameter/variable: --code-property (was Syn_Punct, borrowed)
	.Lang      = .Text_Primary, // unreachable through token_role: a .Lang token carries its own role
	.Operator  = .Syn_Operator,
	.Important = .Syn_Important,
	.Property  = .Syn_Json_Key, // --code-property
	.Constant  = .Syn_Xml_Tag, // --code-tag
	.Unstyled  = .Text_Primary, // unreachable: token_role answers plain for it first
}

// The LEGACY table: every kind as Dark and Light drew it before 6du, for a
// theme that leaves the extended roles unset. A token's legacy kind (its
// `legacy`, else its kind) is looked up here; `false` = drawn as plain text.
// Dark and Light are pixel-identical to v0.103.0 because of this table, which
// is why it must never be "tidied" into TOKEN_KIND_ROLE.
@(private = "file")
TOKEN_KIND_LEGACY := [base.Token_Kind]struct {
	role: Color_Role,
	ok:   bool,
} {
	.None      = {.Syn_Punct, false},
	.Keyword   = {.Syn_Keyword, true},
	.String    = {.Syn_String, true},
	.Number    = {.Syn_Number, true},
	.Comment   = {.Syn_Comment, true},
	.Type      = {.Syn_Type, true},
	.Punct     = {.Syn_Punct, true},
	.Json_Key  = {.Syn_Json_Key, true},
	.Xml_Tag   = {.Syn_Xml_Tag, true},
	.Xml_Attr  = {.Syn_Xml_Attr, true},
	.Function  = {.Syn_Xml_Attr, true}, // the borrowed role a cmdlet drew in
	.Param     = {.Syn_Punct, true},
	.Lang      = {.Text_Primary, true}, // unreachable: .Lang resolves through its role
	.Operator  = {.Syn_Punct, false}, // new in 6du: nothing drew these
	.Important = {.Syn_String, true}, // a JS regex was a String
	.Property  = {.Syn_Punct, false},
	.Constant  = {.Syn_Punct, false},
	.Unstyled  = {.Syn_Punct, false},
}

// A .lang token's role under a legacy theme, for the three roles a legacy theme
// leaves unset: operators drew as punctuation (lex_lang ran them together),
// regexes as strings, and nothing drew Syn_Function.
@(private = "file")
lang_role_legacy :: proc(r: Color_Role) -> (Color_Role, bool) {
	#partial switch r {
	case .Syn_Operator:
		return .Syn_Punct, true
	case .Syn_Important:
		return .Syn_String, true
	case .Syn_Function:
		return .Text_Primary, false
	}
	return r, true
}

// THE token -> role mapping for a drawn token: a definition's token carries its
// role (an index into LANG_FG_ROLES, langs.odin); every other kind maps through
// TOKEN_KIND_ROLE under an extended theme and through its legacy kind's
// TOKEN_KIND_LEGACY row under any other (6du). `ok` false = draw it as plain
// text: an Unstyled legacy, or a role the theme leaves unset. The editor rows,
// the markdown fences and the font page all call this, so a ```python fence is
// colored exactly as a .py file is.
token_role :: proc(tok: base.Token) -> (role: Color_Role, ok: bool) {
	ext := theme_extended(&g_theme)
	if !ext && tok.legacy != .None {
		// Includes a definition's `extended = true` rule (legacy .Unstyled).
		l := TOKEN_KIND_LEGACY[tok.legacy]
		return l.role, l.ok
	}
	if tok.kind == .Lang {
		if int(tok.role) >= len(LANG_FG_ROLES) {return .Text_Primary, false}
		role = LANG_FG_ROLES[tok.role]
		if !ext {return lang_role_legacy(role)}
		return role, g_theme[role].a > 0
	}
	if !ext {
		l := TOKEN_KIND_LEGACY[tok.kind]
		return l.role, l.ok
	}
	// A token that is plain in Prism but was colored before (Go's type names):
	// kind .Unstyled carries only its legacy.
	if tok.kind == .Unstyled {return .Text_Primary, false}
	role = TOKEN_KIND_ROLE[tok.kind]
	return role, g_theme[role].a > 0
}

// Tokens per row a pattern lexer can produce before highlight_row_spans stops
// converting them — and the size of every fixed token/span array on the row
// path: highlight_row_spans's `toks`, doc_draw's `hl_buf`,
// Highlight_Row_Cache.cur_buf, highlight_merge_spans's `survivors`, and
// lex_resync_state's / the index worker's `tok_buf`.
//
// The bound is in TOKENS, and a token is not a character: lex_c emits one per
// punctuation BYTE (its `.Punct` branch, lex_c.odin), so density swings by
// nearly 4x with the content. Measured by running the real lexers over real
// input:
//
//   hand-written source, this repo through lex_c/ODIN_KW:  4.9–5.9 chars/token
//                                     worst single line:  46 tokens / 223 chars
//   dense C / minified JS / minified JSON:                 2.2 / 1.8 / 1.5 chars/token
//   a row of pure punctuation ({},;:()[]):                 1.0 chars/token
//
// 512 therefore covers ~2,500 characters of ordinary source — past
// VISIBLE_COLS, the 2,048 cells a row can actually show — but only ~770 of
// minified JSON, the densest real content measured. The value this replaced,
// 64, covered ~100 characters of that and ~370 of ordinary code, justified as
// "a screen row is bounded by VISIBLE_COLS cells; generous headroom": wrong
// by more than 10x, and on a minified .js/.css/.json it meant coloring
// stopped a tenth of the way across the row.
//
// Covering VISIBLE_COLS unconditionally would take 2,048 (a row of pure
// punctuation really is one token per byte) — 64 KB per span array, ~160 KB
// in doc_draw's frame alone. 512 is where the trade sits: 16 KB per
// Text_Span array (32 B each), 12 KB per Token array (24 B each), ~43 KB in
// doc_draw's frame including the row cache, and no frame over 64 KB. (Batch 10
// added the color rules' own 8 KB row buffer to that frame — see
// RULES_MAX_ROW_SPANS — taking it to ~51 KB, still inside the 64.)
//
// Past the cap, coloring stops but the row still DRAWS in full
// (text_draw_spans simply runs out of spans), and the lexer's state_out is
// still correct — every lexer keeps SCANNING once `out` is full rather than
// returning early with whatever state it had reached. That invariant is
// checked, not assumed: all five stateful lexers (lex_xml, lex_c,
// lex_markdown, lex_yaml, lex_shell) guard each emit with `n < len(out)` and
// never break their scan loop on it, and the four line-local ones (lex_log,
// lex_json, lex_delimited, lex_config) do stop scanning when `out` fills,
// which is sound only because their state_out is unconditionally .Normal.
// See the "Keep lex_xml scanning for state past its token cap" fix earlier in
// this branch for the bug this exists because of.
//
// One caveat on the "past VISIBLE_COLS" reasoning above: it holds on the
// row-extent path, where the budget is spent on one row's bytes. On
// doc_row_lex_spans's WHOLE-LINE path the same array is filled from a whole
// logical line — up to RENDER_LINE_CAP (8192) bytes, four rows' worth — so a
// dense wrapped line can exhaust it partway down and leave its later rows
// bare. That is a known limit, not a state bug (see above), and it is in
// the project notes with the reason the obvious fix is wrong.
HL_MAX_ROW_TOKENS :: 512

// Total bytes handed to a lexer, accumulated across calls. Exists only for
// highlighttest (test_modes.odin) to prove the per-frame cost is
// viewport-proportional rather than O(file) — see that mode's comment for
// why a plain package-level int, not a debug-only counter, is the right
// weight here: incrementing it costs less than the lex call it accounts for,
// the same shape draw_calls_text already carries unconditionally in the
// shipping text_draw_spans (platform/text.odin).
hl_bytes_examined: int

// How many span producers the merge below can take. Three today: links, the
// lexer, and the color rules (rules.odin). It bounds two fixed arrays, not a
// slice length, so raising it is a real change rather than a constant edit.
HL_MERGE_MAX_PRODUCERS :: 3

// Combine one row's span producers into a single sorted, non-overlapping list
// — the shape text_draw_spans requires. `producers` is in DESCENDING PRIORITY
// order: producers[0] is kept whole, and a span from any later producer that
// intersects an already-kept span anywhere is dropped WHOLE, never truncated,
// because text_draw_spans's own contract ("sorted… must not overlap") has no
// defined behavior for overlapping input (see the comment at doc_draw's call
// site for the concrete example).
//
// The shipping order is **links > lexer > rules**, decided in the batch 10
// plan and NOT at this keyboard: a rule matching `error` inside a JSON string
// would otherwise recolor part of a token and make correct code look broken,
// while a rule loses nothing where the file has no lexer — which is the .txt
// and .log case rules exist for. doc_draw is the one site that fixes the
// order; this proc only honors whatever order it is handed.
//
// Every producer must already be sorted ascending by start with no internal
// overlaps of its own (lex_spans: tokens are found left to right; link_spans:
// links_layout scans the same way; rule spans: rules_row_spans advances past
// each match it emits). Given that, both halves below are linear sweeps rather
// than general sorts:
//
//   * The DROP pass compares each producer against the earlier ones with a
//     per-segment cursor that only ever advances, because both sides are
//     sorted. That is what keeps rules — which can be far denser than links —
//     from costing O(rules × lexer) per row.
//   * The MERGE pass is an N-way pick-the-smallest-start over the surviving
//     segments, each of which is still sorted.
//
// Ties on `start` go to the LOWEST-priority producer that has one, which is
// what the two-producer code this replaced did (`survivors[li].start <=
// link_spans[ri].start` preferred the lexer). Reachable only between a span and
// a zero-length span at the same offset, since two non-empty spans sharing a
// start overlap and one of them has already been dropped.
//
// One saturation note, and it is the only behavioral difference from the
// two-producer version: `survivors` is HL_MAX_ROW_TOKENS for ALL producers
// together, so on a row that fills it the lower-priority producers lose spans
// they used to keep. That is the row-token cap doing its job — coloring stops,
// the row still draws in full — and it is the budget the batch 10 plan asks
// rules to share rather than to add to.
//
// Factored out of doc_draw, which previously had this inlined, so
// highlighttest can call the literal proc doc_draw draws with rather than a
// second copy that could quietly diverge — "test the seam, not the unit". A 2026-07 review flagged this mechanism as untested; the
// "link precedence" checks in highlighttest exist to close that gap.
highlight_merge_spans_n :: proc(out: []plat.Text_Span, producers: ..[]plat.Text_Span) -> int {
	survivors: [HL_MAX_ROW_TOKENS]plat.Text_Span
	lo, hi, cur: [HL_MERGE_MAX_PRODUCERS]int
	sn := 0
	// Not min(): a producer silently dropped is a whole class of coloring that
	// vanishes with nothing to notice it, and the caller list is compile-time
	// (doc_draw passes three). Assert rather than clamp, so adding a fourth is
	// a crash in the test run rather than a color nobody can find.
	assert(len(producers) <= HL_MERGE_MAX_PRODUCERS, "highlight_merge_spans_n: more producers than HL_MERGE_MAX_PRODUCERS")
	np := len(producers)

	for pi in 0 ..< np {
		lo[pi] = sn
		hi[pi] = sn
		// One cursor per EARLIER segment, reset for this producer and then
		// only advanced. Sound because producers[pi] is sorted ascending: once
		// a kept span ends at or before this span's start it can never overlap
		// a later one either.
		for pj in 0 ..< pi {cur[pj] = lo[pj]}
		for sp in producers[pi] {
			if sn >= len(survivors) {break}
			drop := false
			for pj in 0 ..< pi {
				c := cur[pj]
				for c < hi[pj] && survivors[c].start + survivors[c].len <= sp.start {c += 1}
				cur[pj] = c
				if c < hi[pj] && survivors[c].start < sp.start + sp.len {
					drop = true
					break
				}
			}
			if drop {continue}
			survivors[sn] = sp
			sn += 1
			hi[pi] = sn
		}
	}

	for pi in 0 ..< np {cur[pi] = lo[pi]}
	n := 0
	for n < len(out) {
		best := -1
		for pi in 0 ..< np {
			if cur[pi] >= hi[pi] {continue}
			// <=, not <: on a tie the later (lower-priority) producer wins,
			// preserving the two-producer behavior described above.
			if best < 0 || survivors[cur[pi]].start <= survivors[cur[best]].start {best = pi}
		}
		if best < 0 {break}
		out[n] = survivors[cur[best]]
		cur[best] += 1
		n += 1
	}
	return n
}

// The ONE place the shipping precedence order is written down: **links >
// lexer > rules**. doc_draw calls this and so does rulestest, so sabotaging
// the order here fails the tests — which is the point. A test that spelled the
// order out itself would agree with a swapped call site, which is the project rules
// an earlier change's shape ("the test on the wrong side of the seam").
//
// The parameters are named rather than variadic for the same reason: a swap at
// the call site is visible as `lex_spans = links`, not as two adjacent slices
// in a list.
highlight_merge_row :: proc(link_spans, lex_spans, rule_spans: []plat.Text_Span, out: []plat.Text_Span) -> int {
	return highlight_merge_spans_n(out, link_spans, lex_spans, rule_spans)
}

// The two-producer shape doc_draw used before rules existed, and the one
// highlighttest's link-precedence cases call. It FORWARDS to the N-producer
// merge with the shipping order spelled out — it is not a second merge beside
// it, which is precisely the parallel path the plan forbids, because a second
// mechanism is how the no-overlap precondition gets violated.
highlight_merge_spans :: proc(lex_spans, link_spans: []plat.Text_Span, out: []plat.Text_Span) -> int {
	return highlight_merge_spans_n(out, link_spans, lex_spans)
}

// `marks` laid over `spans`: the text on a selection or on a find hit takes the mark's
// color, and what is left of a token beside it keeps its own. (A drop, as the producers
// above do it, would take the color of a whole string whose first letter is selected.)
// Neither list overlaps itself. Temp-allocated, sorted by start.
highlight_marks_over :: proc(spans, marks: []plat.Text_Span) -> []plat.Text_Span {
	out := make([dynamic]plat.Text_Span, 0, len(spans) + 2 * len(marks), context.temp_allocator)
	by_start :: proc(a, b: plat.Text_Span) -> bool {return a.start < b.start}
	slice.sort_by(marks, by_start)
	first := 0 // the first mark that can still reach a span: both lists go up
	for sp in spans {
		at, end := sp.start, sp.start + sp.len
		for first < len(marks) && marks[first].start + marks[first].len <= at {first += 1}
		for m in marks[first:] {
			if m.start >= end || at >= end {break}
			if m.start > at {append(&out, plat.Text_Span{start = at, len = m.start - at, color = sp.color})}
			at = max(at, m.start + m.len)
		}
		if at < end {append(&out, plat.Text_Span{start = at, len = end - at, color = sp.color})}
	}
	append(&out, ..marks)
	slice.sort_by(out[:], by_start)
	return out[:]
}

// The row's spans with [lo, hi) of it selected: each color there as theme_on_selection has it,
// `fg` between the tokens too. Temp-allocated, sorted by start.
highlight_selected :: proc(spans: []plat.Text_Span, lo, hi: int, fg: [4]f32) -> []plat.Text_Span {
	out := make([dynamic]plat.Text_Span, 0, len(spans) + 4, context.temp_allocator)
	put :: proc(out: ^[dynamic]plat.Text_Span, a, b: int, c: [4]f32) {if b > a {append(out, plat.Text_Span{start = a, len = b - a, color = c})}}
	bare := theme_on_selection(fg)
	at := lo // the selected part before this has its color
	for s in spans {
		a, b := s.start, s.start + s.len
		if bare != fg && a > at {put(&out, at, min(a, hi), bare)}
		put(&out, a, min(b, lo), s.color)
		put(&out, max(a, lo), min(b, hi), theme_on_selection(s.color))
		put(&out, max(a, hi), b, s.color)
		at = max(at, b)
	}
	if bare != fg {put(&out, at, hi, bare)}
	return out[:]
}

// Row-relative syntax spans for one row's bytes, through whichever lexer
// `doc`'s path selects (nil for an extension with none, e.g. .txt — in which
// case this returns 0 and draws nothing extra). No allocation: tokens land
// in a fixed-size local array, spans are written into the caller's `out`
// slice. Runs per visible row per frame, so this is the hot path
// highlighttest holds to viewport-proportional cost.
//
// `row_bytes` is whatever the caller decides represents "this row" — this
// proc has no opinion on word wrap. doc_draw (doc.odin) passes the row's own
// drawn bytes directly for an unwrapped or filtered row (which already IS
// the whole logical line, capped) and routes a wrapped row through
// doc_row_lex_spans, which lexes the cached whole logical line once and
// rebases the result onto each visual row — see that proc's comment.
//
// `state_in` is the Lex_State the lexer should begin this row's bytes in
// (.Normal for a line-local lexer or for the very first line of a stateful
// one); `state_out` is what it ends in, for the caller to pass to whatever
// comes next. A nil lexer returns state_in unchanged, so a caller that always
// threads state_out forward doesn't need to special-case "no lexer."
highlight_row_spans :: proc(doc: ^Document, row_bytes: []u8, state_in: base.Lex_State, out: []plat.Text_Span) -> (n: int, state_out: base.Lex_State) {
	state_out = state_in
	if doc == nil || len(row_bytes) == 0 || len(out) == 0 {return}
	lexer, _, _, _ := doc_lexer(doc)
	if lexer == nil {return}
	when NEWTPAD_TESTS {start_crash_here("draw")}
	toks: [HL_MAX_ROW_TOKENS]base.Token
	tn: int
	tn, state_out = lexer(row_bytes, state_in, toks[:])
	hl_bytes_examined += len(row_bytes)
	w := 0
	for i in 0 ..< tn {
		if w >= len(out) {break}
		tok := toks[i]
		if tok.kind == .None {continue}
		role, ok := token_role(tok)
		if !ok {continue} // plain text under this theme (6du)
		// A log's ERROR / FATAL / CRITICAL level word is drawn in Danger, WARN and WARNING in Warning. The word is asked of the definition the row
		// tint asks (logrows.odin); only a level token of the Log type qualifies.
		if tok.kind == .Keyword && doc.file_type == .Log && tok.start + tok.len <= len(row_bytes) && base.log_word_is_error(row_bytes[tok.start:tok.start + tok.len]) {
			role = .Danger
		} else if tok.kind == .Keyword && doc.file_type == .Log && tok.start + tok.len <= len(row_bytes) && base.log_word_is_warning(row_bytes[tok.start:tok.start + tok.len]) {
			role = .Warning
		}
		out[w] = plat.Text_Span {
			start = tok.start,
			len   = tok.len,
			color = g_theme[role],
		}
		w += 1
	}
	n = w
	return
}
