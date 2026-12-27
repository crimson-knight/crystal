require "../../spec_helper"

private alias Mode = Crystal::ParseMode
private alias Inputs = Crystal::ParseInputs

describe Crystal::ParseMode do
  it "changes the default only for a fully known native build" do
    facts = Crystal::ParseRules::ROUTE.transform_values { true }
    Mode.select(facts, nil).should eq(Mode::Ordered)
    Mode.select(facts, "0").should eq(Mode::Ordered)
    ["", "00", "1", "false", " 0"].each do |override|
      Mode.select(facts, override).should eq(Mode::Eager)
    end
    Crystal::ParseRules::ROUTE.each_key do |key|
      facts[key] = false
      Mode.select(facts, nil).should be_nil
      facts.delete(key)
      Mode.select(facts, nil).should be_nil
      facts[key] = true
    end
    Crystal::Compiler.new.parse_mode.should be_nil
  end

  it "leaves neighboring CLI configurations on their existing parser policy" do
    with_tempfile("neighbor.cr") do |path|
      File.write(path, "")
      Crystal::Command.new([path]).parse_build_for_spec.compiler.parse_mode.should be_nil
      ["--release", "-O1", "--no-debug", "--no-codegen", "--single-module", "--prelude=empty", "--cross-compile", "--emit=llvm-ir"].each do |option|
        request = Crystal::Command.new(["--incremental", option, path]).parse_build_for_spec
        request.compiler.parse_mode.should be_nil, option
      end
    end
  end

  it "preserves the class, full message and status of invalid options" do
    with_tempfile("main.cr") do |path|
      File.write(path, "")
      error = expect_raises(Crystal::CompilerError) do
        Crystal::Command.new(["--no-cache", "--incremental", path]).parse_build_for_spec
      end
      error.class.should eq(Crystal::CompilerError)
      error.message.should eq("--no-cache and --incremental are mutually exclusive")
      error.status.should eq(1)
    end
  end

  it "admits both receipt edges and refuses zero and the next value" do
    Inputs.fits?(1_u32, 1_u64).should be_true
    Inputs.fits?(Inputs::MAX_ENTRIES, Inputs::MAX_BYTES.to_u64).should be_true
    Inputs.fits?(0_u32, 1_u64).should be_false
    Inputs.fits?(1_u32, 0_u64).should be_false
    Inputs.fits?(Inputs::MAX_ENTRIES + 1_u32, 1_u64).should be_false
    Inputs.fits?(1_u32, Inputs::MAX_BYTES.to_u64 + 1_u64).should be_false
    Inputs.ticket?("f" * 32).should be_true
    ["", "f" * 31, "g" * 32, "f" * 33].each { |text| Inputs.ticket?(text).should be_false }
    with_tempdir do
      Crystal::IncrementalCache.load(".", "v", "target", [] of String, "prelude", bounded: true).should be_nil
      ["", "{", %({"compiler_version":"v")].each do |text|
        File.write(Crystal::IncrementalCache::CACHE_FILENAME, text)
        Crystal::IncrementalCache.load(".", "v", "target", [] of String, "prelude", bounded: true).should be_nil
      end
    end
  end
end

describe ".begin_request" do
  context "at the boundary of the first request" do
    it "writes one complete nonce" do
      with_tempdir { Inputs.begin_request(".").bytesize.should eq(32) }
    end
  end

  context "just past the boundary with a second request" do
    it "invalidates the first ticket" do
      with_tempdir do
        first = Inputs.begin_request(".")
        Inputs.begin_request(".")
        Inputs.current?(".", first).should be_false
      end
    end
  end

  it "allows publication only after a completed link and rejects a late A after A-B-A" do
    with_tempdir do
      Inputs.current?(".", "a" * 32).should be_false
      first = Inputs.begin_request(".")
      Inputs.current?(".", first).should be_true
      Inputs.publish?(".", first).should be_false
      File.write("app", "first")
      Crystal::LinkRecord.write(".", "app", "link", [] of String, [] of String, first)
      Inputs.publish?(".", first).should be_true
      second = Inputs.begin_request(".")
      Inputs.publish?(".", first).should be_false
      Inputs.publish?(".", second).should be_false
      restored = Inputs.begin_request(".")
      error = expect_raises(Crystal::CompilerError) { Inputs.check_current(".", first) }
      error.class.should eq(Crystal::CompilerError)
      error.message.should eq("incremental build superseded by another request")
      error.status.should eq(1)
      File.read("app").should eq("first")
      Crystal::LinkRecord.write(".", "app", "link", [] of String, [] of String, restored)
      Inputs.publish?(".", restored).should be_true
      Inputs.publish?(".", first).should be_false
      File.delete("parse.request")
      Inputs.publish?(".", restored).should be_false
    end
  end
end

class Crystal::Command
  # Exercises validation before the CLI converts the exception into an exit.
  def parse_build_for_spec : CompilerConfig
    create_compiler "build"
  end
end

describe ".select" do
  it "chooses eager parsing for an explicit one" do
    Mode.select(Crystal::ParseRules::ROUTE.transform_values { true }, "1").should eq(Mode::Eager)
  end

  context "at the boundary with an exact override" do
    it "checks .select at the boundary with an exact override" do
      Mode.select(Crystal::ParseRules::ROUTE.transform_values { true }, "0").should eq(Mode::Ordered)
    end
  end

  context "just past the boundary with a missing condition" do
    it "checks .select just past the boundary with a missing condition" do
      Mode.select({:build => true}, "0").should be_nil
    end
  end
end

describe "#identity" do
  it "names eager provenance" do
    Mode::Eager.identity.should eq("parse-v1:eager|")
  end

  context "at the boundary with the same effective mode" do
    it "checks #identity at the boundary with the same effective mode" do
      Mode::Ordered.identity.should eq("parse-v1:ordered|")
    end
  end

  context "just past the boundary with the opposite mode" do
    it "checks #identity just past the boundary with the opposite mode" do
      Mode::Eager.identity.starts_with?(Mode::Ordered.identity).should be_false
    end
  end
end

describe ".fits?" do
  it "admits a typical source list" do
    Inputs.fits?(400_u32, 90_000_u64).should be_true
  end

  context "at the boundary of the byte budget" do
    it "checks .fits? at the boundary of the byte budget" do
      Inputs.fits?(1_u32, Inputs::MAX_BYTES.to_u64).should be_true
    end
  end

  context "just past the boundary of the byte budget" do
    it "checks .fits? just past the boundary of the byte budget" do
      Inputs.fits?(1_u32, Inputs::MAX_BYTES.to_u64 + 1_u64).should be_false
    end
  end
end

describe ".ticket?" do
  it "accepts mixed lowercase hexadecimal digits" do
    Inputs.ticket?("abcdef01" * 4).should be_true
  end

  context "at the boundary of a full nonce" do
    it "checks .ticket? at the boundary of a full nonce" do
      Inputs.ticket?("0" * 32).should be_true
    end
  end

  context "just past the boundary of a truncated nonce" do
    it "checks .ticket? just past the boundary of a truncated nonce" do
      Inputs.ticket?("0" * 31).should be_false
    end
  end
end

describe ".digest" do
  it "distinguishes two equal-length templates" do
    Inputs.digest("old").should_not eq(Inputs.digest("new"))
  end

  context "at the boundary with an empty file" do
    it "checks .digest at the boundary with an empty file" do
      Inputs.digest("").should eq(Crystal::Digest::SHA256.hexdigest(""))
    end
  end

  context "just past the boundary with a missing file" do
    it "checks .digest just past the boundary with a missing file" do
      Inputs.digest(nil).should be_nil
    end
  end
end

describe ".current?" do
  it "distinguishes two requests for one output" do
    with_tempdir do
      first = Inputs.begin_request(".")
      Inputs.begin_request(".")
      Inputs.current?(".", first).should be_false
    end
  end

  context "at the boundary with a live request" do
    it "checks .current? at the boundary with a live request" do
      with_tempdir do
        Inputs.current?(".", Inputs.begin_request(".")).should be_true
      end
    end
  end

  context "just past the boundary with a lost request" do
    it "checks .current? just past the boundary with a lost request" do
      with_tempdir do
        Inputs.current?(".", "0" * 32).should be_false
      end
    end
  end
end

describe ".check_current" do
  it "preserves the ordinary path for an untracked build" do
    Inputs.check_current(".", nil).should be_nil
  end

  context "at the boundary when linking" do
    it "checks .check_current at the boundary when linking" do
      with_tempdir do
        Inputs.check_current(".", Inputs.begin_request(".")).should be_nil
      end
    end
  end

  context "just past the boundary when the ticket is missing" do
    it "checks .check_current just past the boundary when the ticket is missing" do
      with_tempdir do
        error = expect_raises(Crystal::CompilerError) { Inputs.check_current(".", "0" * 32) }
        error.class.should eq(Crystal::CompilerError)
        error.message.should eq("incremental build superseded by another request")
        error.status.should eq(1)
      end
    end
  end
end

describe "#input_record" do
  it "returns the one-shot recorder" do
    program = Crystal::Program.new
    program.parse_record = recorder = Crystal::InferReuse::SourceRecord.new
    program.input_record.should eq(recorder)
  end

  context "at the boundary for a server recorder" do
    it "checks #input_record at the boundary for a server recorder" do
      program = Crystal::Program.new
      program.infer_reuse_record = server = Crystal::InferReuse::SourceRecord.new
      program.input_record.should eq(server)
    end
  end

  context "just past the boundary for an untracked build" do
    it "checks #input_record just past the boundary for an untracked build" do
      Crystal::Program.new.input_record.should be_nil
    end
  end
end

private def observe_macro(method : String, argument : String) : Crystal::InferReuse::SourceRecord
  program = Crystal::Program.new
  program.parse_record = record = Crystal::InferReuse::SourceRecord.new
  interpreter = Crystal::MacroInterpreter.new(program, program, program, nil)
  call = Crystal::Call.new(method, Crystal::StringLiteral.new(argument))
  if method == "env"
    interpreter.interpret_env(call)
  else
    interpreter.interpret_read_file(call, true)
  end
  record
end

describe "#interpret_env" do
  it "observes a variable read by the macro interpreter" do
    observe_macro("env", "HOME").env_value_by_name.has_key?("HOME").should be_true
  end

  context "at the boundary when the variable is set" do
    it "checks #interpret_env at the boundary when the variable is set" do
      observe_macro("env", "PATH").env_value_by_name["PATH"].should eq(ENV.fetch("PATH"))
    end
  end

  context "just past the boundary when the variable is absent" do
    it "checks #interpret_env just past the boundary when the variable is absent" do
      observe_macro("env", "CRYSTAL_PARSE_ABSENT_SPEC").env_value_by_name["CRYSTAL_PARSE_ABSENT_SPEC"].should be_nil
    end
  end
end

describe "#interpret_read_file" do
  it "captures the actual macro contents" do
    with_tempfile("template") do |path|
      File.write(path, "page")
      observe_macro("read_file?", path).content_by_read_file[path].should eq("page")
    end
  end

  context "at the boundary when the file is empty" do
    it "checks #interpret_read_file at the boundary when the file is empty" do
      with_tempfile("empty") do |path|
        File.write(path, "")
        observe_macro("read_file?", path).content_by_read_file[path].should eq("")
      end
    end
  end

  context "just past the boundary when the file is absent" do
    it "checks #interpret_read_file just past the boundary when the file is absent" do
      with_tempfile("absent") do |path|
        observe_macro("read_file?", path).content_by_read_file[path].should be_nil
      end
    end
  end
end

private def parser_receipt(record : Crystal::InferReuse::SourceRecord) : Crystal::IncrementalCacheData
  record.add_require("./part", File.expand_path("main.cr"), [File.expand_path("part.cr")])
  sources = {"main.cr" => Crystal::FileFingerprint.new("main.cr", 0_i64, Crystal::Digest::SHA256.hexdigest("a"), 1_i64)}
  inputs = Inputs.capture(record, "a" * 32, sources)
  Crystal::IncrementalCacheData.new("v", "target", [] of String, "prelude", sources,
    working_directory: Dir.current, build_shape_identity: Mode::Ordered.identity, parse_inputs: inputs)
end

private def load_receipt : Crystal::IncrementalCacheData?
  Crystal::IncrementalCache.load(".", "v", "target", [] of String, "prelude", bounded: true)
end

private def linked_receipt?(source : String, generation : String = "a" * 32) : Bool
  File.write("part.cr", "")
  File.write("app", "image")
  Crystal::LinkRecord.write(".", "app", "link", [] of String, [] of String, generation)
  link = Crystal::LinkRecord.read?(".") || raise "missing link record"
  receipt = parser_receipt(Crystal::InferReuse::SourceRecord.new)
  receipt.valid_for?(Crystal::Program.new, Crystal::Compiler::Source.new("main.cr", source), Mode::Ordered.identity, link, {} of String => String)
end

describe ".capture" do
  it "records the standard collector query and refuses a second unverified command" do
    record = Crystal::InferReuse::SourceRecord.new
    # Interpolating the Link annotation preserves the literal's quotes.
    record.add_command_output(%(pkg-config "bdw-gc" --silence-errors --modversion || printf "0.0.0"), "8.2.12")
    parser_receipt(record).parse_inputs.try(&.collector_version).should eq("8.2.12")
    record.add_command_output("other", "value")
    parser_receipt(record).parse_inputs.should be_nil
  end

  it "refuses a missing command result" do
    record = Crystal::InferReuse::SourceRecord.new
    record.add_command_output(Inputs::COLLECTOR_QUERY, nil)
    parser_receipt(record).parse_inputs.should be_nil
  end

  it "stores a digest of the observed environment value" do
    record = Crystal::InferReuse::SourceRecord.new
    record.add_env_read("TEST", "hello")
    inputs = parser_receipt(record).parse_inputs || raise "missing observations"
    inputs.environment["TEST"].should eq(Inputs.digest("hello"))
  end

  context "at the boundary of observable inputs" do
    it "checks .capture at the boundary of observable inputs" do
      parser_receipt(Crystal::InferReuse::SourceRecord.new).parse_inputs.should_not be_nil
    end
  end

  context "just past the boundary with an opaque shell command" do
    it "checks .capture just past the boundary with an opaque shell command" do
      record = Crystal::InferReuse::SourceRecord.new
      record.add_command_output("command", "text")
      parser_receipt(record).parse_inputs.should be_nil
    end
  end
end

describe "#valid_for?" do
  it "checks the linked generation against the saved inputs" do
    with_tempdir { linked_receipt?("a", "b" * 32).should be_false }
  end

  context "at the boundary with the original bytes" do
    it "checks #valid_for? at the boundary with the original bytes" do
      with_tempdir { linked_receipt?("a").should be_true }
    end
  end

  context "just past the boundary with one replaced byte" do
    it "checks #valid_for? just past the boundary with one replaced byte" do
      with_tempdir { linked_receipt?("b").should be_false }
    end
  end
end

describe "#matches?" do
  it "rejects an environment change with identical sources" do
    with_tempdir do
      File.write("part.cr", "")
      record = Crystal::InferReuse::SourceRecord.new
      record.add_env_read("TEST", "hello")
      inputs = parser_receipt(record).parse_inputs || raise "missing observations"
      contents = {"main.cr" => "a"}
      inputs.matches?(Crystal::Program.new, "shape", "shape", contents, contents, true, true, {"TEST" => "other"}).should be_false
    end
  end

  context "at the boundary with unchanged resolution" do
    it "checks #matches? at the boundary with unchanged resolution" do
      with_tempdir { linked_receipt?("a").should be_true }
    end
  end

  context "just past the boundary with the provider removed" do
    it "checks #matches? just past the boundary with the provider removed" do
      with_tempdir do
        inputs = parser_receipt(Crystal::InferReuse::SourceRecord.new).parse_inputs || raise "missing inputs"
        contents = {"main.cr" => "a"}
        inputs.matches?(Crystal::Program.new, "shape", "shape", contents, contents, true, true, {} of String => String).should be_false
      end
    end
  end
end

describe ".load" do
  it "rejects a cache from another target" do
    with_tempdir do
      Crystal::IncrementalCache.save(".", parser_receipt(Crystal::InferReuse::SourceRecord.new))
      Crystal::IncrementalCache.load(".", "v", "other", [] of String, "prelude", bounded: true).should be_nil
    end
  end

  context "at the boundary with a complete receipt" do
    it "checks .load at the boundary with a complete receipt" do
      with_tempdir do
        Crystal::IncrementalCache.save(".", parser_receipt(Crystal::InferReuse::SourceRecord.new))
        load_receipt.should_not be_nil
      end
    end
  end

  context "just past the boundary with a duplicate key" do
    it "checks .load just past the boundary with a duplicate key" do
      with_tempdir do
        receipt = parser_receipt(Crystal::InferReuse::SourceRecord.new)
        File.write(Crystal::IncrementalCache::CACHE_FILENAME, %({"prelude":"bad",) + receipt.to_json[1..])
        load_receipt.should be_nil
      end
    end
  end
end

describe ".save" do
  it "round trips the provider path" do
    with_tempdir do
      Crystal::IncrementalCache.save(".", parser_receipt(Crystal::InferReuse::SourceRecord.new))
      loaded = load_receipt || raise "missing receipt"
      loaded.parse_inputs.try(&.list_of_lookups.first[0]).should eq("./part")
    end
  end

  context "at the boundary after a complete write" do
    it "checks .save at the boundary after a complete write" do
      with_tempdir do
        Crystal::IncrementalCache.save(".", parser_receipt(Crystal::InferReuse::SourceRecord.new))
        Dir.glob("*.tmp").should be_empty
        load_receipt.should_not be_nil
      end
    end
  end

  context "just past the boundary when the source list is empty" do
    it "checks .save just past the boundary when the source list is empty" do
      with_tempdir do
        receipt = parser_receipt(Crystal::InferReuse::SourceRecord.new)
        receipt.file_fingerprints.clear
        Crystal::IncrementalCache.save(".", receipt)
        File.exists?(Crystal::IncrementalCache::CACHE_FILENAME).should be_false
      end
    end
  end
end

describe ".write" do
  it "keeps older callers independent of the parser ticket" do
    with_tempdir do
      File.write("app", "image")
      Crystal::LinkRecord.write(".", "app", "link", [] of String, [] of String)
      link = Crystal::LinkRecord.read?(".") || raise "missing link"
      link.parse_generation.should be_nil
    end
  end

  context "at the boundary with a completed executable" do
    it "checks .write at the boundary with a completed executable" do
      with_tempdir do
        File.write("app", "image")
        Crystal::LinkRecord.write(".", "app", "link", [] of String, [] of String, "a" * 32)
        Crystal::LinkRecord.read?(".").try(&.parse_generation).should eq("a" * 32)
      end
    end
  end

  context "just past the boundary with a missing executable" do
    it "checks .write just past the boundary with a missing executable" do
      with_tempdir do
        Crystal::LinkRecord.write(".", "app", "link", [] of String, [] of String, "a" * 32)
        Crystal::LinkRecord.read?(".").should be_nil
      end
    end
  end
end

describe ".publish?" do
  context "at the boundary of a completed link" do
    it "admits the current attempt" do
      with_tempdir do
        ticket = Inputs.begin_request(".")
        File.write("app", "image")
        Crystal::LinkRecord.write(".", "app", "link", [] of String, [] of String, ticket)
        Inputs.publish?(".", ticket).should be_true
      end
    end
  end

  context "just past the boundary without a ticket" do
    it "refuses a missing request" do
      with_tempdir { Inputs.publish?(".", "a" * 32).should be_false }
    end
  end

  it "rejects a ticket without a successful link" do
    with_tempdir { Inputs.publish?(".", Inputs.begin_request(".")).should be_false }
  end
end
