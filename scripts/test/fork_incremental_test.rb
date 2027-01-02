# frozen_string_literal: true
# Run the same group entry point that both workflows call. The stand-in
# emits the compiler's one-testcase-per-line JUnit format.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

SCRIPTS = File.expand_path("..", __dir__)
workflow = YAML.safe_load(File.read(File.expand_path("../.github/workflows/fork-ci.yml", SCRIPTS)), aliases: true)
DARWIN_HANDOFF = "spec/compiler-cli/crystal-build-darwin-handoff_spec.cr"
LINUX_SKIPS = workflow.fetch("env").fetch("INCREMENTAL_SPEC_FILES_SKIPPED_ON_LINUX").split.freeze
raise "Linux must exempt the Darwin handoff exactly once" unless LINUX_SKIPS.count(DARWIN_HANDOFF) == 1
gate = workflow.fetch("jobs").fetch("spec-slice-coverage")
launch = 'python3 -I -B "$scripts/test/fork_incremental_states_test.py"'
fixture = File.readlines(File.join(SCRIPTS, "test/run_fork_spec_group_test.sh"), chomp: true)
unless gate.fetch("steps").any? { |step| step["run"].to_s.lines.map(&:strip).include?("scripts/test/run_fork_spec_group_test.sh") } &&
       fixture.count(launch) == 1
  raise "the coverage job must run the inventory comparison once"
end

FILES = %w[spec/compiler-cli/crystal-build-infer-persist_spec.cr
           spec/compiler-cli/crystal-build-infer-reuse_spec.cr
           spec/compiler-cli/crystal-build_spec.cr
           spec/compiler/incremental/build_shape_identity_spec.cr
           spec/compiler/incremental_rebuild_spec.cr
           spec/compiler/new_neighbor_spec.cr
           spec/compiler/skipped_spec.cr].freeze

# A fresh process for every call, with only the image paths mapped back to
# the temporary checkout. The host's runner and cache variables stay outside.
IMAGE = <<~'WRAPPER'
  #!/bin/sh
  set -eu
  test "$#" -eq 1
  case "$1" in
    "bin/crystal build "*) echo build >> image-calls ;;
    *".build/fork_spec "*)
      case "$1" in
        *"--junit_output /mnt/.ci/"*) echo run >> image-calls ;;
        *) echo "expected report in mounted tree" >&2; exit 1 ;;
      esac ;;
    *) echo "unexpected image command" >&2; exit 1 ;;
  esac
  command=$(printf '%s' "$1" | sed 's|/mnt/|./|g')
  exec env -i PATH="$PATH" CASE="$CASE" INSIDE_IMAGE=yes /bin/sh -c "$command"
WRAPPER

