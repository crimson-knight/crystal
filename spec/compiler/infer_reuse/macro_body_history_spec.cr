# crystal: strict
require "../../spec_helper"

# The solver reads the same entry points, operations and moves. Keep
# evaluation independent of any decision to retype an entire program:
# otherwise refusing all hooked edits could hide a missing observation.
private BODY_CASES = File.read(File.join(__DIR__, "macro_body_cases.tsv")).lines.reject(&.starts_with?("#")).map(&.split('\t'))

private class MacroBodyHistory
  @program : Crystal::Program
  getter declaration : Crystal::Def

  def initialize(signature : String, literal : String)
    source = <<-CRYSTAL
      class Observed
        def target(value : UInt8) : #{signature}
          #{literal}
        end
      end
      class Derived < Observed
      end
      class Peer
        def target(value : UInt8) : UInt8
          2_u8
        end
      end
      annotation BodyTag
      end
      CRYSTAL
    @program = semantic(source, filename: "observed.cr").program
    @declaration = @program.types["Observed"].lookup_defs_without_parents("target").first
  end

  # Keep the caller, method table and declaration alive. Only the two
  # syntactic components described by the move change here.
  def install(state : MacroBodyHistory) : Nil
    @declaration.body = state.declaration.body.clone
    @declaration.return_type = state.declaration.return_type.try(&.clone)
  end

  def expand(operand : String, form : String, record : Crystal::InferReuse::SourceRecord?) : String
    @program.infer_reuse_record = record
    text = "macro method_added(item)\n  {{ " + operand + " }}\nend"
    template = parse(text, filename: "reader.cr").as?(Crystal::Macro) || fail "invalid macro: #{text}"
    if form == "named"
      call = Crystal::Call.new("method_added", @declaration).at(@declaration)
      @program.expand_macro(template, call, @program, @program, @declaration).first
    else
      form.should eq("inline")
      @program.expand_macro(template.body, @program, @program, nil, @declaration).first
    end
  ensure
    @program.infer_reuse_record = nil
  end
end

describe Crystal::Program do
  describe "#expand_macro" do
    it "keeps the original method through a named hook argument" do
      retained = MacroBodyHistory.new("UInt8", "1_u8")
      record = Crystal::InferReuse::SourceRecord.new
      result = retained.expand("item.body", "named", record)
      result.should eq(retained.expand("item.body", "named", nil))
      record.list_of_def_body_reads.map(&.name).should eq(["target"])
      Fiber.current.crystal_macro_body_reads.should be_nil
    end

    context "at the boundary of an inline body read" do
      it "records the current method even without a named macro" do
        retained = MacroBodyHistory.new("UInt8", "1_u8")
        record = Crystal::InferReuse::SourceRecord.new
        retained.expand("@def.body", "inline", record).should eq(retained.expand("@def.body", "inline", nil))
        record.list_of_def_body_reads.map(&.name).should eq(["target"])
      end
    end

    context "just past the boundary of a method scope" do
      it "leaves an absent current method and the read list empty" do
        program = Crystal::Program.new
        record = Crystal::InferReuse::SourceRecord.new
        program.infer_reuse_record = record
        program.expand_macro(parse("{{ @def.nil? }}"), program, program, nil).first.should eq("true")
        record.list_of_def_body_reads.should be_empty
        Fiber.current.crystal_macro_body_reads.should be_nil
      end
    end
  end
end

describe Crystal::InferReuse do
  describe "method body observation histories" do
    routes = BODY_CASES.select { |row| row.first == "route" }
    operations = BODY_CASES.select { |row| row.first == "operation" }
    states = BODY_CASES.select { |row| row.first == "state" }
    helpers = BODY_CASES.select { |row| row.first == "helper" }
    frontend = BODY_CASES.select { |row| row.first == "frontend" }
    synthetic = BODY_CASES.select { |row| row.first == "synthetic" }

    it "keeps the entire operation table and both undo steps" do
      BODY_CASES.all? { |row| row.size == 4_u8 }.should be_true
      BODY_CASES.size.should eq(routes.size + operations.size + states.size + helpers.size + frontend.size + synthetic.size)
      frontend.map(&.[2]).should eq(["success", "failure", "missing"])
      synthetic.map(&.[2]).should eq(["ordinary", "temporary"])
      helpers.map(&.[1]).to_set.should eq(Set{"a helper program is built while a macro reads"})
      helpers.map { |row| {row[2], row[3]} }.should eq([{"cold", "live"}, {"cold", "saved"}, {"warm", "live"}, {"warm", "saved"}])
      routes.map(&.[1]).should eq(["methods", "all_methods", "method_added", "@def", "@def-inline", "@caller"])
      operations.map(&.[1]).to_set.size.should eq(41_u8)
      operations.size.should eq(41_u8)
      headers = operations.select { |row| row[2] == "header" }.map(&.[1])
      headers.should eq(Crystal::Def::MACRO_METHODS_WITHOUT_BODY.to_a)
      states.map(&.[1]).should eq(["seed", "body", "head", "undo head", "undo body"])
    end

    routes.each do |route|
      operations.each do |operation|
        it "observes #{route[1]} through #{operation[1]} on each move and undo" do
          expression = operation[3].gsub("$", route[3])
          retained = MacroBodyHistory.new(states.first[2], states.first[3])
          original = retained.declaration
          answers = [] of String
          states.each do |state|
            fresh = MacroBodyHistory.new(state[2], state[3])
            expected = fresh.expand(expression, route[2], nil)
            retained.install(fresh)
            retained.declaration.same?(original).should be_true
            record = Crystal::InferReuse::SourceRecord.new
            actual = retained.expand(expression, route[2], record)
            actual.should eq(expected)
            answers << actual
            record.blocked_reason.should be_nil
            reads = record.list_of_def_body_reads.select { |read| read.filename == "observed.cr" && read.first_line == 2_u8 }
            if ENV["CRYSTAL_REPORT_BODY_READS"]?
              puts "\nREAD\t#{route[1]}\t#{operation[1]}\t#{state[1]}\t#{reads.size}\t#{actual.inspect}"
            end
            if operation[2] == "body"
              reads.size.should eq(1_u8), "A macro reading #{route[1]} through #{operation[1]} records the body at #{state[1]}"
              reads.first.name.should eq("target")
              reads.first.last_line.should eq(4_u8)
            else
              operation[2].should eq("header")
              reads.should be_empty
            end
          end
          answers[0].should eq(answers[4])
          answers[1].should eq(answers[3])
          if operation[2] == "body"
            answers[0].should_not eq(answers[1])
          else
            answers[0].should eq(answers[1])
          end
          answers[1].should_not eq(answers[2]) if operation[1] == "return_type"
        end
      end
    end
  end
end
