//go:build !darwin

package main

// SIGINFO only exists on BSD-derived systems; use PARLEY_PPROF instead.
func dumpStacksOnSignal() {}
