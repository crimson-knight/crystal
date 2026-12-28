require "../../spec_helper"

describe Crystal::Compiler do
  describe "#record_parsed_source_content" do
    it "returns the cached digest" do
      compiler = Crystal::Compiler.new
      digest = compiler.record_parsed_source_content("source.cr", "a")
      compiler.parsed_source_digests["source.cr"].should eq({digest, 1_u32})
    end

    context "at the boundary of an empty source" do
      it "records zero bytes" do
        compiler = Crystal::Compiler.new
        compiler.record_parsed_source_content("empty.cr", "")
        compiler.parsed_source_digests["empty.cr"].should eq({Crystal::IncrementalCache.content_hash(""), 0_u32})
      end
    end

    context "just past the boundary of a same-size edit" do
      it "replaces the original digest" do
        compiler = Crystal::Compiler.new
        first = compiler.record_parsed_source_content("source.cr", "a")
        compiler.record_parsed_source_content("source.cr", "b")
        compiler.parsed_source_digests["source.cr"][0].should_not eq(first)
      end
    end
  end

  describe "#record_macro_read_file" do
    it "hashes the text read by the macro" do
      compiler = Crystal::Compiler.new
      compiler.incremental = true
      compiler.record_macro_read_file("message", "hello")
      compiler.macro_read_files[File.expand_path("message")].should eq(Crystal::IncrementalCache.content_hash("hello"))
    end

    context "at the boundary of an empty file" do
      it "distinguishes an empty read from absence" do
        compiler = Crystal::Compiler.new
        compiler.incremental = true
        compiler.record_macro_read_file("message", "")
        compiler.macro_read_files[File.expand_path("message")].should eq(Crystal::IncrementalCache.content_hash(""))
      end
    end

    context "just past the boundary when a second read sees a different file" do
      it "leaves a digest that cannot match even after restoration" do
        compiler = Crystal::Compiler.new
        compiler.incremental = true
        compiler.record_macro_read_file("message", nil)
        compiler.record_macro_read_file("message", "")
        compiler.record_macro_read_file("message", nil)
        compiler.macro_read_files[File.expand_path("message")].should eq("")
        compiler.macro_read_files.should_not be_empty
      end
    end
  end
end

describe Crystal::InferReuse::SourceRecord do
  describe "#add_file_read" do
    it "records the content used during expansion" do
      record = Crystal::InferReuse::SourceRecord.new
      record.add_file_read("input", "a")
      record.content_by_read_file["input"].should eq("a")
    end

    context "at the boundary with two absent reads" do
      it "allows reuse" do
        record = Crystal::InferReuse::SourceRecord.new
        2.times { record.add_file_read("input", nil) }
        record.blocked_reason.should be_nil
      end
    end

    context "just past the boundary when an empty file appears" do
      it "refuses to save an ambiguous snapshot" do
        record = Crystal::InferReuse::SourceRecord.new
        record.add_file_read("input", nil)
        record.add_file_read("input", "")
        record.blocked_reason.should_not be_nil
      end
    end
  end

  describe "#add_file_check" do
    it "records a negative check" do
      record = Crystal::InferReuse::SourceRecord.new
      record.add_file_check("flag", false)
      record.existence_by_checked_file["flag"].should be_false
    end

    context "at the boundary when two checks agree" do
      it "retains a usable record" do
        record = Crystal::InferReuse::SourceRecord.new
        2.times { record.add_file_check("flag", true) }
        record.blocked_reason.should be_nil
      end
    end

    context "just past the boundary when a file disappears" do
      it "keeps the refusal after a restore" do
        record = Crystal::InferReuse::SourceRecord.new
        record.add_file_check("flag", true)
        record.add_file_check("flag", false)
        record.add_file_check("flag", true)
        record.blocked_reason.should_not be_nil
      end
    end
  end
end

private def observed_signatures(source : String)
  parser = Crystal::Parser.new(source)
  parser.filename = "input.cr"
  extractor = Crystal::SignatureExtractor.new
  parser.parse.accept(extractor)
  extractor.build_signatures
end

describe Crystal::SignatureExtractor do
  describe "#visit" do
    it "qualifies the receiver of a class method" do
      signatures = observed_signatures("class A; def self.value; 1; end; end")
      signatures["input.cr"].method_signatures.first.name.should eq("A::self.value")
    end

    context "at the boundary of an unchanged signature" do
      it "ignores a method body edit" do
        observed_signatures("def value; 1; end").should eq(observed_signatures("def value; 2; end"))
      end
    end

    context "just past the boundary with a different receiver" do
      it "distinguishes class and instance methods" do
        observed_signatures("def self.value; end").should_not eq(observed_signatures("def value; end"))
      end
    end
  end
end

private def observe_required_file(content : String?, &)
  with_tempfile("required_observation") do |directory|
    Dir.mkdir_p(directory)
    helper = File.join(directory, "helper.cr")
    File.write(helper, content) if content
    compiler = Crystal::Compiler.new
    compiler.prelude = "empty"
    compiler.records_source_digests = true
    source = Crystal::Compiler::Source.new(File.join(directory, "main.cr"), %(require "./helper"))
    compiler.top_level_semantic(source)
    yield compiler.parsed_source_digests[helper]
  end
end

