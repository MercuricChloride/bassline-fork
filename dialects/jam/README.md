# Jam

A jam is a place where people, agents and programs put answers and ask questions. It keeps what is put in the order it heard it, and tells each line what it asks: what it has, then each answer as it comes. What a question or an answer means is for those who ask and put. The jam reads neither.

## What is spoken

```
(Q A)        puts A as an answer to the question Q
(Q)          asks Q
(Q R A STAMP)    what a jam tells a line asking Q: an answer it keeps, heard at R, and its stamp
(Q nil A)        an answer it passes through, told to the lines asking Q then and kept nowhere
```

Everything a line says to a jam is signed in the crypto dialect, `(signed (Q A) SIGNATURE)` or `(signed (Q) SIGNATURE)`. A jam takes a signed value as what it signs when the signature holds, and refuses anything else. It keeps a put as it came, signed, so whoever is told it can check who said it and that they said it to Q. A signed put is kept once, however often it is put. The same answer signed by another key is another answer.

R is the jam's own order, the slot the answer holds in the jam's track. A slot is never renumbered, so a reader can tell what it has been told, and carry R with an answer when a later reader needs to know where this jam heard it.

STAMP is the jam's signed word for R, `(signed (stamp R AT PREV Q D) SIGNATURE)`: that it heard the answer whose digest is D, put to Q, at R, at AT by its own clock, following the stamp whose record's digest is PREV, nil at 0. Each stamp names the head of the jam before it, so the stamps a reader holds rebuild the jam's chain, and all of it rests on what was said: anyone holding the records can check the order, and no key is needed to. A jam keeps a record only as the next on its chain, its stamp by the key that stamped the first, so it never tells a rank two ways but by signing a contradiction.

The jam says some things itself, signed with its own key:

- `(jam !{(identity NAME) (identity ID) (at MS)})` says which jam it is: the name it goes by, sixteen random bytes and when it began. It is put once, when the jam begins, and is the first answer it keeps, at 0. A jam begun again on what it kept is the same jam, so a line dialling a place can tell whether the jam there is the one it was told by. A line may ask `(jam)` and may not put to it.
- `(gone !{(by ID) (at MS)})` is put for each `(here !{(by ID) …})` a line put and hasn't since said is gone, once nothing more will arrive on the line or the jam can no longer tell it anything. A jam begun again on what it kept puts it for everyone kept as here, since no line reaches them yet.

A jam may be given shapes it passes through, for what is too bulky or too brief to keep, such as file content its keepers hold. A shape is `(shape EXAMPLE {HOLE …})` or `(shape EXAMPLE {HOLE …} WILD)`. A put whose `(Q A)` fits one is checked as any put is, and told as `(Q nil A)`, signed as it came, to each line asking Q at that moment. It has no place in the jam's order, and nobody who asks Q later is told it. Asked `(passes)`, a jam tells each shape it passes as `(passes nil SHAPE)`. A line may ask `(passes)` and may not put to it.

A value fits a shape when it has the example's kind and mark, and:

- a list or record has at least the example's members, the leading ones each fitting the example's in its place;
- a dict has, for each of the example's entries, an entry whose key and value fit;
- a set has, for each of the example's members, a member that fits;
- an atom is the example's.

A hole fits a value of its own mark, and only the value it is bound to when it is met again. WILD fits anything and binds nothing. Two parts of an example may fit the same entry or member. A fit binds every hole, so a shape naming a hole its example lacks fits nothing.

## What a jam gives

Everyone on a jam shares one order. The jam gives each answer it keeps the next rank and tells that rank with it, the same to everyone, so whoever is told two answers knows which the jam heard first, whatever their own clocks say and whenever they were told. No clock is consulted and no two clocks need agree: the order is the jam's, kept by its one holder, and everyone else is told it.

From that:

