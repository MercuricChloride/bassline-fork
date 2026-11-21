import std/[sequtils, unittest]
import bassline, bassline_crypto, bassline_transport, bassline_jam

let
  alice = newKeypair()
  bob = newKeypair(EddsaBlake2b)
  jamKey = newKeypair(EddsaBlake2b)

type Recorder = ref object of Conn
  told: seq[Node]
  sends: int
  closed: bool

method write(r: Recorder, n: Node) =
  if not r.closed:
    r.told.add n

method send(r: Recorder) =
  inc r.sends

method close(r: Recorder) =
  r.closed = true

method isClosed(r: Recorder): bool =
  r.closed

proc lines(jam: Jam): Track =
  result = Track()
  result.up Lines(jam: jam)

proc memoryJam(): Jam =
  newJam(bl"jam", jamKey)

proc accept(conns: Track): Recorder =
  result = Recorder()
  conns.add result.toNode

proc says(r: Recorder, n: Node): bool =
  r.into.add(n) == Contribution.Kept

proc quiet(conns: Track, r: Recorder) =
  conns.reviseIt:
    for i in 0 ..< it.len:
      if it[i] == Present(n: r.toNode):
        it.delete(i)

proc told(q: Node, rank: int, a: Node): Node =
  let r = Num(rank)
  bl"($q $r $a)"

proc plain(told: Node): Node =
  # a told record without its stamp
  let (q, r, a) = (told[0], told[1], told[2])
  bl"($q $r $a)"

proc plain(told: seq[Node]): seq[Node] =
  told.mapIt(it.plain)

proc saidIn(told: Node): Node =
  matchValue told:
  of "($_ $_ (signed ($_ $said) $_) $_)": said
  else: Null()

proc keyOf(told: Node): PublicKey =
  matchValue told:
  of "($_ $_ (signed $_ $sig) $_)": sig.toSignature.publicKey
  else: PublicKey()

proc stampedBy(told: Node): PublicKey =
  matchValue told:
  of "($_ $_ $_ (signed $_ $sig))": sig.toSignature.publicKey
  else: PublicKey()

proc by(told: Node): seq[Node] =
  toSeq(told.saidIn.answers(bl"by"))

proc nodes(t: Track): seq[Node] =
  for i in 0 ..< t.len:
    case t[i]
    of Present(n): result.add n
    of Absent: discard

