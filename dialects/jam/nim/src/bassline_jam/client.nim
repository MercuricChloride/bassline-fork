import bassline, bassline_crypto
import ./readers

type Client* = ref object of Track
  signer: PublicKey
  stamps: SortedTable[int, int]
  digests: SortedTable[Node, int]
  conflicts*: Track

proc stampAt(self: Client, rank: int): Node =
  case self[self.stamps[rank]]
  of Present(n): n[3]
  of Absent: Null()

proc conflict(self: Client, held: Node, told: Node): bool =
  if not self.conflicts.isNil:
    self.conflicts.add bl"(conflict $held $told)"
  false

proc links(self: Client, n: Node, rank: int): bool =
  # a stamp is held once for its rank, by the jam's one key, and names the
  # stamp before it. Told again the same it is ignored, and told otherwise, or
  # out of the chain held either side, it is a conflict, kept apart. Another
  # key's stamps are another jam's
  let stamp = n[3]
  if not stamp.holds:
    return false
  if self.stamps.len > 0 and stamp[2].toSignature.publicKey != self.signer:
    return false
  if rank in self.stamps:
    let held = self.stampAt(rank)
    if held != stamp:
      return self.conflict(held, n)
    return false
  let prev = stamp[1][3]
  if rank == 0 and prev != Null():
    return false
  if rank - 1 in self.stamps:
    let before = self.stampAt(rank - 1)
    if not prev.isKind(bRec) or not prev.toDigest.verifies(before[1]):
      return self.conflict(before, n)
  if rank + 1 in self.stamps:
    let after = self.stampAt(rank + 1)
    if not after[1][3].isKind(bRec) or not after[1][3].toDigest.verifies(stamp[1]):
      return self.conflict(after, n)
  true

method keeps*(self: Client, n: Node): bool =
  try:
    matchValue n:
    of "($q $r (signed ($asked $_) $_) (signed (stamp $sr $_ $_ $sq $d) $_))":
      asked == q and sr == r and sq == q and r.isKind(bNum, unmarked) and r.asValue.vnum.isInt and
        r.asValue.vnum.asInt >= 0 and n[2].holds and d.toDigest.verifies(n[2]) and
        self.links(n, r.asValue.vnum.asInt)
    else:
      false
  except BasslineError:
    false

method added*(self: Client, i: int, entry: Entry) =
  case entry
  of Present(n):
    if self.stamps.len == 0:
      self.signer = n[3][2].toSignature.publicKey
    let rank = n[1].asValue.vnum.asInt
    self.stamps[rank] = i
    self.digests[n[3][1][5]] = rank
  of Absent:
    discard

iterator ordered*(self: Client): lent Entry =
  # the records it was told, in the jam's order, however they arrived
  for slot in self.stamps.items:
    yield self[slot]

iterator gaps*(self: Client): Slice[int] =
  # the runs of ranks below the highest it holds a stamp for that it doesn't
  var next = 0
  for rank, _ in self.stamps.pairs:
    if rank > next:
      yield next .. rank - 1
    next = rank + 1

proc who*(self: Client): seq[Node] =
  for entry in self.ordered:
    case entry
    of Present(n):
      result.update(n)
    of Absent:
      discard

proc rankOf*(self: Client, digest: Node): int =
  # the rank of the answer whose digest a stamp names, -1 for one not told
  if digest in self.digests: self.digests[digest] else: -1

proc newest*(self: Client): int =
  # the highest rank it holds, -1 before it holds any
  result = -1
  for rank, _ in self.stamps.pairs:
    result = rank

proc name*(self: Client): Node =
  # the name the jam goes by, as its (jam) at rank 0 says, nil until told it
  result = Null()
  if 0 in self.stamps:
    case self[self.stamps[0]]
    of Present(n):
      result = n[2][1][1].firstName
    of Absent:
      discard
