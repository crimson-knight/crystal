require "json"
require "./cached_object_record"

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
  # is there. Files are told apart by their stamps (size and modification
  # time), as in `CachedObjectRecord`: the object files of a large program
  # are hundreds of megabytes, too much to read again on every build.
  struct LinkRecord
    include JSON::Serializable

    FILE_NAME = "executable.link"

    # The absolute path of the executable.
    getter output_filename : String

    # The stamp of the executable when it was finished.
    getter executable_stamp : CachedObjectRecord::FileStamp

    # The linker command before its library flags are expanded. It names the
    # object files, the output path, the libraries and the link flags.
    getter link_command : String

    # The object files in the cache directory, in the order they were linked,
    # and their stamps.
    getter list_of_object_names : Array(String)
    getter list_of_object_stamps : Array(CachedObjectRecord::FileStamp)

    def initialize(@output_filename, @executable_stamp, @link_command, @list_of_object_names, @list_of_object_stamps)
    end

    def self.filename(output_dir : String) : String
      File.join(output_dir, FILE_NAME)
    end

    # The record in *output_dir*, or `nil` when there is none that can be
    # read.
    def self.read?(output_dir : String) : LinkRecord?
      from_json(File.read(filename(output_dir)))
    rescue File::Error | JSON::ParseException
      nil
    end

    def self.delete(output_dir : String) : Nil
      File.delete?(filename(output_dir))
    end

    # Writes the record of *output_filename*, just linked with *link_command*
    # from the files named *list_of_object_names* in *output_dir*. When the
    # executable or an object file is missing, no record is left.
    def self.write(output_dir : String, output_filename : String, link_command : String,
                   list_of_object_names : Array(String)) : Nil
      delete(output_dir)
      executable_stamp = CachedObjectRecord::FileStamp.of?(output_filename) || return
      list_of_object_stamps = stamps_of(output_dir, list_of_object_names) || return

      record = new(output_filename, executable_stamp, link_command, list_of_object_names, list_of_object_stamps)
      # Renamed into place: a reader finds a whole record or none.
      temporary_filename = "#{filename(output_dir)}.#{Process.pid}.tmp"
      File.write(temporary_filename, record.to_json)
      File.rename(temporary_filename, filename(output_dir))
    end

    # Whether the executable at *output_filename* is the one this record was
    # written for, and was linked with *link_command* from the files now
    # named *list_of_object_names* in *output_dir*.
    def describes_link?(output_dir : String, output_filename : String, link_command : String,
                        list_of_object_names : Array(String)) : Bool
      @link_command == link_command && @list_of_object_names == list_of_object_names &&
        describes_executable?(output_dir, output_filename)
    end

    # Whether the executable at *output_filename* is the one this record was
    # written for, and the object files it was linked from are still the ones
    # in *output_dir*. A build that found no source and no setting changed
    # asks this before it keeps the executable.
    def describes_executable?(output_dir : String, output_filename : String) : Bool
      return false unless @output_filename == output_filename
      return false unless CachedObjectRecord::FileStamp.of?(output_filename) == @executable_stamp

      self.class.stamps_of(output_dir, @list_of_object_names) == @list_of_object_stamps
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
  end
end
