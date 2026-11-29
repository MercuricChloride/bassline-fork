import std/unittest
import bassline

type
  Listener = ref object of Monitor
    onAdd: proc(i: int, val: Value)
    onRevise: proc(previous: openArray[Swap])
  Unique = ref object of Track
  Gate = ref object of Track

method added(self: Listener, i: int, val: Value) =
  if not self.onAdd.isNil: self.onAdd(i, val)

method revised(self: Listener, previous: openArray[Swap]) =
  if not self.onRevise.isNil: self.onRevise(previous)

method keeps(self: Unique, n: Value): bool =
  for i in 0..<self.len:
    if self[i] == n: return false
  true

method keeps(self: Gate, n: Value): bool =
  if n == bl"bad": raise newException(ValueError, "admission failed")
  true

suite "track writes":
  test "immediate and queued additions use the current admission policy":
    let t = Unique()
    var receipts: seq[Contribution]
    let listener = Listener(onAdd: proc(i: int, val: Value) =
      if i == 0:
        receipts.add t.add(bl"reply")
        receipts.add t.add(bl"reply"))
    listener.track = t
    check t.add(bl"first") == Contribution.Kept
    check receipts == @[Contribution.Staged, Contribution.Staged]
    check t.add(bl"reply") == Contribution.Ignored
    check t.len == 2
    check t[1] == bl"reply"

  test "changed and unchanged revisions drain additions in the same order":
    for changed in [false, true]:
      let t = Track()
      t.add bl"original"
      var seen: seq[Value]
      var revisions = 0
      let responder = Listener(onAdd: proc(i: int, val: Value) =
        if val == bl"first":
          check t.add(bl"third") == Contribution.Staged)
      let watcher = Listener()
      watcher.onAdd = proc(i: int, val: Value) =
        check i == seen.len + 1
        seen.add val
      watcher.onRevise = proc(previous: openArray[Swap]) =
        inc revisions
        check seen.len == 0
        check previous.len == 1
        check previous[0].idx == 0
        check previous[0].val == bl"original"
        check t[0] == bl"edited"
      responder.track = t
      watcher.track = t
      t.reviseIt:
        it[0] = bl"edited"
        if not changed: it[0] = bl"original"
        check t.add(bl"first") == Contribution.Staged
        check t.add(bl"second") == Contribution.Staged
      check seen == @[bl"first", bl"second", bl"third"]
      check revisions == ord(changed)

  test "a draft that raises keeps the committed slots and discards staged adds":
    let t = Track()
    t.add bl"original"
    expect ValueError:
      t.reviseIt:
        it[0] = bl"edited"
        check it[0] == bl"edited"
        check t[0] == bl"original"
        check t.add(bl"discarded") == Contribution.Staged
        raise newException(ValueError, "refused")
    check t[0] == bl"original"
    check t.add(bl"next") == Contribution.Kept
    check t.len == 2

  test "a failing admission drains later entries and releases the writer":
    let t = Gate()
    let listener = Listener(onAdd: proc(i: int, val: Value) =
      if i == 0:
        t.add bl"bad"
        t.add bl"later")
    listener.track = t
    expect ValueError: discard t.add(bl"first")
    check t.len == 2
    check t[1] == bl"later"
    t.reviseIt: it.delete(0)
    check t[0] == None
    check t.add(bl"next") == Contribution.Kept

  test "failed hooks surface after the committed revision and queued additions":
    let t = Track()
    t.add bl"original"
    var seen: seq[Value]
    let failing = Listener()
    failing.onRevise = proc(previous: openArray[Swap]) =
      check t.add(bl"from-hook") == Contribution.Staged
      raise newException(ValueError, "revision observer failed")
    failing.onAdd = proc(i: int, val: Value) =
      raise newException(ValueError, "addition observer failed")
    failing.track = t
    let watcher = Listener(onAdd: proc(i: int, val: Value) = seen.add val)
    watcher.track = t
    var failure = ""
    try:
      t.reviseIt:
        it.delete(0)
        t.add bl"from-draft"
    except ValueError as e:
      failure = e.msg
    check failure == "revision observer failed"
    check t[0] == None
    check seen == @[bl"from-draft", bl"from-hook"]
    expect ValueError:
      t.reviseIt: t.add bl"from-empty-draft"
    check seen[^1] == bl"from-empty-draft"

  test "a monitor can detach during a revision without skipping the next one":
    let t = Track()
    t.add bl"original"
    let leaving = Listener()
    leaving.onRevise = proc(previous: openArray[Swap]) = leaving.track = nil
    var calls = 0
    let staying = Listener(onRevise: proc(previous: openArray[Swap]) = inc calls)
    leaving.track = t
    staying.track = t
    t.reviseIt: it.delete(0)
    check leaving.track.isNil
    check calls == 1

type
  Turns = ref object of Monitor
    heard: seq[string]
  Echo = ref object of Monitor
  Late = ref object of Monitor
    done: bool

method added(self: Turns, i: int, val: Value) = self.heard.add "added " & $i
method revised(self: Turns, swaps: openArray[Swap]) = self.heard.add "revised"
method ended(self: Turns) = self.heard.add "ended"

method added(self: Echo, i: int, val: Value) =
  if val == bl"ping":
    self.track.add bl"pong"

method ended(self: Late) =
  if not self.done:
    self.done = true
    self.track.add bl"late"

suite "turns":
  test "a write outside a turn is a turn of its own":
    let (t, m) = (Track(), Turns())
    t.up m
    t.add bl"a"
    t.reviseIt:
      it[0] = bl"b"
    t.reviseIt:
      it[0] = bl"b"                                      # changes nothing, tells no one
    check m.heard == @["added 0", "ended", "revised", "ended"]

  test "the writes in a turn each land as they are made, and the turn ends once after them":
    let (t, m) = (Track(), Turns())
    t.up m
    t.turn:
      check t.add(bl"a") == Contribution.Kept
      t.add bl"b"
      t.reviseIt:
        it[0] = bl"c"
      check t.len == 2
    check m.heard == @["added 0", "added 1", "revised", "ended"]

  test "what a hook adds lands before the turn ends":
    let (t, m) = (Track(), Turns())
    t.up Echo(), m
    t.add bl"ping"
    check m.heard == @["added 0", "added 1", "ended"]

  test "a turn opened within a turn is part of it":
    let (t, m) = (Track(), Turns())
    t.up m
    t.turn:
      t.add bl"a"
      t.turn:
        t.add bl"b"
    check m.heard == @["added 0", "added 1", "ended"]

  test "what is added as a turn ends lands, and the turn ends again after it":
    let (t, m) = (Track(), Turns())
    t.up Late(), m
    t.add bl"a"
    check m.heard == @["added 0", "ended", "added 1", "ended"]

  test "a turn whose body raises still ends, with what landed":
    let (t, m) = (Track(), Turns())
    t.up m
    expect ValueError:
      t.turn:
        t.add bl"a"
        raise newException(ValueError, "stopped partway")
    check m.heard == @["added 0", "ended"] and t.len == 1
