require "../../spec_helper"

# A kept program, and the node of its main file with the typed code of one
# required file, *neighbor*, in it.
private def kept_program(code : String, neighbor : String) : {Crystal::Program, Crystal::Expressions}
  program = semantic(code).program
  main_node = Crystal::Expressions.new([Crystal::FileNode.new(Crystal::Nop.new, neighbor)] of Crystal::ASTNode)
  {program, main_node}
end

# The code of the kept program a new file joins. The specs have no prelude, so
# it brings its own `getter`.
private NEIGHBOR_CODE = <<-CRYSTAL
  class Object
    macro getter(declaration)
      @{{ declaration }}

      def {{ declaration.var }} : {{ declaration.type }}
        @{{ declaration.var }}
      end
    end
  end

  class Kept
  end

  CRYSTAL

# Declares a new file holding *text* in a kept program, and returns the names
# of the types it declared.
private def declare_new_file(text : String) : Array(String)
  with_tempfile("kept.cr", "added.cr") do |neighbor, filename|
    File.write(filename, text)
    program, main_node = kept_program(NEIGHBOR_CODE, neighbor)
    new_file = Crystal::InferReuse::NewFile.parse(program, filename)
    new_file.declare(program, main_node, [neighbor, filename]).map(&.to_s)
  end
end

# The code of the kept program whose top-level code is edited. The text of
# `skipped` writes Bounds in a branch that never expands.
private KEPT_CODE = <<-CRYSTAL
  def kept_call : Int32
    1
  end

  def run_it(&)
    yield
  end

  def leave_it(&) : Int32
    1
  end

  macro skipped
    {% if false %}
      @[Bounds(x: 1..2)]
    {% end %}
    y = 1
  end
  CRYSTAL

# Types *text* as the new top-level code of a kept program's file, and
# returns the node that took the old file's place.
private def retype_top_level(text : String) : Crystal::ASTNode
  program, main_node = kept_program(KEPT_CODE, "routes.cr")
  Crystal::InferReuse::TopLevelEdit.new("routes.cr", text).retype(program, main_node)
  main_node.expressions.first
end

describe Crystal::InferReuse::NewFile do
  describe "#declare" do
    it "declares the types of a new file in the kept program" do
      declare_new_file("class Added\n  def read : Int32\n    1\n  end\nend\n").should eq(["Added"])
    end

    context "at the boundary" do
      it "takes a method whose body holds a declared annotation" do
        declare_new_file("class Added\n  def read : Int32\n    @[Deprecated]\n    value = 1\n    value\n  end\nend\n").should eq(["Added"])
      end

      it "takes a declared annotation in the value of an accessor" do
        declare_new_file("class Added\n  getter count : Int32 = begin\n    @[Deprecated]\n    1\n  end\nend\n").should eq(["Added"])
      end
    end

    context "just past the boundary" do
      it "accepts Bounds inside a method body nothing calls, as a fresh build does" do
        body = "class Added\n  def read : Int32\n    @[Bounds(x: 1..2)]\n    value = 1\n    value\n  end\nend\n"
        declare_new_file(body).should eq(["Added"])
        semantic(body)
      end

      it "refuses Bounds in the value of an accessor, as a fresh build does" do
        {"@[Bounds(x: 1..2)]\n1", "1\n@[Bounds(x: 1..2)]"}.each do |value|
          text = "class Added\n  getter count : Int32 = begin\n#{value}\nend\nend\n"
          expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { declare_new_file(text) }
          expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { semantic("#{NEIGHBOR_CODE}\n#{text}") }
        end
      end

      it "leaves a new file with a bounded method to a fresh type check, which reads its declaration" do
        expect_raises(Crystal::InferReuse::Refusal, "holds a Annotation in the body of Added") do
          declare_new_file("class Added\n  @[Bounds(x: 2..1)]\n  def read(x : Int32) : Int32\n    x\n  end\nend\n")
        end
      end
    end
  end
end

describe Crystal::InferReuse::TopLevelEdit do
  describe "#retype" do
    it "types the new text and puts it in the place of the old file" do
      retype_top_level("kept_call\n").as(Crystal::FileNode).filename.should eq("routes.cr")
    end

    context "at the boundary" do
      it "takes a declared annotation left at the end of the text" do
        retype_top_level("kept_call\n@[Deprecated]\n").should be_a(Crystal::FileNode)
      end

      it "takes a declared annotation in a block whose method never runs it" do
        retype_top_level("leave_it { 1\n@[Deprecated]\n}\n").should be_a(Crystal::FileNode)
      end

      it "answers for a typeof as a fresh build does: a branch that never expands writes nothing" do
        in_a_block = "run_it { typeof(begin\nskipped\n1\nend) }\n"
        retype_top_level(in_a_block).should be_a(Crystal::FileNode)
        semantic("#{KEPT_CODE}\n#{in_a_block}")
      end
    end

    context "just past the boundary" do
      it "refuses Bounds left at the end of the text or inside a typeof, as a fresh build does" do
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { retype_top_level("kept_call\n@[Bounds(x: 1..2)]\n") }
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { retype_top_level("x = [] of typeof(begin\n@[Bounds(x: 1..2)]\n1\nend)\nkept_call\n") }
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { retype_top_level("typeof(begin\n@[Bounds(x: 1..2)]\n1\nend)\nkept_call\n") }
      end

      it "refuses Bounds written with its full name at the end of the text, as a fresh build does" do
        text = "kept_call\n@[Crystal::MethodBounds(x: 1..2)]\n"
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { retype_top_level(text) }
        expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { semantic("#{KEPT_CODE}\n#{text}") }
      end

      it "refuses Bounds in a block whose method never runs it, as a fresh build does" do
        {"@[Bounds(x: 1..2)]\n1", "1\n@[Bounds(x: 1..2)]"}.each do |body|
          text = "leave_it { #{body}\n}\n"
          expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { retype_top_level(text) }
          expect_raises(Crystal::TypeException, "@[Bounds] applies to methods") { semantic("#{KEPT_CODE}\n#{text}") }
        end
      end

      it "refuses a name that is no annotation, as a fresh build does" do
        expect_raises(Crystal::TypeException, "undefined constant NoSuchAnnotation") { retype_top_level("kept_call\n@[NoSuchAnnotation]\n") }
        expect_raises(Crystal::TypeException, "undefined constant NoSuchAnnotation") { semantic("#{KEPT_CODE}\nkept_call\n@[NoSuchAnnotation]\n") }
      end
    end
  end
end
