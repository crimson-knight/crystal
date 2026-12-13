require "../spec_helper"
require "../../../src/compiler/crystal/frontend/target_profile"
require "../../../src/compiler/crystal/frontend/memory_limit"
require "../../../src/compiler/crystal/frontend/ast_depth"
require "../../../src/compiler/crystal/frontend/frontend_reactor"

describe Crystal::Program::InProcessMacroStatus do
  describe ".new" do
    it "encodes helper success in one byte" do
      ok = Crystal::Program::InProcessMacroStatus.new(0_u8)
      ok.exit_code.should be_a(UInt8)
      ok.success?.should be_true
      ok.to_s.should eq("0")
    end

    context "at the boundary of the two helper outcomes" do
      it "reports code one as failure" do
        failure = Crystal::Program::InProcessMacroStatus.new(1_u8)
        failure.exit_code.should eq(1_u8)
        failure.success?.should be_false
        failure.to_s.should eq("1")
      end
    end

    context "just past the boundary of the two helper outcomes" do
      it "rejects a reactor refusal as a helper status" do
        expect_raises(ArgumentError, "invalid helper exit code 2") do
          Crystal::Program::InProcessMacroStatus.new(2_u8)
        end
      end
    end
  end
end

describe Crystal::FrontendCheckResponse do
  describe "#exit_code" do
    it "reports success for a default response" do
      response = Crystal::FrontendCheckResponse.from_json("{}")
      response.exit_code.should be_a(UInt8)
      response.exit_code.should eq(0_u8)
    end

    context "at the boundary of a recoverable refusal" do
      it "distinguishes refusal from a failed type check" do
        Crystal::FrontendCheckResponse.new(status: "refused").exit_code.should eq(2)
        Crystal::FrontendCheckResponse.new(status: "error").exit_code.should eq(1)
      end
    end

    context "just past the boundary of recognized statuses" do
      it "fails closed on an unfamiliar or empty status" do
        {"other", ""}.each do |status|
          response = Crystal::FrontendCheckResponse.new(status: status)
          response.ok?.should be_false
          response.exit_code.should eq(1)
        end
      end
    end
  end
end

describe Crystal::FrontendMemoryLimit do
  describe ".validation_error" do
    it "accepts a positive cap" do
      Crystal::FrontendMemoryLimit.validation_error(1_i64).should be_nil
    end

    context "at the boundary of a wasm32 word" do
      it "accepts zero and the largest heap size" do
        Crystal::FrontendMemoryLimit.validation_error(0_i64).should be_nil
        Crystal::FrontendMemoryLimit.validation_error(4_294_967_295_i64).should be_nil
      end
    end

    context "just past the boundary of a wasm32 word" do
      it "names the invalid value on either side of the range" do
        {-1_i64, 4_294_967_296_i64}.each do |bytes|
          error = Crystal::FrontendMemoryLimit.validation_error(bytes)
          error.should_not be_nil
          error.should eq("memory_limit_bytes must be between 0 and 4294967295, got #{bytes}")
        end
      end
    end
  end

  describe ".apply" do
    it "resets the cap for an omitted request field" do
      request = Crystal::FrontendCheckRequest.from_json("{}")
      request.memory_limit_bytes.should eq(0_i64)
      Crystal::FrontendMemoryLimit.apply(request.memory_limit_bytes).should be_nil
    end

    context "at the boundary of the heap limit" do
      it "sets the largest legal cap and resets it to unlimited" do
        Crystal::FrontendMemoryLimit.apply(4_294_967_295_i64).should be_nil
        Crystal::FrontendMemoryLimit.apply(0_i64).should be_nil
      ensure
        Crystal::FrontendMemoryLimit.reset
      end
    end

    context "just past the boundary of the heap limit" do
      it "raises before setting an unrepresentable heap size" do
        {-1_i64, 4_294_967_296_i64}.each do |bytes|
          expect_raises(ArgumentError, "memory_limit_bytes must be between 0 and 4294967295, got #{bytes}") do
            Crystal::FrontendMemoryLimit.apply(bytes)
          end
        end
      end
    end
  end
end

