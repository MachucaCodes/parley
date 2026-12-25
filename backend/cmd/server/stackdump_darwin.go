package main

import (
	"fmt"
	"os"
	"os/signal"
	"runtime/pprof"
	"syscall"
	"time"
)

// dumpStacksOnSignal writes every goroutine's stack to stdout (backend.log
// when the app started us) on SIGINFO, which the app sends after a severe
// stall. Ctrl-T does the same when the server runs in a terminal. SIGINFO
// is ignored by default, so asking an older backend is harmless.
func dumpStacksOnSignal() {
	ch := make(chan os.Signal, 1)
	signal.Notify(ch, syscall.SIGINFO)
	go func() {
		for range ch {
			fmt.Fprintf(os.Stdout, "\n--- goroutine dump %s ---\n", time.Now().Format(time.RFC3339))
			_ = pprof.Lookup("goroutine").WriteTo(os.Stdout, 2)
			fmt.Fprintln(os.Stdout, "--- end of goroutine dump ---")
		}
	}()
}
