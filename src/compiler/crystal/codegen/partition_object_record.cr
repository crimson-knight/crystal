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

    # LLVM symbol names are bytes. A string literal can give a promoted
    # global a non-UTF-8 name. JSON would replace those bytes and a reused
    # partition would stop requesting a definition it still links against.
    # Reserve a leading NUL for hex. Older records with a replacement
    # character are ambiguous, so rebuild them once.
    module SymbolName
      # Writes a symbol losslessly, including binary and NUL-prefixed names.
      def self.to_json(value : String, builder : JSON::Builder) : Nil
        if value.valid_encoding? && !value.starts_with?('\0') && !value.includes?(Char::REPLACEMENT)
          value.to_json(builder)
        else
          "\0#{value.to_slice.hexstring}".to_json(builder)
        end
      end

      # Reads a symbol or raises a parse error for ambiguous legacy names.
      def self.from_json(pull : JSON::PullParser) : String
        value = pull.read_string
        if encoded = value.lchop?('\0')
          bytes = encoded.hexbytes?
          pull.raise("Invalid encoded partition symbol") unless bytes && !bytes.empty?
          return String.new(bytes)
        end
        if !value.valid_encoding? || value.includes?(Char::REPLACEMENT)
          pull.raise("Lossy partition symbol")
        end
        value
      end
    end

    # The hash of the partition's unoptimized bitcode (`BitcodeHash.of_part`).
    getter bitcode_hash : String

    # The declarations the optimized partition used.
    @[JSON::Field(converter: JSON::ArrayConverter(Crystal::PartitionObjectRecord::SymbolName))]
    getter list_of_referenced_names : Array(String)

    # The promotions the partition kept external, in its order of promotions.
    @[JSON::Field(converter: JSON::ArrayConverter(Crystal::PartitionObjectRecord::SymbolName))]
    getter list_of_exports : Array(String)

    # The stamp of the partition's object file.
    getter object_stamp : CachedObjectRecord::FileStamp

    def initialize(@bitcode_hash, @list_of_referenced_names, @list_of_exports, @object_stamp)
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
