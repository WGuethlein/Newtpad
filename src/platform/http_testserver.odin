// Layer: platform -- a one-connection TCP listener on 127.0.0.1, for
// htmlremotetest ONLY (test builds; nothing here is compiled into the release).
//
// It answers the one question the fake hop cannot: what does WinHTTP put on the
// wire, and when? It records every byte it receives, and can send a canned reply
// (all at once, or a byte at a time to test the wall deadline). It binds an
// ephemeral port on the loopback address and accepts one connection; nothing in
// any test reaches another machine.
//
// Raw Winsock, not core:net: core:net has an @(init) that runs WSAStartup in
// every process that links it, and a test helper must not change the product.
package platform

import "base:intrinsics"
import win "core:sys/windows"
import "core:thread"
import "core:time"

when NEWTPAD_TESTS {
	Http_Test_Server :: struct {
		port:     u16,
		reply:    []u8, // sent once the request's header block arrived; nil: send nothing
		fast:     int, // reply bytes sent at once before the trickle
		trickle:  int, // ms between the remaining reply bytes; 0: all at once
		// Results: read after http_test_server_stop.
		accepted: int,
		got:      [dynamic]u8,
		lsock:    win.SOCKET,
		th:       ^thread.Thread,
		stop:     bool, // atomic
	}

	@(private = "file")
	wait_readable :: proc(sk: win.SOCKET, ms: int) -> bool {
		fs: win.fd_set
		fs.fd_count = 1
		fs.fd_array[0] = sk
		tv := win.timeval {
			tv_sec  = i32(ms / 1000),
			tv_usec = i32((ms % 1000) * 1000),
		}
		return win.select(0, ([^]win.fd_set)(&fs), nil, nil, &tv) > 0
	}

	@(private = "file")
	has_header_end :: proc(b: []u8) -> bool {
		for i in 3 ..< len(b) {
			if b[i - 3] == '\r' && b[i - 2] == '\n' && b[i - 1] == '\r' && b[i] == '\n' {return true}
		}
		return false
	}

	@(private = "file")
	server_run :: proc(data: rawptr) {
		s := (^Http_Test_Server)(data)
		// For a connection at most 5 s, and after the stop 20 ms more: a hop that was
		// refused can still have one on its way.
		after := 0
		for waited := 0; !wait_readable(s.lsock, 10); waited += 10 {
			if intrinsics.atomic_load(&s.stop) {after += 10}
			if waited >= 5000 || after >= 20 {return}
		}
		c := win.accept(s.lsock, nil, nil)
		if c == win.INVALID_SOCKET {return}
		defer win.closesocket(c)
		s.accepted += 1
		buf: [16 * 1024]u8
		for !intrinsics.atomic_load(&s.stop) {
			if !wait_readable(c, 1500) {break}
			n := win.recv(c, raw_data(buf[:]), i32(len(buf)), 0)
			if n <= 0 {break}
			append(&s.got, ..buf[:n])
			if s.reply != nil && has_header_end(s.got[:]) {break}
		}
		if s.reply == nil || !has_header_end(s.got[:]) {return}
		r := s.reply
		head := r[:min(len(r), s.fast if s.trickle > 0 else len(r))]
		for len(head) > 0 {
			n := win.send(c, raw_data(head), i32(len(head)), 0)
			if n <= 0 {return}
			head = head[n:]
		}
		if s.trickle > 0 {
			for i := s.fast; i < len(r) && !intrinsics.atomic_load(&s.stop); i += 1 {
				time.sleep(time.Duration(s.trickle) * time.Millisecond)
				if win.send(c, &r[i], 1, 0) != 1 {return}
			}
		}
		// Let the client read to the end before the close.
		win.shutdown(c, 1) // SD_SEND
		for i := 0; i < 40 && !intrinsics.atomic_load(&s.stop); i += 1 {
			if wait_readable(c, 50) && win.recv(c, raw_data(buf[:]), i32(len(buf)), 0) <= 0 {break}
		}
	}

	// Bind 127.0.0.1 on an ephemeral port and accept one connection on a thread.
	http_test_server_start :: proc(s: ^Http_Test_Server) -> bool {
		win.ensure_winsock_initialized()
		s.lsock = win.socket(2, 1, 6) // AF_INET, SOCK_STREAM, IPPROTO_TCP
		if s.lsock == win.INVALID_SOCKET {return false}
		addr: win.SOCKADDR_STORAGE_LH
		a := (^win.sockaddr_in)(&addr)
		a.sin_family = 2
		a.sin_addr.s_addr = 0x0100_007F // 127.0.0.1, bytes in network order
		ln := i32(size_of(win.sockaddr_in))
		if win.bind(s.lsock, &addr, ln) != 0 || win.listen(s.lsock, 1) != 0 {
			win.closesocket(s.lsock)
			return false
		}
		ln = i32(size_of(addr))
		win.getsockname(s.lsock, &addr, &ln)
		s.port = u16(a.sin_port)
		s.th = thread.create_and_start_with_data(s, server_run)
		return true
	}

	// Stop, join, and close the listening socket. `got` stays for the caller, who
	// deletes it.
	http_test_server_stop :: proc(s: ^Http_Test_Server) {
		intrinsics.atomic_store(&s.stop, true)
		if s.th != nil {
			thread.join(s.th)
			thread.destroy(s.th)
			s.th = nil
		}
		if s.lsock != win.INVALID_SOCKET && s.lsock != 0 {win.closesocket(s.lsock)}
		s.lsock = 0
	}
}
