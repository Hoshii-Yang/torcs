#+build windows
package main

// Windows: diag logging works, fatal signal capture is a no-op
// (no posix signals; alpha2.3.0 windows cross-build).

diag_install_signal_handlers :: proc() {}
