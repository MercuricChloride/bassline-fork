##[
This file implements everything required for a EXTRA minimal bassline
implementation with a few additional bits of sugar for ergonomics.

We use the convention of strings for binary data, even though a
seq[byte] would be more semantically appropriate. The nim stdlib uses
string often for binary data so I just decided to keep it as they had
it to prevent casting / needless copying.

This may change in the future, but for now this is how it's done.
]##
{.push gcsafe, raises: [].}
from std/bitops import countTrailingZeroBits
from std/strutils import parseBiggestInt
from std/algorithm import sort, lowerBound, upperBound, binarySearch, isSorted
import std/[options, hashes]
import bigints
export options, hashes

when not defined(js):
  from std/endians import littleEndian64

type
  Kind* = enum
    bNone
    # This isn't a valid value kind in the data model, however it
    # gives us a useful zero value that's distinct from bNil. It also
    # makes the valid kind ordinals line up with the data model
    bNil
    bNum, bText, bSym, bBytes,
    bList, bRec, bDict, bSet
    bLive
    # similar to bNone, this isn't a valid kind in the data model

  Value* = object
    mark: bool
    case kind*: Kind
    of bNone, bNil:
      discard
    of bNum:
      numVal*: BNum
    of bText, bSym, bBytes:
      strVal*: string
    of bList, bRec:
      seqVal*: seq[Value]
    of bDict:
      dictVal*: BDict
    of bSet:
      setVal*: BSet
    of bLive:
      liveVal*: Live

  Assoc = object
    key, val: Value

  Live* = ref object of RootObj

  BDict* = object
    data: seq[Assoc]

  BSet* = object
    data: seq[Value]

  BNum* = object
    case
    of Small:
      small: int
    of Big:
      big: BigInt

  CeError* {.pure.} = enum
    Ok
    InvalidTag
    NonZeroLenBits
    NonMinimalLen8
    NonMinimalLen32
    InvalidUtf8
    InvalidInt
    RecordMissingHead
    DictKeyNotAscending
    DictKeyStranded
    SetNotAscending
    ValueOverLimit
    DepthOverLimit
    TopLevelEnd

  ValueProtocol* {.pure.} = enum
    Indexed
    Associative
    Givable

# ================
# Kinds
# ================

const
  ValueKinds* = {bNil .. bSet}
    ## Kinds in to the data model
  SizedKinds* = {bNum .. bBytes}
    ## Kinds that can have non zero len bits
  AtomKinds* = {bNil .. bBytes}
  FrameKinds* = {bList .. bSet}
  IndexedKinds* = {bList, bRec, bLive}
  AssociativeKinds* = {bDict, bSet, bLive}

# ================
# Data model constants
# ================

const
  MaxAtomPayload* = uint32.high
    ## Max atom payload byte len as specified by the data model
  EndByte*: byte = 0xA0
  MarkBit*: byte = 0x08

var nothingVar {.threadvar.}: Value
  ## private singleton zero value so we can return a lent Nothing
var nothingVM {.compileTime.}: Value
  ## the VM can't read a threadvar, so macros borrow this one

template returnNothing* =
  # a lent result can't borrow from a `when nimvm` expression, only from
  # a return in each branch. Nothing writes either singleton, so reading
  # one has no side effect, and the VM has no threads to be unsafe across
  when nimvm:
    {.cast(noSideEffect), cast(gcsafe).}:
      bind nothingVm
      return nothingVM
  else:
    {.cast(noSideEffect).}:
      bind nothingVar
      return nothingVar

# ================
# Reader limits
# ================

const
  ReaderDepthLimit* {.intdefine.} = 64
    ## The max frame depth a reader will handle for a single value
  ReaderBytesLimit* {.intdefine.} = 100 * 1024 * 1024
    ## The max byte len a reader will handle for a single value before
  ReaderDefaultFrameCap* {.intdefine.} = 3
    ## Default size of seqs for frames.

type
  Header = object
    len3: int
    kind: Kind
    mark: bool
    err: CeError

proc headerData(b: byte): Header {.inline.} =
  template invalid(e) =
    return Header(err: e)

  let tag = int(b shr 4)

  if tag notin 1..9:
    invalid InvalidTag

  let
    kind = Kind(tag)
    mark = (b and MarkBit) != 0
    len3 = int(b and 7)

  if kind notin SizedKinds and
    len3 != 0:
    invalid NonZeroLenBits

  Header(kind: kind, mark: mark, len3: len3)

proc isValid*(h: Header): bool =
  h.err == Ok

const headers = block:
  var all: array[byte, Header]
  for b in byte.low .. byte.high:
    all[b] = headerData(b)
  all

# ================
# Bytes
# ================

template asBytes*(a: string): openArray[byte] =
  a.toOpenArrayByte(0, a.high)

proc toString*(bytes: openArray[byte]): string =
  ## copies `bytes` into a string
  if bytes.len > 0:
    copyMem(beginStore(result, bytes.len), addr bytes[0], bytes.len)
    endStore(result)

proc cmpBytes*(a, b: openArray[byte]): int =
  let n = min(a.len, b.len)
  when defined(js):
    for i in 0 ..< n:
      if a[i] != b[i]: return int(a[i]) - int(b[i])
  else:
    when nimvm:
      for i in 0 ..< n:
        if a[i] != b[i]: return int(a[i]) - int(b[i])
    else:
      if n > 0:
        let r = cmpMem(addr a[0], addr b[0], n)
        if r != 0: return r
  a.len - b.len

proc cmpShortlex*(x, y: string): int =
  result = cmp(x.len, y.len)
  if result != 0: return
  result = cmpBytes(x.asBytes, y.asBytes)

# ================
# Atom laws
# ================

proc isValidInt*(str: string): bool =
  if str.len == 0:
    return false
  let start = if str[0] == '-': 1 else: 0
  if str.len <= start:
     # bare "-" refused
    return false
  if str[start] == '0':
    if start != 0: return false
    if str.len != 1: return false
  for i in start ..< str.len:
    if str[i] notin {'0'..'9'}:
      return false
  true

