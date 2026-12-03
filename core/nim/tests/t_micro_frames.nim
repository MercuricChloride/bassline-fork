import std/unittest
import bassline

type
  Held = ref object of Live
    held: Value

method len(self: Held): int = self.held.len
method get(self: Held, idx: Natural): lent Value = self.held[idx.int]
method add(self: Held, val: sink Value) = self.held.add val
method get(self: Held, key: Value): lent Value = self.held[key]
method contains(self: Held, key: Value): bool = key in self.held
method keys(self: Held): (iterator(): lent Value {.raises: [], gcSafe.}) =
  let held = self
  iterator(): lent Value =
    for k in held.held.keys:
      yield k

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
