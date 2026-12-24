// Layer: program -- a backup file that a person opens by hand.
//
// The files `backup-<n>` in the `backups` folders of the store are Newtpad's own: each is written
// over by the tab whose text it holds, and deleted with it. A person comes there from the card of
// a bare start (start_watch.odin), or by themselves. A tab whose file is such a backup would lose
// what is saved there without a word. So there is none:
//   - opened in any way (app_open_path), it is a copy: an unsaved text with no file;
//   - a line of session.txt from an older build that names one gives such a copy too;
//   - no save writes there (save_request).
// What counts is where the file really is, not how its path is spelled.
package main

import filepath "src:pathname"
import "core:strings"
import base "src:base"
import plat "src:platform"

// The last part of `path` is a name that a backup has. No I/O: a look at each of a thousand tabs.
store_backup_named :: proc(path: string) -> bool {
	name := filepath.base(path)
	_, isb := backup_index_of(strings.to_lower(name, context.temp_allocator))
	return isb
}

@(optimization_mode = "favor_size")
store_backup_is :: proc(path: string) -> bool {
	real, ok := plat.file_final_path(path)
	if !ok {real = plat.path_identity(path)}
	if !store_backup_named(real) {return false}
	dir := filepath.dir(real)
	if !same_file_name(filepath.base(dir), "backups") {return false}
	root, rok := session_root()
	if !rok {return false}
	if r, fok := plat.file_final_path(root); fok {root = r}
	return len(dir) > len(root) && strings.equal_fold(dir[:len(root)], root) && (dir[len(root)] == '\\' || dir[len(root)] == '/')
}

// The text of the backup at `path` as an unsaved text in `d` (zero). Backups are UTF-8 inside.
store_backup_copy :: proc(d: ^Document, path: string) -> bool {
	content := plat.file_read_all(path, context.allocator) or_return
	if doc_from_content_into(d, content, "", base.Encoding.UTF8) {return true}
	delete(content)
	return false
}

store_backup_open :: proc(a: ^App, path: string) -> bool {
	d := new(Document)
	if !store_backup_copy(d, path) {
		free(d)
		app_error(a, "Could not open this text.")
		return false
	}
	d.wrap = a.settings.wrap_default
	app_activate(a, app_add(a, d))
	return true
}
