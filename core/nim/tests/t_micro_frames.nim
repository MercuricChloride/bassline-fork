import std/unittest
import bassline

type
  Held = ref object of Live
    held: Value

method protocols(self: Held): set[ValueProtocol] = self.held.protocols - {Givable}
method len(self: Held): int = self.held.len
method get(self: Held, idx: Natural): lent Value = self.held[idx.int]
method add(self: Held, val: sink Value) = self.held.add val
method put(self: Held, idx: Natural, val: sink Value) = self.held[idx.int] = val
method insert(self: Held, val: sink Value, idx: Natural) = self.held.insert(val, idx.int)
method delete(self: Held, idx: Natural): Value = self.held.delete(idx.int)
method get(self: Held, key: Value): lent Value = self.held[key]
method put(self: Held, key, val: sink Value) = self.held[key] = val
method delete(self: Held, key: Value): Value = self.held.delete(key)
method contains(self: Held, key: Value): bool = key in self.held
method keys(self: Held): (iterator(): lent Value {.raises: [], gcSafe.}) =
  let held = self
  iterator(): lent Value =
    for k in held.held.keys:
      yield k

type
  Holey = ref object of Live
    gap: Value

method protocols(self: Holey): set[ValueProtocol] = {Indexed}
method len(self: Holey): int = 1
method get(self: Holey, idx: Natural): lent Value = self.gap

type
  Claims = ref object of Live

method protocols(self: Claims): set[ValueProtocol] = {Indexed, Associative}

template indexedOverItsDomain(v: Value) =
  for i in v.low .. v.high:
    check i in v
    check not v[i].isNone
  check v.low - 1 notin v
  check v.high + 1 notin v
  check v[v.high + 1].isNone

template associativeOverItsDomain(v: Value, outside: Value) =
  for k in v.keys:
    check k in v
    check not v[k].isNone
  check outside notin v
  check v[outside].isNone

suite "protocols":
  test "each kind of value speaks the protocols of its frame":
    for v in [bl"[a]", bl"(a)"]:
      check v.protocols == {Indexed, Givable}
    for v in [bl"{a: 1}", bl"{a}"]:
      check v.protocols == {Associative, Givable}
    for v in [None, null, bl"1", bl"a", bl"'a'"]:
      check v.protocols == {}

  test "a live object speaks the protocols it claims":
    check (Bound Held(held: bl"[a]")).protocols == {Indexed}
    check (Bound Live()).protocols == {}

  test "a live object that claims a protocol implements its reads":
    let claims = Bound Claims()
    expect AssertionDefect: discard claims.len
    expect AssertionDefect: discard claims[bl"a"]
    expect AssertionDefect: discard bl"a" in claims

  test "a live object is read only with the protocols it claims":
    let live = Bound Live()
    expect AssertionDefect: discard live[0]
    expect AssertionDefect: discard live[bl"a"]

suite "frames as functions":
  test "a list or record is read over its indices, and nothing outside them":
    indexedOverItsDomain bl"[a b c]"
    indexedOverItsDomain bl"(a b c)"
    indexedOverItsDomain bl"[]"
    check bl"[]".high == -1

  test "a dict or set is read over its keys, and nothing outside them":
    associativeOverItsDomain bl"{a: 1 b: 2}", bl"c"
    associativeOverItsDomain bl"{a b}", bl"c"
    associativeOverItsDomain bl"{}", bl"c"

  test "a set reads each member as itself":
    let s = bl"{a b}"
    check s[bl"a"] == bl"a"

  test "find gives the first index holding a value, and -1 when none does":
    let l = bl"[a b a]"
    check l.find(bl"a") == 0
    check l.find(bl"b") == 1
    check l.find(bl"c") == -1

  test "findKey gives a key a value is under, and nothing when none is":
    let d = bl"{a: 1 b: 2}"
    check d.findKey(bl"2") == bl"b"
    check d.findKey(bl"3").isNone
    check bl"{a b}".findKey(bl"a") == bl"a"

  test "a live frame takes the protocol of what it holds":
    let
      l = Bound Held(held: bl"[a b]")
      d = Bound Held(held: bl"{a: 1}")
    indexedOverItsDomain l
    check l.find(bl"b") == 1
    associativeOverItsDomain d, bl"c"
    check d.findKey(bl"1") == bl"a"

