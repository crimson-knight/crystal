"""Writes one program per place an annotation can stand and per annotation.
None uses @[Bounds], so this compiler and the base must agree on each: the
exit status, the messages and what the program prints (every annotation read
back through macros, and the JSON). Usage: make_matrix.py OUTPUT_FOLDER"""
import os
import sys

HEAD = 'require "json"\n'
MARK = "annotation Mark\nend\n"
# Reads back every annotation of the instance variables, methods and class.
READ = """  def self.read_back
    {% begin %}
      {% for ann in [JSON::Field, Deprecated, Mark] %}
        puts "type {{ann}} {{@type.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
        {% for var in @type.instance_vars %}
          puts "var {{var.name}} : {{var.type}} {{ann}} {{var.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
        {% end %}
        {% for a_def in @type.methods + @type.class.methods %}
          puts "def {{a_def.name}} {{ann}} {{a_def.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
          {% for arg in a_def.args %}
            puts "arg {{arg.name}} {{ann}} {{arg.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
          {% end %}
        {% end %}
      {% end %}
    {% end %}
  end
"""


def box(body, before="", kind="class Box", use=""):
    return f"""{before}{kind}
  include JSON::Serializable

  property first : Int32 = 1
{body}
  def initialize
  end

{READ}end

box = Box.new
{use}puts box.to_json
Box.read_back
"""


def of_type(text, name):
    return f"""{text}
{{% for ann in [JSON::Field, Deprecated, Mark] %}}
  puts "{{{{ann}}}} {{{{{name}.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}}}"
{{% end %}}
"""


