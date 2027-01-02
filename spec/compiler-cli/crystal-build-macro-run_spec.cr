require "./spec_helper"

describe "`crystal build` with a shared macro cache" do
  unless {{ flag?(:win32) }}
    it "exposes only finished links and preserves a working helper across a failed replacement" do
      with_tempdir("publish-helper") do
        root = Dir.current
        File.write("helper.cr", "puts 41\n")
        File.write("main.cr", %(puts {{ run("./helper") }}\n))
        File.write("link", <<-'SH')
          #!/bin/sh
          set -eu
          last=""
          for arg do
            if [ "$last" = -o ]; then
              case "$arg" in
                *-helper.cr/*|*/helper.cr/*)
                  echo "$arg" > "$MARKERS/output-path"
                  printf partial > "$arg"
                  if [ -f "$MARKERS/fail-link" ]; then
                    echo "interrupted helper link" >&2
                    exit 23
                  fi
                  if [ -f "$MARKERS/bad-link" ]; then exit 0; fi
                  if [ -e "$(dirname "$arg")/macro_run" ]; then touch "$MARKERS/visible"; fi
                  ;;
              esac
            fi
            last="$arg"
          done
          exec cc "$@"
          SH
        File.chmod("link", 0o755)
        env = {"CC" => File.join(root, "link"), "CRYSTAL_CACHE_DIR" => File.join(root, "cache"), "MARKERS" => root}
        args = [crystal, "build", "--no-color", "main.cr"]
        capture_result_within(args, env: env).should be_success
        private_path = File.read("output-path").chomp
        folder = File.dirname(private_path)
        helper = File.join(folder, "macro_run")
        File.exists?("visible").should be_false
        File.exists?(private_path).should be_false
        Process.capture(helper).should eq("41\n")
        Process.capture(File.join(root, "main")).should eq("41\n")

        original = File.read(helper)
        File.delete(File.join(folder, "requires"))
        File.write("helper.cr", "puts 42\n")
        File.touch("fail-link")
        failed = capture_result_within(args, env: env)
        failed.should be_failure(23)
        failed.error.lines.should contain("interrupted helper link")
        File.read(helper).should eq(original)
        File.exists?(File.read("output-path").chomp).should be_false

        File.delete("fail-link")
        File.touch("bad-link")
        broken = capture_result_within(args, env: env)
        broken.should be_failure(1)
        broken.error.should eq("Error: linker did not produce an executable macro helper for #{File.join(root, "helper.cr").inspect}\n")
        File.read(helper).should eq(original)
        File.exists?(File.read("output-path").chomp).should be_false

        File.delete("bad-link")
        capture_result_within(args, env: env).should be_success
        Process.capture(helper).should eq("42\n")
        Process.capture(File.join(root, "main")).should eq("42\n")
      end
    end
  end

  it "creates and reuses a one-character relative cache path" do
    with_tempdir("requested-cache") do
      Dir.exists?("c").should be_false
      2_u8.times do
        result = capture_result_within([crystal, "env", "CRYSTAL_CACHE_DIR"], env: {"CRYSTAL_CACHE_DIR" => "c"})
        result.should be_success
        result.output.should eq("#{File.expand_path("c")}\n")
        Dir.exists?("c").should be_true
      end
    end
  end

  it "names an unusable explicit cache and leaves automatic candidates untouched" do
    with_tempdir("refused-cache") do
      root = Dir.current
      File.write("blocked", "keep")
      File.write("app.cr", "puts 1\n")
      fallback = File.join(root, "fallback")
      {"", File.join(root, "blocked"), File.join(root, "blocked", "cache")}.each do |path|
        env = {"CRYSTAL_CACHE_DIR" => path, "XDG_CACHE_HOME" => fallback, "LOCALAPPDATA" => fallback}
        result = capture_result_within([crystal, "build", "--no-color", "app.cr"], env: env)
        result.should be_failure(1)
        result.error.should eq("Error: can't use CRYSTAL_CACHE_DIR=#{path.inspect}: expected a writable directory\n")
        result.output.should be_empty
        File.read("blocked").should eq("keep")
        Dir.children(root).sort.should eq(["app.cr", "blocked"])
      end
    end
  end

  {% unless flag?(:win32) %}
    it "requires permission to read, write and search an existing cache" do
      with_tempdir("read-only-cache") do
        root = Dir.current
        path = File.join(root, "cache")
        Dir.mkdir(path)
        {0o555_u16, 0o333_u16, 0o666_u16}.each do |permissions|
          File.chmod(path, permissions)
          result = capture_result_within([crystal, "env", "CRYSTAL_CACHE_DIR"], env: {"CRYSTAL_CACHE_DIR" => path})
          # A privileged runner can still use a mode-restricted directory.
          if File::Info.writable?(path) && File::Info.readable?(path) && File::Info.executable?(path)
            result.should be_success
            result.output.should eq("#{path}\n")
          else
            result.should be_failure(1)
            result.error.should eq("Error: can't use CRYSTAL_CACHE_DIR=#{path.inspect}: expected a writable directory\n")
          end
        ensure
          File.chmod(path, 0o700)
        end
        Dir.empty?(path).should be_true
      end
    end

    it "uses the next automatic candidate only when the setting is absent" do
      with_tempdir("default-cache") do
        root = Dir.current
        File.write("blocked", "keep")
        env = {"CRYSTAL_CACHE_DIR" => nil, "XDG_CACHE_HOME" => File.join(root, "blocked"), "HOME" => root}
        result = capture_result_within([crystal, "env", "CRYSTAL_CACHE_DIR"], env: env)
        result.should be_success
        result.output.should eq("#{File.join(root, ".cache", "crystal")}\n")
        File.read("blocked").should eq("keep")
      end
    end
  {% end %}
end
