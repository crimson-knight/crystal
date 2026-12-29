require "./spec_helper"

private LOCATION_CLIENT = <<-'CRYSTAL'
  require "compiler/crystal/syntax/location"

  class Crystal::Location
  end
  CRYSTAL

describe "Reopening the syntax library's Location" do
  it "builds a class extension after requiring only the location source (#539)" do
    with_tempfile("location.cr") do |source|
      File.write(source, LOCATION_CLIENT)
      capture_result_within([crystal, "build", source, "--no-codegen"]).should be_success
    end
  end

  it "uses the current representation and regex engine in one incremental cache" do
    with_tempfile("location-cache") do |project|
      Dir.mkdir_p(project)
      environment = {"CRYSTAL_CACHE_DIR" => File.join(project, "cache"), "USE_PCRE1" => nil}
      source = File.read(fixture_path("location_contract.cr"))
      extension = "\nclass Crystal::Location\nend\n"
      {true, false, true}.each do |extended|
        File.write(File.join(project, "main.cr"), extended ? source + extension : source)
        build = capture_result_within([crystal, "build", "main.cr", "--incremental", "--no-debug", "--threads", "2", "-o", "app"],
          env: environment, chdir: project, limit: 180.seconds)
        build.should be_success
        result = capture_result_within([File.join(project, "app"), "--no-color"])
        result.should be_success
        result.output.should start_with(extended ? "true\nRegex::PCRE2\n" : "false\nRegex::MicaEngine\n")
        result.output.should contain("4 examples, 0 failures, 0 errors, 0 pending")
      end
    end
  end

  it "restarts once at a nested class extension and skips that restart on request" do
    with_tempfile("macro-visits") do |project|
      Dir.mkdir_p(project)
      File.write(File.join(project, "tick.cr"), %q(File.open("visits", "a") { |io| io << ARGV[0] }))
      File.write(File.join(project, "extension.cr"), LOCATION_CLIENT)
      File.write(File.join(project, "main.cr"), <<-'CRYSTAL')
        {{ run("./tick", "before ") }}
        require "./extension"
        {{ run("./tick", "after") }}
        CRYSTAL
      visits = File.join(project, "visits")
      { {[] of String, "before before after"}, {["-Dsyntax_location_class"], "before after"} }.each do |options, expected|
        File.write(visits, "")
        capture_result_within([crystal, "build", "--no-codegen", "main.cr", *options], chdir: project).should be_success
        File.read(visits).should eq(expected)
      end
    end
  end

  it "respects an explicit Mica request even after the class switch" do
    with_tempfile("mica.cr") do |source|
      File.write(source, LOCATION_CLIENT + "\nputs /a(?=b)/.matches?(\"ab\")\n")
      result = capture_result_within([crystal, "build", "--no-codegen", "--no-color", "-Duse_mica", source], env: {"USE_PCRE1" => nil})
      result.should be_failure(1)
      result.error.should end_with("Error: invalid regex for the Mica regex engine: lookahead (at 1) is not supported. " \
                                   "Build with -Duse_pcre2 to run this pattern on PCRE2. See doc/regex_mica.md for rewrites.\n")
    end
  end

  it "preserves exact kind errors for other declarations and a second conflict" do
    with_tempfile("conflict.cr") do |source|
      ordinary = %(require "compiler/crystal/syntax/location"\n)
      {
        {"struct Crystal::Location; end\nclass Crystal::Location; end", "Location is not a class, it's a struct"},
        {ordinary + "struct Other::Location; end\nclass Other::Location; end", "Location is not a class, it's a struct"},
        {ordinary + "struct Crystal::Place; end\nclass Crystal::Place; end", "Place is not a class, it's a struct"},
        {LOCATION_CLIENT + "\nstruct Crystal::Location; end", "Location is not a struct, it's a class"},
      }.each do |code, error|
        File.write(source, code)
        result = capture_result_within([crystal, "build", source, "--no-codegen", "--no-color"])
        result.should be_failure(1)
        result.error.should end_with("Error: #{error}\n")
      end
    end
  end

  {% if flag?(:unix) %}
    it "preserves the linker's status and names the missing PCRE2 package" do
      with_tempfile("missing-pcre2") do |project|
        Dir.mkdir_p(project)
        driver = File.join(project, "cc")
        File.write(driver, <<-'SH')
          #!/bin/sh
          case " $* " in
            *-lpcre2-8*) echo "ld: library 'pcre2-8' not found" >&2; exit 7 ;;
          esac
          exec cc "$@"
          SH
        File.chmod(driver, 0o755_u16)
        File.write(File.join(project, "main.cr"), LOCATION_CLIENT + "\nputs /a(?=b)/.matches?(\"ab\")\n")
        result = capture_result_within([crystal, "build", "main.cr", "--no-color", "--no-debug", "--threads", "2"],
          env: {"CC" => driver, "CRYSTAL_CACHE_DIR" => File.join(project, "cache"), "USE_PCRE1" => nil}, chdir: project)
        result.should be_failure(7)
        result.error.should end_with("Error: Missing libpcre2-8. Run `brew install pcre2` on macOS or `apt install libpcre2-dev` on Debian or Ubuntu.\n")
      end
    end
  {% end %}
end
