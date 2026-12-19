--------------------------- MODULE WeaviateCache ---------------------------
(***************************************************************************)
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
CONSTANT Fixed

\* FILL: goroutine names, shared locations, channels, mutexes, wait groups.
Thr     == {"ins", "pre"}
Locs    == {"cache_id", "node_id"}
Chans   == {"c"}
ChanCap == [c \in Chans |-> 1]          \* 0 = unbuffered, 1 = buffered(1)
Mutexes == {"shard", "h"}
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
  nodeSet = FALSE;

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
    VC[t] := Join(VC[t], csVC[c]);
    crVC[c] := Join(VC[t], csVC[c]);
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

\* insert (test goroutine): h.Lock; nodes[id] = node; h.Unlock; preload(id)
process Ins = "ins"
begin
i_hl:   Lock("ins", "h");
i_node: Access("ins", "node_id", TRUE); nodeSet := TRUE;
i_hu:   Unlock("ins", "h");
i_sl:   if Fixed then Lock("ins", "shard"); else RLock("ins", "shard"); end if;
i_w:    Access("ins", "cache_id", TRUE);          \* vector_cache.go:167
i_su:   if Fixed then Unlock("ins", "shard"); else RUnlock("ins", "shard"); end if;
end process;
\* prefill goroutine: h.Lock; if nodes[id] != nil { cache.get(id) }; h.Unlock
process Pre = "pre"
begin
p_hl:   Lock("pre", "h");
p_node: Access("pre", "node_id", FALSE);
        if nodeSet then
p_sl:     RLock("pre", "shard");
p_r:      Access("pre", "cache_id", FALSE);       \* vector_cache.go:77
p_su:     RUnlock("pre", "shard");
        end if;
p_hu:   Unlock("pre", "h");
end process;
end algorithm; *)

\* BEGIN TRANSLATION
VARIABLES pc, VC, owner, readers, mVC, rVC, cbuf, cclosed, csVC, crVC, crecvd, 
          cccVC, wgN, wgVC, hist, race, raceInfo, panicked, panicInfo, 
          nodeSet

