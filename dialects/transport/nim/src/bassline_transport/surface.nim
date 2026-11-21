import std/[asyncdispatch, sysrand]
import bassline
export asyncdispatch

refuseWith BasslineError

type
  Request* = ref object of Live
    id*, body*: Node
    fut: Future[Node]
    claimed: bool

  Requests* = ref object of Track
    ids: SortedTable[Node, int]
    asked: seq[Request]

  Forwarded = ref object of Request
    outer: Request

  Router* = ref object of Monitor
    routes*: seq[Requests]

proc randomId*(): Node =
  var id = newString(16)
  guard urandom(id.toOpenArrayByte(0, id.high)), "no randomness for a request's id"
  Bytes(id)

proc newRequest*(body: sink Node, id = randomId()): Request =
  Request(id: id, body: body)

proc response*(r: Request): Future[Node] =
  if r.fut.isNil:
    r.fut = newFuture[Node]("request")
  r.fut

proc finished*(r: Request): bool =
  r.response.finished

proc claimed*(r: Request): bool =
  r.claimed

proc claim*(r: Request): bool =
  # the first to claim a request is the one to respond to it
  if r.claimed or r.finished:
    return false
  r.claimed = true
  true

method resolved*(r: Request) {.base, gcsafe.} =
  discard

proc respond*(r: Request, body: sink Node) =
  guard not r.finished, "a request has one response, and " & $r.id & " has had it"
  r.claimed = true
  r.response.complete(body)
  r.resolved

proc refuse*(r: Request, why: string) =
  guard not r.finished, "a request has one response, and " & $r.id & " has had it"
  r.claimed = true
  r.response.fail newException(BasslineError, why)
  r.resolved

method reified*(r: Request): Value =
  let (id, body) = (r.id, r.body)
  toValue bl"!(request $id $body)"

proc request*(n: Node): Request =
  case n
  of Bound(l):
    if l of Request:
      result = Request(l)
  of Plain:
    discard

proc isRequest*(n: Node): bool =
  matchValue n:
  of "!(request $_ $_)":
    true
  else:
    false

proc bindRequest*(n: var Node) =
  matchValue n:
  of "!(request $id $body)":
    n = newRequest(body, id).toNode
  else:
    refuse "not a request, !(request ID BODY): " & $n

proc holding(t: Requests, id: Node): Request =
  # the open request held under an id, nil for none
  if id in t.ids:
    case t[t.ids[id]]
    of Present(n):
      result = n.request
      if not result.isNil and result.finished:
        result = nil
    of Absent:
      discard

method keeps*(t: Requests, n: Node): bool =
  # an open request, under an id no other open request here has
  let r = n.request
  not r.isNil and not r.finished and t.holding(r.id).isNil

method added*(t: Requests, i: int, entry: Entry) =
  case entry
  of Present(n):
    t.ids[n.request.id] = i
  of Absent:
    discard

method revised*(t: Requests, swaps: openArray[Swap]) =
  for s in swaps:
    case s.entry
    of Present(was):
      let r = was.request
      if not r.isNil and r.id in t.ids and t.ids[r.id] == s.idx:
        t.ids.delete r.id
    of Absent:
      discard
    case t[s.idx]
    of Present(n):
      let r = n.request
      if not r.isNil:
        t.ids[r.id] = s.idx
    of Absent:
      discard

method ended*(t: Requests) =
  # a request asked here that nothing claimed by the end of its turn is
  # refused, since nothing here takes it
  let asked = move t.asked
  for r in asked:
    if not r.claimed and not r.finished:
      r.refuse "nothing here takes " & $r.body

proc ask*(t: Requests, r: Request): Request {.discardable.} =
  # a request asked here is refused if it isn't kept, or nothing claims it by
  # the end of its turn. A request relayed here is only added
  result = r
  let held = t.holding(r.id)
  if held == r:
    return
  t.asked.add r
  if t.add(r.toNode) == Contribution.Ignored and not r.finished:
    r.refuse "a request under " & $r.id & " is open here already"

proc ask*(t: Requests, body: sink Node, id = randomId()): Request {.discardable.} =
  t.ask newRequest(body, id)

iterator open*(t: Requests): Request =
  for i in 0 ..< t.len:
    case t[i]
    of Present(n):
      let r = n.request
      if not r.isNil and not r.finished:
        yield r
    of Absent:
      discard

proc prune*(t: Requests) =
  # the holder's own step: the requests resolved are vacated
  t.reviseIt:
    for i in 0 ..< it.len:
      case it[i]
      of Present(n):
        let r = n.request
        if r.isNil or r.finished:
          it.delete i
      of Absent:
        discard

method resolved*(r: Forwarded) =
  let outer = r.outer
  if outer.finished:
    return
  if r.response.failed:
    outer.refuse r.response.error.msg
  else:
    outer.respond r.response.read

proc forward*(r: Request, into: Requests, body: sink Node): Request {.discardable.} =
  # r claimed, and BODY asked on into, its response r's
  r.claimed = true
  result = Forwarded(id: randomId(), body: body, outer: r)
  into.ask result

method added*(self: Router, i: int, entry: Entry) =
  # an open request no one has claimed is offered to each route in turn, as
  # the same request, until something on one claims it. One nothing claims is
  # left, for another to take or to be refused where it was asked
  case entry
  of Present(n):
    let r = n.request
    if r.isNil or r.finished or r.claimed:
      return
    for route in self.routes:
      route.add n
      if r.claimed or r.finished:
        return
  of Absent:
    discard
