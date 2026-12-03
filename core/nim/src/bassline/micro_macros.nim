import std/[macros, sequtils, strutils]
import petit_parser
import ./[micro, text]

# ================
# Sigils
# ================

type
  SigilKind = enum
    Splice, Spread, Rest

  Sigil = ref object of Live
    kind: SigilKind
    name: string
    mark: bool

const SigilChars: array[SigilKind, char] = ['$', '@', '&']

proc spelling(s: Sigil): string =
  SigilChars[s.kind] & s.name

# TODO: This should be an assert instead of returning nil
proc sigilOf(n: Value): Sigil =
  if n.isLive:
    Sigil(n.liveVal)
  else: nil

proc isSpread(n: Value): bool =
  let s = n.sigilOf
  not s.isNil and s.kind == Spread

proc trailingRest(v: Value): Sigil =
  if v.len > 0:
    let s = v[v.high].sigilOf
    if not s.isNil and s.kind == Rest:
      return s

proc isSigil(v: Value): bool =
  v.kind == bSym and v.strVal.len > 1 and v.strVal[0] in SigilChars

proc readSigil(n: var Value) =
  let (text, mark) = (n.strVal, n.mark)
  if text[1] == text[0]:
    # a doubled sigil spells the symbol with one
    n.strVal = text[1 .. ^1]
  else:
    let kind = SigilKind(SigilChars.find(text[0]))
    n = Bound Sigil(kind: kind, name: text[1 .. ^1], mark: mark)

proc readSigils(v: var Value) =
  case v.kind
  of bSym:
    if v.isSigil:
      v.readSigil
  of bList, bRec:
    for i in v.low .. v.high:
      v.edit(i, m): m.readSigils
  of bDict:
    var read = Dict(mark = v.mark)
    for key, val in v.entries:
      var (k, x) = (key, val)
      k.readSigils
      x.readSigils
      doAssert k notin read or read[k] == x, "dict keys read into one hold different values"
      read[k] = x
    v = read
  of bSet:
    var read = Set(mark = v.mark)
    for each in v:
      var m = each
      m.readSigils
      read.incl m
    v = read
  else: discard

proc nimSpelling(name: string, at: NimNode): string =
  var upper = false
  for c in name:
    if c == '-':
      upper = true
    elif upper:
      result.add c.toUpperAscii
      upper = false
    else:
      result.add c
  if not result.validIdentifier:
    error(name & " has no spelling as a Nim name", at)

proc toNim(s: Sigil, at: NimNode): NimNode =
  s.name.split('.').mapIt(it.nimSpelling(at)).join(".").parseExpr

# ================
# Building
# ================

proc codegen(v: Value, at: NimNode): NimNode

proc codegenMembers(v: Value, at: NimNode): NimNode =
  var spreads = false
  for m in v:
    spreads = spreads or m.isSpread
  if not spreads:
    result = nnkBracket.newTree
    for m in v:
      result.add m.codegen(at)
    return prefix(result, "@")
  let
    members = genSym(nskVar, "members")
    val = bindSym"Value"
  result = newStmtList(quote do:
    var `members`: seq[`val`])
  for m in v:
    if m.isSpread:
      let
        s = m.sigilOf
        (x, each) = (genSym(nskForVar, "x"), s.toNim(at))
        one = if s.mark: newCall(bindSym"!", x) else: x
      result.add quote do:
        for `x` in `each`:
          `members`.add `one`
    else:
      let one = m.codegen(at)
      result.add quote do:
        `members`.add `one`
  result.add members
  result = newBlockStmt(result)