PLACES = {
    # accessors
    "getter-typed": box("  A\n  getter size : Int32 = 2\n"),
    "getter-value": box("  A\n  getter size = 2\n"),
    "getter-block": box("  A\n  getter(size) { 5 }\n", use="puts box.size\n"),
    "getter-typed-block": box("  A\n  getter(size : Int32) { 5 }\n", use="puts box.size\n"),
    "getter-nilable": box("  A\n  getter size : Int32?\n"),
    "getter-question": box("  A\n  getter? open = true\n"),
    "getter-question-block": box("  A\n  getter?(open) { true }\n", use="puts box.open?\n"),
    "getter-unbound-block": box("  A\n  getter size { 5 }\n"),
    "getter-two": box("  A\n  getter size = 2, width = 3\n"),
    "property-typed": box("  A\n  property size : Int32 = 2\n"),
    "property-value": box("  A\n  property size = 2\n"),
    "property-block": box("  A\n  property(size) { 5 }\n", use="puts box.size\n"),
    "property-typed-block": box("  A\n  property(size : Int32) { 5 }\n", use="puts box.size\n"),
    "property-bang": box("  A\n  property! size : Int32\n"),
    "setter-typed": box("  A\n  setter size : Int32 = 2\n"),
    "class-getter": box("  A\n  class_getter size = 2\n", use="puts Box.size\n"),
    "class-getter-block": box("  A\n  class_getter(size) { 5 }\n", use="puts Box.size\n"),
    "class-property": box("  A\n  class_property size : Int32 = 2\n", use="puts Box.size\n"),
    # variables
    "ivar-declared": box("  A\n  @size : Int32 = 2\n"),
    "ivar-declared-nilable": box("  A\n  @size : Int32?\n"),
    "ivar-assigned": box("  A\n  @size = 2\n"),
    "ivar-declared-twice": box("  @size : Int32 = 2\n  A\n  @size : Int32\n"),
    "cvar-assigned": box("  A\n  @@size = 2\n"),
    "cvar-declared": box("  A\n  @@size : Int32 = 2\n"),
    # methods
    "def": box("  A\n  def size : Int32\n    2\n  end\n", use="puts box.size\n"),
    "def-assigns": box("  A\n  def fill\n    @size = 5\n    @width = 6\n  end\n", use="box.fill\n"),
    "def-assigns-deep": box("  A\n  def fill\n    [1].each { @size = 5 }\n    @width = 6 if first == 1\n  end\n", use="box.fill\n"),
    "def-or-assigns": box("  A\n  def size\n    @size ||= 5\n  end\n", use="puts box.size\n"),
    "def-class": box("  A\n  def self.size\n    2\n  end\n", use="puts Box.size\n"),
    "def-private": box("  A\n  private def size\n    @size = 5\n  end\n\n  def go\n    size\n  end\n", use="puts box.go\n"),
    "def-abstract": of_type("abstract class Shape\n  A\n  abstract def size : Int32\nend\n\nclass Dot < Shape\n  def size : Int32\n    0\n  end\nend\n\nputs Dot.new.size", "Shape"),
    "def-parameter": box("  def take(A size : Int32)\n    size\n  end\n", use="puts box.take(3)\n"),
    "def-ivar-parameter": box("  def fill(A @size : Int32)\n  end\n", use="box.fill(3)\n"),
    "def-splat-parameter": box("  def take(A *sizes)\n    sizes\n  end\n", use="puts box.take(3)\n"),
    "def-block-parameter": box("  def take(A &block : Int32 -> Int32)\n    block.call(1)\n  end\n", use="puts box.take { |x| x + 1 }\n"),
    "def-redefined": box("  A\n  def size\n    @size = 1\n  end\n\n  def size\n    @size = 2\n  end\n", use="puts box.size\n"),
    "def-redefined-previous": box("  A\n  def size\n    @size = 1\n  end\n\n  def size\n    previous_def\n  end\n", use="puts box.size\n"),
    "def-top-level": "A\ndef size\n  2\nend\n\nputs size\n",
    "initialize": """class Box
  include JSON::Serializable

  A
  def initialize(@size : Int32, @width : Int32)
  end

""" + READ + "end\n\nputs Box.new(1, 2).to_json\nBox.read_back\n",
    "initialize-assigns": """class Box
  include JSON::Serializable

  A
  def initialize
    @size = 1
    @width = 2
  end

""" + READ + "end\n\nputs Box.new.to_json\nBox.read_back\n",
    # what a macro writes
    "macro-def": box("  make_size\n", before="macro make_size\n  A\n  def size\n    @size = 5\n  end\nend\n\n", use="puts box.size\n"),
    "macro-def-above": box("  A\n  make_size\n", before="macro make_size\n  def size\n    @size = 5\n  end\nend\n\n", use="puts box.size\n"),
    "macro-getter": box("  make_size\n", before="macro make_size\n  A\n  getter(size) { 5 }\nend\n\n", use="puts box.size\n"),
    "macro-ivar": box("  make_size\n", before="macro make_size\n  A\n  @size : Int32 = 5\nend\n\n"),
    "macro-if": box("  {% if true %}\n    A\n    getter size = 5\n  {% end %}\n"),
    "macro-for": box("  {% for name in %w(size width) %}\n    A\n    getter({{name.id}}) { 5 }\n  {% end %}\n", use="puts box.size\n"),
    "macro-expression": box("  A\n  {{ \"getter size = 5\".id }}\n"),
    "macro-empty": box("  A\n  nothing\n  getter size = 5\n", before="macro nothing\nend\n\n"),
    "macro-in-body": "macro mark_it\n  A\n  value = 1\nend\n\ndef go\n  mark_it\n  2\nend\n\nputs go\n",
    "macro-in-block": "macro mark_it\n  A\n  value = 1\nend\n\ndef go\n  [1].each { mark_it }\n  2\nend\n\nputs go\n",
    "macro-name-built": "macro mark_it(name)\n  @[{{name}}]\n  value = 1\nend\n\ndef go\n  mark_it(N)\n  2\nend\n\nputs go\n",
    "macro-name-built-text": "def go\n  {% begin %}\n    @[{{ \"N\".id }}]\n    value = 1\n  {% end %}\n  2\nend\n\nputs go\n",
    "macro-argument": "macro drop(text)\n  3\nend\n\ndef go\n  drop(begin\n    A\n    value = 1\n  end)\nend\n\nputs go\n",
    "macro-uncalled": "macro mark_it\n  A\n  value = 1\nend\n\ndef go\n  mark_it\nend\n\nputs 2\n",
    # types
    "class": box("", kind="A\nclass Box"),
    "class-reopened": box("", before="class Box\nend\n\n", kind="A\nclass Box"),
    "class-generic": of_type("A\nclass Crate(T)\n  A\n  getter size = 1\nend\n\nputs Crate(Int32).new.size", "Crate"),
    "struct": box("  A\n  getter(size) { 5 }\n", kind="A\nstruct Box", use="puts box.size\n"),
    "module": of_type("A\nmodule Shelf\nend", "Shelf"),
    "enum": of_type("A\nenum Side\n  Left\n  Right\nend\n\nputs Side::Right", "Side"),
    "enum-member": of_type("enum Side\n  Left\n  A\n  Right\nend\n\nputs Side::Right", "Side"),
    "enum-method": of_type("enum Side\n  Left\n  Right\n\n  A\n  def other\n    Left\n  end\nend\n\nputs Side::Right.other", "Side"),
    "annotation": of_type("A\nannotation Note\nend", "Note"),
    "alias": of_type("A\nalias Size = Int32\n\nputs Size.new(3)", "Size"),
    "constant": "A\nLIMIT = 3\n\nputs LIMIT\n{% puts LIMIT %}\n",
    "constant-value": "LIMIT = begin\n  A\n  value = 1\n  value\nend\n\nputs LIMIT\n",
    "record": of_type("A\nrecord Point, x : Int32\n\nputs Point.new(1)", "Point"),
    "nested-class": of_type("class Outer\n  A\n  class Inner\n  end\nend", "Outer::Inner"),
    "private-class": "A\nprivate class Hidden\nend\n\nputs Hidden.new.class\n",
    # nothing takes the annotation
    "end-of-class": of_type("class Outer\n  A\nend\n\nclass After\nend", "After"),
    "end-of-module": of_type("module Outer\n  A\nend\n\nmodule After\nend", "After"),
    "end-of-class-then-def": "class Outer\n  A\nend\n\ndef after\n  2\nend\n\nputs after\n",
    "end-of-file": "puts 1\nA\n",
    "above-include": box("  A\n  include Comparable(Box)\n\n  def <=>(other : Box)\n    0\n  end\n"),
    "above-extend": "module Shelf\n  A\n  extend self\n\n  def size\n    2\n  end\nend\n\nputs Shelf.size\n",
    "above-macro": "A\nmacro make\n  1\nend\n\nputs make\n",
    "above-statement": "A\nputs 1\n",
    "above-local": "A\nvalue = 1\nputs value\n",
    "above-statement-in-class": box("  A\n  1 + 1\n  getter size = 5\n"),
    "in-body": "def go\n  A\n  value = 1\n  value\nend\n\nputs go\n",
    "in-body-uncalled": "def go\n  A\n  value = 1\nend\n\nputs 2\n",
    "in-block": "def go\n  [1].each do\n    A\n    value = 1\n  end\n  2\nend\n\nputs go\n",
    "in-top-level-block": "[1].each do\n  A\n  value = 1\nend\nputs 2\n",
    "in-proc": "work = ->(x : Int32) do\n  A\n  y = x\n  y\nend\nputs work.call(2)\n",
    "in-typeof": "value = 1.as(typeof(begin\n  A\n  x = 1\n  x\nend))\nputs value\n",
    "above-typed-local": "A\nvalue : Array(Int32) = [1]\nputs value\n",
    "above-uninitialized": "A\nvalue = uninitialized Int32\nvalue = 1\nputs value\n",
    "above-proc-pointer": "def twice(x : Int32)\n  x * 2\nend\nA\nwork = ->twice(Int32)\nputs work.call(2)\n",
    # names looked up in a namespace
    "namespace-getter": "module Space\n  annotation Mark\n  end\n\n  class Box\n    include JSON::Serializable\n\n    A\n    @size : Int32 = 2\n\n    def initialize\n    end\n\n    def self.names\n      {% for var in @type.instance_vars %}\n        puts \"{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(::Mark).size}} {{var.annotations(JSON::Field).size}}\"\n      {% end %}\n    end\n  end\nend\n\nputs Space::Box.new.to_json\nSpace::Box.names\n",
    "own-annotation-later": "class Box\n  A\n  @size : Int32 = 2\n\n  annotation Mark\n  end\n\n  def self.names\n    {% for var in @type.instance_vars %}\n      puts \"{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(::Mark).size}}\"\n    {% end %}\n  end\nend\n\nBox.new\nBox.names\n",
    "private-module": "private module Hidden\n  annotation Mark\n  end\n\n  class Box\n    A\n    @size : Int32 = 2\n\n    def self.names\n      {% for var in @type.instance_vars %}\n        puts \"{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(::Mark).size}}\"\n      {% end %}\n    end\n  end\nend\n\nHidden::Box.new\nHidden::Box.names\n",
    "module-ivar": "module Sized\n  A\n  @size : Int32 = 2\nend\n\n" + box("  include Sized\n"),
    "module-ivar-assigned": "module Sized\n  A\n  def fill\n    @size = 2\n  end\nend\n\n" + box("  include Sized\n", use="box.fill\n"),
    "generic-ivar": "class Crate(T)\n  A\n  @size : T?\n\n  def names\n    {% for var in @type.instance_vars %}\n      puts \"{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(JSON::Field).size}}\"\n    {% end %}\n  end\nend\n\nCrate(Int32).new.names\n",
    "cvar-thread-local": box("  @[ThreadLocal]\n  A\n  @@size : Int32 = 2\n"),
    "typeof-in-with-block": "class Row\n  def size\n    2\n  end\nend\n\ndef run_with(&)\n  with Row.new yield\nend\n\nrun_with do\n  value = 1.as(typeof(begin\n    A\n    x = size\n    x\n  end))\n  puts value\nend\n",
    # a call that shares a macro's name
    "shared-name-private": "macro mark_it(name)\n  A\n  value = 1\nend\n\nprivate def mark_it(name)\n  name + 1\nend\n\nprivate def go\n  mark_it(1)\nend\n\nputs go\n",
    "shared-name-private-class": "macro mark_it(name)\n  A\n  value = 1\nend\n\nprivate class Row\n  def mark_it(name)\n    name + 1\n  end\n\n  def go\n    mark_it(1)\n  end\nend\n\nputs Row.new.go\n",
    "shared-name-block": "macro mark_it(name)\n  A\n  value = 1\nend\n\nclass Row\n  def mark_it(name)\n    name + 1\n  end\nend\n\ndef run_with(&)\n  with Row.new yield\nend\n\nputs run_with { mark_it(1) }\n",
    "shared-name-alias": "macro mark_it(name)\n  A\n  value = 1\nend\n\nalias Pair = Tuple(Int8, Int8)\n\nstruct Tuple\n  def self.mark_it(name)\n    name + 1\n  end\nend\n\ndef go\n  Pair.mark_it(1)\nend\n\nputs go\n",
    "shared-name-block-typeof": "macro mark_it(name)\n  A\n  value = 1\nend\n\nclass Row\n  def mark_it(name)\n    name + 1\n  end\nend\n\ndef run_with(&)\n  with Row.new yield\nend\n\nrun_with do\n  puts typeof(mark_it(1))\nend\n",
    "macro-name-built-private": "macro mark_it(name = 1)\n  @[{{ \"N\".id }}]\n  value = 1\nend\n\nprivate def mark_it(name)\n  name + 1\nend\n\nprivate def go\n  mark_it(1)\nend\n\nputs go\n",
    # C bindings
    "lib": "A\nlib LibBox\nend\n\nputs 1\n",
    "lib-struct": "lib LibBox\n  A\n  struct Point\n    x : Int32\n  end\nend\n\nputs LibBox::Point.new.x\n",
    "lib-union": "lib LibBox\n  A\n  union Cell\n    x : Int32\n  end\nend\n\nputs LibBox::Cell.new.x\n",
    "lib-type": "lib LibBox\n  A\n  type Handle = Void*\nend\n\nputs LibBox::Handle.class\n",
    "lib-alias": "lib LibBox\n  A\n  alias Size = Int32\nend\n\nputs LibBox::Size.new(1)\n",
    "lib-struct-field": "lib LibBox\n  struct Point\n    A\n    x : Int32\n  end\nend\n\nputs LibBox::Point.new.x\n",
    "lib-variable": "lib LibBox\n  A\n  $environ : UInt8**\nend\n\nputs LibBox.environ.null?\n",
    "lib-enum": "lib LibBox\n  A\n  enum Side\n    Left\n  end\nend\n\nputs LibBox::Side::Left\n",
    "lib-fun": "lib LibBox\n  A\n  fun getpid : Int32\nend\n\nputs LibBox.getpid > 0\n",
    "lib-constant": "lib LibBox\n  A\n  LIMIT = 3\nend\n\nputs LibBox::LIMIT\n",
    "fun": "A\nfun matrix_size : Int32\n  2\nend\n\nputs matrix_size\n",
}
# name: (text above the place, the name alone, where Mark is declared)
ANNOTATIONS = {
    "none": ("", None, "before"),
    "json": ('@[JSON::Field(key: "renamed")]', 'JSON::Field(key: "renamed")', "before"),
    "json-ignore": ("@[JSON::Field(ignore: true)]", "JSON::Field(ignore: true)", "before"),
    "deprecated": ('@[Deprecated("use other")]', 'Deprecated("use other")', "before"),
    "user-before": ("@[Mark(1)]", "Mark(1)", "before"),
    "user-after": ("@[Mark(1)]", "Mark(1)", "after"),
    "unknown": ("@[NoSuchName]", "NoSuchName", "before"),
    "two": ("@[Mark(1)]\n@[JSON::Field(key: \"renamed\")]", None, "before"),
}

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
count = 0
for place, text in PLACES.items():
    for name, (written, bare, where) in ANNOTATIONS.items():
        is_built = place.startswith("macro-name-built")
        if is_built and bare is None:
            continue
        inline = "parameter" in place
        lines = []
        for line in text.split("\n"):
            if is_built and bare is not None:
                line = line.replace("(N)", f"({bare})").replace('"N"', '"' + bare.replace('"', '\\"') + '"')
            elif inline:
                line = line.replace("(A ", f"({written.replace(chr(10), ' ')} " if written else "(")
            elif line.strip() == "A":
                if not written:
                    continue
                pad = line[: len(line) - 1]
                line = "\n".join(pad + part for part in written.split("\n"))
            lines.append(line)
        program = "\n".join(lines)
        program = HEAD + (MARK if where == "before" else "") + "\n" + program + (("\n" + MARK) if where == "after" else "")
        with open(os.path.join(out, f"m_{place}__{name}.cr"), "w") as file:
            file.write(program)
        count += 1
print("matrix places", len(PLACES), "programs", count)
