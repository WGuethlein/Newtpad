// Layer: base -- a LANGUAGE DEFINITION: the parsed, validated, compiled form of
// one `languages\*.lang` file (or one of the built-ins embedded from
// src/program/langs). The format is documented for users in docs/languages.md
// and designed in the design notes
// the design; this file is its parser and compiler, lex_lang.odin its engine and
// lang_pat.odin its pattern language.
//
// The format is a STRICT TOML subset: the file highlights as TOML, and nothing
// in it is more than a key, a string, an integer, a bool or an array of strings.
// No inline tables, no dotted keys, no multi-line strings, no includes, no paths,
// no commands. A definition is inert data: it cannot read anything, run anything
// or allocate past the caps below, and the engine's step budget bounds what one
// costs per row regardless of what its author wrote.
//
// ALL OR NOTHING. Any parse, compile, cap or role error rejects the whole
// definition (ok=false) -- a half-loaded grammar (a missing region, say)
// mis-colors a whole file with nothing to say why, which is why this is
// stricter than rules.txt's per-line tolerance. Sample mismatches and unknown
// keys are WARNINGS: the definition still loads.
//
// Roles are NAMES here. base must not know program's Color_Role (lex.odin's
// header), so the caller hands in the list of role names a definition may use
// (`Lang_Roles.fg`, in the caller's own order) and the ones it may not
// (`Lang_Roles.fill`, background roles, which are an error with their own
// message). A token's `role` is an index into `fg`; the program maps it back.
package base

import "base:runtime"
import fmt "src:say"
import "core:strings"
import "core:unicode/utf8"

LANG_FORMAT :: 1 // the newest `format` this build reads
LANG_FILE_MAX :: 64 * 1024 // refused before parsing
LANG_DEF_BYTES_MAX :: 256 * 1024 // a compiled definition, asserted after compile
LANG_KEY_MAX :: 48
LANG_ID_MAX :: 32
LANG_NAME_MAX :: 40
LANG_EXT_MAX :: 16
LANG_FILENAMES_MAX :: 16
LANG_FENCES_MAX :: 8
LANG_SHEBANGS_MAX :: 8
LANG_LC_MAX :: 4
LANG_LC_LEN_MAX :: 8
LANG_KW_GROUPS_MAX :: 16
LANG_WORDS_MAX :: 2048
LANG_WORD_LEN_MAX :: 48
LANG_REGIONS_MAX :: 16
LANG_MULTILINE_MAX :: 15 // four bits of Lex_State
LANG_DELIM_MAX :: 8 // a region's begin / end
LANG_MATCHES_MAX :: 32
LANG_LEVELS_MAX :: 64
LANG_SAMPLES_MAX :: 16
LANG_MIN_MATCHES_MAX :: 8
LANG_CONFIRM_LINES :: 32 // non-blank lines a confirm_line may be found among
LANG_AC_PATS :: LANG_REGIONS_MAX + LANG_LC_MAX
LANG_REGION_BITS :: u32(1) << LANG_REGIONS_MAX - 1
LANG_K_SPACE :: 1
LANG_K_WORD :: 2
LANG_K_DIGIT :: 4
LANG_K_COMMENT :: 8
LANG_K_REGION :: 16
#assert(LANG_AC_PATS <= 32 && LANG_DELIM_MAX == LANG_LC_LEN_MAX && LANG_DELIM_MAX <= 8)
// lang_bp_build packs them into three words, wasting under 8 bits in each.
#assert(LANG_AC_PATS * LANG_DELIM_MAX <= 3 * (64 - (LANG_DELIM_MAX - 1)))

LANG_ROLE_NONE :: 0xFF // roles = ["", ...]: leave that capture uncolored
LANG_ROLE_LEVEL :: 0xFE // roles = ["@level", ...]: look the capture up in [levels]

Lang_Roles :: struct {
	fg:   []string, // role names a definition may use, case-insensitive; a token's role is an index here
	fill: []string, // background roles: named in an error of their own
}

Lang_Error :: struct {
	line: int, // 1-based; 0 = the file as a whole
	msg:  string,
}

Lang_Region :: struct {
	begin, end: string, // end "" = to the end of the line
	prefix:     [4]u64, // bytes that may precede `begin` (at most 2 of them) and are colored with it
	has_prefix: bool,
	escape:     u8, // 0 = none
	multiline:  bool,
	nest:       bool,
	role:       u8,
	ml:         u8, // 1..15 when multiline: the state number
	line:       int,
	// begin / end as little-endian words with their masks, so the body scan
	// tests each in one compare (lex_lang's lx_region_scan).
	begin_w, begin_m, end_w, end_m: u64,
}

Lang_Match :: struct {
	prog:   Pat_Prog,
	roles:  [PAT_MAX_GROUPS + 1]u8, // per group; LANG_ROLE_NONE / LANG_ROLE_LEVEL
	to_eol: bool,
	line:   int,
}

Lang_Level :: struct {
	word: string,
	role: u8,
}

Lang_Expect :: struct {
	sub:  string,
	role: u8,
}

Lang_Sample :: struct {
	text:   string,
	expect: []Lang_Expect,
	fields: []string, // [fields]' expected field texts, in order ("" = absent); nil = not checked
	line:   int,
}

// hot_rule when the [fields] pattern, not a [[match]] rule, spent the budget.
LANG_HOT_FIELDS :: -2
LANG_FIELD_NAME_MAX :: 16
LANG_FIELD_INDENT_MIN :: 2
LANG_FIELD_INDENT_MAX :: 8

Lang_Def :: struct {
	format:            int,
	id, name:          string,
	extensions:        []string, // lower-case, leading dot
	filenames:         []string,
	fences:            []string,
	shebangs:          []string,
	first_line:        Pat_Prog,
	has_first_line:    bool,
	sample_line:       Pat_Prog,
	has_sample_line:   bool,
	min_matches:       int,
	// A second signal: when set, a first_line or sample_line hit counts only if
	// some OTHER line among the first LANG_CONFIRM_LINES also matches this.
	confirm_line:      Pat_Prog,
	has_confirm_line:  bool,

	// [syntax]
	word:              [4]u64, // bytes that continue a word
	ops, punct:        [4]u64,
	numbers:           bool,
	num_sep:           u8,
	line_comments:     [LANG_LC_MAX]string,
	n_lc:              int,
	lc_at_start:       bool,
	lc_first:          [4]u64,

	// Resolved fixed roles (LANG_ROLE_NONE when the caller's list lacks them).
	role_comment:      u8,
	role_number:       u8,
	role_punct:        u8,
	role_operator:     u8, // syn_operator (6du); role_punct when the host has none

	// [[keywords]]: two open-addressing tables over kw_words (index+1, 0 = empty).
	kw_words:          []string,
	kw_role:           []u8,
	kw_cs:             []u16,
	kw_ci:             []u16,

	regions:           [LANG_REGIONS_MAX]Lang_Region,
	n_regions:         int,
	region_order:      [LANG_REGIONS_MAX]u8, // longest begin first
	region_first:      [4]u64,
	n_ml:              int,
	ml_region:         [LANG_MULTILINE_MAX + 1]u8, // state number -> region index

	// Every region begin and line comment marker (at most 20 of at most 8 bytes)
	// as one shift-and matcher over three 64-bit words (lang_bp_build): the
	// engine asks "which of them start here?" for a fixed handful of word
	// operations per byte, whatever the definition -- 16 begins that all share
	// their first seven bytes cost what one does. Pattern k < LANG_REGIONS_MAX is
	// region k; LANG_REGIONS_MAX + k is line comment k.
	bp_b:              [3][256]u64, // bit set where that pattern position accepts the byte
	bp_init:           [3]u64, // each pattern's first bit
	bp_fin:            [3]u64, // each pattern's last bit
	bp_pat:            [3][64]u8, // last bit -> pattern number
	bp_plen:           [LANG_AC_PATS]u8,
	has_prefixed:      bool, // some region has a prefix
	prefix_any:        [4]u64, // the union of the prefix sets
	kind:              [256]u8, // LANG_K_*: what the skeleton does at a byte

	matches:           []Lang_Match,
	match_first:       [256]u32, // rule bits that can start at a byte (unanchored)
	match_anchored:    [256]u32, // the same, for `^` rules: consulted at offset 0 only

	levels:            []Lang_Level,
	samples:           []Lang_Sample,

	// [fields] (field wrap, base/fields.odin): one `^` pattern, one flat group
	// per field; the end of the whole match is where the message begins. Never
	// changes the type, detection or coloring -- read only under field wrap.
	// Heap-allocated (d.alloc) and only with [fields]: a Pat_Prog inline would grow
	// every definition, and every one of g_langs' slots, by its size.
	fields:            ^Pat_Prog,
	has_fields:        bool,
	field_names:       []string,
	field_roles:       [FIELD_MAX]u8, // LANG_ROLE_NONE / LANG_ROLE_LEVEL / an fg index
	field_header:      u8, // fields 0..field_header-1 share the first row
	field_indent:      u8, // cells; 0 = the program's default
	fields_line:       int, // the pattern's line, for the budget notice

	// Resync (program/lex_index.odin): one anchor, or none that can be trusted.
	stateful:          bool,
	anchor:            string,
	resync_reject_all: bool,

	// Atomic counters the engine bumps from any thread; read by the program.
	budget_hits:       int,
	hot_rule:          int, // index of the rule that spent the most steps on the last budget hit

	strs:              [dynamic]string, // every string this definition owns
	alloc:             runtime.Allocator,
}

