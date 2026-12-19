/* Hand-written model H5 of the vitess fakezk race in Promela (SPIN).
 * Same program and abstractions as models/tla/FakezkFine.tla: goroutines M (test) and L
 * (ActionEventLoop), locations CW (actionDir.childrenWatches) and CH (actionDir.children).
 * Happens-before is tracked with vector clocks; a race is an assertion failure.
 * -DFIXED adds the lock to Close.  -DLOCKSET switches to the Eraser lockset definition.
 * Each statement between labels is one step; d_step/atomic groups only bookkeeping that
 * belongs to one Go operation (one sync op or one access).
 */
#define M 0
#define L 1
#define CW 0
#define CH 1
#define NCH 4          /* channel ids 1..3 */
#define NONE 2

byte mu = NONE;
byte vc[4];            /* vc[t*2+u] : goroutine t's view of goroutine u */
byte muvc[2];
byte buf[NCH]; bool closed[NCH];
byte sendvc[8]; byte closevc[8];   /* [c*2+u] */
bool doneClosed; byte donevc[2];
byte wg2 = 1; byte wgvc[2];
byte cw[3]; byte cwlen = 0;
byte children = 1;     /* bit0 a1, bit1 a2 */
/* last write / last read per (location, goroutine): epoch = own clock, 0 = none */
byte lastw[4]; byte lastr[4];        /* [loc*2+t] */
bool lsw[4]; bool lsr[4];            /* lock held at that access (LOCKSET) */
bool race, panicked, badData;

#define join(a, b) vc[a*2+0] = (vc[a*2+0] > b[0] -> vc[a*2+0] : b[0]); vc[a*2+1] = (vc[a*2+1] > b[1] -> vc[a*2+1] : b[1])
#define other(t) (1 - t)

#ifdef LOCKSET
#define ACCESS(t, loc, w) d_step { \
  if :: (lastw[loc*2+other(t)] > 0 && !(lsw[loc*2+other(t)] && mu == t)) -> race = true :: else -> skip fi; \
  if :: (w && lastr[loc*2+other(t)] > 0 && !(lsr[loc*2+other(t)] && mu == t)) -> race = true :: else -> skip fi; \
  if :: w -> lastw[loc*2+t] = 1; lsw[loc*2+t] = (mu == t) :: else -> lastr[loc*2+t] = 1; lsr[loc*2+t] = (mu == t) fi }
#else
#define ACCESS(t, loc, w) d_step { \
  if :: (lastw[loc*2+other(t)] > 0 && lastw[loc*2+other(t)] > vc[t*2+other(t)]) -> race = true :: else -> skip fi; \
  if :: (w && lastr[loc*2+other(t)] > 0 && lastr[loc*2+other(t)] > vc[t*2+other(t)]) -> race = true :: else -> skip fi; \
  if :: w -> lastw[loc*2+t] = vc[t*2+t] :: else -> lastr[loc*2+t] = vc[t*2+t] fi }
#endif

#define LOCK(t)   atomic { mu == NONE -> mu = t; join(t, muvc) }
#define UNLOCK(t) d_step { muvc[0] = vc[t*2+0]; muvc[1] = vc[t*2+1]; vc[t*2+t]++; mu = NONE }
#define SEND(t, c) atomic { if :: closed[c] -> panicked = true :: else -> buf[c] == 0 -> buf[c] = 1; sendvc[c*2] = vc[t*2]; sendvc[c*2+1] = vc[t*2+1]; vc[t*2+t]++ fi }
#define CLOSE(t, c) d_step { if :: closed[c] -> panicked = true :: else -> closed[c] = true; closevc[c*2] = vc[t*2]; closevc[c*2+1] = vc[t*2+1]; vc[t*2+t]++ fi }

active proctype Main() {
  byte i;
  vc[M*2+M] = 1;
  /* wg2.Wait() */
  atomic { wg2 == 0 -> join(M, wgvc) };
  d_step { doneClosed = true; donevc[0] = vc[0]; donevc[1] = vc[1]; vc[M*2+M]++ };
  /* Create(a2) */
  LOCK(M);
  ACCESS(M, CH, 1); children = children | 2;
  i = 0;
  do :: i < cwlen -> SEND(M, cw[i]); CLOSE(M, cw[i]); i++
     :: else -> break od; skip;
  ACCESS(M, CW, 1); cwlen = 0;
  UNLOCK(M);
  /* Purge: Children, Get, Delete(a2) */
  LOCK(M); ACCESS(M, CH, 0); UNLOCK(M);
  LOCK(M); ACCESS(M, CH, 0); UNLOCK(M);
  LOCK(M); ACCESS(M, CH, 1); children = children & 1;
  i = 0;
  do :: i < cwlen -> SEND(M, cw[i]); i++
     :: else -> break od; skip;
  UNLOCK(M);
  /* ReadTabletActionPath */
  LOCK(M); ACCESS(M, CH, 0); UNLOCK(M);
  /* Close */
#ifdef FIXED
  LOCK(M);
#endif
  ACCESS(M, CW, 0);
  ACCESS(M, CH, 0);
  i = 0;
  do :: i < cwlen -> CLOSE(M, cw[i]); i++
     :: else -> break od; skip;
#ifdef FIXED
  UNLOCK(M);
#endif
}

active proctype Loop() {
  byte iter = 1, myc, snap, j;
  vc[L*2+L] = 1;
top: skip;
  LOCK(L);
  ACCESS(L, CW, 1); myc = iter; cw[cwlen] = myc; cwlen++;
  ACCESS(L, CH, 0); snap = children;
  UNLOCK(L);
  if :: snap == 0 -> goto sel
     :: snap != 0 && iter > 1 -> badData = true; goto end
     :: else -> skip fi;
  /* dispatch(a1): Get, Set/Create (lock edges only), Delete(a1) */
  LOCK(L); ACCESS(L, CH, 0); UNLOCK(L);
  LOCK(L); UNLOCK(L);
  LOCK(L); ACCESS(L, CH, 1); children = children & 2;
  j = 0;
  do :: j < cwlen -> SEND(L, cw[j]); j++
     :: else -> break od; skip;
  UNLOCK(L);
  d_step { wgvc[0] = vc[2]; wgvc[1] = vc[3]; vc[L*2+L]++; wg2 = 0 };
sel: skip;
  if
  :: atomic { (buf[myc] == 1 || closed[myc]) ->
       if :: buf[myc] == 1 -> buf[myc] = 0; vc[2] = (vc[2] > sendvc[myc*2] -> vc[2] : sendvc[myc*2]); vc[3] = (vc[3] > sendvc[myc*2+1] -> vc[3] : sendvc[myc*2+1])
          :: else -> vc[2] = (vc[2] > closevc[myc*2] -> vc[2] : closevc[myc*2]); vc[3] = (vc[3] > closevc[myc*2+1] -> vc[3] : closevc[myc*2+1]) fi };
     iter++;
     if :: iter > 3 -> goto end :: else -> goto top fi
  :: atomic { doneClosed -> join(L, donevc) }; goto end
  fi;
end:
  skip
}

#ifndef NOPROPS
active proctype Monitor() {
  /* one property at a time is selected with -DPROP_RACE / -DPROP_PANIC / -DPROP_BAD */
#ifdef PROP_RACE
  assert(!race);
#endif
#ifdef PROP_PANIC
  assert(!panicked);
#endif
#ifdef PROP_BAD
  assert(!badData);
#endif
}
#endif
