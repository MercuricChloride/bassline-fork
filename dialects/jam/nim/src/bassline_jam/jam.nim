import std/[algorithm, sequtils, sysrand, times]
import bassline, bassline_crypto, bassline_transport
import ./readers

refuseWith BasslineError

type
  Jam* = ref object of Track
    key: Keypair
    signer: PublicKey
    head: Node
    held: BSet

  Server* = ref object of Monitor
    ranks: SortedTable[Node, seq[int]]
    asking: SortedTable[Node, seq[Line]]
    written: seq[Conn]

  Line* = ref object of SignedTrack
    server: Server
    conn: Conn

  Lines* = ref object of Monitor
    jam*: Jam
    server: Server

proc now(): Node =
  Num(int64(epochTime() * 1000))

method keeps*(self: Jam, n: Node): bool =
  # a told record goes on at the next rank when its stamp is the jam's word,
  # over its head, for the answer it carries, and that answer holds and isn't
  # held already. All of it is in what was said, so no key is needed to check
  matchValue n:
  of "($q $r (signed ($asked $_) $sig) (signed (stamp $sr $at $prev $sq $d) $ssig))":
    if asked != q or sr != r or sq != q or r != Num(self.len) or prev != self.head or
       sig in self.held or not at.isKind(bNum, unmarked) or (self.len == 0 and q != bl"jam"):
      return false
    try:
      let signer = ssig.toSignature.publicKey
      # the jam's own (jam) begins the chain, said by the key that stamps it
      if self.len == 0: result = sig.toSignature.publicKey == signer
      else: result = signer == self.signer
      result = result and n[2].holds and n[3].holds and d.toDigest.verifies(n[2])
    except BasslineError:
      result = false
  else:
    result = false

method added*(self: Jam, i: int, entry: Entry) =
  case entry
  of Present(n):
    self.held.incl n[2][2]
    self.head = n[3][1].digest(Blake2bAlgo).toNode
    if i == 0:
      self.signer = n[3][2].toSignature.publicKey
  of Absent:
    discard

proc stamp*(jam: Jam, put: sink Node): Contribution {.discardable.} =
  # the jam's word that it heard a put, at its next rank and following its
  # head. Made during the jam's own write, it would name a rank passed by the
  # time it lands, and be refused
  guard jam.key.seed.len > 0, "a jam stamps only with the key its chain is stamped by"
  matchValue put:
  of "(signed ($q $_) $sig)":
    if sig in jam.held:
      return Contribution.Ignored
    let
      (r, at, prev) = (Num(jam.len), now(), jam.head)
      d = put.digest(Blake2bAlgo).toNode
      stamped = jam.key.signed(bl"(stamp $r $at $prev $q $d)").toNode
    jam.add bl"($q $r $put $stamped)"
  else:
    Contribution.Ignored

proc gone(jam: Jam, id: sink Node) =
  let at = now()
  jam.stamp jam.key.put(bl"gone", bl"!{(by $id) (at $at)}")

proc file(self: Server, n: Node, i: int) =
  matchValue n:
  of "($q $_ $_ $_)":
    if q in self.ranks:
      self.ranks[q].insert(i, self.ranks[q].lowerBound(i))
    else:
      self.ranks[q] = @[i]
  else:
    discard

method joined*(self: Server) =
  for i in 0 ..< self.track.len:
    case self.track[i]
    of Present(n):
      self.file(n, i)
    of Absent:
      discard

method added*(self: Server, i: int, entry: Entry) =
  # each record is filed under its question as it is kept, and told as kept to
  # the lines asking that question that can still be told
  case entry
  of Present(n):
    self.file(n, i)
    matchValue n:
    of "($q $_ $_ $_)":
      if q in self.asking:
        self.asking[q].keepItIf(not it.conn.isClosed)
        for line in self.asking[q]:
          line.conn.write n
          self.written.add line.conn
    else:
      discard
  of Absent:
    discard

method ended*(self: Server) =
  # what the jam's turn told goes out to each line once it has ended
  for conn in self.written:
    conn.send
  self.written.setLen 0

method revised*(self: Server, swaps: openArray[Swap]) =
  # the index follows a revision, though no line is told of it
  for s in swaps:
    case s.entry
    of Present(was):
      matchValue was:
      of "($q $_ $_ $_)":
        if q in self.ranks:
          self.ranks[q].keepItIf(it != s.idx)
      else:
        discard
    of Absent:
      discard
    case self.track[s.idx]
    of Present(n):
      self.file(n, s.idx)
    of Absent:
      discard

