// Layer: base — pure lexers over a line's raw bytes.
//
// A lexer here is a function from bytes to Tokens, nothing else. It must not
// import, reference, or otherwise know about Color_Role (program/theme.odin)
// or plat.Text_Span (platform/text.odin) — those live above base, and the
// mapping from a Token_Kind to a colour, and from a colour to a drawn span,
// is program's job (see src/program/highlight.odin). A lexer that reaches
// upward for either has crossed the base -> platform -> program boundary
// backward.
//
// That is not bureaucracy: it is what keeps a lexer testable with
// `odin test src\base` alone, with no Document, no Text, no GPU — the only
// fast test loop this project has (see CLAUDE.md's layer-boundaries rule).
// Keep this constraint in mind before adding an import here.
package base

// The vocabulary every lexer speaks. Mirrors the nine Syn_* colour roles
// theme.odin declared for this batch, plus None for "not part of any
// construct" (never emitted as a token; see each lexer's own contract).
Token_Kind :: enum u8 {
	None,
	Keyword,
	String,
	Number,
	Comment,
	Type,
	Punct,
	Json_Key,
	Xml_Tag,
	Xml_Attr,
	// A command or function NAME the hand lexers can recognise by shape alone:
	// a PowerShell cmdlet (Verb-Noun), a cmd built-in. Its own kind so the
	// program can give it the Syn_Function role when SPEC 2 batch 3 adds one;
	// until then the program maps it onto an existing role (highlight.odin).
	Function,
	// A named argument: PowerShell's `-Name`, cmd's `/Q`. Same reasoning.
	Param,
	// A token from a language DEFINITION (lex_lang.odin): its colour is
	// `Token.role`, an index into the role list the definition was parsed
	// against (Lang_Roles.fg), not a fixed mapping from the kind.
	Lang,
	// --- Prism's classes (HANDOFF 6du): what the markdown preview needs to
	// colour a code fence the way Obsidian's reading view does. Each maps to
	// one theme role (program/highlight.odin); several Prism classes share one
	// where Obsidian gives them one colour.
	// Prism `operator` (+ = -> && ...): its own role, Syn_Operator.
	Operator,
	// Prism `regex` / `important` (a JS regex, a shebang, CSS !important):
	// Syn_Important.
	Important,
	// Prism `property` / `variable` / `parameter` (a key, $var, a param name):
	// Obsidian draws them in --code-property, the colour Syn_Json_Key holds.
	Property,
	// Prism `constant` / `symbol` / `tag`-red things (NULL, ALL_CAPS, $HOME):
	// --code-tag, the colour Syn_Xml_Tag holds.
	Constant,
	// Only ever a Token.legacy value: "before 6du this token was not drawn at
	// all", so a theme without the extended roles draws it as plain text.
	Unstyled,
}

// Before 6du every lexer had ONE vocabulary and every theme drew it. Matching
// Prism needed finer classes than Dark and Light ever coloured -- function
// names, operators and properties were plain text there -- and those themes
// must not change. So a token carries both: `kind` is the class an extended
// theme (one that sets Syn_Function/Syn_Operator/Syn_Important: the Obsidian
// themes) draws, and `legacy` the kind it was before 6du, which every other
// theme draws (.None = the same as `kind`; .Unstyled = nothing). Anything that
// reasons about STRUCTURE (a resync validator asking "is this inside a
// string?") must ask token_legacy, never `kind`: a string split into pieces
// for colouring is still one string.
// A non-.Lang token's `role` is TOKEN_PIECE when it continues the token before it:
// one pre-6du token split for colour (`#include` into `#` and `include`, an
// overlay cutting a string at an interpolation). Structure-minded code and the
// legacy view of the tests join such pieces back; drawing ignores it.
TOKEN_PIECE :: u8(1)

token_legacy :: #force_inline proc(t: Token) -> Token_Kind {
	return t.legacy if t.legacy != .None else t.kind
}

// Lexer state carried from the end of one line to the start of the next, for
// grammars with a construct that can cross a line boundary (a block comment,
// a triple-quoted string...). lex_log and lex_json never produce or consume
// anything but .Normal -- they are entirely line-local (see each one's header
// comment) -- so this only matters to a lexer like lex_xml.
//
// Must stay exactly one byte: the background per-line state index (Task 3,
// program/lex_index.odin) is one Lex_State per line, so on a 10M-line file
// the index is 10 MB; a wider backing type multiplies that directly. If a
// future lexer's grammar cannot be captured in 256 states, that is a decision
// to bring back rather than one to make by quietly widening this enum.
//
// The two named values below are all lex_xml, lex_log and lex_json ever
// produce or consume. A lexer whose grammar needs more than a flat
// Normal/In_Comment split (Task 4's lex_c, for a NESTING block comment --
// see Keyword_Set.nest_comments, lex_c.odin) may reinterpret a non-Normal
// value's raw byte as an integer depth (1..255) rather than a boolean flag,
// entirely within this same one-byte budget: 0 stays Normal for every
// lexer, unconditionally, and every OTHER lexer only ever writes/reads 0 or
// 1, so a lexer that never nests is completely unaffected by one that does.
// That is a decision about how lex_c spends its own byte, not a change to
// this enum's size or its meaning for anyone else.
Lex_State :: enum u8 {
	Normal,
	In_Comment, // inside a <!-- ... --> whose closing "-->" hasn't been seen yet
}
#assert(size_of(Lex_State) == 1)

// One recognized construct within a single line's bytes. `start`/`len` are
// byte offsets relative to whatever slice the lexer was handed — never
// document- or row-absolute. The caller (program layer) is responsible for
// rebasing these onto a visual row when word wrap splits the line the lexer
// saw into more than one drawn row.
Token :: struct {
	start: int,
	len:   int,
	kind:  Token_Kind,
	role:  u8, // .Lang only: index into the definition's Lang_Roles.fg; 0 otherwise
	// The kind this token drew as before 6du (see token_legacy); .None = `kind`.
	legacy: Token_Kind,
}
// The role and legacy bytes live in what was padding: every fixed token array
// on the row path (HL_MAX_ROW_TOKENS of them per frame) stays the size it was.
#assert(size_of(Token) == 24)
