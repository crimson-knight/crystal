# crystal: strict

require "./spec_helper"

# All files are siblings of the command. It must see the same source
# tree when compiled for the native comparison and each managed mode.
private def required_file_output(main : String, other : String, *, release : Bool) : String
  output = ""
  with_required_file("other", other) do
    output = run_managed_source(main, release: release)
  end
  output
end

# Each level has one binding. A matching name in a nested file must
# still leave the original increment visible on return.
private def file_scope_body(binding : String, start : UInt16, captured : Bool, child : String) : String
  update = "#{binding} += 1"
  update = "step_#{binding} = -> { #{update} }\nstep_#{binding}.call" if captured
  "#{binding} = #{start}\nputs #{binding}\n#{update}\n#{child}\nputs #{binding}\n"
end

private def file_scope_walk(directory : String) : {String, String}
  commands = [] of String
  answers = [] of String
  sequence = 0_u8
  # The five equality partitions of three names, times all eight
  # choices of which locals a proc captures.
  [
    {"a", "a", "a"}, {"a", "a", "b"}, {"a", "b", "a"},
    {"a", "b", "b"}, {"a", "b", "c"},
  ].each do |outer, middle, inner|
    8_u8.times do |mask|
      base = 1_000_u16 + sequence.to_u16 * 10_u16
      leaf = file_scope_body("#{inner}#{sequence}", base + 2_u16, (mask & 4_u8) != 0_u8, "")
      File.write(File.join(directory, "leaf#{sequence}.cr"), leaf)
      branch = file_scope_body("#{middle}#{sequence}", base + 1_u16, (mask & 2_u8) != 0_u8, "require \"./leaf#{sequence}\"")
      File.write(File.join(directory, "branch#{sequence}.cr"), branch)
      commands << file_scope_body("#{outer}#{sequence}", base, (mask & 1_u8) != 0_u8, "require \"./scope_tree/branch#{sequence}\"")
      {0_u16, 1_u16, 2_u16, 3_u16, 2_u16, 1_u16}.each do |offset|
        answers << (base + offset).to_s
      end
      sequence += 1_u8
    end
  end
  {commands.join("\n"), answers.join("\n") + "\n"}
end