suite "none is never written":
  test "a list takes no none":
    var l = bl"[a]"
    expect AssertionDefect: l.add None
    expect AssertionDefect: l[0] = None
    expect AssertionDefect: l.insert(None, 0)
    check l == bl"[a]"

  test "a dict takes no none, as a key or a value":
    var d = bl"{a: 1}"
    expect AssertionDefect: d[bl"a"] = None
    expect AssertionDefect: d[None] = bl"1"
    check d == bl"{a: 1}"

  test "a set takes no none":
    var s = bl"{a}"
    expect AssertionDefect: s.incl None
    check s == bl"{a}"

  test "a frame is built with no none in it":
    expect AssertionDefect: discard List(@[None])
    expect AssertionDefect: discard Rec(@[bl"a", None])
    expect AssertionDefect: discard Set(@[None])
    expect AssertionDefect: discard Dict(@[(bl"a", None)])
    expect AssertionDefect: discard Dict(@[(None, bl"a")])

  test "a none spliced or spread into a frame is refused":
    let
      x = None
      xs = @[bl"a", None]
    expect AssertionDefect: discard bl"[a $x]"
    expect AssertionDefect: discard bl"{a: $x}"
    expect AssertionDefect: discard bl"(a @xs)"

  test "removing what isn't there does nothing":
    var
      d = bl"{a: 1}"
      s = bl"{a}"
    d.delete bl"b"
    d.delete None
    s.excl bl"b"
    s.excl None
    check d == bl"{a: 1}"
    check s == bl"{a}"

suite "reading from none gives none":
  test "none reads as an empty frame of either protocol":
    check None.len == -1
    check None.high < None.low
    check None[0].isNone
    check None[bl"a"].isNone
    check 0 notin None
    check bl"a" notin None
    check None.find(bl"a") == -1
    check None.findKey(bl"a").isNone
    for k in None.keys:
      fail()

  test "a read through a missing member gives none":
    let v = bl"{a: [1 2]}"
    check v[bl"b"][0].isNone
    check v[bl"a"][5][0].isNone

  test "none can't be written to or removed from":
    var n = None
    expect AssertionDefect: n.add bl"a"
    expect AssertionDefect: n[bl"a"] = bl"b"
    expect AssertionDefect: n.incl bl"a"
    expect AssertionDefect: n.delete 0
    expect AssertionDefect: n.delete bl"a"
    expect AssertionDefect: n.excl bl"a"

suite "an index outside the domain":
  test "reads as nothing, on either side":
    let live = Bound Held(held: bl"[a b]")
    for v in [bl"[a b]", bl"(a b)", live]:
      check v[-1].isNone
      check v[2].isNone
      check -1 notin v
      check 2 notin v

  test "a live indexed frame has no holes inside it":
    let holey = Bound Holey()
    expect AssertionDefect: discard holey[0]
    check holey[1].isNone

  test "can't be written or inserted at":
    var l = bl"[a b]"
    expect AssertionDefect: l[-1] = bl"c"
    expect AssertionDefect: l[2] = bl"c"
    expect AssertionDefect: l.insert(bl"c", -1)
    expect AssertionDefect: l.insert(bl"c", 3)
    l.insert(bl"c", 2)
    check l == bl"[a b c]"

  test "is deleted as nothing":
    var
      l = bl"[a]"
      r = bl"(a)"
    l.delete -1
    l.delete 5
    r.delete 1
    check l == bl"[a]"
    check r == bl"(a)"

suite "each frame answers its own protocol":
  test "a list is asked about indices, not keys":
    let l = bl"[a b]"
    expect AssertionDefect: discard bl"a" in l
    expect AssertionDefect:
      for k in l.keys: discard

  test "a dict or set is asked about keys, not indices":
    expect AssertionDefect: discard bl"{a: 1}".low
    expect AssertionDefect: discard bl"{a}".high

  test "a record can't be emptied":
    var r = bl"(a b)"
    r.delete 0
    check r == bl"(b)"
    expect AssertionDefect: r.delete 0