describe Crystal::CleanupTransformer do
  describe "#forget_replaced_def" do
    it "removes all pending edges incident to a replaced member and keeps live edges" do
      cleanup = Crystal::Program.new.cleanup_transformer
      retired = Crystal::Def.new("retired")
      live = Crystal::Def.new("live")
      other = Crystal::Def.new("other")
      dependents = cleanup.@pending_callers
      targets = cleanup.@pending_callees
      callers = Set(Crystal::Def).new.compare_by_identity
      callers << retired << live
      dependents[live] = callers
      dependents[retired] = Set(Crystal::Def).new.compare_by_identity << other
      targets[other] = retired
      targets[retired] = live
      targets[live] = live
      callers.size.should eq(2)
      cleanup.forget_replaced_def(retired)
      callers.size.should eq(1)
      callers.first.should be(live)
      dependents.has_key?(retired).should be_false
      targets.has_key?(other).should be_false
      targets.has_key?(retired).should be_false
      targets[live].should be(live)
      cleanup.forget_replaced_def(live)
      dependents.empty?.should be_true
      targets.empty?.should be_true
    end

    it "forgets only the replaced definition even if its replacement has the same name" do
      cleanup = Crystal::Program.new.cleanup_transformer
      original = Crystal::Def.new("answer")
      replacement = Crystal::Def.new("answer")
      cleanup.transformed_defs_count.should eq(0_u32)
      cleanup.transform_typed_def(original)
      cleanup.transformed_defs_count.should eq(1_u32)
      cleanup.transform_typed_def(replacement)
      cleanup.transformed_defs_count.should eq(2_u32)
      cleanup.forget_replaced_def(original)
      cleanup.transformed_defs_count.should eq(1_u32)
      cleanup.transform_typed_def(replacement)
      cleanup.transformed_defs_count.should eq(1_u32)
      cleanup.forget_replaced_def(replacement)
      cleanup.transformed_defs_count.should eq(0_u32)
    end

    context "at the boundary of an empty set" do
      it "accepts a definition that has yet to be transformed" do
        cleanup = Crystal::Program.new.cleanup_transformer
        cleanup.forget_replaced_def(Crystal::Def.new("absent"))
        cleanup.transformed_defs_count.should eq(0_u32)
      end
    end

    context "just past the boundary of a single removal" do
      it "keeps the outstanding definition when a removal repeats" do
        cleanup = Crystal::Program.new.cleanup_transformer
        removed = Crystal::Def.new("removed")
        cleanup.transform_typed_def(removed)
        cleanup.transform_typed_def(Crystal::Def.new("kept"))
        cleanup.forget_replaced_def(removed)
        cleanup.forget_replaced_def(removed)
        cleanup.transformed_defs_count.should_not eq(0_u32)
        cleanup.transformed_defs_count.should eq(1_u32)
      end
    end
  end
end