// --- the parser ---------------------------------------------------------------

@(private = "file")
Table :: enum u8 {
	Top,
	Files,
	Detect,
	Syntax,
	Levels,
	Keywords,
	Region,
	Match,
	Sample,
	Fields,
	Unknown,
}

@(private = "file")
Val_Kind :: enum u8 {
	Str,
	Int,
	Bool,
	Arr,
}

@(private = "file")
Val :: struct {
	kind:    Val_Kind,
	s:       string,
	literal: bool, // '...' (a pattern-friendly string)
	n:       int,
	b:       bool,
	arr:     [dynamic]string,
}

@(private = "file")
Kw_Draft :: struct {
	role:      string,
	role_line: int,
	words:     [dynamic]string,
	ci:        bool,
	line:      int,
	has_role:  bool,
	has_words: bool,
}

@(private = "file")
Region_Draft :: struct {
	role, begin, end, escape, prefix: string,
	role_line, begin_line, end_line:  int,
	has_role, has_begin, has_end:     bool,
	multiline, nest:                  bool,
	line:                             int,
}

@(private = "file")
Match_Draft :: struct {
	pattern:      string,
	pattern_line: int,
	role:         string,
	roles:        [dynamic]string,
	has_role:     bool,
	has_roles:    bool,
	roles_line:   int,
	ci:           bool,
	to_eol:       bool,
	line:         int,
}

@(private = "file")
Sample_Draft :: struct {
	text:        string,
	expect:      [dynamic]string,
	expect_line: int,
	fields:      [dynamic]string,
	has_fields:  bool,
	line:        int,
	has_text:    bool,
}

@(private = "file")
Fields_Draft :: struct {
	pattern, header:                                    string,
	names, roles:                                       [dynamic]string,
	indent:                                             int,
	line, pattern_line, names_line, roles_line, header_line, indent_line: int,
	has_names, has_roles, has_header, has_indent:       bool,
}

@(private = "file")
Parser :: struct {
	src:          string,
	i:            int,
	line:         int,
	errs:         ^[dynamic]Lang_Error,
	warns:        ^[dynamic]Lang_Error,
	d:            ^Lang_Def,
	roles:        Lang_Roles,
	table:        Table,
	seen_tables:  bit_set[Table],
	seen_keys:    [dynamic]string,
	pairs:        int,
	kws:          [dynamic]Kw_Draft,
	regs:         [dynamic]Region_Draft,
	mats:         [dynamic]Match_Draft,
	smps:         [dynamic]Sample_Draft,
	levels:       [dynamic]Lang_Level,
	level_lines:  [dynamic]int,
	has_format:   bool,
	has_id:       bool,
	has_name:     bool,
	first_line_src, sample_line_src, confirm_line_src: string,
	first_line_line, sample_line_line, min_matches_line, confirm_line_line: int,
	has_min_matches: bool,
	word_chars:   string,
	has_word_chars: bool,
	lc_line:      int,
	flds:         Fields_Draft,
}

@(private = "file")
@(optimization_mode = "favor_size")
p_err :: #force_no_inline proc(p: ^Parser, line: int, format: string, args: ..any) {
	append(p.errs, Lang_Error{line, fmt.aprintf(format, ..args, allocator = context.temp_allocator)})
}

@(private = "file")
@(optimization_mode = "favor_size")
p_warn :: #force_no_inline proc(p: ^Parser, line: int, format: string, args: ..any) {
	append(p.warns, Lang_Error{line, fmt.aprintf(format, ..args, allocator = context.temp_allocator)})
}

@(private = "file")
@(optimization_mode = "favor_size")
p_own :: #force_no_inline proc(d: ^Lang_Def, s: string) -> string {
	c := strings.clone(s, d.alloc)
	append(&d.strs, c)
	return c
}

@(private = "file")
p_ws :: proc(p: ^Parser) {
	for p.i < len(p.src) && (p.src[p.i] == ' ' || p.src[p.i] == '\t') {p.i += 1}
}

