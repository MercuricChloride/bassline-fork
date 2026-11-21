# Crypto

Digests and signatures over values. A value's identity is its CE bytes, so anything that can be computed over bytes can be computed over a value and checked by anyone who holds the value. This dialect is how identity is spoken in bassline: a signed value says who said it, and it says so wherever it is carried, however many hands it passes through.

## What is spoken

```
(digest ALGO HASH)               the bytes ALGO makes of a value's CE
(signed VALUE SIGNATURE)         VALUE, signed
(signature SCHEME SIG KEY)       SIG, made by SCHEME over VALUE's CE, checked with KEY
(key SCHEME KEY)                 a public key, spoken on its own
```

A **digest** names a value without carrying it. A reader holding a value can check that it is the one a digest names. `ALGO` is a symbol naming the algorithm, such as `blake2b` (BLAKE2b-256), `sha256` or `keccak256`, and `HASH` is bytes.

A **signed value** carries a value and a signature over the value's CE. A signature holds exactly when `SIG` checks against the CE of `VALUE` under `KEY` by `SCHEME`. That is the whole of what checking it establishes. `SCHEME` is a symbol naming how the signature was made, such as `ed25519` or `eddsa-blake2b`, and `SIG` and `KEY` are bytes.

A **key** spoken on its own carries its scheme, since the same bytes are a different identity under another scheme. That is how a value names someone without a signature of theirs in hand.

Many schemes and algorithms can be spoken side by side, since each value names its own. A reader checks the ones it knows. A scheme it doesn't know is one it can't check, so to that reader the value is unsigned, and the value inside can still be read.

## Identity

A key is a durable identity. A reader that has seen a key before knows the same holder spoke again, and nothing else needs to be agreed for that. What a key is called, by whom, and what it may do are readings a reader makes over the signed values it holds. A signed value stays checkable when it is relayed, kept or handed on, so identity travels with what was said.

How a key is held is the holder's own business. A keypair is never spoken.

## What it offers

In [`nim`](nim), the package `bassline_crypto` over `core/nim` (`import bassline, bassline_crypto`):

- **Checking a signature**, a proc, `holds`. _Needs_ a signed value, `(signed VALUE SIGNATURE)`, in a scheme the reader knows: `ed25519`, the standard one, which any language's Ed25519 checks, or `eddsa-blake2b`, which the jam's keys use. _Gives_ whether SIG checks against VALUE's CE under KEY, read in place without copying what is signed. _Limits:_ it says that key signed that value, and nothing more. A value with a live part doesn't hold, since what is checked is CE. A key of small order holds for nothing, though monocypher's own check would let anyone sign as one.
- **A signed track**, a kind of track, `SignedTrack`. _Gives_ only signed values that hold, so a relay into one keeps what holds of what it relays. _Limits:_ it checks each value as it is offered, a repeat as well.
- **Checking a digest**, procs, `digest` and `verifies`. _Needs_ a value and `(digest ALGO HASH)`, in `blake2b`, `sha256` or `keccak256`. _Gives_ the digest of a value, and whether a digest names one.
- **Signing**, procs, `sign` and `signed`. _Needs_ a keypair. _Gives_ a signature over a value's CE, or the value signed.
- **Keys**, procs, `newKeypair` (a seed drawn from `std/sysrand`) and `keypairFromSeed`, `ed25519` unless asked for another, and `publicKey`, a keypair's or a signature's. A keypair, `(keypair SCHEME SEED KEY)`, is the form a holder keeps a key in on its own machine, and is never spoken.
- **Reading what is spoken**, conversions to host values: `toDigest`, `toPublicKey`, `toSignature`, `toSigned` and `toKeypair`, each refusing what isn't one, and `toNode` back. _Limits:_ a digest or signature in an algorithm or scheme it doesn't know reads, and doesn't verify.

Monocypher 4.0.3 and its optional Ed25519 module are vendored in `nim/vendor` byte for byte as released, and nimcrypto comes from `deps/`. Its bytes agree with `legacy/blnim`'s, which its tests check.

## Implementations

- [`nim`](nim), above.
- `legacy/blnim/src/bl/lib/crypto` is the earlier implementation, which `bl jam serve` and `bl clave` (`legacy/cli`) still run on.

```sh
cd dialects/crypto/nim
atlas install            # once: nimcrypto, into deps/
nim c -r tests/tcrypto.nim
```

The package finds `core/nim` and its dependencies through `nim.cfg`, so run `atlas install` in `core/nim` first.
