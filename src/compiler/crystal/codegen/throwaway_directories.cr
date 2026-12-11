require "file_utils"

module Crystal
  # The throwaway directories of straight-through builds
  # (`CacheDir#with_throwaway_directory`). Each is created under the system's
  # temporary directory, readable by its owner only, and deleted when its
  # build ends: at the end of the block, and also when the process exits
  # inside the build (`exit` skips `ensure`) or is stopped by `SIGINT`,
  # `SIGTERM` or `SIGHUP`. A directory that outlives its build anyway (the
  # process was killed with `SIGKILL`, or the machine went down) is deleted
  # by the first straight-through build of the same user that starts a day
  # later.
  module ThrowawayDirectories
    PREFIX = "crystal-straight-through-"

    # How long a directory may stay before a later build deletes it as left
    # behind. No build runs this long.
    STALE_AFTER = 1.day

    @@list_of_open_directories = [] of String
    @@lock = Sync::Mutex.new
    @@handlers_installed = false

    # Creates a new directory, deletes the stale directories of the same
    # owner, and returns the new directory's path. The directory is listed
    # and the handlers are in place before it is created, so an exit or a
    # signal from then on deletes it.
    def self.create : String
      tempdir = Dir.tempdir
      directory = File.join(tempdir, "#{PREFIX}#{Process.pid}-#{Random::Secure.hex(6)}")
      @@lock.synchronize do
        install_handlers unless @@handlers_installed
        @@list_of_open_directories << directory
      end

      begin
        Dir.mkdir(directory, 0o700)
      rescue error : File::Error
        @@lock.synchronize { @@list_of_open_directories.delete(directory) }
        raise error
      end

      delete_stale(tempdir, File.info(directory).owner_id)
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

    # Deletes the throwaway directories in *tempdir* that *owner_id* created
    # and last changed more than `STALE_AFTER` ago. An entry is deleted only
    # when it is a directory itself (not a link to one), owned by *owner_id*
    # and closed to everyone else (no group or other permission bits), as a
    # throwaway directory is created; links, files, opened-up directories and
    # the directories of other users are left. Nothing is deleted when
    # *tempdir* is writable by group or others without the sticky bit, where
    # another user could swap an entry for a link during the walk.
    def self.delete_stale(tempdir : String, owner_id : String) : Nil
      tempdir_info = File.info(tempdir)
      return if tempdir_info.permissions.value & 0o022 != 0 && !tempdir_info.flags.sticky?

      stale_before = Time.utc - STALE_AFTER
      Dir.children(tempdir).each do |child|
        next unless child.starts_with?(PREFIX)

        path = File.join(tempdir, child)
        directory_info = File.info?(path, follow_symlinks: false)
        next unless directory_info && directory_info.directory? && directory_info.owner_id == owner_id
        next unless directory_info.permissions.value & 0o077 == 0
        next unless directory_info.modification_time < stale_before

        delete_tree(path, owner_id)
      end
    rescue File::Error
    end

    # Deletes *path* and everything in it without following a link. Each
    # entry is read without following links: a link or a file is deleted
    # itself, and a directory is entered only when *owner_id* owns it. The
    # top directory is mode 0700 and *owner_id*'s, so no other user can swap
    # an entry in the tree for a link while the walk runs. What cannot be
    # deleted is left.
    private def self.delete_tree(path : String, owner_id : String) : Nil
      entry_info = File.info?(path, follow_symlinks: false)
      return unless entry_info

      if entry_info.directory?
        return unless entry_info.owner_id == owner_id

        Dir.children(path).each { |child| delete_tree(File.join(path, child), owner_id) }
        Dir.delete(path)
      else
        File.delete(path)
      end
    rescue File::Error
    end

    # Deletes the open directories when the process exits, and when a
    # signal stops it; the signal then takes its default action, so the
    # process ends as it would have. A signal the process was started with
    # ignored (`nohup`, a background job of a script) stays ignored, and the
    # build goes on as it would have.
    private def self.install_handlers : Nil
      @@handlers_installed = true
      at_exit { delete_all }

      {% if flag?(:unix) %}
        {Signal::INT, Signal::TERM, Signal::HUP}.each do |signal|
          next if ignored?(signal)

          signal.trap do |received|
            delete_all
            received.reset
            Process.signal(received, Process.pid)
            Process.exit(128 + received.value)
          end
        end
      {% end %}
    end

    {% if flag?(:unix) %}
      # Whether the process ignores *signal* (`SIG_IGN`).
      private def self.ignored?(signal : Signal) : Bool
        action = LibC::Sigaction.new
        LibC.sigaction(signal.value, nil, pointerof(action)) == 0 &&
          action.sa_sigaction.pointer == LibC::SIG_IGN.pointer
      end
    {% end %}
  end
end
