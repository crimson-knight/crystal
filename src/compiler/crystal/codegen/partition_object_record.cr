require "json"
require "./cached_object_record"

module Crystal
  # What the cache directory knows about the object file of one release
  # partition (see `Compiler#release_partitions?`): the hash of the
  # partition's unoptimized bitcode, the declarations its optimized module
  # used, and the promotions it kept external because other partitions used
  # them. It is the file `<unit>.p<index>of<count>.partition` next to the
  # partition's object file.
  #
  # The object of a partition depends on its bitcode and on its exports
  # alone: the optimization of the same bitcode uses the same declarations,
  # and the exports decide which promotions the partition makes local again.
  # A build that finds the same bitcode hash and computes the same exports
  # keeps the object. The record is written once the object is in place and
  # deleted before the object is rebuilt, and the object's stamp covers a
  # compiler without partition records writing to the same directory.
  struct PartitionObjectRecord
    include JSON::Serializable

    FILE_EXTENSION = ".partition"

    # The hash of the partition's unoptimized bitcode (`BitcodeHash.of_part`).
    getter bitcode_hash : String

    # The declarations the optimized partition used.
    getter list_of_referenced_names : Array(String)

    # The promotions the partition kept external, in its order of promotions.
    getter list_of_exports : Array(String)

    # The stamp of the partition's object file.
    getter object_stamp : CachedObjectRecord::FileStamp

    def initialize(@bitcode_hash, @list_of_referenced_names, @list_of_exports, @object_stamp)
    end

    # The exports of a partition: the promotions of *list_of_promotion_names*
    # that *names_the_others_use* (the declarations the other partitions use)
    # names, in the partition's order of promotions.
    def self.exports_of(list_of_promotion_names : Array(String), names_the_others_use : Set(String)) : Array(String)
      list_of_promotion_names.select { |name| names_the_others_use.includes?(name) }
    end

    # The record in the file named *filename*, or `nil` when there is none
    # that can be read.
    def self.read?(filename : String) : PartitionObjectRecord?
      return nil unless File.file?(filename)

      from_json(File.read(filename))
    rescue File::Error | JSON::ParseException
      nil
    end

    # Writes the record of the object file *object_filename*. Nothing is
    # written when the object file is missing or empty.
    def self.write(filename : String, bitcode_hash : String, list_of_referenced_names : Array(String),
                   list_of_exports : Array(String), object_filename : String) : Nil
      File.delete?(filename)
      object_stamp = CachedObjectRecord::FileStamp.of?(object_filename)
      return unless object_stamp && object_stamp.byte_size > 0

      record = new(bitcode_hash, list_of_referenced_names, list_of_exports, object_stamp)
      # Renamed into place: a reader finds a whole record or none.
      temporary_filename = "#{filename}.#{Process.pid}.tmp"
      File.write(temporary_filename, record.to_json)
      File.rename(temporary_filename, filename)
    end

    # Whether this record describes the object file *object_filename*, built
    # from bitcode with the hash *bitcode_hash*.
    def describes?(bitcode_hash : String?, object_filename : String) : Bool
      return false unless bitcode_hash == @bitcode_hash

      object_stamp = CachedObjectRecord::FileStamp.of?(object_filename)
      !object_stamp.nil? && object_stamp.byte_size > 0 && object_stamp == @object_stamp
    end
  end
end