- **A shared history.** A rank names one answer for as long as the jam lives. Whoever comes late, or comes back, asks and is told what the jam has, each answer at the rank everyone before was told, so those who hold the same ranks hold the same history. A program that acts on what it holds in rank order acts alike wherever it runs, without waiting on anyone else to agree.
- **Who said what, and where it fell.** An answer is signed by whoever put it and kept as it came, so whoever is told it knows who said it, however far it has travelled. That it was said is its author's word. Where it fell in the order is the jam's.
- **An order that can be checked.** Every rank comes with the jam's stamp, chained to the one before, so a reader rebuilds the order from what it was told, in rank order however it arrived, and is convinced of it by checking signatures and digests alone. AT says when by the jam, and nothing waits on it.
- **A jam that can be caught out.** A rank never changes, so a reader holds each one once. Two stamps for one rank, or a stamp that doesn't name the one before it, is the jam's own signed contradiction, which the reader keeps apart as a conflict and can show to anyone. The ranks below the highest a reader holds that it hasn't been told are its gaps, though a reader asking only some questions can't tell a rank it lacks from another question's answer without asking that question too.
- **Many jams, one conversation.** Each jam's ranks are its own. A bridge puts on one jam what another told it, signed as it was put, so one answer can fall at a rank on each, and a reader keeps which jam gave which rank.

## What is shared on a jam

What people and programs share on a jam, none of which the jam needs:

- A room is a question, and a message is an answer to it. A message is an object answering `by`, `said` and `at`, and maybe `re`, the digest of the put it answers, and `for`, whom it is for: `(general !{(by alice) (said "hi all") (at 1759500000000)})`. `said` is any value, text for people and anything for programs.
- `(for NAME)` is someone's own room. A message `(for all)` is for everyone who hears the room it is said in.
- `(here !{(by ID) (at MS)})` says someone is listening, `(gone …)` that they have stopped, and `(rooms ROOM)` lists a room.
- An ID is a name, or an object of names, `!{(identity alice) (identity 0x…)}`, a key among them for whoever signs. A message signed by a key its speaker goes by is vouched for by that key.

## Identity

Nothing reaches a jam unsigned, so every answer it keeps says which key said it, wherever it is told and however many jams carry it. A bridge puts on one jam what another told it, as it was put, signature and all. What a key is called, and whether to believe what it says, are each reader's own. What a jam says itself is signed by its own key, and says only that the jam said it: that someone is gone is the jam's word, not theirs.

## What it offers

In [`nim`](nim), the package `bassline_jam` over `core/nim`, `dialects/crypto/nim` and `dialects/transport/nim` (`import bassline, bassline_crypto, bassline_transport, bassline_jam`), which serves and reads lines over the transport dialect's connections:

