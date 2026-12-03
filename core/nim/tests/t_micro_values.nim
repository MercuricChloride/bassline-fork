import std/[os, sequtils, unittest]
import bassline

type
  File = ref object of Live
    path: string

  Folder = ref object of Live
    files: seq[File]

  Blank = ref object of Live

method reified(self: File): Value =
  let path = Text(self.path)
  bl"!(file $path)"

method reified(self: Blank): Value =
  None

method reified(self: Folder): Value =
  let files = self.files.mapIt(Bound it)
  bl"!(folder @files)"

let
  a = File(path: getTempDir() / "t_micro_values_a.txt")
  b = File(path: getTempDir() / "t_micro_values_b.txt")

for f in [a, b]:
  f.path.writeFile("")

suite "live values":
  test "a live value sorts after every plain one and equals only itself":
    let
      plain = Num(0)
      live = Bound Live()
      other = Bound Live()
    check plain < live
    check plain != live
    check live == live
    check live != other

  test "a live member is the host object it was made from":
    let held = List(@[Bound a, Bound b])
    check not held.isReified
    check File(held[0].liveVal) == a
    File(held[0].liveVal).path.writeFile("hello")
    check a.path.readFile == "hello"

  test "reified reads every live member as its value":
    let held = Set(@[Bound a, Bound b])
    check held.reified == Set(@[a.reified, b.reified])
    check held.reified.isReified

  test "reify goes one level unless it goes deep":
    let folder = Bound Folder(files: @[a, b])
    var once = folder
    once.reify
    check not once.isReified
    check once[1] == Bound a
    var deep = folder
    deep.reify(deep = true)
    check deep.isReified
    check deep == folder.reified

  test "a set or dict is sorted again once its live members are reified":
    var s = Set(@[Bound a, bl"{}"])
    check s.reify
    check s == Set(@[a.reified, bl"{}"])
    var d = Dict(@[(Bound a, bl"1"), (bl"{}", bl"2")])
    check d.reify
    check d == Dict(@[(a.reified, bl"1"), (bl"{}", bl"2")])

  test "set members reified into one are nothing new":
    var s = Set(@[Bound a, Bound File(path: a.path)])
    check s.reify
    check s == Set(@[a.reified])

  test "dict keys reified into one must hold the same value":
    let twin = File(path: a.path)
    var same = Dict(@[(Bound a, bl"1"), (Bound twin, bl"1")])
    check same.reify
    check same == Dict(@[(a.reified, bl"1")])
    var differ = Dict(@[(Bound a, bl"1"), (Bound twin, bl"2")])
    expect AssertionDefect: differ.reify

  test "a plain set or dict reifies as itself":
    var
      s = bl"{a [b]}"
      d = bl"{a: [b]}"
    check not s.reify
    check not d.reify
    check s == bl"{a [b]}"
    check d == bl"{a: [b]}"

  test "a value prints as what it stands for, all the way down":
    let folder = Bound Folder(files: @[a, b])
    check $folder == $folder.reified
    check Value.parse($folder) == folder.reified

  test "a value reads back from what it prints":
    for v in [bl"{a: 1 b: 2 c: 3}", bl"{}", bl"!{a: [1 2] b: {c d}}", bl"(x [a b] {c} {d: e})"]:
      check Value.parse($v) == v

  test "a value is written once it is reified, and reads back the same":
    let folder = Bound Folder(files: @[a, b])
    var refused: string
    expect AssertionDefect:
      folder.write(refused)
    var bytes: string
    folder.reified.write(bytes)
    var reader = initReader()
    check reader.readOne(bytes) == folder.reified

  test "a live value that doesn't say what it stands for can't be reified":
    expect AssertionDefect: discard (Bound Live()).reified

  test "a live value can't stand for none":
    expect AssertionDefect: discard List(@[Bound Blank()]).reified

  test "cannot mark none":
    var n = None
    check not n.mark
    n.mark = true
    check not n.mark
    check not mark !n

  test "cannot mark Live":
    var folder = Bound Folder(files: @[a, b])
    check not folder.mark
    folder.mark = true
    check not folder.mark
    check not mark !folder

for f in [a, b]:
  f.path.removeFile
