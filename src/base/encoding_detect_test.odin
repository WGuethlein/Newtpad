#+build-project-name !product
// UTF-8 or Windows-1252: real text in several languages, short and long, whole and
// damaged. The fixtures are written as UTF-8 here and turned into the other encoding by
// the test, so that a person can read them.
package base

import "core:strings"
import "core:testing"

// Text as programs without Unicode wrote it, with the typographic marks of each
// language. The marks matter: `ß“`, `É’`, `à »` are valid UTF-8 by chance.
@(private = "file")
CP1252_TEXTS := []string {
	// French
	"Voilà",
	"café",
	"Où est-ce que l’élève a mangé ? À la crêperie.",
	"« Voilà », dit-elle, « c’était déjà l’été… »",
	"L’Œuvre complète coûte 12 € – prix réduit.",
	"DÉCRET N° 12 : LA SÉCURITÉ À L’ÉCOLE",
	"« Il a dit : “Je ne sais pas à qui c’est” », répéta-t-il.",
	// German
	"Straße",
	"„Spaß“",
	"Grüße aus Köln – schöne Feiertage!",
	"Er fragte: „Heißt das, dass der Fuß größer ist?“ – „Ja“, sagte sie.",
	"GRÖSSE: 42 · FARBE: WEISS · MAẞE: ÜBERMASS",
	"Übermäßige Kälte führt zu Frostschäden an den Füßen.",
	// Spanish
	"mañana",
	"¿Dónde está la biblioteca?",
	"¡Qué día más bonito! El niño comió jamón con piña.",
	"El señor Muñoz pagó 1.250 € por el año pasado…",
	// Portuguese
	"NÃO",
	"São Paulo é a maior cidade; a população não para de crescer.",
	"A informação “está” à disposição dos cidadãos.",
	// Italian
	"perché",
	"Così è la vita: c’è chi può e chi non può. Però, che città!",
	// Swedish, Danish, Norwegian, Finnish, Icelandic
	"smörgåsbord",
	"Räksmörgås på Åland är väldigt gott, säger Åsa.",
	"Rødgrød med fløde – en ægte dansk klassiker på Ærø.",
	"Blåbærsyltetøy på brødskive; det er kjøleskapet sitt ønske.",
	"Hyvää päivää! Mitä kuuluu? Yöllä sataa räntää.",
	"Það er kalt á Íslandi. Þetta er góður dagur, segir Þór.",
	// Dutch, Catalan, Irish, Basque, Afrikaans, Albanian
	"Eén reünie in België: coöperatie en financiële steun.",
	"L’Òscar i en Martí són a Vic; això és l’últim.",
	"Tá an lá go breá, a dúirt Seán le Bríd inné.",
	"Españako iparraldean, Iruñean, euria ari du.",
	"Môre is dit Sondag, sê sy; hy hoef nie te wêrk nie.",
	"Shqipëria është një vend i bukur në Evropë.",
	// English, with the marks a word processor puts in
	"It’s a “test” — don’t panic…",
	"The naïve fiancé’s résumé: 50 % done, £20 paid.",
	"© 2003 Acme™ Inc. All rights reserved. 25° C ± 2°",
	"• First item\n• Second item\n• Third item",
	// Data and logs
	"Name;Straße;Ort\nMüller;Hauptstraße 5;Nürnberg\nGrün;Weg 1;Köln",
	"2003-04-01 12:00:01 ERROR Datei nicht gefunden: C:\\Dokumente\\Übersicht.txt",
	"[Général]\nLangue=Français\nChemin=C:\\Données",
}

// `text` in Windows-1252. "" when it has a character that is not in it: a wrong fixture.
@(private = "file")
cp1252 :: proc(text: string) -> string {
	if encode_lossy_count(transmute([]u8)text, .CP1252) > 0 {return ""}
	return string(encode_from_utf8(transmute([]u8)text, .CP1252, false, context.temp_allocator))
}

@(private = "file")
look :: proc(data: string) -> Detected {
	s := src_from_bytes(transmute([]u8)data)
	return detect_text(&s)
}

