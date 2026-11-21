import std/sequtils
import bassline, bassline_crypto

proc isObject*(n: Node): bool =
  n.isKind(bSet, marked)

iterator answers*(obj, q: Node): lent Node =
  if obj.isObject:
    for each in obj.asValue.vset:
      matchValue each:
      of "($h $_)":
        if h == q:
          yield each[1]
      else:
        discard

iterator identities*(id: Node): lent Node =
  if id.isObject:
    for each in id.asValue.vset:
      matchValue each:
      of "(identity $_)":
        yield each[1]
      else:
        discard
  else:
    yield id

proc firstName*(id: Node): Node =
  # an ID's first name that is a symbol or text, or the ID itself
  for name in id.identities:
    if name.isKind({bSym, bText}):
      return name
  id

proc knownAs*(id, name: Node): bool =
  for each in id.identities:
    if each == name:
      return true

proc sharesIdentity*(a, b: Node): bool =
  for name in a.identities:
    if b.knownAs(name):
      return true

proc put*(kp: Keypair, q, a: sink Node): Node =
  kp.signed(bl"($q $a)").toNode

proc ask*(kp: Keypair, q: sink Node): Node =
  kp.signed(bl"($q)").toNode

proc update*(here: var seq[Node], said: Node) =
  # who is here after what was said, a put or a record a jam told: those who
  # came and haven't gone since, by any name they share
  template saw(a: Node, came: bool) =
    for id in a.answers(bl"by"):
      here.keepItIf(not it.sharesIdentity(id))
      if came:
        here.add id
  matchValue said:
  of "(signed (here $a) $_)": saw(a, true)
  of "(signed (gone $a) $_)": saw(a, false)
  of "($_ $_ (signed (here $a) $_) $_)": saw(a, true)
  of "($_ $_ (signed (gone $a) $_) $_)": saw(a, false)
  else: discard

proc who*(t: Track): seq[Node] =
  for i in 0 ..< t.len:
    case t[i]
    of Present(n):
      result.update(n)
    of Absent:
      discard