proc codegen(v: Value, at: NimNode): NimNode =
  let mark = newLit(v.mark)
  case v.kind
  of bNone:
    bindSym"None"
  of bNil:
    if v.mark: newCall(bindSym"!", newCall(bindSym"null")) else: newCall(bindSym"null")
  of bNum:
    let n = if v.numVal.isInt: newLit(v.numVal.asInt) else: newLit($v.numVal)
    newCall(bindSym"Num", n, mark)
  of bText:
    newCall(bindSym"Text", newLit(v.strVal), mark)
  of bSym:
    newCall(bindSym"Sym", newLit(v.strVal), mark)
  of bBytes:
    newCall(bindSym"Bytes", newLit(v.strVal), mark)
  of bList:
    newCall(bindSym"List", v.codegenMembers(at), mark)
  of bRec:
    newCall(bindSym"Rec", v.codegenMembers(at), mark)
  of bDict:
    var entries = nnkBracket.newTree
    for key, val in v.entries:
      entries.add nnkTupleConstr.newTree(key.codegen(at), val.codegen(at))
    newCall(bindSym"Dict", prefix(entries, "@"), mark)
  of bSet:
    newCall(bindSym"Set", v.codegenMembers(at), mark)
  of bLive:
    let s = v.sigilOf
    case s.kind
    of Splice:
      if s.mark: newCall(bindSym"!", s.toNim(at)) else: s.toNim(at)
    of Spread:
      error("a spread, " & s.spelling & ", stands only among a list's, record's or set's members", at)
    of Rest:
      error("a rest, " & s.spelling & ", stands only in a pattern", at)

proc placed(n, at: NimNode): NimNode =
  # so a node made by a macro is reported at the line of the macro that made it
  n.copyLineInfo(at)
  for each in n:
    discard each.placed(at)
  n

proc readValue(text: NimNode): Value =
  var read = basslineParser().parse(text.strVal)
  if not read.isSuccess:
    error(read.message, text)
  result = read.take
  result.readSigils

macro bl*(text: string): untyped =
  text.readValue.codegen(text).placed(text)

macro blet*(text: string, exported: static bool = true): untyped =
  result = newStmtList()
  let v = text.readValue
  var named: seq[(Value, Value)]
  case v.kind
  of bDict:
    for key, val in v.entries:
      named.add (key, val)
  of bSet:
    for each in v:
      named.add (each, each)
  else:
    error("blet takes a set of symbols or a dict from symbols to values", text)
  for (key, val) in named:
    if key.kind != bSym:
      error("blet names only by symbols", text)
    let
      spelled = key.strVal.nimSpelling(text)
      name = if exported: postfix(ident(spelled), "*") else: ident(spelled)
      held = genSym(nskLet, spelled)
    result.add newLetStmt(held, val.codegen(text))
    result.add quote do:
      template `name`(): untyped = `held`
  result = result.placed(text)

# ================
# Matching
# ================

proc restFrom(v: Value, start: int): seq[Value] =
  for i in start..<v.len:
    result.add v[i]

type Fitting = object
  pattern: NimNode
  checks: seq[NimNode]
  binds: seq[(string, NimNode)]
  slots: seq[NimNode]

proc bindTo(f: var Fitting, s: Sigil, read: NimNode) =
  if s.name == "_":
    return
  let name = s.name.nimSpelling(f.pattern)
  for (bound, _) in f.binds:
    if bound == name:
      error(s.spelling & " is bound twice", f.pattern)
  f.binds.add (name, read)

