import std/[strutils, unittest]
import bassline, bassline_transport

type
  Pipe = ref object of Conn
    # one end of a connection in memory: what it sends, the other end reads
    peer: Pipe
    held: seq[Node]
    closed: bool

  Files = ref object of Monitor
    # answers !(cat PATH) from what it holds, refusing a path it doesn't
    held: SortedTable[Node, Node]

  Clock = ref object of Monitor
    # answers !(time) with what it is set to
    now: int

  Later = ref object of Monitor
    # claims every request, to be responded to by hand
    claimed: seq[Request]

  Mount = ref object of Monitor
    # forwards !(fs REQUEST) to the files, as REQUEST
    files: Requests

  Answering = ref object of Monitor
    # asks what each connection a listener accepts reads on requests
    requests: Requests

method write(p: Pipe, n: Node) =
  if not p.closed:
    p.held.add n

method send(p: Pipe) =
  let (held, peer) = (move p.held, p.peer)
  if peer.closed:
    return
  if peer.into.isNil:
    for n in held:
      peer.receive n
  else:
    peer.into.turn:
      for n in held:
        peer.receive n

method close(p: Pipe) =
  p.closed = true

method isClosed(p: Pipe): bool =
  p.closed

proc opened(entry: Entry): Request =
  case entry
  of Present(n):
    let r = n.request
    if not r.isNil and not r.finished:
      result = r
  of Absent:
    discard

method added(self: Files, i: int, entry: Entry) =
  let r = entry.opened
  if r.isNil:
    return
  matchValue r.body:
  of "!(cat $path)":
    if r.claim:
      if path in self.held: r.respond self.held[path]
      else: r.refuse "no file " & $path
  else:
    discard

method added(self: Clock, i: int, entry: Entry) =
  let r = entry.opened
  if r.isNil:
    return
  matchValue r.body:
  of "!(time)":
    if r.claim:
      r.respond Num(self.now)
  else:
    discard

method added(self: Later, i: int, entry: Entry) =
  let r = entry.opened
  if not r.isNil and r.claim:
    self.claimed.add r

method added(self: Mount, i: int, entry: Entry) =
  let r = entry.opened
  if r.isNil:
    return
  matchValue r.body:
  of "!(fs $inner)":
    r.forward(self.files, inner)
  else:
    discard

method added(self: Answering, i: int, entry: Entry) =
  case entry
  of Present(n):
    let c = n.connection
    if not c.isNil:
      c.requests = self.requests
  of Absent:
    discard

proc pipe(here, there: Track): (Pipe, Pipe) =
  # here reads what the first end is sent, there what the second is
  let (a, b) = (Pipe(into: here, address: bl"here"), Pipe(into: there, address: bl"there"))
  a.peer = b
  b.peer = a
  (a, b)

proc files(): Requests =
  var held: SortedTable[Node, Node]
  held[bl"a"] = Text("the text of a")
  result = Requests()
  result.up Files(held: held)

proc clock(now: int): Requests =
  result = Requests()
  result.up Clock(now: now)

proc why(r: Request): string =
  r.response.error.msg

proc count(t: Requests): int =
  for _ in t.open:
    inc result