suite "a jam":
  test "what is put is told to whoever asks, what it has and then as it comes":
    let jam = memoryJam()
    let conns = jam.lines
    let (a, b) = (conns.accept, conns.accept)
    let hi = alice.put(bl"general", Text"hi")
    check a.says(hi)
    check b.says(bob.ask(bl"general"))
    check b.told.plain == @[told(bl"general", 1, hi)]       # 0 is the jam's own (jam)
    let anyone = alice.put(bl"general", Text"anyone?")
    check a.says(anyone)
    check a.says(alice.put(bl"random", Text"elsewhere"))
    check b.told.plain == @[told(bl"general", 1, hi), told(bl"general", 2, anyone)]
    check a.told.len == 0

  test "an answer put twice is kept once, and asking twice tells once":
    let jam = memoryJam()
    let line = jam.lines.accept
    let qa = alice.put(bl"q", bl"a")
    check line.says(qa)
    check line.says(qa)
    check line.says(alice.ask(bl"q"))
    check line.says(bob.ask(bl"q"))
    check line.told.plain == @[told(bl"q", 1, qa)]
    check jam.len == 2

  test "the same answer from another key is another answer":
    let jam = memoryJam()
    let line = jam.lines.accept
    check line.says(alice.put(bl"q", bl"a"))
    check line.says(bob.put(bl"q", bl"a"))
    check line.says(alice.ask(bl"q"))
    check line.told.len == 2 and line.told.allIt(it.saidIn == bl"a")

  test "it reads neither questions nor answers, and a line keeps nothing else":
    let jam = memoryJam()
    let line = jam.lines.accept
    let odd = alice.put(bl"{alice bob}", bl"[1 2 {x: y}]")
    check line.says(odd)
    check line.says(alice.ask(bl"{alice bob}"))
    check line.told.plain == @[told(bl"{alice bob}", 1, odd)]
    check not line.says(alice.signed(bl"(a b c)").toNode)    # three, not two
    check not line.says(alice.signed(bl"!(q a)").toNode)     # marked
    check not line.says(alice.signed(bl"hello").toNode)      # not a record

  test "what isn't signed, or whose signature doesn't hold, isn't kept":
    let jam = memoryJam()
    let line = jam.lines.accept
    check not line.says(bl"""(general "unsigned")""")
    check not line.says(bl"(general)")
    var forged = alice.put(bl"general", Text"signed hi")
    forged.asValue[1] = bl"""(general "changed")"""
    check not line.says(forged)
    check line.says(alice.ask(bl"general"))
    check line.told.len == 0 and jam.len == 1

  test "whoever is told an answer can check who said it":
    let jam = memoryJam()
    let line = jam.lines.accept
    check line.says(alice.put(bl"general", Text"signed hi"))
    check line.says(bob.ask(bl"general"))
    let t = line.told[0]
    check t[0] == bl"general" and t[1] == Num(1) and t.saidIn == Text"signed hi"
    check t[2].holds and t.keyOf == alice.publicKey

  test "it says which jam it is, signed: its name, an id of its own and when it began":
    let jam = memoryJam()
    let line = jam.lines.accept
    check line.says(alice.ask(bl"jam"))
    let t = line.told[0]
    check line.told.len == 1 and t[0] == bl"jam" and t[1] == Num(0) and t.keyOf == jamKey.publicKey
    let me = t.saidIn
    check me.knownAs(bl"jam")
    check toSeq(me.identities).filterIt(it.isKind(bBytes) and it.asValue.vstr.len == 16).len == 1
    check toSeq(me.answers(bl"at")).len == 1
    check not line.says(alice.put(bl"jam", Text"another jam"))   # its own to say
    check line.told.len == 1
    let other = newJam(bl"bootstrap", jamKey).lines.accept
    check other.says(alice.ask(bl"jam"))
    check other.told[0].saidIn != me and other.told[0].saidIn.knownAs(bl"bootstrap")

  test "a connection that stops speaking has left: who it said was here is gone, once":
    let jam = memoryJam()
    let conns = jam.lines
    let (watcher, bobs) = (conns.accept, conns.accept)
    check watcher.says(alice.ask(bl"gone"))
    check bobs.says(bob.put(bl"here", bl"!{(by bob) (at 1)}"))
    conns.quiet(bobs)
    check watcher.told.len == 1 and watcher.told[0].by == @[bl"bob"]
    check watcher.told[0].keyOf == jamKey.publicKey
    conns.quiet(bobs)
    check watcher.told.len == 1

  test "one gone quiet is told on while it asks, and closed when it asks nothing":
    let jam = memoryJam()
    let conns = jam.lines
    let (asking, quietOne, speaker) = (conns.accept, conns.accept, conns.accept)
    check asking.says(alice.ask(bl"q"))
    conns.quiet(asking)
    conns.quiet(quietOne)
    check not asking.closed and quietOne.closed
    let a = alice.put(bl"q", bl"a")
    check speaker.says(a)
    check asking.told.plain == @[told(bl"q", 1, a)]
    asking.closed = true                         # it can't be told any more
    check speaker.says(alice.put(bl"q", bl"b"))
    check asking.told.len == 1

  test "who is here: those who came and haven't gone since, by any name they share":
    let jam = memoryJam()
    let line = jam.lines.accept
    let carol = bl"!{(identity carol) (identity 0x0102)}"
    check line.says(bob.put(bl"here", bl"!{(by bob) (at 1)}"))
    check line.says(alice.put(bl"here", bl"!{(by $carol) (at 2)}"))
    check jam.who == @[bl"bob", carol]
    check line.says(alice.put(bl"gone", bl"!{(by 0x0102) (at 3)}"))
    check jam.who == @[bl"bob"]

  test "a jam keeps only what it stamps, each the next on its chain":
    let jam = memoryJam()
    let line = jam.lines.accept
    check line.says(alice.put(bl"q", bl"a"))
    check jam.add(bl"(q a)") == Contribution.Ignored
    check jam.add(alice.put(bl"q", bl"b")) == Contribution.Ignored   # put, not stamped
    let other = memoryJam()                                           # its chain, not this one's
    check other.lines.accept.says(alice.put(bl"q", bl"b"))
    check jam.add(other.nodes[1]) == Contribution.Ignored
    check not line.says(jam.toNode)                                   # live, not said
    check jam.len == 2
    let t = jam.nodes[1]
    check t.stampedBy == jamKey.publicKey and t[3][1][1] == Num(1)

  test "what one turn tells a line goes out in one send":
    let jam = memoryJam()
    let conns = jam.lines
    let (speaker, listener) = (conns.accept, conns.accept)
    for said in ["one", "two", "three"]:
      check speaker.says(alice.put(bl"general", Text(said)))
    check listener.says(bob.ask(bl"general"))
    check listener.told.len == 3 and listener.sends == 1
    check speaker.says(alice.put(bl"general", Text"four"))
    check listener.told.len == 4 and listener.sends == 2

  test "connections held already are taken up when it joins":
    let jam = memoryJam()
    let conns = Track()
    let early = conns.accept
    conns.up Lines(jam: jam)
    check early.says(alice.ask(bl"jam"))
    check early.told.len == 1

  test "a revision of the jam is followed by what it tells whoever asks next":
    let jam = memoryJam()
    let line = jam.lines.accept
    check line.says(alice.put(bl"q", bl"a"))
    jam.reviseIt:
      it.delete(1)
    check line.says(alice.ask(bl"q"))
    check line.told.len == 0

