# crystal: strict
require "../../spec_helper"
require "../../compiler-cli/support/method_list_hook"

# Use the server's actual editing decision without starting a compiler for
# every state. The one input file supplies bytes to Retyper#check_sources.
private class MethodHistory
  private alias Kept = Crystal::InferReuse::KeptProgram
  private alias Request = Crystal::InferReuse::BuildRequest
  private alias Replay = Crystal::InferReuse::Retyper

  @request = Request.new(["build", "--incremental", "main.cr"], Dir.current, {} of String => String)
  @filename = File.tempname("method-history", ".cr")

  def initialize(@label : String)
  end

  def check(original : String, edited : String, before : String, after : String) : UInt8
    # Typing the constant or call is sufficient. The CLI tests also run it.
    original = original.sub("puts ", "")
    edited = edited.sub("puts ", "")
    if @label == "list-text" || @label == "interpolated-text"
      # There is no prelude in this semantic-only run. Compare the emitted
      # text itself here. The executable cases call String#includes?.
      original = original.sub(%q(.includes?("2_u8")), "")
      edited = edited.sub(%q(.includes?("2_u8")), "")
      before = "1_u8"
      after = "2_u8"
    end
    history = [{original, before}, {edited, after}, {original, before}]
    if @label == "copied-site"
      # The same copied Def claims a site earlier than both insertions.
      # Its execution is between them. Change one side at a time.
      tail = "  def tail; end\n"
      marker = "  {{ Source.methods.first }}\n"
      later = original.sub(marker, marker + tail)
      both = edited.sub(marker, marker + tail)
      history = [{original, before}, {later, before}, {both, after}, {later, before}, {original, before}]
    end
    File.write(@filename, original)
    retained = compile(original)
    initial = observations(retained)
    previous = initial
    history.each_with_index do |(source, expected), step|
      observations(retained).should eq(previous)
      File.write(@filename, source)
      decision = Replay.new(retained, @request).run
      fresh = compile(source)
      oracle = observations(fresh)
      oracle.any?(&.includes?(expected.strip)).should be_true
      if decision.reused?
        observations(retained).should eq(oracle)
      else
        retained = fresh
      end
      decision.reused?.should eq(step.zero?)
      retained.record.text_by_filename[@filename].should eq(source)
      Replay.new(retained, @request).run.reused?.should be_true
      observations(retained).should eq(oracle)
      previous = oracle
    end
    observations(retained).should eq(initial)
    history.size.to_u8
  ensure
    File.delete?(@filename)
  end

  private def compile(source : String) : Kept
    compiler = Crystal::Compiler.new
    program = Crystal::Program.new
    record = Crystal::InferReuse::SourceRecord.new
    program.compiler = compiler
    program.color = false
    program.filename = @filename
    program.warnings = compiler.warnings
    program.infer_reuse_record = record
    program.requires << @filename
    record.add_source(@filename, source)
    parser = program.new_parser(source)
    parser.filename = @filename
    node = program.semantic(program.normalize(parser.parse))
    Kept.new(compiler, program, node, record, @request.argv, @request.working_directory, @request.env)
  end

  # Preserve the values themselves. Retaining only objects would let a
  # later edit rewrite the expected answer behind the test's back.
  private def observations(kept : Kept) : Array(String)
    values = kept.record.list_of_method_list_expansions.map do |expansion|
      expansion.output || fail "missing expansion output"
    end
    if @label == "emitted-body" || @label == "joined-body"
      declaration = kept.program.types["Child"].lookup_defs_without_parents("a").first
      values << declaration.body.to_s
    end
    values
  end
end

describe Crystal::InferReuse::Retyper do
  describe "recorded edit histories" do
    MethodListHook::LIST_OF_DECLARATION_EDITS.each do |label, original, edited, before, after|
      it "checks #{label} on each insertion, removal, repeat and restoration" do
        states = MethodHistory.new(label).check(original, edited, before, after)
        states.should eq(label == "copied-site" ? 5_u8 : 3_u8)
      end
    end
  end
end
