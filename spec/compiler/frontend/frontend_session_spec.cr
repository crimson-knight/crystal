require "../spec_helper"
require "../../support/gc_tuning_state"
require "../../../src/compiler/crystal/frontend/target_profile"
require "../../../src/compiler/crystal/frontend/memory_limit"
require "../../../src/compiler/crystal/frontend/ast_depth"
require "../../../src/compiler/crystal/frontend/incremental_session"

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

      it "checks a 1,023-node balanced tree within the allocation budget" do
        fixed_tree = build_balanced_and_tree(10_u8)
        Crystal::FrontendAstDepth.check(Crystal::BoolLiteral.new(true), "/app/warmup.cr")

        before_bytes = GC.stats.total_bytes
        Crystal::FrontendAstDepth.check(fixed_tree, "/app/budget.cr")
        allocated_bytes = GC.stats.total_bytes - before_bytes
        allocated_bytes.should be < 1_024_u64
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
    it "matches a cold check when a changed caller first reaches a changed callee in either order" do
      with_tempfile("simultaneous-edits") do |dir|
        Dir.mkdir_p(dir)
        path = File.join(dir, "app.cr")
        request = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty")
        forced = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty", forces_full_recheck: true)

        {false, true}.each do |reverse|
          session = Crystal::FrontendIncrementalSession.new
          caller = "def caller_428 : Int32\n  1\nend\n"
          callee = "def callee_428 : Int32\n  2\nend\n"
          initial = (reverse ? callee + caller : caller + callee) + "caller_428\n"
          File.write(path, initial)
          session.check(request).ok?.should be_true
          edited = initial.sub("  1", "  callee_428").sub("  2", "  \"bad\"")
          File.write(path, edited)
          incremental = session.check(request)
          cold = session.check(forced)
          cold.status.should eq("error")
          cold.list_of_diagnostics.last.message.should contain("must return Int32")
          incremental.status.should eq(cold.status)
          incremental.list_of_diagnostics.should eq(cold.list_of_diagnostics)

          File.write(path, initial)
          session.check(request).ok?.should be_true
          File.write(path, edited.sub("\"bad\"", "3"))
          valid = session.check(request)
          valid.mode.should eq("incremental_retype")
          valid.ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          File.write(path, edited)
          session.check(request).list_of_diagnostics.last.message.should contain("must return Int32")
        end
      end
    end

    it "protects the exact macro-inspected body while allowing an adjacent unobserved edit" do
      with_tempfile("macro-body-index") do |dir|
        Dir.mkdir_p(dir)
        path = File.join(dir, "main.cr")
        initial = <<-'SOURCE'
          class Observed
            def seen : Int32
              1
            end
          end
          def neighbor : Int32
            2
          end
          {{ Observed.methods.map(&.body.stringify).join("|").size }}
          neighbor
          SOURCE
        File.write(path, initial)
        request = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        session.check(request).ok?.should be_true
        adjacent = initial.sub("  2", "  3")
        File.write(path, adjacent)
        session.check(request).mode.should eq("incremental_retype")
        File.write(path, adjacent.sub("  1", "  4"))
        changed = session.check(request)
        changed.refused?.should be_true
        changed.refusal_reason.should contain("a macro inspected method 'seen'")
        session.check(request).mode.should eq("cold_full")
      end
    end

    it "checks simultaneous changes across files against the new call graph" do
      with_tempfile("cross-file-retype") do |dir|
        Dir.mkdir_p(dir)
        caller = File.join(dir, "main.cr")
        callee = File.join(dir, "dependency.cr")
        request = Crystal::FrontendCheckRequest.new(entry_filename: caller, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        source = "require \"./dependency\"\ndef call_dep : Int32\n  1\nend\ncall_dep\n"
        dependency = "def dependency : Int32\n  2\nend\n"
        File.write(caller, source)
        File.write(callee, dependency)
        session.check(request).ok?.should be_true
        File.write(caller, source.sub("  1", "  dependency"))
        File.write(callee, dependency.sub("  2", "  false"))
        changed = session.check(request)
        changed.status.should eq("error")
        changed.list_of_diagnostics.last.file.should eq(File.expand_path(callee))
        changed.list_of_diagnostics.last.message.should contain("must return Int32")
        cold = Crystal::FrontendIncrementalSession.new.check(request)
        changed.list_of_diagnostics.should eq(cold.list_of_diagnostics)
        File.write(callee, dependency)
        session.check(request).ok?.should be_true
        # The bad definition is now dead. Retyping its old instance alone
        # would reject code that the new program accepts.
        File.write(caller, source)
        File.write(callee, dependency.sub("  2", "  false"))
        session.check(request).ok?.should be_true
        session.check(request).mode.should eq("unchanged")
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
          session.check(request).refusal_reason.should contain("resolves to different files")
          cold = session.check(request)
          cold.mode.should eq("cold_full")
          cold.list_of_diagnostics.last.message.should contain("must return Int32")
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
          cold.list_of_diagnostics.last.message.should contain("must return Int32")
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
            cold.list_of_diagnostics.last.message.should contain("must return Int32")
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
          session.check(request).list_of_diagnostics.first.message.should contain("unexpected input")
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
        cold.list_of_diagnostics.last.message.should contain("must return Int32")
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
        session.check(request).refusal_reason.should contain("macro-read file")
        session.check(request).list_of_diagnostics.last.message.should contain("changed")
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
        session.check(request).status.should eq("error")
      end
    end

    it "keeps location history bounded across growing and shrinking bodies, errors and reset" do
      with_tempfile("location-history") do |dir|
        Dir.mkdir_p(dir)
        path = File.join(dir, "main.cr")
        original = "def first_428 : Int32\n  1\nend\ndef second_428 : Int32\n  2\nend\nfirst_428\nsecond_428\n"
        expanded = original.sub("  1", "  # extra line\n  3")
        File.write(path, original)
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: path, prelude: "empty")
        session.check(request).ok?.should be_true
        retained = session.retained_location_count
        retained.should be > 2_u32
        held = Crystal::Location.new(path, 4, 1)
        before = Crystal::Location.tables
        32.times do |index|
          File.write(path, index.even? ? expanded : original)
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          session.retained_location_count.should eq(retained)
          held.line_number.should eq(4)
          Crystal::Location.tables.first_index_by_file_index.size.should eq(before.first_index_by_file_index.size)
        end
        File.write(path, expanded)
        session.check(request).ok?.should be_true
        File.write(path, expanded.sub("  2", "  \"bad\""))
        diagnostic = session.check(request).list_of_diagnostics.last
        diagnostic.file.should eq(File.expand_path(path))
        diagnostic.line.should eq(5)
        session.retained_location_count.should eq(0_u32)
        File.write(path, original)
        session.check(request).ok?.should be_true
        session.retained_location_count.should eq(retained)
        session.reset
        session.retained_location_count.should eq(0_u32)
        held.filename.should eq(path)
        held.line_number.should eq(4)
        after = Crystal::Location.tables
        after.first_index_by_file_index.size.should eq(before.first_index_by_file_index.size)
        after.list_of_files.size.should eq(before.list_of_files.size)
        after.line_shift_by_file_index.size.should eq(before.line_shift_by_file_index.size)
        File.write(path, original)
        session.check(request).mode.should eq("cold_full")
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
        session.check(invalid).status.should eq("error")
        session.check(request).mode.should eq("cold_full")
        session.check(request).mode.should eq("unchanged")
        File.write(path, ")\n")
        failed = session.check(forced)
        failed.status.should eq("error")
        failed.mode.should eq("cold_full")
        failed.list_of_diagnostics.last.line.should eq(1)
        File.write(path, "1\n")
        session.check(request).mode.should eq("cold_full")
        session.check(request).mode.should eq("unchanged")
      end
    end

    it "runs a cold check, skips unchanged files, incrementally re-types method-body edits, and reports line-numbered diagnostics" do
      with_tempfile("incremental-session") do |dir|
        Dir.mkdir_p(File.join(dir, "controllers"))
        entry_path = File.join(dir, "app.cr")
        controller_path = File.join(dir, "controllers", "home_controller.cr")

        File.write(entry_path, <<-CRYSTAL)
          require "./controllers/home_controller"
          HomeController.new.index
          CRYSTAL

        File.write(controller_path, <<-CRYSTAL)
          class HomeController
            def index : Int32
              1
            end
          end
          CRYSTAL

        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          prelude: "empty",
        )

        cold = session.check(request)
        cold.ok?.should be_true
        cold.mode.should eq("cold_full")
        cold.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_OK)

        unchanged = session.check(request)
        unchanged.ok?.should be_true
        unchanged.mode.should eq("unchanged")
        unchanged.retyped_defs_count.should eq(0)

        # Valid method-body edit keeping the same return type.
        File.write(controller_path, <<-CRYSTAL)
          class HomeController
            def index : Int32
              2
            end
          end
          CRYSTAL

        retyped = session.check(request)
        retyped.ok?.should be_true
        retyped.mode.should eq("incremental_retype")
        retyped.retyped_defs_count.should eq(1)

        # Type error inside the edited method body reports exact file and line.
        File.write(controller_path, <<-CRYSTAL)
          class HomeController
            def index : Int32
              "not_an_int"
            end
          end
          CRYSTAL

        bad_type = session.check(request)
        bad_type.ok?.should be_false
        bad_type.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
        bad_type.mode.should eq("incremental_retype")
        leaf_diag = bad_type.list_of_diagnostics.last?
        leaf_diag.should_not be_nil
        if diag = leaf_diag
          diag.file.should eq(File.expand_path(controller_path))
          diag.line.should eq(2)
          diag.message.should contain("must return Int32")
        end
      end
    end

    it "reports syntax errors directly on incremental edits and refuses structural method additions" do
      with_tempfile("incremental-session-boundaries") do |dir|
        Dir.mkdir_p(dir)
        entry_path = File.join(dir, "app.cr")
        File.write(entry_path, <<-CRYSTAL)
          class Greeter
            def greet : Int32
              10
            end
          end

          Greeter.new.greet
          CRYSTAL

        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(
          entry_filename: entry_path,
          prelude: "empty",
        )

        session.check(request).ok?.should be_true

        # Structural edit (adding a new method) is one step outside method-body-only reuse.
        File.write(entry_path, <<-CRYSTAL)
          class Greeter
            def greet : Int32
              10
            end

            def extra : Int32
              20
            end
          end

          Greeter.new.greet
          CRYSTAL

        refused = session.check(request)
        refused.refused?.should be_true
        refused.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_REFUSED)
        refused.refusal_reason.should contain("added or removed methods")

        # Next check runs a clean cold_full pass, then catches a syntax error on edit.
        recovered = session.check(request)
        recovered.ok?.should be_true
        recovered.mode.should eq("cold_full")

        File.write(entry_path, "class Greeter\n  def greet : Int32\n    )\n  end\nend\n")
        syntax_err = session.check(request)
        syntax_err.ok?.should be_false
        syntax_err.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
        first_diag = syntax_err.list_of_diagnostics.first?
        first_diag.should_not be_nil
        if diag = first_diag
          diag.file.should eq(File.expand_path(entry_path))
          diag.line.should eq(3)
        end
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
          diag.message.should contain("expected linux target flag")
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

        # Restore a valid profile, re-warm, and verify adding a new wildcard-matched file refuses reuse.
        File.write(profile_path, %({"target":"aarch64-apple-darwin","list_of_flags":["darwin"]}))
        session.check(request).ok?.should be_true

        File.write(File.join(models_dir, "post.cr"), "class Post\nend\n")
        glob_changed = session.check(request)
        glob_changed.refused?.should be_true
        glob_changed.refusal_reason.should contain("resolves to different files")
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
          leaf_diag = rechecked.list_of_diagnostics.last?
          leaf_diag.should_not be_nil
          if diag = leaf_diag
            diag.message.should contain("must return Int32")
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

        after_create = session.check(request)
        after_create.ok?.should be_false
        create_diag = after_create.list_of_diagnostics.first?
        create_diag.should_not be_nil
        if diag = create_diag
          diag.message.should contain("resolved_version=2.3.4")
        end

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

        after_modify = session.check(request)
        after_modify.ok?.should be_false
        modify_diag = after_modify.list_of_diagnostics.first?
        modify_diag.should_not be_nil
        if diag = modify_diag
          diag.message.should contain("resolved_version=2.3.5")
        end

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

        after_delete = session.check(request)
        after_delete.ok?.should be_false
        delete_diag = after_delete.list_of_diagnostics.first?
        delete_diag.should_not be_nil
        if diag = delete_diag
          diag.message.should contain("resolved_version=0.1.0")
        end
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
            memory_limit_bytes: Crystal::FrontendMemoryLimit::MAX_BYTES,
          ))
          largest_valid.ok?.should be_true
          largest_valid.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_OK)

          smallest_valid_reset = session.check(Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
            memory_limit_bytes: Crystal::FrontendMemoryLimit::MIN_BYTES,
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
          diag.message.should contain("syntax nesting too deep (exceeds #{Crystal::FrontendAstDepth::MAX_AST_DEPTH})")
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
          warm.refusal_reason.should contain("wild_models/#{wildcard}")
          Dir.mkdir_p(models)
          session.check(request).ok?.should be_true
          session.check(force).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
        end
      end
    end

    it "checks a deleted import against the current entry in either discovery order" do
      with_tempfile("graph.cr", "gone.cr") do |entry, gone|
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        { %(require "./gone"\n), %({{ read_file(#{gone.inspect}).size }}\n) }.each do |read|
          session = Crystal::FrontendIncrementalSession.new
          File.write(gone, "1\n")
          File.write(entry, read)
          session.check(request).ok?.should be_true
          File.delete(gone)
          File.write(entry, "2\n")
          result = session.check(request)
          if result.refused?
            session.@kept_state.should be_nil
            result = session.check(request)
          end
          result.ok?.should be_true
          result.list_of_diagnostics.should eq(Crystal::FrontendIncrementalSession.new.check(request).list_of_diagnostics)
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
          response.refusal_reason.should contain("incomplete")
          session.@kept_state.should be_nil
          session.check(request).mode.should eq("cold_full")
        end
        File.write(optional, "")
        session.check(request).refused?.should be_true
        session.check(request).list_of_diagnostics.last.message.should contain("appeared")
      end
    end

    it "rotates the entire graph on warm request 64 with current literal values in both specializations" do
      with_tempfile("rotate.cr") do |entry|
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        source = "def number(arg) : Int32\n  0\nend\nnumber(1)\nnumber(true)\n"
        File.write(entry, source)
        session.check(request).ok?.should be_true
        original = session.@kept_state || fail "missing original"
        1.upto(65) do |step|
          File.write(entry, source.sub("  0", "  #{step}"))
          checked = session.check(request)
          checked.mode.should eq("incremental_retype")
          checked.retyped_defs_count.should eq(2_u32)
          live = session.@kept_state || fail "missing replacement"
          live.program.same?(original.program).should eq(step < 64)
          live.root_node.same?(original.root_node).should eq(step < 64)
          live.source_record.same?(original.source_record).should eq(step < 64)
          live.cold_pool.same?(original.cold_pool).should eq(step < 64)
          live.locations.same?(original.locations).should eq(step < 64)
          live.file_stamp_by_filename.same?(original.file_stamp_by_filename).should eq(step < 64)
          next unless step <= 3 || step.in?(9, 10, 63, 64, 65)
          reference = Crystal::FrontendIncrementalSession.new
          reference.check(request).ok?.should be_true
          cold = reference.@kept_state || fail "missing cold graph"
          literal_snapshots(live.program).should eq(literal_snapshots(cold.program))
          literal_snapshots(live.program).size.should eq(3)
          literal_snapshots(live.program).each { |item| item[0].should eq(step.to_s) }
        end
        File.write(entry, source.sub("  0", "  9"))
        session.check(request).ok?.should be_true
        latest = session.@kept_state || fail "missing narrowed literal"
        literal_snapshots(latest.program).each { |item| item[0].should eq("9") }
      end
    end

    it "retires unchanged and equal-content generations on the same request budget as edits" do
      with_tempfile("equal.cr") do |entry|
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        source = "def current : Int32\n  0\nend\ncurrent\n"
        File.write(entry, source)
        session.check(request).ok?.should be_true
        previous = session.@kept_state || fail "missing initial generation"
        1.upto(2000) do |step|
          File.write(entry, source) if step > 1000
          reply = session.check(request)
          reply.ok?.should be_true
          live = session.@kept_state || fail "lost generation"
          live.program.same?(previous.program).should eq(step % 64 != 0)
          live.source_record.text_by_filename[entry].should eq(source)
          live.locations.entry_count.should eq(previous.locations.entry_count)
          live.cold_pool.size.should eq(previous.cold_pool.size)
          previous = live
        end
      end
    end

    it "drops the unreachable tail after the first of two sequential edits" do
      with_tempfile("reachability.cr") do |entry|
        source = "def leaf : Int32\n  1\nend\ndef middle : Int32\n  leaf\nend\ndef root : Int32\n  middle\nend\nroot\n"
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        File.write(entry, source)
        session.check(request).ok?.should be_true
        disconnected = source.sub("  middle", "  2")
        File.write(entry, disconnected)
        session.check(request).ok?.should be_true
        session.check(request).mode.should eq("unchanged")
        File.write(entry, disconnected.sub("  1", "  false"))
        hidden = session.check(request)
        cold = Crystal::FrontendIncrementalSession.new.check(request)
        cold.ok?.should be_true
        hidden.status.should eq(cold.status)
        hidden.list_of_diagnostics.should eq(cold.list_of_diagnostics)
        session.check(request).mode.should eq("unchanged")
        File.write(entry, source.sub("  1", "  false"))
        reachable = session.check(request)
        reachable.status.should eq("error")
        reachable.list_of_diagnostics.last.message.should contain("must return Int32")
        reachable.list_of_diagnostics.last.should eq(Crystal::FrontendIncrementalSession.new.check(request).list_of_diagnostics.last)
      end
    end

    it "rebases on each new symbol while keeping numeric edits incremental" do
      with_tempfile("symbols.cr") do |entry|
        source = "def state : Symbol\n  :original\nend\nstate\n"
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        File.write(entry, source)
        session.check(request).ok?.should be_true
        kept = session.@kept_state || fail "missing symbol program"
        original = kept.program.symbols
        original.includes?("original").should be_true
        count = original.size.to_u32
        16_u8.times do |index|
          current = "state_#{index}"
          File.write(entry, source.sub("original", current))
          checked = session.check(request)
          checked.ok?.should be_true
          latest = session.@kept_state || fail "lost symbol program"
          latest.program.symbols.size.to_u32.should eq(count)
          latest.program.symbols.includes?(current).should be_true
          latest.program.symbols.includes?("original").should be_false
          session.check(request).mode.should eq("unchanged")
        end
        File.write(entry, source)
        session.check(request).ok?.should be_true
        restored = session.@kept_state || fail "missing restored program"
        restored.program.symbols.size.to_u32.should eq(count)
        restored.program.symbols.includes?("original").should be_true
        session.reset
        session.@kept_state.should be_nil
      end
    end

    it "retires each caller of a surviving recursive cycle after retyping" do
      with_tempfile("recursion.cr") do |entry|
        source = "def descend(n : Int32, stop : Bool) : Int32\n  stop ? n : descend(n, true)\nend\ndef invoke : Int32\n  descend(1, false)\nend\ninvoke\n"
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        File.write(entry, source)
        session.check(request).ok?.should be_true
        kept = session.@kept_state || fail "missing recursive program"
        cleanup = kept.program.cleanup_transformer
        targets = cleanup.@pending_callees
        recursive = targets.values.find { |item| item.name == "descend" } || fail "expected pending recursion"
        24_u8.times do |index|
          File.write(entry, source.sub("descend(1, false)", "descend(#{index + 2_u8}, false)"))
          session.check(request).mode.should eq("incremental_retype")
          callers = cleanup.@pending_callers[recursive]
          callers.size.should eq(1)
          targets[callers.first].should be(recursive)
          targets[recursive].should be(recursive)
        end
      end
    end

    it "retires only the replaced virtual call and keeps later dispatch live" do
      with_tempfile("dispatch.cr") do |entry|
        source = <<-'CRYSTAL'
          abstract class DispatchBase
            abstract def value(n : Int32) : Int32
          end
          class DispatchLeft < DispatchBase
            def value(n : Int32) : Int32
              n
            end
          end
          class DispatchRight < DispatchBase
            def value(n : Int32) : Int32
              n
            end
          end
          def pick(flag : Bool) : DispatchBase
            flag ? DispatchLeft.new : DispatchRight.new
          end
          def dispatch(flag : Bool) : Int32
            pick(flag).value(0)
          end
          dispatch(true)
          CRYSTAL
        File.write(entry, source)
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        cold = session.check(request)
        cold.ok?.should(be_true, cold.list_of_diagnostics.to_s)
        kept = session.@kept_state || fail "missing typed program"
        base = kept.program.types["DispatchBase"]
        fail "expected a class" unless base.is_a?(Crystal::NonGenericClassType)
        observers = base.@subclass_observers || fail "expected virtual dispatch"
        observers.size.should eq(1)
        current = observers.first
        current.subclass_notifier.should be(base)
        32_u8.times do |index|
          File.write(entry, source.sub("value(0)", "value(#{index + 1_u8})"))
          result = session.check(request)
          result.mode.should(eq("incremental_retype"), result.refusal_reason)
          observers.size.should eq(1)
          current.subclass_notifier.should be_nil
          observers.first.should_not be(current)
          current = observers.first
          current.subclass_notifier.should be(base)
        end
        base.notify_subclass_added
        observers.size.should eq(1)
        observers.first.should be(current)
        File.write(entry, source.sub("value(0)", "value(false)"))
        changed = session.check(request)
        changed.status.should eq("error")
        changed.list_of_diagnostics.last.message.should contain("Int32")
        session.check(request).list_of_diagnostics.should eq(changed.list_of_diagnostics)
      end
    end

    it "retires the previous parser pool across new local spellings" do
      with_tempfile("rename.cr") do |entry|
        initial = "def answer : Int32\n  original = 42\n  original\nend\nanswer\n"
        File.write(entry, initial)
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session.check(request).ok?.should be_true
        kept = session.@kept_state || fail "missing typed program"
        pool = kept.program.string_pool
        count = pool.size.to_u32
        original = pool.get?("original".to_slice) || fail "missing original"
        previous = kept
        previous_spelling = "original"
        128_u8.times do |index|
          local = "local_#{index}"
          File.write(entry, "def answer : Int32\n  #{local} = 42\n  #{local}\nend\nanswer\n")
          session.check(request).mode.should eq("incremental_retype")
          active = session.@kept_state || fail "missing live program"
          active.program.should_not be(previous.program)
          active.cold_pool.should_not be(previous.cold_pool)
          active.program.string_pool.should be(active.cold_pool)
          active.cold_pool.size.to_u32.should eq(count)
          active.cold_pool.get?(local.to_slice).should eq(local)
          active.cold_pool.get?(previous_spelling.to_slice).should be_nil
          previous.program.requires.empty?.should be_true
          previous.program.infer_reuse_record.should be_nil
          previous_spelling = local
          previous = active
          pool.size.to_u32.should eq(count)
          pool.get?(local.to_slice).should be_nil
          pool.get?("original".to_slice).should be(original)
        end
        File.write(entry, initial)
        session.check(request).mode.should eq("incremental_retype")
        restored = session.@kept_state || fail "missing restored program"
        restored.cold_pool.get?("original".to_slice).should eq(original)
        restored.cold_pool.get?(previous_spelling.to_slice).should be_nil
        restored.cold_pool.size.to_u32.should eq(count)
        pool.size.to_u32.should eq(count)
        session.check(request).mode.should eq("unchanged")
      end
    end

    it "keeps replaced definition bookkeeping empty and live heap flat across 1,000 consecutive edits" do
      with_gc_tuning_state_restored do
        with_tempfile("incremental-1000-edits") do |dir|
          Dir.mkdir_p(dir)
          entry_path = File.join(dir, "app.cr")
          controller_path = File.join(dir, "controller.cr")

          File.write(entry_path, <<-CRYSTAL)
            require "./controller"
            CounterController.new.current
            CRYSTAL

          File.write(controller_path, "class CounterController\n  def base_offset : Int32\n    10\n  end\n\n  def current : Int32\n    base_offset + 0\n  end\nend\n")

          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(
            entry_filename: entry_path,
            prelude: "empty",
          )

          cold = session.check(request)
          cold.ok?.should be_true
          cold.mode.should eq("cold_full")
          session.retained_replaced_def_ids_count.should eq(0)
          baseline_cleanup_defs = session.retained_cleanup_defs_count

          baseline_location_count = session.retained_location_count
          baseline_locations = Crystal::Location.tables
          live_at_100 = 0_u64
          1.upto(1000) do |step|
            File.write(controller_path, "class CounterController\n  def base_offset : Int32\n    10\n  end\n\n  def current : Int32\n    base_offset + #{step}\n  end\nend\n")
            response = session.check(request)
            response.ok?.should(be_true, "step=#{step} status=#{response.status} mode=#{response.mode} reason=#{response.refusal_reason} diags=#{response.list_of_diagnostics}")
            response.mode.should eq("incremental_retype")
            response.retyped_defs_count.should eq(1)
            session.retained_replaced_def_ids_count.should eq(0)
            session.retained_cleanup_defs_count.should eq(baseline_cleanup_defs)

            if step == 100
              # Closed `File` handles from `File.write` carry a Boehm GC finalizer,
              # so the first `GC.collect` runs finalizers while keeping their 32 KiB
              # `IO::Buffered` buffers marked; subsequent cycles reclaim them.
              3.times { GC.collect }
              stats_100 = GC.stats
              live_at_100 = stats_100.heap_size &- stats_100.free_bytes
            end
          end

          3.times { GC.collect }
          session.retained_location_count.should eq(baseline_location_count)
          final_locations = Crystal::Location.tables
          final_locations.list_of_files.size.should eq(baseline_locations.list_of_files.size)
          final_locations.first_index_by_file_index.size.should eq(baseline_locations.first_index_by_file_index.size)
          stats_1000 = GC.stats
          live_at_1000 = stats_1000.heap_size &- stats_1000.free_bytes
          # Post-finalizer live bytes (`heap_size - free_bytes`) across 900 full
          # method-body re-types must remain flat within 16 MiB.
          live_at_1000.should be <= (live_at_100 + 16_u64 * 1024_u64 * 1024_u64)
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

        File.write(template_path, "Welcome back, <%= user_name %>!\n")
        after_template_edit = session.check(request)
        after_template_edit.refused?.should be_true
        after_template_edit.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_REFUSED)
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
        after_command_change.refusal_reason.should contain("macro command")
      end
    end

    it "enforces MAX_AST_DEPTH on macro expansions and incremental method-body edits" do
      with_tempfile("incremental-macro-and-edit-ast-depth") do |dir|
        Dir.mkdir_p(dir)
        macro_entry = File.join(dir, "macro_depth.cr")

        # Macro expansion at exact MAX_AST_DEPTH (127 `&&` operators = depth 128) succeeds.
        File.write(macro_entry, <<-CRYSTAL)
          macro emit_chain(ops)
            {% for i in 0...ops %}true && {% end %}true
          end

          emit_chain(#{Crystal::FrontendAstDepth::MAX_AST_DEPTH - 1_u8})
          CRYSTAL

        macro_session = Crystal::FrontendIncrementalSession.new
        macro_at_limit = macro_session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: macro_entry,
          prelude: "empty",
        ))
        macro_at_limit.ok?.should be_true
        macro_at_limit.mode.should eq("cold_full")

        # Macro expansion one step deeper (128 `&&` operators = depth 129) fails in parse_macro_source.
        macro_session.reset
        File.write(macro_entry, <<-CRYSTAL)
          macro emit_chain(ops)
            {% for i in 0...ops %}true && {% end %}true
          end

          emit_chain(#{Crystal::FrontendAstDepth::MAX_AST_DEPTH})
          CRYSTAL

        macro_over_limit = macro_session.check(Crystal::FrontendCheckRequest.new(
          entry_filename: macro_entry,
          prelude: "empty",
        ))
        macro_over_limit.ok?.should be_false
        macro_over_limit.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
        macro_diag = macro_over_limit.list_of_diagnostics.last?
        macro_diag.should_not be_nil
        if diag = macro_diag
          diag.file.should eq(File.expand_path(macro_entry))
          diag.message.should contain("syntax nesting too deep (exceeds #{Crystal::FrontendAstDepth::MAX_AST_DEPTH})")
        end

        # Incremental method-body edit: ClassDef (depth 1) -> Def (depth 2) -> body root (depth 3).
        edit_entry = File.join(dir, "edit_app.cr")
        box_path = File.join(dir, "depth_box.cr")
        File.write(edit_entry, "require \"./depth_box\"\nDepthBox.new.ok?\n")
        File.write(box_path, "class DepthBox\n  def ok? : Bool\n    true\n  end\nend\n")

        edit_session = Crystal::FrontendIncrementalSession.new
        edit_request = Crystal::FrontendCheckRequest.new(
          entry_filename: edit_entry,
          prelude: "empty",
        )
        warm = edit_session.check(edit_request)
        warm.ok?.should be_true
        warm.mode.should eq("cold_full")

        # Exact MAX_AST_DEPTH inside ClassDef + Def (`MAX_AST_DEPTH - 3_u8` `&&` operators = depth 128) retypes cleanly.
        File.write(box_path, "class DepthBox\n  def ok? : Bool\n    #{build_left_and_source(Crystal::FrontendAstDepth::MAX_AST_DEPTH - 3_u8)}\n  end\nend\n")
        edit_at_limit = edit_session.check(edit_request)
        edit_at_limit.ok?.should be_true
        edit_at_limit.mode.should eq("incremental_retype")
        edit_at_limit.retyped_defs_count.should eq(1)

        # One step deeper (`MAX_AST_DEPTH - 2_u8` `&&` operators = depth 129) fails incremental parse with exact message.
        File.write(box_path, "class DepthBox\n  def ok? : Bool\n    #{build_left_and_source(Crystal::FrontendAstDepth::MAX_AST_DEPTH - 2_u8)}\n  end\nend\n")
        edit_over_limit = edit_session.check(edit_request)
        edit_over_limit.ok?.should be_false
        edit_over_limit.mode.should eq("incremental_retype")
        edit_over_limit.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_ERROR)
        edit_diag = edit_over_limit.list_of_diagnostics.last?
        edit_diag.should_not be_nil
        if diag = edit_diag
          diag.file.should eq(File.expand_path(box_path))
          diag.message.should contain("syntax nesting too deep (exceeds #{Crystal::FrontendAstDepth::MAX_AST_DEPTH})")
        end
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
          after_add.refusal_reason.should contain("resolves to different files")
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
            resp.list_of_diagnostics.any? do |d|
              d.file == File.expand_path(helper_a_path) &&
                d.message.includes?(File.expand_path(helper_a_path)) &&
                d.message.includes?("File::NotFoundError")
            end.should be_true
            {% if flag?(:unix) %}
              if LibC.getuid != 0
                resp.list_of_diagnostics.any? do |d|
                  d.file == File.expand_path(helper_b_path) &&
                    d.message.includes?(File.expand_path(helper_b_path)) &&
                    d.message.includes?("File::AccessDeniedError")
                end.should be_true
              end
            {% end %}
            resp.list_of_diagnostics.any? { |d| d.file == File.expand_path(helper_c_path) }.should be_false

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

    context "at the boundary of incremental file reads" do
      it "handles an empty required file on incremental checks and refuses cleanly when a file is truncated to empty" do
        with_tempfile("incremental-empty-file") do |dir|
          Dir.mkdir_p(dir)
          entry_path = File.join(dir, "app.cr")
          empty_path = File.join(dir, "empty_file.cr")
          box_path = File.join(dir, "box.cr")

          File.write(entry_path, <<-CRYSTAL)
            require "./empty_file"
            require "./box"
            Box.new.count
            CRYSTAL
          File.write(empty_path, "")
          File.write(box_path, <<-CRYSTAL)
            class Box
              def count : Int32
                1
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

          unchanged = session.check(request)
          unchanged.ok?.should be_true
          unchanged.mode.should eq("unchanged")

          File.write(box_path, <<-CRYSTAL)
            class Box
              def count : Int32
                2
              end
            end
            CRYSTAL
          edited = session.check(request)
          edited.ok?.should be_true
          edited.mode.should eq("incremental_retype")
          edited.retyped_defs_count.should eq(1)

          File.write(box_path, "")
          truncated = session.check(request)
          truncated.refused?.should be_true
          truncated.exit_code.should eq(Crystal::FrontendCheckResponse::EXIT_REFUSED)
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
  describe "#retained_location_count" do
    it "starts without a location table" do
      Crystal::FrontendIncrementalSession.new.retained_location_count.should eq(0_u32)
    end

    context "at the boundary of packed columns" do
      it "keeps the newline at column 65535 inline and rebases the first overflow" do
        with_retained_session do |session, request, path|
          baseline = session.retained_location_count
          File.write(path, "def answer_428 : Int32\n#{" " * 65_533}2\nend\nanswer_428\n")
          session.check(request).mode.should eq("incremental_retype")
          session.retained_location_count.should eq(baseline)
          File.write(path, "def answer_428 : Int32\n#{" " * 65_534}3\nend\nanswer_428\n")
          rebased = session.check(request)
          rebased.ok?.should be_true
          rebased.mode.should eq("cold_full")
          session.retained_location_count.should be > baseline
          session.check(request).mode.should eq("unchanged")
          session.reset
          session.retained_location_count.should eq(0_u32)
        end
      end
    end

    context "just past the boundary of a valid edit" do
      it "releases the table after the first syntax error" do
        with_retained_session do |session, request, path|
          File.write(path, ")")
          session.check(request).ok?.should be_false
          session.retained_location_count.should eq(0_u32)
        end
      end
    end
  end

  describe "#retained_replaced_def_ids_count" do
    it "starts at zero" do
      Crystal::FrontendIncrementalSession.new.retained_replaced_def_ids_count.should eq(0_u32)
    end

    context "at the boundary of one replacement" do
      it "drops the previous definition as soon as retyping completes" do
        with_retained_session do |session, request, path|
          File.write(path, "def answer_428 : Int32\n  2\nend\nanswer_428\n")
          session.check(request).retyped_defs_count.should eq(1_u32)
          session.retained_replaced_def_ids_count.should eq(0_u32)
        end
      end
    end

    context "just past the boundary of a valid replacement" do
      it "discards replacement IDs after a type error" do
        with_retained_session do |session, request, path|
          File.write(path, "def answer_428 : Int32\n  true\nend\nanswer_428\n")
          session.check(request).ok?.should be_false
          session.retained_replaced_def_ids_count.should eq(0_u32)
        end
      end
    end
  end

  describe "#retained_cleanup_defs_count" do
    it "starts empty" do
      Crystal::FrontendIncrementalSession.new.retained_cleanup_defs_count.should eq(0_u32)
    end

    context "at the boundary of a retained program" do
      it "keeps live definitions until reset" do
        with_retained_session do |session, request, _path|
          baseline = session.retained_cleanup_defs_count
          baseline.should be > 0_u32
          session.check(request).mode.should eq("unchanged")
          session.retained_cleanup_defs_count.should eq(baseline)
          session.reset
          session.retained_cleanup_defs_count.should eq(0_u32)
        end
      end
    end

    context "just past the boundary of body-only edits" do
      it "drops cleanup definitions on structural refusal" do
        with_retained_session do |session, request, path|
          File.write(path, "1\n")
          session.check(request).ok?.should be_false
          session.retained_cleanup_defs_count.should eq(0_u32)
        end
      end
    end
  end
end

describe Crystal::FrontendLocationTable do
  describe "#file_index" do
    it "reuses an index for a filename after interning another filename" do
      table = Crystal::FrontendLocationTable.new
      first = table.file_index("first.cr")
      table.file_index("second.cr").should eq(first + 1_u32)
      table.file_index("first.cr").should eq(first)
      table.filename_at(first).should eq("first.cr")
    end

    context "at the boundary of the reserved indexes" do
      it "keeps the absent filename distinct from the first source" do
        table = Crystal::FrontendLocationTable.new
        table.filename_at(1_u32).should be_nil
        table.file_index("first.cr").should eq(2_u32)
        table.filename_at(2_u32).should eq("first.cr")
      end
    end

    context "just past the boundary of a recorded index" do
      it "never aliases a missing file or overflow to the previous entry" do
        table = Crystal::FrontendLocationTable.new
        first = table.file_index("first.cr")
        table.filename_at(first + 1_u32).should be_nil
        table.add_overflow(first, 1, 65_536).should eq(0_u32)
        table.overflow_at(0_u32).should eq({first, 1, 65_536})
        expect_raises(IndexError) { table.overflow_at(1_u32) }
      end
    end
  end
end

private def literal_snapshots(program : Crystal::Program) : Array({String, Crystal::NumberKind, Int32, Int32})
  definitions = program.defs || fail "missing declarations"
  list_of_defs = [definitions["number"].first.def]
  program.def_instances.each_value do |instance|
    list_of_defs << instance if instance.name == "number"
  end
  list_of_defs.map do |definition|
    node = definition.body
    fail "expected a literal, got #{node.class}" unless node.is_a?(Crystal::NumberLiteral)
    location = node.location || fail "missing literal location"
    {node.value, node.kind, location.line_number, location.column_number}
  end
end

describe Crystal::FrontendIncrementalSession do
  it "keeps exactly the Int32 decimal edge and checks one past and eleven digits cold" do
    with_tempfile("literal-width.cr") do |entry|
      session = Crystal::FrontendIncrementalSession.new
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
      source = "def number : Int32\n  0\nend\nnumber\n"
      File.write(entry, source)
      session.check(request).ok?.should be_true
      base = session.@kept_state || fail "missing initial program"
      File.write(entry, source.sub("  0", "  2147483647"))
      session.check(request).mode.should eq("incremental_retype")
      edge = session.@kept_state || fail "missing Int32 maximum"
      edge.program.should be(base.program)
      literal_snapshots(edge.program).each { |item| item[0].should eq("2147483647") }
      {"2147483648", "10000000000", "false"}.each do |outside|
        File.write(entry, source.sub("  0", "  #{outside}"))
        result = session.check(request)
        cold = Crystal::FrontendIncrementalSession.new.check(request)
        result.ok?.should be_false
        result.list_of_diagnostics.should eq(cold.list_of_diagnostics)
        result.list_of_diagnostics.last.message.should contain("must return Int32")
        session.@kept_state.should be_nil
        File.write(entry, source)
        session.check(request).mode.should eq("cold_full")
      end
    end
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
          session.check(request).ok?.should be_false
          session.reset
          session.check(request).list_of_diagnostics.last.message.should contain("unexpected token")
          session.@kept_state.should be_nil
        end
      end
    end
  end
end