# HEADS UP NOT MY CODE!
# Original DFA Table credit is
# Copyright (c) 2008-2010 Bjoern Hoehrmann <bjoern@hoehrmann.de>
# See http://bjoern.hoehrmann.de/utf-8/decoder/dfa/ for details.
const
  UTF8_ACCEPT = 0
  UTF8_REJECT = 12

  utf8d: array[364, uint8] = [
    # The first part of the table maps bytes to character classes that
    # to reduce the size of the transition table and create bitmasks.
    0'u8,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,9,9,9,9,9,9,9,9,9,9,9,9,9,9,9,9,
    7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,
    8,8,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,
    10,3,3,3,3,3,3,3,3,3,3,3,3,4,3,3,11,6,6,6,5,8,8,8,8,8,8,8,8,8,8,8,
    # The second part is a transition table that maps a combination
    # of a state of the automaton and a character class to a state.
    0,12,24,36,60,96,84,12,12,12,48,72,
    12,12,12,12,12,12,12,12,12,12,12,12,
    12, 0,12,12,12,12,12, 0,12, 0,12,12,
    12,24,12,12,12,12,12,24,12,24,12,12,
    12,12,12,12,12,12,12,24,12,12,12,12,
    12,24,12,12,12,12,12,12,12,24,12,12,
    12,12,12,12,12,12,12,36,12,36,12,12,
    12,36,12,12,12,12,12,36,12,36,12,12,
    12,36,12,12,12,12,12,12,12,12,12,12
  ]

proc isValidUtf8*(bytes: openArray[byte]): bool =
  ## ASCII runs are skipped a word at a time, jumping straight to the
  ## first high byte; the DFA only ever touches non-ASCII sequences.
  ## The word is loaded little-endian on every host, so the first byte
  ## in memory is the low lane and the lowest set bit of the mask is
  ## the first high byte.
  var state = UTF8_ACCEPT
  var i = 0
  let n = bytes.len
  while i < n:
    if state == UTF8_ACCEPT:
      when not defined(js):
        when nimvm:
          discard
        else:
          while i + 8 <= n:
            var w: uint64
            littleEndian64(addr w, addr bytes[i])
            let hi = w and 0x8080808080808080'u64
            if hi != 0:
              i += countTrailingZeroBits(hi) shr 3
              break
            i += 8
      while i < n and bytes[i] < 0x80:
        inc i
      if i >= n: break
    let byteClass = utf8d[bytes[i]]
    state = int(utf8d[256 + state + int(byteClass)])
    if state == UTF8_REJECT:
      return false
    inc i
  state == UTF8_ACCEPT

proc isValidUtf8*(str: string): bool =
  str.asBytes.isValidUtf8

# ================
# Frame Laws
# ================

func cmp*(a, b: Value): int
func `==`*(a, b: Value): bool
proc hash*(self: Value): Hash

proc inDictOrder*(ravel: openArray[Value]): bool =
  ## checks whether `ravel` is a sequence alternating KVKV where each
  ## key is strictly ascending with no duplicates as the data model
  ## describes a well formed dictionary to be
  if ravel.len mod 2 != 0:
    return false
  if ravel.len > 2:
    for i in countup(2, ravel.high, 2):
      if cmp(ravel[i-2], ravel[i]) >= 0:
        return false
  true

proc inSetOrder*(members: openArray[Value]): bool =
  ## checks whether `members` is strictly ascending with no duplicates
  ## as the data model describes a well formed set to be
  if members.len > 1:
    for i in 1..<members.len:
      if cmp(members[i-1], members[i]) >= 0:
        return false
  true

# ================
# BNum
# ================

proc initNum*(n: SomeInteger): BNum =
  when n is uint64 or n is uint:
    if n > uint64(high(int)):
      return Big(big: initBigInt(uint64(n)))
  Small(small: n.int)

proc initNum*(n: sink BigInt): BNum =
  # a number has one holding: Big only when it is past an int
  let fits = toInt[int](n)
  if fits.isSome: Small(small: fits.get)
  else: Big(big: n)

proc initNum*(s: string): BNum =
  ## tries using parseBiggestInt(`s`) if that fails, it tries using to
  ## parse it as a BigInt.
  ##
  ## if that fails raises an AssertionDefect
  try:
    Small(small: parseBiggestInt(s))
  except ValueError:
    try:
      Big(big: initBigInt(s, 10))
    except ValueError:
      raiseAssert "not a number"

proc isInt*(n: BNum): bool =
  case n
  of Small: true
  else: false

proc asInt*(n: BNum): int =
  case n
  of Small(x): x
  else: raiseAssert "not an int"

proc asBig*(n: BNum): BigInt =
  case n
  of Big(x): x
  of Small(x): initBigInt(x)

proc `$`*(n: BNum): string =
  case n
  of Big(x): $x
  of Small(x): $x

proc hash*(n: BNum): Hash =
  case n
  of Big(x): hash(x)
  of Small(x): hash(x)

proc magnitude*(x: int): uint64 =
  ## |x| without the abs(int.low) overflow
  if x < 0:
    uint64(-(x + 1)) + 1
  else:
    uint64(x)

proc spellingLen(x: int): int =
  result = if x < 0: 2 else: 1
  var m = magnitude x
  while m >= 10:
    inc result
    m = m div 10

proc cmpInts*(x, y: int): int =
  ## ascii shortlex over the decimal strings without making them strings
  result = cmp(spellingLen(x), spellingLen(y))
  if result != 0:
    return
  let nx = x < 0
  let ny = y < 0
  if nx != ny:
    return if nx: -1 else: 1
  result = cmp(magnitude(x), magnitude(y))

proc cmpNums*(x, y: BNum): int =
  if x.isInt and y.isInt:
    cmpInts(x.asInt, y.asInt)
  else:
    cmpShortlex($x, $y)

proc dedup*[T](self: var seq[T]) =
  mixin cmp
  if self.len < 2:
    return

  var els = newSeqOfCap[T](self.len - 1)
  els.add move self[0]

  for i in 1 ..< self.len:
    if cmp(self[i], els[^1]) > 0:
      els.add move self[i]

  self = els

proc allUnique*[T](self: openArray[T]): bool =
  ## Returns whether `self` contains distinct values
  ## This assumes `self` is strictly ascending: `self[i-1] < self[i]`
  mixin cmp
  for i in 1 ..< self.len:
    if cmp(self[i - 1], self[i]) == 0:
      return false
  true

# ================
# Assoc
# ================

proc key*(self: Assoc): lent Value =
  return self.key

proc val*(self: Assoc): lent Value =
  return self.val

