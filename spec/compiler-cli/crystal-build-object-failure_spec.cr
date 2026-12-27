# crystal: strict
require "./spec_helper"

private HELPER_SOURCE = %q({{ run("./number") }}) + "\n"

{% if flag?(:unix) && !flag?(:without_mt) %}
  describe "parallel object generation for macro helpers" do
    it "reports the failed object write, unlocks the helper and retries in the same cache" do
      with_tempfile("object-failure") do |directory|
        Dir.mkdir_p(directory)
        root = File.realpath(directory)
        helper = File.join(root, "number.cr")
        File.write(helper, "puts 7\n")
        File.write(File.join(root, "main.cr"), HELPER_SOURCE)
        cache = File.join(root, "cache")
        # CacheDir uses the absolute source path with its parts joined by '-'.
        program = File.join(cache, helper.lchop('/').gsub('/', '-'))
        blocked = File.join(program, "_main.o0.o.tmp")
        Dir.mkdir_p(blocked)
        environment = {"CRYSTAL_CACHE_DIR" => cache, "LC_ALL" => "C"}
        arguments = [crystal, "build", "--no-codegen", "--threads", "2", "--no-color", "main.cr"]

        failed = capture_result_within(arguments, env: environment, chdir: root)
        failed.status.success?.should be_false
        failed.error.should contain("Is a directory")
        failed.error.should_not contain("Unhandled exception in spawn")
        executable = File.join(program, "macro_run")
        File.exists?(executable).should be_false
        File.open(File.join(program, "compiler.lock"), "r+") do |lock|
          lock.flock_exclusive(blocking: false) { File.exists?(blocked).should be_true }
        end

        Dir.delete(blocked)
        capture_result_within(arguments, env: environment, chdir: root).should be_success
        Process.capture_result(executable).should(be_success).output.should eq("7\n")
      end
    end
  end
{% end %}
