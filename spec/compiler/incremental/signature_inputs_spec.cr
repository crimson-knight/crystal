# crystal: strict
require "../../spec_helper"

# Runs the post-build passes at the point where a source may have changed.
# The snapshot registry names compiler subclasses from another file.
class SignatureInputSpecCompiler < Crystal::Compiler
  # Give the pass the same input record as a completed parse.
  def write_source(filename : String, source : String) : Nil
    File.write(filename, source)
    record_parsed_source_content(filename, source)
  end

  # Returns the signatures collected by the optional statistics pass.
  def signatures(program : Crystal::Program) : Hash(String, Crystal::FileTopLevelSignature)
    self.signature_tracking = true
    extract_and_compare_signatures(program)
    @last_file_signatures || raise ArgumentError.new("missing signature result")
  end

  # Reads the file records published by the cache writer.
  def fingerprints(program : Crystal::Program, directory : String) : Hash(String, Crystal::FileFingerprint)
    program.macro_program_inputs = Crystal::MacroProgramInputs.new([] of String)
    save_incremental_cache(program, directory)
    path = File.join(directory, Crystal::IncrementalCache::CACHE_FILENAME)
    Crystal::IncrementalCacheData.from_json(File.read(path)).file_fingerprints
  end
end

# Raises an error unrelated to file access or parsing.
class FailingSignatureSpecCache < Crystal::ParseCache
  @[Override]
  def get(filename : String, current_content_hash : String) : Crystal::ASTNode?
    raise ArgumentError.new("unexpected cache failure")
  end
end

describe "Incremental signature inputs" do
  it "skips just the file that disappeared or became unreadable" do
    with_tempfile("first.cr", "missing.cr", "unreadable.cr", "last.cr") do |first, missing, unreadable, last|
      compiler = SignatureInputSpecCompiler.new
      program = Crystal::Program.new
      program.requires << first << missing << unreadable << last
      compiler.write_source(first, "class First\nend\n")
      compiler.write_source(missing, "")
      compiler.write_source(unreadable, "")
      compiler.write_source(last, "class Last\nend\n")
      compiler.signatures(program).keys.should eq([first, missing, unreadable, last])

      File.delete(missing)
      File.delete(unreadable)
      Dir.mkdir(unreadable)
      signatures = compiler.signatures(program)
      signatures.keys.should eq([first, last])
      signatures[first].type_declarations.first.name.should eq("First")
      signatures[last].type_declarations.first.name.should eq("Last")
    end
  end

  it "skips an incomplete declaration or malformed UTF-8 until the next valid read" do
    with_tempfile("edited.cr", "other.cr") do |edited, other|
      compiler = SignatureInputSpecCompiler.new
      program = Crystal::Program.new
      program.requires << edited << other
      compiler.write_source(other, "class Other\nend\n")
      compiler.write_source(edited, "class Before\nend\n")
      compiler.signatures(program)[edited].type_declarations.first.name.should eq("Before")

      compiler.write_source(edited, "class Before\n")
      compiler.signatures(program).keys.should eq([other])
      compiler.write_source(edited, "\xFF")
      compiler.signatures(program).keys.should eq([other])

      compiler.write_source(edited, "class After\nend\n")
      signatures = compiler.signatures(program)
      signatures.keys.should eq([edited, other])
      signatures[edited].type_declarations.first.name.should eq("After")
    end
  end

  it "propagates an unexpected parse cache failure" do
    with_tempfile("cached.cr") do |path|
      compiler = SignatureInputSpecCompiler.new
      program = Crystal::Program.new
      program.requires << path
      compiler.write_source(path, "class Cached\nend\n")
      compiler.incremental = true
      compiler.signatures(program).keys.should eq([path])

      compiler.parse_cache = FailingSignatureSpecCache.new
      expect_raises(ArgumentError, "unexpected cache failure") do
        compiler.signatures(program)
      end
    end
  end

  it "still records the next fingerprint when a source disappears before saving" do
    with_tempfile("first.cr", "lost.cr", "last.cr", "cache") do |first, lost, last, cache|
      compiler = SignatureInputSpecCompiler.new
      program = Crystal::Program.new
      program.requires << first << lost << last
      compiler.write_source(first, "")
      compiler.write_source(lost, "")
      compiler.write_source(last, "")
      original = compiler.fingerprints(program, cache)
      original.keys.should eq([first, lost, last])
      Crystal::IncrementalCache.any_file_changed?(original).should be_false

      File.delete(lost)
      saved = compiler.fingerprints(program, cache)
      saved.keys.should eq([first, lost, last])
      saved[lost].content_hash.should eq(Crystal::IncrementalCache.content_hash(""))
      saved[last].should eq(original[last])
      Crystal::IncrementalCache.any_file_changed?(saved).should be_true

      compiler.write_source(lost, "class Restored\nend\n")
      Crystal::IncrementalCache.any_file_changed?(saved).should be_true
      restored = compiler.fingerprints(program, cache)
      restored.keys.should eq([first, lost, last])
      Crystal::IncrementalCache.any_file_changed?(restored).should be_false
    end
  end
end