proc cmp*(a, b: Assoc): int =
  cmp(a.key, b.key)

proc cmp*(a: Assoc, b: Value): int =
  cmp(a.key, b)

proc `<`*(a, b: Assoc): bool =
  cmp(a, b) < 0

proc initAssoc(key, val: sink Value): Assoc =
  Assoc(key: key, val: val)

proc isNone*(self: Value): bool =
  self.kind == bNone

proc isLive*(self: Value): bool =
  self.kind == bLive

proc holdsNone(els: openArray[Value]): bool =
  for each in els:
    if each.isNone:
      return true

proc contains*(kinds: set[Kind], val: Value): bool =
  val.kind in kinds

proc contains*(kind: Kind, val: Value): bool =
  val.kind == kind

template `or`*(a,b: Value): Value =
  block:
    let lhs = a
    if not lhs.isNone:
      lhs
    else:
      b

template `and`*(a,b: Value): Value =
  block:
    let lhs = a
    if not lhs.isNone:
      b
    else:
      lhs

# ================
# BDict
# ================

proc indexOf(self: BDict, key: Value): int =
  if key.isNone: -1
  else: self.data.binarySearch(key, cmp)

proc contains*(self: BDict, key: Value): bool =
  self.indexOf(key) != -1

proc len*(self: BDict): int =
  self.data.len

func nth*(self: BDict, i: int): lent Value {.inline.} =
  if i notin 0 ..< self.len*2:
    returnNothing
  elif i mod 2 == 0:
    return self.data[i div 2].key
  else:
    return self.data[i div 2].val

proc `[]`*(self: BDict, key: Value): lent Value =
  let i = self.indexOf(key)
  if i == -1:
    returnNothing
  else:
    return self.data[i].val

proc `[]=`*(self: var BDict, key: Value, val: sink Value) =
  doAssert not key.isNone, "cannot put under a none key"
  doAssert not val.isNone, "cannot put a none value"
  let i = self.indexOf(key)
  if i == -1:
    let idx = self.data.lowerBound(key, cmp)
    self.data.insert(initAssoc(key, val), idx)
  else:
    self.data[i].val = val

proc delete*(self: var BDict, key: Value) =
  let i = self.indexOf(key)
  if i != -1:
    self.data.delete(i)

iterator items*(self: BDict): lent Value =
  for i in 0 ..< self.data.len:
    yield self.data[i].val

iterator entries*(self: BDict): lent Assoc =
  for i in 0 ..< self.data.len:
    yield self.data[i]

iterator pairs*(self: BDict): (lent Value, lent Value) =
  for i in 0 ..< self.data.len:
    yield (self.data[i].key, self.data[i].val)

iterator mpairs*(self: var BDict): (lent Value, var Value) =
  for i in 0 ..< self.data.len:
    yield (self.data[i].key, self.data[i].val)
    doAssert(
      not isNone self.data[i].val,
      "cannot set a dict val to none while iterating with mpairs")

proc hash*(self: BDict): Hash =
  for k, v in self:
    result = result !& k.hash !& v.hash
  result = !$result

proc take*(self: sink BDict): seq[(Value, Value)] =
  result = newSeq[(Value, Value)](self.len)
  for i in 0 ..< self.len:
    result[i] = (move self.data[i].key, move self.data[i].val)

proc takeRavel*(self: sink BDict): seq[Value] =
  result = newSeqOfCap[Value](self.len * 2)
  for i in 0 ..< self.len:
    result.add move self.data[i].key
    result.add move self.data[i].val

proc toBDict*(
    self: sink seq[(Value, Value)], sorted = false, unique = false
): BDict =
  result.data.setLen(self.len)

  for i, e in self.mpairs:
    doAssert not e[0].isNone, "cannot put under a none key"
    doAssert not e[1].isNone, "cannot put a none value"
    result.data[i] = initAssoc(move e[0], move e[1])

  if not sorted:
    result.data.sort(cmp)
  if not unique:
    result.data.dedup

proc toBDict*(
    self: openArray[(Value, Value)], sorted = false, unique = false
): BDict =
  toBDict(@self, sorted, unique)

proc fromRavel*(
    self: sink seq[Value], sorted = false, unique = false
): BDict =
  doAssert self.len mod 2 == 0, "stranded key"
  var data = newSeqOfCap[(Value, Value)](self.len div 2)
  for i in countup(1, self.high, 2):
    data.add (move self[i - 1], move self[i])
  toBDict(data, sorted, unique)

proc fromRavel*(
    self: openArray[Value], sorted = false, unique = false
): BDict =
  fromRavel(@self, sorted, unique)

# ================
# BSet
# ================

iterator items*(self: BSet): lent Value =
  for i in 0 ..< self.data.len:
    yield self.data[i]

proc indexOf(self: BSet, item: Value): int =
  if item.isNone:
    -1
  else:
    self.data.binarySearch(item, cmp)

proc contains*(self: BSet, item: Value): bool =
  self.indexOf(item) != -1

proc hash*(self: BSet): Hash =
  for each in self.data:
    result = result !& each.hash
  result = !$result

proc `[]`*(self: BSet, key: Value): lent Value =
  let i = self.indexOf(key)
  if i == -1:
    returnNothing
  else:
    return self.data[i]

proc incl*(self: var BSet, item: sink Value) =
  doAssert not item.isNone, "cannot include a none value"
  let i = self.data.lowerBound(item, cmp)
  if i < self.data.len and self.data[i] == item:
    return

  self.data.insert(item, i)

proc incl*(self: var BSet, other: BSet) =
  for each in other:
    self.incl each

proc excl*(self: var BSet, item: Value) =
  let i = self.indexOf(item)
  if i != -1:
    self.data.delete(i)

proc len*(self: BSet): int =
  self.data.len

func nth*(self: BSet, i: int): lent Value {.inline.} =
  if i notin 0 ..< self.data.len:
    returnNothing
  else:
    return self.data[i]

proc take*(self: sink BSet): seq[Value] =
  self.data

proc toBSet*(self: sink seq[Value], sorted = false, unique = false): BSet =
  doAssert not self.holdsNone, "cannot include a none value"
  if not sorted:
    self.sort(cmp)
  if not unique:
    self.dedup
  result.data = self

proc toBSet*(self: openArray[Value], sorted = false, unique = false): BSet =
  toBSet(@self, sorted, unique)

