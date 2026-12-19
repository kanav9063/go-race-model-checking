--------------------------- MODULE GoRaceTemplate ---------------------------
(***************************************************************************)
(* v2 (2026-11-30): Recv ticks the receiver's clock after releasing it.   *)
(* Bug found by trial i-lib-tla-opus-1; v1 kept as GoRaceTemplate.v1.tla.  *)
(* Template for modelling Go goroutines in PlusCal with data-race checking  *)
(* built in. Copy this file, rename the module, fill in the parts marked    *)
(* FILL, translate with pcal, and check the invariants NoRace, NoPanic and  *)
(* deadlock freedom with TLC.                                               *)
(*                                                                          *)
(* The macros implement the Go memory model's happens-before edges with     *)
(* vector clocks, exactly as Go's -race detector does:                      *)
(*   Lock/Unlock (sync.Mutex), RLock/RUnlock (sync.RWMutex: readers are NOT *)
(*   ordered with each other), Send/Recv/CloseCh (channels of capacity 0    *)
(*   or 1), WgAdd/WgDone/WgWait (sync.WaitGroup).                           *)
(* Access(t, loc, isWrite) records one access to shared Go memory and sets  *)
(* race := TRUE when it conflicts with an earlier access by another         *)
(* goroutine that does not happen-before it.                                *)
(*                                                                          *)
(* Rules for the model:                                                     *)
(*  - one label per Go statement that touches shared memory or synchronises *)
(*    (each Access, Lock, Unlock, Send, Recv, CloseCh, WgDone, WgWait gets  *)
(*    its own label); never two of them in one label;                       *)
(*  - every location touched by two goroutines is in Locs, including test   *)
(*    locals captured by closures;                                          *)
(*  - a select is an either/or whose branches start with the readiness test *)
(*    (CanRecv(c) or ChClosed... see below), so all ready cases are explored.*)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets, TLC

\* FILL: goroutine names, shared locations, channels, mutexes, wait groups.
Thr     == {"g1", "g2"}
Locs    == {"x"}
Chans   == {"c"}
ChanCap == [c \in Chans |-> 1]          \* 0 = unbuffered, 1 = buffered(1)
Mutexes == {"mu"}
WGs     == {"wg"}

Zero       == [t \in Thr |-> 0]
Max(a, b)  == IF a > b THEN a ELSE b
Join(v, w) == [t \in Thr |-> Max(v[t], w[t])]
Tick(v, t) == [v EXCEPT ![t] = @ + 1]

(* --algorithm template
variables
  \* ---- library state (do not edit) ----
  VC      = [t \in Thr |-> [u \in Thr |-> IF u = t THEN 1 ELSE 0]];
  owner   = [m \in Mutexes |-> "none"];      \* writer holding the mutex
  readers = [m \in Mutexes |-> {}];          \* goroutines holding RLock
  mVC     = [m \in Mutexes |-> Zero];        \* clock released by Unlock
  rVC     = [m \in Mutexes |-> Zero];        \* clocks released by RUnlock (joined)
  cbuf    = [c \in Chans |-> 0];             \* values in the channel (0/1)
  cclosed = [c \in Chans |-> FALSE];
  csVC    = [c \in Chans |-> Zero];          \* sender's clock for the buffered value
  crVC    = [c \in Chans |-> Zero];          \* last receiver's clock (cap 0: send completes after it)
  crecvd  = [c \in Chans |-> 0];             \* receives so far (cap 0 hand-off)
  cccVC   = [c \in Chans |-> Zero];          \* clock at close
  wgN     = [w \in WGs |-> 0];
  wgVC    = [w \in WGs |-> Zero];
  hist    = [l \in Locs |-> {}];
  race = FALSE; raceInfo = <<>>; panicked = FALSE; panicInfo = "";
  \* ---- FILL: program variables (abstracted Go data) ----

define
  HB(h, t)  == h.vc[h.t] <= VC[t][h.t]
  Conf(l, t, w) == {h \in hist[l] : h.t # t /\ (h.w \/ w) /\ ~HB(h, t)}
  Rec(l, t, w)  == {h \in hist[l] : ~(h.t = t /\ h.w = w)} \cup {[t |-> t, w |-> w, vc |-> VC[t]]}
  CanRecv(c) == cbuf[c] = 1 \/ cclosed[c]
  NoRace  == ~race
  NoPanic == ~panicked
end define;

macro Access(t, l, w) begin
  if Conf(l, t, w) # {} then race := TRUE; raceInfo := <<t, l, w, Conf(l, t, w)>>; end if;
  hist[l] := Rec(l, t, w);
end macro;

macro Lock(t, m) begin
  await owner[m] = "none" /\ readers[m] = {};
  owner[m] := t;
  VC[t] := Join(Join(VC[t], mVC[m]), rVC[m]);
end macro;

macro Unlock(t, m) begin
  mVC[m] := VC[t];
  VC[t] := Tick(VC[t], t);
  owner[m] := "none";
end macro;

macro RLock(t, m) begin
  await owner[m] = "none";
  readers[m] := readers[m] \cup {t};
  VC[t] := Join(VC[t], mVC[m]);          \* Unlock -> RLock; readers do not order each other
end macro;

macro RUnlock(t, m) begin
  rVC[m] := Join(rVC[m], VC[t]);          \* RUnlock -> later Lock
  VC[t] := Tick(VC[t], t);
  readers[m] := readers[m] \ {t};
end macro;

\* Send blocks while the buffer is full; for capacity 0 it then waits in SendDone.
macro Send(t, c) begin
  if cclosed[c] then panicked := TRUE; panicInfo := "send on closed channel";
  else
    await cbuf[c] = 0;
    cbuf[c] := 1;
    csVC[c] := VC[t];
    VC[t] := Join(Tick(VC[t], t), crVC[c]);   \* k-th receive -> (k+1)-th send (cap 1)
  end if;
end macro;

\* Use after Send for an unbuffered channel, in the next label: waits for the receiver.
macro SendDone(t, c) begin
  await cbuf[c] = 0;
  VC[t] := Join(VC[t], crVC[c]);
end macro;

macro Recv(t, c) begin
  await cbuf[c] = 1 \/ cclosed[c];
  if cbuf[c] = 1 then
    cbuf[c] := 0;
    crVC[c] := Join(VC[t], csVC[c]);          \* this receive releases to the next send (cap 1) / the waiting sender (cap 0)
    VC[t] := Tick(Join(VC[t], csVC[c]), t);   \* v2 fix: tick after releasing, so later accesses are not covered
  else
    VC[t] := Join(VC[t], cccVC[c]);
  end if;
end macro;

macro CloseCh(t, c) begin
  if cclosed[c] then panicked := TRUE; panicInfo := "close of closed channel";
  else
    cclosed[c] := TRUE;
    cccVC[c] := VC[t];
    VC[t] := Tick(VC[t], t);
  end if;
end macro;

macro WgAdd(t, w, d) begin
  if wgN[w] + d < 0 then panicked := TRUE; panicInfo := "negative WaitGroup counter";
  else wgN[w] := wgN[w] + d; end if;
end macro;

macro WgDone(t, w) begin
  if wgN[w] = 0 then panicked := TRUE; panicInfo := "negative WaitGroup counter";
  else
    wgN[w] := wgN[w] - 1;
    wgVC[w] := Join(wgVC[w], VC[t]);
    VC[t] := Tick(VC[t], t);
  end if;
end macro;

macro WgWait(t, w) begin
  await wgN[w] = 0;
  VC[t] := Join(VC[t], wgVC[w]);
end macro;

\* ---- FILL: one process per goroutine. Example: ----
process G1 = "g1"
begin
g1_lock:   Lock("g1", "mu");
g1_write:  Access("g1", "x", TRUE);
g1_unlock: Unlock("g1", "mu");
g1_send:   Send("g1", "c");
end process;

process G2 = "g2"
begin
g2_recv:   Recv("g2", "c");
g2_read:   Access("g2", "x", FALSE);
end process;
end algorithm; *)

\* BEGIN TRANSLATION
\* END TRANSLATION
=============================================================================
