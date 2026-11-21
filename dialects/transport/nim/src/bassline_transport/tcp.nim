import std/[asyncdispatch, asyncnet, nativesockets]
import bassline
import ./connections
export asyncnet

refuseWith BasslineError

const
  RecvChunk = 16 * 1024
  KeepIdle = 30
  KeepInterval = 10
  KeepProbes = 3

var
  TCP_KEEPINTVL {.importc, header: "<netinet/tcp.h>".}: cint
  TCP_KEEPCNT {.importc, header: "<netinet/tcp.h>".}: cint
when defined(macosx):
  var TCP_KEEPIDLE {.importc: "TCP_KEEPALIVE", header: "<netinet/tcp.h>".}: cint
else:
  var TCP_KEEPIDLE {.importc, header: "<netinet/tcp.h>".}: cint

type
  TcpConn* = ref object of Conn
    socket: AsyncSocket
    reader: Reader
    pending: string
    lastWrite: Future[void]
    connected: bool

  Listener* = ref object of Track
    socket: AsyncSocket

proc tcpAddress(host: string, port: Port): Node =
  let (host, port) = (Text(host), Num(port.int))
  bl"(tcp $host $port)"

proc keepAlive(socket: AsyncSocket) =
  # probes an end that went quiet, so one that went away without closing
  # ends the connection within a minute or so. The other end may be gone
  # already, so a socket that won't take the options is left as it is
  try:
    socket.setSockOpt(OptKeepAlive, true)
    let fd = socket.getFd
    fd.setSockOptInt(toInt(IPPROTO_TCP), TCP_KEEPIDLE, KeepIdle)
    fd.setSockOptInt(toInt(IPPROTO_TCP), TCP_KEEPINTVL, KeepInterval)
    fd.setSockOptInt(toInt(IPPROTO_TCP), TCP_KEEPCNT, KeepProbes)
  except OSError:
    discard

method isClosed*(c: TcpConn): bool =
  c.socket.isClosed

method close*(c: TcpConn) =
  if not c.socket.isClosed:
    c.socket.close

proc transmit(c: TcpConn, ce: string) {.async.} =
  try:
    await c.socket.send(ce, flags = {})
  except CatchableError as e:
    if not c.isClosed:
      c.why = "failed: " & e.msg
      c.close

method write*(c: TcpConn, n: Node) =
  # what is written waits to be sent, so the writes of a turn go out as one
  if not c.isClosed:
    n.write(c.pending)

method send*(c: TcpConn) =
  # sends on one connection go out whole and in order, since the dispatcher
  # runs a socket's sends in turn. What is sent before it is connected goes
  # out once it is
  if c.connected and not c.isClosed and c.pending.len > 0:
    c.lastWrite = c.transmit(move c.pending)

proc flush*(c: TcpConn) {.async.} =
  c.send
  if not c.lastWrite.isNil:
    await c.lastWrite

proc receiveAll(c: TcpConn, data: string): string =
  # what a track's hooks raise ends reading, and says why
  for v in c.reader.readEach(data):
    if c.isClosed:
      break
    try:
      c.receive v.toNode
    except CatchableError as e:
      return "failed: " & e.msg

proc read*(c: TcpConn) {.async.} =
  if c.into.isNil and c.requests.isNil:
    c.close
    c.readEnded
    return
  try:
    while not c.isClosed:
      let data = await c.socket.recv(RecvChunk)
      if data.len == 0:
        if c.reader.starved:
          c.why = "truncated"
        return
      # what arrives together is one turn on into
      var failed = ""
      if c.into.isNil:
        failed = c.receiveAll(data)
      else:
        c.into.turn:
          failed = c.receiveAll(data)
      if failed.len > 0:
        c.why = failed
        return
  except BasslineError as e:
    c.why = "malformed: " & e.msg
  except CatchableError as e:
    if not c.isClosed:
      c.why = "failed: " & e.msg
  finally:
    c.readEnded

proc connect*(host: string, port: Port): Future[TcpConn] {.async.} =
  let socket = newAsyncSocket(buffered = false)
  try:
    await socket.connect(host, port)
  except CatchableError:
    socket.close
    raise
  socket.keepAlive
  return TcpConn(socket: socket, address: tcpAddress(host, port), reader: initReader(), connected: true)

proc newListener*(host: string, port: Port): Listener =
  # unbuffered, since asyncnet's buffered recv waits to fill the whole chunk,
  # and the reader buffers for itself
  let socket = newAsyncSocket(buffered = false)
  try:
    socket.setSockOpt(OptReuseAddr, true)
    socket.bindAddr(port, host)
    socket.listen
  except CatchableError:
    socket.close
    raise
  Listener(socket: socket)

proc port*(l: Listener): Port =
  l.socket.getLocalAddr[1]

proc close*(l: Listener) =
  if not l.socket.isClosed:
    l.socket.close
  for i in 0 ..< l.len:
    case l[i]
    of Present(n):
      let c = n.connection
      if not c.isNil:
        c.close
    of Absent:
      discard

proc hold(l: Listener, i: int, c: TcpConn) {.async.} =
  # a listener holds a connection while it reads from it. What its monitors
  # raise is theirs, and doesn't stop the listener
  await c.read
  try:
    l.reviseIt:
      it.delete(i)
  except CatchableError:
    discard

proc serve*(l: Listener) {.async.} =
  while not l.socket.isClosed:
    var accepted: tuple[address: string, client: AsyncSocket]
    try:
      accepted = await l.socket.acceptAddr
    except CatchableError:
      if l.socket.isClosed:
        break
      await sleepAsync(100)
      continue
    if l.socket.isClosed:
      accepted.client.close
      break
    let address =
      try:
        let (host, port) = accepted.client.getPeerAddr
        tcpAddress(host, port)
      except OSError:
        let host = Text(accepted.address)
        bl"(tcp $host)"
    accepted.client.keepAlive
    let c = TcpConn(socket: accepted.client, address: address, reader: initReader(), connected: true)
    try:
      l.add c.toNode
    except CatchableError:
      discard
    asyncCheck l.hold(l.len - 1, c)

proc dial(c: TcpConn, host: string, port: Port) {.async.} =
  try:
    await c.socket.connect(host, port)
  except CatchableError as e:
    if not c.isClosed:
      c.why = "failed: " & e.msg
      c.close
    c.readEnded
    return
  c.socket.keepAlive
  c.connected = true
  c.send
  await c.read

proc isConnection*(n: Node): bool =
  matchValue n:
  of "!(connection (tcp $host $port))":
    host.isKind(bText) and port.isKind(bNum, unmarked) and port.asValue.vnum.isInt and
      port.asValue.vnum.asInt in 1 .. 65535
  else:
    false

proc bindConnection*(n: var Node) =
  # a connection dialled in the background. What is written to it before it
  # is made goes out once it is, and it reads into the tracks its holder has
  # given it by then. One that ended, with why, isn't dialled again
  guard n.isConnection, "not a connection to dial, !(connection (tcp HOST PORT)): " & $n
  matchValue n:
  of "!(connection $address)":
    matchValue address:
    of "(tcp $host $port)":
      let c = TcpConn(socket: newAsyncSocket(buffered = false), address: address, reader: initReader())
      asyncCheck c.dial(host.asValue.vstr, Port(port.asValue.vnum.asInt))
      n = c.toNode
    else:
      discard
  else:
    discard

proc toConnection*(n: sink Node): Node =
  result = n
  result.bindConnection