# ================
# Values
# ================

proc mark*(self: Value): lent bool =
  self.mark

proc `mark=`*(self: var Value, m: bool) =
  case self.kind
  of bNone, bLive: discard
  else:
    self.mark = m

{.push sideEffect.}

method reified*(self: Live): Value {.base.} =
  raiseAssert "reified not implemented"

method protocols*(self: Live): set[ValueProtocol] {.base.} =
  {}

# A live object that claims a protocol implements its reads. One that
# doesn't is read as if it held nothing.
template unclaimed(self: Live, protocol: ValueProtocol, name: string) =
  if protocol in self.protocols:
    raiseAssert "claims " & $protocol & " but doesn't implement " & name

# Indexed Protocol

method len*(self: Live): int {.base.} =
  self.unclaimed(Indexed, "len")
  -1

method get*(self: Live, idx: Natural): lent Value {.base.} =
  self.unclaimed(Indexed, "get")
  returnNothing

method put*(self: Live, idx: Natural, val: sink Value) {.base.} =
  raiseAssert "put(self: Live, idx: int, val: sink Value) not implemented"

method insert*(self: Live, val: sink Value, idx: Natural) {.base.} =
  raiseAssert "insert(self: Live, val: sink Value, idx: int) not implemented"

method delete*(self: Live, idx: Natural) {.base.} =
  raiseAssert "delete(self: Live, idx: int) not implemented"

method take*(self: Live, idx: Natural): Value {.base.} =
  raiseAssert "take(self: Live, idx: Natural) not implemented"

method add*(self: Live, val: sink Value) {.base.} =
  raiseAssert "add(self: Live, val: sink Value)"

# Associative Protocol

method get*(self: Live, key: Value): lent Value {.base.} =
  self.unclaimed(Associative, "get")
  returnNothing

method put*(self: Live, key, val: sink Value) {.base.} =
  raiseAssert "put(self: Live, key, val: sink Value) not implemented"

method delete*(self: Live, key: Value) {.base.} =
  raiseAssert "delete(self: Live, key: Value) not implemented"

method take*(self: Live, key: Value): Value {.base.} =
  raiseAssert "take(self: Live, key: Value) not implemented"

method keys*(self: Live): (iterator(): lent Value {.raises: [], gcSafe.}) {.base.} =
  self.unclaimed(Associative, "keys")
  iterator(): lent Value = discard

method contains*(self: Live, val: Value): bool {.base.} =
  self.unclaimed(Associative, "contains")
  false

# Set protocol

method incl*(self: Live, val: sink Value) {.base.} =
  raiseAssert "incl(self: Live, val: sink Value) not implemented"

method excl*(self: Live, val: Value) {.base.} =
  raiseAssert "excl(self: Live, val: Value) not implemented"

# Give protocol

method give*(self: Live, val: sink Value): Value {.base.} =
  self.unclaimed(Givable, "give")

{.pop.}

proc protocols*(self: Value): set[ValueProtocol] =
  if self.isLive:
    when nimvm: {}
    else: self.liveVal.protocols
  elif self.kind in IndexedKinds:
    {Indexed, Givable}
  elif self.kind in AssociativeKinds:
    {Associative, Givable}
  else:
    {}

# ================
# Frame Access
# ================

proc len*(a: Value): int =
  ## Retrieves a frames element len, or -1 if it's not a frame.
  ##
  ## for dicts this is how many kv pairs there are, NOT the flat ravel
  ## len. Use `frameLen` for that.
  case a.kind
  of bList, bRec:
    a.seqVal.len
  of bDict:
    a.dictVal.len
  of bSet:
    a.setVal.len
  of bLive:
    when nimvm:
      -1
    else:
      a.liveVal.len
  else: -1

proc frameLen*(a: Value): int =
  case a.kind
  of bList, bRec:
    a.seqVal.len
  of bDict:
    a.dictVal.len * 2
  of bSet:
    a.setVal.len
  else: -1

func nth*(a: seq[Value], i: int): lent Value =
  if i notin 0..<a.len:
      returnNothing
  else:
    return a[i]

func nth*(a: Value, i: int): lent Value {.inline.} =
  case a.kind
  of bList, bRec:
    return a.seqVal.nth(i)
  of bDict:
    return a.dictVal.nth(i)
  of bSet:
    return a.setVal.nth(i)
  else:
    raiseAssert "not a frame"

proc normalize*(self: var Value) =
  case self.kind
  of bDict:
    self.dictVal.data.sort(cmp)
    doAssert self.dictVal.data.allUnique, "dict normalized with duplicate keys"
  of bSet:
    self.setVal.data.sort(cmp)
    doAssert self.setVal.data.allUnique, "set normalized with duplicate elements"
  else: discard

iterator items*(a: Value): lent Value =
  if a in FrameKinds:
    for i in 0..<a.frameLen:
      yield a.nth(i)

iterator members*(a: Value): lent Value =
  ## Note: will delete this, alias for items
  for each in a: yield each

iterator members*(v: var Value, changed: var bool): var Value =
  template normalized(body) =
    defer:
      if changed: v.normalize
    body

  case v.kind
  of bList, bRec:
    for each in v.seqVal.mitems:
      yield each
  of bDict:
    normalized:
      for each in v.dictVal.data.mitems:
        yield each.key
        yield each.val
  of bSet:
    normalized:
      for each in v.setVal.data.mitems:
        yield each
  else: discard

# ================
# Indexed Protocol
# ================

proc low*(self: Value): int =
  doAssert self.isNone or Indexed in self.protocols, "low of a value that isn't indexed"
  0

proc high*(self: Value): int =
  doAssert self.isNone or Indexed in self.protocols, "high of a value that isn't indexed"
  self.len - 1

proc contains*(self: Value, idx: int): bool =
  idx in self.low .. self.high

# A live frame's methods are only given an index in its domain, or at its
# end for insert, so they take a Natural and never check one themselves.

proc `[]`*(self: Value, idx: int): lent Value =
  doAssert self.isNone or Indexed in self.protocols, "cannot index value"
  if idx notin self:
    returnNothing
  elif self.isLive:
    result = self.liveVal.get(idx)
    doAssert not result.isNone, "a live indexed frame has a hole"
  else:
    return self.seqVal[idx]

