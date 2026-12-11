require "spec"
require "../support/tempfile"
require "compiler/crystal/temp_executable"

# Runs the block with an empty directory that stands for a cache directory.
private def with_cache_directory(name : String, &)
  with_tempfile(name) do |cache_directory|
    Dir.mkdir_p(cache_directory)
    yield cache_directory
  end
end

# The process id of a process that has exited.
private def pid_of_exited_process : Int64
  process = {% if flag?(:win32) %}
              Process.new("cmd.exe", ["/c", "exit 0"])
            {% else %}
              Process.new("/bin/sh", ["-c", "exit 0"])
            {% end %}
  process.wait
  process.pid
end

# The path in *cache_directory* of an executable that the compiler with
# process id *pid* reserved.
private def stale_name_in(cache_directory : String, pid : Int) : String
  File.join(cache_directory, "crystal-run-spec-pid#{pid}-abcd1234#{Crystal::TempExecutable::SUFFIX}")
end

describe Crystal::TempExecutable do
  describe ".reserve" do
    it "creates an empty file named after the program, the process id and a random part" do
      with_cache_directory("reserve-name") do |cache_directory|
        path = Crystal::TempExecutable.reserve("spec", cache_directory)

        File.dirname(path).should eq(cache_directory)
        File.basename(path).should start_with("crystal-run-spec-pid#{Process.pid}-")
        File.basename(path).should end_with(Crystal::TempExecutable::SUFFIX)
        File.basename(path).should match(Crystal::TempExecutable::RESERVED_NAME)
        File.size(path).should eq(0)
      end
    end

    it "gives runs that share a cache directory distinct paths" do
      with_cache_directory("reserve-concurrent") do |cache_directory|
        list_of_reserved_paths = Channel(String).new(20)
        20.times do
          spawn { list_of_reserved_paths.send(Crystal::TempExecutable.reserve("spec", cache_directory)) }
        end
        list_of_paths = Array.new(20) { list_of_reserved_paths.receive }

        list_of_paths.uniq.size.should eq(20)
        list_of_paths.each { |path| File.exists?(path).should be_true }
      end
    end

    it "keeps a file already at the name it draws and reserves another name" do
      with_cache_directory("reserve-collision") do |cache_directory|
        existing_path = Crystal::TempExecutable.reserve("spec", cache_directory, Random.new(42))
        File.write(existing_path, "another run's program")

        path = Crystal::TempExecutable.reserve("spec", cache_directory, Random.new(42))

        path.should_not eq(existing_path)
        File.read(existing_path).should eq("another run's program")
        File.size(path).should eq(0)
      end
    end

    it "fits a long program name within the file name limit" do
      with_cache_directory("reserve-long-name") do |cache_directory|
        path = Crystal::TempExecutable.reserve("é" * 300, cache_directory)

        longest_companion_name = File.basename(Crystal::TempExecutable.list_of_companion_paths(path).max_by(&.bytesize))
        longest_companion_name.bytesize.should be <= 255
        File.basename(path).valid_encoding?.should be_true
        File.exists?(path).should be_true
      end
    end
  end

  describe ".reserve with an empty program name" do
    it "reserves a name the sweep recognizes" do
      with_cache_directory("reserve-empty-name") do |cache_directory|
        path = Crystal::TempExecutable.reserve("", cache_directory)

        File.basename(path).should start_with("crystal-run--pid#{Process.pid}-")
        File.basename(path).should match(Crystal::TempExecutable::RESERVED_NAME)
        File.exists?(path).should be_true
      end
    end
  end

  describe ".name_within_limit" do
    limit = Crystal::TempExecutable::NAME_BYTE_LIMIT

    it "keeps an empty name empty" do
      Crystal::TempExecutable.name_within_limit("").should eq("")
    end

    it "keeps a name of exactly the limit" do
      Crystal::TempExecutable.name_within_limit("a" * limit).should eq("a" * limit)
    end

    it "cuts a name one byte over the limit to the limit" do
      Crystal::TempExecutable.name_within_limit("a" * (limit + 1)).should eq("a" * limit)
    end

    it "drops a character that would cross the limit instead of splitting it" do
      name = "a" * (limit - 1) + "é"

      Crystal::TempExecutable.name_within_limit(name).should eq("a" * (limit - 1))
    end
  end

  describe ".delete" do
    it "deletes the executable and every file named after it" do
      with_cache_directory("delete-companions") do |cache_directory|
        path = Crystal::TempExecutable.reserve("spec", cache_directory)
        File.write("#{path}.dwarf", "")
        File.write("#{path}.dwarf.tmp", "")
        Dir.mkdir_p("#{path}.dSYM/Contents/Resources/DWARF")
        File.write("#{path}.dSYM/Contents/Resources/DWARF/program", "")
        File.write("#{path.rchop(".exe")}.pdb", "")

        Crystal::TempExecutable.delete(path)

        Dir.children(cache_directory).should be_empty
      end
    end

    it "leaves the files of another run in the same cache directory" do
      with_cache_directory("delete-other-run") do |cache_directory|
        path = Crystal::TempExecutable.reserve("spec", cache_directory)
        other_path = Crystal::TempExecutable.reserve("spec", cache_directory)
        File.write("#{other_path}.dwarf", "")

        Crystal::TempExecutable.delete(path)

        Dir.children(cache_directory).sort.should eq([File.basename(other_path), "#{File.basename(other_path)}.dwarf"])
      end
    end
  end

  describe ".delete_stale" do
    it "deletes the files of an exited compiler once they are older than STALE_AGE" do
      with_cache_directory("stale-old") do |cache_directory|
        path = stale_name_in(cache_directory, pid_of_exited_process)
        list_of_paths = Crystal::TempExecutable.list_of_companion_paths(path)
        list_of_paths.each { |companion_path| File.write(companion_path, "") }
        old_time = Time.utc - Crystal::TempExecutable::STALE_AGE - 1.minute
        list_of_paths.each { |companion_path| File.touch(companion_path, old_time) }

        Crystal::TempExecutable.delete_stale(cache_directory)

        Dir.children(cache_directory).should be_empty
      end
    end

    it "deletes the files of an exited compiler at exactly STALE_AGE" do
      with_cache_directory("stale-edge") do |cache_directory|
        path = stale_name_in(cache_directory, pid_of_exited_process)
        File.write(path, "")
        modification_time = File.info(path).modification_time

        Crystal::TempExecutable.delete_stale(cache_directory, now: modification_time + Crystal::TempExecutable::STALE_AGE)

        File.exists?(path).should be_false
      end
    end

    it "keeps the files of an exited compiler one second short of STALE_AGE" do
      with_cache_directory("stale-young") do |cache_directory|
        path = stale_name_in(cache_directory, pid_of_exited_process)
        File.write(path, "")
        modification_time = File.info(path).modification_time

        Crystal::TempExecutable.delete_stale(cache_directory, now: modification_time + Crystal::TempExecutable::STALE_AGE - 1.second)

        File.exists?(path).should be_true
      end
    end

    it "keeps the files of a running compiler however old they are" do
      with_cache_directory("stale-running") do |cache_directory|
        path = Crystal::TempExecutable.reserve("spec", cache_directory)
        File.touch(path, Time.utc - Crystal::TempExecutable::STALE_AGE - 1.day)

        Crystal::TempExecutable.delete_stale(cache_directory)

        File.exists?(path).should be_true
      end
    end

    it "keeps files whose process id does not fit a process id" do
      with_cache_directory("stale-pid-overflow") do |cache_directory|
        # 99999999999 wraps around to 1215752191 in 32 bits.
        path = stale_name_in(cache_directory, 99999999999_i64)
        File.write(path, "")
        File.touch(path, Time.utc - Crystal::TempExecutable::STALE_AGE - 1.day)

        Crystal::TempExecutable.delete_stale(cache_directory)

        File.exists?(path).should be_true
      end
    end

    it "keeps files whose names it did not give" do
      with_cache_directory("stale-unrelated") do |cache_directory|
        exited_pid = pid_of_exited_process
        list_of_names = [
          "crystal-run-spec.tmp",
          "executable-link-0.lock",
          "crystal-run-spec-pid12-short.tmp",
          # The playground's name for session 5, tag 12345678.
          "crystal-run-play-5-12345678.tmp",
          "crystal-run-x-#{exited_pid}-abcd1234#{Crystal::TempExecutable::SUFFIX}",
          "crystal-run-x-pid#{exited_pid}-abcd1234#{Crystal::TempExecutable::SUFFIX}foo",
          "crystal-run-x-pid#{exited_pid}-abcd1234#{Crystal::TempExecutable::SUFFIX}.dwarf.old",
        ]
        list_of_names.each do |name|
          path = File.join(cache_directory, name)
          File.write(path, "")
          File.touch(path, Time.utc - Crystal::TempExecutable::STALE_AGE - 1.day)
        end

        Crystal::TempExecutable.delete_stale(cache_directory)

        Dir.children(cache_directory).sort.should eq(list_of_names.sort)
      end
    end
  end

  describe "RESERVED_NAME" do
    it "matches the executable and each companion file, the Windows `.pdb` included" do
      path = "crystal-run-spec-pid42-abcd1234#{Crystal::TempExecutable::SUFFIX}"

      Crystal::TempExecutable.list_of_companion_paths(path).each do |companion_path|
        companion_path.should match(Crystal::TempExecutable::RESERVED_NAME)
      end
      "#{path.rchop(".exe")}.pdb".should match(Crystal::TempExecutable::RESERVED_NAME)
    end
  end
end
