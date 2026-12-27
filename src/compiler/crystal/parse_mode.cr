# crystal: strict

module Crystal
  # Names the facts a build must prove before changing its parsing policy,
  # reusing a result or publishing it after the link.
  module ParseRules
    ROUTE = {
      :build       => "Only the build command changes its default.",
      :file        => "The request has one file on disk.",
      :output      => "The output is an ordinary executable.",
      :incremental => "Only an incremental build changes its default.",
      :cache       => "The build uses its cache.",
      :debug       => "The build emits debug information at O0.",
      :native      => "The target is the host.",
      :prelude     => "The build uses the standard prelude.",
      :modules     => "The build uses ordinary multiple modules.",
      :one_shot    => "The request belongs to a single compiler process.",
      :snapshot    => "The request is independent of an inference snapshot.",
    }

    # The edit alphabet used to challenge a receipt, including paired moves.
    MOVES = {:add, :remove, :replace, :reorder, :rename, :move}

    REUSE = {
      :contents => "Every source contains the bytes that were parsed.",
      :shape    => "The saved output belongs to this parser mode.",
      :sources  => "The program sees the same declarations in the same order.",
      :macros   => "Macro inputs still match.",
      :linked   => "The executable and objects belong to this receipt.",
    }

    CAPACITY = {
      :present  => "A receipt names at least one source.",
      :entries  => "The input count fits the source budget.",
      :complete => "The receipt contains data.",
      :bytes    => "The receipt fits the byte budget.",
    }

    TICKET = {
      :width    => "The generation is exactly 32 bytes.",
      :encoding => "Only lowercase hexadecimal digits identify a request.",
    }

    PUBLISH = {
      :finished => "A failed attempt publishes nothing.",
      :current  => "Only the current request may publish.",
    }
  end

  # Chooses a parser for one native debug build. A nil selection keeps the
  # caller's existing policy and cache format.
  enum ParseMode : UInt8
    Ordered
    Eager

    # A missing observation has the same effect as a failed check.
    def self.accepts?(rules : Hash(Symbol, String), facts : Hash(Symbol, Bool)) : Bool
      rules.all? { |key, _| facts[key]? == true }
    end

    # Compares the ordered resolution, including origin and provider paths.
    def self.reusable?(saved : String?, requested : String, before : Array({String, String?, Array(String)}),
                       after : Array({String, String?, Array(String)}), saved_bytes : Hash(String, String), current_bytes : Hash(String, String), macros : Bool, linked : Bool) : Bool
      accepts?(ParseRules::REUSE, {:contents => saved_bytes == current_bytes, :shape => saved == requested, :sources => before == after, :macros => macros, :linked => linked})
    end

    # Preserves the exact environment switch, including the empty string.
    def self.select(facts : Hash(Symbol, Bool), override : String?) : self?
      return unless accepts?(ParseRules::ROUTE, facts)
      override.nil? || override == "0" ? Ordered : Eager
    end

    # Separates source position keys even when the source bytes agree.
    def identity : String
      ordered? ? "parse-v1:ordered|" : "parse-v1:eager|"
    end
  end

  # Stores external observations alongside the ordinary source fingerprints.
  # Macro values may be private, so only their digests reach disk.
  record ParseInputs, generation : String, source_digest : String, list_of_lookups : Array({String, String?, Array(String)}),
    environment : Hash(String, String?), files : Hash(String, String?), checks : Hash(String, Bool), collector_version : String? do
    include JSON::Serializable

    MAX_ENTRIES = 200_000_u32
    MAX_BYTES   = 64_u32 * 1024 * 1024

    # Only the literal query in gc/boehm.cr can be replayed. Cache data
    # never supplies a command or argument to a subprocess.
    COLLECTOR_QUERY = %(pkg-config "bdw-gc" --silence-errors --modversion || printf "0.0.0")

    # Replaces one ticket per source cache. A new ticket also distinguishes A-B-A.
    def self.begin_request(directory : String) : String
      generation = Random::Secure.hex(16)
      File.write(File.join(directory, "parse.request"), generation)
      generation
    end

    # Refuses a superseded completion under the output lock.
    def self.check_current(directory : String, generation : String?) : Nil
      return unless generation
      unless current?(directory, generation)
        raise CompilerError.new("incremental build superseded by another request")
      end
    end

    # Requires a complete nonce in the exact format issued by begin_request.
    def self.ticket?(generation : String) : Bool
      ParseMode.accepts?(ParseRules::TICKET, {:width => generation.bytesize == 32, :encoding => generation.matches?(/\A[0-9a-f]+\z/)})
    end

    # A lost or malformed ticket has no owner.
    def self.current?(directory : String, generation : String) : Bool
      path = File.join(directory, "parse.request")
      ticket?(generation) && File.info(path).size == 32 && File.read(path) == generation
    rescue IO::Error
      false
    end

    # Checks the completed link and the current ticket together before publication.
    def self.publish?(directory : String, generation : String) : Bool
      ParseMode.accepts?(ParseRules::PUBLISH, {
        :finished => LinkRecord.read?(directory).try(&.parse_generation) == generation,
        :current  => current?(directory, generation),
      })
    end

    # Checks the serialized bounds before admitting a receipt.
    def self.fits?(entries : UInt32, bytes : UInt64) : Bool
      ParseMode.accepts?(ParseRules::CAPACITY, {:present => entries > 0, :entries => entries <= MAX_ENTRIES, :complete => bytes > 0, :bytes => bytes <= MAX_BYTES})
    end

    # Captures the results the resolver actually returned, including order.
    def self.capture(record : InferReuse::SourceRecord, generation : String, fingerprints : Hash(String, FileFingerprint)) : self?
      commands = record.output_by_command
      unless commands.empty?
        return unless commands.size == 1
        collector_version = commands[COLLECTOR_QUERY]? || return
      end
      return if record.list_of_requires.size > MAX_ENTRIES
      lookups = record.list_of_requires.map { |lookup| {lookup.filename, lookup.relative_to, lookup.list_of_found_files} }
      new(generation, Crystal::Digest::SHA256.hexdigest(fingerprints.to_json), lookups, record.env_value_by_name.transform_values { |value| digest(value) },
        record.content_by_read_file.transform_values { |value| digest(value) }, record.existence_by_checked_file, collector_version)
    end

    # Distinguishes an absent value from empty content.
    def self.digest(value : String?) : String?
      Crystal::Digest::SHA256.hexdigest(value) if value
    end

    # Checks earlier candidates as well as the files selected last time.
    def matches?(program : Program, saved : String?, requested : String, saved_bytes : Hash(String, String), current_bytes : Hash(String, String), macros : Bool, linked : Bool, current_environment : Hash(String, String)) : Bool
      return false if list_of_lookups.empty? || list_of_lookups.size > MAX_ENTRIES
      return false unless environment.all? { |key, hash| ParseInputs.digest(current_environment[key]?) == hash }
      return false unless checks.all? { |path, exists| File.exists?(path) == exists }
      return false unless files.all? { |path, hash| ParseInputs.digest(File.exists?(path) ? File.read(path) : nil) == hash }
      if expected = collector_version
        {% if flag?(:wasm32) %}
          return false
        {% else %}
          result = Process.capture_result("/bin/sh", "-c", COLLECTOR_QUERY)
          return false unless result.status.success? && result.output == expected
        {% end %}
      end
      resolved = list_of_lookups.map do |(path, origin, _)|
        found = program.find_in_path(path, origin) || return false
        {path, origin, found}
      end
      ParseMode.reusable?(saved, requested, list_of_lookups, resolved, saved_bytes, current_bytes, macros, linked)
    rescue CrystalPath::NotFoundError | IO::Error
      false
    end
  end
end