proc `[]=`*(self: var Value, idx: int, val: sink Value) =
  doAssert Indexed in self.protocols, "invalid pos assignment"
  doAssert not val.isNone, "cannot set a none value"
  doAssert idx in self, "out of bounds"
  if self.isLive:
    self.liveVal.put(idx, val)
  else:
    self.seqVal[idx] = val

proc insert*(self: var Value, val: sink Value, idx: int) =
  doAssert Indexed in self.protocols, "invalid pos assignment"
  doAssert not val.isNone, "cannot set a none value"
  doAssert idx in 0 .. self.len, "out of bounds"
  if self.isLive:
    self.liveVal.insert(val, idx)
  else:
    self.seqVal.insert(val, idx)

proc delete*(self: var Value, idx: int) =
  doAssert Indexed in self.protocols, "invalid delete(int)"
  if idx notin self:
    return
  case self.kind
  of bList:
    self.seqVal.delete(idx)
  of bRec:
    doAssert self.seqVal.len > 1, "a record can't be empty"
    self.seqVal.delete(idx)
  of bLive:
    self.liveVal.delete(idx)
  else: discard

proc take*(self: var Value, idx: int): Value =
  doAssert Indexed in self.protocols, "invalid take(int)"
  if idx notin self:
    return
  case self.kind
  of bList, bRec:
    doAssert self.kind == bList or self.seqVal.len > 1, "a record can't be empty"
    result = move self.seqVal[idx]
    self.seqVal.delete(idx)
  of bLive:
    result = self.liveVal.take(idx)
  else: discard

proc add*(self: var Value, val: sink Value) =
  doAssert Indexed in self.protocols, "invalid add"
  doAssert not val.isNone, "cannot add a none value"
  case self.kind
  of bList, bRec:
    self.seqVal.add val
  of bLive:
    self.liveVal.add val
  else: discard

proc find*(self, val: Value): int =
  for i in self.low .. self.high:
    if self[i] == val:
      return i
  -1

# ================
# Associative Protocol
# ================

proc contains*(self, key: Value): bool =
  if isNone self and key:
    return false
  doAssert Associative in self.protocols, "contains a key in a value that isn't associative"
  case self.kind
  of bDict:
    return self.dictVal.indexOf(key) != -1
  of bSet:
    return key in self.setVal
  of bLive:
    return key in self.liveVal
  else: discard

proc `[]`*(self, key: Value): lent Value =
  doAssert self.isNone or Associative in self.protocols, "invalid value index"
  if isNone self and key:
    returnNothing
  elif self.isLive:
    return self.liveVal.get(key)
  elif self.kind == bDict:
    return self.dictVal[key]
  else:
    return self.setVal[key]

proc `[]=`*(self: var Value, key, val: sink Value) =
  doAssert self.kind == bDict or self.isLive and Associative in self.protocols,
    "invalid value assignment"
  doAssert not key.isNone, "cannot put under a none key"
  doAssert not val.isNone, "cannot put a none value"
  if self.isLive:
    self.liveVal.put(key, val)
  else:
    self.dictVal[key] = val

proc delete*(self: var Value, key: Value) =
  doAssert self.kind == bDict or self.isLive and Associative in self.protocols,
    "invalid delete(Value)"
  if key.isNone:
    return
  elif self.isLive:
    self.liveVal.delete(key)
  else:
    self.dictVal.delete(key)

proc take*(self: var Value, key: Value): Value =
  doAssert Associative in self.protocols, "invalid take(Value)"
  if key notin self:
    return
  case self.kind
  of bDict:
    let i = self.dictVal.indexOf(key)
    result = move self.dictVal.data[i].val
    self.dictVal.data.delete(i)
  of bSet:
    let i = self.setVal.indexOf(key)
    result = move self.setVal.data[i]
    self.setVal.data.delete(i)
  of bLive:
    result = self.liveVal.take(key)
  else: discard

iterator keys*(v: Value): lent Value =
  doAssert v.isNone or Associative in v.protocols, "keys of a value that isn't associative"
  case v.kind
  of bDict:
    for i in 0 ..< v.dictVal.len:
      yield v.dictVal.data[i].key
  of bSet:
    for i in 0 ..< v.setVal.len:
      yield v.setVal.data[i]
  of bLive:
    let each = v.liveVal.keys
    for k in each():
      yield k
  else: discard

proc findKey*(self, val: Value): lent Value =
  for k in self.keys:
    if self[k] == val:
      return k
  returnNothing

# ================
# Set Protocol
# ================

proc incl*(self: var Value, val: sink Value) =
  doAssert self.kind == bSet or self.isLive and Associative in self.protocols, "invalid incl"
  doAssert not val.isNone, "cannot include a none value"
  if self.isLive:
    self.liveVal.incl val
  else:
    self.setVal.incl val

proc excl*(self: var Value, val: sink Value) =
  doAssert self.kind == bSet or self.isLive and Associative in self.protocols, "invalid excl"
  if val.isNone:
    return
  elif self.isLive:
    self.liveVal.excl val
  else:
    self.setVal.excl val

# ================
# Editing
# ================

# While an edit's body runs its member is out. A list or record holds None
# in the member's slot, so positions stay put, a dict holds None under its
# key, and a set doesn't hold it. A live frame gives the member up with
# take, and has it back through insert or put. A live indexed frame has no
# holes to hold its place, so the members after it close up while it is out.

proc lend(self: var Value, idx: int): Value =
  doAssert Indexed in self.protocols, "invalid edit(int)"
  doAssert idx in self, "nothing to edit at the index"
  if self.isLive:
    self.liveVal.take(idx)
  else:
    move self.seqVal[idx]

proc restore(self: var Value, idx: int, it: sink Value) =
  doAssert not it.isNone, "a member was edited to none"
  if self.isLive:
    doAssert idx in 0 .. self.len, "the value changed while a member was out"
    self.liveVal.insert(it, idx)
  else:
    doAssert idx in self and self.seqVal[idx].isNone,
      "the value changed while a member was out"
    self.seqVal[idx] = it

proc lend(self: var Value, key: Value): Value =
  doAssert Associative in self.protocols, "invalid edit(Value)"
  doAssert key in self, "nothing to edit under the key"
  case self.kind
  of bDict:
    move self.dictVal.data[self.dictVal.indexOf(key)].val
  of bSet:
    self.take(key)
  else:
    self.liveVal.take(key)

