import std/[os, parseopt, posix, strutils, times]
import bassline, bassline_crypto, bassline_transport, bassline_jam

const usage = """
jam_serve [PLACE] [--as NAME] [--key PATH] [--keep PATH]

Serves a jam at PLACE, HOST:PORT (default 0.0.0.0:8456), taking only signed
values whose signatures hold. (Q A) puts A as an answer to Q, (Q) asks Q,
and the jam tells each line asking Q the record (Q R A) for every answer,
what it has and then each as it comes, R the order it heard it in.

--as NAME      the name it goes by (default jam)
--key PATH     sign what the jam says itself with the keypair kept in PATH.
               Without it, a key is drawn for this run
--keep PATH    begin again on the jam kept in PATH, what it told in rank
               order, and add what it tells after, every few seconds once
               it has grown and on stopping. It goes with --key, the key
               the kept jam is stamped by. Without it, nothing is kept past
               this run
"""

proc fail(why: string) {.noreturn.} =
  stderr.writeLine "jam_serve: " & why
  quit 1

var
  stopping: bool
  LOCK_EX {.importc, header: "<sys/file.h>".}: cint
  LOCK_NB {.importc, header: "<sys/file.h>".}: cint

proc flock(fd, operation: cint): cint {.importc, header: "<sys/file.h>".}

proc hold(path: string) =
  # kept only ever by adding to it, so the file is the one locked for as long
  # as this runs, and a second jam_serve keeping it is refused
  let fd = posix.open(path.cstring, O_RDWR or O_CREAT, S_IRUSR or S_IWUSR or S_IRGRP or S_IROTH)
  if fd < 0:
    fail "can't keep the jam in " & path & ": " & $strerror(errno)
  if flock(fd, LOCK_EX or LOCK_NB) != 0:
    let err = errno
    discard posix.close(fd)
    if err == EWOULDBLOCK:
      fail "the jam kept in " & path & " is being served already"
    fail "can't lock " & path & ": " & $strerror(err)

proc kept(path: string): Node =
  # what a jam told, one record after another in rank order, as the jam it
  # reifies to. A record cut short at the end, as by a stop partway through
  # writing it, is cut from the file, so what is written next starts clean
  let bytes = readFile(path)
  var
    reader = initReader()
    pos, whole = 0
    told: seq[Node]
  while reader.readCE(bytes, pos):
    told.add toNode(move reader.value)
    whole = pos
  if whole < bytes.len:
    writeFile(path, bytes[0 ..< whole])
  let list = List(told)
  bl"!(jam $list)"

proc save(jam: Jam, keep: string, saved: int) {.gcsafe.} =
  # what the jam told since it was last kept, written after what is
  var ce: string
  for i in saved ..< jam.len:
    case jam[i]
    of Present(n): n.write(ce)
    of Absent: discard
  let f = open(keep, fmAppend)
  defer: f.close
  f.write ce

proc stop(sig: cint) {.noconv.} =
  stopping = true

proc main() =
  var
    place = "0.0.0.0:8456"
    name = "jam"
    keyPath, keep = ""
  for kind, key, val in getopt(shortNoVal = {'h'}, longNoVal = @["help"]):
    case kind
    of cmdArgument:
      place = key
    of cmdLongOption, cmdShortOption:
      case key
      of "as": name = val
      of "key": keyPath = val
      of "keep": keep = val
      of "h", "help":
        stdout.write usage
        quit 0
      else: fail "no option " & key & "\n" & usage
    of cmdEnd:
      discard
  let at = place.rfind(':')
  if at < 0:
    fail "a place is HOST:PORT, not " & place
  let
    host = if at == 0: "0.0.0.0" else: place[0 ..< at]
    port =
      try: Port(parseInt(place[at + 1 .. ^1]))
      except ValueError: fail "a place is HOST:PORT, not " & place
  if keep.len > 0 and keyPath.len == 0:
    # keeping needs no key, but going on stamping a kept jam needs the one
    # that stamped it, and a key drawn for this run is gone after it
    fail "--keep goes with --key, so the jam kept can go on under the key that stamps it"
  let key =
    if keyPath.len > 0:
      let kp =
        try:
          var r = initReader()
          r.readOne(readFile(keyPath)).toNode.toKeypair
        except CatchableError as e: fail "no keypair in " & keyPath & ": " & e.msg
      if kp.scheme != EddsaBlake2b:
        fail "the jam's clients read only eddsa-blake2b, and " & keyPath & " is " & kp.scheme
      kp
    else:
      # the jam's own clients read eddsa-blake2b alone
      newKeypair(EddsaBlake2b)
  var saved = 0
  if keep.len > 0:
    hold(keep)
  let jam =
    try:
      if keep.len > 0 and getFileSize(keep) > 0:
        var told = kept(keep)
        told.bindJam
        let jam = Jam(told.asLive)
        saved = jam.len
        jam.resume(key)
        jam
      else:
        newJam(Sym(name), key)
    except CatchableError as e: fail "can't begin the jam kept in " & keep & ": " & e.msg
  if keep.len > 0:
    try: jam.save(keep, saved)
    except CatchableError as e: fail "can't keep the jam in " & keep & ": " & e.msg
    var savedAt = epochTime()
    saved = jam.len
    signal(SIGINT, stop)
    signal(SIGTERM, stop)
    addTimer(200, false, proc(fd: AsyncFD): bool {.gcsafe.} =
      if stopping or (jam.len != saved and epochTime() - savedAt >= 5):
        try:
          jam.save(keep, saved)
          (saved, savedAt) = (jam.len, epochTime())
        except CatchableError as e:
          stderr.writeLine "can't keep the jam in " & keep & ": " & e.msg
      if stopping:
        quit 0)
  let listener =
    try: newListener(host, port)
    except CatchableError as e: fail "can't listen on " & place & ": " & e.msg
  listener.up(Printer(to: stderr), Lines(jam: jam))
  stderr.writeLine "listening on " & host & ":" & $listener.port.int & ", as " & name &
    (if keep.len > 0: ", keeping it in " & keep else: ", keeping nothing past this run")
  waitFor listener.serve

main()
