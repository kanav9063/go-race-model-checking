// +build race

// Package fvgate holds three tools for grading data-race fixes on real Go code:
//
//   At(name)                order gate: with FVGATE_SCHED set, goroutines pass named
//                           gates in exactly the listed order; every hit is logged.
//   GuardedBy(l, p, n)      rule probe: a helper goroutine takes lock l and tells the
//                           race detector "I write p" (no real write). Any program
//                           access to p that does not hold l is then reported.
//   WritesGuardedBy(l,p,n)  rule probe that reads: only program writes without l are reported.
//
// Nothing here adds a happens-before edge between program goroutines: shared state is
// guarded by a pipe token taken with raw system calls, which the race detector does not see,
// and every function is marked go:norace. No program value is changed.
package fvgate

import (
	"os"
	"reflect"
	"runtime"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

type probe struct {
	l    sync.Locker
	p    unsafe.Pointer
	n    int
	wr   bool
	stop bool
	done chan struct{}
}

var (
	on       bool
	sched    []string
	pos      int
	broken   bool
	logFD    = -1
	timeout  = 2000 * time.Millisecond
	probeOn  bool
	probeGap = 200 * time.Microsecond
	tokR     int
	tokW     int
	seq      int
	busy     int
	passAt   time.Time
	grace    = 20 * time.Millisecond
	nprobe   int
	probes   [64]probe
	stall    time.Duration
	stallN   = 300
	stalled  int
	// fvfp 2026-12-14: preemption mode. FVGATE_PREEMPT lists gate-hit indices (1-based, counted over all
	// goroutines); at those hits the goroutine sleeps FVGATE_PREEMPT_MS before going on. Used to explore
	// the real code's orders at the gates without a model.
	preempt   map[int]bool
	preemptD  = 20 * time.Millisecond
	hits      int
)

//go:norace
func init() {
	s := os.Getenv("FVGATE_SCHED")
	lg := os.Getenv("FVGATE_LOG")
	probeOn = os.Getenv("FVGATE_PROBE") == "1"
	pp := os.Getenv("FVGATE_PREEMPT")
	if s == "" && lg == "" && !probeOn && pp == "" {
		return
	}
	if pp != "" {
		preempt = map[int]bool{}
		start := 0
		for i := 0; i <= len(pp); i++ {
			if i == len(pp) || pp[i] == ',' {
				if v := atoi(pp[start:i]); v > 0 {
					preempt[v] = true
				}
				start = i + 1
			}
		}
		if v := atoi(os.Getenv("FVGATE_PREEMPT_MS")); v > 0 {
			preemptD = time.Duration(v) * time.Millisecond
		}
	}
	var p [2]int
	if syscall.Pipe(p[:]) != nil {
		return
	}
	tokR, tokW = p[0], p[1]
	syscall.CloseOnExec(tokR)
	syscall.CloseOnExec(tokW)
	if s != "" {
		start := 0
		for i := 0; i <= len(s); i++ {
			if i == len(s) || s[i] == ',' {
				if i > start {
					sched = append(sched, s[start:i])
				}
				start = i + 1
			}
		}
	}
	if v := atoi(os.Getenv("FVGATE_TIMEOUT_MS")); v > 0 {
		timeout = time.Duration(v) * time.Millisecond
	}
	if v := atoi(os.Getenv("FVGATE_GRACE_MS")); v > 0 {
		grace = time.Duration(v) * time.Millisecond
	}
	if v := atoi(os.Getenv("FVGATE_PROBE_US")); v > 0 {
		probeGap = time.Duration(v) * time.Microsecond
	}
	// stall mode: the first FVGATE_STALL_N gate hits wait FVGATE_STALL_US, so that a rule probe
	// gets a window right before each gated statement
	if v := atoi(os.Getenv("FVGATE_STALL_US")); v > 0 {
		stall = time.Duration(v) * time.Microsecond
	}
	if v := atoi(os.Getenv("FVGATE_STALL_N")); v > 0 {
		stallN = v
	}
	if lg != "" {
		fd, err := syscall.Open(lg, syscall.O_WRONLY|syscall.O_CREAT|syscall.O_APPEND, 0666)
		if err == nil {
			logFD = fd
			syscall.CloseOnExec(fd)
		}
	}
	on = true
	ul()
}

//go:norace
func atoi(s string) int {
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0
		}
		n = n*10 + int(s[i]-'0')
	}
	return n
}