@(test)
test_detect_real_windows_1252 :: proc(t: ^testing.T) {
	ascii := strings.repeat("A plain line of a long file, with nothing in it to tell.\n", 2000, context.temp_allocator) // 114 KB
	n := 0
	all := strings.builder_make(context.temp_allocator)
	for text in CP1252_TEXTS {
		text := text
		if strings.contains(text, "ẞ") {text, _ = strings.replace(text, "ẞ", "ß", 1, context.temp_allocator)} // not in Windows-1252
		b := cp1252(text)
		testing.expectf(t, b != "", "a fixture that is not Windows-1252: %q", text)
		n += 1
		strings.write_string(&all, b)
		strings.write_string(&all, "\n")
		// Alone, as a line, twice, and far inside a long file.
		for form, i in ([]string {
			b,
			strings.concatenate({b, "\n"}, context.temp_allocator),
			strings.concatenate({b, "\n", b, "\n"}, context.temp_allocator),
			strings.concatenate({ascii, b, "\n", ascii}, context.temp_allocator),
		}) {
			d := look(form)
			testing.expectf(t, d.enc == .CP1252 && d.bad == 0, "%q, form %d: %v (%d bad bytes said)", text, i, d.enc, d.bad)
		}
	}
	testing.expectf(t, n >= 30, "only %d fixtures", n)
	d := look(strings.to_string(all))
	testing.expectf(t, d.enc == .CP1252, "all of them in one file: %v", d.enc)
	free_all(context.temp_allocator)
}

// The same texts as UTF-8, and others that Windows-1252 cannot hold, each with one stray
// byte at every place where a character starts. UTF-8, and the count is right.
@(test)
test_detect_damaged_utf8 :: proc(t: ^testing.T) {
	OTHER := []string {
		"Привет, мир! Это обычный текст.",
		"Καλημέρα κόσμε, τι κάνεις σήμερα;",
		"日本語のテキストです。漢字とかな。",
		"这是一个普通的中文文件。",
		"안녕하세요, 이것은 한국어 텍스트입니다.",
		"שלום עולם, זה טקסט רגיל.",
		"مرحبا بالعالم، هذا نص عادي.",
		"Zażółć gęślą jaźń, Łódź i Kraków.",
		"Příliš žluťoučký kůň úpěl ďábelské ódy.",
		"Ship it 🚀🎉 today",
	}
	tried, wrong := 0, 0
	one :: proc(t: ^testing.T, text: string, tried, wrong: ^int) {
		high := 0
		for r in text {if r >= 0x80 {high += 1}}
		if high < 2 {return} // one ordinary character is not enough to tell
		for r, at in text {
			_ = r
			for stray in ([]u8{0xE9, 0x92, 0xFF}) {
				d := look(strings.concatenate({text[:at], string([]u8{stray}), text[at:]}, context.temp_allocator))
				tried^ += 1
				// A stray lead byte can take the continuation bytes after it: then more is bad.
				if d.enc != .UTF8 || d.bad < 1 || d.bad > 1 || !d.exact {
					wrong^ += 1
					if wrong^ <= 3 {testing.expectf(t, false, "%q with %x at %d: %v, %d bad bytes", text, stray, at, d.enc, d.bad)}
				}
			}
		}
		free_all(context.temp_allocator)
	}
	for text in CP1252_TEXTS {one(t, text, &tried, &wrong)}
	for text in OTHER {one(t, text, &tried, &wrong)}
	testing.expectf(t, wrong == 0 && tried > 5000, "%d of %d damaged texts read wrong", wrong, tried)
}