// Whitespace, newlines and comments: what may sit between array elements.
@(private = "file")
@(optimization_mode = "favor_size")
p_ws_nl :: proc(p: ^Parser) {
	for p.i < len(p.src) {
		c := p.src[p.i]
		if c == ' ' || c == '\t' || c == '\r' {
			p.i += 1
		} else if c == '\n' {
			p.i += 1
			p.line += 1
		} else if c == '#' {
			for p.i < len(p.src) && p.src[p.i] != '\n' {p.i += 1}
		} else {
			break
		}
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
p_skip_line :: proc(p: ^Parser) {
	for p.i < len(p.src) && p.src[p.i] != '\n' {p.i += 1}
}

// The rest of the line must be blank or a comment.
@(private = "file")
p_end_of_line :: proc(p: ^Parser) -> bool {
	p_ws(p)
	if p.i >= len(p.src) {return true}
	c := p.src[p.i]
	if c == '#' {
		p_skip_line(p)
		return true
	}
	if c == '\r' && (p.i + 1 >= len(p.src) || p.src[p.i + 1] == '\n') {
		p.i += 1
		return true
	}
	return c == '\n'
}

@(private = "file")
@(optimization_mode = "favor_size")
p_string :: proc(p: ^Parser) -> (s: string, literal: bool, ok: bool) {
	q := p.src[p.i]
	p.i += 1
	if q == '\'' {
		start := p.i
		for p.i < len(p.src) && p.src[p.i] != '\'' && p.src[p.i] != '\n' {p.i += 1}
		if p.i >= len(p.src) || p.src[p.i] != '\'' {
			p_err(p, p.line, "unterminated '...' string")
			return "", true, false
		}
		s = p.src[start:p.i]
		p.i += 1
		return s, true, true
	}
	b := strings.builder_make(context.temp_allocator)
	for {
		if p.i >= len(p.src) || p.src[p.i] == '\n' {
			p_err(p, p.line, "unterminated \"...\" string")
			return "", false, false
		}
		c := p.src[p.i]
		if c == '"' {
			p.i += 1
			break
		}
		if c == '\\' {
			if p.i + 1 >= len(p.src) {
				p_err(p, p.line, "unterminated \"...\" string")
				return "", false, false
			}
			e := p.src[p.i + 1]
			switch e {
			case '"':
				strings.write_byte(&b, '"')
			case '\\':
				strings.write_byte(&b, '\\')
			case 'n':
				strings.write_byte(&b, '\n')
			case 't':
				strings.write_byte(&b, '\t')
			case:
				p_err(p, p.line, "unknown escape \\%c in a \"...\" string -- write patterns in '...' quotes, where \\ needs no escaping", rune(e))
				return "", false, false
			}
			p.i += 2
			continue
		}
		strings.write_byte(&b, c)
		p.i += 1
	}
	return strings.to_string(b), false, true
}

@(private = "file")
p_value :: proc(p: ^Parser) -> (v: Val, ok: bool) {
	if p.i >= len(p.src) || p.src[p.i] == '\n' || p.src[p.i] == '\r' {
		p_err(p, p.line, "a value is missing after '='")
		return
	}
	c := p.src[p.i]
	switch {
	case c == '"' || c == '\'':
		v.kind = .Str
		v.s, v.literal, ok = p_string(p)
		return
	case c >= '0' && c <= '9':
		v.kind = .Int
		digits := 0
		for p.i < len(p.src) && p.src[p.i] >= '0' && p.src[p.i] <= '9' {
			digits += 1
			if digits > 6 {
				p_err(p, p.line, "a number may have at most 6 digits")
				return
			}
			v.n = v.n * 10 + int(p.src[p.i] - '0')
			p.i += 1
		}
		if p.i < len(p.src) && (p.src[p.i] == '.' || p.src[p.i] == '_' || p.src[p.i] == '-' || p.src[p.i] == ':') {
			p_err(p, p.line, "only whole numbers are allowed (no floats, dates or separators)")
			return
		}
		return v, true
	case c == '[':
		v.kind = .Arr
		v.arr = make([dynamic]string, context.temp_allocator)
		p.i += 1
		// An array may span lines; one that never closes is reported where it
		// OPENED -- the line the user has to fix -- not at the end of the file.
		open_line := p.line
		for {
			p_ws_nl(p)
			if p.i >= len(p.src) {
				p_err(p, open_line, "unterminated array (missing ']')")
				return
			}
			if p.src[p.i] == ']' {
				p.i += 1
				return v, true
			}
			if p.src[p.i] != '"' && p.src[p.i] != '\'' {
				p_err(p, p.line, "arrays may only hold strings")
				return
			}
			s, _, sok := p_string(p)
			if !sok {return}
			append(&v.arr, s)
			p_ws_nl(p)
			if p.i < len(p.src) && p.src[p.i] == ',' {
				p.i += 1
				continue
			}
			if p.i < len(p.src) && p.src[p.i] == ']' {continue}
			if p.i >= len(p.src) {
				p_err(p, open_line, "unterminated array (missing ']')")
				return
			}
			p_err(p, p.line, "expected ',' or ']' in an array")
			return
		}
	case:
		start := p.i
		for p.i < len(p.src) && ((p.src[p.i] >= 'a' && p.src[p.i] <= 'z') || (p.src[p.i] >= 'A' && p.src[p.i] <= 'Z')) {p.i += 1}
		word := p.src[start:p.i]
		if word == "true" || word == "false" {
			v.kind = .Bool
			v.b = word == "true"
			return v, true
		}
		if c == '{' {
			p_err(p, p.line, "inline tables { ... } are not supported -- use a [[table]] instead")
		} else {
			p_err(p, p.line, "unknown value (strings are quoted, booleans are true or false)")
		}
		return
	}
}

@(private = "file")
TABLE_NAMES := [Table]string {
	.Top      = "",
	.Files    = "files",
	.Detect   = "detect",
	.Syntax   = "syntax",
	.Levels   = "levels",
	.Keywords = "keywords",
	.Region   = "region",
	.Match    = "match",
	.Sample   = "sample",
	.Fields   = "fields",
	.Unknown  = "",
}

@(private = "file")
p_header :: proc(p: ^Parser) -> bool {
	line := p.line
	double := p.i + 1 < len(p.src) && p.src[p.i + 1] == '['
	p.i += 2 if double else 1
	p_ws(p)
	start := p.i
	for p.i < len(p.src) && p.src[p.i] != ']' && p.src[p.i] != '\n' && p.src[p.i] != ' ' && p.src[p.i] != '\t' {p.i += 1}
	name := p.src[start:p.i]
	p_ws(p)
	closes := "]]" if double else "]"
	if !strings.has_prefix(p.src[p.i:], closes) {
		p_err(p, line, "a [table] header is missing its closing %s", closes)
		return false
	}
	p.i += len(closes)
	t := Table.Unknown
	for tn, tt in TABLE_NAMES {
		if tn != "" && tn == name {t = tt}
	}
	clear(&p.seen_keys)
	if t == .Unknown {
		p_warn(p, line, "unknown table [%s] -- ignored (a newer Newtpad may know it)", name)
		p.table = .Unknown
		return true
	}
	arrayish := t == .Keywords || t == .Region || t == .Match || t == .Sample
	if arrayish && !double {
		p_err(p, line, "[%s] is a list -- write [[%s]], one per entry", name, name)
		return false
	}
	if !arrayish && double {
		p_err(p, line, "[[%s]] is a single table -- write [%s]", name, name)
		return false
	}
	if !arrayish && t in p.seen_tables {
		p_err(p, line, "[%s] appears twice", name)
		return false
	}
	p.seen_tables += {t}
	p.table = t
	switch t {
	case .Keywords:
		if len(p.kws) >= LANG_KW_GROUPS_MAX {p_err(p, line, "more than %d [[keywords]] groups", LANG_KW_GROUPS_MAX);return false}
		append(&p.kws, Kw_Draft{line = line})
	case .Region:
		if len(p.regs) >= LANG_REGIONS_MAX {p_err(p, line, "more than %d [[region]] entries", LANG_REGIONS_MAX);return false}
		append(&p.regs, Region_Draft{line = line})
	case .Match:
		if len(p.mats) >= LANG_MATCHES_MAX {p_err(p, line, "more than %d [[match]] rules", LANG_MATCHES_MAX);return false}
		append(&p.mats, Match_Draft{line = line})
	case .Sample:
		if len(p.smps) >= LANG_SAMPLES_MAX {p_err(p, line, "more than %d [[sample]] entries", LANG_SAMPLES_MAX);return false}
		append(&p.smps, Sample_Draft{line = line})
	case .Fields:
		p.flds.line = line
	case .Top, .Files, .Detect, .Syntax, .Levels, .Unknown:
	}
	return true
}

@(private = "file")
@(optimization_mode = "favor_size")
want :: proc(p: ^Parser, line: int, key: string, v: Val, k: Val_Kind) -> bool {
	if v.kind == k {return true}
	what := [Val_Kind]string {
		.Str  = "a string",
		.Int  = "a whole number",
		.Bool = "true or false",
		.Arr  = "an array of strings",
	}
	p_err(p, line, "%s takes %s", key, what[k])
	return false
}

@(private = "file")
p_pair :: proc(p: ^Parser) -> bool {
	line := p.line
	start := p.i
	for p.i < len(p.src) {
		c := p.src[p.i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' {p.i += 1} else {break}
	}
	key := p.src[start:p.i]
	if len(key) == 0 {
		if p.i < len(p.src) && p.src[p.i] == '"' {
			p_err(p, line, "quoted keys are not supported")
		} else {
			p_err(p, line, "expected a key = value line")
		}
		return false
	}
	if len(key) > LANG_KEY_MAX {
		p_err(p, line, "a key may be at most %d characters", LANG_KEY_MAX)
		return false
	}
	p_ws(p)
	if p.i < len(p.src) && p.src[p.i] == '.' {
		p_err(p, line, "dotted keys are not supported")
		return false
	}
	if p.i >= len(p.src) || p.src[p.i] != '=' {
		p_err(p, line, "expected '=' after %s", key)
		return false
	}
	p.i += 1
	p_ws(p)
	v, ok := p_value(p)
	if !ok {return false}
	p.pairs += 1
	if p.pairs == 1 && !(p.table == .Top && key == "format") {
		p_err(p, line, "the first setting must be format = %d", LANG_FORMAT)
		return false
	}
	if p.table != .Unknown {
		for s in p.seen_keys {
			if s == key {
				p_err(p, line, "%s is set twice", key)
				return false
			}
		}
		append(&p.seen_keys, key)
	}
	return p_apply(p, line, key, v)
}

@(private = "file")
p_unknown_key :: proc(p: ^Parser, line: int, key: string) -> bool {
	p_warn(p, line, "unknown key %s -- ignored (a newer Newtpad may know it)", key)
	return true
}

@(private = "file")
@(optimization_mode = "favor_size")
p_list :: proc(p: ^Parser, line: int, key: string, v: Val, cap_n, item_max: int) -> (out: []string, ok: bool) {
	if !want(p, line, key, v, .Arr) {return}
	if len(v.arr) > cap_n {
		p_err(p, line, "%s may list at most %d entries", key, cap_n)
		return
	}
	res := make([]string, len(v.arr), p.d.alloc)
	for s, k in v.arr {
		if len(s) == 0 || len(s) > item_max {
			p_err(p, line, "%s: each entry must be 1 to %d characters", key, item_max)
			delete(res, p.d.alloc)
			return
		}
		res[k] = p_own(p.d, s)
	}
	return res, true
}

@(optimization_mode = "favor_size")
@(private = "file")
p_apply :: proc(p: ^Parser, line: int, key: string, v: Val) -> bool {
	d := p.d
	switch p.table {
	case .Unknown:
		return true
	case .Top:
		switch key {
		case "format":
			if !want(p, line, key, v, .Int) {return false}
			if v.n > LANG_FORMAT {
				p_err(p, line, "made for a newer Newtpad (format %d; this one reads format %d)", v.n, LANG_FORMAT)
				return false
			}
			if v.n < 1 {
				p_err(p, line, "format must be %d", LANG_FORMAT)
				return false
			}
			d.format = v.n
			p.has_format = true
		case "id":
			if !want(p, line, key, v, .Str) {return false}
			if len(v.s) == 0 || len(v.s) > LANG_ID_MAX {
				p_err(p, line, "id must be 1 to %d characters", LANG_ID_MAX)
				return false
			}
			for c in transmute([]u8)v.s {
				if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
					p_err(p, line, "id may only hold lower-case letters, digits and '-' (it is stored as lang:<id>)")
					return false
				}
			}
			d.id = p_own(d, v.s)
			p.has_id = true
		case "name":
			if !want(p, line, key, v, .Str) {return false}
			if len(v.s) == 0 || len(v.s) > LANG_NAME_MAX {
				p_err(p, line, "name must be 1 to %d bytes", LANG_NAME_MAX)
				return false
			}
			// The name is drawn in the menu, the picker and the status bar: a NUL
			// or a control byte would cut or garble it there, and invalid UTF-8
			// cannot be drawn at all.
			if !utf8.valid_string(v.s) {
				p_err(p, line, "name is not valid UTF-8")
				return false
			}
			for c in transmute([]u8)v.s {
				if c < 0x20 || c == 0x7f {
					p_err(p, line, "name may not contain a control character (0x%02x)", c)
					return false
				}
			}
			d.name = p_own(d, v.s)
			p.has_name = true
		case:
			return p_unknown_key(p, line, key)
		}
	case .Files:
		switch key {
		case "extensions":
			l, ok := p_list(p, line, key, v, LANG_EXT_MAX, 16)
			if !ok {return false}
			for e, k in l {
				if e[0] != '.' || len(e) < 2 {
					p_err(p, line, "extensions start with a dot, e.g. \".py\"")
					delete(l, d.alloc)
					return false
				}
				l[k] = strings.to_lower(e, d.alloc)
				append(&d.strs, l[k])
			}
			d.extensions = l
		case "filenames":
			l, ok := p_list(p, line, key, v, LANG_FILENAMES_MAX, 64)
			if !ok {return false}
			d.filenames = l
		case "fence":
			l, ok := p_list(p, line, key, v, LANG_FENCES_MAX, 32)
			if !ok {return false}
			d.fences = l
		case:
			return p_unknown_key(p, line, key)
		}
	case .Detect:
		switch key {
		case "shebang":
			l, ok := p_list(p, line, key, v, LANG_SHEBANGS_MAX, 32)
			if !ok {return false}
			d.shebangs = l
		case "first_line":
			if !want(p, line, key, v, .Str) {return false}
			p.first_line_src, p.first_line_line = strings.clone(v.s, context.temp_allocator), line
		case "sample_line":
			if !want(p, line, key, v, .Str) {return false}
			p.sample_line_src, p.sample_line_line = strings.clone(v.s, context.temp_allocator), line
		case "confirm_line":
			if !want(p, line, key, v, .Str) {return false}
			p.confirm_line_src, p.confirm_line_line = strings.clone(v.s, context.temp_allocator), line
		case "min_matches":
			if !want(p, line, key, v, .Int) {return false}
			if v.n < 1 || v.n > LANG_MIN_MATCHES_MAX {
				p_err(p, line, "min_matches must be 1 to %d", LANG_MIN_MATCHES_MAX)
				return false
			}
			d.min_matches = v.n
			p.has_min_matches = true
			p.min_matches_line = line
		case:
			return p_unknown_key(p, line, key)
		}
	case .Syntax:
		switch key {
		case "word_chars":
			if !want(p, line, key, v, .Str) {return false}
			for c in transmute([]u8)v.s {
				if c <= ' ' || c >= 0x7F {
					p_err(p, line, "word_chars may only list visible ASCII characters")
					return false
				}
			}
			p.word_chars, p.has_word_chars = strings.clone(v.s, context.temp_allocator), true
		case "line_comment":
			if !want(p, line, key, v, .Arr) {return false}
			if len(v.arr) > LANG_LC_MAX {
				p_err(p, line, "line_comment may list at most %d markers", LANG_LC_MAX)
				return false
			}
			for s, k in v.arr {
				if len(s) == 0 || len(s) > LANG_LC_LEN_MAX {
					p_err(p, line, "each line_comment marker must be 1 to %d bytes", LANG_LC_LEN_MAX)
					return false
				}
				d.line_comments[k] = p_own(d, s)
			}
			d.n_lc = len(v.arr)
			p.lc_line = line
		case "line_comment_at_start":
			if !want(p, line, key, v, .Bool) {return false}
			d.lc_at_start = v.b
		case "numbers":
			if !want(p, line, key, v, .Bool) {return false}
			d.numbers = v.b
		case "number_separator":
			if !want(p, line, key, v, .Str) {return false}
			if len(v.s) > 1 {
				p_err(p, line, "number_separator is one character, or \"\"")
				return false
			}
			d.num_sep = v.s[0] if len(v.s) == 1 else 0
		case "operators", "punctuation":
			if !want(p, line, key, v, .Str) {return false}
			set := &d.ops if key == "operators" else &d.punct
			for c in transmute([]u8)v.s {
				if c <= ' ' || c >= 0x7F {
					p_err(p, line, "%s may only list visible ASCII characters", key)
					return false
				}
				set[c >> 6] |= u64(1) << (c & 63)
			}
		case:
			return p_unknown_key(p, line, key)
		}
	case .Levels:
		if !want(p, line, key, v, .Str) {return false}
		if len(p.levels) >= LANG_LEVELS_MAX {
			p_err(p, line, "more than %d [levels] entries", LANG_LEVELS_MAX)
			return false
		}
		role, rok := p_role(p, line, v.s)
		if !rok {return false}
		append(&p.levels, Lang_Level{p_own(d, key), role})
		append(&p.level_lines, line)
	case .Keywords:
		kw := &p.kws[len(p.kws) - 1]
		switch key {
		case "role":
			if !want(p, line, key, v, .Str) {return false}
			kw.role, kw.role_line, kw.has_role = strings.clone(v.s, context.temp_allocator), line, true
		case "words":
			if !want(p, line, key, v, .Arr) {return false}
			kw.words = make([dynamic]string, context.temp_allocator)
			for s in v.arr {append(&kw.words, strings.clone(s, context.temp_allocator))}
			kw.has_words = true
		case "case":
			if !p_case(p, line, v, &kw.ci) {return false}
		case:
			return p_unknown_key(p, line, key)
		}
	case .Region:
		r := &p.regs[len(p.regs) - 1]
		switch key {
		case "role":
			if !want(p, line, key, v, .Str) {return false}
			r.role, r.role_line, r.has_role = strings.clone(v.s, context.temp_allocator), line, true
		case "begin":
			if !want(p, line, key, v, .Str) {return false}
			r.begin, r.begin_line, r.has_begin = strings.clone(v.s, context.temp_allocator), line, true
		case "end":
			if !want(p, line, key, v, .Str) {return false}
			r.end, r.end_line, r.has_end = strings.clone(v.s, context.temp_allocator), line, true
		case "escape":
			if !want(p, line, key, v, .Str) {return false}
			if len(v.s) > 1 {
				p_err(p, line, "escape is one character, or \"\"")
				return false
			}
			r.escape = strings.clone(v.s, context.temp_allocator)
		case "prefix":
			if !want(p, line, key, v, .Str) {return false}
			if len(v.s) > 16 {
				p_err(p, line, "prefix may list at most 16 characters")
				return false
			}
			r.prefix = strings.clone(v.s, context.temp_allocator)
		case "multiline":
			if !want(p, line, key, v, .Bool) {return false}
			r.multiline = v.b
		case "nest":
			if !want(p, line, key, v, .Bool) {return false}
			r.nest = v.b
		case:
			return p_unknown_key(p, line, key)
		}
	case .Match:
		m := &p.mats[len(p.mats) - 1]
		switch key {
		case "pattern":
			if !want(p, line, key, v, .Str) {return false}
			m.pattern, m.pattern_line = strings.clone(v.s, context.temp_allocator), line
		case "role":
			if !want(p, line, key, v, .Str) {return false}
			m.role, m.has_role, m.roles_line = strings.clone(v.s, context.temp_allocator), true, line
		case "roles":
			if !want(p, line, key, v, .Arr) {return false}
			m.roles = make([dynamic]string, context.temp_allocator)
			for s in v.arr {append(&m.roles, strings.clone(s, context.temp_allocator))}
			m.has_roles, m.roles_line = true, line
		case "case":
			if !p_case(p, line, v, &m.ci) {return false}
		case "to_eol":
			if !want(p, line, key, v, .Bool) {return false}
			m.to_eol = v.b
		case:
			return p_unknown_key(p, line, key)
		}
	case .Sample:
		s := &p.smps[len(p.smps) - 1]
		switch key {
		case "line":
			if !want(p, line, key, v, .Str) {return false}
			s.text, s.has_text = strings.clone(v.s, context.temp_allocator), true
		case "expect":
			if !want(p, line, key, v, .Arr) {return false}
			s.expect = make([dynamic]string, context.temp_allocator)
			for e in v.arr {append(&s.expect, strings.clone(e, context.temp_allocator))}
			s.expect_line = line
		case "fields":
			if !want(p, line, key, v, .Arr) {return false}
			s.fields = make([dynamic]string, context.temp_allocator)
			for e in v.arr {append(&s.fields, strings.clone(e, context.temp_allocator))}
			s.has_fields = true
		case:
			return p_unknown_key(p, line, key)
		}
	case .Fields:
		f := &p.flds
		switch key {
		case "pattern":
			if !want(p, line, key, v, .Str) {return false}
			f.pattern, f.pattern_line = strings.clone(v.s, context.temp_allocator), line
		case "names", "roles":
			if !want(p, line, key, v, .Arr) {return false}
			l := make([dynamic]string, context.temp_allocator)
			for s in v.arr {append(&l, strings.clone(s, context.temp_allocator))}
			if key == "names" {
				f.names, f.names_line, f.has_names = l, line, true
			} else {
				f.roles, f.roles_line, f.has_roles = l, line, true
			}
		case "header":
			if !want(p, line, key, v, .Str) {return false}
			f.header, f.header_line, f.has_header = strings.clone(v.s, context.temp_allocator), line, true
		case "indent":
			if !want(p, line, key, v, .Int) {return false}
			if v.n < LANG_FIELD_INDENT_MIN || v.n > LANG_FIELD_INDENT_MAX {
				p_err(p, line, "indent must be %d to %d cells", LANG_FIELD_INDENT_MIN, LANG_FIELD_INDENT_MAX)
				return false
			}
			f.indent, f.indent_line, f.has_indent = v.n, line, true
		case:
			return p_unknown_key(p, line, key)
		}
	}
	return true
}

// [fields]: validate and compile into d.fields / field_*. Errors name the line.
@(private = "file")
lang_compile_fields :: proc(p: ^Parser) {
	f := &p.flds
	d := p.d
	if f.line == 0 {return}
	if f.pattern_line == 0 {p_err(p, f.line, "[fields] needs a pattern");return}
	if len(f.pattern) == 0 || f.pattern[0] != '^' {
		p_err(p, f.pattern_line, "a [fields] pattern must start with ^ (fields are read from the start of the line)")
		return
	}
	d.fields = new(Pat_Prog, d.alloc)
	if e := pat_compile(f.pattern, false, d.fields); e != "" {
		p_err(p, f.pattern_line, "pattern: %s", e)
		return
	}
	groups := int(d.fields.groups)
	if groups == 0 {p_err(p, f.pattern_line, "a [fields] pattern needs one (group) per field");return}
	// Flat: a group that holds another would give one field two numbers.
	for k in 0 ..< int(d.fields.n) {
		nd := &d.fields.nodes[k]
		if nd.kind == .Group && nd.g_hi != nd.g_lo {
			p_err(p, f.pattern_line, "fields are flat -- one group per field (a group holds another)")
			return
		}
	}
	if !f.has_names {p_err(p, f.line, "[fields] needs names = [...], one per group");return}
	if len(f.names) != groups {
		p_err(p, f.names_line, "names lists %d entries but the pattern has %d group(s)", len(f.names), groups)
		return
	}
	for nm, k in f.names {
		if len(nm) == 0 || len(nm) > LANG_FIELD_NAME_MAX {
			p_err(p, f.names_line, "a field name must be 1 to %d characters", LANG_FIELD_NAME_MAX)
			return
		}
		for c in transmute([]u8)nm {
			if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-') {
				p_err(p, f.names_line, "field name \"%s\" may only hold a-z, 0-9, '_' and '-'", nm)
				return
			}
		}
		for j in 0 ..< k {
			if f.names[j] == nm {
				p_err(p, f.names_line, "field name \"%s\" appears twice", nm)
				return
			}
		}
	}
	if f.has_roles && len(f.roles) != groups {
		p_err(p, f.roles_line, "roles lists %d entries but the pattern has %d group(s)", len(f.roles), groups)
		return
	}
	for k in 0 ..< FIELD_MAX {d.field_roles[k] = LANG_ROLE_NONE}
	if f.has_roles {
		for rn, k in f.roles {
			if rn == "" {continue}
			if rn == "@level" {
				if len(p.levels) == 0 {p_warn(p, f.roles_line, "\"@level\" is used but [levels] is empty -- that field stays uncolored")}
				d.field_roles[k] = LANG_ROLE_LEVEL
				continue
			}
			r, rok := p_role(p, f.roles_line, rn)
			if !rok {return}
			d.field_roles[k] = r
		}
	}
	d.field_header = 1
	if f.has_header {
		found := -1
		for nm, k in f.names {if nm == f.header {found = k}}
		if found < 0 {
			p_err(p, f.header_line, "header names \"%s\", which is not in names", f.header)
			return
		}
		d.field_header = u8(found + 1)
	}
	d.field_indent = u8(f.indent) if f.has_indent else 0
	names := make([]string, groups, d.alloc)
	for nm, k in f.names {names[k] = p_own(d, nm)}
	d.field_names = names
	d.fields_line = f.pattern_line
	d.has_fields = true
}

@(private = "file")
@(optimization_mode = "favor_size")
p_case :: proc(p: ^Parser, line: int, v: Val, ci: ^bool) -> bool {
	if !want(p, line, "case", v, .Str) {return false}
	switch v.s {
	case "sensitive":
		ci^ = false
	case "insensitive":
		ci^ = true
	case:
		p_err(p, line, "case is \"sensitive\" or \"insensitive\"")
		return false
	}
	return true
}

// A role name -> its index in Lang_Roles.fg.
@(private = "file")
@(optimization_mode = "favor_size")
p_role :: proc(p: ^Parser, line: int, name: string) -> (u8, bool) {
	if len(name) > 0 && name[0] == '#' {
		p_err(p, line, "roles, not colors: write a role name such as Syn_String, not %s (the theme decides the color)", name)
		return LANG_ROLE_NONE, false
	}
	if r, ok := lang_role_index(p.roles, name); ok {return r, true}
	us, _ := us_spelling(name) // an old spelling of a fill role is still a fill role
	for f in p.roles.fill {
		if strings.equal_fold(f, name) || strings.equal_fold(f, us) {
			p_err(p, line, "%s is a background role -- a definition can only use text colors (Syn_*, Text_*, Accent, Link, Warning, Danger, Success, Md_*, Bookmark)", name)
			return LANG_ROLE_NONE, false
		}
	}
	p_err(p, line, "unknown role \"%s\"", name)
	return LANG_ROLE_NONE, false
}

@(optimization_mode = "favor_size")
lang_role_index :: proc(roles: Lang_Roles, name: string) -> (u8, bool) {
	for f, k in roles.fg {
		if strings.equal_fold(f, name) {return u8(k), true}
	}
	// A definition written before v0.142.0 may name a role in its old spelling
	// (Md_Callout_Grey): it still lands (spelling.odin).
	if us, changed := us_spelling(name); changed {
		for f, k in roles.fg {
			if strings.equal_fold(f, us) {return u8(k), true}
		}
	}
	return LANG_ROLE_NONE, false
}

// Parse, validate and compile one definition. ok=false: `errs` says why (sorted
// by line) and `def` holds nothing. Warnings are reported either way. Error and
// warning messages are temp-allocated.
@(optimization_mode = "favor_size")
lang_parse :: proc(src: string, roles: Lang_Roles, allocator := context.allocator) -> (def: Lang_Def, errs: [dynamic]Lang_Error, warns: [dynamic]Lang_Error, ok: bool) {
	errs = make([dynamic]Lang_Error, context.temp_allocator)
	warns = make([dynamic]Lang_Error, context.temp_allocator)
	def.alloc = allocator
	def.strs = make([dynamic]string, allocator)
	if len(src) > LANG_FILE_MAX {
		append(&errs, Lang_Error{0, fmt.aprintf("the file is larger than %d KB", LANG_FILE_MAX / 1024, allocator = context.temp_allocator)})
		lang_destroy(&def)
		return
	}
	text := src
	if strings.has_prefix(text, "\xEF\xBB\xBF") {text = text[3:]}
	p := Parser {
		src   = text,
		line  = 1,
		errs  = &errs,
		warns = &warns,
		d     = &def,
		roles = roles,
	}
	p.seen_keys = make([dynamic]string, context.temp_allocator)
	p.kws = make([dynamic]Kw_Draft, context.temp_allocator)
	p.regs = make([dynamic]Region_Draft, context.temp_allocator)
	p.mats = make([dynamic]Match_Draft, context.temp_allocator)
	p.smps = make([dynamic]Sample_Draft, context.temp_allocator)
	p.levels = make([dynamic]Lang_Level, context.temp_allocator)
	p.level_lines = make([dynamic]int, context.temp_allocator)
	def.numbers = true

	// Line by line. A line that fails is skipped (to report the next error too);
	// any error at all rejects the definition below.
	for p.i < len(p.src) {
		p_ws(&p)
		if p.i >= len(p.src) {break}
		c := p.src[p.i]
		line_ok := true
		switch {
		case c == '\n':
			p.i += 1
			p.line += 1
			continue
		case c == '\r':
			p.i += 1
			continue
		case c == '#':
			p_skip_line(&p)
			continue
		case c == '[':
			line_ok = p_header(&p)
		case:
			line_ok = p_pair(&p)
		}
		if line_ok && !p_end_of_line(&p) {
			p_err(&p, p.line, "unexpected text after the value (one setting per line)")
			line_ok = false
		}
		if !line_ok {p_skip_line(&p)}
		if p.i < len(p.src) && p.src[p.i] == '\n' {
			p.i += 1
			p.line += 1
		}
	}
	if len(errs) == 0 {
		if !p.has_format {append(&errs, Lang_Error{1, "format = 1 is missing"})}
		if !p.has_id {append(&errs, Lang_Error{1, "id is missing"})}
		if !p.has_name {append(&errs, Lang_Error{1, "name is missing"})}
	}
	if len(errs) == 0 {lang_compile(&p)}
	if len(errs) > 0 {
		lang_errs_sort(errs[:])
		lang_destroy(&def)
		def = {}
		return def, errs, warns, false
	}
	if lang_def_bytes(&def) > LANG_DEF_BYTES_MAX {
		append(&errs, Lang_Error{0, "the compiled definition is larger than 256 KB"})
		lang_destroy(&def)
		def = {}
		return def, errs, warns, false
	}
	lang_check_samples(&def, roles, &warns)
	lang_check_field_samples(&def, &warns)
	lang_errs_sort(warns[:])
	return def, errs, warns, true
}

@(private = "file")
@(optimization_mode = "favor_size")
lang_errs_sort :: proc(e: []Lang_Error) {
	// Insertion sort: a handful of entries, stable by line.
	for i in 1 ..< len(e) {
		x := e[i]
		j := i - 1
		for j >= 0 && e[j].line > x.line {
			e[j + 1] = e[j]
			j -= 1
		}
		e[j + 1] = x
	}
}

// Every byte the definition owns, for the LANG_DEF_BYTES_MAX cap.
lang_def_bytes :: proc(d: ^Lang_Def) -> int {
	n := size_of(Lang_Def)
	for s in d.strs {n += len(s)}
	n += len(d.matches) * size_of(Lang_Match)
	n += len(d.kw_words) * size_of(string) + len(d.kw_role) + (len(d.kw_cs) + len(d.kw_ci)) * size_of(u16)
	n += len(d.levels) * size_of(Lang_Level)
	for s in d.samples {n += size_of(Lang_Sample) + len(s.expect) * size_of(Lang_Expect) + len(s.fields) * size_of(string)}
	n += len(d.field_names) * size_of(string)
	if d.fields != nil {n += size_of(Pat_Prog)}
	n += (len(d.extensions) + len(d.filenames) + len(d.fences) + len(d.shebangs)) * size_of(string)
	return n
}

@(optimization_mode = "favor_size")
lang_destroy :: proc(d: ^Lang_Def) {
	a := d.alloc
	if a.procedure == nil {
		d^ = {}
		return
	}
	for s in d.strs {delete(s, a)}
	delete(d.strs)
	delete(d.extensions, a)
	delete(d.filenames, a)
	delete(d.fences, a)
	delete(d.shebangs, a)
	delete(d.kw_words, a)
	delete(d.kw_role, a)
	delete(d.kw_cs, a)
	delete(d.kw_ci, a)
	delete(d.matches, a)
	delete(d.levels, a)
	for s in d.samples {delete(s.expect, a);delete(s.fields, a)}
	delete(d.samples, a)
	delete(d.field_names, a)
	if d.fields != nil {free(d.fields, a)}
	d^ = {}
}

@(private = "file")
@(optimization_mode = "favor_size")
lang_hash :: #force_no_inline proc(s: string, fold: bool) -> u32 {
	h := u32(2166136261)
	for i in 0 ..< len(s) {
		c := s[i]
		if fold && c >= 'A' && c <= 'Z' {c += 32}
		h = (h ~ u32(c)) * 16777619
	}
	return h
}

