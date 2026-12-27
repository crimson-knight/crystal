require "../spec_helper"
require "json"

private struct HelperDiagnostic
  include JSON::Serializable

  getter file : String
  getter message : String
  getter line : UInt32?
  getter column : UInt32
end

private def native_helper_program : Crystal::Program
  program = Crystal::Program.new
  program.frontend_check = true
  program.enforce_frontend_input_limits = true
  compiler = create_spec_compiler
  compiler.n_threads = 2
  program.compiler = compiler
  program
end

private def assert_frontend_helper_released(program : Crystal::Program) : Nil
  program.@host_compiler.should be_nil
  program.compiled_macros_cache.should be_empty
  Crystal::VirtualFile.current_program_files.should be(program.virtual_files)
  prefix = "crystal-run-frontend-helper-pid#{Process.pid}-"
  Dir.children(Dir.tempdir).select(&.starts_with?(prefix)).should be_empty
end

private def helper_diagnostics(entry : String) : Array(HelperDiagnostic)
  program = native_helper_program
  root = parse(File.read(entry), filename: entry)
  error = expect_raises(Crystal::CodeError) { program.semantic(program.normalize(root)) }
  assert_frontend_helper_released(program)
  Array(HelperDiagnostic).from_json(error.to_json)
end

describe Crystal::Program do
  describe "#macro_run" do
    it "rereads equal-sized helper and transitive edits with unchanged timestamps" do
      with_tempfile("view.cr", "value.cr") do |helper, dep|
        program = native_helper_program
        File.write(helper, "require \"./value\"\nputs VALUE\n")
        File.write(dep, "VALUE = 41\n")
        args = [] of String
        program.macro_run(helper, args).stdout.should eq("41\n")
        assert_frontend_helper_released(program)
        stamp = File.info(dep).modification_time
        File.write(dep, "VALUE = 42\n")
        File.utime(stamp, stamp, dep)
        program.macro_run(helper, args).stdout.should eq("42\n")
        assert_frontend_helper_released(program)
        stamp = File.info(helper).modification_time
        File.write(helper, "require \"./value\"\nputs false\n")
        File.utime(stamp, stamp, helper)
        program.macro_run(helper, args).stdout.should eq("false\n")
        assert_frontend_helper_released(program)
      end
    end

    it "keeps disk reuse available for ordinary compiler runs" do
      with_tempfile("occupied_cache.cr") do |helper|
        File.write(helper, "puts 10\n")
        ordinary = Crystal::Program.new
        ordinary.macro_compile(helper).reused.should be_false
        ordinary.macro_compile(helper).reused.should be_true

        # An existing executable belongs to the native build. The editor
        # must still run the current bytes and report a later missing file.
        stamp = File.info(helper).modification_time
        File.write(helper, "puts 11\n")
        File.utime(stamp, stamp, helper)
        editor = native_helper_program
        editor.macro_run(helper, [] of String).stdout.should eq("11\n")
        assert_frontend_helper_released(editor)
        File.delete(helper)
        expect_raises(File::NotFoundError) { editor.macro_run(helper, [] of String) }
        assert_frontend_helper_released(editor)
      end
    end

    it "checks the native helper root and releases it at either side of the syntax limit" do
      with_tempfile("root.cr") do |helper|
        program = native_helper_program
        args = [] of String
        File.write(helper, "true && " * 127 + "true\n")
        program.macro_run(helper, args).status.exit_code.should eq(0)
        assert_frontend_helper_released(program)
        File.write(helper, "true && " * 128 + "true\n")
        error = expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds 128)") do
          program.macro_run(helper, args)
        end
        error.filename.should eq(helper)
        assert_frontend_helper_released(program)
        File.write(helper, "puts 6\n")
        program.macro_run(helper, args).stdout.should eq("6\n")
        assert_frontend_helper_released(program)
      end
    end

    context "at the boundary of an executed helper" do
      it "reports exit status and retires the private executable before returning" do
        with_tempfile("status.cr") do |helper|
          program = native_helper_program
          File.write(helper, "puts PROGRAM_NAME\nSTDERR.print ARGV[0]\nexit 1\n")
          result = program.macro_run(helper, ["failed"])
          result.status.exit_code.should eq(1)
          result.stderr.should eq("failed")
          path = result.stdout.strip
          path.should contain("crystal-run-frontend-helper-pid#{Process.pid}-")
          File.exists?(path).should be_false
          assert_frontend_helper_released(program)
          File.write(helper, "puts 17\n")
          program.macro_run(helper, [] of String).stdout.should eq("17\n")
          assert_frontend_helper_released(program)
        end
      end
    end

    context "just past the boundary of a valid helper" do
      it "returns an encoding error on the first and a subsequent read and survives repair" do
        with_tempfile("encoding.cr") do |helper|
          program = native_helper_program
          args = [] of String
          {"# \xff\n", "\xff"}.each do |bytes|
            File.write(helper, bytes)
            error = expect_raises(Crystal::SyntaxException, "malformed UTF-8 source") do
              program.macro_run(helper, args)
            end
            error.filename.should eq(helper)
            error.line_number.should eq(1)
            error.column_number.should eq(1)
            assert_frontend_helper_released(program)
            File.write(helper, "puts 12\n")
            program.macro_run(helper, args).stdout.should eq("12\n")
            assert_frontend_helper_released(program)
          end

          File.delete(helper)
          expect_raises(File::NotFoundError) { program.macro_run(helper, args) }
          assert_frontend_helper_released(program)
          File.write(helper, ")\n")
          expect_raises(Crystal::SyntaxException, "unexpected token") { program.macro_run(helper, args) }
          assert_frontend_helper_released(program)
          File.write(helper, "puts 13\n")
          program.macro_run(helper, args).stdout.should eq("13\n")
          assert_frontend_helper_released(program)
        end
      end
    end
  end
