# Transport

Requests, and the connections that carry them and other values between programs. A request is something asked that one response resolves. A track of requests is where requests meet what answers them: whoever asks puts a request on it, and a monitor on it that understands the request claims it and responds. The asker can't tell whether what responded is on this track, on a track it was routed to, or at the far end of a connection.

## What is spoken

```
!(request ID BODY)              BODY asked under ID, something to be done
!(response ID BODY)             BODY, the response to the request under ID
!(refused ID WHY)               the request under ID refused, WHY in text
!(connection ADDRESS [WHY])     a connection: where it reaches, and why reading it ended
(tcp HOST PORT)                 a TCP address: HOST a name or address in text, PORT a number
```

A **request** is resolved once, by a **response** or a **refusal**. All three are marked, since each is part of something being done rather than a statement about the world, and a request's BODY usually is too, `!(cat PATH)`. Whoever asks chooses ID, and whoever responds says it again. A request made here is given 16 random bytes as its ID, and an ID can be any value.

Across a connection, an ID means something only between its two ends: a response is matched to a request on the connection the request went out on, and a request read from a connection is asked here under an ID of its own, so two connections using one ID never meet. A response that matches no request awaited is read like anything else.

## What it offers

In [`nim`](nim), the package `bassline_transport` over `core/nim` (`import bassline, bassline_transport`):

- **A request**, a kind of live object, `Request`: its `id`, `body` and `response`, a future of the response's body, failed when it is refused. _Binds_ `!(request ID BODY)`, `NODE.bindRequest`, and `isRequest` checks the form. `newRequest(BODY)` makes one, with a random ID unless given one. `claim` makes whoever calls it first the one to respond, and `respond` or `refuse` resolves it, once. `resolved` is the method a kind of request overrides to hear its own resolution. _Reifies as_ `!(request ID BODY)`. _Limits:_ responding or refusing again refuses.
- **A track of requests**, a kind of track, `Requests`. _Gives_ the requests asked on it to its monitors, and `ask(BODY)` or `ask(REQUEST)` puts one there. A request asked here that nothing claimed by the end of its turn is refused, `nothing here takes BODY`, so what no provider understands is answered at once. `open` walks what is unresolved, and `prune`, the holder's own step, vacates what is resolved. _Limits:_ it keeps only open requests, each ID open once, and refuses a second request asked under an open ID. A request relayed onto it, rather than asked, is never refused by it, but by the track it was asked on.
- **A provider**, any monitor on a track of requests that claims what it understands and responds to it, at once or later. One provider can answer a whole conversation, a file system or a clock, by reading the requests' bodies however it likes, and the providers on a track are tried in the order they joined.
- **A router**, a provider made of others, `Router(routes: [TRACK …])`. _Gives_ each request no one has claimed to each route in turn, as the same request, until something on one claims it, so whatever claims it there responds to the asker. A route is a track of requests with providers of its own, a router among them. _Limits:_ one no route takes is left unclaimed, for a provider after the router to take or to be refused where it was asked. A route that didn't take it still holds it until its holder prunes it.
- **Forwarding**, a proc, `forward(REQUEST, TRACK, BODY)`. _Gives_ BODY asked on TRACK as a request of its own, whose response or refusal resolves REQUEST, for a provider that rewrites what it passes on, as a mount takes `!(fs !(cat PATH))` to the files as `!(cat PATH)`.
- **A connection**, a kind of live object, `Conn`. _Gives_ each request it reads to its `requests` track, asked under an ID of its own, and writes what resolves it back under the ID it was asked with. A response or refusal to a request it sent resolves that request. Everything else it reads goes to its `into` track, what arrives together in one turn. `write` holds a node until `send`. _Reifies as_ `!(connection ADDRESS [WHY])`. _Limits:_ it writes only plain nodes, and responses as what their live nodes stand for. Without a `requests` track it refuses the requests it reads. Once reading it ends (`readEnded`), every request awaiting a response on it fails.
- **Sending requests on a connection**, a provider, `Sender(conn: CONN)`. _Gives_ each request no one has claimed to CONN, claimed, as `!(request ID BODY)`, awaiting its response there, sent once the track's turn ends. _Limits:_ it leaves a request to whatever else takes it when CONN is closed or a request under its ID awaits a response there already.
- **TCP**, `tcp.nim`. A `Listener` is a track of the connections it reads from, each one's slot vacated once reading it ends. A `TcpConn`, its address `(tcp HOST PORT)`, reads CE in pieces, with keepalive probes, and transmits what it holds when it sends. `connect` dials one, `read` reads it and `flush` sends and waits. _Binds_ `!(connection (tcp HOST PORT))`, `NODE.bindConnection`, to a connection dialled there in the background, read once it is made into the tracks its holder has given it by then, what is written to it before then sent once it is. `toConnection` takes the node and gives it bound, and `isConnection` checks the form. _Limits:_ a connection that ended, `!(connection ADDRESS WHY)`, isn't dialled again, and doesn't bind. One that can't be made fails what awaits it, its why saying so. A slow connection's sends queue without bound.

A request read from one connection and sent on another, as a track a connection asks on with a sender to the second, is resolved by the response the second gives, and so responded to on the first.

## Implementations

- [`nim`](nim), above.
- `legacy/blnim/src/bl/lib/server.nim` is the earlier edge for TCP, which `bl jam serve` runs on.

```sh
cd dialects/transport/nim
nim c -r tests/ttransport.nim
```

The package finds `core/nim` and its dependencies through `nim.cfg`, so run `atlas install` in `core/nim` first.
