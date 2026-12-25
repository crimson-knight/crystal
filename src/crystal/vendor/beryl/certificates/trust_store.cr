require "./certificate"

module Crystal::Beryl::Certificates
  # The certificates a verifier trusts as the ends of paths (trust anchors).
  #
  # ```
  # Crystal::Beryl::Certificates::TrustStore.mozilla                          # the pinned Mozilla root set
  # Crystal::Beryl::Certificates::TrustStore.system                           # the operating system's bundle
  # Crystal::Beryl::Certificates::TrustStore.from_pem(File.read("ca.pem"))    # an application's own CA
  # Crystal::Beryl::Certificates::TrustStore.from_directory("/etc/ssl/certs") # an OpenSSL-style directory
  # ```
  #
  # `mozilla` is the Mozilla root set with the Websites trust bit, from the
  # CCADB report `IncludedRootsPEMTxt?TrustBitsInclude=Websites`, compiled
  # into Beryl and pinned by sha256 (`MOZILLA_ROOTS_SHA256`), so verdicts are
  # the same on every machine and change only with a Beryl release. Mozilla's
  # per-root "distrust for TLS after" dates are not applied.
  class TrustStore
    # The sha256 of `data/mozilla_root_certificates.pem`, checked by a spec.
    MOZILLA_ROOTS_SHA256 = "4d5d68b49a30f7a28efb573a9dce4fbe54a91dd99cf53419fbf783638e39b852"
    # When the root set was taken from the CCADB.
    MOZILLA_ROOTS_RETRIEVED = "2026-11-23"

    MOZILLA_ROOTS_PEM = {{ read_file("#{__DIR__}/data/mozilla_root_certificates.pem") }}

    # The bundles `system` reads, first one found wins: Debian and Ubuntu,
    # Fedora and RHEL, openSUSE, then Alpine and macOS (where the file
    # trails the keychain; see `system`).
    LIST_OF_SYSTEM_BUNDLE_PATHS = [
      "/etc/ssl/certs/ca-certificates.crt",
      "/etc/pki/tls/certs/ca-bundle.crt",
      "/etc/ssl/ca-bundle.pem",
      "/etc/ssl/cert.pem",
    ]

    getter list_of_certificates : Array(Certificate)
    @by_subject : Hash(Bytes, Array(Certificate))

    def initialize(list_of_certificates : Enumerable(Certificate))
      @list_of_certificates = list_of_certificates.to_a.uniq
      @by_subject = Hash(Bytes, Array(Certificate)).new
      @list_of_certificates.each do |certificate|
        (@by_subject[certificate.subject.encoded] ||= [] of Certificate) << certificate
      end
    end

    class_getter mozilla : TrustStore { from_pem(MOZILLA_ROOTS_PEM) }

    # The environment variable that names a PEM bundle to use in place of
    # the operating system's, as OpenSSL and Go read it.
    SYSTEM_BUNDLE_OVERRIDE_VARIABLE = "SSL_CERT_FILE"

    # The trust anchors in the operating system's bundle (see
    # `LIST_OF_SYSTEM_BUNDLE_PATHS`), or in the file `SSL_CERT_FILE` names
    # when it is set, as OpenSSL's default paths and Go's `crypto/x509`
    # honor it. Raises `Error` when no bundle is found.
    #
    # On macOS the keychain, not `/etc/ssl/cert.pem`, holds the roots the
    # system trusts, and the file falls behind it: on macOS 27.2.1 it lacks
    # SSL.com TLS ECC Root CA 2022 and AAA Certificate Services, so a
    # server whose chain ends there (www.example.com in November 2026) would
    # be refused. So on macOS, unless `SSL_CERT_FILE` is set, `system` is
    # that file joined with the pinned Mozilla set (`mozilla`).
    def self.system : TrustStore
      bundle = from_pem(File.read(system_bundle_path))
      return bundle unless joins_mozilla_roots_to_the_system_bundle?
      TrustStore.new(bundle.list_of_certificates + mozilla.list_of_certificates)
    end

    # Whether `system` adds the pinned Mozilla set to the bundle it reads:
    # on macOS when `SSL_CERT_FILE` is not set.
    def self.joins_mozilla_roots_to_the_system_bundle? : Bool
      {% if flag?(:darwin) %}
        ENV[SYSTEM_BUNDLE_OVERRIDE_VARIABLE]?.presence.nil?
      {% else %}
        false
      {% end %}
    end

    # The bundle `system` reads: the file `SSL_CERT_FILE` names when it is
    # set and not empty, else the first of `LIST_OF_SYSTEM_BUNDLE_PATHS`
    # that exists.
    def self.system_bundle_path : String
      if override = ENV[SYSTEM_BUNDLE_OVERRIDE_VARIABLE]?.presence
        raise Error.new("#{SYSTEM_BUNDLE_OVERRIDE_VARIABLE} names #{override}, which does not exist") unless File.exists?(override)
        return override
      end
      path = LIST_OF_SYSTEM_BUNDLE_PATHS.find { |candidate| File.exists?(candidate) }
      raise Error.new("no system certificate bundle found at #{LIST_OF_SYSTEM_BUNDLE_PATHS.join(", ")}") unless path
      path
    end

    # The certificates in the PEM *text*, up to *largest_text_bytesize* bytes
    # (defaults to `Encoding::PEM::LARGEST_TEXT_BYTESIZE`, 4 MiB). A block
    # that is not a certificate Beryl can read is skipped (system bundles hold
    # a few with old encodings), and logged at debug level. Raises `Error`
    # when *largest_text_bytesize* is 0 or above `Int32::MAX` (the largest
    # String), and `MalformedCertificate` when the PEM text is malformed or
    # exceeds *largest_text_bytesize*.
    def self.from_pem(text : String, *, largest_text_bytesize : UInt32 = Encoding::PEM::LARGEST_TEXT_BYTESIZE.to_u32) : TrustStore
      check_byte_limit("largest_text_bytesize", largest_text_bytesize)
      TrustStore.new(certificates_from_pem(text, largest_text_bytesize))
    end

    # The most hashed certificate entries `from_directory` reads from one
    # directory. Debian's `/etc/ssl/certs` and Android's
    # `/system/etc/security/cacerts` each hold about 150 hashed entries.
    LARGEST_DIRECTORY_FILE_COUNT = 1_024_u16
    # The largest certificate file `from_directory` reads, 1 MiB: a bundle
    # of every root, such as Debian's `ca-certificates.crt`, is about 250 KB.
    LARGEST_DIRECTORY_FILE_BYTESIZE = 1_048_576_u32
    # The most bytes `from_directory` reads from one directory, 16 MiB.
    LARGEST_DIRECTORY_TOTAL_BYTESIZE = 16_777_216_u32

    # :nodoc:
    # The payload buffer `read_bounded_file` starts with when the open file
    # reports fewer bytes; it doubles from here, never past the read limit.
    READ_CHUNK_BYTESIZE = 4_096_u32

    # The certificates in the OpenSSL-style hashed directory at *path*, as
    # OpenSSL's `SSL_CERT_DIR` / `CApath` (`c_rehash` and `openssl rehash`)
    # lays one out: only the hashed entries (`5ad8a5d6.0`, eight lowercase hex
    # digits, a dot, and one or more decimal digits), in order of file name.
    # Unhashed files such as stray `*.pem` or `*.crt` files, a `README`, or a
    # CRL (`5ad8a5d6.r0`) are not opened, so a retired unhashed `.pem` left in
    # the directory is never trusted. Unlike OpenSSL's on-demand lookup by
    # legacy subject-name hash, Beryl loads every hashed entry up front and
    # indexes trust anchors by their full DER subject `DistinguishedName`.
    #
    # For entries the PEM decoder accepts, joining the files with `"\n"` in
    # name order gives the same anchors as
    # `from_pem(joined, largest_text_bytesize: Math.max(1, joined.bytesize).to_u32)`
    # when the joined text fits in a String. The default limit suffices up
    # to 4 MiB. An empty directory gives the same store as `from_pem("")`.
    # An anchor named by multiple links is held once.
    #
    # A malformed PEM block or one exceeding `Encoding::PEM::LARGEST_BASE64_BYTESIZE`
    # discards the entire file, including earlier anchors. If PEM decoding
    # succeeds but an individual certificate cannot be parsed, only that
    # anchor is skipped. Both cases log a `MalformedCertificate` naming the
    # file at debug level. The file still counts against the byte limits.
    #
    # A symlink from a hashed name is followed wherever it leads.
    # Debian's `/etc/ssl/certs` links hashed names into
    # `/usr/share/ca-certificates`, and whoever can place a hashed link in the
    # directory can as well place a certificate there. File permissions are
    # the operating system's: an entry this process may not open is skipped.
    #
    # Each hashed entry is opened before it is examined, without waiting (so a
    # FIFO swapped in after the directory was listed cannot hang the reader),
    # and the type is taken from the open file. Unopenable entries and
    # nonregular files are skipped and logged at debug level.
    #
    # The limits: *largest_file_count* accepts 1 through `UInt16::MAX`,
    # *largest_file_bytesize* 1 through `Int32::MAX` (the largest String), and
    # *largest_total_bytesize* 1 through `UInt32::MAX`.
    #
    # Raises `Error` when a limit is outside its range, when *path* contains
    # an embedded null byte or is not a readable directory, when a read ends
    # before the size reported by the open descriptor, when the directory
    # holds more than *largest_file_count* hashed entries, when one of them is
    # larger than *largest_file_bytesize*, or when together they pass
    # *largest_total_bytesize*. Both byte limits are checked against the open
    # file's reported size before reading and again while reading, without
    # descriptor read buffering, so a file that grows cannot be read past them.
    def self.from_directory(path : String, *,
                            largest_file_count : UInt16 = LARGEST_DIRECTORY_FILE_COUNT,
                            largest_file_bytesize : UInt32 = LARGEST_DIRECTORY_FILE_BYTESIZE,
                            largest_total_bytesize : UInt32 = LARGEST_DIRECTORY_TOTAL_BYTESIZE) : TrustStore
      raise Error.new("largest_file_count must be at least 1, not 0") if largest_file_count == 0
      check_byte_limit("largest_file_bytesize", largest_file_bytesize)
      raise Error.new("largest_total_bytesize must be at least 1, not 0") if largest_total_bytesize == 0
      if path.includes?('\0')
        raise Error.new("cannot read the certificate directory: path contains a null byte")
      end
      directory = Path.new(path)
      list_of_names = list_of_certificate_file_names(directory, largest_file_count)
      list_of_certificates = [] of Certificate
      # Never above largest_total_bytesize: each read is bounded by what remains.
      total_bytesize = 0_u32
      list_of_names.each do |name|
        path_of_entry = directory / name
        text = read_certificate_file(directory, path_of_entry, largest_file_bytesize, largest_total_bytesize - total_bytesize, largest_total_bytesize)
        next unless text
        total_bytesize += text.bytesize
        begin
          list_of_certificates.concat(certificates_from_pem(text, largest_file_bytesize, path_of_entry))
        rescue error : MalformedCertificate
          log_skipped_certificate(error, path_of_entry, whole_file: true)
        end
      end
      TrustStore.new(list_of_certificates)
    end

    # A String holds at most `Int32::MAX` bytes, so a byte limit for text
    # takes 1 through that.
    private def self.check_byte_limit(name : String, limit : UInt32) : Nil
      raise Error.new("#{name} must be at least 1, not 0") if limit == 0
      if limit > Int32::MAX
        raise Error.new("#{name} must be at most #{Int32::MAX}, not #{limit}")
      end
    end

    # The names in *directory* that `from_directory` reads, sorted. Stops
    # at the first name past *largest_file_count*, so a huge directory is
    # not listed whole.
    private def self.list_of_certificate_file_names(directory : Path, largest_file_count : UInt16) : Array(String)
      list_of_names = [] of String
      begin
        Dir.each_child(directory) do |name|
          next unless certificate_file_name?(name)
          list_of_names << name
          if list_of_names.size > largest_file_count
            raise Error.new("#{directory} holds more than #{largest_file_count} certificate files")
          end
        end
      rescue error : File::Error
        raise Error.new("cannot read the certificate directory #{directory}: #{error.message}")
      end
      list_of_names.sort!
    end

    # *largest_text_bytesize* has been checked to fit in Int32, the type the
    # PEM reader takes.
    private def self.certificates_from_pem(text : String, largest_text_bytesize : UInt32, path : Path? = nil) : Array(Certificate)
      list_of_certificates = [] of Certificate
      Encoding::PEM.decode_blocks(text, largest_text_bytesize: largest_text_bytesize.to_i32).each do |block|
        next unless block.label == "CERTIFICATE"
        begin
          list_of_certificates << Certificate.new(block.bytes)
        rescue error : MalformedCertificate
          log_skipped_certificate(error, path, whole_file: false)
        end
      end
      list_of_certificates
    rescue error : Encoding::Error
      raise MalformedCertificate.new("the PEM text is malformed: #{error.message}", cause: error)
    end

    private def self.log_skipped_certificate(error : MalformedCertificate, path : Path?, *, whole_file : Bool) : Nil
      if path
        diagnostic = MalformedCertificate.new("#{path}: #{error.message}", cause: error)
        action = whole_file ? "skipped" : "skipped a trust anchor in"
        Log.debug(exception: diagnostic) { "#{action} #{diagnostic.message}" }
      else
        Log.debug { "skipped a trust anchor that does not parse: #{error.message}" }
      end
    end

    private def self.certificate_file_name?(name : String) : Bool
      hashed_certificate_name?(name)
    end

    # Whether *name* is a hashed entry `c_rehash` and `openssl rehash` write:
    # eight lowercase hex digits of the subject hash, a dot, and one or more
    # decimal digits (`*.r0` names are CRLs and are not read). Checked on raw
    # bytes so `Crystal::Beryl::Certificates` stays free of `Regex` and PCRE2.
    private def self.hashed_certificate_name?(name : String) : Bool
      return false if name.bytesize < 10
      bytes = name.to_slice
      return false unless bytes[8] == '.'.ord
      8.times do |index|
        byte = bytes[index]
        is_hex = (byte >= '0'.ord && byte <= '9'.ord) || (byte >= 'a'.ord && byte <= 'f'.ord)
        return false unless is_hex
      end
      (9...bytes.size).each do |index|
        byte = bytes[index]
        return false unless byte >= '0'.ord && byte <= '9'.ord
      end
      true
    end

    # The text at *path* in *directory*, following links, or nil (logged) when
    # it cannot be opened or is not a regular file. The open descriptor's
    # size is converted once here; `read_bounded_file` enforces the limits.
    private def self.read_certificate_file(directory : Path,
                                           path : Path,
                                           largest_file_bytesize : UInt32,
                                           remaining_total_bytesize : UInt32,
                                           largest_total_bytesize : UInt32) : String?
      file = open_without_waiting(path)
      return unless file
      begin
        file_status = file.info
        unless file_status.file?
          Log.debug { "skipped #{path}: it is a #{file_status.type.to_s.downcase}, not a regular file" }
          return
        end
        # A regular file's size is never negative.
        reported_size = file_status.size.to_u64
        read_bounded_file(file, directory, path, reported_size, largest_file_bytesize, remaining_total_bytesize, largest_total_bytesize)
      rescue error : IO::Error
        raise Error.new("cannot read the certificate file #{path}: #{error.message}")
      ensure
        file.close
      end
    end

    # :nodoc:
    # Reads *file* up to the read limit, the smaller of *largest_file_bytesize*
    # and *remaining_total_bytesize*, with read buffering disabled on the
    # descriptor first so the kernel read cannot advance past it.
    #
    # The payload buffer starts at *reported_size* or `READ_CHUNK_BYTESIZE`,
    # whichever is larger, capped at the read limit. When the buffer is full
    # one byte is probed: end of file finishes the read; otherwise the probed
    # byte is refused if the buffer already holds the read limit, and else
    # the buffer doubles (capped at the read limit) and the probed byte is
    # stored at the next index. A read that ends before *reported_size* bytes
    # is refused, so a truncated file never yields a shorter valid prefix.
    # Peak memory is under twice the read limit plus the returned String.
    def self.read_bounded_file(file : IO::FileDescriptor,
                               directory : Path,
                               path : Path,
                               reported_size : UInt64,
                               largest_file_bytesize : UInt32,
                               remaining_total_bytesize : UInt32,
                               largest_total_bytesize : UInt32) : String
      if reported_size > largest_file_bytesize
        raise Error.new("#{path} has #{reported_size} bytes; the limit for a certificate file is #{largest_file_bytesize}")
      end
      if reported_size > remaining_total_bytesize
        raise Error.new("the certificate files in #{directory} pass #{largest_total_bytesize} bytes together")
      end
      file.read_buffering = false
      # At most largest_file_bytesize, which check_byte_limit kept within Int32.
      read_limit = Math.min(largest_file_bytesize, remaining_total_bytesize)
      capacity = Math.min(Math.max(reported_size.to_u32, READ_CHUNK_BYTESIZE), read_limit)
      buffer = Bytes.new(capacity.to_i32)
      bytes_read = 0_u32
      extra = uninitialized UInt8[1]
      loop do
        if bytes_read == buffer.size
          break if file.read(extra.to_slice) == 0
          if bytes_read == read_limit
            raise_read_overflow(directory, path, largest_file_bytesize, remaining_total_bytesize, largest_total_bytesize)
          end
          grown = Bytes.new(Math.min(bytes_read.to_u64 * 2, read_limit.to_u64).to_i32)
          grown.copy_from(buffer.to_unsafe, buffer.size)
          buffer = grown
          buffer[bytes_read] = extra[0]
          bytes_read += 1
        else
          chunk = file.read(buffer[bytes_read, buffer.size - bytes_read])
          break if chunk == 0
          bytes_read += chunk
        end
      end
      if bytes_read < reported_size
        raise Error.new("#{path} shrank from #{reported_size} to #{bytes_read} bytes while it was read")
      end
      String.new(buffer[0, bytes_read])
    end

    private def self.raise_read_overflow(directory : Path,
                                         path : Path,
                                         largest_file_bytesize : UInt32,
                                         remaining_total_bytesize : UInt32,
                                         largest_total_bytesize : UInt32) : NoReturn
      if largest_file_bytesize <= remaining_total_bytesize
        raise Error.new("#{path} grew past #{largest_file_bytesize} bytes while it was read")
      end
      raise Error.new("the certificate files in #{directory} pass #{largest_total_bytesize} bytes together")
    end

    # Opens *path* for reading, following links, or returns nil (logged)
    # when it cannot be opened. On Unix the open does not wait
    # (`O_NONBLOCK`), so a FIFO with no writer cannot hang it; a regular
    # file reads the same either way.
    private def self.open_without_waiting(path : Path) : IO::FileDescriptor?
      {% if flag?(:unix) %}
        descriptor = LibC.open(path.to_s.check_no_null_byte, LibC::O_RDONLY | LibC::O_NONBLOCK | LibC::O_CLOEXEC)
        if descriptor < 0
          error_message = Errno.value.message
          Log.debug { "skipped #{path}: #{error_message}" }
          return nil
        end
        IO::FileDescriptor.new(descriptor)
      {% else %}
        begin
          File.new(path)
        rescue error : File::Error
          Log.debug { "skipped #{path}: #{error.message}" }
          nil
        end
      {% end %}
    end

    # The anchors whose subject is *name*.
    def list_of_anchors_named(name : DistinguishedName) : Array(Certificate)
      @by_subject[name.encoded]? || [] of Certificate
    end

    def includes?(certificate : Certificate) : Bool
      list_of_anchors_named(certificate.subject).includes?(certificate)
    end

    def size : Int32
      @list_of_certificates.size
    end
  end
end
