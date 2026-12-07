require "./spec_helper"

# lld and mold are asked to keep text section prefixes on ELF hosts (see
# `Crystal::Compiler#keep_text_section_prefixes`).
{% skip_file unless flag?(:linux) && !flag?(:android) %}

private KEEP_TEXT_SECTION_PREFIX_OPTION = "-Wl,-z,keep-text-section-prefix"

# A linker driver that records each command line it gets in *log_filename*
# and refuses the option, as a linker that does not know it would; every
# other command goes to the real `cc`.
private def write_driver_that_refuses_the_option(driver_filename : String, log_filename : String) : Nil
  File.write(driver_filename, <<-SH)
    #!/bin/sh
    echo "$*" >> #{Process.quote_posix(log_filename)}
    for argument in "$@"; do
      case "$argument" in
        #{KEEP_TEXT_SECTION_PREFIX_OPTION})
          echo "unknown option: $argument" >&2
          exit 1
          ;;
      esac
    done
    exec cc "$@"
    SH
  File.chmod(driver_filename, 0o755)
end

describe "`crystal build` and the linker option -z keep-text-section-prefix" do
  it "passes the option to lld, which takes it" do
    pending! "ld.lld is not installed" unless Process.find_executable("ld.lld")

    with_tempfile("keep-prefix-lld") do |directory|
      Dir.mkdir_p(directory)
      File.write(File.join(directory, "main.cr"), %(puts "linked"\n))
      build = capture_result_within([crystal, "build", "--verbose", "--link-flags=-fuse-ld=lld", "main.cr", "-o", "app"],
        env: {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache")}, chdir: directory)
      build.should be_success
      (build.output + build.error).should contain(KEEP_TEXT_SECTION_PREFIX_OPTION)
      Process.capture_result(File.join(directory, "app")).output.should eq("linked\n")
    end
  end

  it "links without the option when the linker refuses it" do
    pending! "ld.lld is not installed" unless Process.find_executable("ld.lld")

    with_tempfile("keep-prefix-refused") do |directory|
      Dir.mkdir_p(directory)
      File.write(File.join(directory, "main.cr"), %(puts "linked"\n))
      driver_filename = File.join(directory, "refusing-cc")
      log_filename = File.join(directory, "driver.log")
      write_driver_that_refuses_the_option(driver_filename, log_filename)

      build = capture_result_within([crystal, "build", "--link-flags=-fuse-ld=lld", "main.cr", "-o", "app"],
        env: {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache"), "CC" => driver_filename}, chdir: directory)
      build.should be_success
      Process.capture_result(File.join(directory, "app")).output.should eq("linked\n")

      list_of_driver_commands = File.read_lines(log_filename)
      # The trial link asked for the option and was refused; the link of the
      # program then left it out.
      list_of_driver_commands.count(&.includes?(KEEP_TEXT_SECTION_PREFIX_OPTION)).should eq(1)
      list_of_driver_commands.last.should_not contain(KEEP_TEXT_SECTION_PREFIX_OPTION)
      list_of_driver_commands.last.should contain("-fuse-ld=lld")

      # The answer is kept: a second build asks no trial link.
      File.delete(log_filename)
      File.write(File.join(directory, "main.cr"), %(puts "linked again"\n))
      second_build = capture_result_within([crystal, "build", "--link-flags=-fuse-ld=lld", "main.cr", "-o", "app"],
        env: {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache"), "CC" => driver_filename}, chdir: directory)
      second_build.should be_success
      File.read_lines(log_filename).count(&.includes?(KEEP_TEXT_SECTION_PREFIX_OPTION)).should eq(0)
    end
  end
end