(* define statement *)
HB(h, t)  == h.vc[h.t] <= VC[t][h.t]
Conf(l, t, w) == {h \in hist[l] : h.t # t /\ (h.w \/ w) /\ ~HB(h, t)}
Rec(l, t, w)  == {h \in hist[l] : ~(h.t = t /\ h.w = w)} \cup {[t |-> t, w |-> w, vc |-> VC[t]]}
CanRecv(c) == cbuf[c] = 1 \/ cclosed[c]
NoRace  == ~race
NoPanic == ~panicked


vars == << pc, VC, owner, readers, mVC, rVC, cbuf, cclosed, csVC, crVC, 
           crecvd, cccVC, wgN, wgVC, hist, race, raceInfo, panicked, 
           panicInfo, nodeSet >>

ProcSet == {"ins"} \cup {"pre"}

Init == (* Global variables *)
        /\ VC = [t \in Thr |-> [u \in Thr |-> IF u = t THEN 1 ELSE 0]]
        /\ owner = [m \in Mutexes |-> "none"]
        /\ readers = [m \in Mutexes |-> {}]
        /\ mVC = [m \in Mutexes |-> Zero]
        /\ rVC = [m \in Mutexes |-> Zero]
        /\ cbuf = [c \in Chans |-> 0]
        /\ cclosed = [c \in Chans |-> FALSE]
        /\ csVC = [c \in Chans |-> Zero]
        /\ crVC = [c \in Chans |-> Zero]
        /\ crecvd = [c \in Chans |-> 0]
        /\ cccVC = [c \in Chans |-> Zero]
        /\ wgN = [w \in WGs |-> 0]
        /\ wgVC = [w \in WGs |-> Zero]
        /\ hist = [l \in Locs |-> {}]
        /\ race = FALSE
        /\ raceInfo = <<>>
        /\ panicked = FALSE
        /\ panicInfo = ""
        /\ nodeSet = FALSE
        /\ pc = [self \in ProcSet |-> CASE self = "ins" -> "i_hl"
                                        [] self = "pre" -> "p_hl"]

i_hl == /\ pc["ins"] = "i_hl"
        /\ owner["h"] = "none" /\ readers["h"] = {}
        /\ owner' = [owner EXCEPT !["h"] = "ins"]
        /\ VC' = [VC EXCEPT !["ins"] = Join(Join(VC["ins"], mVC["h"]), rVC["h"])]
        /\ pc' = [pc EXCEPT !["ins"] = "i_node"]
        /\ UNCHANGED << readers, mVC, rVC, cbuf, cclosed, csVC, crVC, crecvd, 
                        cccVC, wgN, wgVC, hist, race, raceInfo, panicked, 
                        panicInfo, nodeSet >>

i_node == /\ pc["ins"] = "i_node"
          /\ IF Conf("node_id", "ins", TRUE) # {}
                THEN /\ race' = TRUE
                     /\ raceInfo' = <<"ins", "node_id", TRUE, Conf("node_id", "ins", TRUE)>>
                ELSE /\ TRUE
                     /\ UNCHANGED << race, raceInfo >>
          /\ hist' = [hist EXCEPT !["node_id"] = Rec("node_id", "ins", TRUE)]
          /\ nodeSet' = TRUE
          /\ pc' = [pc EXCEPT !["ins"] = "i_hu"]
          /\ UNCHANGED << VC, owner, readers, mVC, rVC, cbuf, cclosed, csVC, 
                          crVC, crecvd, cccVC, wgN, wgVC, panicked, panicInfo >>

i_hu == /\ pc["ins"] = "i_hu"
        /\ mVC' = [mVC EXCEPT !["h"] = VC["ins"]]
        /\ VC' = [VC EXCEPT !["ins"] = Tick(VC["ins"], "ins")]
        /\ owner' = [owner EXCEPT !["h"] = "none"]
        /\ pc' = [pc EXCEPT !["ins"] = "i_sl"]
        /\ UNCHANGED << readers, rVC, cbuf, cclosed, csVC, crVC, crecvd, cccVC, 
                        wgN, wgVC, hist, race, raceInfo, panicked, panicInfo, 
                        nodeSet >>

i_sl == /\ pc["ins"] = "i_sl"
        /\ IF Fixed
              THEN /\ owner["shard"] = "none" /\ readers["shard"] = {}
                   /\ owner' = [owner EXCEPT !["shard"] = "ins"]
                   /\ VC' = [VC EXCEPT !["ins"] = Join(Join(VC["ins"], mVC["shard"]), rVC["shard"])]
                   /\ UNCHANGED readers
              ELSE /\ owner["shard"] = "none"
                   /\ readers' = [readers EXCEPT !["shard"] = readers["shard"] \cup {"ins"}]
                   /\ VC' = [VC EXCEPT !["ins"] = Join(VC["ins"], mVC["shard"])]
                   /\ owner' = owner
        /\ pc' = [pc EXCEPT !["ins"] = "i_w"]
        /\ UNCHANGED << mVC, rVC, cbuf, cclosed, csVC, crVC, crecvd, cccVC, 
                        wgN, wgVC, hist, race, raceInfo, panicked, panicInfo, 
                        nodeSet >>

i_w == /\ pc["ins"] = "i_w"
       /\ IF Conf("cache_id", "ins", TRUE) # {}
             THEN /\ race' = TRUE
                  /\ raceInfo' = <<"ins", "cache_id", TRUE, Conf("cache_id", "ins", TRUE)>>
             ELSE /\ TRUE
                  /\ UNCHANGED << race, raceInfo >>
       /\ hist' = [hist EXCEPT !["cache_id"] = Rec("cache_id", "ins", TRUE)]
       /\ pc' = [pc EXCEPT !["ins"] = "i_su"]
       /\ UNCHANGED << VC, owner, readers, mVC, rVC, cbuf, cclosed, csVC, crVC, 
                       crecvd, cccVC, wgN, wgVC, panicked, panicInfo, nodeSet >>

i_su == /\ pc["ins"] = "i_su"
        /\ IF Fixed
              THEN /\ mVC' = [mVC EXCEPT !["shard"] = VC["ins"]]
                   /\ VC' = [VC EXCEPT !["ins"] = Tick(VC["ins"], "ins")]
                   /\ owner' = [owner EXCEPT !["shard"] = "none"]
                   /\ UNCHANGED << readers, rVC >>
              ELSE /\ rVC' = [rVC EXCEPT !["shard"] = Join(rVC["shard"], VC["ins"])]
                   /\ VC' = [VC EXCEPT !["ins"] = Tick(VC["ins"], "ins")]
                   /\ readers' = [readers EXCEPT !["shard"] = readers["shard"] \ {"ins"}]
                   /\ UNCHANGED << owner, mVC >>
        /\ pc' = [pc EXCEPT !["ins"] = "Done"]
        /\ UNCHANGED << cbuf, cclosed, csVC, crVC, crecvd, cccVC, wgN, wgVC, 
                        hist, race, raceInfo, panicked, panicInfo, nodeSet >>

Ins == i_hl \/ i_node \/ i_hu \/ i_sl \/ i_w \/ i_su

p_hl == /\ pc["pre"] = "p_hl"
        /\ owner["h"] = "none" /\ readers["h"] = {}
        /\ owner' = [owner EXCEPT !["h"] = "pre"]
        /\ VC' = [VC EXCEPT !["pre"] = Join(Join(VC["pre"], mVC["h"]), rVC["h"])]
        /\ pc' = [pc EXCEPT !["pre"] = "p_node"]
        /\ UNCHANGED << readers, mVC, rVC, cbuf, cclosed, csVC, crVC, crecvd, 
                        cccVC, wgN, wgVC, hist, race, raceInfo, panicked, 
                        panicInfo, nodeSet >>

p_node == /\ pc["pre"] = "p_node"
          /\ IF Conf("node_id", "pre", FALSE) # {}
                THEN /\ race' = TRUE
                     /\ raceInfo' = <<"pre", "node_id", FALSE, Conf("node_id", "pre", FALSE)>>
                ELSE /\ TRUE
                     /\ UNCHANGED << race, raceInfo >>
          /\ hist' = [hist EXCEPT !["node_id"] = Rec("node_id", "pre", FALSE)]
          /\ IF nodeSet
                THEN /\ pc' = [pc EXCEPT !["pre"] = "p_sl"]
                ELSE /\ pc' = [pc EXCEPT !["pre"] = "p_hu"]
          /\ UNCHANGED << VC, owner, readers, mVC, rVC, cbuf, cclosed, csVC, 
                          crVC, crecvd, cccVC, wgN, wgVC, panicked, panicInfo, 
                          nodeSet >>

p_sl == /\ pc["pre"] = "p_sl"
        /\ owner["shard"] = "none"
        /\ readers' = [readers EXCEPT !["shard"] = readers["shard"] \cup {"pre"}]
        /\ VC' = [VC EXCEPT !["pre"] = Join(VC["pre"], mVC["shard"])]
        /\ pc' = [pc EXCEPT !["pre"] = "p_r"]
        /\ UNCHANGED << owner, mVC, rVC, cbuf, cclosed, csVC, crVC, crecvd, 
                        cccVC, wgN, wgVC, hist, race, raceInfo, panicked, 
                        panicInfo, nodeSet >>

p_r == /\ pc["pre"] = "p_r"
       /\ IF Conf("cache_id", "pre", FALSE) # {}
             THEN /\ race' = TRUE
                  /\ raceInfo' = <<"pre", "cache_id", FALSE, Conf("cache_id", "pre", FALSE)>>
             ELSE /\ TRUE
                  /\ UNCHANGED << race, raceInfo >>
       /\ hist' = [hist EXCEPT !["cache_id"] = Rec("cache_id", "pre", FALSE)]
       /\ pc' = [pc EXCEPT !["pre"] = "p_su"]
       /\ UNCHANGED << VC, owner, readers, mVC, rVC, cbuf, cclosed, csVC, crVC, 
                       crecvd, cccVC, wgN, wgVC, panicked, panicInfo, nodeSet >>

p_su == /\ pc["pre"] = "p_su"
        /\ rVC' = [rVC EXCEPT !["shard"] = Join(rVC["shard"], VC["pre"])]
        /\ VC' = [VC EXCEPT !["pre"] = Tick(VC["pre"], "pre")]
        /\ readers' = [readers EXCEPT !["shard"] = readers["shard"] \ {"pre"}]
        /\ pc' = [pc EXCEPT !["pre"] = "p_hu"]
        /\ UNCHANGED << owner, mVC, cbuf, cclosed, csVC, crVC, crecvd, cccVC, 
                        wgN, wgVC, hist, race, raceInfo, panicked, panicInfo, 
                        nodeSet >>

p_hu == /\ pc["pre"] = "p_hu"
        /\ mVC' = [mVC EXCEPT !["h"] = VC["pre"]]
        /\ VC' = [VC EXCEPT !["pre"] = Tick(VC["pre"], "pre")]
        /\ owner' = [owner EXCEPT !["h"] = "none"]
        /\ pc' = [pc EXCEPT !["pre"] = "Done"]
        /\ UNCHANGED << readers, rVC, cbuf, cclosed, csVC, crVC, crecvd, cccVC, 
                        wgN, wgVC, hist, race, raceInfo, panicked, panicInfo, 
                        nodeSet >>

Pre == p_hl \/ p_node \/ p_sl \/ p_r \/ p_su \/ p_hu

(* Allow infinite stuttering to prevent deadlock on termination. *)
Terminating == /\ \A self \in ProcSet: pc[self] = "Done"
               /\ UNCHANGED vars

Next == Ins \/ Pre
           \/ Terminating

Spec == Init /\ [][Next]_vars

Termination == <>(\A self \in ProcSet: pc[self] = "Done")

\* END TRANSLATION
=============================================================================