proc ask(self: Server, line: Line, q: Node) =
  # a line is told what is filed under the question, then each record as it
  # is kept, and asking again tells it nothing more
  if q in self.asking and line in self.asking[q]:
    return
  if q in self.ranks:
    for r in self.ranks[q]:
      case self.track[r]
      of Present(n):
        line.conn.write n
      of Absent:
        discard
  if q in self.asking:
    self.asking[q].add line
  else:
    self.asking[q] = @[line]

proc asks(self: Server, line: Line): bool =
  for lines in self.asking.items:
    if line in lines:
      return true

method keeps*(self: Line, n: Node): bool =
  if not procCall keeps(SignedTrack(self), n):
    return false
  matchValue n:
  of "(signed ($_) $_)":
    true
  of "(signed ($q $_) $_)":
    q != bl"jam"
  else:
    false

method ended*(self: Line) =
  # what a line was told for asking goes out once its turn has ended
  self.conn.send

method added*(self: Line, i: int, entry: Entry) =
  case entry
  of Present(n):
    matchValue n:
    of "(signed ($q) $_)":
      self.server.ask(self, q)
    else:
      Jam(self.server.track).stamp n
  of Absent:
    discard

method joined*(self: Lines) =
  if self.server.isNil:
    self.server = Server()
    self.jam.up self.server
  for i in 0 ..< self.track.len:
    self.added(i, self.track[i])

method added*(self: Lines, i: int, entry: Entry) =
  case entry
  of Present(n):
    let conn = n.connection
    if not conn.isNil:
      conn.into = Line(server: self.server, conn: conn)
  of Absent:
    discard

method revised*(self: Lines, swaps: openArray[Swap]) =
  # a connection no longer held says nothing more, so whoever it said was here
  # is gone. It is told on while it asks anything, since a pipe may stop
  # speaking and go on hearing
  for s in swaps:
    case self.track[s.idx]
    of Present:
      discard
    of Absent:
      case s.entry
      of Present(n):
        let conn = n.connection
        if not conn.isNil and conn.into of Line:
          let line = Line(conn.into)
          var ids = line.who
          for id in ids.mitems:
            self.jam.gone(move id)
          if not self.server.asks(line):
            conn.close
      of Absent:
        discard

proc newJam*(name: sink Node, key: sink Keypair): Jam =
  # a jam begins by saying which jam it is, at its first rank
  result = Jam(key: key, head: Null())
  var id = newString(16)
  guard urandom(id.toOpenArrayByte(0, id.high)), "no randomness for the jam's id"
  let (idNode, at) = (Bytes(id), now())
  guard result.stamp(result.key.put(bl"jam", bl"!{(identity $name) (identity $idNode) (at $at)}")) ==
    Contribution.Kept, "a jam can't begin with a key it can't sign with"

proc resume*(jam: Jam, key: sink Keypair) =
  # a jam goes on stamping with the key its chain is stamped by, and whoever
  # it held as here is gone, since no line reaches them yet
  guard key.publicKey == jam.signer, "a jam goes on only under the key that stamped it"
  jam.key = key
  var ids = jam.who
  for id in ids.mitems:
    jam.gone(move id)

method reified*(self: Jam): Value =
  # what a jam told, in rank order. Nothing in a jam is vacated, and a slot
  # that was would break its chain
  var kept: seq[Node]
  for i in 0 ..< self.len:
    case self[i]
    of Present(n):
      kept.add n
    of Absent:
      refuse "a jam's slots are never vacated, and slot " & $i & " is"
  let told = List(kept)
  toValue bl"!(jam $told)"

proc isReifiedJam*(self: Node): bool =
  matchValue self:
  of "!(jam $told)":
    told.isKind(bList, unmarked)
  else: false

proc bindJam*(n: var Node) =
  # what a jam reified becomes that jam again, the same at the same ranks,
  # each stamp checked against the one before, with nothing but what it says.
  # It stamps nothing more until resumed with its key. Its records are moved
  # into the jam, so a value refused partway is left partly taken
  guard n.isReifiedJam, "not a jam as it reifies, !(jam [(Q R A STAMP) …])"
  let jam = Jam(head: Null())
  for i in 0 ..< n[1].asValue.len:
    guard jam.add(move n.asValue.vseq[1].asValue.vseq[i]) == Contribution.Kept,
      "a jam's record at rank " & $i & " isn't the next on its chain"
  n = jam.toNode

proc toJam*(n: sink Node): Node =
  result = n
  result.bindJam