describe Crystal::FrontendReactor do
  describe ".check_from_files" do
    before_each { Crystal::FrontendReactor.reset_session }
    after_each { Crystal::FrontendReactor.reset_session }

    it "writes a typed response and starts cold again after a reset" do
      with_tempfile("source.cr", "request.json", "response.json") do |entry, request, response|
        File.write(entry, "1\n")
        File.write(request, Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty").to_json)
        {"cold_full", "unchanged"}.each do |mode|
          Crystal::FrontendReactor.check_from_files(request, response).should eq(0)
          Crystal::FrontendCheckResponse.from_json(File.read(response)).mode.should eq(mode)
        end
        Crystal::FrontendReactor.reset_session
        Crystal::FrontendReactor.check_from_files(request, response).should eq(0)
        Crystal::FrontendCheckResponse.from_json(File.read(response)).mode.should eq("cold_full")
      end
    end

    context "at the boundary of a valid JSON request" do
      it "reports a missing entry as a validation error" do
        with_tempfile("request.json", "response.json") do |request, response|
          File.write(request, "{}")
          Crystal::FrontendReactor.check_from_files(request, response).should eq(1)
          result = Crystal::FrontendCheckResponse.from_json(File.read(response))
          result.mode.should eq("cold_full")
          result.list_of_diagnostics.first.message.should eq("entry_filename is required")
        end
      end
    end

    context "just past the boundary of a readable request" do
      it "writes distinct faults for an absent file and malformed JSON" do
        with_tempfile("request.json", "response.json") do |request, response|
          Crystal::FrontendReactor.check_from_files(request, response).should eq(1)
          missing = Crystal::FrontendCheckResponse.from_json(File.read(response))
          missing.mode.should eq("reactor_fault")
          missing.list_of_diagnostics.first.message.should contain(request)
          File.write(request, "{")
          Crystal::FrontendReactor.check_from_files(request, response).should eq(1)
          malformed = Crystal::FrontendCheckResponse.from_json(File.read(response))
          malformed.ok?.should be_false
          malformed.mode.should eq("reactor_fault")
          malformed.list_of_diagnostics.first.message.should contain("JSON::")
        end
      end
    end
  end
end

# Exercise the parser, require visitor and macro interpreter through the same
# program configuration as the reactor, including the frontend depth guard.
private def check_frontend_snippet(entry : String, source : String) : Crystal::FrontendCheckResponse
  File.write(entry, source)
  request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
  Crystal::FrontendIncrementalSession.new.check(request)
end

private def check_expansion(operators : UInt8) : Crystal::FrontendCheckResponse
  with_tempfile("expanded.cr") do |entry|
    check_frontend_snippet(entry, <<-CRYSTAL)
      macro emit_chain
        {% for i in 0...#{operators} %}true && {% end %}true
      end
      emit_chain
      CRYSTAL
  end
end

describe Crystal::Program do
  describe "#macro_compile" do
    it "keeps disk reuse available for ordinary compiler runs" do
      with_tempfile("ordinary_tool.cr") do |helper|
        File.write(helper, "puts 10\n")
        program = Crystal::Program.new
        program.frontend_check?.should be_false
        program.macro_compile(helper).reused.should be_false
        program.macro_compile(helper).reused.should be_true
      end
    end

    context "at the boundary of a native frontend check" do
      it "rebuilds a cached helper even when its length and mtime are preserved" do
        with_tempfile("fresh_tool.cr") do |helper|
          File.write(helper, "puts 10\n")
          program = Crystal::Program.new
          program.frontend_check = true
          initial = program.macro_compile(helper)
          Process.capture(initial.filename).should eq("10\n")
          stamp = File.info(helper).modification_time
          File.write(helper, "puts 11\n")
          File.utime(stamp, stamp, helper)
          fresh = program.macro_compile(helper)
          fresh.reused.should be_false
          Process.capture(fresh.filename).should eq("11\n")
        end
      end
    end

    context "just past the boundary of a readable helper" do
      it "reports a missing source before executing a cached binary" do
        with_tempfile("removed_tool.cr") do |helper|
          program = Crystal::Program.new
          program.frontend_check = true
          File.write(helper, "puts 10\n")
          program.macro_compile(helper).reused.should be_false
          File.delete(helper)
          expect_raises(File::NotFoundError) { program.macro_compile(helper) }
        end
      end
    end
  end

  describe "#parse_macro_source" do
    it "checks a generated expression" do
      check_expansion(2_u8).ok?.should be_true
    end

    context "at the boundary of a generated AST" do
      it "accepts exactly 128 nested nodes" do
        check_expansion(127_u8).ok?.should be_true
      end
    end

    context "just past the boundary of a generated AST" do
      it "rejects the 129th node at the macro call site" do
        result = check_expansion(128_u8)
        result.ok?.should be_false
        result.list_of_diagnostics.last.file.should eq(result.entry_filename)
        result.list_of_diagnostics.last.message.should contain("syntax nesting too deep (exceeds 128)")
      end
    end
  end
end

describe Crystal::SemanticVisitor do
  describe "#visit" do
    it "resolves a relative require from the entry file" do
      with_tempfile("main.cr", "dep.cr") do |entry, dependency|
        File.write(dependency, "VALUE = 42\n")
        check_frontend_snippet(entry, "require \"./dep\"\nVALUE\n").ok?.should be_true
      end
    end

    context "at the boundary of a required AST" do
      it "accepts 128 levels" do
        with_tempfile("main.cr", "dep.cr") do |entry, dependency|
          File.write(dependency, "true && " * 127 + "true\n")
          check_frontend_snippet(entry, "require \"./dep\"\n").ok?.should be_true
        end
      end
    end

    context "just past the boundary of a required AST" do
      it "distinguishes missing source from an excessive depth in that source" do
        with_tempfile("main.cr", "dep.cr") do |entry, dependency|
          source = "require \"./dep\"\n"
          missing = check_frontend_snippet(entry, source)
          missing.ok?.should be_false
          missing.list_of_diagnostics.last.message.should contain("can't find file './dep'")
          File.write(dependency, "true && " * 128 + "true\n")
          too_deep = check_frontend_snippet(entry, source)
          too_deep.ok?.should be_false
          too_deep.list_of_diagnostics.last.message.should contain("syntax nesting too deep (exceeds 128)")
        end
      end
    end
  end
end

private def check_shard_version(manifest : String) : Crystal::FrontendCheckResponse
  with_tempfile("shard with spaces") do |dir|
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "shard.yml"), manifest)
    check_frontend_snippet(File.join(dir, "version.cr"), <<-'CRYSTAL')
      {% begin %}
        VERSION = {{ `shards version "#{__DIR__}"`.strip.stringify }}
      {% end %}
      {% raise "unexpected version #{VERSION.id}" unless VERSION == "2.1.0" %}
      CRYSTAL
  end