proc fit(f: var Fitting, v: Value, at: NimNode, ignoreMark: bool) =
  if v.isLive:
    let s = v.sigilOf
    case s.kind
    of Splice:
      if s.mark:
        f.checks.add newCall(bindSym"isKind", at, newLit(ValueKinds), bindSym"marked")
      f.bindTo(s, at)
    of Spread:
      error(s.spelling & " spreads, and a pattern takes a rest, &" & s.name, f.pattern)
    of Rest:
      error("a rest, " & s.spelling & ", goes last in a list or record", f.pattern)
    return
  let test =
    if ignoreMark: bindSym"anyMark"
    elif v.mark: bindSym"marked"
    else: bindSym"unmarked"
  f.checks.add newCall(bindSym"isKind", at, newLit(v.kind), test)
  case v.kind
  of bNone, bNil, bLive:
    discard
  of bNum:
    let n = if v.numVal.isInt: newLit(v.numVal.asInt) else: newLit($v.numVal)
    f.checks.add newCall(bindSym"==", newDotExpr(at, ident"numVal"), newCall(bindSym"initNum", n))
  of bText, bSym, bBytes:
    f.checks.add newCall(bindSym"==", newDotExpr(at, ident"strVal"), newLit(v.strVal))
  of bList, bRec:
    let
      rest = v.trailingRest
      width = if rest.isNil: v.len else: v.len - 1
      op = if rest.isNil: "==" else: ">="
    f.checks.add infix(newCall(bindSym"len", at), op, newLit(width))
    for i in 0 ..< width:
      f.fit(v[i], newCall(bindSym"[]", at, newLit(i)), false)
    if not rest.isNil:
      if rest.mark:
        error("a rest carries no mark: " & rest.spelling, f.pattern)
      f.bindTo(rest, newCall(bindSym"restFrom", at, newLit(width)))
  of bDict:
    for key, val in v.entries:
      if not key.isReified:
        error("a hole in a dict's key", f.pattern)
      let
        slot = genSym(nskVar, "key")
        found = key.codegen(f.pattern)
      f.slots.add slot
      f.checks.add quote do:
        (`slot` = `found`; `slot` in `at`)
      f.fit(val, newCall(bindSym"[]", at, slot), false)
  of bSet:
    if not v.isReified:
      error("a hole in a set", f.pattern)
    for m in v:
      f.checks.add newCall(bindSym"contains", at, m.codegen(f.pattern))

proc readPattern(pattern: NimNode): (Value, bool) =
  var read = basslineDocument().parse(pattern.strVal)
  if not read.isSuccess:
    error(read.message, pattern)
  var values = read.take
  if values.len notin 1 .. 2:
    error("a pattern, then its options if it has any", pattern)
  result[0] = values[0]
  result[0].readSigils
  if values.len == 2:
    let options = values[1]
    if options.kind != bSet or options.mark:
      error("a pattern's options are a set, as {any-mark}", pattern)
    for o in options:
      if o != Sym("any-mark"):
        error("matchValue has no option but any-mark", pattern)
      result[1] = true

macro matchValue*(subject: untyped, branches: varargs[untyped]): untyped =
  result = newStmtList()
  var subjectSym = subject
  if subject.kind notin {nnkIdent, nnkSym}:
    # a named subject is read where it is, since binding it again can copy it
    subjectSym = genSym(nskLet, "subject")
    result.add newLetStmt(subjectSym, subject)
  let tries = newTree(nnkIfStmt)
  for i, branch in branches:
    case branch.kind
    of nnkElifBranch, nnkElse:
      tries.add branch
    of nnkOfBranch:
      if branch.len != 2:
        error("one pattern a branch", branch)
      let (pattern, body) = (branch[0], branch[1])
      if pattern.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}:
        tries.add newTree(nnkElifBranch, newCall(bindSym"==", subjectSym, pattern), body)
        continue
      var f = Fitting(pattern: pattern)
      let (read, ignoreMark) = pattern.readPattern
      f.fit(read, subjectSym, ignoreMark)
      for slot in f.slots:
        result.add newVarStmt(slot, newCall(bindSym"Value"))
      let bound = newStmtList()
      for (name, read) in f.binds:
        bound.add newLetStmt(ident(name), read)
      bound.add body
      if f.checks.len == 0 and tries.len > 0 and i == branches.len - 1:
        tries.add newTree(nnkElse, bound)
      else:
        let fits =
          if f.checks.len == 0: newLit(true)
          else: f.checks.foldl(infix(a, "and", b))
        tries.add newTree(nnkElifBranch, fits, bound)
    else:
      error("matchValue takes of, elif and else branches", branch)
  result.add tries
