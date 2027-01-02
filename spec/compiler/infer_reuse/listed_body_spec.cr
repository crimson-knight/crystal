# crystal: strict
require "../../spec_helper"

# A parser substitute that checks which declaration asked for the body.
class OriginalMethodBody < Crystal::LazyDefBody
  getter reader : Crystal::Def?

  def initialize(@value : Crystal::ASTNode)
  end

  @[Override]
  def body_for(a_def : Crystal::Def) : Crystal::ASTNode
    fail "parsed the same body twice" if @reader
    @reader = a_def
    @value
  end
end

private def listed_declaration : Crystal::Def
  program = semantic("class Parent\n  def a(value : UInt8) : UInt8\n    value\n  end\nend", filename: "listed.cr").program
  program.types["Parent"].lookup_defs("a").first
end

describe Crystal::Def do
  describe "#for_macro_listing" do
    it "preserves class, owner, location and signature without reading the body" do
      original = listed_declaration
      original.doc = "documentation"
      record = Crystal::InferReuse::SourceRecord.new
      view = original.for_macro_listing(record)
      view.same?(original).should be_false
      view.class.should eq(original.class)
      view.owner.same?(original.owner).should be_true
      view.location.should eq(original.location)
      view.end_location.should eq(original.end_location)
      view.name.should eq("a")
      view.args.first.name.should eq("value")
      view.visibility.should eq(original.visibility)
      view.return_type.should eq(original.return_type)
      view.doc.should eq("documentation")
      view.lazy_body?.should be_true
      original.lazy_body?.should be_false
      record.list_of_def_body_reads.should be_empty
    end

    context "at the boundary of the first access" do
      it "materializes once and keeps a single original span through repeated reads" do
        original = listed_declaration
        record = Crystal::InferReuse::SourceRecord.new
        view = original.for_macro_listing(record)
        record.list_of_def_body_reads.should be_empty
        view.body.same?(original.body).should be_true
        view.lazy_body?.should be_false
        view.body.same?(original.body).should be_true
        original.for_macro_listing(record).body.same?(original.body).should be_true
        record.list_of_def_body_reads.should eq([Crystal::InferReuse::SourceRecord::DefBodyRead.new("listed.cr", "a", 2_u8.to_i32, 4_u8.to_i32)])
      end
    end

    context "just past the boundary of a live source" do
      it "replaces only the copy when the caller supplies a different body" do
        original = listed_declaration
        record = Crystal::InferReuse::SourceRecord.new
        view = original.for_macro_listing(record)
        view.body = Crystal::Nop.new
        view.body.same?(original.body).should be_false
        view.lazy_body.should be_nil
        record.list_of_def_body_reads.should be_empty
      end
    end
  end
end

describe Crystal::InferReuse::ListedBody do
  describe "#body_for" do
    it "uses the original parser when the underlying definition was lazy" do
      original = listed_declaration
      expected = original.body
      parser = OriginalMethodBody.new(expected)
      original.drop_body(parser)
      record = Crystal::InferReuse::SourceRecord.new
      view = original.for_macro_listing(record)
      original.lazy_body.same?(parser).should be_true
      original.lazy_body?.should be_true
      view.lazy_body?.should be_true
      parser.reader.should be_nil
      view.body.same?(expected).should be_true
      parser.reader.same?(original).should be_true
      original.lazy_body?.should be_false
      view.lazy_body?.should be_false
      view.body.same?(original.body).should be_true
      record.list_of_def_body_reads.map(&.name).should eq(["a"])
    end

    context "at the boundary of a single-line method" do
      it "records both ends of the same line" do
        declaration = parse("def a; 1; end", filename: "listed.cr").as(Crystal::Def)
        record = Crystal::InferReuse::SourceRecord.new
        declaration.for_macro_listing(record).body.to_s.should eq("1")
        read = record.list_of_def_body_reads.first
        read.first_line.should eq(1_u8)
        read.last_line.should eq(1_u8)
      end
    end

    context "just past the boundary of known coordinates" do
      it "blocks reuse only when a declaration with no span is read" do
        record = Crystal::InferReuse::SourceRecord.new
        view = Crystal::Def.new("missing").for_macro_listing(record)
        record.blocked_reason.should be_nil
        view.body.is_a?(Crystal::Nop).should be_true
        record.blocked_reason.nil?.should be_false
        record.blocked_reason.to_s.should contain("a macro read the body of method 'missing', which has no source lines")
        record.list_of_def_body_reads.should be_empty
      end
    end
  end
end