suite "kept and begun again":
  test "a jam reifies to what it told, and is begun again on that with nothing but what it says":
    let jam = memoryJam()
    let line = jam.lines.accept
    let hi = alice.put(bl"general", Text"hi")
    check line.says(bob.put(bl"here", bl"!{(by bob) (at 1)}"))
    check line.says(hi)
    var kept = jam.reified.toNode
    check kept[1].asValue.len == 3
    kept.bindJam                                                      # no key needed
    let again = Jam(kept.asLive)
    check again.nodes == jam.nodes and again.who == @[bl"bob"]
    expect BasslineError:
      again.resume(newKeypair(EddsaBlake2b))                          # another key breaks the chain
    again.resume(jamKey)
    check again.who.len == 0                                          # bob is gone
    let watcher = again.lines.accept
    check watcher.says(alice.ask(bl"general"))
    check watcher.told.plain == @[told(bl"general", 2, hi)]

  test "a kept jam whose chain doesn't hold isn't begun again":
    let jam = memoryJam()
    check jam.lines.accept.says(alice.put(bl"q", bl"a"))
    let (first, second) = (jam.nodes[0], jam.nodes[1])
    let other = memoryJam()
    check other.lines.accept.says(alice.put(bl"q", bl"a"))
    let elsewhere = other.nodes[1]
    var unmarked = bl"(jam [$first])"
    expect BasslineError:
      unmarked.bindJam
    var reordered = bl"!(jam [$second $first])"
    expect BasslineError:
      reordered.bindJam
    var spliced = bl"!(jam [$first $elsewhere])"                       # another jam's rank 1
    expect BasslineError:
      spliced.bindJam
    var kept = bl"!(jam [$first $second])"
    kept.bindJam
    check Jam(kept.asLive).len == 2

  test "a jam with a vacated slot doesn't reify":
    let jam = memoryJam()
    check jam.lines.accept.says(alice.put(bl"q", bl"a"))
    jam.reviseIt:
      it.delete(1)
    expect BasslineError:
      discard jam.reified