# A set member edited into one the set holds is nothing new, so the set
# keeps the one it has. A dict's value goes back under its key whatever the
# body did.
proc restore(self: var Value, key: Value, it: sink Value) =
  doAssert not it.isNone, "a member was edited to none"
  case self.kind
  of bDict:
    self.dictVal[key] = it
  of bSet:
    self.setVal.incl it
  else:
    self.liveVal.put(key, it)

template edit*(self: var Value, at: int | Value, body: untyped): untyped =
  block:
    let key = at
    var it {.inject.} = self.lend(key)
    try:
      body
    finally:
      self.restore(key, move it)

# ================
# Give Protocol
# ================

proc giveOne(self: var Value, val: sink Value): Value =
  case self.kind
  of bList, bRec:
    self.seqVal.add val
    result = Value(kind: bNil)
  of bSet:
    self.setVal.incl val
    result = Value(kind: bNil)
  of bDict:
    # an entry has no form of its own but a dict, so a dict is given its
    # entries, each put over what the key held
    if val.kind == bDict and not val.mark and val.dictVal.len > 0:
      var entries = val
      for each in entries.dictVal.data.mitems:
        self.dictVal[move each.key] = move each.val
      result = Value(kind: bNil)
  else:
    discard

# The receipt is nil when there is nothing more to say, and None when nothing
# was taken. An unmarked list given to a plain frame is its members given in
# turn, and anything else is given whole. A live object is given val whole.
proc give*(self: var Value, val: sink Value): Value {.discardable.} =
  if self.isLive:
    return self.liveVal.give(val)
  if Givable notin self.protocols or val.isNone:
    return
  if val.kind == bList and not val.mark:
    var batch = val
    for each in batch.seqVal.mitems:
      if not self.giveOne(move each).isNone:
        result = Value(kind: bNil)
  else:
    result = self.giveOne(val)

# ================
# Order & hash
# ================

func cmp*(a, b: Live): int =
  cmp(cast[int](a), cast[int](b))

func cmp*(a, b: Value): int =
  template `??`(x,y) =
    let r = cmp(x,y)
    if r != 0: return r

  a.kind ?? b.kind
  a.mark ?? b.mark

  case a.kind
  of bNone, bNil: 0
  of bNum:
    cmpNums(a.numVal, b.numVal)
  of bText, bSym, bBytes:
    cmpShortlex(a.strVal, b.strVal)
  of bList,bRec,bDict,bSet:
    for i in 0 ..< min(a.frameLen, b.frameLen):
      a.nth(i) ?? b.nth(i)
    cmp(b.frameLen, a.frameLen)
  of bLive:
    cmp(a.liveVal, b.liveVal)

func `==`*(a, b: Value): bool =
  cmp(a, b) == 0

func `<`*(a, b: Value): bool =
  cmp(a, b) < 0

func `<=`*(a, b: Value): bool =
  cmp(a, b) <= 0

proc hash*(self: Live): Hash =
  hash cast[pointer](self)

proc hash*(self: Value): Hash =
  template finish =
    return !$h
  if self.kind == bLive:
    return self.liveVal.hash
  var h = self.kind.hash !& self.mark.hash
  case self.kind
  of bNone, bNil:
    finish
  of bNum:
    h = h !& self.numVal.hash
    finish
  of bText, bSym, bBytes:
    h = h !& self.strVal.hash
    finish
  of bList, bRec, bDict, bSet:
    for each in self:
      h = h !& each.hash
    finish
  of bLive: discard

# ================
# Reification
# ================

proc isReified*(self: Value): bool =
  if self in {bNone, bLive}:
    return false
  for each in self:
    if not each.isReified:
      return false
  true

proc reify*(self: var Value, deep = false): bool {.discardable.} =
  if self.kind == bLive:
    self = self.liveVal.reified
    doAssert not self.isNone, "a live value reified to none"
    if deep:
      self.reify(deep)
    return true
  else:
    for each in self.members(result):
      if each.reify(deep):
        result = true

proc reified*(self: sink Value): Value =
  discard self.reify(true)
  self

# ================
# Reading
# ================

type
  OpenFrame = object
    kind: Kind
    mark: bool
    members: seq[Value]

  Reader* = object
    ## Holds state for reading CE in pieces. This includes a stack
    ## of open frames, the atom header & payloads, as well
    ## as the last whole value read
    open: seq[OpenFrame]
    head: array[6, byte]
    headLen: int
    payload: string
    size, frameCap: int
    err: CeError
    value*: Value

proc initReader*(cap = ReaderDepthLimit,
                 frameCap = ReaderDefaultFrameCap): Reader =
  Reader(open: newSeqOfCap[OpenFrame](cap), frameCap: frameCap)

proc isOk*(r: Reader): bool =
  r.err == Ok

proc isStarved*(r: Reader): bool =
  ## whether the bytes ran out inside a value rather than between two
  r.open.len > 0 or r.headLen > 0

proc take(dst: var string, src: openArray[char], at, n: int) =
  ## appends the n bytes of src from at
  when nimvm:
    for i in at ..< at + n:
      dst.add src[i]
  else:
    if n > 0:
      let have = dst.len
      copyMem(beginStore(dst, have + n, have), addr src[at], n)
      endStore(dst)

proc readAtom(
    r: var Reader, src: openArray[char], pos: var int, val: var Value, n: var int
): bool =
  template fill(upTo: int) =
    while r.headLen < upTo and pos < src.len:
      r.head[r.headLen] = byte(src[pos])
      inc r.headLen
      inc pos
    if r.headLen < upTo:
      return false

  template invalid(e) =
    r.err = e
    return false

  let h = headers[r.head[0]]
  var length = h.len3
  if length == 7:
    fill 2
    length = r.head[1].int

    if length < 7:
      invalid NonMinimalLen8

    if length == 255:
      fill 6
      length = 0
      for i in 2 .. 5:
        length = (length shl 8) or r.head[i].int
      if length < 255:
        invalid NonMinimalLen32

  n = r.headLen + length

  if r.size + n > ReaderBytesLimit:
    invalid ValueOverLimit

  let
    have = r.payload.len
    got = min(length - have, src.len - pos)

  r.payload.take(src, pos, got)
  pos += got

  if have + got < length:
    return false

  doAssert h.kind in SizedKinds

  case h.kind
  of bNum:
    if not isValidInt(r.payload):
      invalid InvalidInt
    val = Value(kind: bNum, mark: h.mark, numVal: initNum(move r.payload))
  of bText:
    if not isValidUtf8(r.payload):
      invalid InvalidUtf8
    val = Value(kind: bText, mark: h.mark, strVal: move r.payload)
  of bSym:
    if not isValidUtf8(r.payload):
      invalid InvalidUtf8
    val = Value(kind: bSym, mark: h.mark, strVal: move r.payload)
  of bBytes:
    val = Value(kind: bBytes, mark: h.mark, strVal: move r.payload)
  else: discard

  when nimvm:
    # the VM's move copies, leaving the payload behind
    r.payload.setLen 0
  true

