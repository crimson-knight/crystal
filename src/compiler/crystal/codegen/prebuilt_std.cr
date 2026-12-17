require "base64"
require "io/sized"
require "crystal/digest/sha256"

module Crystal
  # A pinned, self-contained release bundle. As in the scaffold cache, the
  # caller supplies the trusted manifest digest separately. A single bounded
  # read keeps the verified bytes identical to the ones eventually linked.
  class PrebuiltStd
    class Refusal < CompilerError
    end

    FORMAT = 1_u8
    LIMIT  = 16_u32 * 1024 * 1024
    UNITS  = {"utf8", "sha1"}

    record Key, compiler_commit : String, compiler_sha256 : String,
      target_triple : String, flags_sha256 : String, llvm_version : String

    struct Key
      include JSON::Serializable
      include JSON::Serializable::Strict

      def verify(expected : Key) : Nil
        raise Refusal.new("compiler commit mismatch") unless compiler_commit == expected.compiler_commit && compiler_commit.matches?(/\A[0-9a-f]{40}\z/)
        raise Refusal.new("compiler SHA256 mismatch") unless compiler_sha256 == expected.compiler_sha256 && compiler_sha256.matches?(/\A[0-9a-f]{64}\z/)
        raise Refusal.new("target triple mismatch") unless target_triple == expected.target_triple && !target_triple.empty?
        raise Refusal.new("flags mismatch") unless flags_sha256 == expected.flags_sha256 && flags_sha256.matches?(/\A[0-9a-f]{64}\z/)
        raise Refusal.new("LLVM version mismatch") unless llvm_version == expected.llvm_version && !llvm_version.empty?
      end
    end

    # The LLVM names in the partition record are byte strings. Preserve
    # them even when an identifier does not round-trip through UTF-8.
    record Unit, label : String, bitcode_hash : String, sha256 : String,
      payload : String, references : Array(String), exports : Array(String)

    struct Unit
      include JSON::Serializable
      include JSON::Serializable::Strict

      def self.capture(label : String, path : String, record : PartitionObjectRecord) : Unit
        raise Refusal.new("stale #{label} object") unless record.describes?(record.bitcode_hash, path)
        bytes = PrebuiltStd.read_file(path)
        new(label, record.bitcode_hash, Digest::SHA256.hexdigest(bytes), Base64.strict_encode(bytes),
          record.list_of_referenced_names.map { |symbol| Base64.strict_encode(symbol) },
          record.list_of_exports.map { |symbol| Base64.strict_encode(symbol) })
      end

      def object_bytes : Bytes
        bytes = Base64.decode(payload)
        raise Refusal.new("#{label} object SHA256 mismatch") unless !bytes.empty? && Digest::SHA256.hexdigest(bytes) == sha256
        bytes
      end

      def list_of_references : Array(String)
        references.map { |symbol| Base64.decode_string(symbol) }
      end

      def list_of_exports : Array(String)
        exports.map { |symbol| Base64.decode_string(symbol) }
      end
    end

    record Manifest, format_version : UInt8, key : Key, list_of_units : Array(Unit)

    struct Manifest
      include JSON::Serializable
      include JSON::Serializable::Strict

      def self.verify(raw : String, pin : String?, expected : Key) : Manifest
        raise Refusal.new("missing manifest SHA256") unless pin && !pin.empty?
        raise Refusal.new("manifest size out of range") unless 0 < raw.bytesize <= LIMIT
        raise Refusal.new("manifest SHA256 mismatch") unless Digest::SHA256.hexdigest(raw) == pin
        manifest = from_json(raw)
        raise Refusal.new("unsupported manifest format") unless manifest.format_version == FORMAT && manifest.to_json == raw
        manifest.key.verify(expected)
        labels = manifest.list_of_units.map(&.label)
        raise Refusal.new("invalid unit roster") if labels.empty? || labels != labels.uniq || !labels.all? { |label| UNITS.includes?(label) }
        manifest.list_of_units.each do |unit|
          raise Refusal.new("invalid bitcode hash") unless unit.bitcode_hash.matches?(/\A[0-9a-f]{64}\z/)
          unit.object_bytes
          unit.list_of_references
          unit.list_of_exports
        end
        manifest
      rescue ex : JSON::ParseException | Base64::Error
        raise Refusal.new("malformed manifest: #{ex.message}")
      end
    end

    def self.read_file(path : String) : String
      file_info = File.info(path, follow_symlinks: false)
      raise Refusal.new("expected a regular file") unless file_info.file?
      raise Refusal.new("file size out of range") unless 0 < file_info.size <= LIMIT
      File.open(path, "rb") do |file|
        raise Refusal.new("changed file") unless file_info.same_file?(file.info)
        contents = IO::Sized.new(file, LIMIT + 1).gets_to_end
        raise Refusal.new("changed file size") unless contents.bytesize == file_info.size
        contents
      end
    end

    # Only this immutable snapshot crosses the release-stage exec boundary.
    # The recipient always recomputes the bitcode and live export set.
    class Plan
      include JSON::Serializable

      getter list_of_units = [] of Unit
      getter export_directory : String?
      getter key : Key?
      getter list_of_labels = [] of String

      def initialize(@export_directory : String?, @key : Key?)
      end

      def load(directory : String, pin : String?, expected : Key, errors : IO) : Nil
        @list_of_units.clear
        path = File.join(directory, "manifest.json")
        manifest = Manifest.verify(PrebuiltStd.read_file(path), pin, expected)
        @list_of_labels.each do |label|
          unless manifest.list_of_units.any? { |unit| unit.label == label }
            errors.puts "prebuilt std: #{label} absent from package, rebuilding"
          end
        end
        manifest.list_of_units.each do |unit|
          if !@list_of_labels.includes?(unit.label)
            errors.puts "prebuilt std: #{unit.label} missing or ineligible, rebuilding"
          elsif unit.exports.empty?
            errors.puts "prebuilt std: #{unit.label} has no live exports, rebuilding"
          else
            @list_of_units << unit
          end
        end
      rescue ex : Refusal | IO::Error
        errors.puts "prebuilt std: #{ex.message}, rebuilding"
      end

      # Seeds only an object whose freshly generated input already matches.
      # The ordinary partition reader and final export comparison retain
      # authority over what reaches the link.
      def seed(label : String, input : String?, object_path : String, record_path : String, errors : IO) : Unit?
        # A prior import may have left a matching local record. Revoke it
        # before deciding eligibility, even if this build has identical IR.
        File.delete?(record_path)
        return unless entry = @list_of_units.find { |unit| unit.label == label }
        if input != entry.bitcode_hash
          errors.puts "prebuilt std: #{label} bitcode changed, rebuilding"
          return
        end
        temporary = "#{object_path}.#{Random::Secure.hex(12)}.tmp"
        begin
          File.write(temporary, entry.object_bytes)
          File.rename(temporary, object_path)
          PartitionObjectRecord.write(record_path, entry.bitcode_hash, entry.list_of_references, entry.list_of_exports, object_path)
          entry
        ensure
          File.delete?(temporary)
        end
      end

      def export(list_of_entries : Array(Unit), errors : IO) : Nil
        return unless directory = @export_directory
        return unless expected = @key
        # Hardware dispatch can leave a valid object header but no live
        # implementation. Only a slot called by another partition is useful.
        list_of_live_units = list_of_entries.reject do |unit|
          errors.puts "prebuilt std: #{unit.label} has no live exports, omitting" if unit.exports.empty?
          unit.exports.empty?
        end
        raise Refusal.new("no eligible std units") if list_of_live_units.empty?
        raw = Manifest.new(FORMAT, expected, list_of_live_units).to_json
        pin = Digest::SHA256.hexdigest(raw)
        Manifest.verify(raw, pin, expected)
        Dir.mkdir(directory, 0o700)
        File.write(File.join(directory, "manifest.json"), raw)
        errors.puts "prebuilt std: exported #{list_of_live_units.size} units, manifest SHA256 #{pin}"
      end
    end

    # Tracks resolved declarations, including macro expansions and explicit
    # receivers such as `def String.example`. A type can be declared on either
    # side of its standard library declaration.
    class Dependencies
      @standard = Set(String).new
      @external = Set(String).new
      @list_of_dependencies = {} of String => Set(String)
      @blocked = {} of String => String

      def initialize(@prefix : String)
      end

      def declaration(type : Type, location : Location?) : Nil
        filename = location.try(&.original_filename)
        key = type.instance_type.to_s(generic_args: false)
        if filename && filename.starts_with?(@prefix)
          @standard.add(key)
        else
          @external.add(key)
        end
      end

      # Def#mangled_name uses the ELF escape on Linux so the linker sees
      # one ordinary symbol instead of a versioned symbol.
      SHA1_PREFIX     = "*Digest::SHA1@Crystal::Beryl::Crypto::Compatibility::SecureHashAlgorithm1#compress_with_portable_code<"
      ELF_SHA1_PREFIX = SHA1_PREFIX.gsub('@', Crystal::ELF_AT_SIGN_ESCAPE)

      def label_for(mangled : String, location : Location?) : String?
        # The source and receiver both have to match. Generic extensions,
        # the app's own specializations and synthetic helpers stay local.
        if mangled.starts_with?("*Crystal::Mica::Core::UTF8::")
          return unless location.try(&.original_filename) == "#{@prefix}crystal/mica/core/utf8.cr"
          if mangled.matches?(/\A\*Crystal::Mica::Core::UTF8::(valid_from\?|valid_in_two_streams\?|finish_stream\?)</)
            "utf8"
          end
        elsif mangled.starts_with?(SHA1_PREFIX) || mangled.starts_with?(ELF_SHA1_PREFIX)
          return unless location.try(&.original_filename) == "#{@prefix}crystal/vendor/beryl/crypto/compatibility/secure_hash_algorithm_1.cr"
          "sha1"
        end
      end

      def record_walk(label : String, walk : IrSkip::Walk) : Nil
        dependencies = @list_of_dependencies[label] ||= Set(String).new
        if label == "sha1"
          dependencies.add("Crystal::Beryl::Crypto::Compatibility::SecureHashAlgorithm1")
          dependencies.add("Crystal::Beryl::Crypto::V1::BlockHashFunction")
        end
        unless walk.keyable?
          @blocked[label] ||= "incomplete dependency information (#{walk.blocker})"
        end
        walk.list_of_types.each { |type| dependencies.add(type.instance_type.to_s(generic_args: false)) }
        walk.list_of_callees.each do |callee, receiver|
          dependencies.add(receiver.instance_type.to_s(generic_args: false))
          dependencies.add(callee.original_owner.instance_type.to_s(generic_args: false))
        end
        walk.list_of_consts.each { |constant| dependencies.add(constant.namespace.to_s(generic_args: false)) }
      end

      def select_units(plan : Plan, errors : IO) : Nil
        plan.list_of_labels.clear
        plan.list_of_units.clear
        UNITS.each do |label|
          next unless dependencies = @list_of_dependencies[label]?
          reason = @blocked[label]?
          @external.each do |key|
            next unless @standard.includes?(key)
            if dependencies.any? { |dependency| dependency == key || dependency.starts_with?("#{key}::") }
              reason = "reopened or overridden #{key}"
              break
            end
          end
          if reason
            errors.puts "prebuilt std: #{label} #{reason}, rebuilding"
          else
            plan.list_of_labels << label
          end
        end
      end
    end
  end

  class Program
    property std_dependencies : PrebuiltStd::Dependencies?
  end
