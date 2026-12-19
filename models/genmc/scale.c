/* Hand model H6: the fakezk test transcribed line by line onto gochan.h (GenMC).
 * Shared Go data: conn fields and the action directory node, and the test's local
 * actionPath, captured by the dispatch closure. -DFIXED = upstream fix. */
#include "../lib/gochan.h"

go_mutex mu = GO_MUTEX_INIT;
go_chan *cw[8];      int cw_len = 0;        /* actionDir.childrenWatches */
int children = 1;                           /* actionDir.children: bit0 a1, bit1 a2 */
int actionPath = 1;                         /* test local, captured by the closure */
go_chan watch[8] = { GO_CHAN_INIT(1), GO_CHAN_INIT(1), GO_CHAN_INIT(1), GO_CHAN_INIT(1), GO_CHAN_INIT(1), GO_CHAN_INIT(1), GO_CHAN_INIT(1), GO_CHAN_INIT(1) };
go_chan done = GO_CHAN_INIT(1);             /* make(chan struct{}, 1) */
go_wg wg2 = GO_WG_INIT;

int ChildrenW(int k) {                      /* fakezk.go:137-153 */
	go_lock(&mu);
	cw[cw_len] = &watch[k];
	cw_len = cw_len + 1;                    /* append (line 148) */
	int snap = children;
	go_unlock(&mu);
	return snap;
}
void Get(void) { go_lock(&mu); int x = children; (void)x; go_unlock(&mu); }
void Delete(int bit) {                      /* parent.childrenWatches each get an event */
	go_lock(&mu);
	children &= ~bit;
	for (int i = 0; i < cw_len; i++) go_send(cw[i], 1);
	go_unlock(&mu);
}
void Create(int bit) {
	go_lock(&mu);
	children |= bit;
	for (int i = 0; i < cw_len; i++) { go_send(cw[i], 1); go_close(cw[i]); }
	cw_len = 0;
	go_unlock(&mu);
}
void Close(void) {
#ifdef FIXED
	go_lock(&mu);
#endif
	int n = cw_len; int c = children; (void)c;
	for (int i = 0; i < n; i++) go_close(cw[i]);
#ifdef FIXED
	go_unlock(&mu);
#endif
}

void dispatch(void) {                       /* the test's closure (action.go:86-117) */
#ifndef NO_AP
	int ap = actionPath; (void)ap;          /* action.go:89 */
#endif
	Get(); Get();                           /* ReadTabletActionPath, Update/Store */
	Delete(1);                              /* UnblockTabletAction */
	go_wg_done(&wg2);                       /* action.go:116 */
}

void *ActionEventLoop(void *arg) {          /* agent.go:97-120 */
	for (int iter = 1; iter <= ITER; iter++) {
		int snap = ChildrenW(iter);
		if (snap) {                         /* handleActionQueue dispatches pending actions */
#ifdef NO_SECOND_DISPATCH
			if (iter > 1) return 0;
#endif
			dispatch();
		}
		int ok;
		if (go_select2_recv(&watch[iter], &done, 0, &ok, iter) == 1) return 0;
	}
	return 0;
}

int main(void) {
	go_coin_start();
	go_wg_add(&wg2, 1);
	go_start(ActionEventLoop, 0);
	go_wg_wait(&wg2);                       /* action.go:122 */
	go_close(&done);                        /* action.go:123 */
	Create(2);                              /* WriteTabletAction(contents2) */
#ifndef NO_AP
	actionPath = 2;                         /* action.go:128 */
#endif
	Get(); Get(); Delete(2);                /* PurgeTabletActions */
	Get();                                  /* ReadTabletActionPath */
	Close();                                /* ts.Close() */
	return 0;
}
/* NOISE goroutines: extra goroutines that each do K locked reads of children (like the wg1 waiter /
 * other test helpers): they only add interleavings, no new race. Started from a constructor so main stays unchanged. */
#if NOISE > 0
static void *noise(void *a) { for (int k = 0; k < 2; k++) { go_lock(&mu); int c = children; (void)c; go_unlock(&mu); } return 0; }
__attribute__((constructor)) static void start_noise(void) { for (int i = 0; i < NOISE; i++) go_start(noise, 0); }
#endif