@(private = "file")
@(optimization_mode = "favor_size")
kw_table_insert :: proc(d: ^Lang_Def, tab: []u16, idx: int, fold: bool) {
	mask := u32(len(tab) - 1)
	w := d.kw_words[idx]
	h := lang_hash(w, fold) & mask
	for tab[h] != 0 {
		other := d.kw_words[tab[h] - 1]
		same := strings.equal_fold(other, w) if fold else other == w
		if same {return} // first group wins
		h = (h + 1) & mask
	}
	tab[h] = u16(idx + 1)
}

// The keyword role of `w`, or LANG_ROLE_NONE. Case-sensitive groups first.
lang_keyword :: proc(d: ^Lang_Def, w: []u8) -> u8 {
	s := string(w)
	if len(d.kw_cs) > 0 {
		mask := u32(len(d.kw_cs) - 1)
		h := lang_hash(s, false) & mask
		for d.kw_cs[h] != 0 {
			k := d.kw_cs[h] - 1
			if d.kw_words[k] == s {return d.kw_role[k]}
			h = (h + 1) & mask
		}
	}
	if len(d.kw_ci) > 0 {
		mask := u32(len(d.kw_ci) - 1)
		h := lang_hash(s, true) & mask
		for d.kw_ci[h] != 0 {
			k := d.kw_ci[h] - 1
			if strings.equal_fold(d.kw_words[k], s) {return d.kw_role[k]}
			h = (h + 1) & mask
		}
	}
	return LANG_ROLE_NONE
}

