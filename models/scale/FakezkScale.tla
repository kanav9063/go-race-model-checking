---------------------------- MODULE FakezkScale ----------------------------
(***************************************************************************)
(* Hand-written model H2 of the vitess fakezk data race (buggy 7696ccbf,   *)
(* fixed 7dc0e0cc).  Fine granularity: every lock, unlock, shared access,  *)
(* channel send and close is its own atomic step.                          *)
(*                                                                         *)
(* Goroutines: M = the test goroutine (TestActions / CheckActions after    *)
(* the first action is dispatched), L = ActionEventLoop.  The waiter       *)
(* goroutine (wg1) is left out: it finishes before the window that matters *)
(* and can only add happens-before edges.                                  *)
(*                                                                         *)
(* Shared locations (fields of the action directory node):                 *)
(*   CW = node.childrenWatches (slice), CH = node.children (map).          *)
(*                                                                         *)
(* RaceDef selects how a data race is detected:                            *)
(*   "HB"      vector clocks, Go memory model edges (mutex, channel send / *)
(*             receive / close, WaitGroup) - what Go's -race reports.      *)
(*   "LOCKSET" Eraser: two accesses, one a write, with no common lock.     *)
(*   "SIMUL"   both goroutines are about to execute conflicting accesses   *)
(*             in the same state (checked by invariant NoSimulRace).       *)
(* Fixed = TRUE adds conn.mu.Lock()/Unlock() to Close (the upstream fix).  *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets, TLC

CONSTANTS Fixed, RaceDef, MaxIter, NNoise

Thr   == {"M", "L"} \cup {"N" \o ToString(zz) : zz \in 1..NNoise}
Chans == {"c1", "c2", "c3"}
Locs  == {"CW", "CH"}
Zero  == [t \in Thr |-> 0]
Max(a, b)  == IF a > b THEN a ELSE b
Join(v, w) == [t \in Thr |-> Max(v[t], w[t])]
Tick(v, t) == [v EXCEPT ![t] = @ + 1]
Chan(i)    == CASE i = 1 -> "c1" [] i = 2 -> "c2" [] OTHER -> "c3"

(* --algorithm fakezk
variables
  mu = "none";
  VC = [t \in Thr |-> [u \in Thr |-> IF u = t THEN 1 ELSE 0]];
  muVC = Zero;
  buf = [c \in Chans |-> 0];
  closed = [c \in Chans |-> FALSE];
  sendVC = [c \in Chans |-> Zero];
  closeVC = [c \in Chans |-> Zero];
  doneClosed = FALSE;
  doneVC = Zero;
  wg2 = 1;
  wgVC = Zero;
  cw = <<>>;
  children = {"a1"};
  hist = [l \in Locs |-> {}];
  race = FALSE;
  raceInfo = <<>>;
  panicked = FALSE;
  badData = FALSE;

define
  LS(t) == IF mu = t THEN {"mu"} ELSE {}
  HBBefore(h, t) == h.vc[h.t] <= VC[t][h.t]
  Conflicts(l, t, w) ==
    {h \in hist[l] : h.t # t /\ (h.w \/ w) /\
        IF RaceDef = "HB" THEN ~HBBefore(h, t)
        ELSE IF RaceDef = "LOCKSET" THEN h.ls \cap LS(t) = {}
        ELSE FALSE}
  Record(l, t, w) ==
    IF RaceDef = "SIMUL" THEN hist[l]
    ELSE {h \in hist[l] : ~(h.t = t /\ h.w = w /\ (RaceDef = "HB" \/ h.ls = LS(t)))}
         \cup {[t |-> t, w |-> w,
                vc |-> IF RaceDef = "HB" THEN VC[t] ELSE Zero,
                ls |-> IF RaceDef = "LOCKSET" THEN LS(t) ELSE {}]}
  NoRace     == ~race
  NoPanic    == ~panicked
  NoBadData  == ~badData
end define;

macro Access(t, l, w) begin
  if Conflicts(l, t, w) # {} then
    race := TRUE;
    raceInfo := <<t, l, w, Conflicts(l, t, w)>>;
  end if;
  hist[l] := Record(l, t, w);
end macro;

macro Lock(t) begin
  await mu = "none";
  mu := t;
  VC[t] := Join(VC[t], muVC);
end macro;

macro Unlock(t) begin
  muVC := VC[t];
  VC[t] := Tick(VC[t], t);
  mu := "none";
end macro;

\* Buffered channel of capacity 1: a send blocks while the buffer is full.
macro Send(t, c) begin
  if closed[c] then
    panicked := TRUE;
  else
    await buf[c] = 0;
    buf[c] := 1;
    sendVC[c] := VC[t];
    VC[t] := Tick(VC[t], t);
  end if;
end macro;

macro CloseCh(t, c) begin
  if closed[c] then
    panicked := TRUE;
  else
    closed[c] := TRUE;
    closeVC[c] := VC[t];
    VC[t] := Tick(VC[t], t);
  end if;
end macro;

\* ----------------------------------------------------------------------
\* M: the test goroutine, from wg2.Wait() to ts.Close() (action.go:183-203,
\* zktopo_test.go:75).
process M = "M"
variables i = 1;
begin
M_wait:      await wg2 = 0;
             VC["M"] := Join(VC["M"], wgVC);
M_closeDone: doneClosed := TRUE;
             doneVC := VC["M"];
             VC["M"] := Tick(VC["M"], "M");
\* WriteTabletAction(contents2) -> conn.Create(action/, SEQUENCE)
M_cr_lock:   Lock("M");
M_cr_wch:    Access("M", "CH", TRUE);
             children := children \cup {"a2"};
             i := 1;
M_cr_loop:   while i <= Len(cw) do
M_cr_send:     Send("M", cw[i]);
M_cr_close:    CloseCh("M", cw[i]);
               i := i + 1;
             end while;
M_cr_wcw:    Access("M", "CW", TRUE);
             cw := <<>>;
M_cr_unlock: Unlock("M");
\* PurgeTabletActions: Children(action), Get(a2), DeleteRecursive(a2)
M_pu_l1:     Lock("M");
M_pu_r1:     Access("M", "CH", FALSE);
M_pu_u1:     Unlock("M");
M_pu_l2:     Lock("M");
M_pu_r2:     Access("M", "CH", FALSE);
M_pu_u2:     Unlock("M");
M_pu_l3:     Lock("M");
M_pu_wch:    Access("M", "CH", TRUE);
             children := children \ {"a2"};
             i := 1;
M_pu_loop:   while i <= Len(cw) do
M_pu_send:     Send("M", cw[i]);
               i := i + 1;
             end while;
M_pu_u3:     Unlock("M");
\* ReadTabletActionPath(a2) -> Get -> ErrNoNode
M_rd_l:      Lock("M");
M_rd_r:      Access("M", "CH", FALSE);
M_rd_u:      Unlock("M");
\* ts.Close() -> zconn.Close() -> root.closeAllWatches()
M_cl_lock:   if Fixed then Lock("M"); end if;
M_cl_rcw:    Access("M", "CW", FALSE);
M_cl_rch:    Access("M", "CH", FALSE);
             i := 1;
M_cl_loop:   while i <= Len(cw) do
M_cl_close:    CloseCh("M", cw[i]);
               i := i + 1;
             end while;
M_cl_unlock: if Fixed then Unlock("M"); end if;
M_end:       skip;
end process;

\* ----------------------------------------------------------------------
\* L: ActionEventLoop (agent.go:97-120) with handleActionQueue (agent.go:57-95).
process L = "L"
variables iter = 1, myc = "c1", snap = {}, j = 1;
begin
L_lock:      Lock("L");
\* ChildrenW: node.childrenWatches = append(node.childrenWatches, c) (fakezk.go:148)
L_wcw:       Access("L", "CW", TRUE);
             myc := Chan(iter);
             cw := Append(cw, Chan(iter));
L_rch:       Access("L", "CH", FALSE);
             snap := children;
L_unlock:    Unlock("L");
L_disp:      if snap = {} then goto L_sel;
             elsif iter > 1 then badData := TRUE; goto L_end;
             end if;
\* dispatch(a1): Get, UpdateTabletAction(Set), StoreTabletActionResponse(Set+Create);
\* these touch other nodes, so only their lock edges are kept.
L_g_l:       Lock("L");
L_g_r:       Access("L", "CH", FALSE);
L_g_u:       Unlock("L");
L_s_l:       Lock("L");
L_s_u:       Unlock("L");
\* UnblockTabletAction -> Delete(a1): sends an event to every children watch.
L_d_l:       Lock("L");
L_d_wch:     Access("L", "CH", TRUE);
             children := children \ {"a1"};
             j := 1;
L_d_loop:    while j <= Len(cw) do
L_d_send:      Send("L", cw[j]);
               j := j + 1;
             end while;
L_d_u:       Unlock("L");
L_wgdone:    wgVC := VC["L"];
             VC["L"] := Tick(VC["L"], "L");
             wg2 := 0;
\* select { case <-watch: loop; case <-done: return }
L_sel:       either
               await buf[myc] = 1 \/ closed[myc];
               if buf[myc] = 1 then
                 buf[myc] := 0;
                 VC["L"] := Join(VC["L"], sendVC[myc]);
               else
                 VC["L"] := Join(VC["L"], closeVC[myc]);
               end if;
               iter := iter + 1;
               if iter > MaxIter then goto L_end; else goto L_lock; end if;
             or
               await doneClosed;
               VC["L"] := Join(VC["L"], doneVC);
               goto L_end;
             end either;
L_end:       skip;
end process;

\* extra goroutines that each take conn.mu twice (no shared data): they only add interleavings
process Noise \in {"N" \o ToString(zz) : zz \in 1..NNoise}
begin
n_l1: Lock(self);
n_u1: Unlock(self);
n_l2: Lock(self);
n_u2: Unlock(self);
end process;
end algorithm; *)

\* BEGIN TRANSLATION
VARIABLES pc, mu, VC, muVC, buf, closed, sendVC, closeVC, doneClosed, doneVC, 
          wg2, wgVC, cw, children, hist, race, raceInfo, panicked, badData

(* define statement *)
LS(t) == IF mu = t THEN {"mu"} ELSE {}
HBBefore(h, t) == h.vc[h.t] <= VC[t][h.t]
Conflicts(l, t, w) ==
  {h \in hist[l] : h.t # t /\ (h.w \/ w) /\
      IF RaceDef = "HB" THEN ~HBBefore(h, t)
      ELSE IF RaceDef = "LOCKSET" THEN h.ls \cap LS(t) = {}
      ELSE FALSE}
Record(l, t, w) ==
  IF RaceDef = "SIMUL" THEN hist[l]
  ELSE {h \in hist[l] : ~(h.t = t /\ h.w = w /\ (RaceDef = "HB" \/ h.ls = LS(t)))}
       \cup {[t |-> t, w |-> w,
              vc |-> IF RaceDef = "HB" THEN VC[t] ELSE Zero,
              ls |-> IF RaceDef = "LOCKSET" THEN LS(t) ELSE {}]}
NoRace     == ~race
NoPanic    == ~panicked
NoBadData  == ~badData

VARIABLES i, iter, myc, snap, j

vars == << pc, mu, VC, muVC, buf, closed, sendVC, closeVC, doneClosed, doneVC, 
           wg2, wgVC, cw, children, hist, race, raceInfo, panicked, badData, 
           i, iter, myc, snap, j >>

ProcSet == {"M"} \cup {"L"} \cup ({"N" \o ToString(zz) : zz \in 1..NNoise})

Init == (* Global variables *)
        /\ mu = "none"
        /\ VC = [t \in Thr |-> [u \in Thr |-> IF u = t THEN 1 ELSE 0]]
        /\ muVC = Zero
        /\ buf = [c \in Chans |-> 0]
        /\ closed = [c \in Chans |-> FALSE]
        /\ sendVC = [c \in Chans |-> Zero]
        /\ closeVC = [c \in Chans |-> Zero]
        /\ doneClosed = FALSE
        /\ doneVC = Zero
        /\ wg2 = 1
        /\ wgVC = Zero
        /\ cw = <<>>
        /\ children = {"a1"}
        /\ hist = [l \in Locs |-> {}]
        /\ race = FALSE
        /\ raceInfo = <<>>
        /\ panicked = FALSE
        /\ badData = FALSE
        (* Process M *)
        /\ i = 1
        (* Process L *)
        /\ iter = 1
        /\ myc = "c1"
        /\ snap = {}
        /\ j = 1
        /\ pc = [self \in ProcSet |-> CASE self = "M" -> "M_wait"
                                        [] self = "L" -> "L_lock"
                                        [] self \in {"N" \o ToString(zz) : zz \in 1..NNoise} -> "n_l1"]

M_wait == /\ pc["M"] = "M_wait"
          /\ wg2 = 0
          /\ VC' = [VC EXCEPT !["M"] = Join(VC["M"], wgVC)]
          /\ pc' = [pc EXCEPT !["M"] = "M_closeDone"]
          /\ UNCHANGED << mu, muVC, buf, closed, sendVC, closeVC, doneClosed, 
                          doneVC, wg2, wgVC, cw, children, hist, race, 
                          raceInfo, panicked, badData, i, iter, myc, snap, j >>

M_closeDone == /\ pc["M"] = "M_closeDone"
               /\ doneClosed' = TRUE
               /\ doneVC' = VC["M"]
               /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
               /\ pc' = [pc EXCEPT !["M"] = "M_cr_lock"]
               /\ UNCHANGED << mu, muVC, buf, closed, sendVC, closeVC, wg2, 
                               wgVC, cw, children, hist, race, raceInfo, 
                               panicked, badData, i, iter, myc, snap, j >>

M_cr_lock == /\ pc["M"] = "M_cr_lock"
             /\ mu = "none"
             /\ mu' = "M"
             /\ VC' = [VC EXCEPT !["M"] = Join(VC["M"], muVC)]
             /\ pc' = [pc EXCEPT !["M"] = "M_cr_wch"]
             /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                             doneVC, wg2, wgVC, cw, children, hist, race, 
                             raceInfo, panicked, badData, i, iter, myc, snap, 
                             j >>

M_cr_wch == /\ pc["M"] = "M_cr_wch"
            /\ IF Conflicts("CH", "M", TRUE) # {}
                  THEN /\ race' = TRUE
                       /\ raceInfo' = <<"M", "CH", TRUE, Conflicts("CH", "M", TRUE)>>
                  ELSE /\ TRUE
                       /\ UNCHANGED << race, raceInfo >>
            /\ hist' = [hist EXCEPT !["CH"] = Record("CH", "M", TRUE)]
            /\ children' = (children \cup {"a2"})
            /\ i' = 1
            /\ pc' = [pc EXCEPT !["M"] = "M_cr_loop"]
            /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                            doneClosed, doneVC, wg2, wgVC, cw, panicked, 
                            badData, iter, myc, snap, j >>

M_cr_loop == /\ pc["M"] = "M_cr_loop"
             /\ IF i <= Len(cw)
                   THEN /\ pc' = [pc EXCEPT !["M"] = "M_cr_send"]
                   ELSE /\ pc' = [pc EXCEPT !["M"] = "M_cr_wcw"]
             /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                             doneClosed, doneVC, wg2, wgVC, cw, children, hist, 
                             race, raceInfo, panicked, badData, i, iter, myc, 
                             snap, j >>

M_cr_send == /\ pc["M"] = "M_cr_send"
             /\ IF closed[(cw[i])]
                   THEN /\ panicked' = TRUE
                        /\ UNCHANGED << VC, buf, sendVC >>
                   ELSE /\ buf[(cw[i])] = 0
                        /\ buf' = [buf EXCEPT ![(cw[i])] = 1]
                        /\ sendVC' = [sendVC EXCEPT ![(cw[i])] = VC["M"]]
                        /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
                        /\ UNCHANGED panicked
             /\ pc' = [pc EXCEPT !["M"] = "M_cr_close"]
             /\ UNCHANGED << mu, muVC, closed, closeVC, doneClosed, doneVC, 
                             wg2, wgVC, cw, children, hist, race, raceInfo, 
                             badData, i, iter, myc, snap, j >>

M_cr_close == /\ pc["M"] = "M_cr_close"
              /\ IF closed[(cw[i])]
                    THEN /\ panicked' = TRUE
                         /\ UNCHANGED << VC, closed, closeVC >>
                    ELSE /\ closed' = [closed EXCEPT ![(cw[i])] = TRUE]
                         /\ closeVC' = [closeVC EXCEPT ![(cw[i])] = VC["M"]]
                         /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
                         /\ UNCHANGED panicked
              /\ i' = i + 1
              /\ pc' = [pc EXCEPT !["M"] = "M_cr_loop"]
              /\ UNCHANGED << mu, muVC, buf, sendVC, doneClosed, doneVC, wg2, 
                              wgVC, cw, children, hist, race, raceInfo, 
                              badData, iter, myc, snap, j >>

M_cr_wcw == /\ pc["M"] = "M_cr_wcw"
            /\ IF Conflicts("CW", "M", TRUE) # {}
                  THEN /\ race' = TRUE
                       /\ raceInfo' = <<"M", "CW", TRUE, Conflicts("CW", "M", TRUE)>>
                  ELSE /\ TRUE
                       /\ UNCHANGED << race, raceInfo >>
            /\ hist' = [hist EXCEPT !["CW"] = Record("CW", "M", TRUE)]
            /\ cw' = <<>>
            /\ pc' = [pc EXCEPT !["M"] = "M_cr_unlock"]
            /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                            doneClosed, doneVC, wg2, wgVC, children, panicked, 
                            badData, i, iter, myc, snap, j >>

M_cr_unlock == /\ pc["M"] = "M_cr_unlock"
               /\ muVC' = VC["M"]
               /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
               /\ mu' = "none"
               /\ pc' = [pc EXCEPT !["M"] = "M_pu_l1"]
               /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, 
                               doneVC, wg2, wgVC, cw, children, hist, race, 
                               raceInfo, panicked, badData, i, iter, myc, snap, 
                               j >>

M_pu_l1 == /\ pc["M"] = "M_pu_l1"
           /\ mu = "none"
           /\ mu' = "M"
           /\ VC' = [VC EXCEPT !["M"] = Join(VC["M"], muVC)]
           /\ pc' = [pc EXCEPT !["M"] = "M_pu_r1"]
           /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                           doneVC, wg2, wgVC, cw, children, hist, race, 
                           raceInfo, panicked, badData, i, iter, myc, snap, j >>

M_pu_r1 == /\ pc["M"] = "M_pu_r1"
           /\ IF Conflicts("CH", "M", FALSE) # {}
                 THEN /\ race' = TRUE
                      /\ raceInfo' = <<"M", "CH", FALSE, Conflicts("CH", "M", FALSE)>>
                 ELSE /\ TRUE
                      /\ UNCHANGED << race, raceInfo >>
           /\ hist' = [hist EXCEPT !["CH"] = Record("CH", "M", FALSE)]
           /\ pc' = [pc EXCEPT !["M"] = "M_pu_u1"]
           /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                           doneClosed, doneVC, wg2, wgVC, cw, children, 
                           panicked, badData, i, iter, myc, snap, j >>

M_pu_u1 == /\ pc["M"] = "M_pu_u1"
           /\ muVC' = VC["M"]
           /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
           /\ mu' = "none"
           /\ pc' = [pc EXCEPT !["M"] = "M_pu_l2"]
           /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, 
                           wg2, wgVC, cw, children, hist, race, raceInfo, 
                           panicked, badData, i, iter, myc, snap, j >>

M_pu_l2 == /\ pc["M"] = "M_pu_l2"
           /\ mu = "none"
           /\ mu' = "M"
           /\ VC' = [VC EXCEPT !["M"] = Join(VC["M"], muVC)]
           /\ pc' = [pc EXCEPT !["M"] = "M_pu_r2"]
           /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                           doneVC, wg2, wgVC, cw, children, hist, race, 
                           raceInfo, panicked, badData, i, iter, myc, snap, j >>

M_pu_r2 == /\ pc["M"] = "M_pu_r2"
           /\ IF Conflicts("CH", "M", FALSE) # {}
                 THEN /\ race' = TRUE
                      /\ raceInfo' = <<"M", "CH", FALSE, Conflicts("CH", "M", FALSE)>>
                 ELSE /\ TRUE
                      /\ UNCHANGED << race, raceInfo >>
           /\ hist' = [hist EXCEPT !["CH"] = Record("CH", "M", FALSE)]
           /\ pc' = [pc EXCEPT !["M"] = "M_pu_u2"]
           /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                           doneClosed, doneVC, wg2, wgVC, cw, children, 
                           panicked, badData, i, iter, myc, snap, j >>

M_pu_u2 == /\ pc["M"] = "M_pu_u2"
           /\ muVC' = VC["M"]
           /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
           /\ mu' = "none"
           /\ pc' = [pc EXCEPT !["M"] = "M_pu_l3"]
           /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, 
                           wg2, wgVC, cw, children, hist, race, raceInfo, 
                           panicked, badData, i, iter, myc, snap, j >>

M_pu_l3 == /\ pc["M"] = "M_pu_l3"
           /\ mu = "none"
           /\ mu' = "M"
           /\ VC' = [VC EXCEPT !["M"] = Join(VC["M"], muVC)]
           /\ pc' = [pc EXCEPT !["M"] = "M_pu_wch"]
           /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                           doneVC, wg2, wgVC, cw, children, hist, race, 
                           raceInfo, panicked, badData, i, iter, myc, snap, j >>

M_pu_wch == /\ pc["M"] = "M_pu_wch"
            /\ IF Conflicts("CH", "M", TRUE) # {}
                  THEN /\ race' = TRUE
                       /\ raceInfo' = <<"M", "CH", TRUE, Conflicts("CH", "M", TRUE)>>
                  ELSE /\ TRUE
                       /\ UNCHANGED << race, raceInfo >>
            /\ hist' = [hist EXCEPT !["CH"] = Record("CH", "M", TRUE)]
            /\ children' = children \ {"a2"}
            /\ i' = 1
            /\ pc' = [pc EXCEPT !["M"] = "M_pu_loop"]
            /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                            doneClosed, doneVC, wg2, wgVC, cw, panicked, 
                            badData, iter, myc, snap, j >>

M_pu_loop == /\ pc["M"] = "M_pu_loop"
             /\ IF i <= Len(cw)
                   THEN /\ pc' = [pc EXCEPT !["M"] = "M_pu_send"]
                   ELSE /\ pc' = [pc EXCEPT !["M"] = "M_pu_u3"]
             /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                             doneClosed, doneVC, wg2, wgVC, cw, children, hist, 
                             race, raceInfo, panicked, badData, i, iter, myc, 
                             snap, j >>

M_pu_send == /\ pc["M"] = "M_pu_send"
             /\ IF closed[(cw[i])]
                   THEN /\ panicked' = TRUE
                        /\ UNCHANGED << VC, buf, sendVC >>
                   ELSE /\ buf[(cw[i])] = 0
                        /\ buf' = [buf EXCEPT ![(cw[i])] = 1]
                        /\ sendVC' = [sendVC EXCEPT ![(cw[i])] = VC["M"]]
                        /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
                        /\ UNCHANGED panicked
             /\ i' = i + 1
             /\ pc' = [pc EXCEPT !["M"] = "M_pu_loop"]
             /\ UNCHANGED << mu, muVC, closed, closeVC, doneClosed, doneVC, 
                             wg2, wgVC, cw, children, hist, race, raceInfo, 
                             badData, iter, myc, snap, j >>

M_pu_u3 == /\ pc["M"] = "M_pu_u3"
           /\ muVC' = VC["M"]
           /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
           /\ mu' = "none"
           /\ pc' = [pc EXCEPT !["M"] = "M_rd_l"]
           /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, 
                           wg2, wgVC, cw, children, hist, race, raceInfo, 
                           panicked, badData, i, iter, myc, snap, j >>

M_rd_l == /\ pc["M"] = "M_rd_l"
          /\ mu = "none"
          /\ mu' = "M"
          /\ VC' = [VC EXCEPT !["M"] = Join(VC["M"], muVC)]
          /\ pc' = [pc EXCEPT !["M"] = "M_rd_r"]
          /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                          doneVC, wg2, wgVC, cw, children, hist, race, 
                          raceInfo, panicked, badData, i, iter, myc, snap, j >>

M_rd_r == /\ pc["M"] = "M_rd_r"
          /\ IF Conflicts("CH", "M", FALSE) # {}
                THEN /\ race' = TRUE
                     /\ raceInfo' = <<"M", "CH", FALSE, Conflicts("CH", "M", FALSE)>>
                ELSE /\ TRUE
                     /\ UNCHANGED << race, raceInfo >>
          /\ hist' = [hist EXCEPT !["CH"] = Record("CH", "M", FALSE)]
          /\ pc' = [pc EXCEPT !["M"] = "M_rd_u"]
          /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                          doneClosed, doneVC, wg2, wgVC, cw, children, 
                          panicked, badData, i, iter, myc, snap, j >>

M_rd_u == /\ pc["M"] = "M_rd_u"
          /\ muVC' = VC["M"]
          /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
          /\ mu' = "none"
          /\ pc' = [pc EXCEPT !["M"] = "M_cl_lock"]
          /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, 
                          wg2, wgVC, cw, children, hist, race, raceInfo, 
                          panicked, badData, i, iter, myc, snap, j >>

M_cl_lock == /\ pc["M"] = "M_cl_lock"
             /\ IF Fixed
                   THEN /\ mu = "none"
                        /\ mu' = "M"
                        /\ VC' = [VC EXCEPT !["M"] = Join(VC["M"], muVC)]
                   ELSE /\ TRUE
                        /\ UNCHANGED << mu, VC >>
             /\ pc' = [pc EXCEPT !["M"] = "M_cl_rcw"]
             /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                             doneVC, wg2, wgVC, cw, children, hist, race, 
                             raceInfo, panicked, badData, i, iter, myc, snap, 
                             j >>

M_cl_rcw == /\ pc["M"] = "M_cl_rcw"
            /\ IF Conflicts("CW", "M", FALSE) # {}
                  THEN /\ race' = TRUE
                       /\ raceInfo' = <<"M", "CW", FALSE, Conflicts("CW", "M", FALSE)>>
                  ELSE /\ TRUE
                       /\ UNCHANGED << race, raceInfo >>
            /\ hist' = [hist EXCEPT !["CW"] = Record("CW", "M", FALSE)]
            /\ pc' = [pc EXCEPT !["M"] = "M_cl_rch"]
            /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                            doneClosed, doneVC, wg2, wgVC, cw, children, 
                            panicked, badData, i, iter, myc, snap, j >>

M_cl_rch == /\ pc["M"] = "M_cl_rch"
            /\ IF Conflicts("CH", "M", FALSE) # {}
                  THEN /\ race' = TRUE
                       /\ raceInfo' = <<"M", "CH", FALSE, Conflicts("CH", "M", FALSE)>>
                  ELSE /\ TRUE
                       /\ UNCHANGED << race, raceInfo >>
            /\ hist' = [hist EXCEPT !["CH"] = Record("CH", "M", FALSE)]
            /\ i' = 1
            /\ pc' = [pc EXCEPT !["M"] = "M_cl_loop"]
            /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                            doneClosed, doneVC, wg2, wgVC, cw, children, 
                            panicked, badData, iter, myc, snap, j >>

M_cl_loop == /\ pc["M"] = "M_cl_loop"
             /\ IF i <= Len(cw)
                   THEN /\ pc' = [pc EXCEPT !["M"] = "M_cl_close"]
                   ELSE /\ pc' = [pc EXCEPT !["M"] = "M_cl_unlock"]
             /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                             doneClosed, doneVC, wg2, wgVC, cw, children, hist, 
                             race, raceInfo, panicked, badData, i, iter, myc, 
                             snap, j >>

M_cl_close == /\ pc["M"] = "M_cl_close"
              /\ IF closed[(cw[i])]
                    THEN /\ panicked' = TRUE
                         /\ UNCHANGED << VC, closed, closeVC >>
                    ELSE /\ closed' = [closed EXCEPT ![(cw[i])] = TRUE]
                         /\ closeVC' = [closeVC EXCEPT ![(cw[i])] = VC["M"]]
                         /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
                         /\ UNCHANGED panicked
              /\ i' = i + 1
              /\ pc' = [pc EXCEPT !["M"] = "M_cl_loop"]
              /\ UNCHANGED << mu, muVC, buf, sendVC, doneClosed, doneVC, wg2, 
                              wgVC, cw, children, hist, race, raceInfo, 
                              badData, iter, myc, snap, j >>

M_cl_unlock == /\ pc["M"] = "M_cl_unlock"
               /\ IF Fixed
                     THEN /\ muVC' = VC["M"]
                          /\ VC' = [VC EXCEPT !["M"] = Tick(VC["M"], "M")]
                          /\ mu' = "none"
                     ELSE /\ TRUE
                          /\ UNCHANGED << mu, VC, muVC >>
               /\ pc' = [pc EXCEPT !["M"] = "M_end"]
               /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, 
                               doneVC, wg2, wgVC, cw, children, hist, race, 
                               raceInfo, panicked, badData, i, iter, myc, snap, 
                               j >>

M_end == /\ pc["M"] = "M_end"
         /\ TRUE
         /\ pc' = [pc EXCEPT !["M"] = "Done"]
         /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                         doneClosed, doneVC, wg2, wgVC, cw, children, hist, 
                         race, raceInfo, panicked, badData, i, iter, myc, snap, 
                         j >>

M == M_wait \/ M_closeDone \/ M_cr_lock \/ M_cr_wch \/ M_cr_loop
        \/ M_cr_send \/ M_cr_close \/ M_cr_wcw \/ M_cr_unlock \/ M_pu_l1
        \/ M_pu_r1 \/ M_pu_u1 \/ M_pu_l2 \/ M_pu_r2 \/ M_pu_u2 \/ M_pu_l3
        \/ M_pu_wch \/ M_pu_loop \/ M_pu_send \/ M_pu_u3 \/ M_rd_l
        \/ M_rd_r \/ M_rd_u \/ M_cl_lock \/ M_cl_rcw \/ M_cl_rch
        \/ M_cl_loop \/ M_cl_close \/ M_cl_unlock \/ M_end

L_lock == /\ pc["L"] = "L_lock"
          /\ mu = "none"
          /\ mu' = "L"
          /\ VC' = [VC EXCEPT !["L"] = Join(VC["L"], muVC)]
          /\ pc' = [pc EXCEPT !["L"] = "L_wcw"]
          /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                          doneVC, wg2, wgVC, cw, children, hist, race, 
                          raceInfo, panicked, badData, i, iter, myc, snap, j >>

L_wcw == /\ pc["L"] = "L_wcw"
         /\ IF Conflicts("CW", "L", TRUE) # {}
               THEN /\ race' = TRUE
                    /\ raceInfo' = <<"L", "CW", TRUE, Conflicts("CW", "L", TRUE)>>
               ELSE /\ TRUE
                    /\ UNCHANGED << race, raceInfo >>
         /\ hist' = [hist EXCEPT !["CW"] = Record("CW", "L", TRUE)]
         /\ myc' = Chan(iter)
         /\ cw' = Append(cw, Chan(iter))
         /\ pc' = [pc EXCEPT !["L"] = "L_rch"]
         /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                         doneClosed, doneVC, wg2, wgVC, children, panicked, 
                         badData, i, iter, snap, j >>

L_rch == /\ pc["L"] = "L_rch"
         /\ IF Conflicts("CH", "L", FALSE) # {}
               THEN /\ race' = TRUE
                    /\ raceInfo' = <<"L", "CH", FALSE, Conflicts("CH", "L", FALSE)>>
               ELSE /\ TRUE
                    /\ UNCHANGED << race, raceInfo >>
         /\ hist' = [hist EXCEPT !["CH"] = Record("CH", "L", FALSE)]
         /\ snap' = children
         /\ pc' = [pc EXCEPT !["L"] = "L_unlock"]
         /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                         doneClosed, doneVC, wg2, wgVC, cw, children, panicked, 
                         badData, i, iter, myc, j >>

L_unlock == /\ pc["L"] = "L_unlock"
            /\ muVC' = VC["L"]
            /\ VC' = [VC EXCEPT !["L"] = Tick(VC["L"], "L")]
            /\ mu' = "none"
            /\ pc' = [pc EXCEPT !["L"] = "L_disp"]
            /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, 
                            wg2, wgVC, cw, children, hist, race, raceInfo, 
                            panicked, badData, i, iter, myc, snap, j >>

L_disp == /\ pc["L"] = "L_disp"
          /\ IF snap = {}
                THEN /\ pc' = [pc EXCEPT !["L"] = "L_sel"]
                     /\ UNCHANGED badData
                ELSE /\ IF iter > 1
                           THEN /\ badData' = TRUE
                                /\ pc' = [pc EXCEPT !["L"] = "L_end"]
                           ELSE /\ pc' = [pc EXCEPT !["L"] = "L_g_l"]
                                /\ UNCHANGED badData
          /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                          doneClosed, doneVC, wg2, wgVC, cw, children, hist, 
                          race, raceInfo, panicked, i, iter, myc, snap, j >>

L_g_l == /\ pc["L"] = "L_g_l"
         /\ mu = "none"
         /\ mu' = "L"
         /\ VC' = [VC EXCEPT !["L"] = Join(VC["L"], muVC)]
         /\ pc' = [pc EXCEPT !["L"] = "L_g_r"]
         /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                         doneVC, wg2, wgVC, cw, children, hist, race, raceInfo, 
                         panicked, badData, i, iter, myc, snap, j >>

L_g_r == /\ pc["L"] = "L_g_r"
         /\ IF Conflicts("CH", "L", FALSE) # {}
               THEN /\ race' = TRUE
                    /\ raceInfo' = <<"L", "CH", FALSE, Conflicts("CH", "L", FALSE)>>
               ELSE /\ TRUE
                    /\ UNCHANGED << race, raceInfo >>
         /\ hist' = [hist EXCEPT !["CH"] = Record("CH", "L", FALSE)]
         /\ pc' = [pc EXCEPT !["L"] = "L_g_u"]
         /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                         doneClosed, doneVC, wg2, wgVC, cw, children, panicked, 
                         badData, i, iter, myc, snap, j >>

L_g_u == /\ pc["L"] = "L_g_u"
         /\ muVC' = VC["L"]
         /\ VC' = [VC EXCEPT !["L"] = Tick(VC["L"], "L")]
         /\ mu' = "none"
         /\ pc' = [pc EXCEPT !["L"] = "L_s_l"]
         /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, wg2, 
                         wgVC, cw, children, hist, race, raceInfo, panicked, 
                         badData, i, iter, myc, snap, j >>

L_s_l == /\ pc["L"] = "L_s_l"
         /\ mu = "none"
         /\ mu' = "L"
         /\ VC' = [VC EXCEPT !["L"] = Join(VC["L"], muVC)]
         /\ pc' = [pc EXCEPT !["L"] = "L_s_u"]
         /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                         doneVC, wg2, wgVC, cw, children, hist, race, raceInfo, 
                         panicked, badData, i, iter, myc, snap, j >>

L_s_u == /\ pc["L"] = "L_s_u"
         /\ muVC' = VC["L"]
         /\ VC' = [VC EXCEPT !["L"] = Tick(VC["L"], "L")]
         /\ mu' = "none"
         /\ pc' = [pc EXCEPT !["L"] = "L_d_l"]
         /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, wg2, 
                         wgVC, cw, children, hist, race, raceInfo, panicked, 
                         badData, i, iter, myc, snap, j >>

L_d_l == /\ pc["L"] = "L_d_l"
         /\ mu = "none"
         /\ mu' = "L"
         /\ VC' = [VC EXCEPT !["L"] = Join(VC["L"], muVC)]
         /\ pc' = [pc EXCEPT !["L"] = "L_d_wch"]
         /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                         doneVC, wg2, wgVC, cw, children, hist, race, raceInfo, 
                         panicked, badData, i, iter, myc, snap, j >>

L_d_wch == /\ pc["L"] = "L_d_wch"
           /\ IF Conflicts("CH", "L", TRUE) # {}
                 THEN /\ race' = TRUE
                      /\ raceInfo' = <<"L", "CH", TRUE, Conflicts("CH", "L", TRUE)>>
                 ELSE /\ TRUE
                      /\ UNCHANGED << race, raceInfo >>
           /\ hist' = [hist EXCEPT !["CH"] = Record("CH", "L", TRUE)]
           /\ children' = children \ {"a1"}
           /\ j' = 1
           /\ pc' = [pc EXCEPT !["L"] = "L_d_loop"]
           /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                           doneClosed, doneVC, wg2, wgVC, cw, panicked, 
                           badData, i, iter, myc, snap >>

L_d_loop == /\ pc["L"] = "L_d_loop"
            /\ IF j <= Len(cw)
                  THEN /\ pc' = [pc EXCEPT !["L"] = "L_d_send"]
                  ELSE /\ pc' = [pc EXCEPT !["L"] = "L_d_u"]
            /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                            doneClosed, doneVC, wg2, wgVC, cw, children, hist, 
                            race, raceInfo, panicked, badData, i, iter, myc, 
                            snap, j >>

L_d_send == /\ pc["L"] = "L_d_send"
            /\ IF closed[(cw[j])]
                  THEN /\ panicked' = TRUE
                       /\ UNCHANGED << VC, buf, sendVC >>
                  ELSE /\ buf[(cw[j])] = 0
                       /\ buf' = [buf EXCEPT ![(cw[j])] = 1]
                       /\ sendVC' = [sendVC EXCEPT ![(cw[j])] = VC["L"]]
                       /\ VC' = [VC EXCEPT !["L"] = Tick(VC["L"], "L")]
                       /\ UNCHANGED panicked
            /\ j' = j + 1
            /\ pc' = [pc EXCEPT !["L"] = "L_d_loop"]
            /\ UNCHANGED << mu, muVC, closed, closeVC, doneClosed, doneVC, wg2, 
                            wgVC, cw, children, hist, race, raceInfo, badData, 
                            i, iter, myc, snap >>

L_d_u == /\ pc["L"] = "L_d_u"
         /\ muVC' = VC["L"]
         /\ VC' = [VC EXCEPT !["L"] = Tick(VC["L"], "L")]
         /\ mu' = "none"
         /\ pc' = [pc EXCEPT !["L"] = "L_wgdone"]
         /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, wg2, 
                         wgVC, cw, children, hist, race, raceInfo, panicked, 
                         badData, i, iter, myc, snap, j >>

L_wgdone == /\ pc["L"] = "L_wgdone"
            /\ wgVC' = VC["L"]
            /\ VC' = [VC EXCEPT !["L"] = Tick(VC["L"], "L")]
            /\ wg2' = 0
            /\ pc' = [pc EXCEPT !["L"] = "L_sel"]
            /\ UNCHANGED << mu, muVC, buf, closed, sendVC, closeVC, doneClosed, 
                            doneVC, cw, children, hist, race, raceInfo, 
                            panicked, badData, i, iter, myc, snap, j >>

L_sel == /\ pc["L"] = "L_sel"
         /\ \/ /\ buf[myc] = 1 \/ closed[myc]
               /\ IF buf[myc] = 1
                     THEN /\ buf' = [buf EXCEPT ![myc] = 0]
                          /\ VC' = [VC EXCEPT !["L"] = Join(VC["L"], sendVC[myc])]
                     ELSE /\ VC' = [VC EXCEPT !["L"] = Join(VC["L"], closeVC[myc])]
                          /\ buf' = buf
               /\ iter' = iter + 1
               /\ IF iter' > MaxIter
                     THEN /\ pc' = [pc EXCEPT !["L"] = "L_end"]
                     ELSE /\ pc' = [pc EXCEPT !["L"] = "L_lock"]
            \/ /\ doneClosed
               /\ VC' = [VC EXCEPT !["L"] = Join(VC["L"], doneVC)]
               /\ pc' = [pc EXCEPT !["L"] = "L_end"]
               /\ UNCHANGED <<buf, iter>>
         /\ UNCHANGED << mu, muVC, closed, sendVC, closeVC, doneClosed, doneVC, 
                         wg2, wgVC, cw, children, hist, race, raceInfo, 
                         panicked, badData, i, myc, snap, j >>

L_end == /\ pc["L"] = "L_end"
         /\ TRUE
         /\ pc' = [pc EXCEPT !["L"] = "Done"]
         /\ UNCHANGED << mu, VC, muVC, buf, closed, sendVC, closeVC, 
                         doneClosed, doneVC, wg2, wgVC, cw, children, hist, 
                         race, raceInfo, panicked, badData, i, iter, myc, snap, 
                         j >>

L == L_lock \/ L_wcw \/ L_rch \/ L_unlock \/ L_disp \/ L_g_l \/ L_g_r
        \/ L_g_u \/ L_s_l \/ L_s_u \/ L_d_l \/ L_d_wch \/ L_d_loop
        \/ L_d_send \/ L_d_u \/ L_wgdone \/ L_sel \/ L_end

n_l1(self) == /\ pc[self] = "n_l1"
              /\ mu = "none"
              /\ mu' = self
              /\ VC' = [VC EXCEPT ![self] = Join(VC[self], muVC)]
              /\ pc' = [pc EXCEPT ![self] = "n_u1"]
              /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                              doneVC, wg2, wgVC, cw, children, hist, race, 
                              raceInfo, panicked, badData, i, iter, myc, snap, 
                              j >>

n_u1(self) == /\ pc[self] = "n_u1"
              /\ muVC' = VC[self]
              /\ VC' = [VC EXCEPT ![self] = Tick(VC[self], self)]
              /\ mu' = "none"
              /\ pc' = [pc EXCEPT ![self] = "n_l2"]
              /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, 
                              wg2, wgVC, cw, children, hist, race, raceInfo, 
                              panicked, badData, i, iter, myc, snap, j >>

n_l2(self) == /\ pc[self] = "n_l2"
              /\ mu = "none"
              /\ mu' = self
              /\ VC' = [VC EXCEPT ![self] = Join(VC[self], muVC)]
              /\ pc' = [pc EXCEPT ![self] = "n_u2"]
              /\ UNCHANGED << muVC, buf, closed, sendVC, closeVC, doneClosed, 
                              doneVC, wg2, wgVC, cw, children, hist, race, 
                              raceInfo, panicked, badData, i, iter, myc, snap, 
                              j >>

n_u2(self) == /\ pc[self] = "n_u2"
              /\ muVC' = VC[self]
              /\ VC' = [VC EXCEPT ![self] = Tick(VC[self], self)]
              /\ mu' = "none"
              /\ pc' = [pc EXCEPT ![self] = "Done"]
              /\ UNCHANGED << buf, closed, sendVC, closeVC, doneClosed, doneVC, 
                              wg2, wgVC, cw, children, hist, race, raceInfo, 
                              panicked, badData, i, iter, myc, snap, j >>

Noise(self) == n_l1(self) \/ n_u1(self) \/ n_l2(self) \/ n_u2(self)

(* Allow infinite stuttering to prevent deadlock on termination. *)
Terminating == /\ \A self \in ProcSet: pc[self] = "Done"
               /\ UNCHANGED vars

Next == M \/ L
           \/ (\E self \in {"N" \o ToString(zz) : zz \in 1..NNoise}: Noise(self))
           \/ Terminating

Spec == Init /\ [][Next]_vars

Termination == <>(\A self \in ProcSet: pc[self] = "Done")

\* END TRANSLATION
=============================================================================
