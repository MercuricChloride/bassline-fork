import bassline
import ./surface

type
  Conn* = ref object of Live
    into*: Track
    requests*: Requests
    address*: Node
    why*: string
    awaiting: SortedTable[Node, Request]

  Served = ref object of Request
    conn: Conn
    wireId: Node

  Sender* = ref object of Monitor
    conn*: Conn

method write*(c: Conn, n: Node) {.base, gcsafe.} =
  discard

method send*(c: Conn) {.base, gcsafe.} =
  discard

method close*(c: Conn) {.base, gcsafe.} =
  discard

method isClosed*(c: Conn): bool {.base, gcsafe.} =
  false

method reified*(c: Conn): Value =
  let address = c.address
  if c.why.len > 0:
    let why = Text(c.why)
    toValue bl"!(connection $address $why)"
  else:
    toValue bl"!(connection $address)"

proc connection*(n: Node): Conn =
  case n
  of Bound(l):
    if l of Conn:
      result = Conn(l)
  of Plain:
    discard

method resolved*(r: Served) =
  # the far end hears its request's response under the id it asked with
  let id = r.wireId
  if r.response.failed:
    let why = Text(r.response.error.msg)
    r.conn.write bl"!(refused $id $why)"
  else:
    var said = r.response.read
    said.reify(true)
    r.conn.write bl"!(response $id $said)"
  r.conn.send

proc resolving(c: Conn, id: Node): Request =
  if id in c.awaiting:
    result = c.awaiting[id]
    c.awaiting.delete id
    if result.finished:
      result = nil

proc receive*(c: Conn, n: sink Node) =
  # a request read is asked on requests, under an id of its own here, and
  # what resolves it is written back. A response, or a refusal, to a request
  # sent on it resolves that request. Everything else goes to into
  matchValue n:
  of "!(request $id $body)":
    let r = Served(id: randomId(), body: body, conn: c, wireId: id)
    if c.requests.isNil:
      r.refuse "nothing on " & $c.address & " takes requests"
    else:
      c.requests.ask r
    return
  of "!(response $id $body)":
    let r = c.resolving(id)
    if not r.isNil:
      r.respond body
      return
  of "!(refused $id $why)":
    let r = c.resolving(id)
    if not r.isNil:
      r.refuse(if why.isKind(bText): why.asValue.vstr else: $why)
      return
  else:
    discard
  if not c.into.isNil:
    c.into.add n

proc readEnded*(c: Conn) =
  # no response comes once reading a connection has ended
  let awaiting = move c.awaiting
  for _, r in awaiting.pairs:
    if not r.finished:
      r.refuse "the connection to " & $c.address & " ended before a response" &
        (if c.why.len > 0: ", " & c.why else: "")

method added*(self: Sender, i: int, entry: Entry) =
  # a request no one has claimed is claimed and sent, and awaits its response
  # on the connection. One under an id that awaits a response there already,
  # or on a closed connection, is left for another to claim
  case entry
  of Present(n):
    let r = n.request
    if r.isNil or r.finished or r.claimed or self.conn.isClosed or r.id in self.conn.awaiting:
      return
    discard r.claim
    self.conn.awaiting[r.id] = r
    self.conn.write n.reified
  of Absent:
    discard

method ended*(self: Sender) =
  self.conn.send