end

describe Crystal::MacroInterpreter do
  describe "#interpret_run" do
    it "records a relative helper by its requested and selected path" do
      with_tempfile("caller.cr", "chosen.cr") do |entry, helper|
        File.write(helper, "puts 42\n")
        program = native_helper_program
        record = Crystal::InferReuse::SourceRecord.new
        program.infer_reuse_record = record
        root = parse(%({{ run("./chosen") }}), filename: entry)
        program.semantic(program.normalize(root))
        lookup = record.list_of_requires.find { |path| path.filename == "./chosen" }
        fail "missing helper resolution" unless lookup
        lookup.relative_to.should eq(entry)
        lookup.list_of_found_files.should eq([helper])
        assert_frontend_helper_released(program)
      end
    end

    it "locates a deep helper root under the original run call and checks its repair" do
      with_tempfile("caller.cr", "deep_helper.cr") do |entry, helper|
        File.write(entry, %(\n{{ run("./deep_helper") }}\n))
        File.write(helper, "true && " * 128 + "true\n")
        frames = helper_diagnostics(entry)
        frames.size.should eq(2)
        frames.first.file.should eq(entry)
        frames.first.line.should eq(2)
        frames.first.message.should eq("error executing macro 'run' for #{helper}")
        frames.last.file.should eq(helper)
        frames.last.line.should eq(1)
        frames.last.message.should eq("syntax nesting too deep (exceeds 128)")
        File.write(helper, "true && " * 127 + "true\n")
        program = native_helper_program
        root = parse(File.read(entry), filename: entry)
        program.semantic(program.normalize(root))
        assert_frontend_helper_released(program)
      end
    end

    context "at the boundary of nested expansions" do
      it "attributes each expansion to the helper after the original run frame" do
        with_tempfile("origin.cr", "nested_helper.cr") do |entry, helper|
          File.write(entry, %({{ run("./nested_helper") }}\n))
          File.write(helper, <<-'SOURCE')
            macro outer
              inner
            end
            macro inner
              missing_from_generated_helper
            end
            outer
            SOURCE
          frames = helper_diagnostics(entry)
          frames.first.file.should eq(entry)
          frames.first.message.should eq("error executing macro 'run' for #{helper}")
          frames.first.line.should eq(1)
          frames.size.should be >= 3
          frames.skip(1).each { |frame| frame.file.should eq(helper) }
          frames.last.message.should contain("missing_from_generated_helper")
        end
      end
    end

    context "just past the boundary of a readable program" do
      it "reports a malformed helper at its own location under the calling frame" do
        with_tempfile("main.cr", "damaged.cr") do |entry, helper|
          File.write(entry, %(\n{{ run("./damaged") }}\n))
          File.write(helper, "\xff")
          frames = helper_diagnostics(entry)
          frames.size.should eq(2)
          frames.first.file.should eq(entry)
          frames.first.line.should eq(2)
          frames.first.message.should eq("error executing macro 'run' for #{helper}")
          frames.last.message.should eq("malformed UTF-8 source")
          frames.last.file.should eq(helper)
          frames.last.line.should eq(1)
          frames.last.column.should eq(1)
          File.write(helper, "puts 42\n")
          program = native_helper_program
          node = parse(File.read(entry), filename: entry)
          program.semantic(program.normalize(node))
          assert_frontend_helper_released(program)
        end
      end

      it "refuses a disappeared relative helper at the calling file" do
        with_tempfile("absent.cr") do |entry|
          File.write(entry, %({{ run("./never_present") }}\n))
          frames = helper_diagnostics(entry)
          frames.last.message.should contain("error executing macro 'run'")
          frames.last.message.should contain("never_present")
          frames.last.file.should eq(entry)
          caller_program = native_helper_program
          caller_node = parse(File.read(entry), filename: entry)
          expect_raises(Crystal::TypeException) do
            caller_program.semantic(caller_program.normalize(caller_node))
          end
        end
      end
    end
  end
end

describe Crystal::SemanticVisitor do
  describe "#eval_macro" do
    it "keeps the caller of a named macro when its helper fails" do
      with_tempfile("macro-user.cr", "broken.cr") do |entry, helper|
        File.write(entry, "macro render_view\n  {{ run(\"./broken\") }}\nend\nrender_view\n")
        File.write(helper, "\xff")
        frames = helper_diagnostics(entry)
        frames.first.file.should eq(entry)
        frames.first.line.should eq(4)
        frames.first.message.should eq("expanding macro")
        frames.last.file.should eq(helper)
        frames.last.message.should eq("malformed UTF-8 source")
      end
    end

    context "at the boundary of one inline expression" do
      it "keeps one run frame for an inline helper error" do
        with_tempfile("inline.cr", "broken.cr") do |entry, helper|
          File.write(entry, %({{ run("./broken") }}\n))
          File.write(helper, ")\n")
          frames = helper_diagnostics(entry)
          frames.size.should eq(2)
          frames.first.message.should eq("error executing macro 'run' for #{helper}")
          frames.first.file.should eq(entry)
          frames.last.file.should eq(helper)
        end
      end
    end

    context "just past the boundary of an available helper" do
      it "preserves an unrelated macro expansion failure" do
        with_tempfile("ordinary.cr") do |entry|
          program = native_helper_program
          node = parse(%({{ unknown_macro_identifier }}), filename: entry)
          error = expect_raises(Crystal::TypeException, "expanding macro") do
            program.semantic(program.normalize(node))
          end
          error.true_filename.should eq(entry)
        end
      end
    end
  end
end
