----------------------------- MODULE Model -----------------------------
(***************************************************************************)
(* Template for a Go data-race model checked by `fvg tlc`.                  *)
(* Copy this file to Model.tla, rename the module to Model, fill the parts  *)
(* marked FILL. Do not change the library macros.                           *)
(*                                                                          *)
(* The macros follow the happens-before rules of Go's race detector with    *)
(* vector clocks: Lock/Unlock, RLock/RUnlock (readers are not ordered with  *)
(* each other), Send/Recv/CloseCh (channel capacity 0 or 1), WgAdd/WgDone/  *)
(* WgWait, Spawn (go statement), AtomicLoad/AtomicStore.                    *)
(* Access(t, loc, isWrite) records one access to shared memory and sets     *)
(* race := TRUE when it conflicts with an earlier access by another         *)
(* goroutine that does not happen-before it.                                *)
(*                                                                          *)
(* Gate(name) ties a model step to the real code: the real code has         *)
(* fvgate.At("name") at the same point. With Track = TRUE the model records *)
(* the order of gates in glog; a counterexample's glog is then forced on    *)
(* the real code. With a non-empty Trace the model may only take gates in   *)
(* the order of Trace (used to check that a real run is a path of the model)*)
(* One label holds at most one Gate.                                        *)
(*                                                                          *)
(* Rules:                                                                   *)
(*  - one label per Go statement that touches shared memory or synchronises;*)
(*    never two of them in one label. Gate(...) goes first in the label of  *)
(*    the step it guards.                                                   *)
(*  - every location touched by two goroutines is in Locs.                  *)
(*  - use the constant Fix to switch between code variants, for example     *)
(*    if Fix # "buggy" then Lock(...) end if.                               *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets, TLC

CONSTANTS Fix,     \* "buggy", "human", "agent", ... : which code variant
          Track,   \* TRUE: record gate order in glog
          Trace,   \* <<>> or a sequence of gate names the model must follow
          Slack    \* 0: follow Trace exactly; k: a gate may come up to k places early

\* FILL: goroutine names, shared locations, channels, mutexes, wait groups, atomics.
\* g1 = test goroutine (CheckActions + deferred ts.Close), g2 = ActionEventLoop goroutine.
\* cw = stat.childrenWatches of the tablet's action node; done = the done channel;
\* c1..c3 = the watch channel ChildrenW makes in loop rounds 1..3 of g2.
Thr     == {"g1", "g2"}
Locs    == {"cw", "ew", "nd", "nd2", "al"}
\* ew  = zconn.existWatches map; nd = watch fields of the contents1 action node;
\* nd2 = watch fields of the contents2 action node; al = watch fields of the actionlog nodes
\* (written by Create in StoreTabletActionResponse, read by closeAllWatches). a = zconn.closed (cand).
Chans   == {"done", "c1", "c2", "c3"}
ChanCap == [c \in Chans |-> 1]          \* 0 = unbuffered, 1 = buffered(1)
Mutexes == {"mu"}
WGs     == {"wg2"}
Atoms   == {"a"}
CH      == <<"c1", "c2", "c3">>
Rounds  == 3
Roots   == {"g1"}                       \* goroutines that exist at the start (the test goroutine)

Zero       == [t \in Thr |-> 0]
FvFree(S)  == CHOOSE k \in 1..(Len(Trace) + 1) : k \notin S /\ \A m \in 1..(k - 1) : m \in S
FvMin(a, b) == IF a < b THEN a ELSE b
Max(a, b)  == IF a > b THEN a ELSE b
Join(v, w) == [t \in Thr |-> Max(v[t], w[t])]
Tick(v, t) == [v EXCEPT ![t] = @ + 1]

(* --algorithm model
variables
  \* ---- library state (do not edit) ----
  VC      = [t \in Thr |-> [u \in Thr |-> IF u = t THEN 1 ELSE 0]];
  started = [t \in Thr |-> t \in Roots];      \* set by Spawn for the others
  owner   = [m \in Mutexes |-> "none"];
  readers = [m \in Mutexes |-> {}];
  mVC     = [m \in Mutexes |-> Zero];
  rVC     = [m \in Mutexes |-> Zero];
  cbuf    = [c \in Chans |-> 0];
  cclosed = [c \in Chans |-> FALSE];
  csVC    = [c \in Chans |-> Zero];
  crVC    = [c \in Chans |-> Zero];
  cccVC   = [c \in Chans |-> Zero];
  wgN     = [w \in WGs |-> 0];
  wgVC    = [w \in WGs |-> Zero];
  aVC     = [a \in Atoms |-> Zero];
  hist    = [l \in Locs |-> {}];
  race = FALSE; raceInfo = <<>>; panicked = FALSE; panicInfo = "";
  glog = <<>>; ti = 1; used = {};
  \* ---- FILL: program variables (abstracted Go data) ----
  cwl  = <<>>;        \* channels now in cw (append by ChildrenW, nil by Create)
  kids = TRUE;        \* the action node has a child (contents1 exists when g2 starts)
  cwrace = FALSE;     \* an unordered pair of accesses on cw happened (the bug)
  closedv = 0;        \* zconn.closed (cand only)

define
  ND(i) == IF i = 0 THEN "nd" ELSE "nd2"
  HB(h, t)  == h.vc[h.t] <= VC[t][h.t]
  Conf(l, t, w) == {h \in hist[l] : h.t # t /\ (h.w \/ w) /\ ~HB(h, t)}
  Rec(l, t, w)  == {h \in hist[l] : ~(h.t = t /\ h.w = w)} \cup {[t |-> t, w |-> w, vc |-> VC[t]]}
  CanRecv(c) == cbuf[c] = 1 \/ cclosed[c]
  NoRace  == ~race
  NoPanic == ~panicked
  \* the bug's failure: Close walks the action node's childrenWatches while ChildrenW
  \* appends to it, with nothing ordering the two (torn slice header: a watch missed or
  \* a stale backing array closed). In this model that is an unordered pair on cw.
  NoBugFailure == ~cwrace
end define;

macro Gate(g) begin
  if Trace # <<>> then
    with j \in {k \in ti..FvMin(ti + Slack, Len(Trace)) : k \notin used /\ Trace[k] = g} do
      used := used \cup {j};
      ti := FvFree(used \cup {j});
    end with;
  elsif Track then
    glog := Append(glog, g);
  end if;
end macro;

macro Access(t, l, w) begin
  if Conf(l, t, w) # {} then race := TRUE; raceInfo := <<t, l, w, Conf(l, t, w)>>; end if;
  hist[l] := Rec(l, t, w);
end macro;

\* go statement: parent t starts child c. The child's first label must be: await started[self].
macro Spawn(t, c) begin
  VC[c] := Join(VC[c], VC[t]) || VC[t] := Tick(VC[t], t);
  started[c] := TRUE;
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
  VC[t] := Join(VC[t], mVC[m]);
end macro;

macro RUnlock(t, m) begin
  rVC[m] := Join(rVC[m], VC[t]);
  VC[t] := Tick(VC[t], t);
  readers[m] := readers[m] \ {t};
end macro;

\* Send blocks while the buffer is full; for capacity 0 use SendDone in the next label.
macro Send(t, c) begin
  if cclosed[c] then panicked := TRUE; panicInfo := "send on closed channel";
  else
    await cbuf[c] = 0;
    cbuf[c] := 1;
    csVC[c] := VC[t];
    VC[t] := Join(Tick(VC[t], t), crVC[c]);
  end if;
end macro;

macro SendDone(t, c) begin
  await cbuf[c] = 0;
  VC[t] := Join(VC[t], crVC[c]);
end macro;

macro Recv(t, c) begin
  await cbuf[c] = 1 \/ cclosed[c];
  if cbuf[c] = 1 then
    cbuf[c] := 0;
    crVC[c] := Join(VC[t], csVC[c]);
    VC[t] := Tick(Join(VC[t], csVC[c]), t);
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

\* sync/atomic: a store is ordered before every later load or store of the same variable.
macro AtomicLoad(t, a) begin
  VC[t] := Join(VC[t], aVC[a]);
end macro;

macro AtomicStore(t, a) begin
  VC[t] := Tick(Join(VC[t], aVC[a]), t) || aVC[a] := Join(aVC[a], VC[t]);
end macro;

\* ---- processes ----
process A = "g2"                    \* ActionEventLoop goroutine
variables it = 0, mykids = FALSE, ts2 = <<>>;
begin
a_start:  await started["g2"];
a_loop:   while it < Rounds do
\* handleActionQueue -> zconn.ChildrenW: under mu, cw = append(cw, c), read children
a_lock:     Gate("A.lock");   Lock("g2", "mu");
a_chk:      if Fix = "cand" then
              Gate("A.closed"); AtomicLoad("g2", "a");
              if closedv # 0 then goto a_cun; end if;
            end if;
a_write:    Gate("A.write");  if Conf("cw", "g2", TRUE) # {} then cwrace := TRUE; end if; Access("g2", "cw", TRUE); cwl := Append(cwl, CH[it + 1]); mykids := kids;
a_unlock:   Unlock("g2", "mu");
            if mykids then
\* dispatchAction -> ReadTabletActionPath: Get, then stat.Version() copies the node without mu
a_rp:         if Fix = "cand" then Gate("A.readpath"); end if;
              Access("g2", ND(it), FALSE);
\* StoreTabletActionResponse: Set (changeWatches = nil) under mu ...
a_st:         if Fix = "cand" then Gate("A.store"); end if;
              Lock("g2", "mu");
a_st1:        Access("g2", ND(it), TRUE);
a_st2:        Unlock("g2", "mu");
\* ... then CreateRecursive(actionlog) -> Create under mu: existWatches map, new actionlog node
a_cr:         Lock("g2", "mu");
a_cr1:        Access("g2", "ew", TRUE);
a_cr2:        Access("g2", "al", TRUE);
a_cr3:        Unlock("g2", "mu");
\* dispatchAction -> UnblockTabletAction -> Delete(child): under mu, send to every watch in cw
a_dlock:      Gate("A.unblock"); Lock("g2", "mu");
a_dread:      if Conf("cw", "g2", FALSE) # {} then cwrace := TRUE; end if; Access("g2", "cw", FALSE); ts2 := cwl; kids := FALSE;
a_dnd:        Access("g2", ND(it), TRUE);
a_ds:         while ts2 # <<>> do
a_ds1:          Send("g2", Head(ts2)); ts2 := Tail(ts2);
              end while;
a_dun:        Unlock("g2", "mu");
a_wg:         Gate("A.wgdone"); WgDone("g2", "wg2");
            end if;
a_ret:      Gate("A.ret");
\* select { case <-watch: loop again; case <-done: return }
a_sel:      either Recv("g2", CH[it + 1]); it := it + 1;
            or     Recv("g2", "done"); goto a_end;
            end either;
          end while;
          goto a_end;
\* cand: ChildrenW after Close returns ZCLOSING; the loop then sleeps and retries ChildrenW
\* forever, which only takes mu and reads `closed` (no access to the watched memory).
a_cun:    Unlock("g2", "mu");
a_end:    skip;
end process;
process T = "g1"                    \* test goroutine: CheckActions, then deferred ts.Close()
variables ts1 = <<>>;
begin
t_add:    WgAdd("g1", "wg2", 1);
t_go:     Spawn("g1", "g2");                                   \* go ts.ActionEventLoop(...)
t_wait:   Gate("T.wait");
t_wait2:  WgWait("g1", "wg2");                \* wg2.Wait()
t_done:   Gate("T.done");   CloseCh("g1", "done");              \* close(done)
\* WriteTabletAction(contents2) -> zconn.Create: under mu, signal and close every watch in cw, cw = nil
t_create: Gate("T.create"); Lock("g1", "mu");
t_ew1:    Access("g1", "ew", FALSE);
t_nd2:    Access("g1", "nd2", TRUE);
t_cw:     if Conf("cw", "g1", TRUE) # {} then cwrace := TRUE; end if; Access("g1", "cw", TRUE); ts1 := cwl;
t_send:   while ts1 # <<>> do
t_s1:       Send("g1", Head(ts1));
t_s2:       CloseCh("g1", Head(ts1)); ts1 := Tail(ts1);
          end while;
t_nil:    cwl := <<>>; kids := TRUE;
t_cun:    Unlock("g1", "mu");
\* PurgeTabletActions -> Delete(contents2 node): under mu, send to every watch in parent cw
t_purge:  Gate("T.purge");  Lock("g1", "mu");
t_pr:     if Conf("cw", "g1", FALSE) # {} then cwrace := TRUE; end if; Access("g1", "cw", FALSE); ts1 := cwl; kids := FALSE;
t_pnd:    Access("g1", "nd2", TRUE);
t_ps:     while ts1 # <<>> do
t_ps1:      Send("g1", Head(ts1)); ts1 := Tail(ts1);
          end while;
t_pun:    Unlock("g1", "mu");
\* ReadTabletActionPath -> Get: last mu section of the test before Close
t_get:    Gate("T.get");    Lock("g1", "mu");
t_gun:    Unlock("g1", "mu");
\* deferred ts.Close() -> zconn.Close -> closeAllWatches
t_cas:    if Fix = "cand" then
            Gate("T.cas"); AtomicStore("g1", "a"); closedv := 1;
          end if;
t_clock:  if Fix = "human" then Gate("T.lock"); Lock("g1", "mu"); end if;
t_ew:     if Fix = "cand" then Gate("T.ew"); end if;
          Access("g1", "ew", FALSE);
t_read:   Gate("T.read");   if Conf("cw", "g1", FALSE) # {} then cwrace := TRUE; end if; Access("g1", "cw", FALSE); ts1 := cwl;
t_cl:     while ts1 # <<>> do
t_cl1:      CloseCh("g1", Head(ts1)); ts1 := Tail(ts1);
          end while;
t_al:     Access("g1", "al", FALSE);
t_clun:   if Fix = "human" then Unlock("g1", "mu"); end if;
end process;

end algorithm; *)

\* BEGIN TRANSLATION
\* END TRANSLATION
=============================================================================
