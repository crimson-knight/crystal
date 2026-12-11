require "./spec_helper"
require "./support/devtools_page"
require "http/server"
require "json"

# Proves WASM.md, the map of what a wasm32-wasi build of this fork can and
# cannot do. Every row of WASM.md's map tables names a proof in its last
# column; this spec builds and runs that proof under wasmtime and, when Chrome
# is installed, in headless Chrome, and expects the verdict WASM.md gives for
# that host (`works`, `partly` or `no`). A row whose behavior changes fails
# here until WASM.md says so, and a probe observation with no row fails too,
# so the map and the target stay in step.
#
# Needs the wasm32 tools (scripts/wasm32-tools.sh): CRYSTAL_SPEC_WASM32_LIBS,
# wasm-ld, wasm-opt and wasmtime. The browser half also needs Chrome
# (CRYSTAL_SPEC_CHROME, or Google Chrome or Chromium in its usual place).
# CRYSTAL_SPEC_WASM32_OUTPUT names a directory to keep what each probe printed
# under each host.
#
# Proof names, by their first word:
#
# - an observation (`fibers.channel`): a line `obs <proof> <verdict> <detail>`
#   that one of the probe programs prints (fixtures/wasm32-boundary/*.cr);
# - `guard.<name>`: fixtures/wasm32-boundary/unsupported/<name>.cr (built with
#   the flags of its `# flags: ...` line) must stop at compile time with the
#   message its `# error: ...` line names, by default the target's own
#   "wasm32-wasi ..." message (`no`);
# - `link.<name>`: the same program must fail to build because the library it
#   binds has no wasm32 build (`no`);
# - `import.host_function`: host_function.cr, whose module imports a function
#   the host must supply (`no` when the host cannot, so it does not load);
# - `crash.<name>` and `memory.total_heap`: programs that end the module, read
#   from their exit and what they printed;
# - `debug.fibers`: fibers.cr built without `--release`;
# - `build.<name>`: hello.cr built with other flags (`works` when it builds).
module Wasm32BoundaryProof
  FIXTURES     = File.join(__DIR__, "fixtures", "wasm32-boundary")
  MAP_PATH     = File.expand_path(File.join(__DIR__, "..", "..", "WASM.md"))
  LIBRARY_PATH = ENV["CRYSTAL_SPEC_WASM32_LIBS"]?

  # The flags of every probe build: the build WASM.md tells agents to ship.
  FLAGS = %w[--target wasm32-wasi --release]

  # The other flag sets the `build.*` proofs build hello.cr with.
  FLAGS_BY_BUILD_PROOF = {
    "build.target_only"   => %w[--target wasm32-wasi],
    "build.without_iconv" => FLAGS + %w[-Dwithout_iconv],
    "build.no_fibers"     => FLAGS + %w[-Dfrontend_no_fibers],
  }

  # The probe programs that print observation lines.
  LIST_OF_OBSERVING_PROBES = %w[fibers gc exceptions files time_random text no_network c_bindings]

  # The words a host column of WASM.md may hold.
  LIST_OF_VERDICTS = %w[works partly no]

  # The fewest live fibers a module must hold before `spawn` runs out of
  # linear memory, for WASM.md's "Many live fibers" row to stay true.
  MANY_FIBERS_FLOOR = 500

  # The folder the probe modules are built into, once per spec run.
  BUILD_DIRECTORY = File.join(Dir.tempdir, "wasm32-boundary-#{Process.pid}")

  # What one row of a WASM.md map table says.
  record MapRow, proof : String, verdict_by_host : Hash(String, String), line_number : Int32

  # One row of WASM.md's size table: the flags of a build of hello.cr and the
  # gzipped size it must stay under.
  record SizeRow, proof : String, list_of_flags : Array(String), gzip_ceiling : Int32, line_number : Int32

  # How a probe module ended under one host.
  record ProbeRun, output : String, exit_code : Int32?

  @@build_result_by_name = {} of String => Process::Result
  @@run_by_host_and_name = {} of {String, String} => ProbeRun

  # The rows of WASM.md whose last column names a proof.
  def self.map_rows : Array(MapRow)
    list_of_rows = [] of MapRow
    File.read_lines(MAP_PATH).each_with_index(1) do |line, line_number|
      cells = table_cells(line)
      next unless cells.size == 5
      next unless LIST_OF_VERDICTS.includes?(cells[1])
      proof_match = cells[4].match(/^`([a-z0-9_]+\.[a-z0-9_]+)`$/)
      raise "WASM.md:#{line_number} gives a verdict but no proof: #{line}" unless proof_match
      proof = proof_match[1]
      next if proof.starts_with?("size.")
      list_of_rows << MapRow.new(proof, {"wasmtime" => cells[1], "browser" => cells[2]}, line_number)
    end
    list_of_rows
  end

  # The rows of WASM.md's size table.
  def self.size_rows : Array(SizeRow)
    list_of_rows = [] of SizeRow
    File.read_lines(MAP_PATH).each_with_index(1) do |line, line_number|
      cells = table_cells(line)
      next unless cells.size == 5
      if proof_match = cells[4].match(/^`(size\.[a-z0-9_]+)`$/)
        list_of_rows << SizeRow.new(proof_match[1], cells[0].delete('`').split, cells[3].delete(",").to_i, line_number)
      end
    end
    list_of_rows
  end

  private def self.table_cells(line : String) : Array(String)
    return [] of String unless line.starts_with?('|')
    line.strip.strip('|').split('|').map(&.strip)
  end

  # Why the wasm32 half cannot run on this machine, or nil when it can.
  def self.missing_tool : String?
    return "CRYSTAL_SPEC_WASM32_LIBS is not set" unless LIBRARY_PATH
    return "wasm-ld is not on PATH" unless Process.find_executable("wasm-ld")
    return "wasm-opt is not on PATH" unless Process.find_executable("wasm-opt")
    return "wasmtime is not on PATH" unless Process.find_executable("wasmtime")
  end

  def self.chrome_path : String?
    list_of_candidates = [ENV["CRYSTAL_SPEC_CHROME"]?, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                          Process.find_executable("google-chrome"), Process.find_executable("chromium")]
    list_of_candidates.compact.find { |path| File::Info.executable?(path) }
  end

  # Builds *source* (relative to the fixtures folder) to `<name>.wasm` with
  # *list_of_flags*, once per spec run, and returns the build's result.
  def self.build(name : String, source : String, list_of_flags = FLAGS) : Process::Result
    @@build_result_by_name[name] ||= begin
      Dir.mkdir_p(BUILD_DIRECTORY)
      capture_result_within([crystal, "build", *list_of_flags, "-o", module_path(name), File.join(FIXTURES, source)],
        env: {"CRYSTAL_LIBRARY_PATH" => LIBRARY_PATH}, limit: 5.minutes)
    end
  end

  def self.module_path(name : String) : String
    File.join(BUILD_DIRECTORY, "#{name}.wasm")
  end

  # Runs the module built as *name* under *host*, once per spec run.
  def self.run(host : String, name : String) : ProbeRun
    @@run_by_host_and_name[{host, name}] ||= begin
      probe_run = host == "browser" ? run_in_browser(name) : run_under_wasmtime(name)
      if output_directory = ENV["CRYSTAL_SPEC_WASM32_OUTPUT"]?
        Dir.mkdir_p(output_directory)
        File.write(File.join(output_directory, "#{name}.#{host}.txt"), "exit #{probe_run.exit_code.inspect}\n#{probe_run.output}")
        STDERR.puts "== #{name} under #{host}: exit #{probe_run.exit_code.inspect}", probe_run.output.lines.last(30).join('\n')
      end
      probe_run
    end
  end

  # Runs a module under wasmtime with a preopened /sandbox, two arguments,
  # one line on standard input and `WASM_HOST=wasmtime`. Its output is what
  # it printed to standard output and standard error, then `exit <code>`.
  private def self.run_under_wasmtime(name : String) : ProbeRun
    sandbox = File.join(BUILD_DIRECTORY, "sandbox-#{name}")
    Dir.mkdir_p(sandbox)
    standard_input = File.join(BUILD_DIRECTORY, "standard-input.txt")
    File.write(standard_input, "line from the host\n")
    command = ["wasmtime", "run", "-W", "exceptions=y", "--dir", "#{sandbox}::/sandbox", "--env", "WASM_HOST=wasmtime",
               module_path(name), "first", "second"].map { |argument| Process.quote_posix(argument) }.join(' ')
    result = capture_result_within(["sh", "-c", "exec #{command} < #{Process.quote_posix(standard_input)} 2>&1"], limit: 3.minutes)
    ProbeRun.new(result.output, result.status.exit_code?)
  end

  # Runs a module in headless Chrome through browser/runner.html, served with
  # the fork's WASI shim by a local HTTP server. The spec drives Chrome over
  # the DevTools protocol: it opens the page, then reads <pre id=observations>
  # until the runner marks it finished.
  private def self.run_in_browser(name : String) : ProbeRun
    chrome = chrome_path || raise "no Chrome to run #{name} in"
    site = File.join(BUILD_DIRECTORY, "site")
    Dir.mkdir_p(site)
    File.copy(File.join(FIXTURES, "browser", "runner.html"), File.join(site, "runner.html"))
    File.copy(File.join(FIXTURES, "browser", "runner.js"), File.join(site, "runner.js"))
    File.copy(File.expand_path(File.join(__DIR__, "..", "..", "samples", "wasm", "frontend", "crystal_wasi.mjs")), File.join(site, "crystal_wasi.js"))
    File.copy(module_path(name), File.join(site, "#{name}.wasm"))
    server = HTTP::Server.new([HTTP::StaticFileHandler.new(site, directory_listing: false)])
    site_address = server.bind_tcp("127.0.0.1", 0)
    spawn { server.listen }
    debugging_port = unused_port
    # --use-mock-keychain: started without a login session (over ssh, in CI),
    # Chrome on macOS otherwise waits on the keychain and never loads a page.
    chrome_process = Process.new(chrome, ["--headless=new", "--use-mock-keychain", "--no-first-run", "--no-default-browser-check", "--disable-gpu",
                                          "--user-data-dir=#{File.join(BUILD_DIRECTORY, "chrome-profile-#{name}")}",
                                          "--remote-debugging-port=#{debugging_port}", "about:blank"],
      input: Process::Redirect::Close, output: Process::Redirect::Close, error: Process::Redirect::Close)
    begin
      text = DevtoolsPage.new(debugging_port).text_of_finished_runner("http://127.0.0.1:#{site_address.port}/runner.html?module=#{name}.wasm")
    rescue error : DevtoolsPage::Error
      text = "browser run failed: #{error.message}"
    ensure
      chrome_process.terminate(graceful: false) unless chrome_process.terminated?
      chrome_process.wait
      server.close
    end
    exit_text = text[/^exit (\d+)$/m, 1]?
    ProbeRun.new(text, exit_text ? exit_text.to_i : nil)
  end

  private def self.unused_port : Int32
    listener = TCPServer.new("127.0.0.1", 0)
    port = listener.local_address.port
    listener.close
    port
  end

  # The observation lines every observing probe printed under *host*.
  def self.observations(host : String) : Hash(String, String)
    verdict_by_proof = {} of String => String
    LIST_OF_OBSERVING_PROBES.each do |name|
      build(name, "#{name}.cr").should be_success
      run(host, name).output.scan(/^obs (\S+) (works|partly|no) /m) do |match|
        verdict_by_proof[match[1]] = match[2]
      end
    end
    verdict_by_proof
  end

  # The verdict *proof* shows under *host*, in WASM.md's words, or a short
  # description of what happened instead.
  def self.observed_verdict(host : String, proof : String) : String
    kind, name = proof.split('.', 2)
    case kind
    when "guard"
      source = File.join("unsupported", "#{name}.cr")
      result = build("guard_#{name}", source, FLAGS + extra_flags_of(source))
      return "built without a compile-time error" if result.status.success?
      result.error.includes?("Error: #{expected_error_of(source)}") ? "no" : "failed to build for another reason: #{first_error(result)}"
    when "link"
      result = build("link_#{name}", File.join("unsupported", "#{name}.cr"))
      result.status.success? ? "built" : "no"
    when "debug"
      build("debug_#{name}", "#{name}.cr", %w[--target wasm32-wasi]).should be_success
      output = run(host, "debug_#{name}").output
      return "works" if output.includes?("obs fibers.spawn_yield works")
      output.includes?("uninitialized element") || output.includes?("trap") ? "no" : "not observed: #{output}"
    when "build"
      build("build_#{name}", "hello.cr", FLAGS_BY_BUILD_PROOF[proof]).status.success? ? "works" : "no"
    when "crash"
      build("crash_#{name}", File.join("crash", "#{name}.cr")).should be_success
      crash_verdict(name, run(host, "crash_#{name}"))
    when "import"
      build("host_function", "host_function.cr").should be_success
      output = run(host, "host_function").output
      return "no" if output.includes?("unknown import")
      output[/^obs #{Regex.escape(proof)} (works|partly|no) /m, 1]? || "not observed: #{output}"
    when "memory"
      build("memory", "memory.cr").should be_success
      run(host, "memory").output.includes?("held every step") ? "works" : "partly"
    else
      observations(host)[proof]? || "not observed"
    end
  end

  private def self.crash_verdict(name : String, run : ProbeRun) : String
    case name
    when "stack_overflow"
      run.output.includes?("rescued") ? "works" : "no"
    when "unhandled"
      run.exit_code == 1 && run.output.includes?("unhandled probe") && run.output.includes?("at_exit ran") ? "works" : "exit #{run.exit_code.inspect}: #{run.output}"
    when "fiber_unhandled"
      run.output.includes?("main continued") ? "works" : "no"
    when "many_fibers"
      return "works" if run.output.includes?("held every fiber")
      if stopped_count = run.output[/^stopped at (\d+): RuntimeError: Cannot allocate new fiber stack/m, 1]?
        return "partly" if stopped_count.to_i >= MANY_FIBERS_FLOOR
      end
      "ended in another way: #{run.output}"
    else
      "no crash rule for #{name}"
    end
  end

  # The flags a guard program asks for in a `# flags: ...` line.
  private def self.extra_flags_of(source : String) : Array(String)
    flags_text = header_value(source, "flags")
    flags_text ? flags_text.split : [] of String
  end

  # How the compile-time error of a guard program begins: its `# error: ...`
  # line, which every guard program carries.
  private def self.expected_error_of(source : String) : String
    header_value(source, "error") || raise "#{source} has no `# error: ...` line naming the compile-time error it expects"
  end

  private def self.header_value(source : String, key : String) : String?
    File.read_lines(File.join(FIXTURES, source)).each do |line|
      break unless line.starts_with?('#')
      return line.lchop("# #{key}: ") if line.starts_with?("# #{key}: ")
    end
  end

  def self.first_error(result : Process::Result) : String
    result.error.lines.find(&.starts_with?("Error")) || result.error.lines.last? || ""
  end

  # The gzipped size of the module built as *name*.
  def self.gzip_size(name : String) : Int32
    compressed = IO::Memory.new
    Process.run("gzip", ["-9", "-c", module_path(name)], output: compressed).should be_success
    compressed.size
  end
end

describe "WASM.md, the map of the wasm32-wasi boundary" do
  list_of_rows = Wasm32BoundaryProof.map_rows

  it "has map rows, each with a verdict for both hosts and its own proof" do
    list_of_rows.size.should be > 40
    list_of_rows.each do |row|
      row.verdict_by_host.each_value do |verdict|
        fail "WASM.md:#{row.line_number} has `#{verdict}`, not one of #{Wasm32BoundaryProof::LIST_OF_VERDICTS}" unless Wasm32BoundaryProof::LIST_OF_VERDICTS.includes?(verdict)
      end
    end
    list_of_rows.map(&.proof).tally.select { |_, count| count > 1 }.keys.should be_empty
  end

  it "has a headline whose counts match its map rows" do
    headline = File.read(Wasm32BoundaryProof::MAP_PATH)
      .match(/of (\d+) measured rows, (\d+) work on both hosts, (\d+) work partly or on one host only, and (\d+) are not supported/)
    fail "WASM.md has no headline with its row counts" unless headline
    list_of_verdict_pairs = list_of_rows.map { |row| {row.verdict_by_host["wasmtime"], row.verdict_by_host["browser"]} }
    working_count = list_of_verdict_pairs.count({"works", "works"})
    unsupported_count = list_of_verdict_pairs.count({"no", "no"})
    {headline[1].to_i, headline[2].to_i, headline[3].to_i, headline[4].to_i}.should eq(
      {list_of_rows.size, working_count, list_of_rows.size - working_count - unsupported_count, unsupported_count})
  end

  {"wasmtime", "browser"}.each do |host|
    describe "under #{host}" do
      list_of_rows.each do |row|
        it "#{row.proof}: #{row.verdict_by_host[host]} (WASM.md:#{row.line_number})" do
          if missing = Wasm32BoundaryProof.missing_tool
            pending! missing
          end
          pending! "no Chrome on this machine" if host == "browser" && Wasm32BoundaryProof.chrome_path.nil?
          Wasm32BoundaryProof.observed_verdict(host, row.proof).should eq(row.verdict_by_host[host])
        end
      end

      it "has a WASM.md row for every observation the probes print" do
        if missing = Wasm32BoundaryProof.missing_tool
          pending! missing
        end
        pending! "no Chrome on this machine" if host == "browser" && Wasm32BoundaryProof.chrome_path.nil?
        documented = list_of_rows.map(&.proof).to_set
        Wasm32BoundaryProof.observations(host).keys.reject { |proof| documented.includes?(proof) }.should be_empty
      end
    end
  end

  describe "size" do
    Wasm32BoundaryProof.size_rows.each do |row|
      it "#{row.proof} stays under #{row.gzip_ceiling} bytes gzipped (WASM.md:#{row.line_number})" do
        if missing = Wasm32BoundaryProof.missing_tool
          pending! missing
        end
        Wasm32BoundaryProof.build(row.proof, "hello.cr", row.list_of_flags).should be_success
        Wasm32BoundaryProof.gzip_size(row.proof).should be <= row.gzip_ceiling
      end
    end
  end
end
