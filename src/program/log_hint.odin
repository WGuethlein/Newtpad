// Layer: program -- THE HINT IN A LONG LOG: one quiet row above the footer that says that
// Newtpad can show only the lines the person looks for.
//
// ONCE EVER. The first long log that is opened gets it, and no file after that: settings.txt
// remembers it from the moment it is on the screen. It goes with its button, with "No
// thanks", and by itself as soon as the filter is used, from the menu or with the key. A
// person who used the filter before never sees it.
//
// It is a row of the tab's messages (tab_note.odin), the last and the least of them: while
// a message or a card says something, it waits, and a window with no room for it does not
// say in the footer that it waits.
package main

import fmt "src:say"

// LARGE is 5,000 lines. A wheel moves three lines at a notch, so that is 1,700 notches from
// the top to the end: nobody finds a line that way.
LOG_HINT_LINES :: 5000

LOG_HINT_NO :: "No thanks"

// A log by its type: the built-in one, or a definition that knows the fields of its lines.
log_hint_is_log :: proc(d: ^Document) -> bool {
	if d == nil || d.kind != .Text || d.table || d.md_mode != .Off {return false}
	if d.file_type == .Log {return true}
	k := lang_slot_of(d.file_type)
	return k >= 0 && g_langs[k].loaded && g_langs[k].def.has_fields
}

// A person who writes in the file is not looking for a line in it.
@(private = "file")
log_hint_written :: proc(d: ^Document) -> bool {return len(d.undo) > 0 || doc_edited(d)}

// Does the hint show in this tab now? The one answer for the rows, the draw and the click.
log_hint_up :: proc(a: ^App, d: ^Document) -> bool {
	if a == nil || d == nil || a.log_hint_gen == 0 || a.log_hint_gen != d.gen || d.filter {return false}
	if log_hint_written(d) || notice_shows(a) || len(a.notice_wait) > 0 {return false}
	_, n := tab_notes(d, nil)
	return n == 0
}

log_hint_text :: proc() -> string {
	if ch := command_chord(.Filter_Open); ch != "" {return fmt.tprintf("This log is long. %s shows only the lines you look for.", ch)}
	return "This log is long. Newtpad can show only the lines you look for."
}

// In the input phase, before the rows are laid out (tab_note_frame).
log_hint_settle :: proc(a: ^App, d: ^Document) {
	if a == nil || d == nil {return}
	if d.filter {
		log_hint_done(a)
		return
	}
	if a.log_hint_gen != 0 || a.settings.log_hint_shown {return}
	if log_hint_written(d) {return}
	if !log_hint_is_log(d) || d.find.active || doc_line_count(d) < LOG_HINT_LINES {return}
	if settings_load().log_hint_shown { // another window had it since this one started
		a.settings.log_hint_shown = true
		return
	}
	a.log_hint_gen = d.gen
}

// After the rows are laid out: it is on the screen, and that was the one time.
log_hint_seen :: proc(a: ^App, d: ^Document, rows_h: f32) {
	if a == nil || a.settings.log_hint_shown || rows_h <= 0 || !log_hint_up(a, d) {return}
	log_hint_record(a)
}

// Said no, or used the filter.
log_hint_done :: proc(a: ^App) {
	a.log_hint_gen = 0
	if !a.settings.log_hint_shown {log_hint_record(a)}
}

// Write the one key over what is on disk now, as settings_save_note_shown does.
@(private = "file")
log_hint_record :: proc(a: ^App) {
	a.settings.log_hint_shown = true
	s := settings_load()
	if s.log_hint_shown {return}
	s.log_hint_shown = true
	_ = settings_save(s)
}

