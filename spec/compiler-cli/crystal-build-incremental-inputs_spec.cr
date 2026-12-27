require "./spec_helper"

# A plain incremental build (no build server) keeps the previous executable
# when no file of the previous compilation changed. These are changes to the
# program that no such file shows.
private class IncrementalProject
  getter directory : String
  getter cache_directory : String

  def initialize(@directory : String, @cache_directory : String)
    Dir.mkdir_p(@directory)
  end

  def write(name : String, text : String) : Nil
    path = File.join(@directory, name)
    Dir.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  # Builds `main.cr` and returns the build result and what the program
  # printed (`nil` when the build failed).
  def build : {Process::Result, String?}
    result = Process.capture_result([crystal, "build", "--incremental", "--stats", "main.cr", "-o", "app"],
      env: {"CRYSTAL_CACHE_DIR" => @cache_directory}, chdir: @directory)
    printed = result.status.success? ? Process.capture_result(File.join(@directory, "app")).output : nil
    {result, printed}
  end
end

private NO_CHANGES_LINE = "No source changes detected"

describe "`crystal build --incremental` without a build server" do
  it "builds again when a glob require finds a new file" do
    with_tempfile("glob-project", "glob-cache") do |project_dir, cache_dir|
      project = IncrementalProject.new(project_dir, cache_dir)
      project.write("main.cr", %(require "./parts/*"\nputs "main"\n))
      project.write("parts/a.cr", %(puts "a"\n))

      result, printed = project.build
      result.should be_success
      printed.should eq("a\nmain\n")

      result, printed = project.build
      result.output.should contain(NO_CHANGES_LINE)
      printed.should eq("a\nmain\n")

      project.write("parts/b.cr", %(puts "b"\n))
      result, printed = project.build
      result.should be_success
      result.output.should_not contain(NO_CHANGES_LINE)
      printed.should eq("a\nb\nmain\n")

      File.delete(File.join(project_dir, "parts", "a.cr"))
      result, printed = project.build
      result.should be_success
      result.output.should_not contain(NO_CHANGES_LINE)
      printed.should eq("b\nmain\n")
    end
  end

  it "builds again when a file a macro program reads changes" do
    with_tempfile("run-project", "run-cache") do |project_dir, cache_dir|
      project = IncrementalProject.new(project_dir, cache_dir)
      project.write("main.cr", %({{ run("./tools/generate", "data/greeting.txt") }}\n))
      project.write("tools/generate.cr", %(print "puts \#{File.read(ARGV[0]).strip.inspect}"\n))
      project.write("data/greeting.txt", "hello\n")

      result, printed = project.build
      result.should be_success
      printed.should eq("hello\n")

      result, printed = project.build
      result.output.should contain(NO_CHANGES_LINE)
      printed.should eq("hello\n")

      project.write("data/greeting.txt", "goodbye\n")
      result, printed = project.build
      result.should be_success
      result.output.should_not contain(NO_CHANGES_LINE)
      printed.should eq("goodbye\n")
    end
  end
end

describe "#perform" do
  it "publishes a verified receipt across an explicit parser flip" do
    with_tempfile("flip-project", "flip-cache") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("main.cr", %(puts "ok"\n))
      ["1", "0", "0"].each_with_index do |value, index|
        result = capture_result_within([crystal, "build", "--stats", "--incremental", "main.cr", "-o", "app"],
          env: {"CRYSTAL_CACHE_DIR" => cache, "CRYSTAL_PARALLEL_PARSE" => value}, chdir: directory)
        result.should be_success
        result.output.includes?(NO_CHANGES_LINE).should eq(index == 2)
        Process.capture_result(File.join(directory, "app")).output.should eq("ok\n")
      end
    end
  end

  context "at the boundary of a complete handoff" do
    it "reads required files on demand and notices edits with the same size and timestamp" do
      with_tempfile("parser-project", "parser-cache") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(require "./part"\n))
        project.write("part.cr", %(puts "old"\n))
        path = File.join(directory, "part.cr")
        stamp = File.info(path).modification_time
        result, printed = project.build
        result.should be_success
        result.output.should contain("Incremental parser: Ordered")
        result.output.should contain("Parse cache:")
        printed.should eq("old\n")
        project.build.first.output.should contain(NO_CHANGES_LINE)
        ["new", "old"].each do |value|
          project.write("part.cr", %(puts "#{value}"\n))
          File.touch(path, stamp)
          result, printed = project.build
          result.should be_success
          result.output.should_not contain(NO_CHANGES_LINE)
          printed.should eq("#{value}\n")
        end
      end
    end
  end
  context "just past the boundary of valid incremental options" do
    it "refuses conflicting options before creating a receipt" do
      with_tempfile("parser-invalid", "parser-invalid-cache") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", "")
        result = capture_result_within([crystal, "build", "--no-color", "--incremental", "--no-cache", "main.cr"],
          env: {"CRYSTAL_CACHE_DIR" => cache}, chdir: directory)
        result.status.exit_code.should eq(1)
        result.error.should eq("Error: --no-cache and --incremental are mutually exclusive\n")
        Dir.glob(File.join(cache, "**", "incremental_cache.json")).should be_empty
      end
    end
  end
end

describe "incremental macro observations" do
  it "changes an ECR template without changing its length or timestamp" do
    with_tempfile("parser-ecr", "parser-ecr-cache") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("main.cr", %(require "ecr"\nputs ECR.render("page.ecr")\n))
      project.write("page.ecr", "old")
      path = File.join(directory, "page.ecr")
      stamp = File.info(path).modification_time
      result, text = project.build
      result.should be_success
      text.should eq("old\n")
      project.write("page.ecr", "new")
      File.touch(path, stamp)
      result, text = project.build
      result.should be_success
      result.output.should_not contain(NO_CHANGES_LINE)
      text.should eq("new\n")
    end
  end

  it "keeps the executable when a macro fails and reports the exact fresh diagnostic" do
    with_tempfile("parser-macro", "parser-macro-cache", "parser-fresh") do |directory, cache, fresh|
      project = IncrementalProject.new(directory, cache)
      project.write("main.cr", %(puts "original"\n))
      result, text = project.build
      result.should be_success
      text.should eq("original\n")
      project.write("main.cr", %({{ raise "missing header" }}\n))
      args = [crystal, "build", "--no-color", "--incremental", "main.cr", "-o", "app"]
      failed = capture_result_within(args, env: {"CRYSTAL_CACHE_DIR" => cache}, chdir: directory)
      clean = capture_result_within(args, env: {"CRYSTAL_CACHE_DIR" => fresh}, chdir: directory)
      clean.status.exit_code.should eq(1)
      clean.error.should contain("missing header")
      failed.status.exit_code.should eq(1)
      failed.error.should eq(clean.error)
      Process.capture_result(File.join(directory, "app")).output.should eq("original\n")
      Dir.glob(File.join(fresh, "**", "incremental_cache.json")).should be_empty
    end
  end
end