suite "requests":
  test "a request reifies as said":
    check newRequest(bl"!(time)", id = Num(7)).toNode.reified == bl"!(request 7 !(time))"

  test "the form binds to a request":
    var n = bl"!(request 7 !(time))"
    check n.isRequest
    n.bindRequest
    check n.request.id == Num(7)
    check n.request.body == bl"!(time)"
    var other = bl"(request 7 !(time))"
    check not other.isRequest
    expect BasslineError:
      other.bindRequest

  test "requests made here have ids of their own":
    let (a, b) = (newRequest(bl"!(time)"), newRequest(bl"!(time)"))
    check a.id.isKind(bBytes)
    check a.id != b.id

  test "a request asked is responded to by what claims it":
    let r = clock(42).ask(bl"!(time)")
    check r.response.read == Num(42)

  test "a request nothing claims is refused when its turn ends":
    let r = clock(42).ask(bl"!(weather)")
    check r.response.failed
    check r.why.startsWith("nothing here takes")

  test "a request asked in a turn is refused when the turn ends, not before":
    let t = clock(42)
    var r: Request
    t.turn:
      r = t.ask(bl"!(weather)")
      check not r.finished
    check r.response.failed

  test "the first to claim a request is the one to respond":
    let t = clock(1)
    t.up Clock(now: 2)
    check t.ask(bl"!(time)").response.read == Num(1)

  test "a request has one response":
    let later = Later()
    let t = Requests()
    t.up later
    let r = t.ask(bl"!(time)")
    r.respond bl"first"
    expect BasslineError:
      r.respond bl"second"
    expect BasslineError:
      r.refuse "late"
    check r.response.read == bl"first"

  test "a request claimed can be responded to after its turn":
    let later = Later()
    let t = Requests()
    t.up later
    let r = t.ask(bl"!(time)")
    check r.claimed
    check not r.finished
    later.claimed[0].respond Num(3)
    check r.response.read == Num(3)

  test "an id open already is refused":
    let t = Requests()
    t.up Later()
    let (a, b) = (t.ask(bl"!(time)", id = Num(7)), t.ask(bl"!(date)", id = Num(7)))
    check not a.finished
    check b.response.failed
    check t.count == 1

  test "a request asked again where it is open is left as it is":
    let t = Requests()
    t.up Later()
    let r = t.ask(bl"!(time)")
    t.ask r
    check not r.finished
    check t.count == 1

  test "the holder vacates what is resolved, and its ids are free again":
    let later = Later()
    let t = Requests()
    t.up later
    let a = t.ask(bl"!(time)", id = Num(7))
    discard t.ask(bl"!(date)")
    a.respond Num(1)
    check t.count == 1
    t.prune
    check t[0] == Absent()
    check t.count == 1
    check not t.ask(bl"!(time)", id = Num(7)).finished

suite "routing":
  test "a request goes to the first route that takes it":
    let front = Requests()
    front.up Router(routes: @[files(), clock(42)])
    check front.ask(bl"!(cat a)").response.read == Text("the text of a")
    check front.ask(bl"!(time)").response.read == Num(42)
    check front.ask(bl"!(cat b)").why == "no file b"

  test "routes are tried in order":
    let front = Requests()
    front.up Router(routes: @[clock(1), clock(2)])
    check front.ask(bl"!(time)").response.read == Num(1)

  test "a request no route takes is refused where it was asked":
    let front = Requests()
    front.up Router(routes: @[Requests(), files()])
    check front.ask(bl"!(ls)").why.startsWith("nothing here takes")

  test "what no route takes is left for the providers after it":
    let front = Requests()
    front.up Router(routes: @[files()]), Clock(now: 2)
    check front.ask(bl"!(time)").response.read == Num(2)

  test "a router composes, a route of routes":
    let (front, inner) = (Requests(), Requests())
    inner.up Router(routes: @[files(), clock(3)])
    front.up Router(routes: @[inner])
    check front.ask(bl"!(time)").response.read == Num(3)
    check front.ask(bl"!(cat a)").response.read == Text("the text of a")

  test "a forwarded request's response is the response to what it came from":
    let front = Requests()
    front.up Mount(files: files())
    check front.ask(bl"!(fs !(cat a))").response.read == Text("the text of a")
    check front.ask(bl"!(fs !(cat b))").why == "no file b"
    check front.ask(bl"!(fs !(ls))").why.startsWith("nothing here takes")