describe "wasm32-gc required files" do
  before_each { require_wasm_gc_tools }

  describe "#visit_file" do
    it "walks all 40 name partitions and capture choices across three file levels" do
      # run_managed_source creates the entry point in spec_helper's directory.
      with_tempfile("scope_tree", file: "spec_helper.cr") do |directory|
        Dir.mkdir(directory)
        main, expected = file_scope_walk(directory)
        expected.lines.size.should eq(240_u8)
        {false, true}.each do |release|
          run_managed_source(main, release: release).should eq(expected),
            "Keep each of 240 observations attached to its lexical binding"
        end
      end
    end

    it "keeps a same-name local separate from its caller" do
      main = "counter = 11\nrequire \"./other\"\nputs counter"
      {false, true}.each do |release|
        required_file_output(main, "counter = 22\nputs counter", release: release).should eq("22\n11\n")
        required_file_output(main, "other_value = 22\nputs other_value", release: release).should eq("22\n11\n")
      end
    end

    it "uses the child's declared storage and restores the caller's inferred types" do
      main = "counter = 11\nrequire \"./other\"\nputs counter"
      inner = "counter = \"file\"\nputs counter"
      widened = <<-'CRYSTAL'
        counter = 11
        puts counter
        require "./other"
        puts counter
        counter = "main"
        puts counter
        CRYSTAL
      later = "require \"./other\"\nnumber = 3\nputs number\nnumber = \"main\"\nputs number"
      {false, true}.each do |release|
        required_file_output(main, inner, release: release).should eq("file\n11\n")
        required_file_output(widened, inner + "\ncounter = 22\nputs counter", release: release).should eq("11\nfile\n22\n11\nmain\n")
        required_file_output(later, "value = 8\nputs value", release: release).should eq("8\n3\nmain\n")
      end
    end

    it "restores each of three scopes and isolates siblings" do
      outer = "counter = 11\nrequire \"./other\"\nputs counter"
      sibling = "counter = 11\nrequire \"./other\"\nrequire \"./child\"\nputs counter"
      inner = "counter = 22\nrequire \"./child\"\nputs counter"
      with_required_file("child", "counter = 33\nputs counter") do
        {false, true}.each do |release|
          required_file_output(outer, inner, release: release).should eq("33\n22\n11\n")
          required_file_output(sibling, "counter = 22\nputs counter", release: release).should eq("22\n33\n11\n")
        end
      end
    end

    it "executes a file once through repeated paths or a macro" do
      other = "counter = 22\nputs counter"
      repeated = "counter = 11\nrequire \"./other\"\nputs counter\nrequire \"./other\"\nputs counter"
      spelled = "counter = 11\nrequire \"./other\"\nrequire \"./other.cr\"\nputs counter"
      expanded = <<-'CRYSTAL'
        macro read_child
          require "./other"
        end
        counter = 11
        read_child
        puts counter
        CRYSTAL
      {false, true}.each do |release|
        required_file_output(repeated, other, release: release).should eq("22\n11\n11\n")
        required_file_output(spelled, other, release: release).should eq("22\n11\n")
        required_file_output(expanded, other, release: release).should eq("22\n11\n")
      end
    end

    it "allocates the child's captured cell and keeps the outer closure attached to its own cell" do
      captured = "counter = 9\nincrement = -> { counter += 1 }\nputs increment.call\nputs counter"
      caller = "counter = 11\nread = -> { counter }\nrequire \"./other\"\nputs read.call\nputs counter"
      {false, true}.each do |release|
        required_file_output("require \"./other\"", captured, release: release).should eq("10\n10\n")
        required_file_output(caller, "counter = 22\nputs counter", release: release).should eq("22\n11\n11\n")
      end
    end

    it "reenters the right frame after nested calls and same-name proc assignments" do
      main = "counter = 11\nouter = -> { counter += 1 }\nputs outer.call\nrequire \"./other\"\nputs outer.call\nputs counter"
      inner = "counter = 20\ninner = -> { counter += 1 }\nputs inner.call\nrequire \"./child\"\nputs inner.call\nputs counter"
      child = "counter = 30\nnested = -> { counter += 1 }\nputs nested.call\nputs counter"
      with_required_file("child", child) do
        {false, true}.each do |release|
          required_file_output(main, inner, release: release).should eq("12\n21\n31\n31\n22\n22\n13\n13\n")
        end
      end
      same = "counter = 11\nstep = -> { counter += 1 }\nputs step.call\nrequire \"./other\"\nputs step.call\nputs counter"
      sibling = "counter = 22\nstep = -> { counter += 2 }\nputs step.call\nputs counter"
      {false, true}.each do |release|
        required_file_output(same, sibling, release: release).should eq("12\n24\n24\n13\n13\n")
      end
    end

    context "at the boundary" do
      it "starts a conditional child local at nil even with a matching outer name" do
        main = "counter = 11\nrequire \"./other\"\nputs counter"
        inner = <<-'CRYSTAL'
          def available : Bool
            false
          end
          counter = 22 if available
          puts counter || 4
          CRYSTAL
        distinct = "def present : Bool\n  false\nend\ncount = 19 if present\nputs count || 7"
        {false, true}.each do |release|
          required_file_output(main, inner, release: release).should eq("4\n11\n")
          required_file_output("require \"./other\"", distinct, release: release).should eq("7\n")
        end
      end

      it "discards final file values and accepts an empty file" do
        main = "counter = 11\nrequire \"./other\"\nputs counter"
        {false, true}.each do |release|
          required_file_output(main, "", release: release).should eq("11\n")
          required_file_output(main, "counter = 22\ncounter", release: release).should eq("11\n")
        end
      end

      it "stops the parent when a required file raises and locates an unavailable exit method" do
        main = "counter = 11\nrequire \"./other\"\nputs counter"
        with_required_file("other", "counter = 22\nputs counter\nraise \"stopped\"") do
          {false, true}.each do |release|
            run_managed_source(main, exit_code: 1_u8, error_text: "stopped\n", release: release).should eq("22\n")
          end
        end
        with_required_file("other", "counter = 22\nputs counter\nexit(0)") do
          {false, true}.each do |release|
            error = expect_raises(ManagedCompilationError, /other\.cr:3:1\b/) do
              compile_refusal(main, release: release)
            end
            (error.message || "").strip.lines.last.should eq("Error: undefined method 'exit' for top-level")
          end
        end
      end
    end

    context "just past the boundary" do
      it "reports the failing file for inaccessible names and a broken expression" do
        main = "counter = 11\nrequire \"./other\"\nputs counter"
        {
          {"puts counter", 1_u8, 6_u8, "undefined local variable or method 'counter' for top-level"},
          {"puts missing_in_child", 1_u8, 6_u8, "undefined local variable or method 'missing_in_child' for top-level"},
          {"counter = 1\nputs (\n", 3_u8, 1_u8, "unexpected token: EOF"},
        }.each do |inner, line, column, diagnostic|
          with_required_file("other", inner) do
            {false, true}.each do |release|
              error = expect_raises(ManagedCompilationError, /other\.cr:#{line}:#{column}\b/) do
                compile_refusal(main, release: release)
              end
              (error.message || "").strip.lines.last.should eq("Error: #{diagnostic}")
            end
          end
        end
        with_required_file("other", "counter = 22") do
          {false, true}.each do |release|
            error = expect_raises(ManagedCompilationError, /refusal\.cr:2:6\b/) do
              compile_refusal("require \"./other\"\nputs counter", release: release)
            end
            (error.message || "").strip.lines.last.should eq("Error: undefined local variable or method 'counter' for top-level")
          end
        end
      end

      it "reports a missing path or argument at the exact source position" do
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, /refusal\.cr:1:1\b/) do
            compile_refusal("require \"./missing_scope_file\"", release: release)
          end
          lines = (error.message || "").strip.lines
          location = lines.find { |line| line.starts_with?("In ") } || fail("Missing require location")
          caller = location.split("In ", 2).last.rchop(":1:1")
          lines.last.should eq("Error: can't find file './missing_scope_file' relative to '#{caller}'")
          error = expect_raises(ManagedCompilationError, /refusal\.cr:2:1\b/) do
            compile_refusal("require\n", release: release)
          end
          (error.message || "").strip.lines.last.should eq("Error: expected string literal for require, not NEWLINE")
        end
      end

      it "rejects attempts to use a require dynamically" do
        with_required_file("other", "17") do
          {
            {"answer = require \"./other\"\nputs answer.is_a?(Nil)", 1_u8, 10_u8},
            {"if require \"./other\"\n  puts 1\nelse\n  puts 7\nend", 1_u8, 4_u8},
            {"counter = 11\nbegin\n  require \"./other\"\nrescue error : Exception\n  puts error.message\nensure\n  puts counter\nend", 3_u8, 3_u8},
          }.each do |source, line, column|
            {false, true}.each do |release|
              error = expect_raises(ManagedCompilationError, /refusal\.cr:#{line}:#{column}\b/) do
                compile_refusal(source, release: release)
              end
              (error.message || "").strip.lines.last.should eq("Error: can't require dynamically")
            end
          end
        end
      end
    end
  end
end
