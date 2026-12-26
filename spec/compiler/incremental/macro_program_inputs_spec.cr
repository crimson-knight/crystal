require "../../spec_helper"

# Writes *content* to *path* and gives it back its modification time.
private def write_keeping_mtime(path : String, content : String) : Nil
  modification_time = File.info(path).modification_time
  File.write(path, content)
  File.utime(modification_time, modification_time, path)
  File.info(path).modification_time.should eq(modification_time)
end

private def write_file(path : String, content : String) : Nil
  Dir.mkdir_p(File.dirname(path))
  File.write(path, content)
end

private def compiled_source(path : String) : Crystal::Program::RequireWithTimestamp
  content = File.read(path)
  Crystal::Program::RequireWithTimestamp.new(path, File.info(path).modification_time.to_unix,
    Crystal::IncrementalCache.content_hash(content), content.bytesize.to_u32)
end

# A project with a macro program in `tools/`, which takes `views/page.txt`
# (next to `views/layout.txt`) and the folder `partials` as arguments.
private def with_inputs(name : String, &)
  with_tempfile(name) do |directory|
    tool = File.join(directory, "tools", "render.cr")
    write_file(tool, %(puts "render"\n))
    write_file(File.join(directory, "tools", "helper.cr"), %(HELPER = "a"\n))
    write_file(File.join(directory, "views", "page.txt"), "page\n")
    write_file(File.join(directory, "views", "layout.txt"), "layout\n")
    write_file(File.join(directory, "partials", "a.txt"), "partial a\n")
    write_file(File.join(directory, "partials", "nested", "b.txt"), "partial b\n")
    output = File.join(directory, "views", "app")
    write_file(output, "executable\n")

    inputs = Crystal::MacroProgramInputs.new([output])
    inputs.observe_run(tool, ["views/page.txt", "partials"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
    inputs.reason_changed.should be_nil
    yield directory, inputs
  end
end

describe Crystal::MacroProgramInputs do
  describe ".new" do
    it "uses the standard walk budget when none is specified" do
      inputs = Crystal::MacroProgramInputs.new([] of String)
      inputs.reason_changed.should be_nil
      Crystal::MacroProgramInputs::MAXIMUM_ENTRY_COUNT.should eq(200_000_u32)
    end

    context "at the boundary of the supported entry count" do
      it "accepts a full budget and a zero budget" do
        with_tempfile("budget") do |directory|
          tool = File.join(directory, "emit.cr")
          write_file(tool, "print 1")
          full = Crystal::MacroProgramInputs.new([] of String, maximum_entry_count: 200_000_u32)
          full.observe_run(tool, [] of String, directory, [compiled_source(tool)], full.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          full.reason_changed.should be_nil
          empty = Crystal::MacroProgramInputs.new([] of String, maximum_entry_count: 0_u32)
          empty.observe_run(tool, [] of String, directory, [compiled_source(tool)], empty.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          empty.tree_listing_by_folder[directory].should eq(Crystal::MacroProgramInputs::UNKNOWN_LISTING)
          empty.reason_changed.should eq("the files under #{directory}, which a macro program can read, changed")
        end
      end
    end

    context "just past the boundary of the supported entry count" do
      it "refuses an extra entry before opening a directory" do
        expect_raises(ArgumentError, "Macro folder limit exceeds 200000") do
          Crystal::MacroProgramInputs.new([] of String, maximum_entry_count: 200_001_u32)
        end
      end
    end
  end

  describe ".input_path" do
    it "anchors an ordinary missing input at the working directory" do
      Crystal::MacroProgramInputs.input_path("missing", Dir.current).should eq(File.join(Dir.current, "missing"))
    end

    context "at the boundary of an absolute path" do
      it "keeps the operating system's parent traversal" do
        path = File.join(Dir.current, "actual", "..", "message")
        expected = {{ flag?(:unix) }} ? path : File.expand_path(path)
        Crystal::MacroProgramInputs.input_path(path, Dir.current).should eq(expected)
      end
    end

    context "just past the boundary with an empty filename" do
      it "keeps it distinct from the working directory" do
        path = Crystal::MacroProgramInputs.input_path("", Dir.current)
        path.should eq("")
        File.exists?(path).should be_false
      end
    end
  end

  describe "#clear" do
    it "discards earlier observations and records the first run after a reset" do
      with_inputs("reset_inputs") do |directory, inputs|
        host = Crystal::Compiler.new
        host.records_source_digests = true
        host.record_macro_read_file("absent", nil)
        host.record_macro_file_check("absent", false)
        inputs.record_compilation(host, Crystal::Program.new)
        tool = File.join(directory, "tools", "render.cr")
        layout = File.join(directory, "views", "layout.txt")
        original = inputs.fingerprint_by_filename[layout]
        inputs.macro_read_files.has_key?(File.expand_path("absent")).should be_true
        inputs.macro_file_checks[File.expand_path("absent")].should be_false
        inputs.observe_run(tool, [] of String, directory, nil)
        inputs.unusable_reason.should_not be_nil

        inputs.clear
        inputs.unusable_reason.should be_nil
        inputs.macro_read_files.should be_empty
        inputs.macro_file_checks.should be_empty
        inputs.fingerprint_by_filename.should be_empty
        inputs.flat_listing_by_folder.should be_empty
        inputs.tree_listing_by_folder.should be_empty
        inputs.inputs_by_program.should be_empty
        inputs.source_filenames_by_program.should be_empty
        inputs.list_of_requires.should be_empty
        inputs.list_of_excluded_paths.should eq([File.join(directory, "views", "app")])

        write_keeping_mtime(layout, "LAYOUT\n")
        inputs.observe_run(tool, ["views/page.txt"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
        inputs.fingerprint_by_filename[layout].content_hash.should_not eq(original.content_hash)
        inputs.reason_changed.should be_nil
        write_keeping_mtime(layout, "layout\n")
        inputs.reason_changed.should_not be_nil
      end
    end

    context "at the boundary with an already empty record" do
      it "keeps the exclusions through repeated resets" do
        inputs = Crystal::MacroProgramInputs.new(["app"])
        inputs.clear
        inputs.clear
        inputs.list_of_excluded_paths.should eq(["app"])
        inputs.reason_changed.should be_nil
      end
    end

    context "just past the boundary when the new run has no manifest" do
      it "refuses the missing evidence even for the previous tool" do
        with_inputs("reset_manifest") do |directory, inputs|
          tool = File.join(directory, "tools", "render.cr")
          manifest = inputs.inputs_by_program[tool]
          inputs.observe_run(tool, [] of String, directory, [compiled_source(tool)], manifest)
          inputs.inputs_by_program[tool].should be(manifest)
          inputs.clear
          inputs.inputs_by_program.should be_empty
          inputs.source_filenames_by_program.should be_empty
          inputs.list_of_requires.should be_empty
          inputs.observe_run(tool, [] of String, directory, nil)
          inputs.reason_changed.should_not be_nil
        end
      end
    end
  end

  describe "#observe_run" do
    it "refuses a missing child manifest on the very first observation" do
      with_tempfile("missing_child") do |directory|
        tool = File.join(directory, "tool.cr")
        write_file(tool, "print 1")
        inputs = Crystal::MacroProgramInputs.new([] of String)
        inputs.observe_run(tool, [] of String, directory, [compiled_source(tool)], nil)
        inputs.unusable_reason.should eq("missing compilation inputs for #{tool}")
        inputs.reason_changed.should_not be_nil
      end
    end

    it "finds a same-size edit with restored mtime in each kind of input" do
      {
        "tools/render.cr", "tools/helper.cr", "views/page.txt", "views/layout.txt",
        "partials/a.txt", "partials/nested/b.txt",
      }.each do |relative_path|
        with_inputs("edit_#{relative_path.gsub('/', '_')}") do |directory, inputs|
          path = File.join(directory, relative_path)
          original = File.read(path)
          edited = original.upcase
          edited.bytesize.should eq(original.bytesize)
          edited.should_not eq(original)

          write_keeping_mtime(path, edited)
          inputs.reason_changed.should_not be_nil

          write_keeping_mtime(path, original)
          inputs.reason_changed.should be_nil
        end
      end
    end

    it "ignores an argument no file can be named after, and compares the files of a valid one" do
      with_tempfile("unnameable") do |directory|
        tool = File.join(directory, "tools", "render.cr")
        write_file(tool, %(puts "render"\n))
        inputs = Crystal::MacroProgramInputs.new([] of String)
        path = File.join(directory, "data", "value")
        write_file(path, "a")
        inputs.observe_run(tool, ["x" * 4096, "nul\0byte", "data/value"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
        inputs.reason_changed.should be_nil
        write_keeping_mtime(path, "b")
        inputs.reason_changed.should_not be_nil
      end
    end

    context "at the boundary with an absent argument" do
      it "finds an argument file that appears in a folder that did not exist" do
        with_tempfile("missing_folder") do |directory|
          tool = File.join(directory, "tools", "render.cr")
          write_file(tool, %(puts "render"\n))
          inputs = Crystal::MacroProgramInputs.new([] of String)
          inputs.observe_run(tool, ["data/input.txt"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          inputs.reason_changed.should be_nil

          write_file(File.join(directory, "data", "input.txt"), "late\n")
          inputs.reason_changed.should_not be_nil
        end
      end
    end

    context "just past the boundary with inconsistent or missing source evidence" do
      it "keeps the first observation and refuses the conflict through restoration and reload" do
        with_inputs("first_observation") do |directory, inputs|
          layout = File.join(directory, "views", "layout.txt")
          tool = File.join(directory, "tools", "render.cr")
          first = inputs.fingerprint_by_filename[layout]
          inputs.observe_run(tool, ["views/page.txt"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          inputs.reason_changed.should be_nil
          write_keeping_mtime(layout, "LAYOUT\n")
          inputs.observe_run(tool, ["views/page.txt"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          inputs.fingerprint_by_filename[layout].should eq(first)
          reason = "macro runs observed different contents of #{layout}"
          inputs.reason_changed.should eq(reason)
          write_keeping_mtime(layout, "layout\n")
          inputs.observe_run(tool, ["views/page.txt"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          inputs.reason_changed.should eq(reason)
          Crystal::MacroProgramInputs.from_json(inputs.to_json).reason_changed.should eq(reason)
        end
      end

      it "retains a conflicting listing after the added entry disappears" do
        with_inputs("restored_listing") do |directory, inputs|
          tool = File.join(directory, "tools", "render.cr")
          folder = File.join(directory, "partials")
          first = inputs.tree_listing_by_folder[folder]
          path = File.join(folder, "nested", "extra")
          Dir.mkdir(path)
          inputs.observe_run(tool, ["partials"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          reason = "macro runs observed different listings of #{folder}"
          inputs.tree_listing_by_folder[folder].should eq(first)
          inputs.reason_changed.should eq(reason)
          Dir.delete(path)
          inputs.reason_changed.should eq(reason)
          inputs.clear
          inputs.observe_run(tool, ["partials"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          inputs.reason_changed.should be_nil
        end
      end

      it "refuses a second compilation with missing source evidence" do
        with_tempfile("lost_source") do |directory|
          tool = File.join(directory, "tools", "render.cr")
          write_file(tool, "print 1")
          inputs = Crystal::MacroProgramInputs.new([] of String)
          manifest = Crystal::MacroProgramInputs.new([] of String)
          inputs.observe_run(tool, [] of String, directory, [compiled_source(tool)], manifest)
          inputs.reason_changed.should be_nil
          inputs.observe_run(tool, [] of String, directory, nil, manifest)
          inputs.reason_changed.should eq("the sources of macro program #{tool} have no recorded content hashes")
        end
      end

      it "is unusable when a program's sources have no recorded content hash" do
        with_tempfile("no_source_hash") do |directory|
          tool = File.join(directory, "tools", "render.cr")
          write_file(tool, %(puts "render"\n))
          inputs = Crystal::MacroProgramInputs.new([] of String)
          inputs.observe_run(tool, [] of String, directory, nil)
          inputs.reason_changed.should_not be_nil

          without_hash = Crystal::MacroProgramInputs.new([] of String)
          without_hash.observe_run(tool, [] of String, directory, [Crystal::Program::RequireWithTimestamp.new(tool, 0_i64)])
          without_hash.reason_changed.should_not be_nil
        end
      end
    end
  end

  describe "#reason_changed" do
    it "requires each serialized collection even when an observed set is empty" do
      empty = Crystal::MacroProgramInputs.new([] of String)
      original = empty.to_json
      Crystal::MacroProgramInputs.from_json(original).reason_changed.should be_nil
      %w[list_of_excluded_paths fingerprint_by_filename tree_listing_by_folder flat_listing_by_folder
        inputs_by_program macro_read_files macro_file_checks list_of_glob_requires list_of_requires
        list_of_generator_queries source_filenames_by_program].each do |key|
        damaged = original.sub(%("#{key}":), %("lost_#{key}":))
        damaged.should_not eq(original)
        expect_raises(JSON::SerializableError, "Missing JSON attribute: #{key}") do
          Crystal::MacroProgramInputs.from_json(damaged)
        end
      end
    end

    it "refuses a serialized listing with a missing or miskeyed fingerprint" do
      with_inputs("lost_evidence") do |directory, inputs|
        path = File.join(directory, "views", "page.txt")
        first = inputs.fingerprint_by_filename[path]
        inputs.fingerprint_by_filename.delete(path)
        missing = Crystal::MacroProgramInputs.from_json(inputs.to_json)
        missing.reason_changed.should_not be_nil
        inputs.fingerprint_by_filename[path] = first.copy_with(filename: File.join(directory, "views", "layout.txt"))
        Crystal::MacroProgramInputs.from_json(inputs.to_json).reason_changed.should_not be_nil
        inputs.fingerprint_by_filename[path] = first
        Crystal::MacroProgramInputs.from_json(inputs.to_json).reason_changed.should be_nil
      end
    end

    it "survives a round trip through the incremental cache" do
      with_inputs("json") do |directory, inputs|
        copy = Crystal::MacroProgramInputs.from_json(inputs.to_json)
        copy.reason_changed.should be_nil
        write_keeping_mtime(File.join(directory, "views", "layout.txt"), "LAYOUT\n")
        copy.reason_changed.should_not be_nil
      end
    end

    it "finds a file added with an old modification time to a folder it reads" do
      {"views/other.txt", "partials/c.txt", "partials/nested/deeper/d.txt", "tools/extra.cr"}.each do |relative_path|
        with_inputs("add_#{relative_path.gsub('/', '_')}") do |directory, inputs|
          path = File.join(directory, relative_path)
          write_file(path, "new\n")
          File.utime(Time.utc - 1.day, Time.utc - 1.day, path)
          inputs.reason_changed.should_not be_nil

          File.delete(path)
          Dir.delete(File.dirname(path)) if relative_path.includes?("deeper")
          inputs.reason_changed.should be_nil
        end
      end
    end

    context "at the boundary when the input bytes still match" do
      it "keeps a file whose modification time alone changed" do
        with_inputs("touch") do |directory, inputs|
          File.touch(File.join(directory, "views", "layout.txt"), Time.utc + 1.hour)
          File.touch(File.join(directory, "partials", "nested", "b.txt"), Time.utc - 1.day)
          inputs.reason_changed.should be_nil
        end
      end

      it "keeps the excluded output out of the listings" do
        with_inputs("excluded") do |directory, inputs|
          File.write(File.join(directory, "views", "app"), "another executable\n")
          inputs.reason_changed.should be_nil
        end
      end
    end

    context "just past the boundary after removing a file" do
      it "finds a removed input and a folder in place of a file" do
        with_inputs("remove") do |directory, inputs|
          layout = File.join(directory, "views", "layout.txt")
          File.delete(layout)
          inputs.reason_changed.should_not be_nil

          Dir.mkdir(layout)
          inputs.reason_changed.should_not be_nil
        end
      end
    end
  end

  describe ".excluded?" do
    it "excludes the output itself" do
      Crystal::MacroProgramInputs.excluded?("app", ["app"]).should be_true
    end

    context "at the boundary of an excluded subtree" do
      it "excludes its immediate child" do
        Crystal::MacroProgramInputs.excluded?(File.join("cache", "db"), ["cache"]).should be_true
      end
    end

    context "just past the boundary with a shared prefix" do
      it "keeps the neighboring input" do
        Crystal::MacroProgramInputs.excluded?("app.cr", ["app"]).should be_false
      end
    end
  end

  describe ".read_listing" do
    it "distinguishes a newline in one name from two separate names" do
      with_tempdir("listing_names") do
        Dir.mkdir("a\nfolder b")
        first = Crystal::MacroProgramInputs.read_listing(".", true, [] of String)
        first.should_not be_nil
        Dir.delete("a\nfolder b")
        Dir.mkdir("a")
        Dir.mkdir("b")
        Crystal::MacroProgramInputs.read_listing(".", true, [] of String).should_not eq(first)
      end
    end

    context "at the boundary of the shared traversal budget" do
      it "counts the folder and its last accepted child, then refuses the next nested entry" do
        with_tempfile("walk_limit") do |directory|
          tool = File.join(directory, "tools", "emit.cr")
          folder = File.join(directory, "data")
          nested = File.join(folder, "nested")
          last = File.join(nested, "last")
          extra = File.join(nested, "extra")
          write_file(tool, "print 1")
          Dir.mkdir_p(nested)
          inputs = Crystal::MacroProgramInputs.new([] of String, maximum_entry_count: 2_u32)
          inputs.observe_run(tool, ["data"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          inputs.reason_changed.should be_nil
          inputs.fingerprint_by_filename.has_key?(last).should be_false
          inputs.clear
          write_file(last, "")
          inputs.observe_run(tool, ["data"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          inputs.reason_changed.should be_nil
          inputs.fingerprint_by_filename[last].byte_size.should eq(0_u64)
          accepted = inputs.tree_listing_by_folder[folder]
          accepted.should_not eq(Crystal::MacroProgramInputs::UNKNOWN_LISTING)

          # The only top-level entry is nested. The third entry always
          # crosses the shared limit in the recursive call.
          write_file(extra, "")
          Crystal::MacroProgramInputs.read_listing(folder, true, [] of String, 2_u32).should be_nil
          inputs.observe_run(tool, ["data"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          inputs.tree_listing_by_folder[folder].should eq(Crystal::MacroProgramInputs::UNKNOWN_LISTING)
          inputs.fingerprint_by_filename.has_key?(extra).should be_false
          reason = "the files under #{folder}, which a macro program can read, changed"
          inputs.reason_changed.should eq(reason)
          File.delete(extra)
          inputs.reason_changed.should eq(reason)
          inputs.clear
          inputs.observe_run(tool, ["data"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool]? || Crystal::MacroProgramInputs.new([] of String))
          inputs.tree_listing_by_folder[folder].should eq(accepted)
          inputs.reason_changed.should be_nil
        end
      end

      it "accepts an empty walk at zero and refuses a budget above the supported maximum" do
        with_tempdir("zero_walk") do
          Crystal::MacroProgramInputs.read_listing(".", false, [] of String, 0_u32).should_not be_nil
          File.write("first", "")
          Crystal::MacroProgramInputs.read_listing(".", false, [] of String, 0_u32).should be_nil
          Crystal::MacroProgramInputs.read_listing(".", false, [] of String, 1_u32).should_not be_nil
        end
        Crystal::MacroProgramInputs.read_listing(".", true, [] of String, 200_001_u32).should be_nil
      end
    end

    context "at the boundary of an empty directory" do
      it "distinguishes an empty directory from an absent one" do
        with_tempfile("listing_empty") do |folder|
          missing = Crystal::MacroProgramInputs.read_listing(folder, true, [] of String)
          Dir.mkdir(folder)
          Crystal::MacroProgramInputs.read_listing(folder, true, [] of String).should_not eq(missing)
        end
      end
    end

    context "just past the boundary of a walkable tree" do
      it "refuses an unresolved directory link" do
        with_tempdir("listing_link") do
          File.symlink("missing", "link")
          Crystal::MacroProgramInputs.read_listing(".", true, [] of String).should be_nil
        end
      end
    end
  end

  describe ".reason_files_changed" do
    it "checks a saved Boolean against the current file" do
      with_tempfile("present") do |path|
        File.write(path, "")
        Crystal::MacroProgramInputs.reason_files_changed(Crystal::Program.new, [] of Crystal::Program::GlobRequire, {} of String => String?, {path => true}).should be_nil
      end
    end

    context "at the boundary of an absent optional input" do
      it "accepts continued absence" do
        with_tempfile("optional") do |path|
          reads = {path => nil} of String => String?
          Crystal::MacroProgramInputs.reason_files_changed(Crystal::Program.new, [] of Crystal::Program::GlobRequire, reads, {} of String => Bool).should be_nil
        end
      end
    end

    context "just past the boundary when the absent input becomes empty" do
      it "refuses reuse" do
        with_tempfile("appeared") do |path|
          reads = {path => nil} of String => String?
          File.write(path, "")
          Crystal::MacroProgramInputs.reason_files_changed(Crystal::Program.new, [] of Crystal::Program::GlobRequire, reads, {} of String => Bool).should_not be_nil
        end
      end
    end
  end

  describe "#record_compilation" do
    it "copies reads before another generator reuses the host compiler" do
      host = Crystal::Compiler.new
      host.records_source_digests = true
      host.record_macro_read_file("config", "one")
      inputs = Crystal::MacroProgramInputs.new([] of String)
      inputs.record_compilation(host, Crystal::Program.new)
      host.macro_read_files.clear
      inputs.macro_read_files[File.expand_path("config")].should eq(Crystal::IncrementalCache.content_hash("one"))
    end

    context "at the boundary with a negative file check" do
      it "retains false after serialization" do
        host = Crystal::Compiler.new
        host.records_source_digests = true
        host.record_macro_file_check("flag", false)
        inputs = Crystal::MacroProgramInputs.new([] of String)
        inputs.record_compilation(host, Crystal::Program.new)
        copy = Crystal::MacroProgramInputs.from_json(inputs.to_json)
        copy.macro_file_checks[File.expand_path("flag")].should be_false
      end
    end

    context "just past the boundary with conflicting reads" do
      it "refuses a restored value" do
        with_tempfile("inconsistent") do |path|
          File.write(path, "one")
          host = Crystal::Compiler.new
          host.records_source_digests = true
          host.record_macro_read_file(path, "one")
          host.record_macro_read_file(path, "two")
          inputs = Crystal::MacroProgramInputs.new([] of String)
          program = Crystal::Program.new
          inputs.record_compilation(host, program)
          inputs.reason_changed(program: program).should_not be_nil
        end
      end
    end
  end
end

describe Crystal::Program::RequireWithTimestamp do
  it "decodes the largest source byte count and rejects larger and negative counts" do
    source = Crystal::Program::RequireWithTimestamp.new("a.cr", -1_i64, "digest", UInt32::MAX)
    encoded = source.to_json
    Crystal::Program::RequireWithTimestamp.from_json(encoded).should eq(source)
    expect_raises(JSON::SerializableError, "Couldn't parse (UInt32 | Nil) from 4294967296") do
      Crystal::Program::RequireWithTimestamp.from_json(encoded.sub("4294967295", "4294967296"))
    end
    expect_raises(JSON::SerializableError, "Couldn't parse (UInt32 | Nil) from -1") do
      Crystal::Program::RequireWithTimestamp.from_json(encoded.sub("4294967295", "-1"))
    end
  end
end

describe Crystal::LookupEvidence do
  describe "#matches?" do
    it "checks both queries even when the two spellings initially choose one file" do
      first = Crystal::Program::RecordedRequire.new("./dep", "/src/main.cr", ["/src/dep.cr"])
      second = first.copy_with(filename: "dep")
      evidence = Crystal::LookupEvidence.new
      evidence.matches?([] of Crystal::Program::RecordedRequire).should be_true
      evidence.observe(first)
      evidence.matches?([first]).should be_true
      evidence.observe(second)
      restored = Crystal::LookupEvidence.from_json(evidence.to_json)
      restored.matches?([first, second]).should be_true
      restored.matches?([first, first]).should be_false
      restored.matches?([second, first]).should be_false
      restored.matches?([first]).should be_false
      restored.matches?([first, second.copy_with(relative_to: nil)]).should be_false
    end

    it "rejects a missing digest while retaining the query" do
      evidence = Crystal::LookupEvidence.new
      query = Crystal::Program::RecordedRequire.new("dep", nil, [] of String)
      evidence.observe(query)
      evidence.list_of_digests.clear
      evidence.matches?([query]).should be_false
    end

    context "at the boundary with no query" do
      it "accepts an explicit empty record" do
        Crystal::LookupEvidence.new.matches?([] of Crystal::Program::RecordedRequire).should be_true
      end
    end

    context "just past the boundary with one extra result" do
      it "rejects an unobserved query" do
        query = Crystal::Program::RecordedRequire.new("dep", nil, [] of String)
        Crystal::LookupEvidence.new.matches?([query]).should be_false
      end
    end
  end
end

describe Crystal::DirectMacroEvidence do
  describe "#reason_incomplete" do
    it "requires each occurrence even when both reads share a value" do
      host = Crystal::Compiler.new
      host.records_source_digests = true
      copies = host.direct_evidence
      copies.count.should eq(0_u32)
      host.record_macro_read_file("a", "")
      copies.count.should eq(1_u32)
      host.record_macro_read_file("a", "")
      copies.count.should eq(2_u32)
      host.macro_read_files.size.should eq(1)
      copies.reason_incomplete(host.macro_read_files, host.macro_file_checks).should be_nil
      copies.list_of_events.pop
      copies.reason_incomplete(host.macro_read_files, host.macro_file_checks).should eq("direct observation count differs")
    end

    it "refuses loss of each kind of value with the event inventory intact" do
      host = Crystal::Compiler.new
      host.records_source_digests = true
      host.record_macro_read_file("a", nil)
      host.record_macro_file_check("b", false)
      host.direct_evidence.record_environment("a", nil)
      host.direct_evidence.record_command("echo test", "test\n")
      inputs = Crystal::MacroProgramInputs.new([] of String)
      inputs.record_compilation(host, Crystal::Program.new)
      inputs.reason_incomplete.should be_nil
      serialized = inputs.to_json
      changed = Crystal::MacroProgramInputs.from_json(serialized)
      changed.direct_evidence.environment.clear
      changed.reason_incomplete.should eq("missing macro environment")
      changed = Crystal::MacroProgramInputs.from_json(serialized)
      changed.direct_evidence.commands.clear
      changed.reason_incomplete.should eq("missing macro command")
      changed = Crystal::MacroProgramInputs.from_json(serialized)
      changed.macro_read_files.clear
      changed.reason_incomplete.should eq("missing macro read")
      changed = Crystal::MacroProgramInputs.from_json(serialized)
      changed.macro_file_checks.clear
      changed.reason_incomplete.should eq("missing macro check")
      changed = Crystal::MacroProgramInputs.from_json(serialized)
      changed.direct_evidence.list_of_events[1] = changed.direct_evidence.list_of_events.first
      changed.reason_incomplete.should eq("unwitnessed macro value")
    end

    context "at the boundary of one absent read" do
      it "preserves its nil value" do
        host = Crystal::Compiler.new
        host.records_source_digests = true
        host.record_macro_read_file("a", nil)
        host.direct_evidence.reason_incomplete(host.macro_read_files, host.macro_file_checks).should be_nil
      end
    end

    context "just past the boundary of a shared key" do
      it "rejects a contradictory value" do
        host = Crystal::Compiler.new
        host.records_source_digests = true
        host.record_macro_read_file("a", nil)
        host.record_macro_read_file("a", "")
        host.direct_evidence.reason_incomplete(host.macro_read_files, host.macro_file_checks).should_not be_nil
      end
    end
  end
end

describe Crystal::MacroProgramInputs do
  describe "#reason_incomplete" do
    context "at the boundary with an explicit leaf" do
      it "accepts a complete empty node" do
        Crystal::MacroProgramInputs.new([] of String).reason_incomplete.should be_nil
      end
    end

    context "just past the boundary when only execution evidence survives" do
      it "refuses the missing invocation" do
        with_inputs("lost_run") do |_, inputs|
          inputs.macro_program_runs.clear
          inputs.reason_incomplete.should_not be_nil
        end
      end
    end

    it "refuses each lost edge including both halves and a repeated invocation" do
      with_inputs("edge_inventory") do |directory, inputs|
        tool = inputs.inputs_by_program.keys.first
        inputs.observe_run(tool, ["views/page.txt"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool])
        inputs.reason_incomplete.should be_nil
        text = inputs.to_json
        copy = Crystal::MacroProgramInputs.from_json(text)
        copy.macro_program_runs.pop
        copy.reason_incomplete.should eq("macro run count differs")
        copy = Crystal::MacroProgramInputs.from_json(text)
        copy.macro_program_runs[1] = copy.macro_program_runs.first
        copy.reason_incomplete.should eq("macro invocation differs")
        copy = Crystal::MacroProgramInputs.from_json(text)
        copy.source_filenames_by_program.clear
        copy.reason_incomplete.should eq("incomplete macro program evidence")
        copy.inputs_by_program.clear
        copy.reason_incomplete.should eq("incomplete macro program evidence")
        copy = Crystal::MacroProgramInputs.from_json(text)
        copy.inputs_by_program.clear
        copy.reason_incomplete.should eq("incomplete macro program evidence")
        copy = Crystal::MacroProgramInputs.from_json(text)
        copy.flat_listing_by_folder.clear
        copy.reason_incomplete.should eq("missing argument directory")
        copy = Crystal::MacroProgramInputs.from_json(text)
        copy.tree_listing_by_folder.clear
        copy.reason_incomplete.should eq("missing program directory")
        inputs.clear
        inputs.run_count.should eq(0_u32)
        inputs.reason_incomplete.should be_nil
      end
    end

    it "requires the directory tree even when an adjacent file recorded its parent" do
      with_inputs("argument_tree") do |directory, inputs|
        tool = inputs.inputs_by_program.keys.first
        inputs.observe_run(tool, ["other"], directory, [compiled_source(tool)], inputs.inputs_by_program[tool])
        inputs.flat_listing_by_folder.has_key?(directory).should be_true
        inputs.reason_incomplete.should be_nil
        inputs.tree_listing_by_folder.delete(File.join(directory, "partials"))
        inputs.reason_incomplete.should eq("missing argument directory")
      end
    end

    it "checks selected query occurrences even for a shared path" do
      with_inputs("selection_inventory") do |directory, inputs|
        tool = inputs.inputs_by_program.keys.first
        inputs.observe_run(tool, [] of String, directory, [compiled_source(tool)], inputs.inputs_by_program[tool])
        query = Crystal::Program::RecordedRequire.new("./tools/render", File.join(directory, "main.cr"), [tool])
        inputs.selection_evidence.observe(query)
        inputs.list_of_generator_queries << query
        inputs.reason_incomplete.should be_nil
        inputs.list_of_generator_queries[0] = query.copy_with(filename: tool)
        inputs.reason_incomplete.should eq("selection observations differ")
        inputs.list_of_generator_queries.clear
        inputs.reason_incomplete.should eq("selection observations differ")
      end
    end
  end
end

describe "evidence decoding" do
  it "requires the node inventory and rejects negative and overflowing counts" do
    data = Crystal::MacroProgramInputs.new([] of String).to_json
    %w[lookup_evidence selection_evidence direct_evidence macro_program_runs run_count list_of_execution_digests working_directory].each do |field|
      expect_raises(JSON::SerializableError, "Missing JSON attribute: #{field}") do
        Crystal::MacroProgramInputs.from_json(data.sub(%("#{field}":), %("lost_#{field}":)))
      end
    end
    %w[lookup_evidence selection_evidence direct_evidence run_count].each do |field|
      prefix = field == "run_count" ? %("run_count":) : %("#{field}":{"count":)
      key = "#{prefix}0"
      data.includes?(key).should be_true
      maximum = Crystal::MacroProgramInputs.from_json(data.sub(key, "#{prefix}4294967295"))
      case field
      when "lookup_evidence"
        maximum.lookup_evidence.count.should eq(UInt32::MAX)
      when "selection_evidence"
        maximum.selection_evidence.count.should eq(UInt32::MAX)
      when "direct_evidence"
        maximum.direct_evidence.count.should eq(UInt32::MAX)
      else
        maximum.run_count.should eq(UInt32::MAX)
      end
      maximum.reason_incomplete.should_not be_nil
      {"-1", "4294967296"}.each do |value|
        expect_raises(JSON::SerializableError, "Can't read UInt32") do
          Crystal::MacroProgramInputs.from_json(data.sub(key, "#{prefix}#{value}"))
        end
      end
      expect_raises(JSON::SerializableError, %(Missing JSON attribute: #{field == "run_count" ? field : "count"})) do
        Crystal::MacroProgramInputs.from_json(data.sub(key, key.sub("count", "lost")))
      end
    end
  end
end

describe "#observe" do
  it "binds the original query" do
    proof = Crystal::LookupEvidence.new
    query = Crystal::Program::RecordedRequire.new("dep", nil, ["a"])
    proof.observe(query)
    proof.matches?([query]).should be_true
  end
  context "at the boundary with a duplicate" do
    it "counts and verifies each occurrence" do
      proof = Crystal::LookupEvidence.new
      query = Crystal::Program::RecordedRequire.new("dep", nil, ["a"])
      proof.observe(query)
      proof.observe(query)
      proof.count.should eq(2_u32)
      proof.matches?([query, query]).should be_true
    end
  end
  context "just past the boundary with a different origin" do
    it "counts and verifies each occurrence" do
      proof = Crystal::LookupEvidence.new
      query = Crystal::Program::RecordedRequire.new("dep", nil, ["a"])
      proof.observe(query)
      proof.matches?([query.copy_with(relative_to: "")]).should be_false
    end
  end
end

describe "#record_environment" do
  it "retains the value by content" do
    proof = Crystal::DirectMacroEvidence.new
    proof.record_environment("key", "value")
    proof.environment["key"].should eq(Crystal::IncrementalCache.content_hash("value"))
  end
  context "at the boundary with a missing value" do
    it "distinguishes absence from empty input" do
      proof = Crystal::DirectMacroEvidence.new
      proof.record_environment("key", nil)
      proof.environment.has_key?("key").should be_true
      proof.environment["key"].should be_nil
    end
  end
  context "just past the boundary with an empty value" do
    it "distinguishes absence from empty input" do
      proof = Crystal::DirectMacroEvidence.new
      proof.record_environment("key", "")
      proof.environment["key"].should_not be_nil
    end
  end
end

describe "#record_command" do
  it "records successful output" do
    proof = Crystal::DirectMacroEvidence.new
    proof.record_command("echo evidence", "evidence\n")
    proof.commands.size.should eq(1)
  end
  context "at the boundary with empty output" do
    it "checks exact output" do
      proof = Crystal::DirectMacroEvidence.new
      proof.record_command("true", "")
      proof.reason_changed(true).should be_nil
    end
  end
  context "just past the boundary with a changed result" do
    it "checks exact output" do
      proof = Crystal::DirectMacroEvidence.new
      proof.record_command("true", "different")
      proof.reason_changed(true).should_not be_nil
    end
  end
end

describe "#reason_changed" do
  it "verifies the current environment" do
    proof = Crystal::DirectMacroEvidence.new
    proof.record_environment("PATH", Crystal::Config.environment_value("PATH"))
    proof.reason_changed(false).should be_nil
  end
  context "at the boundary of an empty event sequence" do
    it "requires a successful observation" do
      proof = Crystal::DirectMacroEvidence.new
      proof.reason_changed(true).should be_nil
    end
  end
  context "just past the boundary of a failed command" do
    it "requires a successful observation" do
      proof = Crystal::DirectMacroEvidence.new
      proof.record_command("false", "")
      proof.reason_changed(true).should_not be_nil
    end
  end
end

describe "#required_sources" do
  it "includes resolved dependencies" do
    inputs = Crystal::MacroProgramInputs.new([] of String)
    inputs.list_of_requires << Crystal::Program::RecordedRequire.new("dep", nil, ["a"])
    inputs.required_sources(["root"]).should eq(Set{"root", "a"})
  end
  context "at the boundary of two identical roots" do
    it "returns the distinct source inventory" do
      inputs = Crystal::MacroProgramInputs.new([] of String)
      inputs.required_sources(["root", "root"]).should eq(Set{"root"})
    end
  end
  context "just past the boundary with a missing dependency" do
    it "returns the distinct source inventory" do
      inputs = Crystal::MacroProgramInputs.new([] of String)
      inputs.required_sources(["root"]).includes?("dep").should be_false
    end
  end
end

describe "#record_generator_selection" do
  it "records the original selection" do
    program = Crystal::Program.new
    query = Crystal::Program::RecordedRequire.new("gen", nil, ["tool.cr"])
    program.record_generator_selection(query)
    program.list_of_generator_queries.should eq([query])
  end
  context "at the boundary of repeated selections" do
    it "checks all selections" do
      program = Crystal::Program.new
      query = Crystal::Program::RecordedRequire.new("gen", nil, ["tool.cr"])
      program.record_generator_selection(query)
      program.record_generator_selection(query)
      program.selection_evidence.count.should eq(2_u32)
    end
  end
  context "just past the boundary of a dropped selection" do
    it "checks all selections" do
      program = Crystal::Program.new
      query = Crystal::Program::RecordedRequire.new("gen", nil, ["tool.cr"])
      program.record_generator_selection(query)
      program.list_of_generator_queries.clear
      program.selection_evidence.matches?(program.list_of_generator_queries).should be_false
    end
  end
end

describe "unsigned server reporting" do
  it "round-trips exact replay counts through the producer and consumer" do
    {0_u32, UInt32::MAX}.each do |count|
      producer = Crystal::InferReuse::Report.new(false, "replayed")
      producer.program_runs = count
      restored = Crystal::InferReuse::Report.from_json(producer.to_json)
      restored.program_runs.should eq(count)
      restored.server_pid.should eq(Process.pid.to_u32)
      %w[program_runs server_pid].each do |field|
        current = field == "program_runs" ? count : producer.server_pid
        {"-1", "4294967296"}.each do |invalid|
          text = producer.to_json.sub(%("#{field}":#{current}), %("#{field}":#{invalid}))
          text.should_not eq(producer.to_json)
          message = field == "program_runs" ? "Couldn't parse (UInt32 | Nil) from #{invalid}" : "Can't read UInt32"
          expect_raises(JSON::SerializableError, message) { Crystal::InferReuse::Report.from_json(text) }
        end
      end
    end
    Crystal::InferReuse::Report.new(false, "fresh").program_runs.should be_nil
  end
end

describe "repository data in a directory walk" do
  it "charges the metadata folder and its first file against the same budget" do
    with_tempdir("repository_entries") do
      Dir.mkdir_p(".git")
      excluded = [] of String
      Crystal::MacroProgramInputs.read_listing(".", true, excluded, 1_u32).should_not be_nil
      File.write(".git/HEAD", "A")
      Crystal::MacroProgramInputs.read_listing(".", true, excluded, 1_u32).should be_nil
      Crystal::MacroProgramInputs.read_listing(".", true, excluded, 2_u32).should_not be_nil
      File.delete(".git/HEAD")
      Crystal::MacroProgramInputs.read_listing(".", true, excluded, 1_u32).should_not be_nil
    end
  end
end
