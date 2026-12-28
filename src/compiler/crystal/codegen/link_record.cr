require "json"
require "./cached_object_record"
require "./cache_dir"
require "../temp_executable"
require "crystal/digest/md5"

module Crystal
  # What the cache directory knows about the last executable linked from it:
  # where it is, what it was linked from, and with which linker command. It
  # is the file `executable.link` in the cache directory.
  #
  # An incremental build whose object files were all reused skips the linker
  # only when this record says the executable at the output path was linked
  # from exactly those files with the same command. An executable merely
  # being there says nothing: it may come from other settings whose objects
  # have other names (`--module-segment-instructions`), from an earlier state
  # of the program (two builds with different `-o` paths), or from something
  # else that wrote to the path.
  #
  # The record is deleted before the linker runs and written once the
  # executable is finished, so it describes the executable for as long as it
  # is there. Each output must also match a content hash taken under the
  # destination lock. Object files are identified by stamps and by
  # the hash of the bitcode they were built from, read from the unit's
  # `.hash` record (`CachedObjectRecord`), which the reuse check has already
  # read: a build interrupted after it rewrote an object, within the
  # timestamp granularity of the file system, leaves stamps that still match
  # and a `.hash` record that does not. A release unit split into partitions
  # writes no `.hash` record (see `Compiler#release_module_bitcode?`), so for
  # its objects the stamps alone decide.
  #
  # The link, everything that changes the executable after it, and the
  # writing of this record happen under a lock on the output path
  # (`.with_output_lock`): a second compiler linking another program to the
  # same path waits, so the stamp in a record is always the one of the
  # executable its own build produced.
  struct LinkRecord
    include JSON::Serializable

    FILE_NAME = "executable.link"

    # The number of lock files that output paths share (see
    # `.with_output_lock`): enough that unrelated builds rarely wait for each
    # other, few enough that the cache directory never fills with them.
    OUTPUT_LOCK_STRIPES = 16

    # The absolute path of the executable.
    getter output_filename : String

    # The stamp of the executable when it was finished.
    getter executable_stamp : CachedObjectRecord::FileStamp
    getter executable_hash : String
    property inputs_hash : String

    # The linker command before its library flags are expanded. It names the
    # object files, the output path, the libraries and the link flags.
    getter link_command : String

    # The object files in the cache directory, in the order they were linked,
    # and their stamps.
    getter list_of_object_names : Array(String)
    getter list_of_object_stamps : Array(CachedObjectRecord::FileStamp)

    # The bitcode hash in each unit's `.hash` record when the executable was
    # linked, in the order of the units; `nil` for a unit without a record.
    getter list_of_module_hashes : Array(String?)

    def initialize(@output_filename, @executable_stamp, @link_command, @list_of_object_names,
                   @list_of_object_stamps, @list_of_module_hashes, @executable_hash : String, @inputs_hash : String = "")
    end

    def self.filename(output_dir : String) : String
      File.join(output_dir, FILE_NAME)
    end

    # The record in *output_dir*, or `nil` when there is none that can be
    # read (missing, unreadable, truncated, or from a compiler that kept
    # other fields).
    def self.read?(output_dir : String) : LinkRecord?
      from_json(File.read(filename(output_dir)))
    rescue IO::Error | JSON::Error | ArgumentError | OverflowError
      nil
    end

    def self.delete(output_dir : String) : Nil
      File.delete?(filename(output_dir))
    end

    # The lock file that guards links to *output_filename* (an absolute
    # path). Output paths share `OUTPUT_LOCK_STRIPES` files in the cache
    # root, chosen by a hash of the path.
    def self.output_lock_filename(output_filename : String) : String
      stripe = Crystal::Digest::MD5.hexdigest(output_filename)[0].to_i(16) % OUTPUT_LOCK_STRIPES
      CacheDir.instance.join("executable-link-#{stripe}.lock")
    end

    # An existing final symlink designates the target for both locking
    # and linking. The linker may otherwise replace the symlink itself. A
    # dangling link cannot safely identify its destination.
    def self.destination(filename : String) : String
      {% if flag?(:unix) %}
        path = MacroProgramInputs.input_path(filename, Dir.current)
        return File.realpath(path) if File.symlink?(path)
        # Keep the kernel's traversal through an intermediate symlink.
        # The final component need not exist until the first link.
        parent = File.dirname(path)
        if parent.split('/').includes?("..")
          return File.join(File.realpath(parent), File.basename(path))
        end
      {% end %}
      File.expand_path(filename)
    end

    # Each reserved executable has its own name. Its link can share the
    # parent lock with other reservations, even on a cache stripe collision.
    # Public writers take the parent exclusively across cache roots, from
    # the link decision through publication of the record.
    def self.with_output_lock(output_filename : String, reservation : TempExecutable::Reservation? = nil, & : -> T) : T forall T
      {% if flag?(:unix) %}
        return reservation.with_output_lock(output_filename) { yield } if reservation
      {% end %}

      path = destination(output_filename)
      File.open(output_lock_filename(path), "w") do |lock_file|
        lock_file.flock_exclusive do
          {% if flag?(:unix) %}
            File.open(File.dirname(path)) do |parent|
              parent.flock_exclusive do
                if target = File.info?(path, follow_symlinks: false)
                  if target.symlink? || (target.file? && target.@stat.st_nlink > 1)
                    raise CompilerError.new("ambiguous output destination: #{path}", :USAGE_ERROR)
                  end
                end
                yield
              end
            end
          {% else %}
            yield
          {% end %}
        end
      end
    end

    # The caller still owns compiler.lock, including across object-stage
    # handoff. Keep the product digest taken at link time, even if another
    # cache has already replaced that executable.
    def self.bind_inputs(output_dir : String) : Nil
      link = read?(output_dir) || return
      path = File.join(output_dir, IncrementalCache::CACHE_FILENAME)
      return unless File.file?(path)
      link.inputs_hash = IncrementalCache.hash_file(path)
      IncrementalCache.atomic_write(filename(output_dir), link.to_json)
    rescue IO::Error
      # An absent association cannot authorize an early return.
    end

    # Requires a nonempty association with exactly the input bytes read.
    def matches_inputs?(digest : String) : Bool
      !digest.empty? && @inputs_hash == digest
    end

    # Writes the record of *output_filename*, just linked with *link_command*
    # from the files named *list_of_object_names* in *output_dir*, of units
    # whose `.hash` records are *list_of_hash_record_names*. When the
    # executable or an object file is missing, no record is left.
    def self.write(output_dir : String, output_filename : String, link_command : String,
                   list_of_object_names : Array(String), list_of_hash_record_names : Array(String)) : Nil
      delete(output_dir)
      executable_stamp = CachedObjectRecord::FileStamp.of?(output_filename) || return
      list_of_object_stamps = stamps_of(output_dir, list_of_object_names) || return
      list_of_module_hashes = module_hashes_of(list_of_hash_record_names)

      record = new(output_filename, executable_stamp, link_command, list_of_object_names,
        list_of_object_stamps, list_of_module_hashes, IncrementalCache.hash_file(output_filename))
      # Renamed into place: a reader finds a whole record or none.
      temporary_filename = "#{filename(output_dir)}.#{Process.pid}.tmp"
      File.write(temporary_filename, record.to_json)
      File.rename(temporary_filename, filename(output_dir))
    end

    # Whether the executable at *output_filename* is the one this record was
    # written for, and was linked with *link_command* from the files now
    # named *list_of_object_names* in *output_dir*, built from the bitcode
    # the `.hash` records *list_of_hash_record_names* name now.
    def describes_link?(output_dir : String, output_filename : String, link_command : String,
                        list_of_object_names : Array(String), list_of_hash_record_names : Array(String)) : Bool
      @link_command == link_command && @list_of_object_names == list_of_object_names &&
        @list_of_module_hashes == self.class.module_hashes_of(list_of_hash_record_names) &&
        describes_executable?(output_dir, output_filename)
    end

    # Whether the executable at *output_filename* is the one this record was
    # written for, and the object files it was linked from are still the ones
    # in *output_dir*. A build that found no source and no setting changed
    # asks this before it keeps the executable. It needs no bitcode hashes:
    # the incremental cache that let it skip is written only after a build
    # linked, so an interrupted build cannot have left it.
    def describes_executable?(output_dir : String, output_filename : String) : Bool
      return false unless @output_filename == output_filename
      return false unless CachedObjectRecord::FileStamp.of?(output_filename) == @executable_stamp

      return false unless self.class.stamps_of(output_dir, @list_of_object_names) == @list_of_object_stamps
      File::Info.executable?(output_filename) && IncrementalCache.hash_file(output_filename) == @executable_hash
    rescue IO::Error | ArgumentError
      false
    end

    # The stamps of the files named *list_of_object_names* in *output_dir*,
    # or `nil` when one of them is missing.
    protected def self.stamps_of(output_dir : String, list_of_object_names : Array(String)) : Array(CachedObjectRecord::FileStamp)?
      list_of_object_stamps = [] of CachedObjectRecord::FileStamp
      list_of_object_names.each do |object_name|
        object_stamp = CachedObjectRecord::FileStamp.of?(File.expand_path(object_name, output_dir)) || return nil
        list_of_object_stamps << object_stamp
      end
      list_of_object_stamps
    end

    # The bitcode hash in each of the `.hash` records named
    # *list_of_hash_record_names*. The reuse check read them already, so
    # this is a `stat` each (see `CachedObjectRecord.read?`).
    protected def self.module_hashes_of(list_of_hash_record_names : Array(String)) : Array(String?)
      list_of_hash_record_names.map do |hash_record_name|
        hash_record = CachedObjectRecord.read?(hash_record_name)
        hash_record ? hash_record.module_hash : nil
      end
    end
  end
end