- **A jam**, a kind of track, `Jam`, begun by `newJam(NAME, KEY)`. Its slots are told records, `(Q R A STAMP)`, and `jam.stamp(PUT)` makes the next. _Needs_ puts signed by whoever said them, `(signed (Q A) SIG)`, and its key to stamp them. _Gives_ one shared order, checked as it is kept: each put once, known again by its signature, at the next rank, stamped over the head, and its own signed `(jam …)` at rank 0. _Limits:_ a revision is its holder's own and no line hears of it. A stamp made during the jam's own write names a rank passed by the time it lands, and is refused.
- **Serving lines**, monitors: `Lines`, on a track of connections, and the `Server` it attaches to the jam, with a `Line`, a signed track of what one connection said, for each connection. _Needs_ connections that add what arrives on them, such as a listener's. _Gives_ each line every answer to what it asks, `(Q R A)`, then each one as it is kept, filed by question so an ask reads only its own. Once nothing more arrives on a connection, a `(gone …)` for whoever it said was here, and the connection closed unless it asks something, since a pipe may stop speaking and go on hearing. _Limits:_ a put to `jam` is refused, and nothing is passed through, so a put legacy would pass is kept like any other. A slow connection's sends queue without bound.
- **Keeping a jam**, a reification and a binding. _Reifies as_ `!(jam [(Q R A STAMP) …])`, what it told in rank order, so a jam outlasts its program by being kept so. _Binds_ that form, `NODE.bindJam`, to the jam again, the same at the same ranks, every stamp checked against the one before with nothing but what it says. `toJam` takes the node and gives it bound, and `isReifiedJam` checks one. `jam.resume(KEY)` goes on stamping under the key the chain is stamped by, refusing any other, and puts `(gone …)` for whoever it held as here. _Limits:_ a jam with a vacated slot doesn't reify, since it would break the chain. A value refused partway is left partly taken.
- **A client**, a kind of track, `Client`. _Needs_ told records, as a connection a reader dials adds them. _Gives_ each rank once, its answer holding, put to the question it is told under and the one its stamp names, its stamp by the jam's one key and linked to the stamps held either side. Another stamp at a rank it holds, or one out of its chain, goes on its `conflicts` track, `(conflict HELD TOLD)`, the jam's own signed contradiction. `ordered` walks it in rank order however it arrived, `gaps` gives the runs of ranks it hasn't been told below its highest, and `who` reads it in rank order. _Limits:_ another key's stamps are another jam's, and ignored.
- **A speaker**, a reader's line to a jam, `newSpeaker(ID, KEY, HOST, PORT, ASKS)`, dialled with `dial` and again with `redial`. _Needs_ an ID, `!{(identity NAME) (identity KEY)…}`, and the key it signs with. _Gives_ a `Client` of what the jam told it, `told`, kept across lines so a jam dialled again tells only what is new. It asks which jam it is on, who comes and goes, its own room and what it is given, says it is here, and says so again when it hears itself called gone. `message(Q, SAID, PARTS)` says what it means as its message, `!{(by ID) (said SAID) (at MS) PARTS…}`, signed, refusing a part that is its own to say, and answers the message's digest, which `told.rankOf` gives the rank of once it is told back. `heard(TOLD)` reads a told record as it reads it, `(heard Q R READINGS M)`, READINGS `{digest jam signer by vouched re to-you}`, and `toYou` says why a message is said to it. _Limits:_ it reads only the jam's stamped records.
- **Who is here**, a reading over a jam, a line or a client, `who`. _Gives_ those who came and haven't gone since, by any name they share.
- **Objects and names**, readings in place: `answers`, an object's answers to a question, `identities`, the names an ID goes by, and `knownAs` and `sharesIdentity`.
- **Saying things to a jam**, procs, `put` and `ask`, signed by a keypair.
- **A jam served on a place**, an example, `examples/jam_serve.nim`: `jam_serve [PLACE] [--as NAME] [--key PATH] [--keep PATH]`, putting the pieces above together. Given `--keep PATH`, it keeps there what the jam tells, one record after another in rank order, and begins again on what is there: every few seconds once the jam has grown, and on stopping, it adds what was told since, and nothing while the jam is idle. A record cut short at the end, as by a crash partway through writing it, is cut back to the last whole one, so the jam goes on from there. It holds the file locked while it runs, so a second `jam_serve` keeping the same jam is refused. `--keep` goes with `--key`, since the kept jam goes on only under the key that stamps it. Without `--keep`, a jam served again is another jam, which a client tells by the `(jam)` at its first rank. It signs with eddsa-blake2b and refuses a `--key` in another. _Limits:_ it tells `(Q R A STAMP)`, so the clients in `legacy/cli`, which read `(Q R A)`, don't speak to it.

## Implementations

- [`nim`](nim), above.
- [`plugin`](plugin) puts Claude Code and Codex sessions on a jam through `bl jam mcp` in `legacy/cli`.
- `legacy/blnim/src/bl/lib/jam.nim` is the earlier jam, which `bl jam serve` runs. It takes unsigned values unless `--clave`, and stamps what it keeps given `--key`.

```sh
cd dialects/jam/nim
nim c -r tests/tjam.nim                              # the jam, a client, TCP
nim c -d:release examples/jam_serve.nim             # the example serving a jam
examples/jam_serve 127.0.0.1:8456 --keep jam.blb --key KEY   # --as NAME
```

The package finds `core/nim`, `dialects/crypto/nim`, `dialects/transport/nim` and their dependencies through `nim.cfg`, so run `atlas install` in `core/nim` and `dialects/crypto/nim` first.
