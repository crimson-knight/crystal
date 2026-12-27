require "../spec_helper"
require "../../../src/compiler/crystal/frontend/target_profile"

describe Crystal::FrontendTargetProfile do
  describe ".new" do
    it "preserves explicit flags and shell answers through JSON" do
      profile = Crystal::FrontendTargetProfile.new("wasm32-unknown-wasi", ["preview"], {"tool" => "1"})
      restored = Crystal::FrontendTargetProfile.from_json(profile.to_json)
      restored.target.should eq(profile.target)
      restored.list_of_flags.should eq(["preview"])
      restored.macro_shell_answers_by_command.should eq({"tool" => "1"})
    end

    context "at the boundary of a target alone" do
      it "creates fresh optional collections for each profile" do
        first = Crystal::FrontendTargetProfile.new("wasm32-unknown-wasi")
        other = Crystal::FrontendTargetProfile.new("wasm32-unknown-wasi")
        first.list_of_flags << "changed"
        first.macro_shell_answers_by_command["tool"] = "1"
        other.list_of_flags.should be_empty
        other.macro_shell_answers_by_command.should be_empty
      end
    end

    context "just past the boundary of a required target" do
      it "rejects a missing target in a profile" do
        expect_raises(JSON::SerializableError, "Missing JSON attribute: target") do
          Crystal::FrontendTargetProfile.from_json("{}")
        end
      end
    end
  end

  describe ".checked_target" do
    it "checks the architecture after normalizing aliases" do
      {
        "amd64-unknown-linux-gnu" => "x86_64",
        "arm64-apple-darwin"      => "aarch64",
        "armv7-unknown-linux-gnu" => "arm",
        "i686-unknown-linux-gnu"  => "i386",
      }.each do |triple, architecture|
        Crystal::FrontendTargetProfile.checked_target(triple).architecture.should eq(architecture)
      end
    end

    context "at the boundary of known pointer and size widths" do
      it "preserves all six supported architectures from 16 through 64 bits" do
        {
          "avr-unknown-unknown"      => 16_u8,
          "arm-unknown-linux-gnu"    => 32_u8,
          "i386-unknown-linux-gnu"   => 32_u8,
          "wasm32-unknown-wasi"      => 32_u8,
          "aarch64-apple-darwin"     => 64_u8,
          "x86_64-unknown-linux-gnu" => 64_u8,
        }.each do |triple, width|
          target = Crystal::FrontendTargetProfile.checked_target(triple)
          target.pointer_bit_width.should eq(width)
          target.size_bit_width.should eq(width)
        end
      end
    end

    context "just past the boundary of supported targets" do
      it "refuses an empty triple and names the unsupported architecture" do
        expect_raises(Crystal::Codegen::Target::Error, "Invalid target triple: ") do
          Crystal::FrontendTargetProfile.checked_target("")
        end
        %w[riscv64 wasm64].each do |architecture|
          expect_raises(Crystal::Codegen::Target::Error, "unsupported target architecture: #{architecture}") do
            Crystal::FrontendTargetProfile.checked_target("#{architecture}-unknown-linux-gnu")
          end
        end
      end
    end
  end

  describe ".configure_warnings" do
    it "uses the project and dependency roots without changing native defaults" do
      program = Crystal::Program.new
      list_of_paths = program.crystal_path.entries
      list_of_paths.clear
      list_of_paths.concat(["external/lib", "third_party/libraries"])
      program.crystal_path.entries.should eq(["external/lib", "third_party/libraries"])
      local = Crystal::Location.new(File.expand_path("lib/local.cr"), 1, 1)
      dependency = Crystal::Location.new(File.expand_path("external/lib/shard.cr"), 1, 1)
      source = Crystal::Location.new(File.expand_path("third_party/libraries/helper.cr"), 1, 1)
      program.warnings.exclude_lib_path?.should be_false
      program.warnings.ignore_warning_due_to_location?(dependency).should be_false
      Crystal::FrontendTargetProfile.configure_warnings(program, [] of String)
      program.warnings.exclude_lib_path?.should be_true
      program.warnings.ignore_warning_due_to_location?(local).should be_true
      program.warnings.ignore_warning_due_to_location?(dependency).should be_true
      program.warnings.ignore_warning_due_to_location?(source).should be_false
      program.warnings.ignore_warning_due_to_location?(nil).should be_false
      Crystal::Program.new.warnings.exclude_lib_path?.should be_false
    end

    context "at the boundary of one explicit path" do
      it "replaces the implicit lib selection" do
        program = Crystal::Program.new
        program.warnings.exclude_lib_path = true
        app = Crystal::Location.new(File.expand_path("src/app.cr"), 1, 1)
        library = Crystal::Location.new(File.expand_path("lib/app.cr"), 1, 1)
        program.warnings.ignore_warning_due_to_location?(library).should be_true
        Crystal::FrontendTargetProfile.configure_warnings(program, ["src"])
        program.warnings.exclude_lib_path?.should be_false
        program.warnings.ignore_warning_due_to_location?(app).should be_true
        program.warnings.ignore_warning_due_to_location?(library).should be_false
      end
    end

    context "just past the boundary of a usable path" do
      it "rejects the entire list before changing an earlier exclusion" do
        program = Crystal::Program.new
        program.warnings.exclude_lib_path = true
        app = Crystal::Location.new(File.expand_path("src/app.cr"), 1, 1)
        expect_raises(Crystal::Error, "warning exclusion path must not be empty") do
          Crystal::FrontendTargetProfile.configure_warnings(program, ["src", ""])
        end
        program.warnings.exclude_lib_path?.should be_true
        program.warnings.ignore_warning_due_to_location?(app).should be_false
      end
    end
  end
end