@(private = "file")
set_add :: #force_inline proc(s: ^[4]u64, b: u8) {s[b >> 6] |= u64(1) << (b & 63)}

// `s` (at most 8 bytes) as a little-endian word and the mask of its bytes.
lang_word8 :: proc(s: string) -> (w: u64, m: u64) {
	for k in 0 ..< min(len(s), 8) {
		w |= u64(s[k]) << (8 * u64(k))
		m |= u64(0xFF) << (8 * u64(k))
	}
	return
}

// The shift-and matcher over every region begin and line comment marker (see
// Lang_Def). Patterns are packed into the three words in pattern order, none
// straddling two; 20 patterns of at most 8 bytes always fit.
@(private = "file")
lang_bp_build :: proc(d: ^Lang_Def) {
	pats: [LANG_AC_PATS]string
	for k in 0 ..< d.n_regions {pats[k] = d.regions[k].begin}
	for k in 0 ..< d.n_lc {pats[LANG_REGIONS_MAX + k] = d.line_comments[k]}
	d.bp_b, d.bp_init, d.bp_fin, d.bp_pat = {}, {}, {}, {}
	w, bit := 0, 0
	for p, k in pats {
		if p == "" {continue}
		if bit + len(p) > 64 {
			w += 1
			bit = 0
		}
		assert(w < 3)
		d.bp_plen[k] = u8(len(p))
		d.bp_init[w] |= u64(1) << uint(bit)
		for c, j in transmute([]u8)p {d.bp_b[w][c] |= u64(1) << uint(bit + j)}
		last := bit + len(p) - 1
		d.bp_fin[w] |= u64(1) << uint(last)
		d.bp_pat[w][last] = u8(k)
		bit += len(p)
	}
}

