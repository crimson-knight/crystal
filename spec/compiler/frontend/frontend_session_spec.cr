require "../spec_helper"
require "../../../src/compiler/crystal/frontend/target_profile"
require "../../../src/compiler/crystal/frontend/memory_limit"
require "../../../src/compiler/crystal/frontend/ast_depth"
require "../../../src/compiler/crystal/frontend/incremental_session"

private def build_left_and_chain(operator_count : Int32) : Crystal::ASTNode
  node : Crystal::ASTNode = Crystal::BoolLiteral.new(true)
  operator_count.times do
    node = Crystal::And.new(node, Crystal::BoolLiteral.new(true))
  end
  node
end

describe Crystal::FrontendAstDepth do
  describe ".check" do
    it "accepts an AST at MAX_AST_DEPTH and refuses one step deeper" do
      at_limit_tree = build_left_and_chain(Crystal::FrontendAstDepth::MAX_AST_DEPTH - 1)
      Crystal::FrontendAstDepth.check(at_limit_tree, "/app/edge.cr")

      over_limit_tree = build_left_and_chain(Crystal::FrontendAstDepth::MAX_AST_DEPTH)
      expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds #{Crystal::FrontendAstDepth::MAX_AST_DEPTH})") do
        Crystal::FrontendAstDepth.check(over_limit_tree, "/app/edge.cr")
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession do
  describe "#check" do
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
  end
end
