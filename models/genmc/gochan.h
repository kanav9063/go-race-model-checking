/*
 * gochan.h - Go concurrency primitives for GenMC models (C11 + pthreads).
 *
 * Purpose: let a model be a line-by-line transcription of Go code. Shared Go data stays
 * as plain C variables, so GenMC reports every data race on it by itself. The primitives
 * below give exactly the happens-before edges of the Go memory model and nothing more:
 *   - sync.Mutex          -> go_mutex (pthread_mutex_t): unlock -> later lock
 *   - buffered channel    -> go_chan with capacity 1 (only 0 and 1 are supported): send -> matching receive
 *   - unbuffered channel  -> capacity 0: the sender also waits for the receiver (both edges)
 *   - sync.RWMutex        -> go_rwmutex: go_rlock/go_runlock(m, g) and go_wlock/go_wunlock(m)
 *   - close(ch)           -> close -> any receive that sees the close
 *   - select              -> go_select2 / go_select3: picks among ready cases with a free
 *                            choice (every ready case is explored), blocks if none is ready
 *   - sync.WaitGroup      -> go_wg: Done -> Wait return
 *   - go f()              -> go_start (pthread_create): the go statement -> f's start
 * A blocked goroutine is modelled with __VERIFIER_assume, so GenMC drops executions where
 * it never unblocks and reports them as "blocked" (a hang is visible there).
 * A send on a closed channel, closing a closed channel, and a negative WaitGroup counter
 * fail an assertion, like the Go runtime panic.
 */
#ifndef GOCHAN_H
#define GOCHAN_H
#include <pthread.h>
#include <stdatomic.h>
#include <assert.h>
#include <genmc.h>


typedef pthread_mutex_t go_mutex;
#define GO_MUTEX_INIT PTHREAD_MUTEX_INITIALIZER
#define go_lock(m)   pthread_mutex_lock(m)
#define go_unlock(m) pthread_mutex_unlock(m)

/* Channels of capacity 0 (unbuffered) or 1, built from atomics so that ONLY the Go edges
 * exist: a send happens-before the receive that takes its value; for capacity 1 the k-th
 * receive happens-before the (k+1)-th send completes; for capacity 0 the receive also
 * happens-before the send completes; close happens-before a receive that sees the close.
 * Readiness checks (go_can_recv, used by select) use relaxed loads and create no edge.
 * state: 0 empty, 1 a sender is writing, 2 full, 3 a receiver is reading. */
typedef struct {
	int cap;              /* 0 or 1 (Go capacity) */
	atomic_int state;
	atomic_int val;
	atomic_int closed;
} go_chan;
#define GO_CHAN_INIT(c) { (c), 0, 0, 0 }

static inline int go_can_recv(go_chan *ch)
{
	return atomic_load_explicit(&ch->state, memory_order_relaxed) == 2 ||
	       atomic_load_explicit(&ch->closed, memory_order_relaxed);
}

static inline void go_send(go_chan *ch, int v)
{
	assert(ch->cap == 0 || ch->cap == 1);
	assert(!atomic_load_explicit(&ch->closed, memory_order_acquire) && "send on closed channel");
	int e = 0;
	/* wait for an empty slot; acquire pairs with the previous receiver's release */
	__VERIFIER_assume(atomic_compare_exchange_strong_explicit(&ch->state, &e, 1,
	                  memory_order_acquire, memory_order_relaxed));
	atomic_store_explicit(&ch->val, v, memory_order_relaxed);
	atomic_store_explicit(&ch->state, 2, memory_order_release);
	if (ch->cap == 0)  /* unbuffered: the send completes after the receive */
		__VERIFIER_assume(atomic_load_explicit(&ch->state, memory_order_acquire) != 2);
}

/* returns the value; *ok = 0 when the channel is closed and empty (zero value) */
static inline int go_recv(go_chan *ch, int *ok)
{
	int full = 2, v = 0, k = 0;
	if (atomic_compare_exchange_strong_explicit(&ch->state, &full, 3,
	                  memory_order_acquire, memory_order_relaxed)) {
		v = atomic_load_explicit(&ch->val, memory_order_relaxed);
		atomic_store_explicit(&ch->state, 0, memory_order_release);
		k = 1;
	} else {
		/* nothing buffered: block until the channel is closed */
		__VERIFIER_assume(atomic_load_explicit(&ch->closed, memory_order_acquire));
	}
	if (ok) *ok = k;
	return v;
}