describe Crystal::SemanticVisitor do
  describe "#visit" do
    it "records the source a host compiler required" do
      observe_required_file("VALUE = 1") do |pair|
        pair.should eq({Crystal::IncrementalCache.content_hash("VALUE = 1"), 9_u32})
      end
    end

    context "at the boundary of a required empty file" do
      it "keeps its digest" do
        observe_required_file("") do |pair|
          pair.should eq({Crystal::IncrementalCache.content_hash(""), 0_u32})
        end
      end
    end

    context "just past the boundary with a missing require" do
      it "refuses the build" do
        expect_raises(Crystal::TypeException, "can't find file './helper'") do
          observe_required_file(nil) { fail "accepted a missing require" }
        end
      end
    end
  end
end

describe Crystal::Program do
  describe "#record_require" do
    it "retains the spelling, lookup origin and ordered result of the original lookup" do
      program = Crystal::Program.new
      program.record_require("./parts/*", "src/main.cr", ["src/parts/b.cr", "src/parts/a.cr"])
      dependency = program.recorded_requires.first
      dependency.filename.should eq("./parts/*")
      dependency.relative_to.should eq("src/main.cr")
      dependency.list_of_found_filenames.should eq(["src/parts/b.cr", "src/parts/a.cr"])
    end

    context "at the boundary of an empty result" do
      it "preserves the original query even without a relative location" do
        program = Crystal::Program.new
        program.record_require("prelude", nil, nil)
        dependency = program.recorded_requires.first
        dependency.relative_to.should be_nil
        dependency.list_of_found_filenames.should be_empty
      end
    end

    context "just past the boundary when a previously selected file is missing" do
      it "refuses reuse after loading the stored observations" do
        with_tempfile("removed_dependency") do |directory|
          Dir.mkdir_p(directory)
          tool = File.join(directory, "tool.cr")
          helper = File.join(directory, "helper.cr")
          File.write(helper, "")
          program = Crystal::Program.new
          program.record_require("./helper", tool, [helper])
          inputs = Crystal::MacroProgramInputs.new([] of String)
          inputs.record_compilation(Crystal::Compiler.new, program)
          saved = Crystal::MacroProgramInputs.from_json(inputs.to_json)
          saved.reason_changed(program: program).should be_nil
          File.delete(helper)
          reason = saved.reason_changed(program: program)
          reason.should_not be_nil
          reason.should eq("generator require ./helper is missing")
        end
      end
    end
  end
end

private def check_generator_query(directory : String, query : String) : Crystal::Program
  compiler = Crystal::Compiler.new
  compiler.no_codegen = true
  source = Crystal::Compiler::Source.new(File.join(directory, "main.cr"), %({{ run(#{query.inspect}) }}))
  compiler.compile(source, File.join(directory, "app")).program
end

describe "#interpret_run" do
  it "retains the original query, lookup location and selected filename" do
    with_tempfile("selected_generator") do |directory|
      Dir.mkdir_p(File.join(directory, "emit"))
      selected = File.join(directory, "emit/emit.cr")
      File.write(selected, %(print "nil"\n))
      program = check_generator_query(directory, "./emit")
      choice = program.set_of_generator_queries.first
      choice.filename.should eq("./emit")
      choice.relative_to.should eq(File.join(directory, "main.cr"))
      choice.list_of_found_filenames.should eq([selected])
    end
  end

  context "at the boundary of an absolute filename" do
    it "keeps the uniquely selected path as a program run" do
      with_tempfile("absolute_generator") do |directory|
        Dir.mkdir_p(directory)
        tool = File.join(directory, "emit.cr")
        File.write(tool, %(print "nil"\n))
        program = check_generator_query(directory, tool)
        program.set_of_generator_queries.should be_empty
        program.set_of_macro_program_runs.first.filename.should eq(tool)
      end
    end
  end

  context "just past the boundary with no matching program" do
    it "reports the failed query" do
      with_tempfile("missing_generator") do |directory|
        Dir.mkdir_p(directory)
        expect_raises(Crystal::TypeException, %(error executing macro 'run': can't find "./missing_generator_tool" relative to "#{directory}")) do
          check_generator_query(directory, "./missing_generator_tool")
        end
      end
    end
  end
end

private def compile_with_owned_link(directory : String, code : String) : Crystal::Program
  compiler = Crystal::Compiler.new
  compiler.prelude = "empty"
  compiler.no_codegen = true
  source = Crystal::Compiler::Source.new(File.join(directory, "main.cr"), code)
  compiler.compile_configure_program(source, File.join(directory, "app")) do |program|
    link = File.join(directory, "owned")
    program.tempfiles.should be_empty
    File.write(link, "owned")
    program.tempfiles << link
    program.tempfiles.first.should eq(link)
    File.exists?(link).should be_true
  end.program
end

describe "#semantic" do
  it "clears only links owned by this program" do
    with_tempdir("owned_link") do
      File.write("retained", "other caller")
      program = compile_with_owned_link(Dir.current, "nil")
      program.tempfiles.should be_empty
      File.exists?("owned").should be_false
      File.read("retained").should eq("other caller")
    end
  end

  context "at the boundary of an empty source" do
    it "permits repeated cleanup" do
      with_tempdir("empty_link") do
        program = compile_with_owned_link(Dir.current, "")
        program.cleanup_files
        program.tempfiles.should be_empty
        File.exists?("owned").should be_false
      end
    end
  end

  context "just past the boundary with a failed semantic pass" do
    it "releases the link before returning the error" do
      with_tempdir("failed_link") do
        expect_raises(Crystal::TypeException, "undefined local variable or method 'unknown_compiler_method' for top-level") do
          compile_with_owned_link(Dir.current, "unknown_compiler_method")
        end
        File.exists?("owned").should be_false
      end
    end
  end
end
