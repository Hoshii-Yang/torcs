#+build !windows
package main

// Fatal signal capture for diag logger (posix, async-signal-safe).
// Windows stub lives in diag_windows.odin.

import "core:c"
import "core:sys/posix"

diag_sig_handler :: proc "c" (sig: posix.Signal) {
	buf: [128]byte
	n := 0
	put :: proc "c" (buf: ^[128]byte, n: ^int, s: string) {
		for i in 0 ..< len(s) {
			if n^ < 120 { buf[n^] = s[i]; n^ += 1 }
		}
	}
	put(&buf, &n, "FATAL SIGNAL ")
	digits: [12]byte
	d := 0
	v := c.int(sig)
	if v == 0 { digits[d] = '0'; d += 1 }
	for v > 0 { digits[d] = byte('0' + v % 10); d += 1; v /= 10 }
	for d > 0 { d -= 1; if n < 120 { buf[n] = digits[d]; n += 1 } }
	put(&buf, &n, " (11=SEGV 6=ABRT 7=BUS 4=ILL 8=FPE)\n")
	for p in diag_paths {
		fd := posix.open(p, {.WRONLY, .CREAT, .APPEND}, {.IRUSR, .IWUSR, .IRGRP, .IROTH})
		if fd >= 0 {
			_ = posix.write(fd, raw_data(buf[:]), c.size_t(n))
			_ = posix.fsync(fd)
			_ = posix.close(fd)
		}
	}
	_ = posix.signal(sig, nil) // SIG_DFL
	_ = posix.raise(sig)
}

diag_install_signal_handlers :: proc() {
	for sig in ([?]posix.Signal{.SIGSEGV, .SIGABRT, .SIGBUS, .SIGILL, .SIGFPE}) {
		_ = posix.signal(sig, diag_sig_handler)
	}
}
