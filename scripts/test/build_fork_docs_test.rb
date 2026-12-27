# frozen_string_literal: true
# Run the production script offline. Supply small release bytes and their
# checksums. Keep the real fetch, SHA-256 check, command and index guard.
require "digest"
require "fileutils"
require "open3"
require "tmpdir"

SCRIPT = File.read(File.expand_path("../build_fork_docs.sh", __dir__))
PINS = %w[
  1c08df72c7650f1cceea9d059ebe14550b960cb9349c0c10aaa74dfd74f3de0d
  f1f058fff19f9d711c32b9efe5cd473dd2f0e7d5338d082fa5a25858322048cd
].freeze
raise "unexpected release" unless SCRIPT.scan(/\b[0-9a-f]{64}\b/) == PINS
raise "strict shell options" unless SCRIPT.lines.include?("set -euo pipefail\n")

def command(name, body)
  path = File.join("bin", name)
  File.write(path, "#!/bin/bash\nset -euo pipefail\n" + body + "\n")
  File.chmod(0o755, path)
end

Dir.mktmpdir("docs") do |dir|
  Dir.chdir(dir) do
    root = Dir.pwd
    FileUtils.mkdir_p(%w[bin docs doc src temp])
    File.write("docs/index.html", "left by an earlier run")
    File.write("src/VERSION", "1.22.3\n")
    File.write("docs.sh", SCRIPT.sub(PINS[0], Digest::SHA256.hexdigest("compiler"))
                               .sub(PINS[1], Digest::SHA256.hexdigest("library"))
                               .sub("/lib64/ld-linux-x86-64.so.2", "test-loader"))
    command("curl", <<~'SH')
      [[ "$1 $2 $3 $4 $6" = "--fail --location --silent --show-error -o" ]]
      case "$5" in
        https://github.com/crimson-knight/homebrew-agent-crystal/releases/download/agent-crystal-1.22.3-incremental-12/agent-crystal-1.22.3-incremental-12.x86_64_linux.bottle.1.tar.gz) text=compiler ;;
        https://apt.llvm.org/noble/pool/main/l/llvm-toolchain-21/libllvm21_21.1.8~++20251221032922+2078da43e25a-1~exp1~20251221153059.70_amd64.deb) text=library ;;
        *) exit 28 ;;
      esac
      [[ "$CASE" = "missing-$text" ]] && exit 22
      printf '%s' "$text" > "$7"
      if [[ "$CASE" = "wrong-$text" ]]; then printf X >> "$7"; fi
      # Even a transfer with the right bytes must finish successfully.
      if [[ "$CASE" = "transfer-$text" ]]; then exit 23; fi
    SH
    if !system("command -v sha256sum >/dev/null")
      command("sha256sum", 'exec /usr/bin/shasum -a 256 "$@"')
    end
    command("git", '[[ "$*" = "rev-parse --short HEAD" ]] && echo abcdef1')
    command("tar", 'echo compiler >> steps')
    command("dpkg-deb", 'echo library >> steps')
    command("cp", <<~'SH')
      [[ "$1 $2 $3 $4" = "-R -P -p doc/" && "$5" = "$RUNNER_TEMP/"*/rendered/ ]]
      echo copy >> steps
    SH
    command("test-loader", <<~'SH')
      [[ "$1" = --library-path && "$2" = */llvm/usr/lib/x86_64-linux-gnu ]]
      [[ "$3" = */agent-crystal/1.22.3-incremental-12/libexec/agent-crystal-bin ]]
      shift 3
      [[ "$1" != "--version" ]] || exit 0
      [[ "$1 $2 $3 $4 $5" = 'docs src/docs_main.cr --project-name=Crystal --project-version=1.22.3 --source-refname=abcdef1' ]]
      [[ "$CRYSTAL_PATH" = "lib:$PWD/src" ]]
      dir="${6#--output=}"
      [[ "$dir" = "$RUNNER_TEMP/"*/rendered && ! -e "$dir" ]]
      mkdir "$dir"
      echo render >> steps
      case "$CASE" in
        absent) ;;
        empty) : > "$dir/index.html" ;;
        link) ln -s "$PWD/docs/index.html" "$dir/index.html" ;;
        directory) mkdir "$dir/index.html" ;;
        failed) echo partial > "$dir/index.html"; exit 9 ;;
        *) printf x > "$dir/index.html" ;;
      esac
    SH

    cases = { "valid" => 0, "absent" => 1, "empty" => 1, "link" => 1, "directory" => 1, "failed" => 9 }
    %w[compiler library].each do |part|
      cases["wrong-#{part}"] = 1
      cases["missing-#{part}"] = 22
      cases["transfer-#{part}"] = 23
    end
    cases.each do |name, code|
      File.write("steps", "")
      env = { "CASE" => name, "RUNNER_TEMP" => "#{root}/temp", "PATH" => "#{root}/bin:#{ENV.fetch('PATH')}" }
      out, err, status = Open3.capture3(env, "/bin/bash", "docs.sh")
      raise "#{name}: #{status}\n#{out}#{err}" unless status.exitstatus == code
      steps = File.readlines("steps", chomp: true)
      expected = name.include?("-") ? [] : %w[compiler library render]
      expected << "copy" if code == 0
      raise "#{name}: #{steps.inspect}" unless steps == expected
      if name.start_with?("wrong-")
        raise "checksum mismatch not reported" unless out.include?("FAILED")
      elsif code == 1
        raise "missing index error" unless err.include?("::error::documentation build did not produce a regular, nonempty index")
      end
      raise "stale output" unless File.read("docs/index.html") == "left by an earlier run"
      raise "work folder leaked" unless Dir.children("temp").empty?
      puts "ok   documentation #{name}"
    end
  end
end
