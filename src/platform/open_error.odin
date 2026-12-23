// Layer: platform -- why a file could not be opened, for the text that a person
// reads. A file that cannot be read to its end is one of the reasons: it is refused,
// never handed on as if the bytes that did arrive were all of it.
package platform

import win "core:sys/windows"

Open_Error :: enum u8 {
	None,
	Not_Found,
	No_Folder, // the folder is not there, or its disk or server is not
	Is_Folder,
	Denied,
	In_Use, // another program has the file open and shares it with nobody
	Locked_Part, // another program has locked a part of it
	Read_Failed, // the disk or the network failed in the middle
	Bad_Name,
	Link_Circle, // links that end in each other
	No_Memory,
	Other,
}

Open_Why :: struct {
	err:  Open_Error,
	code: u32, // the Windows error, 0 when there is none
}

@(private)
ERROR_NOT_ENOUGH_MEMORY :: u32(8)
ERROR_CANT_RESOLVE_FILENAME :: u32(1921)

// `reading`: the file was open, and a read of it failed.
open_error_of :: proc(code: u32, reading := false) -> Open_Error {
	switch code {
	case 0:
		return .None
	case u32(win.ERROR_LOCK_VIOLATION):
		return .Locked_Part
	case ERROR_NOT_ENOUGH_MEMORY:
		return .No_Memory
	case ERROR_CANT_RESOLVE_FILENAME:
		return .Link_Circle
	}
	if reading {return .Read_Failed}
	switch code {
	case u32(win.ERROR_FILE_NOT_FOUND):
		return .Not_Found
	case u32(win.ERROR_ACCESS_DENIED):
		return .Denied
	case u32(win.ERROR_SHARING_VIOLATION):
		return .In_Use
	}
	// The names and places that a write cannot use either.
	#partial switch write_error_of(code, .None) {
	case .No_Folder:
		return .No_Folder
	case .Bad_Name, .Name_Too_Long:
		return .Bad_Name
	}
	return .Other
}

// Set `why` (nil: nobody asks) from a Windows error, for `path`.
@(private)
open_why :: proc(why: ^Open_Why, path: string, code: u32, reading := false) {
	if why == nil {return}
	why^ = {open_error_of(code, reading), code}
	// Windows says "access denied" for a folder that is opened as a file.
	if why.err == .Denied && path_is_directory(path) {why.err = .Is_Folder}
}