// lk and ul are a lock the race detector cannot see: one byte in a pipe.
//go:norace
func lk() {
	var b [1]byte
	for {
		n, _, e := syscall.Syscall(syscall.SYS_READ, uintptr(tokR), uintptr(unsafe.Pointer(&b[0])), 1)
		if n == 1 {
			return
		}
		if e != syscall.EINTR && e != syscall.EAGAIN {
			return
		}
	}
}

//go:norace
func ul() {
	b := [1]byte{1}
	for {
		n, _, e := syscall.Syscall(syscall.SYS_WRITE, uintptr(tokW), uintptr(unsafe.Pointer(&b[0])), 1)
		if n == 1 || (e != syscall.EINTR && e != syscall.EAGAIN) {
			return
		}
	}
}

//go:norace
func goid() int {
	var b [40]byte
	n := runtime.Stack(b[:], false)
	id := 0
	for i := 10; i < n; i++ {
		c := b[i]
		if c < '0' || c > '9' {
			break
		}
		id = id*10 + int(c-'0')
	}
	return id
}

// ev writes one log line: "seq kind name goroutine pos". Caller holds the token.
//go:norace
func ev(kind, name string, g int) {
	seq++
	if kind == "DONE" || kind == "BROKEN" {
		// marker on stderr: a race report printed after it came after the forced part of the run
		m := "FVGATE " + kind + "\n"
		syscall.Write(2, []byte(m))
	}
	if logFD < 0 {
		return
	}
	var b [256]byte
	i := putInt(b[:], 0, seq)
	b[i] = ' '
	i++
	i += copy(b[i:], kind)
	b[i] = ' '
	i++
	if len(name) > 160 {
		name = name[:160]
	}
	i += copy(b[i:], name)
	b[i] = ' '
	i++
	i = putInt(b[:], i, g)
	b[i] = ' '
	i++
	i = putInt(b[:], i, pos)
	b[i] = '\n'
	i++
	syscall.Syscall(syscall.SYS_WRITE, uintptr(logFD), uintptr(unsafe.Pointer(&b[0])), uintptr(i))
}

//go:norace
func putInt(b []byte, i, v int) int {
	if v == 0 {
		b[i] = '0'
		return i + 1
	}
	var t [20]byte
	n := 0
	for v > 0 {
		t[n] = byte('0' + v%10)
		v /= 10
		n++
	}
	for n > 0 {
		n--
		b[i] = t[n]
		i++
	}
	return i
}

//go:norace
func remaining(name string) bool {
	for i := pos; i < len(sched); i++ {
		if sched[i] == name {
			return true
		}
	}
	return false
}

// At is an order gate. Without a schedule it only logs the hit.
// With a schedule, a gate passes when it is the next name in the schedule AND the goroutine
// that passed the previous scheduled gate has reached its own next gate (its step is done),
// or has not reached one for `grace` (it is blocked or finished).
//go:norace
func At(name string) {
	if !on {
		return
	}
	if stall > 0 && stalled < stallN {
		stalled++
		time.Sleep(stall)
	}
	g := goid()
	if preempt != nil {
		lk()
		hits++
		h := hits
		if preempt[h] {
			ev("preempt", name, g)
		}
		ul()
		if preempt[h] {
			time.Sleep(preemptD)
		}
	}
	lk()
	if busy == g {
		busy = 0
	}
	if broken || !remaining(name) {
		ev("free", name, g)
		ul()
		return
	}
	ul()
	start := time.Now()
	for {
		lk()
		if broken || !remaining(name) {
			ev("free", name, g)
			ul()
			return
		}
		if sched[pos] == name && (busy == 0 || time.Since(passAt) > grace) {
			pos++
			busy = g
			passAt = time.Now()
			ev("pass", name, g)
			if pos == len(sched) {
				ev("DONE", "-", g)
			}
			ul()
			return
		}
		if time.Since(start) > timeout {
			broken = true
			ev("BROKEN", name, g)
			ul()
			return
		}
		ul()
		time.Sleep(50 * time.Microsecond)
	}
}

