# crystal: strict
require "../../spec_helper"

# Runs the post-build passes at the point where a source may have changed.
# The snapshot registry names compiler subclasses from another file.
class SignatureInputSpecCompiler < Crystal::Compiler
  # Returns the signatures collected by the optional statistics pass.
  def signatures(program : Crystal::Program) : Hash(String, Crystal::FileTopLevelSignature)
    self.signature_tracking = true
    extract_and_compare_signatures(program)
    @last_file_signatures || raise ArgumentError.new("missing signature result")
  end

  # Reads the file records published by the cache writer.
  def fingerprints(program : Crystal::Program, directory : String) : Hash(String, Crystal::FileFingerprint)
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
      program = Crystal::Program.new
      program.requires << first << missing << unreadable << last
      File.write(first, "class First\nend\n")
      File.write(missing, "")
      File.write(unreadable, "")
      File.write(last, "class Last\nend\n")
      compiler = SignatureInputSpecCompiler.new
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
      program = Crystal::Program.new
      program.requires << edited << other
      File.write(other, "class Other\nend\n")
      compiler = SignatureInputSpecCompiler.new
      File.write(edited, "class Before\nend\n")
      compiler.signatures(program)[edited].type_declarations.first.name.should eq("Before")

      File.write(edited, "class Before\n")
      compiler.signatures(program).keys.should eq([other])
      File.write(edited, "\xFF")
      compiler.signatures(program).keys.should eq([other])

      File.write(edited, "class After\nend\n")
      signatures = compiler.signatures(program)
      signatures.keys.should eq([edited, other])
      signatures[edited].type_declarations.first.name.should eq("After")
    end
  end

  it "propagates an unexpected parse cache failure" do
    with_tempfile("cached.cr") do |path|
      program = Crystal::Program.new
      program.requires << path
      File.write(path, "class Cached\nend\n")
      compiler = SignatureInputSpecCompiler.new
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
      program = Crystal::Program.new
      program.requires << first << lost << last
      File.write(first, "")
      File.write(lost, "")
      File.write(last, "")
      compiler = SignatureInputSpecCompiler.new
      compiler.fingerprints(program, cache).keys.should eq([first, lost, last])

      File.delete(lost)
      compiler.fingerprints(program, cache).keys.should eq([first, last])
      File.write(lost, "class Restored\nend\n")
      compiler.fingerprints(program, cache).keys.should eq([first, lost, last])
    end
  end
end
