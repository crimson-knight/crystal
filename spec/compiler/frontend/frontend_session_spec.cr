require "../spec_helper"
require "../../support/env"
require "../../support/gc_tuning_state"
require "../../../src/compiler/crystal/frontend/target_profile"
require "../../../src/compiler/crystal/frontend/memory_limit"
require "../../../src/compiler/crystal/frontend/ast_depth"
require "../../../src/compiler/crystal/frontend/frontend_incremental_session"

private def build_left_and_chain(operator_count : UInt8) : Crystal::ASTNode
  node : Crystal::ASTNode = Crystal::BoolLiteral.new(true)
  operator_count.times do
    node = Crystal::And.new(node, Crystal::BoolLiteral.new(true))
  end
  node
end

private def build_left_and_source(operator_count : UInt8) : String
  Array.new(operator_count.to_u16 + 1_u16, "true").join(" && ")
end

private def build_balanced_and_tree(depth : UInt8) : Crystal::ASTNode
  return Crystal::BoolLiteral.new(true) if depth <= 1_u8
  Crystal::And.new(build_balanced_and_tree(depth - 1_u8), build_balanced_and_tree(depth - 1_u8))
end

private def within_walk_budget?(requested : UInt64) : Bool
  0_u64 < requested < 1_024_u64
end

private def build_single_chain(length : UInt16) : Crystal::ASTNode
  node : Crystal::ASTNode = Crystal::BoolLiteral.new(true)
  length.times do
    node = Crystal::Not.new(node)
  end
  node
end

describe Crystal::FrontendAstDepth do
  describe ".check" do
    it "walks both branches of a balanced expression" do
      Crystal::FrontendAstDepth.check(build_balanced_and_tree(3_u8), "/app/branches.cr").should be_nil
    end

    context "at the boundary of MAX_AST_DEPTH" do
      it "accepts a single leaf and trees at exact MAX_AST_DEPTH" do
        Crystal::FrontendAstDepth.check(Crystal::BoolLiteral.new(true), "/app/edge.cr").should be_nil

        at_limit_and = build_left_and_chain(Crystal::FrontendAstDepth::MAX_AST_DEPTH - 1_u8)
        Crystal::FrontendAstDepth.check(at_limit_and, "/app/edge.cr").should be_nil

        at_limit_chain = build_single_chain((Crystal::FrontendAstDepth::MAX_AST_DEPTH - 1_u8).to_u16)
        Crystal::FrontendAstDepth.check(at_limit_chain, "/app/edge.cr").should be_nil
      end
    end

    context "at the per-walk allocation limit" do
      it "checks a 1,023-node balanced tree before and after refused traversals" do
        # The process-wide collector counter can report an entire allocation
        # batch on a single walk (#727). Count requests in a separate program.
        # The aggregate spec requires every .cr below compiler/. Only the child
        # should load the allocation and traversal counters.
        probe = File.read(compiler_datapath("frontend_ast_depth_allocations.cr.txt"))
        largest = begin
          run(probe, inject_primitives: false).to_u64
        rescue error : Process::ExitError
          fail "#{error.message}\n#{error.result.error}"
        end
        within_walk_budget?(largest).should(be_true, "expected 1 to 1,023 requested bytes per walk, got #{largest}")
      end

      it "accepts 1 and 1,023 bytes and rejects 0 and 1,024 bytes" do
        within_walk_budget?(0_u64).should be_false
        within_walk_budget?(1_u64).should be_true
        within_walk_budget?(1_023_u64).should be_true
        within_walk_budget?(1_024_u64).should be_false
      end
    end

    context "when the compiler suite loads the depth specs" do
      it "keeps the child traversal counter out of repeated parent walks" do
        tree = build_balanced_and_tree(10_u8)
        # Each walk visits 1,022 children. A shared UInt16 counter would
        # overflow on the 65th walk even if it had started at zero.
        66_u8.times do
          Crystal::FrontendAstDepth.check(tree, "/app/parent.cr").should be_nil
        end
      end
    end

    context "just past the boundary of MAX_AST_DEPTH" do
      it "refuses left-and and single-chain trees one level past MAX_AST_DEPTH" do
        over_limit_and = build_left_and_chain(Crystal::FrontendAstDepth::MAX_AST_DEPTH)
        expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds #{Crystal::FrontendAstDepth::MAX_AST_DEPTH})") do
          Crystal::FrontendAstDepth.check(over_limit_and, "/app/edge.cr")
        end

        over_limit_chain = build_single_chain(Crystal::FrontendAstDepth::MAX_AST_DEPTH.to_u16)
        expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds #{Crystal::FrontendAstDepth::MAX_AST_DEPTH})") do
          Crystal::FrontendAstDepth.check(over_limit_chain, "/app/edge.cr")
        end
      end

      it "rejects a degenerate deep single-chain tree without overflowing" do
        deep_chain = build_single_chain(2_000_u16)
        expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds #{Crystal::FrontendAstDepth::MAX_AST_DEPTH})") do
          Crystal::FrontendAstDepth.check(deep_chain, "/app/deep.cr")
        end
      end
    end
  end
end