end

class Crystal::Compiler
  property std_environment = [] of String?

  # This cache owns only the standard library partitions. An application's
  # shard.lock and local numbering stay with the application. The exact
  # partition input and the exported names are checked again in both waves.
  private def prepare_std_units(dependencies : PrebuiltStd::Dependencies, bitcode_flags : String) : PrebuiltStd::Plan
    return PrebuiltStd::Plan.new(nil, nil) unless @std_import || @std_export
    commit = Config.build_commit
    raise PrebuiltStd::Refusal.new("full compiler commit required") unless commit && commit.matches?(/\A[0-9a-f]{40}\z/)
    executable = Process.executable_path || raise PrebuiltStd::Refusal.new("missing compiler executable")
    binary_hash = File.open(executable) { |file| Digest::SHA256.hexdigest(file) }
    settings = {
      bitcode_flags, effective_mcpu, @mattr, @mcmodel.to_s, optimization_mode.to_s,
      debug.value, frame_pointers.to_s, @dsymutil, @module_segment_instructions, @link_flags,
      static?, shared?, cross_compile?, wasm_names?, prelude, @flags.sort,
      @std_environment,
    }
    key = PrebuiltStd::Key.new(commit, binary_hash, @codegen_target.to_s,
      Digest::SHA256.hexdigest(settings.to_json), LibLLVM::VERSION.to_s)
    plan = PrebuiltStd::Plan.new(@std_export, key)
    dependencies.select_units(plan, stderr)
    if directory = @std_import
      plan.load(directory, @std_pin, key, stderr)
    end
    plan
  rescue ex : PrebuiltStd::Refusal | IO::Error
    raise CompilerError.new("Cannot export prebuilt std: #{ex.message}") if @std_export
    stderr.puts "prebuilt std: #{ex.message}, rebuilding"
    PrebuiltStd::Plan.new(nil, nil)
  end
end