suite "deleting gives back what was removed":
  test "a list or record gives up the member at an index":
    var l = bl"[a b c]"
    check l.delete(1) == bl"b"
    check l == bl"[a c]"
    var r = bl"(a b)"
    check r.delete(0) == bl"a"
    check r == bl"(b)"

  test "a dict gives up the value under a key, and a set a member":
    var d = bl"{a: 1 b: 2}"
    check d.delete(bl"a") == bl"1"
    check d == bl"{b: 2}"
    var s = bl"{a b}"
    check s.delete(bl"b") == bl"b"
    check s == bl"{a}"

  test "deleting what isn't there gives none":
    var l = bl"[a]"
    check l.delete(3).isNone
    check l.delete(-1).isNone
    var d = bl"{a: 1}"
    check d.delete(bl"b").isNone
    check d.delete(None).isNone
    check l == bl"[a]"
    check d == bl"{a: 1}"

  test "a live frame gives up its members":
    var l = Bound Held(held: bl"[a b]")
    check l.delete(0) == bl"a"
    var d = Bound Held(held: bl"{a: 1}")
    check d.delete(bl"a") == bl"1"
    check Held(d.liveVal).held == bl"{:}"

suite "editing a member in place":
  test "the member is changed where it is":
    var l = bl"[[a] b]"
    l.edit(0, m): m.add bl"c"
    check l == bl"[[a c] b]"
    var d = bl"{a: [1]}"
    d.edit(bl"a", xs): xs.add bl"2"
    check d == bl"{a: [1 2]}"
    var r = bl"(a)"
    r.edit(0, head): head = bl"b"
    check r == bl"(b)"

  test "the body's value passes out, so a give keeps its receipt":
    var l = bl"[[a]]"
    let receipt = l.edit(0, m): m.give bl"b"
    check receipt == null
    var n = bl"[1]"
    let ignored = n.edit(0, m): m.give bl"b"
    check ignored.isNone

  test "edits nest":
    var v = bl"{a: [{b: [1]}]}"
    v.edit(bl"a", xs):
      xs.edit(0, d):
        d.edit(bl"b", ys):
          ys.add bl"2"
    check v == bl"{a: [{b: [1 2]}]}"

  test "a member is out while the body runs":
    var l = bl"[[a] b]"
    l.edit(0, m):
      check l[0].isNone
      check l.len == 2
    var d = bl"{x: [1]}"
    d.edit(bl"x", xs):
      check d[bl"x"].isNone
    var s = bl"{[a] b}"
    s.edit(bl"[a]", m):
      check bl"[a]" notin s

  test "a dict's values change while its keys are walked":
    var d = bl"{a: [1] b: [2]}"
    for k in d.keys:
      d.edit(k, xs): xs.add bl"0"
    check d == bl"{a: [1 0] b: [2 0]}"

  test "a set member is deleted and included again":
    var s = bl"{[1] b}"
    s.edit(bl"[1]", m): m.add bl"2"
    check s == bl"{[1 2] b}"

  test "a set member edited into one the set holds is nothing new":
    var s = bl"{[1] [1 2]}"
    s.edit(bl"[1]", m): m.add bl"2"
    check s == bl"{[1 2]}"

  test "the member goes back when the body leaves early":
    proc early(v: var Value) =
      v.edit(0, m):
        m.add bl"b"
        return
    var l = bl"[[a]]"
    early(l)
    check l == bl"[[a b]]"

  test "a live frame lends a copy and has it back":
    var l = Bound Held(held: bl"[[a] c]")
    l.edit(0, m): m.add bl"b"
    check Held(l.liveVal).held == bl"[[a b] c]"
    var d = Bound Held(held: bl"{x: [1]}")
    d.edit(bl"x", xs): xs.add bl"2"
    check Held(d.liveVal).held == bl"{x: [1 2]}"

  test "nothing outside the domain can be edited":
    var l = bl"[a]"
    expect AssertionDefect: l.edit(1, m): discard
    var d = bl"{a: 1}"
    expect AssertionDefect: d.edit(bl"b", m): discard
    var none = None
    expect AssertionDefect: none.edit(0, m): discard

  test "a member can't be edited to none":
    var l = bl"[a]"
    expect AssertionDefect: l.edit(0, m): m = None

  test "a frame can't change around a member that is out":
    var l = bl"[[a] [b]]"
    expect AssertionDefect:
      l.edit(1, m): l.delete 0
    var d = bl"{a: [1]}"
    expect AssertionDefect:
      d.edit(bl"a", xs): d.delete bl"a"