suite "connections":
  test "a request sent is resolved by the response it is sent back":
    let asks = Requests()
    let (here, there) = pipe(Track(), Track())
    there.requests = files()
    asks.up Sender(conn: here)
    check asks.ask(bl"!(cat a)").response.read == Text("the text of a")
    check asks.ask(bl"!(cat b)").why == "no file b"

  test "a request read is responded to under the id it was asked with":
    let near = Track()
    let (here, there) = pipe(near, Track())
    there.requests = files()
    here.write bl"!(request 7 !(cat a))"
    here.write bl"!(request 8 !(weather))"
    here.send
    check near[0] == Present(n: bl"""!(response 7 "the text of a")""")
    check near[1] == Present(n: bl"""!(refused 8 "nothing here takes !(weather)")""")

  test "a connection that takes no requests refuses them":
    let near = Track()
    let (here, _) = pipe(near, Track())
    here.write bl"!(request 7 !(time))"
    here.send
    check near[0] == Present(n: bl"""!(refused 7 "nothing on there takes requests")""")

  test "a connection reifies as where it reaches, and why reading it ended":
    check Pipe(address: bl"here").toNode.reified == bl"!(connection here)"
    check Pipe(address: bl"here", why: "closed").toNode.reified == bl"""!(connection here "closed")"""

  test "a response to no request awaited is read as said":
    let near = Track()
    let (_, there) = pipe(near, Track())
    there.write bl"!(response 7 late)"
    there.send
    check near[0] == Present(n: bl"!(response 7 late)")

  test "requests from two connections under one id don't meet":
    let later = Later()
    let shared = Requests()
    shared.up later
    let (one, two) = (Track(), Track())
    let (a, b) = (pipe(one, Track()), pipe(two, Track()))
    a[1].requests = shared
    b[1].requests = shared
    a[0].write bl"!(request 7 !(time))"
    a[0].send
    b[0].write bl"!(request 7 !(time))"
    b[0].send
    check shared.count == 2
    later.claimed[0].respond Num(1)
    later.claimed[1].respond Num(2)
    check one[0] == Present(n: bl"!(response 7 1)")
    check two[0] == Present(n: bl"!(response 7 2)")

  test "what awaits a response fails once reading ends":
    let asks = Requests()
    let (here, there) = pipe(Track(), Track())
    there.requests = Requests()
    there.requests.up Later()
    asks.up Sender(conn: here)
    let r = asks.ask(bl"!(time)")
    check not r.finished
    here.readEnded
    check r.why.startsWith("the connection to here ended")

  test "a request a closed connection can't carry is left to whatever else takes it":
    let asks = Requests()
    let (here, _) = pipe(Track(), Track())
    here.close
    asks.up Sender(conn: here)
    check asks.ask(bl"!(time)").why.startsWith("nothing here takes")
    asks.up Clock(now: 5)
    check asks.ask(bl"!(time)").response.read == Num(5)

  test "a request relayed onto another connection is responded to where it came from":
    let (asks, middle) = (Requests(), Requests())
    let (here, there) = pipe(Track(), Track())
    let (onward, far) = pipe(Track(), Track())
    there.requests = middle
    far.requests = files()
    middle.up Sender(conn: onward)
    asks.up Sender(conn: here)
    check asks.ask(bl"!(cat a)").response.read == Text("the text of a")

suite "over tcp":
  test "a request sent is resolved by its response":
    let listener = newListener("127.0.0.1", Port(0))
    listener.up Answering(requests: files())
    asyncCheck listener.serve
    let c = waitFor connect("127.0.0.1", listener.port)
    c.into = Track()
    asyncCheck c.read
    let asks = Requests()
    asks.up Sender(conn: c)
    let r = asks.ask(bl"!(cat a)")
    check waitFor r.response.withTimeout(2000)
    check r.response.read == Text("the text of a")
    c.close
    listener.close

  test "what awaits a response fails when the far end goes":
    let listener = newListener("127.0.0.1", Port(0))
    asyncCheck listener.serve
    let c = waitFor connect("127.0.0.1", listener.port)
    c.into = Track()
    asyncCheck c.read
    let asks = Requests()
    asks.up Sender(conn: c)
    let r = asks.ask(bl"!(cat a)")
    listener.close
    expect BasslineError:
      discard waitFor r.response

  test "the form binds to a connection dialled there":
    let listener = newListener("127.0.0.1", Port(0))
    listener.up Answering(requests: files())
    asyncCheck listener.serve
    let (host, port) = (Text("127.0.0.1"), Num(listener.port.int))
    var n = bl"!(connection (tcp $host $port))"
    check n.isConnection
    n.bindConnection
    let c = n.connection
    c.into = Track()
    let asks = Requests()
    asks.up Sender(conn: c)
    let r = asks.ask(bl"!(cat a)")
    check waitFor r.response.withTimeout(2000)
    check r.response.read == Text("the text of a")
    c.close
    listener.close

  test "a connection bound to where nothing listens fails what awaits it":
    let listener = newListener("127.0.0.1", Port(0))
    let (host, port) = (Text("127.0.0.1"), Num(listener.port.int))
    listener.close
    let c = bl"!(connection (tcp $host $port))".toConnection.connection
    c.into = Track()
    let asks = Requests()
    asks.up Sender(conn: c)
    let r = asks.ask(bl"!(cat a)")
    expect BasslineError:
      discard waitFor r.response
    check c.why.startsWith("failed")

  test "a connection that ended doesn't bind, nor one without a tcp address":
    for form in [bl"""!(connection (tcp "127.0.0.1" 1) "closed")""", bl"""(connection (tcp "127.0.0.1" 1))""",
                 bl"""!(connection "127.0.0.1:1")""", bl"!(connection (tcp localhost 80))",
                 bl"""!(connection (tcp "127.0.0.1" 0))""", bl"""!(connection (tcp "127.0.0.1" 65536))"""]:
      check not form.isConnection
      var n = form
      expect BasslineError:
        n.bindConnection