proc readCE*(r: var Reader, src: openArray[char], pos: var int): bool =
  template invalid(e) =
    r.err = e
    return false

  while r.isOk:

    if r.headLen == 0:
      if pos >= src.len:
        return false
      r.head[0] = byte(src[pos])
      inc pos
      r.headLen = 1

    var
      v: Value
      n = 1

    if r.head[0] == EndByte:
      if r.open.len == 0:
        invalid TopLevelEnd
      var f = r.open.pop
      doAssert f.kind in FrameKinds
      case f.kind
      of bList:
        v = Value(kind: bList, mark: f.mark, seqVal: move f.members)
      of bRec:
        if f.members.len == 0:
          invalid RecordMissingHead
        v = Value(kind: bRec, mark: f.mark, seqVal: move f.members)
      of bDict:
        if f.members.len mod 2 != 0:
          invalid DictKeyStranded
        if not f.members.inDictOrder:
          invalid DictKeyNotAscending
        v = Value(kind: bDict,
                  mark: f.mark,
                  dictVal: fromRavel(move f.members, sorted = true, unique = true))
      of bSet:
        if not f.members.inSetOrder:
          invalid SetNotAscending
        v = Value(kind: bSet,
                  mark: f.mark,
                  setVal: toBSet(move f.members, sorted = true, unique = true))
      else: discard
    else:
      let h = headers[r.head[0]]

      if not h.isValid:
        invalid h.err

      doAssert h.kind notin {bNone, bLive}

      case h.kind
      of bNil:
        v = Value(kind: bNil, mark: h.mark)
      of bNum..bBytes:
        if not r.readAtom(src, pos, v, n):
          return false
      of bList..bSet:
        if r.open.len >= ReaderDepthLimit:
          invalid DepthOverLimit
        let
          room = if r.frameCap > 0:
                   r.frameCap
                 else:
                   ReaderDefaultFrameCap
          op = OpenFrame(kind: h.kind,
                         mark: h.mark,
                         members: newSeqOfCap[Value](room))
        r.open.add op
        r.headLen = 0
        r.size += 1
        continue
      of bNone, bLive: discard

    r.headLen = 0
    r.size += n

    if r.size >= ReaderBytesLimit:
      invalid ValueOverLimit

    if r.open.len == 0:
      r.size = 0
      r.value = move v
      return true
    else:
      r.open[^1].members.add move v

iterator readEach*(r: var Reader, src: openArray[char]): Value =
  var pos = 0
  while r.readCE(src, pos):
    doAssert r.isOk and not r.value.isNone
    yield move r.value

proc readOne*(r: var Reader, src: openArray[char]): Value =
  for one in r.readEach(src):
    return one

proc readAll*(r: var Reader, src: openArray[char]): seq[Value] =
  for each in r.readEach(src):
    result.add each

proc readAll*(src: openArray[char]): seq[Value] =
  var r = initReader()
  r.readAll(src)

# ================
# Writing
# ================

type
  Enc* = concept e
    e.writeNull(bool)
    e.writeAtom(Kind, bool, sink string)
    e.writeOpen(Kind, bool)
    e.writeClose()

proc writeHeader(dst: var string, kind: Kind, mark: bool, len: int) =
  doAssert kind in ValueKinds, "cannot write kind"
  let
    k: byte = kind.ord.byte
    m: byte = if mark: MarkBit else: 0
    l: byte = byte min(len, 7)
    h: byte = ((k shl 4) or m or l)
  dst.add char(h)
  if len in 7..254:
    dst.add char(len)
  elif len >= 255:
    dst.add '\xFF'
    for shift in [24, 16, 8, 0]:
      dst.add char((len shr shift) and 0xFF)

proc writeNull*(dst: var string, mark: bool) =
  dst.writeHeader(bNil, mark, 0)

proc writeAtom*(dst: var string, kind: Kind, mark: bool, payload: string) =
  doAssert payload.len <= MaxAtomPayload.int, "payload too large"
  dst.writeHeader(kind, mark, payload.len)
  dst.add payload

proc writeOpen*(dst: var string, kind: Kind, mark: bool) =
  doAssert kind in FrameKinds, "tried to open a non frame"
  dst.writeHeader(kind, mark, 0)

proc writeClose*(dst: var string) =
  dst.add char(EndByte)

proc write*(n: Value, enc: var Enc) =
  case n.kind
  of bNone:
    raiseAssert "cannot write a none value"
  of bNil:
    enc.writeNull(n.mark)
  of bNum:
    enc.writeAtom(n.kind, n.mark, $n.numVal)
  of bText, bSym, bBytes:
    enc.writeAtom(n.kind, n.mark, n.strVal)
  of bList..bSet:
    enc.writeOpen(n.kind, n.mark)
    for each in n.members:
      each.write(enc)
    enc.writeClose
  of bLive:
    raiseAssert "cannot write a live value, must reify first"

# ==================================================
# Sugar
#
# Convenience over the stuff above
# ==================================================

# ================
# Kind names
# ================

proc `$`*(kind: Kind): string =
  case kind
  of bNone: "none"
  of bNil: "nil"
  of bNum: "number"
  of bText: "text"
  of bSym: "symbol"
  of bBytes: "bytes"
  of bList: "list"
  of bRec: "record"
  of bDict: "dict"
  of bSet: "set"
  of bLive: "live"

proc parseKind*(s: string): Kind =
  case s
  of "nil": bNil
  of "number": bNum
  of "text": bText
  of "symbol": bSym
  of "bytes": bBytes
  of "list": bList
  of "record": bRec
  of "dict": bDict
  of "set": bSet
  else: bNone