@(private = "file")
lang_compile :: proc(p: ^Parser) {
	d := p.d
	a := d.alloc

	// Word bytes: ASCII letters and digits, every byte >= 0x80, plus word_chars
	// (default "_").
	for c := 'a'; c <= 'z'; c += 1 {set_add(&d.word, u8(c));set_add(&d.word, u8(c) - 32)}
	for c := '0'; c <= '9'; c += 1 {set_add(&d.word, u8(c))}
	for c := 0x80; c <= 0xFF; c += 1 {set_add(&d.word, u8(c))}
	extra := p.word_chars if p.has_word_chars else "_"
	for c in transmute([]u8)extra {set_add(&d.word, c)}

	d.role_comment, _ = lang_role_index(p.roles, "syn_comment")
	d.role_number, _ = lang_role_index(p.roles, "syn_number")
	d.role_punct, _ = lang_role_index(p.roles, "syn_punct")
	// 6du: operators draw as Prism's operator where the host has that role, else
	// as punctuation (the role they always had). A legacy theme maps it back.
	if r, ok := lang_role_index(p.roles, "syn_operator"); ok {d.role_operator = r} else {d.role_operator = d.role_punct}

	for k in 0 ..< d.n_lc {set_add(&d.lc_first, d.line_comments[k][0])}

	// [[keywords]]
	total := 0
	for &kw in p.kws {
		if !kw.has_role {p_err(p, kw.line, "[[keywords]] needs a role")}
		if !kw.has_words {p_err(p, kw.line, "[[keywords]] needs words = [...]")}
		total += len(kw.words)
	}
	if total > LANG_WORDS_MAX {p_err(p, p.kws[0].line, "more than %d keywords in total", LANG_WORDS_MAX)}
	if len(p.errs) > 0 {return}
	if total > 0 {
		d.kw_words = make([]string, total, a)
		d.kw_role = make([]u8, total, a)
		ncs, nci := 0, 0
		k := 0
		for &kw in p.kws {
			role, rok := p_role(p, kw.role_line, kw.role)
			if !rok {return}
			for w in kw.words {
				if len(w) == 0 || len(w) > LANG_WORD_LEN_MAX {
					p_err(p, kw.line, "a keyword must be 1 to %d bytes", LANG_WORD_LEN_MAX)
					return
				}
				for c in transmute([]u8)w {
					if !pat_in_set(&d.word, c) {
						p_err(p, kw.line, "keyword \"%s\" holds '%c', which is not a word character (add it to word_chars under [syntax])", w, rune(c))
						return
					}
				}
				d.kw_words[k] = p_own(d, w)
				d.kw_role[k] = role
				k += 1
				if kw.ci {nci += 1} else {ncs += 1}
			}
		}
		size :: proc(n: int) -> int {
			if n == 0 {return 0}
			s := 8
			for s < 2 * n {s *= 2}
			return s
		}
		d.kw_cs = make([]u16, size(ncs), a)
		d.kw_ci = make([]u16, size(nci), a)
		k = 0
		for &kw in p.kws {
			for _ in kw.words {
				if kw.ci {kw_table_insert(d, d.kw_ci, k, true)} else {kw_table_insert(d, d.kw_cs, k, false)}
				k += 1
			}
		}
	}

	// [[region]]
	for &r, k in p.regs {
		if !r.has_role {p_err(p, r.line, "[[region]] needs a role");continue}
		if !r.has_begin {p_err(p, r.line, "[[region]] needs begin");continue}
		role, rok := p_role(p, r.role_line, r.role)
		if !rok {continue}
		if len(r.begin) == 0 || len(r.begin) > LANG_DELIM_MAX {p_err(p, r.begin_line, "begin must be 1 to %d bytes", LANG_DELIM_MAX);continue}
		if len(r.end) > LANG_DELIM_MAX {p_err(p, r.end_line, "end may be at most %d bytes", LANG_DELIM_MAX);continue}
		if r.has_end && len(r.end) == 0 {p_err(p, r.end_line, "end is empty -- leave it out for \"to the end of the line\"");continue}
		if r.multiline && !r.has_end {p_err(p, r.line, "a multiline region needs an end");continue}
		if r.nest && (!r.has_end || r.begin == r.end) {p_err(p, r.line, "nest = true needs an end different from begin");continue}
		if r.nest && !r.multiline {p_err(p, r.line, "nest = true needs multiline = true");continue}
		reg := &d.regions[d.n_regions]
		reg.begin = p_own(d, r.begin)
		reg.end = p_own(d, r.end) if r.has_end else ""
		reg.escape = r.escape[0] if len(r.escape) == 1 else 0
		reg.multiline, reg.nest, reg.role, reg.line = r.multiline, r.nest, role, r.line
		for c in transmute([]u8)r.prefix {set_add(&reg.prefix, c)}
		reg.has_prefix = len(r.prefix) > 0
		if r.multiline {
			if d.n_ml >= LANG_MULTILINE_MAX {p_err(p, r.line, "more than %d multiline regions", LANG_MULTILINE_MAX);continue}
			d.n_ml += 1
			reg.ml = u8(d.n_ml)
			d.ml_region[d.n_ml] = u8(d.n_regions)
		}
		set_add(&d.region_first, reg.begin[0])
		for c in 0 ..< 256 {if pat_in_set(&reg.prefix, u8(c)) {set_add(&d.region_first, u8(c))}}
		d.n_regions += 1
		_ = k
	}
	if len(p.errs) > 0 {return}
	// Longest begin first, file order among equals.
	for k in 0 ..< d.n_regions {d.region_order[k] = u8(k)}
	for i in 1 ..< d.n_regions {
		x := d.region_order[i]
		j := i - 1
		for j >= 0 && len(d.regions[d.region_order[j]].begin) < len(d.regions[x].begin) {
			d.region_order[j + 1] = d.region_order[j]
			j -= 1
		}
		d.region_order[j + 1] = x
	}
	for k in 0 ..< d.n_regions {
		r := &d.regions[k]
		r.begin_w, r.begin_m = lang_word8(r.begin)
		r.end_w, r.end_m = lang_word8(r.end)
		if r.has_prefix {d.has_prefixed = true}
		for w in 0 ..< 4 {d.prefix_any[w] |= r.prefix[w]}
	}
	lang_bp_build(d)
	for c in 0 ..< 256 {
		b := u8(c)
		k: u8
		if b == ' ' || b == '\t' {k |= LANG_K_SPACE}
		if pat_in_set(&d.word, b) {k |= LANG_K_WORD}
		if b >= '0' && b <= '9' {k |= LANG_K_DIGIT}
		if pat_in_set(&d.lc_first, b) {k |= LANG_K_COMMENT}
		if pat_in_set(&d.region_first, b) {k |= LANG_K_REGION}
		d.kind[c] = k
	}

	// [levels] before [[match]], which validates @level against it.
	d.levels = make([]Lang_Level, len(p.levels), a)
	copy(d.levels, p.levels[:])

	// [[match]]
	d.matches = make([]Lang_Match, len(p.mats), a)
	for &m, k in p.mats {
		dm := &d.matches[k]
		dm.line = m.line
		dm.to_eol = m.to_eol
		for g in 0 ..= PAT_MAX_GROUPS {dm.roles[g] = LANG_ROLE_NONE}
		if m.pattern_line == 0 {p_err(p, m.line, "[[match]] needs a pattern");continue}
		if m.has_role == m.has_roles {p_err(p, m.line, "[[match]] needs exactly one of role or roles");continue}
		if e := pat_compile(m.pattern, m.ci, &dm.prog); e != "" {
			p_err(p, m.pattern_line, "pattern: %s", e)
			continue
		}
		if m.has_role {
			r, rok := p_role(p, m.roles_line, m.role)
			if !rok {continue}
			dm.roles[0] = r
		} else {
			if len(m.roles) > int(dm.prog.groups) + 1 {
				p_err(p, m.roles_line, "roles lists %d entries but the pattern has only %d group(s) (roles[0] is the whole match)", len(m.roles), dm.prog.groups)
				continue
			}
			for rn, g in m.roles {
				if rn == "" {continue}
				if rn == "@level" {
					if len(d.levels) == 0 {p_warn(p, m.roles_line, "\"@level\" is used but [levels] is empty -- that capture stays uncolored")}
					dm.roles[g] = LANG_ROLE_LEVEL
					continue
				}
				r, rok := p_role(p, m.roles_line, rn)
				if !rok {break}
				dm.roles[g] = r
			}
		}
		if m.to_eol && dm.roles[0] == LANG_ROLE_NONE {
			p_err(p, m.line, "to_eol colors the rest of the line with roles[0] -- give the whole match a role")
			continue
		}
		bit := u32(1) << u32(k)
		for c in 0 ..< 256 {
			if !pat_in_set(&dm.prog.first, u8(c)) {continue}
			if dm.prog.anchored {d.match_anchored[c] |= bit} else {d.match_first[c] |= bit}
		}
	}
	if len(p.errs) > 0 {return}

	lang_compile_fields(p)
	if len(p.errs) > 0 {return}

	// [detect]
	if p.first_line_line > 0 {
		if e := pat_compile(p.first_line_src, false, &d.first_line); e != "" {
			p_err(p, p.first_line_line, "first_line: %s", e)
		} else {
			d.has_first_line = true
		}
	}
	if p.sample_line_line > 0 {
		if e := pat_compile(p.sample_line_src, false, &d.sample_line); e != "" {
			p_err(p, p.sample_line_line, "sample_line: %s", e)
		} else {
			d.has_sample_line = true
			if !p.has_min_matches {d.min_matches = 1}
		}
	}
	if p.has_min_matches && p.sample_line_line == 0 {p_err(p, p.min_matches_line, "min_matches needs sample_line")}
	if p.confirm_line_line > 0 {
		if p.first_line_line == 0 && p.sample_line_line == 0 {
			p_err(p, p.confirm_line_line, "confirm_line needs first_line or sample_line")
		} else if e := pat_compile(p.confirm_line_src, false, &d.confirm_line); e != "" {
			p_err(p, p.confirm_line_line, "confirm_line: %s", e)
		} else {
			d.has_confirm_line = true
		}
	}

	// [[sample]]
	d.samples = make([]Lang_Sample, len(p.smps), a)
	for &s, k in p.smps {
		if !s.has_text {p_err(p, s.line, "[[sample]] needs line = '...'");continue}
		ds := &d.samples[k]
		ds.text = p_own(d, s.text)
		ds.line = s.line
		ds.expect = make([]Lang_Expect, len(s.expect), a)
		for e, j in s.expect {
			eq := find_last_byte(e, '=')
			if eq <= 0 || eq == len(e) - 1 {
				p_err(p, s.expect_line, "expect entries are \"text=Role\"")
				break
			}
			r, rok := p_role(p, s.expect_line, e[eq + 1:])
			if !rok {break}
			ds.expect[j] = {p_own(d, e[:eq]), r}
		}
		if s.has_fields {
			if !d.has_fields {
				p_err(p, s.line, "a [[sample]] lists fields but the definition has no [fields]")
				continue
			}
			ds.fields = make([]string, len(s.fields), a)
			for fv, j in s.fields {ds.fields[j] = p_own(d, fv)}
		}
	}

	// Resync: one anchor that a validator can trust, or none.
	if d.n_ml > 0 {
		d.stateful = true
		for k in 1 ..= d.n_ml {
			r := &d.regions[d.ml_region[k]]
			if d.anchor == "" {d.anchor = r.end}
			// A toggle (begin == end) has no unambiguous anchor; a nesting region's
			// depth is the fact a one-line validator cannot see; two different ends
			// break "the first end always closes" (lex_c_resync_valid's argument).
			if r.begin == r.end || r.nest || r.end != d.anchor {d.resync_reject_all = true}
		}
	}
}