static inline void go_close(go_chan *ch)
{
	int was = atomic_exchange_explicit(&ch->closed, 1, memory_order_release);
	assert(!was && "close of closed channel");
}

/* sync.RWMutex for up to GO_RW_MAXG goroutines (pass a small goroutine index g).
 * Edges exactly as Go's race detector: Unlock -> later RLock and Lock; RUnlock -> later Lock;
 * readers are NOT ordered with each other (two RLock holders that write shared data race).
 * Exclusion uses Dekker-style flags with sequentially consistent atomics; a reader only reads
 * the writer flag and a writer only reads reader flags, so readers never synchronize. */
#define GO_RW_MAXG 4
typedef struct { atomic_int w; atomic_int r[GO_RW_MAXG]; } go_rwmutex;
#define GO_RWMUTEX_INIT { 0, {0} }
static inline void go_rlock(go_rwmutex *m, int g)
{
	atomic_store_explicit(&m->r[g], 1, memory_order_seq_cst);
	__VERIFIER_assume(atomic_load_explicit(&m->w, memory_order_seq_cst) == 0);
}
static inline void go_runlock(go_rwmutex *m, int g)
{
	atomic_store_explicit(&m->r[g], 0, memory_order_seq_cst);
}
static inline void go_wlock(go_rwmutex *m)
{
	int z = 0;
	__VERIFIER_assume(atomic_compare_exchange_strong_explicit(&m->w, &z, 1,
	                  memory_order_seq_cst, memory_order_seq_cst));
	for (int i = 0; i < GO_RW_MAXG; i++)
		__VERIFIER_assume(atomic_load_explicit(&m->r[i], memory_order_seq_cst) == 0);
}
static inline void go_wunlock(go_rwmutex *m)
{
	atomic_store_explicit(&m->w, 0, memory_order_seq_cst);
}

/* Free choice for select: one helper thread flips each coin; a goroutine reads it
 * without ordering, so both values are explored. Call go_coin_start() once in main. */
static atomic_int go__coin[4];
static void *go__coin_thread(void *a)
{
	for (int i = 0; i < 4; i++)
		atomic_store_explicit(&go__coin[i], 1, memory_order_relaxed);
	return 0;
}
static inline void go_coin_start(void)
{
	pthread_t t;
	pthread_create(&t, 0, go__coin_thread, 0);
}
static inline int go__flip(int i) { return atomic_load_explicit(&go__coin[i & 3], memory_order_relaxed); }

/* select over two receive cases. Returns 0 or 1 (the case taken); *ok as in go_recv. */
static inline int go_select2_recv(go_chan *a, go_chan *b, int *val, int *ok, int coin)
{
	int ra = go_can_recv(a), rb = go_can_recv(b);
	__VERIFIER_assume(ra || rb);
	int pick = (ra && rb) ? go__flip(coin) : (ra ? 0 : 1);
	int v = go_recv(pick == 0 ? a : b, ok);
	if (val) *val = v;
	return pick;
}

/* WaitGroup: Done (release) happens-before the return of a Wait (acquire) that sees zero.
 * Done calls are not ordered with each other, as in Go's race detector. */
typedef struct { atomic_int n; } go_wg;
#define GO_WG_INIT { 0 }
static inline void go_wg_add(go_wg *w, int d)
{
	int old = atomic_fetch_add_explicit(&w->n, d, memory_order_release);
	assert(old + d >= 0 && "sync: negative WaitGroup counter");
}
#define go_wg_done(w) go_wg_add((w), -1)
static inline void go_wg_wait(go_wg *w)
{
	__VERIFIER_assume(atomic_load_explicit(&w->n, memory_order_acquire) == 0);
}

/* go f(arg) */
static inline void go_start(void *(*f)(void *), void *arg)
{
	pthread_t t;
	pthread_create(&t, 0, f, arg);
}
#endif
