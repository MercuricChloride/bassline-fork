# Bassline in Nim

This is the Nim implementation of Bassline, and the one the model is worked out in. It needs Nim 2.4.2, and its only dependencies are `bigints` and `petit-parser`, which `atlas install` puts in `deps/`. Import it whole with `import bassline`.

## Modules

- [`micro.nim`](src/bassline/micro.nim) is values. A `Value` is one of the nine kinds with its mark, `None`, which says nothing is known, or a live host object (`Live`), so a live object can stand anywhere a value can. Neither `None` nor a live value carries a mark. A live object says what value it stands for through `reified`. `reify` replaces each live value it reaches through plain ones, leaving the live values inside what those stand for, and `reified` goes all the way. Frames are read and written through protocols, which a live object can speak too, and anything that speaks the give protocol can be given values. Integers are `BNum`, an `int` when it fits and a big integer when it doesn't. Dicts and sets are sorted sequences. The reader reads CE in pieces (`initReader`, `readCE`, `readEach`, `readAll`, `starved`), and `write` writes CE into any `Enc`, a string among them. A live value is refused by the writer, so a value is reified before it crosses an edge. `MaxDepth` and `MaxValueBytes` cap what the reader takes.
- [`text.nim`](src/bassline/text.nim) is the textual syntax: `Value.parse` for one value, `Value.parseMany` for a document, and `$` to print. The parsers it builds from (`basslineValue`, `basslineParser`, `basslineDocument`) take extensions tried before a symbol, for a dialect with words of its own.
- [`micro_macros.nim`](src/bassline/micro_macros.nim) is values written in Nim: `bl`, `blet` and `matchValue`.

## Frames

Each kind of frame is a function over a domain. A list or record covers its indices, `0 ..< len`, with no holes. A dict covers the keys it holds, and a set covers its members, reading each member as itself. `protocols` says how a value is read: a list or record is `Indexed`, a dict or set `Associative`, and all four are `Givable`.

|                      | indexed           | associative             |
| -------------------- | ----------------- | ----------------------- |
| enumerate the domain | `v.low .. v.high` | `v.keys`                |
| walk                 | `for m in v`      | `for k, x in v.entries` |
| test the domain      | `i in v`          | `k in v`                |
| read                 | `v[i]`            | `v[k]`                  |
| find a value         | `v.find(x)`       | `v.findKey(x)`          |
| remove, giving back  | `v.delete(i)`     | `v.delete(k)`           |
| change in place      | `v.edit(i, m): …` | `v.edit(k, m): …`       |

Reading outside the domain gives `None`, and so does reading from `None`, so a read through a missing member, `v[a][0]`, gives `None`. Writing `None` into a frame, or writing to `None`, is a defect. Deleting what isn't in the domain does nothing.

`delete` gives back what it removed, moved rather than copied, and `None` when nothing was there. `edit` changes a member in place: it moves the member out of its place, runs a block on it, and moves it back however the block leaves. The block's last expression is the edit's, so a give keeps its receipt, `let receipt = room.edit(0, said): said.give x`. A list's or record's members and a dict's values are edited in their places, so a dict's values can be edited while its keys are walked. A set member is deleted and included again, and one edited into a member the set holds is nothing new. Editing outside the domain, editing to `None`, or changing a frame around a member that is out is a defect. A live object claims the protocols it speaks with its own `protocols` method and implements their reads. A live indexed frame has no holes either, and is only ever given an index in its domain.

## Giving

Subscripting asks a value about what it already holds. `give` hands it something new, for it to take in for itself, and answers with a receipt: `None` when nothing was taken, `nil` when there is nothing more to say, or anything else as the receiver's own account of what it took and where that left it. The giver needn't understand the receipt, and giving is never a defect. A receiver handles what it doesn't know as part of taking things in, and giving to `None` does nothing.

An unmarked list given is its members, given in turn, and anything else is one thing. A list or record adds what it is given, a set includes it, and a dict is given entries, as a dict, each put over what its key held.

A live object is given the value whole and takes it as it will. Here a reader of builds takes the failures it recognises and lets the rest pass, while a plain list keeps everything said. ([example](examples/give.nim))

```nim
type Failures = ref object of Live
  targets: Value

method protocols(f: Failures): set[ValueProtocol] = {Givable}

method reified(f: Failures): Value = f.targets

method give(f: Failures, val: sink Value): Value =
  matchValue val:
  of "(build $target failed)":
    f.targets.incl target
    bl"(failing $target)"
  else:
    None

var
  room = bl"[]"
  failures = Bound Failures(targets: bl"{}")

for said in [bl"(build 433 failed)", bl"(deploy 12 done)"]:
  room.give said
  failures.give said

doAssert room == bl"[(build 433 failed) (deploy 12 done)]"
doAssert failures.give(bl"(build 434 failed)") == bl"(failing 434)"
doAssert failures.give(bl"(deploy 13 done)").isNone
doAssert failures.reified == bl"{433 434}"
```

A receiver that others want to follow holds the receivers it gives what it took to. A receiver that answers `None` to everything, such as a closed connection, can be dropped by whoever gives to it, as a decision of its own.

## Values in Nim

`bl"…"` reads the textual syntax at compile time and builds the value it spells. `$name` splices a value bound in Nim, `$name!` marks it, and `@names` spreads a sequence of values into the list, record or set it stands in. A name is spelled as in bassline, so `$first-one` is `firstOne`, and `$p.x` is a field. A doubled sigil spells the symbol with one, so `$$x` is the symbol `$x`.

`blet` names values. A set of symbols names each symbol, so `blet "{ping serve-tcp}"` binds `ping` and `serveTcp`, and a dict names each value by its key.

`matchValue` tries `of "PATTERN":` branches in turn, among `elif` and `else`, and runs the first that fits with its holes bound. A list or record fits one of its kind, mark and length, or at least that length when it ends in a rest `&name`, bound as the members after. A dict or set fits one of its mark holding what it names. An atom fits an equal one. `$name!` fits only a marked value, `$_` and `&_` fit anything and bind nothing, and a live value fits only a hole. A pattern followed by `{any-mark}` fits its value whatever the value's mark. A branch naming a Nim value, `of ping:`, fits a subject equal to it.

```nim
matchValue entry:
of "(put $q $a)": echo q, " is answered by ", a
of "(row $head &rest)": echo rest.len, " more"
else: discard
```

`Dict` and `Set` put what they are given in order and keep one of each repeat. The text reader refuses a repeat instead.

## Tests and benchmarks

```sh
nim c -r tests/tcorpus.nim          # the shared corpus, every case head
nim c -r tests/t_micro_macros.nim   # bl, blet, matchValue
nim c -r tests/t_micro_values.nim   # live values, reify, writing
nim c -r tests/t_micro_frames.nim   # protocols, frames read over their domains, taking and editing
nim c -r tests/t_micro_give.nim     # giving to frames and live objects, receipts
nim c -r -d:release bench/codec.nim [FILE.blb]   # round trips checked, then decode, encode and print timed
```

The benchmark runs over generated jam-shaped values, or over any `.blb` it is given.