FAKE = <<~'PROGRAM'
  #!/usr/bin/env ruby
  require "cgi"

  def wait_for(file)
    stop = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 15
    until File.exist?(file)
      abort "worker barrier: #{file}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= stop
      sleep 0.02
    end
  end

  option, order, output_flag, report, *locations = ARGV
  abort "bad args #{ARGV}" unless %w[--dry-run --verbose].include?(option) &&
    order == "--order=default" && output_flag == "--junit_output" && !ENV["SPEC_SPLIT"]
  abort "worker limit" unless ENV["CRYSTAL_WORKERS"] == "2"
  variant = ENV.fetch("CASE")
  linux = ENV["INSIDE_IMAGE"] == "yes"
  files = File.readlines("inputs", chomp: true)
  registered = linux ? files.dup : files.first(6)
  registered.pop if ["Darwin handoff", "missing declaration", "second omission"].include?(variant)
  registered.pop if variant == "second omission"
  rows = registered.map.with_index { |f, n| [f, n + 1, "case #{n}"] }
  rows.insert(1, [files.first, 1, "same line & another name"])
  rows.insert(2, [files.first, 9, "another location"])
  dry = option == "--dry-run"
  if locations.empty?
    abort "ran the full suite twice" unless dry
    rows.pop if variant == "omitted"
    rows << [files.last, 1, "skipped on Mac"] if variant == "skip registers"
    rows = [] if variant == "empty"
    rows.first[0] = "spec/outside.cr" if variant == "foreign file"
    rows.first[1] = 0 if variant == "zero line"
    rows.first[2] = "" if variant == "empty name"
    rows.first[1] = "line" if variant == "invalid line"
    exit 0 if variant == "absent inventory"
    File.write(File.join(File.dirname(report), "cli--verbose.xml"), "old") if variant == "stale"
  else
    chosen = locations.each_slice(2).map do |flag, value|
      abort "location option" unless flag == "--location"
      value
    end
    abort "repeated location" unless chosen == chosen.uniq
    rows.select! { |file, line, _| chosen.include?("#{file}:#{line}") }
    key = case rows.first&.first
          when files[0] then "inference"
          when files[2] then "cli"
          when files[5] then "compiler"
          else abort "unassigned rows"
          end
    assigned = { "inference" => files[0..1], "cli" => files[2..4], "compiler" => registered.drop(5) }
    assigned.delete("compiler") if assigned["compiler"].empty?
    abort "file crossed workers" unless rows.map(&:first).uniq == assigned.fetch(key)
    phase = dry ? "listed" : "run"
    keys = %w[TMPDIR CRYSTAL_CACHE_DIR]
    keys << "HOME" if linux
    directories = keys.map { |k| File.realpath(ENV.fetch(k)) }
    root = File.realpath(linux ? ".ci" : "runner")
    abort "shared root" unless directories.uniq.size == keys.size && directories.all? { |p| p.start_with?(root + "/") }
    directories.each do |path|
      marker = File.join(path, "owner")
      if dry
        File.open(marker, "wx") { |io| io.write(key) }
      else
        abort "lost isolated cache" unless File.read(marker) == key
      end
    end
    File.write("#{phase}-#{key}", directories.join("\n"))
    if ["reverse", "two", "Darwin handoff"].include?(variant) && !dry
      assigned.each_key { |worker| wait_for("run-#{worker}") }
      wait_for("ended-compiler") if key == "cli" && assigned.key?("compiler")
      wait_for("ended-cli") if key == "inference"
    end
    if key == "cli"
      rows.pop if dry && variant == "short list"
      unless dry
        rows.pop if variant == "short run"
        rows[1] = rows[0] if variant == "duplicate"
        rows[1][0] = files[0] if variant == "misplaced"
        rows[1][1] += 1 if variant == "wrong line"
        rows[1][2] = "another" if variant == "wrong name"
        rows.reverse! if variant == "wrong order"
        exit 0 if variant == "absent report"
        if variant == "malformed"
          File.write(report, "<testsuite>")
          exit 0
        end
      end
    end
  end

  File.open(report, "w") do |f|
    total = rows.length + (variant == "bad count" ? 1 : 0)
    pending = (variant == "pending" && !dry) ? 1 : 0
    failures = (variant == "failure count" && !dry) ? 1 : 0
    errors = (variant == "error count" && !dry) ? 1 : 0
    f.puts %(<testsuite tests="#{total}" skipped="#{pending}" errors="#{errors}" failures="#{failures}">)
    rows.each do |file, line, name|
      path = file
      if file == files.first
        path = linux && variant != "host path" ? "/mnt/#{file}" : File.expand_path(file)
      end
      close = variant == "skipped child" && !dry ? "><skipped/></testcase>" : "/>"
      f.puts %(  <testcase file="#{path}" classname="group" name="#{CGI.escapeHTML(name)}" line="#{line}"#{close})
    end
    f.puts "</testsuite>"
  end
  unless dry
    if variant == "symlink" && key == "cli"
      File.rename(report, report + ".old")
      File.symlink(report + ".old", report)
    end
    File.open("finish", "a") { |f| f.puts key }
    File.write("ended-#{key}", "")
    exit 7 if key == "cli" && variant == "nonzero"
  end
PROGRAM

def exercise(variant, error = nil, runner_temp: "runner", workers: "7", linux: false)
  Dir.mktmpdir("incremental") do |folder|
    Dir.chdir(folder) do
      FileUtils.mkdir_p(%w[bin .build .ci runner fallback])
      File.symlink(SCRIPTS, "scripts")
      FILES.each { |f| FileUtils.mkdir_p(File.dirname(f)); File.write(f, "") }
      active = variant == "two" ? FILES.first(5) : FILES
      linux_skip = nil
      if ["Darwin handoff", "missing declaration", "second omission", "registered handoff", "foreign declaration"].include?(variant)
        active = active + [DARWIN_HANDOFF] unless variant == "foreign declaration"
        linux_skip = LINUX_SKIPS.join(" ") unless variant == "missing declaration"
        File.write(DARWIN_HANDOFF, "") if active.include?(DARWIN_HANDOFF)
      end
      File.write("inputs", active.join("\n") + "\n")
      if linux
        File.write("runner/in-image", IMAGE)
        File.chmod(0o755, "runner/in-image")
      end
      File.write("bin/crystal", <<~'BUILD')
        #!/bin/sh
        printf '%s\n' "$@" >> built
        printf '%s\n' "${CRYSTAL_WORKERS-unset}" > build-workers
      BUILD
      File.write(".build/fork_spec", FAKE)
      FileUtils.chmod(0o755, %w[bin/crystal .build/fork_spec])
      skips = variant == "foreign skip" ? "spec/missing.cr" : FILES.last
      list = variant == "duplicate input" ? active + [active.first] : active
      env = { "CASE" => variant, "PART" => "incremental", "RUNNER_OS" => linux ? "Linux" : "macOS",
              "RUNNER_TEMP" => runner_temp == "runner" ? File.expand_path("runner") : runner_temp,
              "TMPDIR" => File.expand_path(runner_temp == "runner" ? "fallback" : "runner"),
              "CRYSTAL_WORKERS" => workers, "FORK_SPEC_FLAGS" => "-D strict_multi_assign",
              "INCREMENTAL_SPEC_GROUP" => list.join(" "), "SPEC_FILES_SKIPPED_HERE" => skips,
              "INCREMENTAL_SPEC_FILES_SKIPPED_ON_LINUX" => linux_skip,
              "SPEC_FILES_THAT_MAY_BE_ABSENT" => "", "FORK_SPEC_EXCLUDED" => "", "SPEC_SPLIT" => "1%2" }
      out, status = Open3.capture2e(env, "scripts/run_fork_spec_group.sh")
      expected = %w[build -D strict_multi_assign -o .build/fork_spec] + list
      raise "build order" unless File.readlines("built", chomp: true) == expected
      expected_workers = linux ? "unset" : (workers || "unset")
      raise "serial build must keep its worker setting" unless File.read("build-workers").chomp == expected_workers
      raise "private folders left by #{variant}" unless Dir.children("runner") == (linux ? ["in-image"] : []) && Dir.children(".ci").empty?
      if error
        raise "#{variant}: expected #{error}\n#{out}" unless !status.success? && out.include?("::error::#{error}")
        if ["short list", "omitted", "empty", "absent inventory", "skip registers", "foreign skip", "stale", "host path",
            "missing declaration", "second omission", "registered handoff", "foreign declaration"].include?(variant)
          raise "a worker executed after an invalid inventory" unless Dir["run-*"].empty?
        end
        raise "unfinished sibling" if variant == "nonzero" && Dir["ended-*"].size != 3
      else
        raise out unless status.success? && out.include?("every spec file of the group ran all its examples")
        order = variant == "two" ? %w[cli inference] : %w[compiler cli inference]
        raise "completion order" unless File.readlines("finish", chomp: true) == order
        if linux
          calls = File.readlines("image-calls", chomp: true)
          raise "one image build and both passes per worker" unless calls == ["build"] + ["run"] * (1 + 2 * order.size)
          raise "Linux must check the Mac-only skip" unless out.include?("#{FILES.last}: 1 of 1 examples ran") || variant == "two"
          if variant == "Darwin handoff"
            raise "Linux must account for the Darwin handoff" unless out.include?("#{DARWIN_HANDOFF}: skips this platform")
          end
        else
          raise out unless out.include?("#{FILES.last}: skips this platform")
        end
        count = order.size * (linux ? 3 : 2)
        raise "overlapping worker paths" unless Dir["run-*"].flat_map { |p| File.readlines(p, chomp: true) }.uniq.size == count
      end
      puts "ok   #{linux ? "Linux" : "Mac"} incremental #{variant} runner_temp=#{runner_temp.inspect} build_workers=#{workers.inspect}"
    end
  end
end

exercise("reverse")
exercise("reverse", runner_temp: "")
exercise("reverse", runner_temp: nil, workers: nil)
exercise("nonzero", "worker failed: cli (exit 7)")
exercise("duplicate input", "duplicate spec file")
exercise("omitted", "missing examples")
["foreign skip", "skip registers"].each { |c| exercise(c, "invalid platform skip") }
["short list", "short run", "duplicate", "misplaced", "wrong line", "wrong name", "wrong order"].each do |c|
  exercise(c, "example mismatch")
end
["empty", "absent inventory", "absent report", "malformed", "foreign file", "zero line", "empty name",
 "invalid line", "bad count", "stale", "pending", "symlink", "skipped child", "failure count",
 "error count"].each { |c| exercise(c, "invalid report") }

exercise("reverse", linux: true)
exercise("two", linux: true)
exercise("nonzero", "worker failed: cli (exit 7)", linux: true)
exercise("duplicate input", "duplicate spec file", linux: true)
exercise("omitted", "missing examples", linux: true)
exercise("Darwin handoff", linux: true)
exercise("missing declaration", "missing examples: #{DARWIN_HANDOFF}", linux: true)
exercise("second omission", "missing examples: #{FILES.last}", linux: true)
exercise("registered handoff", "invalid platform skip", linux: true)
exercise("foreign declaration", "invalid platform skip", linux: true)
["wrong order", "short list", "wrong name", "misplaced"].each { |c| exercise(c, "example mismatch", linux: true) }
["host path", "foreign file", "empty", "stale", "pending", "symlink", "malformed"].each do |c|
  exercise(c, "invalid report", linux: true)
end
