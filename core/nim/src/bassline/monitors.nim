import ./[micro, micro_macros, text, tracks]

type
  Printer* = ref object of Monitor
    to*: File

  Relay* = ref object of Monitor
    into*: Track

proc written(slot: Value): Value =
  if slot.isNone: bl"Absent" else: bl"(present $slot)"

method added*(self: Printer, i: int, val: Value) =
  # what a track held before it joined isn't a change, so isn't printed
  let to = if self.to.isNil: stdout else: self.to
  if not val.isNone:
    let at = Num(i)
    to.writeLine $bl"(added $at $val)"

method revised*(self: Printer, swaps: openArray[Swap]) =
  let to = if self.to.isNil: stdout else: self.to
  for s in swaps:
    let (at, was, now) = (Num(s.idx), s.val.written, self.track[s.idx].written)
    to.writeLine $bl"(revised $at $was $now)"

# a revision is the holder's own, so only what was added is relayed
method added*(self: Relay, i: int, val: Value) =
  if not val.isNone:
    self.into.add val

method joined*(self: Relay) =
  for i in 0 ..< self.track.len:
    self.added(i, self.track[i])