describe Crystal::FrontendCheckResponse do
  it "round trips the largest counts, coordinates and elapsed time and supplies zero defaults" do
    empty = Crystal::FrontendCheckResponse.from_json("{}")
    empty.warnings_count.should eq(0_u32)
    empty.retyped_defs_count.should eq(0_u32)
    empty.elapsed_milliseconds.should eq(0_u64)

    response = Crystal::FrontendCheckResponse.from_json(%({"warnings_count":4294967295,"retyped_defs_count":4294967295,"elapsed_milliseconds":18446744073709551615}))
    response.warnings_count.should eq(UInt32::MAX)
    response.retyped_defs_count.should eq(UInt32::MAX)
    response.elapsed_milliseconds.should eq(UInt64::MAX)
    Crystal::FrontendCheckResponse.from_json(response.to_json).should eq(response)

    diagnostic = Crystal::FrontendDiagnostic.from_json(%({"line":4294967295,"column":4294967295,"size":4294967295}))
    diagnostic.line.should eq(UInt32::MAX)
    diagnostic.column.should eq(UInt32::MAX)
    diagnostic.size.should eq(UInt32::MAX)
    Crystal::FrontendDiagnostic.from_json("{}").line.should be_nil
  end

  it "rejects each negative or overflowing field independently" do
    {"warnings_count", "retyped_defs_count"}.each do |field|
      {"-1", "4294967296"}.each do |value|
        expect_raises(JSON::ParseException, "UInt32") do
          Crystal::FrontendCheckResponse.from_json(%({"#{field}":#{value}}))
        end
      end
    end
    {"line", "column", "size"}.each do |field|
      {"-1", "4294967296"}.each do |value|
        expect_raises(JSON::ParseException, "UInt32") do
          Crystal::FrontendDiagnostic.from_json(%({"#{field}":#{value}}))
        end
      end
    end
    {"-1", "18446744073709551616"}.each do |value|
      expect_raises(JSON::ParseException, "UInt64") do
        Crystal::FrontendCheckResponse.from_json(%({"elapsed_milliseconds":#{value}}))
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession do
  describe "#check" do
    it "matches a fresh check through unchanged input, a macro refusal and a repaired file" do
      with_tempfile("stable.cr", "mode.txt") do |entry, setting|
        File.write(entry, %({% raise "wrong mode" unless read_file(#{setting.inspect}) == "on" %}\n))
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        File.write(setting, "on")
        first = session.check(request)
        first.exit_code.should eq(0_u8)
        first.mode.should eq("cold_full")
        held = session.@kept_state || fail "missing first program"
        repeated = session.check(request)
        fresh = Crystal::FrontendIncrementalSession.new.check(request)
        repeated.mode.should eq("unchanged")
        repeated.status.should eq(fresh.status)
        repeated.exit_code.should eq(fresh.exit_code)
        repeated.entry_filename.should eq(fresh.entry_filename)
        repeated.target.should eq(fresh.target)
        repeated.warnings_count.should eq(fresh.warnings_count)
        repeated.list_of_diagnostics.should eq(fresh.list_of_diagnostics)
        live = session.@kept_state || fail "missing verified program"
        live.program.should be(held.program)
        File.write(setting, "no")
        refused = session.check(request)
        refused.exit_code.should eq(2_u8)
        refused.refusal_reason.should eq("macro-read file #{setting} changed")
        session.@kept_state.should be_nil
        held.program.requires.should be_empty
        rejected = session.check(request)
        rejected.exit_code.should eq(1_u8)
        rejected.list_of_diagnostics.last.message.should eq("wrong mode")
        rejected.list_of_diagnostics.should eq(Crystal::FrontendIncrementalSession.new.check(request).list_of_diagnostics)
        File.write(setting, "on")
        session.check(request).mode.should eq("cold_full")
        recovered = session.check(request)
        recovered.mode.should eq("unchanged")
        recovered.exit_code.should eq(0_u8)
        recovered.list_of_diagnostics.should eq(fresh.list_of_diagnostics)
        replacement = session.@kept_state || fail "missing recovered program"
        replacement.program.same?(held.program).should be_false
      end
    end

    it "refuses a disappeared or replaced manifest directory and recovers from a cold retry" do
      with_tempfile("manifest-ancestry") do |root|
        child = File.join(root, "child")
        Dir.mkdir_p(child)
        entry = File.join(root, "main.cr")
        File.write(File.join(root, "shard.yml"), "version: 2.1.0\n")
        File.write(entry, <<-'CRYSTAL')
          {% raise "stale version" unless `shards version "#{__DIR__}/child"`.strip == "2.1.0" %}
          CRYSTAL
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        session.check(request).mode.should eq("cold_full")
        {false, true}.each do |replace_with_file|
          session.check(request).mode.should eq("unchanged")
          before = session.@kept_state || fail "missing manifest generation"
          before.program.list_of_manifest_directories.should eq(Set{child, root})
          Dir.delete(child)
          File.write(child, "regular file") if replace_with_file
          response = session.check(request)
          response.exit_code.should eq(2_u8)
          response.refused?.should be_true
          response.refusal_reason.should eq("manifest directory #{child} disappeared")
          session.@kept_state.should be_nil
          before.program.list_of_manifest_directories.should be_empty
          before.program.infer_reuse_record.should be_nil

          failed = session.check(request)
          failed.mode.should eq("cold_full")
          failed.exit_code.should eq(1_u8)
          failed.list_of_diagnostics.last.file.should eq(entry)
          failed.list_of_diagnostics.last.message.should eq("cannot resolve shards version from shard.yml in #{child}")
          session.@kept_state.should be_nil
          File.delete(child) if replace_with_file
          Dir.mkdir(child)
          restored = session.check(request)
          restored.exit_code.should eq(0_u8)
          restored.mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
      end
    end

    it "refuses a missing or substituted manifest directory observation before looking on disk" do
      with_tempfile("manifest-evidence") do |root|
        child = File.join(root, "child")
        sibling = File.join(root, "sibling")
        Dir.mkdir_p(child)
        Dir.mkdir(sibling)
        entry = File.join(root, "main.cr")
        File.write(File.join(root, "shard.yml"), "version: 2.1.0\n")
        File.write(entry, <<-'CRYSTAL')
          {{ `shards version "#{__DIR__}/child"`.strip.stringify }}
          CRYSTAL
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session.check(request).ok?.should be_true
        {false, true}.each do |same_size|
          session.check(request).mode.should eq("unchanged")
          kept = session.@kept_state || fail "expected manifest evidence"
          directories = kept.program.list_of_manifest_directories
          directories.should eq(Set{child, root})
          if same_size
            directories.delete(child)
            directories.add(sibling)
          else
            directories.clear
          end
          kept.list_of_manifest_directories.should eq(Set{child, root})
          refused = session.check(request)
          refused.refused?.should be_true
          refused.exit_code.should eq(2_u8)
          refused.refusal_reason.should eq("incomplete frontend evidence")
          session.@kept_state.should be_nil
          directories.should be_empty
          Dir.exists?(child).should be_true
          session.check(request).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
      end
    end

    it "returns the caller and malformed helper on cold and warm JSON checks and survives repair" do
      with_tempfile("editor.cr", "tool.cr", "other.cr") do |entry, helper, dependency|
        File.write(dependency, "VALUE = 1\n")
        File.write(entry, %(require "./other"\n{{ run("./tool") }}\n))
        request = Crystal::FrontendCheckRequest.from_json(%({"entry_filename":#{entry.to_json},"prelude":"empty"}))
        session = Crystal::FrontendIncrementalSession.new
        outer = Crystal::FrontendLocationTable.new
        previous_files = Crystal::VirtualFile.current_program_files
        prefix = "crystal-run-frontend-helper-pid#{Process.pid}-"
        outer.with_active do
          outside_index = outer.file_index("outer.cr")
          {false, true}.each do |warm|
            previous = session.@kept_state
            previous.nil?.should eq(!warm)
            File.write(helper, Bytes[0xff_u8])
            reply = session.check(request)
            response = Crystal::FrontendCheckResponse.from_json(reply.to_json)
            response.exit_code.should eq(1_u8)
            response.refused?.should be_false
            response.mode.should eq(warm ? "incremental_retype" : "cold_full")
            frames = response.list_of_diagnostics
            frames.size.should eq(2)
            frames.first.file.should eq(entry)
            frames.first.line.should eq(2_u32)
            frames.first.message.should eq("error executing macro 'run' for #{helper}")
            frames.last.file.should eq(helper)
            frames.last.line.should eq(1_u32)
            frames.last.column.should eq(1_u32)
            frames.last.message.should eq("malformed UTF-8 source")
            frames.should eq(Crystal::FrontendIncrementalSession.new.check(request).list_of_diagnostics)
            session.@kept_state.should be_nil
            if previous
              previous.program.@host_compiler.should be_nil
              previous.program.infer_reuse_record.should be_nil
              previous.program.requires.should be_empty
            end
            Fiber.current.frontend_location_table.should be(outer)
            outer.filename_at(outside_index).should eq("outer.cr")
            Crystal::VirtualFile.current_program_files.should be(previous_files)
            Dir.children(Dir.tempdir).select(&.starts_with?(prefix)).should be_empty
            File.write(helper, "puts 42\n")
            restored = session.check(request)
            restored.exit_code.should eq(0_u8)
            restored.mode.should eq("cold_full")
            session.check(request).mode.should eq("unchanged")
            Fiber.current.frontend_location_table.should be(outer)
            Crystal::VirtualFile.current_program_files.should be(previous_files)
            Dir.children(Dir.tempdir).select(&.starts_with?(prefix)).should be_empty
          end
        end
      end
    end

    it "restores the session after malformed bytes in the selected prelude" do
      with_tempfile("prelude-main.cr", "custom_prelude.cr") do |entry, prelude|
        File.write(entry, "1\n")
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "./custom_prelude")
        session = Crystal::FrontendIncrementalSession.new
        2_u8.times do
          File.write(prelude, Bytes[0xff_u8])
          result = session.check(request)
          result.exit_code.should eq(1_u8)
          result.list_of_diagnostics.last.file.should eq(prelude)
          result.list_of_diagnostics.last.message.should eq("malformed UTF-8 source")
          session.@kept_state.should be_nil
          File.write(prelude, "")
          session.check(request).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
      end
    end

    it "distinguishes an omitted profile from an explicitly empty triple and rejects empty warning paths" do
      with_tempfile("target-main.cr", "target-profile.json") do |entry, profile|
        File.write(entry, "1\n")
        File.write(profile, %({"target":""}))
        implicit = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        explicit = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty", target: "wasm32-unknown-wasi", target_profile_path: profile)
        empty = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty", target_profile_path: profile)
        session = Crystal::FrontendIncrementalSession.new
        session.check(implicit).target.should eq(Crystal::Config.host_target.to_s)
        session.reset
        session.check(explicit).target.should eq("wasm32-unknown-wasi")
        session.check(explicit).mode.should eq("unchanged")
        invalid = session.check(empty)
        invalid.exit_code.should eq(1_u8)
        invalid.list_of_diagnostics.first.file.should eq(entry)
        invalid.list_of_diagnostics.first.message.should eq("Crystal::Codegen::Target::Error: Invalid target triple: unknown")
        session.@kept_state.should be_nil
        session.check(empty).list_of_diagnostics.should eq(invalid.list_of_diagnostics)
        warning = session.check(Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty", list_of_excluded_warning_paths: ["src", ""]))
        warning.exit_code.should eq(1_u8)
        warning.list_of_diagnostics.first.message.should eq("Crystal::Error: warning exclusion path must not be empty")
        session.@kept_state.should be_nil
        session.check(implicit).mode.should eq("cold_full")
        session.check(implicit).mode.should eq("unchanged")
      end
    end

    it "detects a previously absent higher-priority require root outside the app" do
      with_tempfile("absent-root") do |dir|
        Dir.mkdir_p(dir)
        root = File.realpath(dir)
        app = File.join(root, "app")
        preferred = File.join(root, "preferred")
        fallback = File.join(root, "fallback")
        Dir.mkdir_p(app)
        Dir.mkdir_p(fallback)
        path = File.join(app, "main.cr")
        File.write(path, "require \"dep\"\nanswer\n")
        File.write(File.join(fallback, "empty.cr"), "")
        File.write(File.join(fallback, "dep.cr"), "def answer : Int32\n  1\nend\n")
        past = Time.unix(1_600_000_000)
        {app, fallback}.each { |directory| File.utime(past, past, directory) }

        previous = ENV["CRYSTAL_PATH"]?
        begin
          ENV["CRYSTAL_PATH"] = "#{preferred}:#{fallback}"
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty")
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          Dir.mkdir_p(preferred)
          File.write(File.join(preferred, "dep.cr"), "def answer : Int32\n  \"wrong\"\nend\n")
          session.check(request).refusal_reason.should eq(%(require "dep" resolves to different files))
          cold = session.check(request)
          cold.mode.should eq("cold_full")
          cold.list_of_diagnostics.last.message.should eq("method ::answer must return Int32 but it is returning String")
        ensure
          ENV["CRYSTAL_PATH"] = previous
        end
      end
    end

    it "recomputes the target lib_c root when an earlier target directory appears" do
      with_tempfile("absent-lib-c-root") do |dir|
        Dir.mkdir_p(dir)
        root = File.realpath(dir)
        preferred = File.join(root, "preferred")
        fallback = File.join(root, "fallback")
        first_target = File.join(preferred, "lib_c", "wasm32-wasi")
        last_target = File.join(fallback, "lib_c", "wasm32-wasi")
        Dir.mkdir_p(preferred)
        Dir.mkdir_p(last_target)
        path = File.join(root, "main.cr")
        File.write(path, "require \"answer\"\nanswer\n")
        File.write(File.join(fallback, "empty.cr"), "")
        File.write(File.join(last_target, "answer.cr"), "def answer : Int32\n  1\nend\n")
        previous = ENV["CRYSTAL_PATH"]?
        begin
          ENV["CRYSTAL_PATH"] = "#{preferred}:#{fallback}"
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: path, target: "wasm32-unknown-wasi", prelude: "empty")
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          Dir.mkdir_p(first_target)
          File.write(File.join(first_target, "answer.cr"), "def answer : Int32\n  false\nend\n")
          cold = Crystal::FrontendIncrementalSession.new.check(request)
          cold.status.should eq("error")
          cold.list_of_diagnostics.last.message.should eq("method ::answer must return Int32 but it is returning Bool")
          session.check(request).refusal_reason.should eq("CRYSTAL_PATH changed")
          session.check(request).list_of_diagnostics.should eq(cold.list_of_diagnostics)
        ensure
          ENV["CRYSTAL_PATH"] = previous
        end
      end
    end

    it "invalidates the same relative search path when the working directory changes" do
      with_tempfile("relative-search-root") do |dir|
        Dir.mkdir_p(dir)
        root = File.realpath(dir)
        entry = File.join(root, "main.cr")
        File.write(entry, "require \"answer\"\nanswer\n")
        first = File.join(root, "first")
        second = File.join(root, "second")
        {first, second}.each do |project|
          Dir.mkdir_p(File.join(project, "lib"))
          File.write(File.join(project, "lib", "empty.cr"), "")
        end
        File.write(File.join(first, "lib", "answer.cr"), "def answer : Int32\n  1\nend\n")
        File.write(File.join(second, "lib", "answer.cr"), "def answer : Int32\n  false\nend\n")
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        previous = ENV["CRYSTAL_PATH"]?
        begin
          ENV["CRYSTAL_PATH"] = "lib"
          Dir.cd(first) do
            session.check(request).ok?.should be_true
            session.check(request).mode.should eq("unchanged")
          end
          Dir.cd(second) do
            session.check(request).refusal_reason.should eq("CRYSTAL_PATH changed")
            cold = session.check(request)
            cold.mode.should eq("cold_full")
            cold.list_of_diagnostics.last.message.should eq("method ::answer must return Int32 but it is returning Bool")
          end
          Dir.cd(first) { session.check(request).ok?.should be_true }
        ensure
          ENV["CRYSTAL_PATH"] = previous
        end
      end
    end

    it "rechecks a live macro input across missing, present and removed values" do
      with_tempfile("macro-env.cr") do |entry|
        key = "CRYSTAL_FRONTEND_MACRO_INPUT_428"
        previous = ENV[key]?
        begin
          ENV.delete(key)
          File.write(entry, %({% raise "unexpected input" if env("#{key}") %}\n))
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          session = Crystal::FrontendIncrementalSession.new
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          ENV[key] = "changed"
          session.check(request).refusal_reason.should eq("environment variable #{key} changed")
          session.check(request).list_of_diagnostics.first.message.should eq("unexpected input")
          ENV.delete(key)
          session.check(request).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        ensure
          ENV[key] = previous
        end
      end
    end

    it "compares source bytes when a replacement preserves length, mode and mtime" do
      with_tempfile("preserved-source") do |dir|
        Dir.mkdir_p(dir)
        path = File.join(dir, "main.cr")
        source = "def answer : Int32\n  123\nend\nanswer\n"
        past = Time.unix(1_600_000_000)
        File.write(path, source)
        File.utime(past, past, path)
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty")
        session.check(request).ok?.should be_true
        session.check(request).mode.should eq("unchanged")
        File.write(path, source.sub("123", "\"x\""))
        File.utime(past, past, path)
        result = session.check(request)
        cold = session.check(Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty", forces_full_recheck: true))
        cold.list_of_diagnostics.last.message.should eq("method ::answer must return Int32 but it is returning String")
        result.status.should eq(cold.status)
        result.list_of_diagnostics.last.should eq(cold.list_of_diagnostics.last)
      end
    end

    it "invalidates macro content with the original length and mtime" do
      with_tempfile("preserved-template") do |dir|
        Dir.mkdir_p(dir)
        path = File.join(dir, "main.cr")
        template = File.join(dir, "view.ecr")
        File.write(path, %({% raise "changed" unless read_file(#{template.to_json}) == "one" %}\n))
        past = Time.unix(1_600_000_000)
        File.write(template, "one")
        File.utime(past, past, template)
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty")
        session.check(request).ok?.should be_true
        session.check(request).mode.should eq("unchanged")
        File.write(template, "two")
        File.utime(past, past, template)
        session.check(request).refusal_reason.should eq("macro-read file #{template} changed")
        session.check(request).list_of_diagnostics.last.message.should eq("changed")
      end
    end

    it "invalidates a target profile with the original length and mtime" do
      with_tempfile("preserved-profile") do |dir|
        Dir.mkdir_p(dir)
        path = File.join(dir, "main.cr")
        profile = File.join(dir, "profile.json")
        File.write(path, "1\n")
        past = Time.unix(1_600_000_000)
        text = %({"target":"aarch64-apple-darwin"})
        File.write(profile, text)
        File.utime(past, past, profile)
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty", target_profile_path: profile)
        session.check(request).ok?.should be_true
        session.check(request).mode.should eq("unchanged")
        File.write(profile, text.sub("}", "!"))
        File.utime(past, past, profile)
        session.check(request).refusal_reason.should eq("target profile content changed")
        invalid = session.check(request)
        invalid.status.should eq("error")
        invalid.list_of_diagnostics.should eq([Crystal::FrontendDiagnostic.new(
          file: path, message: "JSON::ParseException: Unexpected char '!' at line 1, column 33")])
      end
    end

    it "replaces retained state on a forced JSON check and drops it on failure" do
      with_tempfile("force-full") do |dir|
        Dir.mkdir_p(dir)
        path = File.join(dir, "main.cr")
        request = Crystal::FrontendCheckRequest.from_json(%({"entry_filename":#{path.to_json},"prelude":"empty"}))
        forced = Crystal::FrontendCheckRequest.from_json(%({"entry_filename":#{path.to_json},"prelude":"empty","force_full":true}))
        session = Crystal::FrontendIncrementalSession.new
        File.write(path, "1\n")
        session.check(request).ok?.should be_true
        session.check(request).mode.should eq("unchanged")
        File.write(path, "def answer : Int32\n  1\nend\nanswer\n")
        refreshed = session.check(forced)
        refreshed.ok?.should be_true
        refreshed.mode.should eq("cold_full")
        session.check(request).mode.should eq("unchanged")
        invalid = Crystal::FrontendCheckRequest.from_json(%({"entry_filename":#{path.to_json},"prelude":"empty","force_full":true,"memory_limit_bytes":-1}))
        rejected = session.check(invalid)
        rejected.status.should eq("error")
        rejected.list_of_diagnostics.should eq([Crystal::FrontendDiagnostic.new(
          file: path, message: "memory_limit_bytes must be between 0 and 4294967295, got -1")])
        session.@kept_state.should be_nil
        session.check(request).mode.should eq("cold_full")
        session.check(request).mode.should eq("unchanged")
        File.write(path, ")\n")
        failed = session.check(forced)
        failed.status.should eq("error")
        failed.mode.should eq("cold_full")
        failed.list_of_diagnostics.should eq([Crystal::FrontendDiagnostic.new(
          file: path, line: 1_u32, column: 1_u32, message: %q[unexpected token: ")"])])
        session.@kept_state.should be_nil
        File.write(path, "1\n")
        session.check(request).mode.should eq("cold_full")
        session.check(request).mode.should eq("unchanged")
      end
    end

    it "refuses reuse when entry_filename changes alone" do
      with_tempfile("incremental-entry-field") do |dir|
        Dir.mkdir_p(dir)
        entry_a = File.join(dir, "a.cr")
        entry_b = File.join(dir, "b.cr")
        File.write(entry_a, "1\n")
        File.write(entry_b, "2\n")

        session = Crystal::FrontendIncrementalSession.new
        session.check(Crystal::FrontendCheckRequest.new(entry_filename: entry_a, prelude: "empty")).ok?.should be_true

        changed = session.check(Crystal::FrontendCheckRequest.new(entry_filename: entry_b, prelude: "empty"))
        changed.refused?.should be_true
        changed.refusal_reason.should eq("entry file changed")
      end
    end

    it "refuses reuse when prelude changes alone" do
      with_tempfile("incremental-prelude-field") do |dir|
        Dir.mkdir_p(dir)
        entry_path = File.join(dir, "app.cr")
        alt_prelude = File.join(dir, "alt_prelude.cr")
        File.write(entry_path, "1\n")
        File.write(alt_prelude, "\n")

        session = Crystal::FrontendIncrementalSession.new
        session.check(Crystal::FrontendCheckRequest.new(entry_filename: entry_path, prelude: "empty")).ok?.should be_true

        changed = session.check(Crystal::FrontendCheckRequest.new(entry_filename: entry_path, prelude: alt_prelude))
        changed.refused?.should be_true
        changed.refusal_reason.should eq("prelude changed")
      end
    end

    it "refuses reuse when list_of_defines changes alone" do
      with_tempfile("incremental-defines-field") do |dir|
        Dir.mkdir_p(dir)
        entry_path = File.join(dir, "app.cr")
        File.write(entry_path, <<-CRYSTAL)
          {% if flag?(:custom_mode) %}
            def active_branch : Int32
              1
            end
          {% else %}
            def active_branch : String
              "off"
            end
          {% end %}
          CRYSTAL

        session = Crystal::FrontendIncrementalSession.new
        warm = session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          prelude: "empty",
          list_of_defines: ["custom_mode"],
        ))
        warm.ok?.should be_true

        changed = session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          prelude: "empty",
          list_of_defines: [] of String,
        ))
        changed.refused?.should be_true
        changed.refusal_reason.should eq("defines changed")
      end
    end

    it "refuses reuse when target changes alone, including clearing an explicit target back to profile or host defaults" do
      with_tempfile("incremental-target-field") do |dir|
        Dir.mkdir_p(dir)
        entry_path = File.join(dir, "app.cr")
        profile_path = File.join(dir, "darwin_profile.json")
        File.write(entry_path, <<-CRYSTAL)
          {% unless flag?(:linux) %}
            {% raise "expected linux target flag" %}
          {% end %}
          CRYSTAL
        File.write(profile_path, %({"target":"aarch64-apple-darwin","list_of_flags":["darwin"]}))

        session = Crystal::FrontendIncrementalSession.new
        explicit_linux = Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          target: "x86_64-unknown-linux-gnu",
          target_profile_path: profile_path,
          prelude: "empty",
        )
        session.check(explicit_linux).ok?.should be_true

        # Clearing `target` to "" resolves `profile_target` ("aarch64-apple-darwin")
        # instead of keeping "x86_64-unknown-linux-gnu", so reuse must be refused.
        cleared_to_profile = Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          target: "",
          target_profile_path: profile_path,
          prelude: "empty",
        )
        refused_profile_fallback = session.check(cleared_to_profile)
        refused_profile_fallback.refused?.should be_true
        refused_profile_fallback.refusal_reason.should eq("target changed")

        # Follow-up full check proves the darwin profile is now active.
        darwin_cold = session.check(cleared_to_profile)
        darwin_cold.ok?.should be_false
        first_diag = darwin_cold.list_of_diagnostics.first?
        first_diag.should_not be_nil
        if diag = first_diag
          diag.message.should eq("expected linux target flag")
        end

        # Also test explicit wasm32 target cleared to "" without a profile (falls back to host target).
        wasm_entry = File.join(dir, "wasm_only.cr")
        File.write(wasm_entry, "1\n")
        session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: wasm_entry,
          target: "wasm32-unknown-wasi",
          prelude: "empty",
        )).ok?.should be_true

        cleared_to_host = session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: wasm_entry,
          target: "",
          prelude: "empty",
        ))
        cleared_to_host.refused?.should be_true
        cleared_to_host.refusal_reason.should eq("target changed")
      end
    end

    it "refuses reuse when target_profile_path changes alone" do
      with_tempfile("incremental-profile-path-field") do |dir|
        Dir.mkdir_p(dir)
        entry_path = File.join(dir, "app.cr")
        profile_a = File.join(dir, "a.json")
        profile_b = File.join(dir, "b.json")
        File.write(entry_path, "1\n")
        File.write(profile_a, %({"target":"aarch64-apple-darwin","list_of_flags":["darwin"]}))
        File.write(profile_b, %({"target":"aarch64-apple-darwin","list_of_flags":["darwin"]}))

        session = Crystal::FrontendIncrementalSession.new
        session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          target_profile_path: profile_a,
          prelude: "empty",
        )).ok?.should be_true

        changed = session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          target_profile_path: profile_b,
          prelude: "empty",
        ))
        changed.refused?.should be_true
        changed.refusal_reason.should eq("target profile changed")
      end
    end

    it "refuses incremental reuse when a target profile is overwritten in place or a wildcard directory gains a file" do
      with_tempfile("incremental-session-profile-and-glob") do |dir|
        models_dir = File.join(dir, "models")
        Dir.mkdir_p(models_dir)
        entry_path = File.join(dir, "app.cr")
        profile_path = File.join(dir, "profile.json")

        File.write(entry_path, <<-CRYSTAL)
          require "./models/*"

          class Box
            def count : Int32
              1
            end
          end

          Box.new.count
          CRYSTAL

        File.write(profile_path, %({"target":"aarch64-apple-darwin","list_of_flags":["darwin"]}))

        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          target_profile_path: profile_path,
          prelude: "empty",
        )

        session.check(request).ok?.should be_true

        # Overwriting the profile at the exact same path with broken JSON must refuse reuse,
        # and the follow-up full check must report a structured error rather than stale success.
        File.write(profile_path, "{")
        broken_profile_reuse = session.check(request)
        broken_profile_reuse.refused?.should be_true
        broken_profile_reuse.refusal_reason.should eq("target profile content changed")

        broken_profile_full = session.check(request)
        broken_profile_full.ok?.should be_false
        broken_profile_full.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
        broken_profile_full.list_of_diagnostics.should eq([Crystal::FrontendDiagnostic.new(
          file: entry_path, message: "JSON::ParseException: Unexpected token: <EOF> at line 1, column 2")])
        session.@kept_state.should be_nil

        # Restore a valid profile, re-warm, and verify adding a new wildcard-matched file refuses reuse.
        File.write(profile_path, %({"target":"aarch64-apple-darwin","list_of_flags":["darwin"]}))
        session.check(request).ok?.should be_true

        File.write(File.join(models_dir, "post.cr"), "class Post\nend\n")
        glob_changed = session.check(request)
        glob_changed.refused?.should be_true
        glob_changed.refusal_reason.should eq(%(require "./models/*" resolves to different files))
      end
    end

    it "refuses reuse when CRYSTAL_PATH changes alone and resolves requires from the reordered roots" do
      with_tempfile("incremental-crystal-path") do |dir|
        lib_a = File.join(dir, "lib_a")
        lib_b = File.join(dir, "lib_b")
        Dir.mkdir_p(lib_a)
        Dir.mkdir_p(lib_b)
        entry_path = File.join(dir, "app.cr")

        File.write(File.join(lib_a, "shared_dep.cr"), <<-CRYSTAL)
          class SharedDep
            def value : Int32
              10
            end
          end
          CRYSTAL

        File.write(File.join(lib_b, "shared_dep.cr"), <<-CRYSTAL)
          class SharedDep
            def value : String
              "from_lib_b"
            end
          end
          CRYSTAL

        File.write(entry_path, <<-CRYSTAL)
          require "shared_dep"

          class Consumer
            def run : Int32
              SharedDep.new.value
            end
          end

          Consumer.new.run
          CRYSTAL

        previous_crystal_path = ENV["CRYSTAL_PATH"]?
        stdlib_src = File.expand_path("src")
        begin
          ENV["CRYSTAL_PATH"] = "#{lib_a}:#{lib_b}:#{stdlib_src}"
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
          )

          warm = session.check(request)
          warm.ok?.should be_true
          warm.mode.should eq("cold_full")

          ENV["CRYSTAL_PATH"] = "#{lib_b}:#{lib_a}:#{stdlib_src}"
          refused = session.check(request)
          refused.refused?.should be_true
          refused.refusal_reason.should eq("CRYSTAL_PATH changed")

          # Fresh check under the new CRYSTAL_PATH resolves `lib_b/shared_dep.cr` (`String`) and fails `Int32`.
          rechecked = session.check(request)
          rechecked.ok?.should be_false
          diagnostic = rechecked.list_of_diagnostics.last
          diagnostic.file.should eq(entry_path)
          diagnostic.line.should eq(4_u32)
          diagnostic.message.should eq("method Consumer#run must return Int32 but it is returning String")
        ensure
          if previous_crystal_path
            ENV["CRYSTAL_PATH"] = previous_crystal_path
          else
            ENV.delete("CRYSTAL_PATH")
          end
        end
      end
    end

    it "invalidates reuse when a nearer shard.yml is created, modified, or deleted along the manifest lookup path" do
      with_tempfile("incremental-shard-manifest-path") do |dir|
        shard_root = File.join(dir, "lib", "example")
        shard_src = File.join(shard_root, "src")
        Dir.mkdir_p(shard_src)

        outer_manifest = File.join(dir, "shard.yml")
        nearer_manifest = File.join(shard_root, "shard.yml")
        version_file = File.join(shard_src, "version.cr")
        entry_path = File.join(dir, "app.cr")

        File.write(outer_manifest, "name: host_app\nversion: 0.1.0\n")
        File.write(version_file, <<-'CRYSTAL')
          module ExampleShard
            {% begin %}
              VERSION = {{ `shards version #{__DIR__}`.strip.stringify }}
            {% end %}
          end
          CRYSTAL

        File.write(entry_path, <<-CRYSTAL)
          require "./lib/example/src/version"
          {% raise "resolved_version=\#{ExampleShard::VERSION.id}" unless ExampleShard::VERSION == "0.1.0" %}
          CRYSTAL

        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          prelude: "empty",
        )

        initial = session.check(request)
        initial.ok?.should be_true
        initial.mode.should eq("cold_full")

        # 1. Creating a nearer `lib/example/shard.yml` must invalidate the negative file check.
        File.write(nearer_manifest, "name: example\nversion: 2.3.4\n")
        created_refusal = session.check(request)
        created_refusal.refused?.should be_true
        created_refusal.refusal_reason.should eq("macro-read file #{nearer_manifest} changed")
        session.@kept_state.should be_nil

        after_create = session.check(request)
        after_create.ok?.should be_false
        after_create.list_of_diagnostics.first.should eq(Crystal::FrontendDiagnostic.new(
          file: entry_path, line: 2_u32, column: 4_u32, size: 5_u32, message: "resolved_version=2.3.4"))

        # Align assertion with 2.3.4 and re-warm.
        File.write(entry_path, <<-CRYSTAL)
          require "./lib/example/src/version"
          {% raise "resolved_version=\#{ExampleShard::VERSION.id}" unless ExampleShard::VERSION == "2.3.4" %}
          CRYSTAL
        session.check(request).ok?.should be_true

        # 2. Modifying the selected nearer `shard.yml` must refuse reuse.
        File.write(nearer_manifest, "name: example\nversion: 2.3.5\n")
        modified_refusal = session.check(request)
        modified_refusal.refused?.should be_true
        modified_refusal.refusal_reason.should eq("macro-read file #{nearer_manifest} changed")
        session.@kept_state.should be_nil

        after_modify = session.check(request)
        after_modify.ok?.should be_false
        after_modify.list_of_diagnostics.first.should eq(Crystal::FrontendDiagnostic.new(
          file: entry_path, line: 2_u32, column: 4_u32, size: 5_u32, message: "resolved_version=2.3.5"))

        # Align assertion with 2.3.5 and re-warm.
        File.write(entry_path, <<-CRYSTAL)
          require "./lib/example/src/version"
          {% raise "resolved_version=\#{ExampleShard::VERSION.id}" unless ExampleShard::VERSION == "2.3.5" %}
          CRYSTAL
        session.check(request).ok?.should be_true

        # 3. Deleting the nearer `shard.yml` must refuse reuse and fall back to outer 0.1.0.
        File.delete(nearer_manifest)
        deleted_refusal = session.check(request)
        deleted_refusal.refused?.should be_true
        deleted_refusal.refusal_reason.should eq("macro-read file #{nearer_manifest} changed")
        session.@kept_state.should be_nil

        after_delete = session.check(request)
        after_delete.ok?.should be_false
        after_delete.list_of_diagnostics.first.should eq(Crystal::FrontendDiagnostic.new(
          file: entry_path, line: 2_u32, column: 4_u32, size: 5_u32, message: "resolved_version=0.1.0"))
      end
    end

    it "validates memory_limit_bytes at smallest valid (0), largest valid (UInt32::MAX), below smallest (-1), and above largest (4 GiB)" do
      with_tempfile("incremental-memory-limit-bounds") do |dir|
        Dir.mkdir_p(dir)
        entry_path = File.join(dir, "app.cr")
        File.write(entry_path, "1\n")

        session = Crystal::FrontendIncrementalSession.new
        begin
          below = session.check(Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
            memory_limit_bytes: -1_i64,
          ))
          below.ok?.should be_false
          below.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
          below_diag = below.list_of_diagnostics.first?
          below_diag.should_not be_nil
          if diag = below_diag
            diag.message.should eq("memory_limit_bytes must be between 0 and 4294967295, got -1")
          end

          above = session.check(Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
            memory_limit_bytes: 4_294_967_296_i64,
          ))
          above.ok?.should be_false
          above.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
          above_diag = above.list_of_diagnostics.first?
          above_diag.should_not be_nil
          if diag = above_diag
            diag.message.should eq("memory_limit_bytes must be between 0 and 4294967295, got 4294967296")
          end

          largest_valid = session.check(Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
            memory_limit_bytes: Crystal::FrontendMemoryLimit::MAX_BYTES.to_i64,
          ))
          largest_valid.ok?.should be_true
          largest_valid.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_OK)

          smallest_valid_reset = session.check(Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
            memory_limit_bytes: Crystal::FrontendMemoryLimit::MIN_BYTES.to_i64,
          ))
          smallest_valid_reset.ok?.should be_true
          smallest_valid_reset.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_OK)
        ensure
          Crystal::FrontendMemoryLimit.reset
        end
      end
    end

    it "refuses empty and missing entry_filename values with exact diagnostics" do
      with_tempfile("incremental-entry-validation") do |dir|
        Dir.mkdir_p(dir)
        session = Crystal::FrontendIncrementalSession.new

        empty_resp = session.check(Crystal::FrontendCheckRequest.new(entry_filename: "", prelude: "empty"))
        empty_resp.ok?.should be_false
        empty_resp.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
        empty_diag = empty_resp.list_of_diagnostics.first?
        empty_diag.should_not be_nil
        if diag = empty_diag
          diag.message.should eq("entry_filename is required")
        end

        missing_path = File.join(dir, "does_not_exist.cr")
        missing_resp = session.check(Crystal::FrontendCheckRequest.new(entry_filename: missing_path, prelude: "empty"))
        missing_resp.ok?.should be_false
        missing_resp.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
        missing_diag = missing_resp.list_of_diagnostics.first?
        missing_diag.should_not be_nil
        if diag = missing_diag
          diag.message.should eq("file '#{missing_path}' does not exist")
        end
      end
    end

    it "enforces MAX_AST_DEPTH on required files during cold checks" do
      with_tempfile("incremental-required-ast-depth") do |dir|
        Dir.mkdir_p(dir)
        entry_path = File.join(dir, "app.cr")
        deep_path = File.join(dir, "deep.cr")
        File.write(entry_path, "require \"./deep\"\n")

        # At exact MAX_AST_DEPTH (127 `&&` operators = depth 128): accepted on cold check.
        File.write(deep_path, "#{build_left_and_source(Crystal::FrontendAstDepth::MAX_AST_DEPTH - 1_u8)}\n")
        session = Crystal::FrontendIncrementalSession.new
        at_limit = session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          prelude: "empty",
        ))
        at_limit.ok?.should be_true
        at_limit.mode.should eq("cold_full")

        # One step deeper (128 `&&` operators = depth 129) in the required file: refused on cold check.
        session.reset
        File.write(deep_path, "#{build_left_and_source(Crystal::FrontendAstDepth::MAX_AST_DEPTH)}\n")
        over_limit = session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          prelude: "empty",
        ))
        over_limit.ok?.should be_false
        over_limit.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
        over_diag = over_limit.list_of_diagnostics.last?
        over_diag.should_not be_nil
        if diag = over_diag
          diag.file.should eq(File.expand_path(deep_path))
          diag.message.should eq("syntax nesting too deep (exceeds #{Crystal::FrontendAstDepth::MAX_AST_DEPTH})")
        end
      end
    end

    it "invalidates empty wildcards when the watched directory disappears and restores" do
      with_tempfile("wild.cr", "wild_models") do |entry, models|
        {"*", "**"}.each do |wildcard|
          Dir.mkdir_p(models)
          File.write(entry, "require \"./wild_models/#{wildcard}\"\n")
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          force = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty", forces_full_recheck: true)
          session = Crystal::FrontendIncrementalSession.new
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          Dir.delete(models)
          warm = session.check(request)
          cold = session.check(force)
          cold.status.should eq("error")
          cold.list_of_diagnostics.last.message.should contain("can't find file './wild_models/#{wildcard}'")
          warm.refused?.should be_true
          warm.refusal_reason.should eq(%(require "./wild_models/#{wildcard}" resolves to different files))
          Dir.mkdir_p(models)
          session.check(request).ok?.should be_true
          session.check(force).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
        end
      end
    end

    it "rechecks a deleted import without inventing a retype or confirmation count" do
      with_tempfile("graph.cr", "gone.cr") do |entry, gone|
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        {false, true}.each do |pause|
          session = Crystal::FrontendIncrementalSession.new
          File.write(gone, "1\n")
          File.write(entry, %(require "./gone"\n))
          session.check(request).mode.should eq("cold_full")
          saved = session.@kept_state || fail "missing original import"
          saved.program.requires.includes?(gone).should be_true
          session.check(request, pause_before_full: pause).mode.should eq("unchanged")
          session.@warm_requests.should eq(1_u8)

          File.delete(gone)
          File.write(entry, "2\n")
          if pause
            handoff = expect_raises(Crystal::FrontendIncrementalSession::ColdPassRequired, "frontend requires a fresh heap") do
              session.check(request, pause_before_full: true)
            end
            handoff.retyped.should(be_nil, "a deleted import must start a cold pass without a confirmation count")
            saved.program.infer_reuse_record.should be_nil
            session.@kept_state.should be_nil
            session.@warm_requests.should eq(0_u8)
            session.retained_location_count.should eq(0_u32)
          end
          recovered = session.check(request)
          recovered.mode.should(eq("cold_full"), "a deleted import requires a cold check of the current entry")
          recovered.retyped_defs_count.should eq(0_u32)
          recovered.exit_code.should eq(0_u8)
          recovered.list_of_diagnostics.should eq(Crystal::FrontendIncrementalSession.new.check(request).list_of_diagnostics)
          saved.program.infer_reuse_record.should be_nil
          current = session.@kept_state || fail "missing current program"
          current.program.should_not be(saved.program)
          current.program.requires.includes?(gone).should be_false
          session.@warm_requests.should eq(0_u8)
          session.check(request, pause_before_full: true).mode.should eq("unchanged")
          session.@warm_requests.should eq(1_u8)
          session.reset
        end
      end
    end

    it "refuses a deleted macro input before switching to the new entry" do
      with_tempfile("graph.cr", "gone.cr") do |entry, gone|
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        File.write(gone, "1\n")
        File.write(entry, %({{ read_file(#{gone.inspect}).size }}\n))
        session.check(request).mode.should eq("cold_full")
        File.delete(gone)
        File.write(entry, "2\n")
        refused = session.check(request, pause_before_full: true)
        refused.exit_code.should eq(2_u8)
        refused.refusal_reason.should eq("macro-read file #{gone} changed")
        session.@kept_state.should be_nil
        session.check(request).mode.should eq("cold_full")
        session.check(request).mode.should eq("unchanged")
      end
    end

    it "pauses a failed profile read or invalid entry before allocating a new program" do
      with_tempfile("retry.cr", "profile.json") do |entry, profile|
        target = %({"target":"wasm32-unknown-wasi"})
        File.write(entry, "true\n")
        File.write(profile, target)
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty", target_profile_path: profile)
        session = Crystal::FrontendIncrementalSession.new
        session.check(request).mode.should eq("cold_full")
        {profile, entry}.each do |path|
          saved = session.@kept_state || fail "missing original program"
          session.check(request, pause_before_full: true).mode.should eq("unchanged")
          if path == profile
            File.delete(profile)
          else
            File.write(entry, Bytes[0xff_u8])
          end
          paused = expect_raises(Crystal::FrontendIncrementalSession::ColdPassRequired, "frontend requires a fresh heap") do
            session.check(request, pause_before_full: true)
          end
          paused.retyped.should(be_nil, "a failed input read must pause without a completed retype")
          session.@kept_state.should be_nil
          session.@warm_requests.should eq(0_u8)
          saved.program.infer_reuse_record.should be_nil
          File.write(profile, target)
          File.write(entry, "true\n")
          session.check(request, confirming: paused.retyped).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
      end
    end

    it "rejects a missing witness before anything on disk changes" do
      with_tempfile("missing.cr", "optional.txt") do |entry, optional|
        File.write(entry, %({% raise "appeared" if file_exists?(#{optional.inspect}) %}\n))
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session.check(request).ok?.should be_true
        4_u8.times do |index|
          kept = session.@kept_state || fail "expected complete generation"
          kept.source_record.existence_by_checked_file[optional].should be_false
          case index
          when 0 then kept.source_record.existence_by_checked_file.delete(optional)
          when 1 then kept.source_record.text_by_filename.delete(entry)
          when 2 then kept.source_record.list_of_requires.clear
          when 3 then kept.file_stamp_by_filename.delete(entry)
          end
          response = session.check(request)
          response.refusal_reason.should eq("incomplete frontend evidence")
          response.exit_code.should eq(2_u8)
          response.refused?.should be_true
          session.@kept_state.should be_nil
          session.check(request).mode.should eq("cold_full")
        end
        File.write(optional, "")
        refused = session.check(request)
        refused.refused?.should be_true
        refused.refusal_reason.should eq("checked file #{optional} existence changed")
        session.@kept_state.should be_nil
        retry_result = session.check(request)
        retry_result.exit_code.should eq(1_u8)
        retry_result.list_of_diagnostics.last.should eq(Crystal::FrontendDiagnostic.new(
          file: entry, line: 1_u32, column: 4_u32, size: 5_u32, message: "appeared"))
      end
    end

    context "at the boundary of a retained generation" do
      it "retires unchanged and equal-content generations on the same request budget as edits" do
        with_tempfile("equal.cr") do |entry|
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          source = "def current : Int32\n  0\nend\ncurrent\n"
          File.write(entry, source)
          session.check(request).ok?.should be_true
          previous = session.@kept_state || fail "missing initial generation"
          1_u16.upto(2_000_u16) do |step|
            File.write(entry, source) if step > 1000
            reply = session.check(request)
            reply.ok?.should be_true
            live = session.@kept_state || fail "lost generation"
            renews = step % 64_u16 == 0
            reply.mode.should eq(renews ? "cold_full" : "unchanged")
            live.program.same?(previous.program).should eq(!renews)
            previous.program.requires.empty?.should eq(renews)
            live.program.requires.empty?.should be_false
            live.source_record.text_by_filename[entry].should eq(source)
            live.locations.entry_count.should eq(previous.locations.entry_count)
            live.cold_pool.size.should eq(previous.cold_pool.size)
            previous = live
          end
        end
      end
    end

    it "excludes warnings under lib/ and /lib CRYSTAL_PATH entries by default, honors list_of_excluded_warning_paths, and refuses reuse when it changes" do
      with_tempfile("incremental-warning-exclusions") do |raw_root_dir|
        Dir.mkdir_p(raw_root_dir)
        root_dir = File.realpath(raw_root_dir)

        app_dir = File.join(root_dir, "app")
        local_lib_dep_dir = File.join(app_dir, "lib", "local_dep")
        custom_warn_dir = File.join(app_dir, "src", "custom_warn")
        ext_lib_dir = File.join(root_dir, "external_shards", "lib")
        ext_dep_dir = File.join(ext_lib_dir, "ext_dep")

        Dir.mkdir_p(local_lib_dep_dir)
        Dir.mkdir_p(custom_warn_dir)
        Dir.mkdir_p(ext_dep_dir)

        File.write(File.join(local_lib_dep_dir, "old_api.cr"), <<-CRYSTAL)
          module LocalDep
            @[Deprecated("use modern_local")]
            def self.legacy_local : Int32
              1
            end

            def self.current_value : Int32
              legacy_local
            end
          end
          CRYSTAL

        File.write(File.join(ext_dep_dir, "old_api.cr"), <<-CRYSTAL)
          module ExtDep
            @[Deprecated("use modern_ext")]
            def self.legacy_ext : Int32
              2
            end

            def self.current_value : Int32
              legacy_ext
            end
          end
          CRYSTAL

        File.write(File.join(custom_warn_dir, "helper.cr"), <<-CRYSTAL)
          module CustomWarn
            @[Deprecated("use modern_custom")]
            def self.legacy_custom : Int32
              3
            end

            def self.current_value : Int32
              legacy_custom
            end
          end
          CRYSTAL

        lib_only_entry = File.join(app_dir, "src", "lib_only.cr")
        File.write(lib_only_entry, <<-CRYSTAL)
          require "../lib/local_dep/old_api"
          require "ext_dep/old_api"

          LocalDep.current_value + ExtDep.current_value
          CRYSTAL

        all_three_entry = File.join(app_dir, "src", "all_three.cr")
        File.write(all_three_entry, <<-CRYSTAL)
          require "../lib/local_dep/old_api"
          require "ext_dep/old_api"
          require "./custom_warn/helper"

          LocalDep.current_value + ExtDep.current_value + CustomWarn.current_value
          CRYSTAL

        stdlib_src = File.expand_path("src")
        previous_crystal_path = ENV["CRYSTAL_PATH"]?
        begin
          ENV["CRYSTAL_PATH"] = "#{stdlib_src}:#{ext_lib_dir}"
          Dir.cd(app_dir) do
            session = Crystal::FrontendIncrementalSession.new

            # Default exclusions suppress warnings under both ./lib and /lib on CRYSTAL_PATH.
            cold_lib_only = session.check(Crystal::FrontendCheckRequest.new(
              entry_filename: lib_only_entry,
              prelude: "empty",
            ))
            cold_lib_only.ok?.should be_true
            cold_lib_only.mode.should eq("cold_full")
            cold_lib_only.warnings_count.should eq(0)

            unchanged_lib_only = session.check(Crystal::FrontendCheckRequest.new(
              entry_filename: lib_only_entry,
              prelude: "empty",
            ))
            unchanged_lib_only.ok?.should be_true
            unchanged_lib_only.mode.should eq("unchanged")

            # Changing only list_of_excluded_warning_paths refuses reuse on its own.
            refused_change = session.check(Crystal::FrontendCheckRequest.new(
              entry_filename: lib_only_entry,
              prelude: "empty",
              list_of_excluded_warning_paths: ["src/custom_warn"],
            ))
            refused_change.refused?.should be_true
            refused_change.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_REFUSED)
            refused_change.refusal_reason.should eq("excluded warning paths changed")

            # Default mode on all_three.cr reports only src/custom_warn (warnings_count == 1).
            warning_request = Crystal::FrontendCheckRequest.new(entry_filename: all_three_entry, prelude: "empty")
            default_all = session.check(warning_request)
            session.@kept_state.should be_nil
            session.check(warning_request).mode.should eq("cold_full")
            default_all.ok?.should be_true
            default_all.warnings_count.should eq(1)

            # Explicit list_of_excluded_warning_paths suppresses src/custom_warn and surfaces
            # both ./lib and /lib CRYSTAL_PATH warnings (warnings_count == 2).
            override_all = Crystal::FrontendIncrementalSession.new.check(Crystal::FrontendCheckRequest.new(
              entry_filename: all_three_entry,
              prelude: "empty",
              list_of_excluded_warning_paths: ["src/custom_warn"],
            ))
            override_all.ok?.should be_true
            override_all.warnings_count.should eq(2)
          end
        ensure
          if previous_crystal_path
            ENV["CRYSTAL_PATH"] = previous_crystal_path
          else
            ENV.delete("CRYSTAL_PATH")
          end
        end
      end
    end

    it "refuses incremental reuse when an ECR.render template changes" do
      with_tempfile("incremental-ecr-template-invalidation") do |dir|
        views_dir = File.join(dir, "views")
        Dir.mkdir_p(views_dir)
        template_path = File.join(views_dir, "greeting.ecr")
        entry_path = File.join(dir, "app.cr")

        File.write(template_path, "Hello <%= user_name %>!\n")
        File.write(entry_path, <<-CRYSTAL)
          require "ecr"

          class GreetingView
            def user_name : String
              "Amber"
            end

            def render : String
              ECR.render(#{template_path.inspect})
            end
          end

          GreetingView.new.render
          CRYSTAL

        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry_path)

        cold = session.check(request)
        cold.ok?.should be_true
        cold.mode.should eq("cold_full")

        unchanged = session.check(request)
        unchanged.ok?.should be_true
        unchanged.mode.should eq("unchanged")

        kept = session.@kept_state || fail "expected a retained ECR invocation"
        helper = kept.source_record.list_of_program_runs.first.filename
        File.write(template_path, "Welcome back, <%= user_name %>!\n")
        after_template_edit = session.check(request)
        after_template_edit.refused?.should be_true
        after_template_edit.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_REFUSED)
        after_template_edit.refusal_reason.should eq("macro program #{helper} output changed")
        session.@kept_state.should be_nil
      end
    end

    it "refuses incremental reuse when a macro backtick command output changes" do
      with_tempfile("incremental-macro-command-invalidation") do |dir|
        Dir.mkdir_p(dir)
        stamp_path = File.join(dir, "stamp.txt")
        entry_path = File.join(dir, "app.cr")

        File.write(stamp_path, "release-1\n")
        File.write(entry_path, <<-CRYSTAL)
          class BuildStamp
            def current : String
              {{ `cat #{Process.quote(stamp_path)}`.strip.stringify }}
            end
          end

          BuildStamp.new.current
          CRYSTAL

        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          prelude: "empty",
        )

        cold = session.check(request)
        cold.ok?.should be_true
        cold.mode.should eq("cold_full")

        unchanged = session.check(request)
        unchanged.ok?.should be_true
        unchanged.mode.should eq("unchanged")

        File.write(stamp_path, "release-2\n")
        after_command_change = session.check(request)
        after_command_change.refused?.should be_true
        after_command_change.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_REFUSED)
        after_command_change.refusal_reason.should eq("macro command `cat #{Process.quote(stamp_path)}` output changed")
      end
    end

    it "refuses incremental reuse when a symlinked directory gains a file matching a wildcard require" do
      with_tempfile("incremental-symlink-wildcard-dir") do |raw_dir|
        Dir.mkdir_p(raw_dir)
        dir = File.realpath(raw_dir)

        stdlib_dir = File.join(dir, "minimal_stdlib")
        real_models_dir = File.join(dir, "real_models")
        app_dir = File.join(dir, "app")
        Dir.mkdir_p(stdlib_dir)
        Dir.mkdir_p(real_models_dir)
        Dir.mkdir_p(app_dir)

        empty_prelude_path = File.join(stdlib_dir, "empty.cr")
        user_model_path = File.join(real_models_dir, "user.cr")
        entry_path = File.join(app_dir, "app.cr")
        symlink_models_path = File.join(app_dir, "models")

        File.write(empty_prelude_path, "")
        File.write(user_model_path, "class UserModel\nend\n")
        File.symlink(real_models_dir, symlink_models_path)
        File.write(entry_path, "require \"./models/*\"\nUserModel.new\n")

        # A backdated directory still requires fresh native wildcard resolution.
        past = Time.utc - 10.seconds
        {empty_prelude_path, stdlib_dir, user_model_path, real_models_dir, entry_path, app_dir}.each do |path|
          File.utime(past, past, path)
        end

        previous_crystal_path = ENV["CRYSTAL_PATH"]?
        begin
          ENV["CRYSTAL_PATH"] = stdlib_dir
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
          )

          cold = session.check(request)
          cold.ok?.should be_true
          cold.mode.should eq("cold_full")

          unchanged = session.check(request)
          unchanged.ok?.should be_true
          unchanged.mode.should eq("unchanged")

          File.write(File.join(real_models_dir, "post.cr"), "class PostModel\nend\n")
          after_add = session.check(request)
          after_add.refused?.should be_true
          after_add.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_REFUSED)
          after_add.refusal_reason.should eq(%(require "./models/*" resolves to different files))
        ensure
          if previous_crystal_path
            ENV["CRYSTAL_PATH"] = previous_crystal_path
          else
            ENV.delete("CRYSTAL_PATH")
          end
        end
      end
    end

    context "just past the boundary of incremental file reads" do
      it "rescues IO::Error on missing and unreadable files, reports diagnostics naming each file, and recovers after restoration" do
        with_tempfile("incremental-io-errors") do |dir|
          Dir.mkdir_p(dir)
          entry_path = File.join(dir, "app.cr")
          helper_a_path = File.join(dir, "helper_a.cr")
          helper_b_path = File.join(dir, "helper_b.cr")
          helper_c_path = File.join(dir, "helper_c.cr")

          helper_a_source = <<-CRYSTAL
            class HelperA
              def val : Int32
                1
              end
            end
            CRYSTAL

          File.write(entry_path, <<-CRYSTAL)
            require "./helper_a"
            require "./helper_b"
            require "./helper_c"
            HelperA.new.val + HelperB.new.val + HelperC.new.val
            CRYSTAL
          File.write(helper_a_path, helper_a_source)
          File.write(helper_b_path, <<-CRYSTAL)
            class HelperB
              def val : Int32
                2
              end
            end
            CRYSTAL
          File.write(helper_c_path, <<-CRYSTAL)
            class HelperC
              def val : Int32
                3
              end
            end
            CRYSTAL

          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
          )

          warm = session.check(request)
          warm.ok?.should be_true
          warm.mode.should eq("cold_full")

          begin
            File.delete(helper_a_path)
            File.chmod(helper_b_path, 0o000)

            resp = session.check(request)
            resp.ok?.should be_false
            resp.refused?.should be_false
            resp.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
            resp.mode.should eq("incremental_retype")
            resp.list_of_diagnostics.any? do |diagnostic|
              diagnostic.file == File.expand_path(helper_a_path) &&
                diagnostic.message.includes?(File.expand_path(helper_a_path)) &&
                diagnostic.message.includes?("File::NotFoundError")
            end.should be_true
            {% if flag?(:unix) %}
              if LibC.getuid != 0
                resp.list_of_diagnostics.any? do |diagnostic|
                  diagnostic.file == File.expand_path(helper_b_path) &&
                    diagnostic.message.includes?(File.expand_path(helper_b_path)) &&
                    diagnostic.message.includes?("File::AccessDeniedError")
                end.should be_true
              end
            {% end %}
            resp.list_of_diagnostics.any? { |diagnostic| diagnostic.file == File.expand_path(helper_c_path) }.should be_false

            File.write(helper_a_path, helper_a_source)
            File.chmod(helper_b_path, 0o644)

            recovered = session.check(request)
            recovered.ok?.should be_true
            recovered.mode.should eq("cold_full")
          ensure
            File.chmod(helper_b_path, 0o644) if File.exists?(helper_b_path)
          end
        end
      end

      it "reports a file-named diagnostic when a backdated required file becomes unreadable (mode 000)" do
        with_tempfile("incremental-unreadable-backdated") do |dir|
          Dir.mkdir_p(dir)
          entry_path = File.join(dir, "app.cr")
          secret_path = File.join(dir, "secret.cr")

          File.write(entry_path, <<-CRYSTAL)
            require "./secret.cr"
            Secret.new.token
            CRYSTAL
          File.write(secret_path, <<-CRYSTAL)
            class Secret
              def token : Int32
                7
              end
            end
            CRYSTAL

          past = Time.utc - 10.seconds
          {entry_path, secret_path}.each do |path|
            File.utime(past, past, path)
          end

          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
          )

          warm = session.check(request)
          warm.ok?.should be_true
          warm.mode.should eq("cold_full")

          begin
            File.chmod(secret_path, 0o000)

            {% if flag?(:unix) %}
              if LibC.getuid != 0
                resp = session.check(request)
                resp.ok?.should be_false
                resp.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
                resp.mode.should eq("incremental_retype")
                diag = resp.list_of_diagnostics.first?
                diag.should_not be_nil
                if diag
                  diag.file.should eq(File.expand_path(secret_path))
                  diag.message.should contain("File::AccessDeniedError")
                  diag.message.should contain(File.expand_path(secret_path))
                end

                File.chmod(secret_path, 0o644)
                recovered = session.check(request)
                recovered.ok?.should be_true
                recovered.mode.should eq("cold_full")
              end
            {% end %}
          ensure
            File.chmod(secret_path, 0o644) if File.exists?(secret_path)
          end
        end
      end
    end
  end
end

private def with_retained_session(& : Crystal::FrontendIncrementalSession, Crystal::FrontendCheckRequest, String ->) : Nil
  with_tempfile("retained-session") do |dir|
    Dir.mkdir_p(dir)
    path = File.join(dir, "main.cr")
    File.write(path, "def answer_428 : Int32\n  1\nend\nanswer_428\n")
    session = Crystal::FrontendIncrementalSession.new
    request = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty")
    session.check(request).ok?.should be_true
    yield session, request, path
  end
end

describe Crystal::FrontendIncrementalSession do
  describe "#reset" do
    it "severs the old program while permitting a fresh check" do
      with_retained_session do |session, request, _path|
        held = session.@kept_state || fail "missing original"
        held.program.requires.empty?.should be_false
        session.reset
        held.program.requires.empty?.should be_true
        held.program.infer_reuse_record.should be_nil
        session.@kept_state.should be_nil
        session.check(request).mode.should eq("cold_full")
        live = session.@kept_state || fail "missing replacement"
        live.program.should_not be(held.program)
        live.program.requires.empty?.should be_false
      end
    end

    context "at the boundary of an empty session" do
      it "is idempotent before the first check" do
        session = Crystal::FrontendIncrementalSession.new
        2_u8.times { session.reset }
        session.retained_location_count.should eq(0_u32)
      end
    end

    context "just past the boundary of a valid request" do
      it "cannot revive an invalid program" do
        with_retained_session do |session, request, path|
          File.write(path, ")\n")
          expected = Crystal::FrontendDiagnostic.new(file: path, line: 1_u32, column: 1_u32, message: %q[unexpected token: ")"])
          failed = session.check(request)
          failed.ok?.should be_false
          failed.list_of_diagnostics.should eq([expected])
          session.@kept_state.should be_nil
          session.reset
          retry_result = session.check(request)
          retry_result.exit_code.should eq(1_u8)
          retry_result.list_of_diagnostics.should eq([expected])
          session.@kept_state.should be_nil
        end
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession do
  describe "#retained_location_count" do
    it "counts the verified generation without adding entries on an unchanged query" do
      with_retained_session do |session, request, _path|
        first = session.@kept_state || fail "expected a current program"
        count = session.retained_location_count
        count.should eq(first.locations.entry_count)
        count.should be > 0_u32
        session.check(request).mode.should eq("unchanged")
        session.retained_location_count.should eq(count)
        current = session.@kept_state || fail "unchanged check dropped its program"
        current.locations.should be(first.locations)
      end
    end

    context "at the boundary of ending a generation" do
      it "starts at zero after reset and counts only the new program" do
        with_retained_session do |session, request, _path|
          first = session.@kept_state || fail "missing first generation"
          initial = session.retained_location_count
          session.reset
          session.retained_location_count.should eq(0_u32)
          session.check(request).mode.should eq("cold_full")
          current = session.@kept_state || fail "missing replacement"
          current.locations.same?(first.locations).should be_false
          session.retained_location_count.should eq(initial)
        end
      end
    end

    context "just past the boundary of complete evidence" do
      it "reports zero on refusal and a fresh count when the input returns" do
        with_retained_session do |session, request, path|
          original = session.retained_location_count
          current = session.@kept_state || fail "missing source evidence"
          current.file_stamp_by_filename.delete(path)
          refused = session.check(request)
          refused.ok?.should be_false
          refused.exit_code.should eq(2_u8)
          refused.refusal_reason.should eq("incomplete frontend evidence")
          session.retained_location_count.should eq(0_u32)
          session.check(request).mode.should eq("cold_full")
          session.retained_location_count.should eq(original)
        end
      end
    end
  end
end

# A refusal must retire its generation before the caller can retry the same bytes.
private def assert_changed_compiler_settings(
  session : Crystal::FrontendIncrementalSession,
  request : Crystal::FrontendCheckRequest,
) : Crystal::FrontendCheckResponse
  prior = session.@kept_state || fail "missing compiler settings"
  changed = session.check(request)
  changed.exit_code.should eq(2_u8)
  changed.refusal_reason.should eq("compiler settings changed")
  session.@kept_state.should be_nil
  prior.program.infer_reuse_record.should be_nil
  retry_result = session.check(request)
  cold = Crystal::FrontendIncrementalSession.new.check(request)
  retry_result.mode.should eq("cold_full")
  retry_result.exit_code.should eq(cold.exit_code)
  retry_result.list_of_diagnostics.should eq(cold.list_of_diagnostics)
  retry_result
end

describe Crystal::FrontendIncrementalSession do
  describe "compiler settings on recheck" do
    it "refuses a different Crystal::PATH even when target expansion preserves all entries" do
      with_tempfile("constant-path") do |dir|
        Dir.mkdir_p(dir)
        root = File.realpath(dir)
        target_dir = File.join(root, "lib_c", "wasm32-wasi")
        Dir.mkdir_p(target_dir)
        File.write(File.join(root, "empty.cr"), "")
        entry = File.join(root, "main.cr")
        File.write(entry, %({% raise "changed source constant" unless Crystal::PATH == #{root.inspect} %}\n))
        with_env("CRYSTAL_PATH": root) do
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty", target: "wasm32-unknown-wasi")
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          kept = session.@kept_state || fail "missing first path"
          ENV["CRYSTAL_PATH"] = "#{root}#{Process::PATH_DELIMITER}#{target_dir}"
          Crystal::CrystalPath.new(codegen_target: kept.program.codegen_target).entries.should eq(kept.program.crystal_path.entries)
          reply = assert_changed_compiler_settings(session, request)
          reply.list_of_diagnostics.last.message.should eq("changed source constant")
        end
      end
    end

    it "refuses a library path change before reusing an exposed constant" do
      with_tempfile("library-path.cr") do |entry|
        File.write(entry, %({% raise "changed library constant" unless Crystal::LIBRARY_PATH == "/one" %}\n))
        with_env("CRYSTAL_LIBRARY_PATH": "/one") do
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          ENV["CRYSTAL_LIBRARY_PATH"] = "/two"
          reply = assert_changed_compiler_settings(session, request)
          reply.list_of_diagnostics.last.message.should eq("changed library constant")
        end
      end
    end

    it "checks the selected regex engine without relying on a prelude environment read" do
      with_tempfile("selected-regex.cr") do |entry|
        File.write(entry, <<-CRYSTAL)
          class Regex
            @[Flags]
            enum Options
              IGNORE_CASE
            end

            def self.new(source : String, options : Options) : Nil
            end
          end
          /(?C1)a/
          CRYSTAL
        with_env("USE_PCRE1": "1") do
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          initial = session.check(request)
          initial.ok?.should be_true, initial.list_of_diagnostics.inspect
          session.check(request).mode.should eq("unchanged")
          ENV.delete("USE_PCRE1")
          reply = assert_changed_compiler_settings(session, request)
          reply.list_of_diagnostics.last.message.should eq("invalid regex for the Mica regex engine: a callout (at 0) is not supported. Build with -Duse_pcre2 to run this pattern on PCRE2. See doc/regex_mica.md for rewrites.")
        end
      end
    end

    it "retains the program when expanded paths and the effective engine are equal" do
      with_tempfile("equivalent-settings.cr") do |entry|
        File.write(entry, "true\n")
        path = Crystal::CrystalPath.default_path
        with_env("CRYSTAL_PATH": path, "CRYSTAL_LIBRARY_PATH": "/one", "USE_PCRE1": "1") do
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty", list_of_defines: ["use_pcre2"])
          session.check(request).ok?.should be_true
          before = session.@kept_state || fail "missing retained settings"
          ENV["CRYSTAL_PATH"] = "#{path}#{Process::PATH_DELIMITER}"
          ENV["CRYSTAL_LIBRARY_PATH"] = "/one#{Process::PATH_DELIMITER}"
          ENV.delete("USE_PCRE1")
          session.check(request).mode.should eq("unchanged")
          current = session.@kept_state || fail "lost equivalent program"
          current.program.should be(before.program)
        end
      end
    end

    it "rechecks the configured default even when the environment selects a fixed source path" do
      with_env("CRYSTAL_PATH": Crystal::CrystalPath.default_path) do
        configured = Crystal::Config.path
        begin
          with_retained_session do |session, request, _path|
            Crystal::Config.path = "#{configured}/different"
            assert_changed_compiler_settings(session, request).ok?.should be_true
          end
        ensure
          Crystal::Config.path = configured
        end
      end
    end

    it "refuses a changed cache constant when the host switches its active directory" do
      with_retained_session do |session, request, _path|
        Crystal::CacheDir.instance.with_throwaway_directory do
          assert_changed_compiler_settings(session, request).ok?.should be_true
        end
        assert_changed_compiler_settings(session, request).ok?.should be_true
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession do
  describe "recheck transitions" do
    it "replaces an unchanged program when the caller forces a full check" do
      with_retained_session do |session, request, path|
        initial = session.@kept_state || fail "missing first generation"
        session.check(request).mode.should eq("unchanged")
        forced = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty", forces_full_recheck: true)
        full = session.check(forced)
        full.exit_code.should eq(0_u8)
        full.mode.should eq("cold_full")
        full.retyped_defs_count.should eq(0_u32)
        initial.program.infer_reuse_record.should be_nil
        replacement = session.@kept_state || fail "missing replacement"
        replacement.program.should_not be(initial.program)
        session.check(request).mode.should eq("unchanged")
      end
    end

    it "replaces the kept program on confirmation and preserves zero through UInt32::MAX" do
      with_retained_session do |session, request, _path|
        {0_u32, 3_u32, UInt32::MAX}.each do |count|
          before = session.@kept_state || fail "missing prior generation"
          confirmed = session.check(request, confirming: count)
          confirmed.exit_code.should eq(0_u8)
          confirmed.mode.should eq("incremental_retype")
          confirmed.retyped_defs_count.should eq(count)
          before.program.infer_reuse_record.should be_nil
          current = session.@kept_state || fail "missing confirmed generation"
          current.program.should_not be(before.program)
          repeated = session.check(request)
          repeated.mode.should eq("unchanged")
          repeated.retyped_defs_count.should eq(0_u32)
        end
      end
    end

    it "pauses a confirmation after retirement and carries the exact count into a new check" do
      with_retained_session do |session, request, _path|
        prior = session.@kept_state || fail "missing prior generation"
        pause = expect_raises(Crystal::FrontendIncrementalSession::ColdPassRequired, "frontend requires a fresh heap") do
          session.check(request, confirming: 7_u32, pause_before_full: true)
        end
        pause.retyped.should eq(7_u32)
        session.@kept_state.should be_nil
        session.retained_location_count.should eq(0_u32)
        prior.program.infer_reuse_record.should be_nil
        resumed = session.check(request, confirming: pause.retyped)
        resumed.mode.should eq("incremental_retype")
        resumed.retyped_defs_count.should eq(7_u32)
        session.check(request).mode.should eq("unchanged")
      end
    end

    it "pauses a changed kept project only when a full pass becomes necessary" do
      with_retained_session do |session, request, path|
        saved = session.@kept_state || fail "missing retained generation"
        session.@warm_requests.should eq(0_u8)
        session.check(request, pause_before_full: true).mode.should eq("unchanged")
        session.@warm_requests.should eq(1_u8)
        File.write(path, "def answer_428 : Int32\n\n  2\nend\nanswer_428\n")
        pause = expect_raises(Crystal::FrontendIncrementalSession::ColdPassRequired, "frontend requires a fresh heap") do
          session.check(request, pause_before_full: true)
        end
        pause.retyped.should be_nil
        session.@kept_state.should be_nil
        saved.program.infer_reuse_record.should be_nil
        session.retained_location_count.should eq(0_u32)
        session.@warm_requests.should eq(0_u8)
        session.check(request).mode.should eq("cold_full")
        session.@warm_requests.should eq(0_u8)
        session.check(request).mode.should eq("unchanged")
        session.@warm_requests.should eq(1_u8)
      end
    end

    it "retires a kept program on an invalid request even with force_full omitted" do
      with_retained_session do |session, request, path|
        {
          {Crystal::FrontendCheckRequest.new, "entry_filename is required"},
          {Crystal::FrontendCheckRequest.new(entry_filename: path, memory_limit_bytes: -1_i64), "memory_limit_bytes must be between 0 and 4294967295, got -1"},
          {Crystal::FrontendCheckRequest.new(entry_filename: path, memory_limit_bytes: 4_294_967_296_i64), "memory_limit_bytes must be between 0 and 4294967295, got 4294967296"},
        }.each do |(invalid, message)|
          kept = session.@kept_state || fail "missing valid generation"
          reply = session.check(invalid)
          reply.exit_code.should eq(1_u8)
          reply.list_of_diagnostics.first.message.should eq(message)
          kept.program.infer_reuse_record.should be_nil
          session.@kept_state.should be_nil
          session.check(request).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
        File.delete(path)
        missing = session.check(request)
        missing.exit_code.should eq(1_u8)
        missing.list_of_diagnostics.first.message.should eq("file '#{path}' does not exist")
        session.@kept_state.should be_nil
      end
    end

    it "renews the retained table after one unaccounted location and preserves the held index" do
      with_retained_session do |session, request, path|
        kept = session.@kept_state || fail "missing retained table"
        session.check(request).mode.should eq("unchanged")
        before = kept.location_count
        label = "#{path}.generated"
        index = kept.locations.file_index(label)
        kept.locations.entry_count.should eq(before + 1_u32)
        kept.locations.filename_at(index).should eq(label)
        session.check(request).mode.should eq("cold_full")
        current = session.@kept_state || fail "missing replacement table"
        current.locations.should_not be(kept.locations)
        current.location_count.should eq(before)
        kept.locations.filename_at(index).should eq(label)
        session.check(request).mode.should eq("unchanged")
      end
    end

    it "restores the cold string pool on the retained program after verification" do
      with_retained_session do |session, request, _path|
        kept = session.@kept_state || fail "missing original pool"
        kept.program.string_pool.should be(kept.cold_pool)
        temporary = StringPool.new
        kept.program.string_pool = temporary
        kept.program.string_pool.should be(temporary)
        session.check(request).mode.should eq("unchanged")
        kept.program.string_pool.should be(kept.cold_pool)
        current = session.@kept_state || fail "missing original program"
        current.program.should be(kept.program)
      end
    end
  end
end

private def optional_recheck_source(filename : String) : String
  %({% read_file?(#{filename.inspect}) %}\n)
end

describe Crystal::FrontendIncrementalSession do
  describe "recheck file and environment errors" do
    it "reports a zero byte in a request path and retires the previous program" do
      with_retained_session do |session, request, path|
        bad_name = "#{path}\0extra"
        invalid = Crystal::FrontendCheckRequest.new(entry_filename: bad_name, prelude: "empty")
        reply = session.check(invalid)
        reply.exit_code.should eq(1_u8)
        reply.list_of_diagnostics.first.file.should eq(bad_name)
        reply.list_of_diagnostics.first.message.should contain("null byte")
        session.@kept_state.should be_nil
        session.check(request).mode.should eq("cold_full")
        session.check(request).mode.should eq("unchanged")
      end
    end

    it "returns a diagnostic for invalid macro and require names on cold and warm checks" do
      with_tempfile("bad-names.cr") do |entry|
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        {
          %q({{ env("a\0b") }}),
          %q({{ file_exists?("a\0b") }}),
          %q(require "a\0b"),
        }.each do |source|
          session = Crystal::FrontendIncrementalSession.new
          File.write(entry, "true\n")
          session.check(request).ok?.should be_true
          File.write(entry, source)
          warm = session.check(request)
          warm.exit_code.should eq(1_u8)
          session.@kept_state.should be_nil
          cold = session.check(request)
          cold.exit_code.should eq(1_u8)
          cold.list_of_diagnostics.should eq(warm.list_of_diagnostics)
          cold.list_of_diagnostics.last.message.should contain("null byte")
          File.write(entry, "true\n")
          session.check(request).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
      end
    end

    it "keeps a failed optional read of an invalid name out of the retained program" do
      with_tempfile("optional-name.cr") do |entry|
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        File.write(entry, %q({% read_file?("a\0b") %}))
        session.check(request).ok?.should be_true
        session.@kept_state.should be_nil
        File.write(entry, "true\n")
        session.check(request).mode.should eq("cold_full")
        session.check(request).mode.should eq("unchanged")
      end
    end

    {% if flag?(:unix) %}
      it "returns an error when the working directory disappears and recovers from the original one" do
        with_retained_session do |session, request, path|
          folder = File.join(File.dirname(path), "detached")
          Dir.mkdir_p(folder)
          original = Dir.current
          begin
            Dir.cd(folder)
            Dir.delete(folder)
            invalid = Crystal::FrontendCheckRequest.new(entry_filename: "main.cr", prelude: "empty")
            reply = session.check(invalid)
            reply.exit_code.should eq(1_u8)
            reply.list_of_diagnostics.first.message.should contain("File::NotFoundError")
            session.@kept_state.should be_nil
          ensure
            Dir.cd(original)
          end
          session.check(request).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
      end

      it "reuses an optional unreadable regular file only until its read result changes" do
        with_tempfile("optional.cr", "observed.txt") do |entry, observed|
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          File.write(observed, "first")
          File.write(entry, optional_recheck_source(observed))
          begin
            File.chmod(observed, 0o000)
            session.check(request).ok?.should be_true
            original = session.@kept_state || fail "missing optional input"
            value = original.source_record.content_by_read_file[observed]
            if LibC.getuid == 0
              value.should eq("first")
            else
              value.should be_nil
            end
            5_u8.times { session.check(request).mode.should eq("unchanged") }
          ensure
            File.chmod(observed, 0o644)
          end
          File.write(observed, "next") if LibC.getuid == 0
          changed = session.check(request)
          changed.exit_code.should eq(2_u8)
          changed.refusal_reason.should eq("macro-read file #{observed} changed")
          session.@kept_state.should be_nil
          session.check(request).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
      end

      it "checks special macro files afresh without claiming that their contents changed" do
        with_tempfile("special-input.cr") do |entry|
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          File.write(entry, optional_recheck_source("/dev/null"))
          3_u8.times do
            result = session.check(request)
            result.exit_code.should eq(0_u8)
            result.mode.should eq("cold_full")
            session.@kept_state.should be_nil
          end
          File.write(entry, "true\n")
          session.check(request).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
      end
    {% end %}
  end
end

# Observe the replay boundary before the outer check restores its own context.
class Crystal::FrontendIncrementalSession
  def replay_helper_for_spec(program : Crystal::Program, run : Crystal::InferReuse::SourceRecord::ProgramRun) : Nil
    check_macro_program_run(program, run)
  end
end

describe Crystal::FrontendIncrementalSession do
  it "restores the caller table and virtual files on successful and interrupted helper replay" do
    with_tempfile("replay.cr", "print_value.cr") do |entry, helper|
      File.write(entry, %({{ run("./print_value") }}\n))
      File.write(helper, "puts 42\n")
      session = Crystal::FrontendIncrementalSession.new
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
      session.check(request).ok?.should be_true
      kept = session.@kept_state || fail "missing recorded helper"
      run = kept.source_record.list_of_program_runs.first
      original = Crystal::VirtualFile.current_program_files
      begin
        kept.locations.with_active do |table|
          Crystal::VirtualFile.current_program_files = kept.program.virtual_files
          caller = Crystal::Location.new(entry, 1, 1)
          session.replay_helper_for_spec(kept.program, run)
          Fiber.current.frontend_location_table.should be(table)
          Crystal::VirtualFile.current_program_files.should be(kept.program.virtual_files)
          caller.filename.should eq(entry)
          File.delete(helper)
          Crystal::VirtualFile.current_program_files = [] of Crystal::VirtualFile
          expect_raises(Crystal::InferReuse::Refusal, "macro program #{helper} failed") do
            session.replay_helper_for_spec(kept.program, run)
          end
          Fiber.current.frontend_location_table.should be(table)
          Crystal::VirtualFile.current_program_files.should be(kept.program.virtual_files)
          caller.filename.should eq(entry)
        end
      ensure
        Crystal::VirtualFile.current_program_files = original
      end
      File.write(helper, "\xff")
      reply = session.check(request)
      reply.exit_code.should eq(1_u8)
      reply.list_of_diagnostics.first.file.should eq(entry)
      reply.list_of_diagnostics.last.file.should eq(helper)
      reply.list_of_diagnostics.last.message.should eq("malformed UTF-8 source")
      Crystal::VirtualFile.current_program_files.should be(original)
    end
  end
end
