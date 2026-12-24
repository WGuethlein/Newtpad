// Layer: program -- what is said when a file does not open, or stops being readable.
//
// app_open_path records the failures; this says them, once a frame, all of one
// frame's in one card: twenty dropped files with five bad ones are one piece of news.
package main

import fmt "src:say"
import "core:strings"
import plat "src:platform"

Open_Failed :: struct {
	path: string, // heap
	why:  plat.Open_Why,
}

// How many files a card names; the rest are a number.
OPEN_FAILED_NAMED :: 3

// The reason as a sentence, and as a few words for a list of files.
@(optimization_mode = "favor_size")
open_error_text :: proc(w: plat.Open_Why) -> (sentence, short: string) {
	switch w.err {
	case .None, .Other:
		if w.code == 0 {return "Windows did not say why.", "not opened"}
		e := fmt.tprintf("Windows error %d", w.code)
		return fmt.tprintf("%s.", e), e
	case .Not_Found:
		return "There is no file with this name.", "not there"
	case .No_Folder:
		return "Its folder is not there, or cannot be reached.", "folder not there"
	case .Is_Folder:
		return "It is a folder, and Newtpad opens files.", "a folder"
	case .Denied:
		return "You do not have permission to read it.", "no permission"
	case .In_Use:
		return "Another program has it open and does not share it.", "in use"
	case .Locked_Part:
		return "Another program has locked a part of it.", "partly locked"
	case .Read_Failed:
		return fmt.tprintf("The disk or the network could not give all of it (Windows error %d).", w.code), "read error"
	case .Bad_Name:
		return "Windows does not allow this name.", "name not allowed"
	case .Link_Circle:
		return "It is a link that leads back to itself, so there is no file.", "a link to itself"
	case .No_Memory:
		return "There is not enough memory for it.", "not enough memory"
	}
	return
}

// Once per frame (notice_tick): one card for the files that did not open since the
// last one, and one for each tab whose file turned out not to be readable.
open_fails_say :: proc(a: ^App) {
	for d in a.docs {
		if d == nil || d.fsrc == nil {continue}
		code := plat.file_source_failure_take(d.fsrc)
		if code == 0 {continue}
		why, _ := open_error_text({plat.open_error_of(code, true), code})
		msg := fmt.tprintf("Newtpad cannot read all of %s. %s What could not be read is missing in this tab, so it cannot be saved.", save_error_name(doc_display_name(d)), why)
		notice_error(a, msg, .Open_Failed, {{"Reload", .Reload, ""}}, d.gen)
	}
	n := len(a.open_failed)
	if n == 0 {return}
	defer {
		for f in a.open_failed {delete(f.path)}
		clear(&a.open_failed)
	}
	msg: string
	if n == 1 {
		f := a.open_failed[0]
		why, _ := open_error_text(f.why)
		msg = fmt.tprintf("Could not open %s. %s", save_error_name(f.path), why)
	} else {
		sb := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&sb, "Could not open %d files. ", n)
		for f, i in a.open_failed[:min(n, OPEN_FAILED_NAMED)] {
			_, short := open_error_text(f.why)
			fmt.sbprintf(&sb, "%s%s: %s", "" if i == 0 else "; ", save_error_name(f.path), short)
		}
		if n > OPEN_FAILED_NAMED {fmt.sbprintf(&sb, "; and %d more", n - OPEN_FAILED_NAMED)}
		strings.write_byte(&sb, '.')
		msg = strings.to_string(sb)
	}
	// The same file tried again while its card is up is no more news.
	if a.notice == msg && a.notice_id == .Open_Failed {return}
	for w in a.notice_wait {if w.id == .Open_Failed && w.text == msg {return}}
	notice_error(a, msg, .Open_Failed)
}
