// Layer: platform -- Windows' own DLLs, never one that lies beside the exe.
package platform

import "core:mem"
import "core:slice"
import "core:strings"
import "core:thread"
import win "core:sys/windows"

foreign import kernel32_dll "system:Kernel32.lib"
foreign import delayimp "system:delayimp.lib"

@(default_calling_convention = "system")
foreign kernel32_dll {
	SetThreadErrorMode :: proc(mode: win.DWORD, old: ^win.DWORD) -> win.BOOL ---
	SetDefaultDllDirectories :: proc(flags: win.DWORD) -> win.BOOL ---
}
@(default_calling_convention = "system")
foreign delayimp {
	__HrLoadAllImportsForDll :: proc(dll: cstring) -> win.HRESULT ---
}

@(private = "file")
SEARCH_SYSTEM32 :: 0x800
@(private = "file")
SEM_FAILCRITICALERRORS :: 0x1
@(private = "file")
SEM_NOOPENFILEERRORBOX :: 0x8000

// The FIRST line of main. A portable exe runs in Downloads, where a web page can leave a
// dxgi.dll, and Windows looks in the exe's folder before its own. Three parts close that:
//
//  1. The DLLs that the exe names: the linker flag /DEPENDENTLOADFLAG (build.bat).
//  2. The DLLs that THOSE name (d3d11 needs dxgi, urlmon needs iertutil). The flag does not
//     cover them, and Windows loads them before main. So their parents are delay-loaded
//     (/DELAYLOAD, build.bat): they come at their first call, after this procedure.
//  3. Everything loaded from here on: this procedure.
//
// A DLL named with its full path still loads from there, with what lies beside it: graphics
// drivers, and shell extensions in the Open and Save dialogs. Two things are lost:
//
//  - COM cannot load a class that is registered with a bare name, unless that DLL is loaded
//    already (error 87). Every .NET Framework class is ("mscoree.dll"), and AutoCAD's icons
//    are ("AcSignIcon.dll"). dialog_dlls_load gives them back to the dialogs.
//  - An extension that finds a helper DLL only through PATH (error 126).
//
// The softer way, the policy PreferSystem32Images, has no effect when a running process sets
// it: planted DLLs were taken all the same (2026-12-23).
//
// dllplanttest.py tests this on the release exe. Newtpad has no DLL of its own.
dll_search_system_only :: proc "contextless" () {
	SetDefaultDllDirectories(SEARCH_SYSTEM32)
	// Not in the middle of a crash, where the loader may be what broke.
	__HrLoadAllImportsForDll("dbghelp.dll") // compares the name with its case; dllplanttest.py
}

// The DLLs that a class registration names without a path, and that Windows has in System32,
// loaded from there: right before the first Open or Save dialog, because shell extensions
// come with it. After that COM finds them by their bare name. A name that is not in System32,
// or does not load, is passed over without a word: then that extension is missing, as it was.
@(optimization_mode = "favor_size")
dialog_dlls_load :: proc() {
	@(static) done: bool
	if done {return}
	done = true
	old: win.DWORD
	SetThreadErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX, &old) // no system box for a broken one
	defer SetThreadErrorMode(old, nil)
	// core:sys/windows gives the flags 2 bytes and Windows reads 4: it refused the call.
	load := cast(proc "system" (name: win.LPCWSTR, file: win.HANDLE, flags: win.DWORD) -> win.HMODULE)rawptr(win.LoadLibraryExW)
	tried := make(map[string]bool, context.temp_allocator)
	for c in dialog_classes() {
		if c.dll in tried {continue}
		tried[c.dll] = true
		load(win.utf8_to_wstring(c.dll, context.temp_allocator), nil, SEARCH_SYSTEM32)
	}
}

Dialog_Class :: struct {
	id, dll: string, // {...}, and the name in small letters
}

// How many threads read the registry. 9,000 classes take 115 ms on one.
@(private = "file")
CLASS_READERS :: 4

@(private = "file")
Class_Reader :: struct {
	root: win.HKEY,
	part: u32,
	pool: mem.Dynamic_Arena, // the thread's own memory
	out:  [dynamic]Dialog_Class,
}

// Every class registered for the computer or for this user whose DLL has no path in its name.
// Temp-allocated.
dialog_classes :: proc() -> []Dialog_Class {
	out := make([dynamic]Dialog_Class, context.temp_allocator)
	for root in ([2]win.HKEY{win.HKEY_LOCAL_MACHINE, win.HKEY_CURRENT_USER}) {
		readers: [CLASS_READERS]Class_Reader
		threads: [CLASS_READERS]^thread.Thread
		for &r, i in readers {
			r.root, r.part = root, u32(i)
			mem.dynamic_arena_init(&r.pool)
			if i > 0 {threads[i] = thread.create_and_start_with_data(&r, class_read)}
		}
		class_read(&readers[0])
		for &r, i in readers {
			if threads[i] != nil {
				thread.join(threads[i])
				thread.destroy(threads[i])
			} else if i > 0 {
				class_read(&r) // no thread to be had
			}
			for c in r.out {append(&out, Dialog_Class{strings.clone(c.id, context.temp_allocator), strings.clone(c.dll, context.temp_allocator)})}
			mem.dynamic_arena_destroy(&r.pool)
		}
	}
	return out[:]
}

@(private = "file")
@(optimization_mode = "favor_size")
class_read :: proc(data: rawptr) {
	r := (^Class_Reader)(data)
	context.allocator = mem.dynamic_arena_allocator(&r.pool)
	key: win.HKEY
	if win.RegOpenKeyExW(r.root, win.L(`Software\Classes\CLSID`), 0, win.KEY_READ, &key) != 0 {return}
	defer win.RegCloseKey(key)
	SERVER := [?]u16{'\\', 'I', 'n', 'p', 'r', 'o', 'c', 'S', 'e', 'r', 'v', 'e', 'r', '3', '2', 0}
	for i := r.part; ; i += CLASS_READERS {
		sub: [256 + len(SERVER)]u16
		n := u32(256)
		if win.RegEnumKeyExW(key, i, &sub[0], &n, nil, nil, nil, nil) != 0 {break}
		copy(sub[n:], SERVER[:])
		val: [260]u16
		size := u32(size_of(val))
		if win.RegGetValueW(key, cstring16(&sub[0]), nil, win.RRF_RT_REG_SZ, nil, &val[0], &size) != 0 {continue} // longer: it has a path
		name := val[:max(int(size) / 2, 1) - 1]
		if len(name) == 0 || slice.contains(name, '\\') || slice.contains(name, '/') || slice.contains(name, ':') || slice.contains(name, '"') {continue}
		id, _ := win.utf16_to_utf8(sub[:n], context.allocator)
		s, _ := win.utf16_to_utf8(name, context.allocator)
		append(&r.out, Dialog_Class{id, strings.to_lower(s, context.allocator)})
	}
}