@(test)
test_detect_damage_rules :: proc(t: ^testing.T) {
	Row :: struct {
		name, data: string,
		enc:        Encoding,
		bad:        int,
	}
	japanese := strings.repeat("これは日本語のファイルです。\n", 640, context.temp_allocator) // 26 KB
	rows := []Row {
		{"empty", "", .UTF8, 0},
		{"plain text", "plain text\n", .UTF8, 0},
		// The audit's file.
		{"26 KB of Japanese with one stray byte", strings.concatenate({japanese[:9000], "\xE9", japanese[9000:]}, context.temp_allocator), .UTF8, 1},
		// The bad byte first, in the 4 KB that alone would say Windows-1252.
		{"a stray byte, then 26 KB of Japanese", strings.concatenate({"\xE9 ", japanese}, context.temp_allocator), .UTF8, 1},
		{"...and the other way round", strings.concatenate({japanese, " \xE9\n"}, context.temp_allocator), .UTF8, 1},
		{"one ordinary letter and one stray byte: not enough", "caf\u00e9 \xE9 x", .CP1252, 0},
		{"two ordinary letters and one stray byte", "caf\u00e9 na\u00efve \xE9 x", .UTF8, 1},
		{"half of the letters are stray", "\u00e9\u00e9 \xE9 \xE9 x", .CP1252, 0},
		// The end of the file.
		{"the only high byte is the last byte", "caf\xE9", .CP1252, 0},
		{"UTF-8 cut inside its last character", "na\u00efve caf\xC3", .UTF8, 1},
		{"...inside a character of three bytes", "日本\xE8\xAA", .UTF8, 2},
		{"...with no other character: two bytes of a sequence", "abc \xE3\x81", .UTF8, 2},
		// Sequences that have the shape and are none.
		{"an overlong form", "\u00e9\u00e9\u00e9\u00e9 \xC0\x80 x", .UTF8, 2},
		{"half a surrogate pair", "\u00e9\u00e9\u00e9\u00e9\u00e9\u00e9 \xED\xA0\x80 x", .UTF8, 3},
		{"over U+10FFFF", "日本語のテキスト \xF4\x90\x80\x80 x", .UTF8, 4},
		// A mark at the start is the file's own word, and the count is still there.
		{"a UTF-8 mark, then a stray byte", "\xEF\xBB\xBFhi \xE9 x", .UTF8, 1},
		// Other encodings that have no reader here: Windows-1252, as before.
		{"Shift-JIS", "\x82\xB1\x82\xF1\x82\xC9\x82\xBF\x82\xCD\x90\xA2\x8A\x45", .CP1252, 0},
		{"GB2312", "\xC4\xE3\xBA\xC3\xCA\xC0\xBD\xE7\xA3\xAC\xD5\xE2\xCA\xC7", .CP1252, 0},
		{"EUC-KR", "\xBE\xC8\xB3\xE7\xC7\xCF\xBC\xBC\xBF\xE4", .CP1252, 0},
		{"Windows-1251", "\xCF\xF0\xE8\xE2\xE5\xF2, \xEC\xE8\xF0", .CP1252, 0},
		{"Windows-1250", "P\xF8\xEDli\x9A \x9Elu\x9Dou\xE8k\xFD k\xF9\xF2", .CP1252, 0},
	}
	for r in rows {
		d := look(r.data)
		testing.expectf(t, d.enc == r.enc && d.bad == r.bad, "%s: %v, %d bad bytes (want %v, %d)", r.name, d.enc, d.bad, r.enc, r.bad)
	}
}

// A window edge at every place of a character changes nothing, over memory and over a
// source that is read.
@(test)
test_detect_window_edges :: proc(t: ^testing.T) {
	read :: proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int {
		b := (^[]u8)(impl)^
		if off >= len(b) {return 0}
		return copy(dst, b[off:])
	}
	for shift in 0 ..< 4 {
		b := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< ENC_SAMPLE - 9 + shift {strings.write_byte(&b, 'x')}
		strings.write_string(&b, "日本🚀é\xE9日本") // over the edge of the first window
		for _ in 0 ..< ENC_SAMPLE {strings.write_byte(&b, 'y')}
		data := transmute([]u8)strings.to_string(b)
		d := look(string(data))
		testing.expectf(t, d.enc == .UTF8 && d.bad == 1 && d.exact, "shift %d: %v, %d bad", shift, d.enc, d.bad)
		// Samples: the head ends in the middle of it, and the tail sees the rest.
		s := Source{impl = &data, read = read, len = len(data)}
		g := detect_text(&s)
		testing.expectf(t, g.enc == .UTF8 && g.bad >= 1 && !g.exact, "a file source, shift %d: %v, %d bad, exact %v", shift, g.enc, g.bad, g.exact)
	}
	free_all(context.temp_allocator)
}