# ================
# Number sugar
# ================

converter toNum*(n: SomeInteger): BNum =
  initNum(n)

converter toNum*(n: sink BigInt): BNum =
  initNum(n)

template compare(op, T) =
  proc op*(a, b: BNum): T =
    if a.isInt and b.isInt:
      op(a.asInt, b.asInt)
    else:
      op(a.asBig, b.asBig)

compare `cmp`, int
compare `<`, bool
compare `<=`, bool
compare `==`, bool

proc addFits(a, b: int): bool =
  if b >= 0:
    a <= high(int) - b
  else:
    a >= low(int) - b

proc subFits(a, b: int): bool =
  if b >= 0:
    a >= low(int) + b
  else:
    a <= high(int) + b

proc mulFits(a, b: int): bool =
  if a == 0 or b == 0:
    return true
  let most =
    if (a < 0) != (b < 0):
      magnitude(low(int))
    else:
      magnitude(high(int))
  magnitude(a) <= most div magnitude(b)

proc divFits(a, b: int): bool =
  b != 0 and (a != low(int) or b != -1)

proc truncated(a, b: BigInt): tuple[q, r: BigInt] =
  ## divmod(a,b) with rounding toward zero to match
  ## div rounding semantics with nim ints.
  let zero = initBigInt(0)
  doAssert b != zero, "division by zero"
  # bigints forward-declares inc, dec and succ without raises, so division
  # infers Exception, though it raises only DivByZeroDefect
  {.cast(raises: []).}:
    result = divmod(a, b)
  if result.r != zero and (a < zero) != (b < zero):
    result.q += initBigInt(1)
    result.r -= b

proc quot(a, b: BigInt): BigInt =
  truncated(a, b).q

proc rem(a, b: BigInt): BigInt =
  truncated(a, b).r

template arith(op, fits, wideOp) =
  proc op*(a, b: BNum): BNum =
    if a.isInt and b.isInt and fits(a.asInt, b.asInt):
      initNum(op(a.asInt, b.asInt))
    else:
      initNum(wideOp(a.asBig, b.asBig))

arith `+`, addFits, `+`
arith `-`, subFits, `-`
arith `*`, mulFits, `*`
arith `div`, divFits, quot
arith `mod`, divFits, rem

proc inc*(n: var BNum, by = 1) =
  n = n + by

proc dec*(n: var BNum, by = 1) =
  n = n - by

proc pow*(x: BNum, power: Natural): BNum =
  x.asBig.pow(power)

proc powmod*(x: BNum, power, modulus: Natural): BNum =
  # bigints' ValueError comes from a negative exponent or modulus, which
  # Natural rules out
  {.cast(raises: []).}:
    x.asBig.powmod(power.initBigInt, modulus.initBigInt)

iterator `..`*(a, b: BNum): BNum =
  ## Counts from `a` up to `b` (inclusive).
  var res = a
  while res <= b:
    yield res
    inc res

iterator `..<`*(a, b: BNum): BNum =
  ## Counts from `a` up to `b` (exclusive).
  var res = a
  while res < b:
    yield res
    inc res

proc abs*(n: sink BNum): BNum =
  case n
  of Big(x):
    initNum(x.abs)
  of Small(x):
    if x < 0: initNum(x.magnitude)
    else: n

proc strLen*(n: BNum): int =
  ## how many characters $n would take up
  case n
  of Big(x):
    # NOTE: bigints does a fast estimation for the size of the string here
    # so I will replace this later
    len($x)
  of Small(x):
    spellingLen(x)

# ================
# Value Sugar
# ================

proc `!`*(self: sink Value): Value =
  `mark=`(self, true)
  self

proc `~`*(self: sink Value): Value =
  `mark=`(self, false)
  self

# ================
# Constructors
# ================

template None*: Value =
  Value()

template null*: Value =
  Value(kind: bNil)

proc Num*(n: SomeInteger, mark = false): Value =
  Value(kind: bNum, mark: mark, numVal: initNum(n))

proc Num*(n: sink BigInt, mark = false): Value =
  Value(kind: bNum, mark: mark, numVal: initNum(n))

proc Num*(s: sink string, mark = false): Value =
  Value(kind: bNum, mark: mark, numVal: initNum(s))

proc Text*(s: sink string, mark = false): Value =
  Value(kind: bText, mark: mark, strVal: s)

proc Sym*(s: sink string, mark = false): Value =
  Value(kind: bSym, mark: mark, strVal: s)

proc Bytes*(s: sink string, mark = false): Value =
  Value(kind: bBytes, mark: mark, strVal: s)

proc List*(els: sink seq[Value] = @[], mark = false): Value =
  doAssert not els.holdsNone, "cannot add a none value"
  Value(kind: bList, mark: mark, seqVal: els)

proc Rec*(els: sink seq[Value], mark = false): Value =
  doAssert els.len > 0, "record missing head"
  doAssert not els.holdsNone, "cannot add a none value"
  Value(kind: bRec, mark: mark, seqVal: els)

proc Dict*(els: sink seq[(Value, Value)] = @[],
           mark = false, sorted = false, unique = false): Value =
  Value(kind: bDict, mark: mark, dictVal: els.toBDict(sorted, unique))

proc Set*(els: sink seq[Value] = @[],
          mark = false, sorted = false, unique = false): Value =
  Value(kind: bSet, mark: mark, setVal: els.toBSet(sorted, unique))

proc Bound*(s: Live): Value =
  doAssert not s.isNil, "s cannot be nil"
  Value(kind: bLive, liveVal: s)

const
  marked* = some true
  unmarked* = some false
  anyMark* = none bool

proc isKind*(self: Value, kinds: set[Kind], marked = anyMark): bool =
  if marked.isSome:
    let m = marked.get
    self.kind in kinds and self.mark == m
  else:
    self.kind in kinds

proc isKind*(self: Value, kind: Kind, marked = anyMark): bool =
  self.isKind({kind}, marked)

proc rewrite*(self: var Value,
              p: proc(n: Value): bool {.raises: [], gcsafe.},
              f: proc(n: var Value) {.raises: [], gcsafe.}): bool {.discardable.} =
  if p(self):
    f(self)
    doAssert not self.isNone, "rewrote a value to none"
    return true
  for each in self.members(result):
    if each.rewrite(p,f):
      result = true

{.pop.}
