require "json"

module Crystal
  # The content of everything the programs a build's macros ran (`run`) can
  # read, as `InferReuse::ProgramRunInputs` lists it: the sources each
  # program was compiled from, the folder tree of each program, the files and
  # folder trees its arguments name, and the files next to an argument file
  # (a template's layout), together with the listing of every such folder.
  #
  # Each input is observed before the first run that can read it
  # (`#observe_run`) and compared again when the build saves its incremental
  # cache (`#reason_changed`). An input that changed in between leaves the
  # cache without a usable record, so the next build compiles again instead
  # of reusing output that other bytes produced. A later build reuses the
  # previous executable only when every recorded hash and listing still
  # matches.
  class MacroProgramInputs
    include JSON::Serializable

    # The listing recorded for a folder that could not be read whole (more
    # than `InferReuse::ChangedFiles::MAXIMUM_ENTRY_COUNT` entries, or a read
    # error). It matches no listing, so a build that depends on such a folder
    # always compiles again.
    UNKNOWN_LISTING = ""

    # Serializes observations: the build server runs macro programs from
    # several fibers at once (`InferReuse::Retyper`). A constant rather than
    # an instance variable, so a type-inference snapshot (`InferPersist`)
    # holds no lock.
    LOCK = Mutex.new

    # Paths left out of every folder listing, with everything below them:
    # the executable the build writes, its debug companions and the cache
    # folder, which change on every build.
    getter list_of_excluded_paths : Array(String)

    # The content hash of every file a macro program can read, observed
    # before the first run that can read it.
    getter fingerprint_by_filename = {} of String => FileFingerprint

    # The listing hash of every folder whose whole tree a macro program can
    # read (its own folder, a folder argument).
    getter tree_listing_by_folder = {} of String => String

    # The listing hash of every folder whose files, but not subfolders, a
    # macro program can read (the folder of an argument file).
    getter flat_listing_by_folder = {} of String => String

    # Why the observations cannot certify a build (a source without a
    # recorded content hash), or `nil`.
    @[JSON::Field(emit_null: false)]
    getter unusable_reason : String? = nil

    def initialize(@list_of_excluded_paths : Array(String))
    end

    # Forgets every observation, before the build server runs the programs
    # again (`InferReuse::Retyper#run_programs_again`).
    def clear : Nil
      LOCK.synchronize do
        @fingerprint_by_filename.clear
        @tree_listing_by_folder.clear
        @flat_listing_by_folder.clear
        @unusable_reason = nil
      end
    end

    # Records the inputs of a run of the macro program *program_filename*
    # with *list_of_arguments*, before the program runs: the sources it was
    # compiled from (*list_of_sources*, with the content hashes the
    # compilation read; `nil` when it did not record them), its folder tree,
    # every file and folder tree an argument names, and the files next to an
    # argument file. Relative names are relative to *working_directory*.
    # Inputs a previous run already recorded keep their first observation.
    def observe_run(program_filename : String, list_of_arguments : Array(String), working_directory : String,
                    list_of_sources : Array(Program::RequireWithTimestamp)?) : Nil
      LOCK.synchronize do
        buffer = Bytes.new(IncrementalCache::HASH_BUFFER_SIZE)
        observe_sources(program_filename, list_of_sources)

        program_path = File.expand_path(program_filename, working_directory)
        observe_folder(File.dirname(program_path), true, buffer)
        list_of_arguments.each do |argument|
          observe_argument(File.expand_path(argument, working_directory), buffer)
        end
      end
    end

    # Why a file or folder these observations recorded no longer reads the
    # same, or `nil` when every one does. *precomputed_digests* holds
    # `{content_hash, byte_size}` pairs this process already read from disk;
    # files there are not read again.
    def reason_changed(precomputed_digests : Hash(String, {String, Int64})? = nil, n_threads : Int32 = 1) : String?
      LOCK.synchronize do
        if reason = @unusable_reason
          return reason
        end

        @tree_listing_by_folder.each do |folder, listing_hash|
          unless listing_hash != UNKNOWN_LISTING && MacroProgramInputs.read_listing(folder, true, @list_of_excluded_paths).try(&.[0]) == listing_hash
            return "the files under #{folder}, which a macro program can read, changed"
          end
        end

        @flat_listing_by_folder.each do |folder, listing_hash|
          unless listing_hash != UNKNOWN_LISTING && MacroProgramInputs.read_listing(folder, false, @list_of_excluded_paths).try(&.[0]) == listing_hash
            return "the files in #{folder}, which a macro program can read, changed"
          end
        end

        if !@fingerprint_by_filename.empty? &&
           IncrementalCache.any_file_changed?(@fingerprint_by_filename, precomputed_digests: precomputed_digests, n_threads: n_threads)
          return "a file a macro program can read changed"
        end
      end
      nil
    end

    private def observe_sources(program_filename : String, list_of_sources : Array(Program::RequireWithTimestamp)?) : Nil
      unless list_of_sources
        @unusable_reason ||= "the sources of macro program #{program_filename} have no recorded content hashes"
        return
      end

      list_of_sources.each do |source|
        content_hash = source.content_hash
        byte_size = source.byte_size
        unless content_hash && byte_size
          @unusable_reason ||= "the source #{source.filename} of macro program #{program_filename} has no recorded content hash"
          next
        end
        next if @fingerprint_by_filename.has_key?(source.filename)

        @fingerprint_by_filename[source.filename] = FileFingerprint.new(
          filename: source.filename,
          mtime_epoch: source.epoch * 1000,
          content_hash: content_hash,
          byte_size: byte_size,
        )
      end
    end

    # An argument that names a folder makes its whole tree an input; any
    # other argument makes the file it names (when there is one) and the
    # files beside it inputs. An argument no file name can take (a NUL byte,
    # a name longer than the system allows) names nothing a program can
    # open. Any other failure to inspect the path leaves the observations
    # unusable.
    private def observe_argument(path : String, buffer : Bytes) : Nil
      if File.directory?(path)
        observe_folder(path, true, buffer)
      else
        observe_file(path, buffer)
        observe_folder(File.dirname(path), false, buffer)
      end
    rescue ArgumentError
      # A NUL byte: no file has this name.
    rescue ex : File::Error
      unless ex.os_error == Errno::ENAMETOOLONG
        @unusable_reason ||= "the macro program argument #{path} could not be inspected: #{ex.message}"
      end
    end

    # A file that does not exist is recorded by the listing of its folder,
    # which every argument file adds. A file that exists but cannot be read
    # gets a fingerprint that matches nothing.
    private def observe_file(path : String, buffer : Bytes) : Nil
      return if @fingerprint_by_filename.has_key?(path)
      return if MacroProgramInputs.excluded?(path, @list_of_excluded_paths)

      info = File.info?(path)
      return unless info && info.file?

      @fingerprint_by_filename[path] = IncrementalCache.fingerprint(path, buffer)
    rescue IO::Error | ArgumentError
      @fingerprint_by_filename[path] = FileFingerprint.new(filename: path, mtime_epoch: 0_i64, content_hash: "", byte_size: 0_i64)
    end

    private def observe_folder(folder : String, recursive : Bool, buffer : Bytes) : Nil
      listings = recursive ? @tree_listing_by_folder : @flat_listing_by_folder
      return if listings.has_key?(folder)

      if listing = MacroProgramInputs.read_listing(folder, recursive, @list_of_excluded_paths)
        listing_hash, list_of_files = listing
        listings[folder] = listing_hash
        list_of_files.each { |path| observe_file(path, buffer) }
      else
        listings[folder] = UNKNOWN_LISTING
      end
    end

    # Whether *path* is one of *list_of_excluded_paths* or lies below one.
    def self.excluded?(path : String, list_of_excluded_paths : Array(String)) : Bool
      list_of_excluded_paths.any? do |excluded_path|
        path == excluded_path || path.starts_with?(excluded_path.ends_with?(File::SEPARATOR) ? excluded_path : "#{excluded_path}#{File::SEPARATOR}")
      end
    end

    # The listing hash of *folder* and the regular files in it (in its whole
    # tree when *recursive*), leaving out *list_of_excluded_paths* and
    # version control folders, or `nil` when the folder cannot be read whole.
    # A missing folder has a listing of its own, so creating it, or a file in
    # it, changes the listing. The listing names every entry with its kind
    # (and a symbolic link with its target), so a file added, removed,
    # renamed or replaced by another kind of entry changes it; the content of
    # each regular file is compared through its own fingerprint.
    def self.read_listing(folder : String, recursive : Bool, list_of_excluded_paths : Array(String)) : {String, Array(String)}?
      info = File.info?(folder)
      unless info && info.directory?
        return {IncrementalCache.content_hash(info ? "not a folder" : "no folder"), [] of String}
      end

      walk = FolderWalk.new(recursive, list_of_excluded_paths)
      walk.run(folder, "")
      return nil if walk.overflowed?

      walk.list_of_entries.sort!
      {IncrementalCache.content_hash(walk.list_of_entries.join('\n')), walk.list_of_files}
    rescue File::Error | ArgumentError
      nil
    end

    # Walks a folder for `MacroProgramInputs.read_listing`. Symbolic links
    # are listed with their target and not followed into folders; a link to
    # a regular file also counts that file as an input.
    private class FolderWalk
      getter list_of_entries = [] of String
      getter list_of_files = [] of String
      getter? overflowed = false
      @entry_count = 0

      def initialize(@recursive : Bool, @list_of_excluded_paths : Array(String))
      end

      def run(folder : String, relative_folder : String) : Nil
        Dir.each_child(folder) do |name|
          return if @overflowed

          @entry_count += 1
          if @entry_count > InferReuse::ChangedFiles::MAXIMUM_ENTRY_COUNT
            @overflowed = true
            return
          end

          path = File.join(folder, name)
          next if MacroProgramInputs.excluded?(path, @list_of_excluded_paths)

          relative_path = relative_folder.empty? ? name : File.join(relative_folder, name)
          entry_info = File.info?(path, follow_symlinks: false)
          if entry_info.nil?
            # Removed while the folder was read: a listing taken again
            # differs, which is what a change should do.
            @list_of_entries << "gone #{relative_path}"
          elsif entry_info.directory?
            next unless @recursive

            @list_of_entries << "folder #{relative_path}"
            run(path, relative_path) unless InferReuse::ChangedFiles::SKIPPED_FOLDER_NAMES.includes?(name)
          elsif entry_info.file?
            @list_of_entries << "file #{relative_path}"
            @list_of_files << path
          elsif entry_info.symlink?
            @list_of_entries << "link #{relative_path} -> #{File.readlink(path)}"
            target_info = File.info?(path)
            @list_of_files << path if target_info && target_info.file?
          else
            @list_of_entries << "other #{relative_path}"
          end
        end
      end
    end
  end
end