suite "a client":
  test "it keeps each rank a jam told once, and only what the jam stamped":
    let jam = memoryJam()
    check jam.lines.accept.says(alice.put(bl"general", Text"hi"))
    let told = jam.nodes[1]
    let client = Client(conflicts: Track())
    check client.add(told) == Contribution.Kept
    check client.add(told) == Contribution.Ignored                    # told again
    var changed = told
    changed.asValue[2] = alice.put(bl"general", Text"changed")        # not what was stamped
    var elsewhere = told
    elsewhere.asValue[0] = bl"random"
    let fresh = Client()
    check fresh.add(changed) == Contribution.Ignored
    check fresh.add(elsewhere) == Contribution.Ignored
    check client.len == 1 and client.conflicts.len == 0

  test "another word for a rank it holds, or a stamp out of its chain, is a conflict kept apart":
    let jam = memoryJam()
    check jam.lines.accept.says(alice.put(bl"q", bl"a"))
    let first = jam.nodes[1]
    let (c, at, prev) = (bob.put(bl"q", bl"c"), Num(1), first[3][1][3])
    let d = c.digest(Blake2bAlgo).toNode
    let word = jamKey.signed(bl"(stamp 1 $at $prev q $d)").toNode      # the jam saying twice
    let twice = bl"(q 1 $c $word)"
    let client = Client(conflicts: Track())
    check client.add(first) == Contribution.Kept
    check client.add(twice) == Contribution.Ignored
    let held = first[3]
    check client.conflicts.nodes == @[bl"(conflict $held $twice)"]
    let unlinked = jamKey.signed(bl"(stamp 2 $at nil q $d)").toNode    # naming no stamp before it
    let broken = bl"(q 2 $c $unlinked)"
    check client.add(broken) == Contribution.Ignored
    check client.conflicts.len == 2 and client.len == 1

  test "another jam's stamps are another jam's":
    let client = Client(conflicts: Track())
    check client.add(memoryJam().nodes[0]) == Contribution.Kept
    check client.add(newJam(bl"other", newKeypair(EddsaBlake2b)).nodes[0]) == Contribution.Ignored
    check client.conflicts.len == 0

  test "it reads what it was told in the jam's order, however it arrived":
    let jam = memoryJam()
    let line = jam.lines.accept
    check line.says(bob.put(bl"here", bl"!{(by bob) (at 1)}"))
    check line.says(bob.put(bl"gone", bl"!{(by bob) (at 2)}"))
    let r = jam.nodes
    let client = Client()
    check client.add(r[2]) == Contribution.Kept                       # gone, told first
    check client.add(r[1]) == Contribution.Kept
    check client.who.len == 0
    var ranks: seq[Node]
    for entry in client.ordered:
      case entry
      of Present(n): ranks.add n[1]
      of Absent: discard
    check ranks == @[Num(1), Num(2)]
    check toSeq(client.gaps) == @[0 .. 0]

suite "over tcp":
  test "a jam served on a port keeps what lines put, and a client keeps what it tells once":
    let jam = memoryJam()
    let listener = newListener("127.0.0.1", Port(0))
    listener.up Lines(jam: jam)
    asyncCheck listener.serve
    let port = listener.port
    let client = Client(conflicts: Track())
    var watchers: seq[TcpConn]
    for _ in 0 ..< 2:                            # dialled again, it is told all again
      let watcher = waitFor connect("127.0.0.1", port)
      watcher.into = client
      asyncCheck watcher.read
      watcher.write alice.ask(bl"general")
      watcher.write alice.ask(bl"gone")
      watcher.send
      watchers.add watcher
      if watchers.len == 1:
        let speaker = waitFor connect("127.0.0.1", port)
        speaker.write bob.put(bl"here", bl"!{(by bob) (at 1)}")
        speaker.write bob.put(bl"general", Text"hi over tcp")
        waitFor speaker.flush
        speaker.close
      for _ in 0 ..< 50:
        poll(10)
    let held = client.nodes
    check held.len == 2 and client.conflicts.len == 0
    check held[0].plain == told(bl"general", 2, bob.put(bl"general", Text"hi over tcp"))
    check held[1][0] == bl"gone" and held[1].by == @[bl"bob"]
    for watcher in watchers:
      watcher.close
    listener.close

  test "a speaker says what it means as its signed message, and reads what it is told":
    let jam = memoryJam()
    let listener = newListener("127.0.0.1", Port(0))
    listener.up Lines(jam: jam)
    asyncCheck listener.serve
    let port = listener.port
    let (aliceId, bobId) = (bl"!{(identity alice)}", bl"!{(identity bob)}")
    let a = newSpeaker(aliceId, alice, "127.0.0.1", port, [bl"general"])
    let b = newSpeaker(bobId, bob, "127.0.0.1", port, [bl"general"])
    waitFor a.dial
    waitFor b.dial
    for _ in 0 ..< 30: poll(10)
    check a.since >= 0 and b.since >= 0                        # each here told back
    let d = a.message(bl"general", Text"for bob", @[bl"(for bob)"])
    for _ in 0 ..< 30: poll(10)
    let rank = b.told.rankOf(d)
    check rank > 0 and a.told.rankOf(d) == rank
    var heardIt: Node
    for entry in b.told.ordered:
      case entry
      of Present(n):
        if n[1] == Num(rank): heardIt = b.heard(n)
      of Absent: discard
    check heardIt[0] == bl"heard" and heardIt[1] == bl"general" and heardIt[2] == Num(rank)
    check toSeq(heardIt[4].answers(bl"said")) == @[Text"for bob"]
    let read = heardIt[3]
    check read[bl"to-you"] == bl"named" and read[bl"jam"] == bl"jam" and read[bl"by"] == bl"alice"
    expect BasslineError:
      discard a.message(bl"general", Text"x", @[bl"(by bob)"])
    a.close
    b.close
    listener.close