// GuardedBy starts a probe for the rule "every access to the n bytes at p holds l".
//go:norace
func GuardedBy(l sync.Locker, p unsafe.Pointer, n uintptr) { startProbe(l, p, n, true) }

// WritesGuardedBy starts a probe for the rule "every write to the n bytes at p holds l".
//go:norace
func WritesGuardedBy(l sync.Locker, p unsafe.Pointer, n uintptr) { startProbe(l, p, n, false) }

//go:norace
func startProbe(l sync.Locker, p unsafe.Pointer, n uintptr, wr bool) {
	if !on || !probeOn || p == nil || l == nil || n == 0 {
		return
	}
	lk()
	for i := 0; i < nprobe; i++ {
		if probes[i].l == l && probes[i].p == p && probes[i].wr == wr && !probes[i].stop {
			ul()
			return
		}
	}
	if nprobe >= len(probes) {
		ul()
		return
	}
	pr := &probes[nprobe]
	nprobe++
	pr.l, pr.p, pr.n, pr.wr = l, p, int(n), wr
	pr.done = make(chan struct{})
	ev("probe", "start", goid())
	ul()
	go runProbe(pr)
}

//go:norace
func touch(pr *probe) {
	pr.l.Lock()
	if pr.wr {
		runtime.RaceWriteRange(pr.p, pr.n)
	} else {
		runtime.RaceReadRange(pr.p, pr.n)
	}
	pr.l.Unlock()
}

// runProbe touches often at first (short tests), then every probeGap, and once more
// after Release, so an access made just before Release is still compared.
//go:norace
func runProbe(pr *probe) {
	for i := 0; !pr.stop; i++ {
		touch(pr)
		if i < 300 {
			runtime.Gosched()
		} else {
			time.Sleep(probeGap)
		}
	}
	touch(pr)
	close(pr.done)
}

// censusMu is held only by census probes, never by program code.
var censusMu sync.Mutex

// Watch starts a census probe on the n bytes at p: a helper goroutine tells the race detector
// "I write p" while holding a lock that no program goroutine ever takes. Every program access
// to p (read or write, locked or not) by another goroutine is then reported with its source line.
// Round 3 (2026-12-04): used to list the real access sites and compare them with the model's gates.
//go:norace
func Watch(p unsafe.Pointer, n uintptr) { startProbe(&censusMu, p, n, true) }

// Release stops the probes on lock l and waits for them, so later accesses by the
// caller are ordered after the probe's last access.
//go:norace
func Release(l sync.Locker) {
	if !on || !probeOn {
		return
	}
	var ds []chan struct{}
	lk()
	for i := 0; i < nprobe; i++ {
		if probes[i].l == l && !probes[i].stop {
			probes[i].stop = true
			ds = append(ds, probes[i].done)
		}
	}
	ul()
	for _, d := range ds {
		<-d
	}
}

// MapPtr returns the address the race detector uses for operations on map m.
//go:norace
func MapPtr(m interface{}) unsafe.Pointer {
	v := reflect.ValueOf(m)
	if v.Kind() != reflect.Map || v.IsNil() {
		return nil
	}
	return unsafe.Pointer(v.Pointer())
}