end

describe Crystal::MacroInterpreter do
  describe "#interpret_run" do
    it "checks content at the same timestamp for the helper and a transitive source" do
      with_tempfile("invoke.cr", "tool.cr", "tool_input.cr") do |entry, helper, dependency|
        File.write(entry, %({{ run("./tool") }}\n))
        File.write(helper, "require \"./tool_input\"\nputs VALUE\n")
        File.write(dependency, "VALUE = 41\n")
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        session.check(request).ok?.should be_true
        session.check(request).mode.should eq("unchanged")
        { {dependency, "VALUE = 42\n"}, {helper, "require \"./tool_input\"\nputs false\n"} }.each do |(path, replacement)|
          stamp = File.info(path).modification_time
          replacement.bytesize.should eq(File.read(path).bytesize)
          File.write(path, replacement)
          File.utime(stamp, stamp, path)
          changed = session.check(request)
          changed.refused?.should be_true
          changed.refusal_reason.should contain("macro program #{helper} output changed")
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
        end
      end
    end

    it "records the original relative helper lookup alongside its resolved path" do
      with_tempfile("caller.cr", "helper.cr") do |entry, helper|
        File.write(helper, "puts 42\n")
        File.write(entry, %({{ run("./helper") }}\n))
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        result = session.check(request)
        result.ok?.should(be_true, result.list_of_diagnostics.to_s)
        kept = session.@kept_state || fail "expected a typed program"
        lookup = kept.source_record.list_of_requires.find { |item| item.filename == "./helper" }
        fail "missing helper lookup" unless lookup
        lookup.relative_to.should eq(entry)
        lookup.list_of_found_files.should eq([helper])
        session.check(request).mode.should eq("unchanged")
        File.delete(helper)
        refused = session.check(request)
        refused.refused?.should be_true
        refused.refusal_reason.should contain(%(require "./helper" resolves to different files))
      end
    end

    context "at the boundary of directory fallback" do
      it "invalidates a nested helper when its preferred sibling appears" do
        with_tempfile("caller.cr", "helper", "helper.cr") do |entry, dir, preferred|
          Dir.mkdir_p(dir)
          File.write(File.join(dir, "helper.cr"), "puts 1\n")
          File.write(entry, %({{ run("./helper") }}\n))
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          File.write(preferred, "puts 2\n")
          refused = session.check(request)
          refused.refused?.should be_true
          refused.refusal_reason.should contain(%(require "./helper" resolves to different files))
        end
      end
    end

    context "just past the boundary of a resolvable helper" do
      it "reports the missing helper at its call site" do
        with_tempfile("caller.cr") do |entry|
          response = check_frontend_snippet(entry, %({{ run("./absent") }}\n))
          response.ok?.should be_false
          response.list_of_diagnostics.last.file.should eq(entry)
          response.list_of_diagnostics.last.message.should contain("error executing macro 'run'")
          response.list_of_diagnostics.last.message.should contain("./absent")
        end
      end
    end
  end

  describe "#interpret_system" do
    it "reads a quoted path through the in-process shards helper" do
      check_shard_version("version: 2.1.0 # release\n").ok?.should be_true
    end

    context "at the boundary of the top-level manifest" do
      it "uses the top-level version after an indented dependency version" do
        check_shard_version("dependencies:\n  dep:\n    version: 1.0.0\nversion: '2.1.0'\n").ok?.should be_true
      end
    end

    context "just past the boundary of the requested version" do
      it "passes the changed value to the macro and reports its rejection" do
        result = check_shard_version("version: \"2.1.1\"\n")
        result.ok?.should be_false
        result.list_of_diagnostics.first.message.should contain("unexpected version 2.1.1")
      end
    end
  end
end
