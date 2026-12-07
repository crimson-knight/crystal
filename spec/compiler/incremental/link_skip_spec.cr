require "../../spec_helper"
require "digest/sha256"

private HELPER_SOURCE = "module Helper\n  def self.value\n    ARGV.size + 111\n  end\nend\n"

# Writes a program of two files and returns the paths of helper.cr and
# program.cr.
private def write_program(directory : String) : {String, String}
  Dir.mkdir_p(directory)
  helper = File.join(directory, "helper.cr")
  program = File.join(directory, "program.cr")
  File.write(helper, HELPER_SOURCE)
  File.write(program, %(require "./helper"\nputs Helper.value\n))
  {helper, program}
end

# Builds incrementally, without debug information: an executable with debug
# information records the modification time of every object file, so two
# builds of the same program would differ.
private def build_incrementally(program : String, executable : String, module_segment_instructions : Int32? = nil) : Crystal::Compiler
  compiler = Crystal::Compiler.new
  compiler.incremental = true
  compiler.debug = Crystal::Debug::None
  compiler.n_threads = 2
  module_segment_instructions.try { |count| compiler.module_segment_instructions = count }
  compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)
  compiler
end

# Whether the build kept the executable it found: it skipped the whole
# compilation (no source and no setting changed) or only the linker (every
# object file was reused).
private def kept_the_executable?(compiler : Crystal::Compiler) : Bool
  compiler.@compilation_skipped || compiler.@link_skipped
end

private def digest_of(filename : String) : String
  Digest::SHA256.new.file(filename).hexfinal
end

private def empty_the_cache(program : String, executable : String) : Nil
  FileUtils.rm_rf(Crystal::CacheDir.instance.directory_for(program))
  File.delete?(executable)
end

describe "Compiler with --incremental: skipping the linker" do
  it "keeps the executable when nothing changed, and when a touched file changes no object" do
    with_tempfile("link_skip_unchanged") do |directory|
      helper, program = write_program(directory)
      executable = File.join(directory, "program")

      kept_the_executable?(build_incrementally(program, executable)).should be_false
      record = Crystal::LinkRecord.read?(Crystal::CacheDir.instance.directory_for(program)).should_not be_nil
      record.output_filename.should eq(File.expand_path(executable))
      digest_before = digest_of(executable)

      build_incrementally(program, executable).@compilation_skipped.should be_true
      # A touched file is compiled again; every object file comes out the
      # same, and the linker is skipped.
      File.touch(helper, Time.utc + 5.seconds)
      rebuild = build_incrementally(program, executable)
      rebuild.@compilation_skipped.should be_false
      rebuild.@link_skipped.should be_true
      digest_of(executable).should eq(digest_before)
      Process.capture(executable).should eq("111\n")
    end
  end

  it "links again when a build-shape setting returns to a value whose objects are still cached" do
    with_tempfile("link_skip_segments") do |directory|
      _, program = write_program(directory)
      executable = File.join(directory, "program")

      build_incrementally(program, executable)
      clean_digest = digest_of(executable)
      empty_the_cache(program, executable)
      build_incrementally(program, executable, module_segment_instructions: 200)
      clean_segmented_digest = digest_of(executable)
      clean_segmented_digest.should_not eq(clean_digest)

      empty_the_cache(program, executable)
      build_incrementally(program, executable)
      build_incrementally(program, executable, module_segment_instructions: 200)
      digest_of(executable).should eq(clean_segmented_digest)
      # Every object of the first build is still in the cache and is reused;
      # the executable at the output path is the segmented one.
      kept_the_executable?(build_incrementally(program, executable)).should be_false
      digest_of(executable).should eq(clean_digest)
    end
  end

  it "links again when the executable at the output path comes from an earlier state of the program" do
    with_tempfile("link_skip_output_paths") do |directory|
      helper, program = write_program(directory)
      first_executable = File.join(directory, "first")
      second_executable = File.join(directory, "second")

      build_incrementally(program, first_executable)
      Process.capture(first_executable).should eq("111\n")

      File.write(helper, HELPER_SOURCE.sub("111", "112"))
      File.touch(helper, Time.utc + 5.seconds)
      build_incrementally(program, second_executable)
      Process.capture(second_executable).should eq("112\n")

      # Nothing changed since the build before, so every object is reused,
      # and an executable is at the output path: the one that prints 111.
      kept_the_executable?(build_incrementally(program, first_executable)).should be_false
      Process.capture(first_executable).should eq("112\n")
    end
  end

  it "links again when the executable was deleted" do
    with_tempfile("link_skip_deleted") do |directory|
      _, program = write_program(directory)
      executable = File.join(directory, "program")

      build_incrementally(program, executable)
      File.delete(executable)
      kept_the_executable?(build_incrementally(program, executable)).should be_false
      Process.capture(executable).should eq("111\n")
    end
  end

  it "links again when something else replaced the executable" do
    with_tempfile("link_skip_replaced") do |directory|
      _, program = write_program(directory)
      executable = File.join(directory, "program")

      build_incrementally(program, executable)
      File.write(executable, "#!/bin/sh\necho replaced\n")
      File.chmod(executable, 0o755)
      File.touch(executable, Time.utc + 5.seconds)
      Process.capture(executable).should eq("replaced\n")

      kept_the_executable?(build_incrementally(program, executable)).should be_false
      Process.capture(executable).should eq("111\n")
    end
  end

  it "links again when the record of the link is missing" do
    with_tempfile("link_skip_no_record") do |directory|
      _, program = write_program(directory)
      executable = File.join(directory, "program")

      build_incrementally(program, executable)
      Crystal::LinkRecord.delete(Crystal::CacheDir.instance.directory_for(program))
      kept_the_executable?(build_incrementally(program, executable)).should be_false
      build_incrementally(program, executable).@compilation_skipped.should be_true
    end
  end
end
