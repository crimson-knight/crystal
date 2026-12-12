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
    Crystal::IncrementalCache.content_hash(content), content.bytesize.to_i64)
end

# A project with a macro program in `tools/`, which takes `views/page.txt`
# (next to `views/layout.txt`) and the folder `partials` as arguments.
private def with_inputs(name : String, &)
  with_tempfile(name) do |directory|
    tool = File.join(directory, "tools", "render.cr")
    write_file(tool, %(puts "render"\n))
    write_file(File.join(directory, "tools", "helper.cr"), %(HELPER = 1\n))
    write_file(File.join(directory, "views", "page.txt"), "page\n")
    write_file(File.join(directory, "views", "layout.txt"), "layout\n")
    write_file(File.join(directory, "partials", "a.txt"), "partial a\n")
    write_file(File.join(directory, "partials", "nested", "b.txt"), "partial b\n")
    output = File.join(directory, "views", "app")
    write_file(output, "executable\n")

    inputs = Crystal::MacroProgramInputs.new([output])
    inputs.observe_run(tool, ["views/page.txt", "partials"], directory, [compiled_source(tool)])
    inputs.reason_changed.should be_nil
    yield directory, inputs
  end
end

describe Crystal::MacroProgramInputs do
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

        write_keeping_mtime(path, edited)
        inputs.reason_changed.should_not be_nil

        write_keeping_mtime(path, original)
        inputs.reason_changed.should be_nil
      end
    end
  end

  it "keeps a file whose modification time alone changed" do
    with_inputs("touch") do |directory, inputs|
      File.touch(File.join(directory, "views", "layout.txt"), Time.utc + 1.hour)
      File.touch(File.join(directory, "partials", "nested", "b.txt"), Time.utc - 1.day)
      inputs.reason_changed.should be_nil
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

  it "finds a removed input and a folder in place of a file" do
    with_inputs("remove") do |directory, inputs|
      layout = File.join(directory, "views", "layout.txt")
      File.delete(layout)
      inputs.reason_changed.should_not be_nil

      Dir.mkdir(layout)
      inputs.reason_changed.should_not be_nil
    end
  end

  it "keeps the excluded output out of the listings" do
    with_inputs("excluded") do |directory, inputs|
      File.write(File.join(directory, "views", "app"), "another executable\n")
      inputs.reason_changed.should be_nil
    end
  end

  it "finds an argument file that appears in a folder that did not exist" do
    with_tempfile("missing_folder") do |directory|
      tool = File.join(directory, "tools", "render.cr")
      write_file(tool, %(puts "render"\n))
      inputs = Crystal::MacroProgramInputs.new([] of String)
      inputs.observe_run(tool, ["data/input.txt"], directory, [compiled_source(tool)])
      inputs.reason_changed.should be_nil

      write_file(File.join(directory, "data", "input.txt"), "late\n")
      inputs.reason_changed.should_not be_nil
    end
  end

  it "keeps the first observation of an input when a later run observes it again" do
    with_inputs("first_observation") do |directory, inputs|
      layout = File.join(directory, "views", "layout.txt")
      write_keeping_mtime(layout, "LAYOUT\n")
      inputs.observe_run(File.join(directory, "tools", "render.cr"), ["views/page.txt", "partials"], directory, [compiled_source(File.join(directory, "tools", "render.cr"))])
      inputs.reason_changed.should_not be_nil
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

  it "ignores an argument no file can be named after, and compares the files of a valid one" do
    with_tempfile("unnameable") do |directory|
      tool = File.join(directory, "tools", "render.cr")
      write_file(tool, %(puts "render"\n))
      inputs = Crystal::MacroProgramInputs.new([] of String)
      inputs.observe_run(tool, ["x" * 4096, "nul\0byte"], directory, [compiled_source(tool)])
      inputs.reason_changed.should be_nil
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
end
