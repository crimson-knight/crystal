#!/usr/bin/env ruby
# frozen_string_literal: true

require "base64"
require "digest"
require "fileutils"
require "json"
require "optparse"
require "tempfile"
require "tmpdir"
require "timeout"
require "uri"
require "zlib"

# Both hosts consume the same bytes. Compiler failures and host failures have
# separate channels from guest stderr and the full signed i32 exit status.
class Ladder
  ROOT = File.join(__dir__, "ladder")
  HOST = File.join(__dir__, "host.mjs")
  CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  RUNGS = (1..16).to_a.freeze

  def initialize(compiler, root: ROOT, save: nil)
    @compiler = File.expand_path(compiler)
    @root = root
    @save = save
  end

  # Limit the whole process group, including children of bin/crystal and Chrome.
  def self.command(*argv, seconds: 60)
    Tempfile.create("stdout") do |out|
      Tempfile.create("stderr") do |err|
        pid = Process.spawn(*argv, in: File::NULL, out: out, err: err, pgroup: true)
        begin
          status = Timeout.timeout(seconds) { Process.wait2(pid).last }
        rescue Timeout::Error
          Process.kill("KILL", -pid) rescue nil
          Process.wait(pid) rescue nil
          raise "#{File.basename(argv.first)} timed out after #{seconds}s: #{File.binread(err.path).byteslice(0, 1200)}"
        end
        diagnostic = File.binread(err.path)
        result = File.binread(out.path)
        raise "#{status.inspect} #{diagnostic}#{result}" unless status.success?
        warn diagnostic if diagnostic.match?(/warning:/i)
        result
      end
    end
  end

  def self.sizes(bytes)
    [bytes.bytesize, Zlib.gzip(bytes, level: 9).bytesize]
  end

  # On unattended Macs a profile can keep Chrome alive after --dump-dom.
  # Read a complete document, then close only this invocation's group.
  def chrome_document(*argv)
    Tempfile.create("chrome") do |err|
      IO.pipe do |reader, writer|
        pid = Process.spawn(*argv, in: File::NULL, out: writer, err: err, pgroup: true)
        writer.close
        begin
          dom = Timeout.timeout(60) { reader.gets("</html>") }
          raise "incomplete Chrome document: #{File.binread(err.path)}" unless dom&.end_with?("</html>")
          dom
        ensure
          Process.kill("TERM", -pid) rescue nil
          begin
            Timeout.timeout(2) { Process.wait(pid) }
          rescue Timeout::Error
            Process.kill("KILL", -pid) rescue nil
            Process.wait(pid)
          end
        end
      end
    end
  end

  def execute(engine, dir, wasm)
    # Use a module data URL to run from a local file with Chrome's default
    # file-origin policy. Never interpolate guest output into HTML or source.
    code = <<~JS
      import {run} from "data:text/javascript;base64,#{Base64.strict_encode64(File.binread(HOST))}";
      const bytes = Uint8Array.from(atob("#{Base64.strict_encode64(wasm)}"), c => c.charCodeAt(0));
      let result;
      try {
        const {stdout, stderr, code} = run(bytes);
        result = JSON.stringify({stdout: Array.from(stdout), stderr: Array.from(stderr), code});
      } catch (error) {
        result = JSON.stringify({error: String(error)});
      }
    JS
    if engine == "Node"
      script = File.join(dir, "run.mjs")
      File.write(script, code + "console.log(result);\n")
      raw = Ladder.command("node", script)
    else
      page = File.join(dir, "run.html")
      File.write(page, <<~HTML)
        <!doctype html><meta charset="utf-8"><pre id="result"></pre>
        <script type="module">
        #{code}
        document.getElementById("result").textContent = btoa(unescape(encodeURIComponent(result)));
        </script>
      HTML
      dom = chrome_document(ENV.fetch("CHROME", CHROME), "--headless", "--no-first-run",
                           "--disable-background-networking", "--disable-extensions", "--disable-gpu",
                           "--use-mock-keychain", "--no-default-browser-check", "--disable-sync",
                           "--no-proxy-server", "--disable-component-update", "--timeout=8000",
                           "--user-data-dir=#{dir}/profile", "--dump-dom",
                           "file://#{URI::DEFAULT_PARSER.escape(page)}")
      matches = dom.scan(%r{<pre id="result">([A-Za-z0-9+/=]+)</pre>})
      raise "no unique Chrome result" unless matches.length == 1
      raw = Base64.strict_decode64(matches.first.first)
    end
    result = JSON.parse(raw)
    raise result.fetch("error") if result.key?("error")
    result
  end

  def compare(result, expected)
    errors = []
    %w[stdout stderr].each do |stream|
      target = stream == "stdout" ? expected : "".b
      actual = result.fetch(stream).pack("C*")
      next if actual == target
      index = (0...[target.bytesize, actual.bytesize].max).find { |i| target.getbyte(i) != actual.getbyte(i) }
      errors << "#{stream} byte #{index}: expected #{target.getbyte(index) || 'EOF'}, got #{actual.getbyte(index) || 'EOF'}"
    end
    errors << "exit #{result.fetch('code')}, expected 0" unless result.fetch("code") == 0
    raise errors.join(", ") unless errors.empty?
  end

  def check(number)
    id = format("%02d", number)
    row = [id, "-", "-", "-", "-", "-", "-"]
    stage = 1
    Dir.mktmpdir("rung-#{id}-") do |dir|
      sources = Dir.glob(File.join(@root, "#{id}_*.cr"))
      raise "expected one input, found #{sources.length}" unless sources.length == 1
      source = sources.first
      row[0] = File.basename(source, ".cr")
      expected = File.binread(source.sub(/\.cr\z/, ".out"))
      path = File.join(dir, "result.wasm")
      Ladder.command(@compiler, "build", "--target", "wasm32-gc", "--prelude",
                     "wasm_gc/prelude", source, "-o", path, seconds: 840)
      raise "compiler produced no module" unless File.size?(path)
      wasm = File.binread(path)
      row[1] = "ok"
      row[5], row[6] = Ladder.sizes(wasm)
      stage = 2
      Ladder.command("wasm-tools", "validate", path)
      wat = Ladder.command("wasm-tools", "print", path)
      raise "expected a managed byte array" unless wat.include?("(array (mut i8))")
      row[2] = "ok"
      if @save
        FileUtils.mkdir_p(@save)
        File.binwrite(File.join(@save, "#{row[0]}.wasm"), wasm)
        File.binwrite(File.join(@save, "#{row[0]}.wat"), wat)
        warn "#{row[0]} sha256=#{Digest::SHA256.hexdigest(wasm)}"
      end
      %w[Node Chrome].each_with_index do |engine, i|
        begin
          compare(execute(engine, dir, wasm), expected)
          row[i + 3] = "ok"
        rescue StandardError => e
          row[i + 3] = "FAIL"
          warn "#{row[0]} #{engine}: #{e.message}"
        end
      end
    end
    row
  rescue StandardError => e
    row[stage] = "FAIL"
    warn "#{row[0]} #{stage == 1 ? 'compile/input' : 'validate'}: #{e.message}"
    row
  end

  def run(rungs)
    raise ArgumentError, "expected rungs 1..16" if rungs.empty? || !(rungs - RUNGS).empty?
    rows = rungs.map { |number| check(number) }
    [%w[rung compile validate Node Chrome raw gzip], *rows].each do |row|
      puts format("%-18s %-8s %-9s %-6s %-7s %9s %9s", *row)
    end
    rows.all? { |row| row[1..4] == %w[ok ok ok ok] }
  end
end

if $PROGRAM_NAME == __FILE__
  compiler = save = nil
  rungs = []
  parser = OptionParser.new do |o|
    o.banner = "Usage: ruby run_ladder.rb --compiler PATH [--rung N ...] [--save DIR]"
    o.on("--compiler PATH") { |path| compiler = path }
    o.on("--rung N", /\A(?:0?[1-9]|1[0-6])\z/) { |id| rungs << id.to_i }
    o.on("--save DIR") { |dir| save = dir }
  end
  begin
    parser.parse!
    raise OptionParser::MissingArgument, "--compiler PATH" if compiler.to_s.empty?
    raise OptionParser::InvalidArgument, ARGV.join(" ") unless ARGV.empty?
  rescue OptionParser::ParseError => e
    warn e.message, parser
    exit 2
  end
  exit(Ladder.new(compiler, save: save).run(rungs.empty? ? Ladder::RUNGS : rungs.uniq) ? 0 : 1)
end
