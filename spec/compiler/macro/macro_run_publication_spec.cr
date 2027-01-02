require "../../spec_helper"

private alias MacroInput = Crystal::Program::RequireWithTimestamp
private alias HelperAction = Crystal::MacroRunAction

# A fresh build sees the current set of stamped inputs. At the same paths
# the saved helper must still be complete, even during restoration.
private def check_macro_inputs(saved : Array(MacroInput), observed : Array(MacroInput)) : Nil
  fresh = observed.to_set
  current = MacroInput.same_files?(saved, observed)
  decision = HelperAction.decide(staged: false, regular: true, nonempty: true, executable: true, current: current)
  decision.should eq(saved.to_set == fresh ? HelperAction::Run : HelperAction::Write), "A cached helper requires the same input paths and timestamps"
  (decision.run? ? saved.to_set : observed.to_set).should eq(fresh)
  HelperAction.decide(staged: false, regular: true, nonempty: false, executable: true, current: current).should eq(HelperAction::Write)
end

describe Crystal::Program::RequireWithTimestamp do
  describe ".same_files?" do
    it "compares each ordered dependency edit and restoration with a fresh inventory" do
      started = Time.instant
      inputs = ["a", "b", "c", "d"].map { |path| MacroInput.new(path, 1_i64) }
      states = [] of Array(MacroInput)
      (0_u8..4_u8).each do |length|
        # Indexable uses a signed permutation cursor with a -1 sentinel.
        inputs.each_permutation(length.to_i32) { |order| states << order }
      end
      states.uniq.size.should eq(65)
      transitions = 0_u16
      states.each do |saved|
        check_macro_inputs(saved, saved)
        # Every add, removal, replacement, reorder and combined change.
        states.each do |changed|
          check_macro_inputs(saved, changed)
          check_macro_inputs(saved, saved)
          transitions += 1_u16
        end
        saved.each_with_index do |entry, index|
          {MacroInput.new("renamed", 1_i64), MacroInput.new("other/#{entry.filename}", 1_i64), MacroInput.new(entry.filename, 2_i64)}.each do |replacement|
            changed = saved.dup
            changed[index] = replacement
            check_macro_inputs(saved, changed)
            check_macro_inputs(saved, saved)
            transitions += 1_u16
          end
        end
      end
      transitions.should eq(4_813_u16)
      if ENV["CRYSTAL_SPEC_MACRO_RUN_QUESTION"]?
        STDOUT.puts "Macro inputs: #{transitions} changes and undos, 0 full builds, #{(Time.instant - started).total_seconds} seconds"
      end
    end

    context "at the boundary of a matching inventory" do
      it "accepts two empty lists and ignores discovery order" do
        empty = [] of MacroInput
        MacroInput.same_files?(empty, empty).should be_true
        stamps = [MacroInput.new("a", Int64::MIN), MacroInput.new("b", Int64::MAX)]
        MacroInput.same_files?(stamps.reverse, stamps).should be_true
        stamps.first.filename.should eq("a")
      end
    end

    context "just past the boundary of a matching inventory" do
      it "rejects a missing input or a one-second change" do
        saved = [MacroInput.new("a", -1_i64)]
        MacroInput.same_files?(saved, [] of MacroInput).should be_false
        MacroInput.same_files?(saved, [MacroInput.new("a", 0_i64)]).should be_false
      end
    end
  end
end

describe Crystal::Program do
  describe "#macro_compile" do
    it "rebuilds an unusable executable even when its dependency records match" do
      with_tempfile("generated.cr") do |source|
        File.write(source, "puts 42\n")
        Crystal::CacheDir.instance.with_throwaway_directory do
          program = Crystal::Program.new
          first = program.macro_compile(source)
          first.reused.should be_false
          program.macro_compile(source).reused.should be_true
          executor = first.filename
          folder = File.dirname(executor)
          {:missing, :empty, :non_executable, :missing_record, :partial_record}.each do |fault|
            case fault
            when :missing then File.delete(executor)
            when :empty   then File.write(executor, "")
            when :non_executable
              {% if flag?(:win32) %}
                File.write(executor, "incomplete")
              {% else %}
                File.chmod(executor, 0o600)
              {% end %}
            when :missing_record then File.delete(File.join(folder, "requires"))
            when :partial_record then File.write(File.join(folder, "recorded_requires"), "[")
            end
            rebuilt = program.macro_compile(source)
            rebuilt.reused.should be_false, fault.to_s
            Process.capture(rebuilt.filename).should eq("42\n")
            program.macro_compile(source).reused.should be_true
          end
        end
      end
    end

    context "at the boundary of a cold cache" do
      it "reaps a dead writer's old output and leaves a live writer's bytes alone" do
        with_tempfile("interrupted.cr") do |source|
          File.write(source, "puts 7\n")
          Crystal::CacheDir.instance.with_throwaway_directory do
            folder = Crystal::CacheDir.instance.directory_for(source)
            active = Crystal::TempExecutable.reserve("macro_run", folder)
            File.write(active, "partial")
            process = {% if flag?(:win32) %}
                        Process.new("cmd.exe", ["/c", "exit 0"])
                      {% else %}
                        Process.new("/bin/sh", ["-c", "exit 0"])
                      {% end %}
            process.wait.success?.should be_true
            stale = File.join(folder, "crystal-run-macro_run-pid#{process.pid}-abcd1234#{Crystal::TempExecutable::SUFFIX}")
            File.touch(stale, Time.utc - Crystal::TempExecutable::STALE_AGE - 1.minute)
            File.exists?(stale).should be_true
            fresh = Crystal::Program.new.macro_compile(source)
            fresh.reused.should be_false
            fresh.filename.should eq(File.join(folder, "macro_run"))
            Process.capture(fresh.filename).should eq("7\n")
            File.read(active).should eq("partial")
            File.exists?(stale).should be_false
          end
        end
      end
    end

    context "just past the boundary of a readable source" do
      it "reports the missing source before creating a helper" do
        with_tempfile("absent.cr") do |source|
          Crystal::CacheDir.instance.with_throwaway_directory do |folder|
            error = expect_raises(File::NotFoundError, "Error opening file with mode 'r': '#{source.inspect_unquoted}'") do
              Crystal::Program.new.macro_compile(source)
            end
            error.file.should eq(source)
            Dir.empty?(folder).should be_true
          end
        end
      end
    end
  end
end
