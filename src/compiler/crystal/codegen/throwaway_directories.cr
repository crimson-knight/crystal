require "file_utils"

module Crystal
  # The throwaway directories of straight-through builds
  # (`CacheDir#with_throwaway_directory`). Each is created under the system's
  # temporary directory, readable by its owner only, and deleted when its
  # build ends: at the end of the block, and also when the process exits
  # inside the build (`exit` skips `ensure`) or is stopped by `SIGINT`,
  # `SIGTERM` or `SIGHUP`. A directory that outlives its build anyway (the
  # process was killed with `SIGKILL`, or the machine went down) is deleted
  # by the first straight-through build that starts a day later.
  module ThrowawayDirectories
    PREFIX = "crystal-straight-through-"

    # How long a directory may stay before a later build deletes it as left
    # behind. No build runs this long.
    STALE_AFTER = 1.day

    @@list_of_open_directories = [] of String
    @@lock = Sync::Mutex.new
    @@handlers_installed = false

    # Deletes the stale directories, then creates a new directory and
    # returns its path.
    def self.create : String
      tempdir = Dir.tempdir
      delete_stale(tempdir)

      directory = File.join(tempdir, "#{PREFIX}#{Process.pid}-#{Random::Secure.hex(6)}")
      Dir.mkdir(directory, 0o700)
      @@lock.synchronize do
        @@list_of_open_directories << directory
        install_handlers unless @@handlers_installed
      end
      directory
    end

    # Deletes *directory* with everything in it.
    def self.delete(directory : String) : Nil
      @@lock.synchronize { @@list_of_open_directories.delete(directory) }
      FileUtils.rm_rf(directory)
    end

    # Deletes every directory still open.
    def self.delete_all : Nil
      list_of_directories = @@lock.synchronize do
        @@list_of_open_directories.dup.tap { @@list_of_open_directories.clear }
      end
      list_of_directories.each { |directory| FileUtils.rm_rf(directory) }
    end

    # Deletes the directories in *tempdir* that were last changed more than
    # `STALE_AFTER` ago. One that cannot be deleted (another user's) is left.
    def self.delete_stale(tempdir : String) : Nil
      stale_before = Time.utc - STALE_AFTER
      Dir.each_child(tempdir) do |child|
        next unless child.starts_with?(PREFIX)

        path = File.join(tempdir, child)
        directory_info = File.info?(path, follow_symlinks: false)
        next unless directory_info && directory_info.directory? && directory_info.modification_time < stale_before

        begin
          FileUtils.rm_rf(path)
        rescue File::Error
        end
      end
    rescue File::Error
    end

    # Deletes the open directories when the process exits, and when a
    # signal stops it; the signal then takes its default action, so the
    # process ends as it would have.
    private def self.install_handlers : Nil
      @@handlers_installed = true
      at_exit { delete_all }

      {% if flag?(:unix) %}
        {Signal::INT, Signal::TERM, Signal::HUP}.each do |signal|
          signal.trap do |received|
            delete_all
            received.reset
            Process.signal(received, Process.pid)
            Process.exit(128 + received.value)
          end
        end
      {% end %}
    end
  end
end
