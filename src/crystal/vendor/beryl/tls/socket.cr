require "socket"
require "./client_handshake"
require "./server_handshake"
require "./fiber_stack_pages"

module Crystal::Beryl::TLS
  # A TLS 1.3 connection over another IO, shaped like
  # `OpenSSL::SSL::Socket`: an `IO` with `IO::Buffered`, and the same
  # accessors (`alpn_protocol`, `cipher`, `tls_version`, `hostname`,
  # `peer_certificate`).
  #
  # ```
  # tcp = TCPSocket.new("example.com", 443)
  # tls = Crystal::Beryl::TLS::Socket::Client.new(tcp, hostname: "example.com", sync_close: true)
  # tls << "GET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n"
  # tls.flush
  # tls.gets_to_end
  # ```
  #
  # Reads and writes may run in two fibers at once (one each). A failure
  # sends the alert the error names before it is raised.
  #
  # The socket keeps no `IO::Buffered` buffers of its own. Reads (`read`,
  # `peek`, `gets`) are served from the plaintext of the record last
  # opened, so `read_buffering?` has no effect. Writes gather, up to one
  # record's worth, in a buffer that starts at the size of the first write
  # and grows with what is written, and are sealed into a record at
  # `flush`, when that record is full, or at `close`.
  abstract class Socket < IO
    include IO::Buffered

    # Whether closing this socket closes the IO under it.
    property? sync_close : Bool
    # Whether reads and writes raise a TLS failure as `ConnectionFailed`
    # (an `IO::Error`) instead of the `TLS::Error` itself. A server that
    # treats `IO::Error` as the end of a connection, as `HTTP::Server`
    # does, then ends a failed handshake quietly; `Server` turns it on for
    # the sockets it accepts.
    property? is_raising_io_errors : Bool = false

    @outcome : HandshakeOutcome? = nil
    # The traffic secrets in use now; a KeyUpdate replaces one of them.
    @client_application_secret = Bytes.empty
    @server_application_secret = Bytes.empty
    # The plaintext of the record last opened that is not yet read: a
    # slice of the record layer's buffer.
    @read_buffer = Bytes.empty
    # Plaintext written and not yet sealed: the first
    # `@pending_plaintext_bytesize` bytes of the storage.
    @pending_plaintext_storage = Bytes.empty
    @pending_plaintext_bytesize = 0
    @handshake_mutex = Mutex.new
    # Reentrant: a failed write sends its alert while holding the lock.
    @write_mutex = Mutex.new(:reentrant)
    @key_update_times = Deque(Time::Instant).new
    @has_failed = false
    @is_key_update_owed = false
    @are_secrets_wiped = false
    @has_closed_write = false
    # How many KeyUpdates this end sent.
    getter sent_key_update_count : Int32 = 0

    protected def initialize(@io : IO, @sync_close : Bool, limits : Limits)
      @record_layer = RecordLayer.new(@io, limits)
      @limits = limits
    end

    # Returns the `IO` this TLS socket wraps for reading and writing records
    # (a `TCPSocket` for a network connection).
    #
    # Callers that enforce connection deadlines may shut down or close this
    # underlying transport directly without writing a `close_notify` alert:
    #
    # ```
    # if tcp = socket.io.as?(TCPSocket)
    #   tcp.read_timeout = 30.seconds
    # end
    # ```
    #
    # Reading from or writing to it directly while TLS records are in flight
    # corrupts the TLS stream.
    def io : IO
      @io
    end

    # The negotiated ALPN protocol, or nil.
    def alpn_protocol : String?
      handshake_outcome.alpn_protocol
    end

    # The IANA name of the negotiated suite, e.g. `TLS_AES_128_GCM_SHA256`.
    def cipher : String
      handshake_outcome.cipher_suite.to_s
    end

    # The negotiated suite.
    def cipher_suite : CipherSuite
      handshake_outcome.cipher_suite
    end

    # Always `"TLSv1.3"`, the string OpenSSL reports.
    def tls_version : String
      "TLSv1.3"
    end

    # Whether the session was resumed from a ticket.
    def resumed? : Bool
      handshake_outcome.resumed?
    end

    # Whether this connection's handshake negotiated algorithms aligned with
    # the CNSA 2.0 profile for TLS and nothing else: TLS_AES_256_GCM_SHA384,
    # ML-KEM-1024, mldsa87 in every CertificateVerify and ML-DSA-87 on every
    # certificate presented on the wire; or, resumed, a session that did,
    # with a fresh ML-KEM-1024 exchange. It reports negotiation alignment,
    # whether or not the context required the profile; certification and
    # formal validation are outside Beryl's scope.
    def meets_cnsa_2_profile? : Bool
      handshake_outcome.meets_cnsa_2_profile?
    end

    # Why `meets_cnsa_2_profile?` is false, or nil when it is true.
    def cnsa_2_profile_violation : String?
      handshake_outcome.cnsa_2_profile_violation
    end

    # The negotiated key exchange group.
    def group : NamedGroup?
      handshake_outcome.group
    end

    # Returns keying material exported from the connection (RFC 9846
    # §7.5), e.g. for channel binding. Raises `ConnectionClosed` (`IO::Error`
    # on a server closed before its handshake) once the connection closed
    # or failed, also when another thread closes it while the material is
    # derived.
    def export_keying_material(label : String, context : Bytes, bytesize : Int32) : Bytes
      outcome = handshake_outcome
      hash = outcome.cipher_suite.hash_algorithm
      material = derived_before_wipe { KeySchedule.export_keying_material(hash, outcome.exporter_master_secret, label, context, bytesize) }
      material || raise ConnectionClosed.new("the connection's secrets were wiped when it closed", AlertDescription::InternalError)
    end

    def local_address
      io = @io
      io.responds_to?(:local_address) ? io.local_address : nil
    end

    def remote_address
      io = @io
      io.responds_to?(:remote_address) ? io.remote_address : nil
    end

    def read_timeout
      io = @io
      io.responds_to?(:read_timeout) ? io.read_timeout : nil
    end

    def read_timeout=(timeout)
      io = @io
      io.read_timeout = timeout if io.responds_to?(:read_timeout=)
    end

    def write_timeout=(timeout)
      io = @io
      io.write_timeout = timeout if io.responds_to?(:write_timeout=)
    end

    # Sends a KeyUpdate and moves to the next sending key (§4.6.3). With
    # *request_peer_update* the peer is asked to update its key too.
    # Raises `IO::Error` after `close_write`: nothing follows close_notify
    # (§6.1).
    def update_keys(request_peer_update : Bool = false) : Nil
      check_write_open
      outcome = handshake_outcome
      @write_mutex.synchronize do
        check_write_open
        # After a failure the keys are wiped and nothing more is sent (§6.2).
        raise ConnectionClosed.new("the connection failed earlier", AlertDescription::InternalError) if @has_failed
        request = request_peer_update ? KeyUpdateRequest::UpdateRequested : KeyUpdateRequest::UpdateNotRequested
        # A KeyUpdate that does not reach the peer leaves the ends on
        # different keys: the connection fails with it.
        with_alert_on_failure { send_key_update(outcome, request) }
        @is_key_update_owed = false
      end
    end

    # Reads straight from the plaintext of the record last opened.
    def read(slice : Bytes) : Int32
      check_open
      unbuffered_read(slice)
    end

    # Returns the plaintext waiting to be read, reading the next record
    # when none is waiting; empty at the end of the stream.
    def peek : Bytes
      check_open
      with_io_errors { plaintext_waiting }
    end

    # How many decrypted application-data bytes this socket holds that no
    # read has taken yet: what is left of the record last opened, plus any
    # `IO::Buffered` read buffer. It never reads from the IO and never
    # blocks, so a connection pool can ask it before reusing a connection:
    # anything but 0 means the peer sent bytes the last exchange did not
    # read. Records received from the IO but not yet opened are not
    # counted; `#holds_unread_bytes?` covers those too.
    def count_of_unread_plaintext_bytes : Int32
      @in_buffer_rem.size + @read_buffer.size
    end

    # Whether any byte the peer sent waits in this socket unread: decrypted
    # application data (`#count_of_unread_plaintext_bytes` above 0), or
    # bytes the record layer already received from the IO and has not
    # opened yet (a whole record, or part of one). It never reads from the
    # IO and never blocks. A connection pool reuses a connection only when
    # this is false *and* the kernel receive queue of the underlying socket
    # is empty (for example `recv` with `MSG_PEEK | MSG_DONTWAIT` returning
    # `EAGAIN`); together the two checks mean no byte of a previous response
    # can reach the next request. This method never sees bytes still in the
    # kernel.
    def holds_unread_bytes? : Bool
      count_of_unread_plaintext_bytes > 0 || @record_layer.holds_unopened_bytes?
    end

    # :nodoc:
    def read_byte : UInt8?
      waiting = peek
      return nil if waiting.empty?
      @read_buffer += 1
      waiting[0]
    end

    # :nodoc:
    def skip(bytes_count : Int) : Nil
      remaining = bytes_count.to_i64
      while remaining > 0
        waiting = peek
        raise IO::EOFError.new if waiting.empty?
        count = Math.min(remaining, waiting.size.to_i64).to_i32
        @read_buffer += count
        remaining -= count
      end
    end

    # Gathers *slice* with what was written before it, sealing the
    # gathered plaintext into a record first when *slice* would not fit
    # in the same record.
    def write(slice : Bytes) : Nil
      check_open
      check_write_open
      return if slice.empty?
      return unbuffered_write(slice) if sync?
      largest_bytesize = @record_layer.largest_outgoing_fragment_bytesize
      if slice.size >= largest_bytesize
        write_pending_plaintext
        return unbuffered_write(slice)
      end
      write_pending_plaintext if @pending_plaintext_bytesize + slice.size > largest_bytesize
      @write_mutex.synchronize do
        # Checked under the lock: what is gathered after `close` or
        # `close_write` sealed the last of it would never be sent.
        check_open
        check_write_open
        append_pending_plaintext(slice, largest_bytesize)
      end
      flush if flush_on_newline? && slice.includes?('\n'.ord.to_u8)
    end

    # :nodoc:
    def write_byte(byte : UInt8) : Nil
      write(Slice.new(pointerof(byte), 1))
    end

    # Seals the gathered plaintext into a record and flushes the IO, both
    # under one take of the write lock. With nothing gathered it does nothing
    # until the handshake is done.
    def flush : self
      # Seals only plaintext gathered before the flush began: the handshake
      # ran outside the lock for it. Plaintext another fiber gathers while
      # this one waits on the lock waits for that fiber's own flush.
      has_gathered_plaintext = @pending_plaintext_bytesize > 0
      handshake_outcome if has_gathered_plaintext
      @write_mutex.synchronize do
        seal_pending_plaintext if has_gathered_plaintext
        flush_record_layer
      end
      self
    end

    # Ends this side of the connection and keeps the other open (RFC 8446
    # §6.1): seals and sends what was written, sends close_notify, then
    # shuts down the write side of the socket below when it is a
    # `::Socket`. The peer reads every record, then the end of the stream;
    # this side goes on reading until the peer sends its own close_notify
    # or closes, so a peer still sending is never answered with a reset.
    # A write after it raises `IO::Error`; `close` later sends no second
    # close_notify. Does nothing on a closed socket or a second call.
    #
    # ```
    # socket.print "last response"
    # socket.close_write
    # socket.gets_to_end # reads until the peer closes
    # socket.close
    # ```
    def close_write : Nil
      return if @closed || @has_closed_write
      begin
        write_pending_plaintext unless @has_failed
      ensure
        @write_mutex.synchronize do
          @has_closed_write = true
          @record_layer.write_alert(AlertLevel::Warning, AlertDescription::CloseNotify) if @outcome && !@has_failed
        end
        io = @io
        if io.is_a?(::Socket)
          begin
            io.close_write
          rescue IO::Error
            # The peer is gone already (a ::Socket::Error, or a closed
            # socket); reads report it.
          end
        end
      end
    end

    # Whether `close_write` has been called.
    def write_closed? : Bool
      @has_closed_write
    end

    # Seals the gathered plaintext, then closes as `unbuffered_close` does.
    def close : Nil
      write_pending_plaintext unless @closed || @has_failed
    ensure
      unbuffered_close
    end

    def unbuffered_read(slice : Bytes) : Int32
      with_io_errors { read_application_data(slice) }
    end

    def unbuffered_write(slice : Bytes) : Nil
      with_io_errors { write_application_data(slice) }
    end

    private def check_write_open : Nil
      raise IO::Error.new("Closed stream (the write side was closed)") if @has_closed_write
    end

    # :nodoc:
    #
    # The sizes of the buffers the connection holds, for the specs and
    # memory measurements.
    def buffer_bytesizes : NamedTuple(pending_plaintext: Int32, read: Int32, read_plaintext: Int32, write_record: Int32, write_scratch: Int32, handshake: Int32)
      {pending_plaintext: @pending_plaintext_storage.size}.merge(@record_layer.buffer_bytesizes)
    end

    private def read_application_data(slice : Bytes) : Int32
      return 0 if slice.empty?
      waiting = plaintext_waiting
      count = Math.min(slice.size, waiting.size)
      waiting[0, count].copy_to(slice)
      @read_buffer = waiting + count
      count
    end

    # The plaintext waiting to be read: what is left of the record last
    # opened, or the next record's once that is all read. Empty once the
    # peer sent close_notify. Plaintext already opened is still served
    # after a failure, as a read buffer would serve it.
    private def plaintext_waiting : Bytes
      return @read_buffer unless @read_buffer.empty?
      handshake_outcome
      raise ConnectionClosed.new("the connection failed earlier", AlertDescription::InternalError) if @has_failed
      while @read_buffer.empty?
        record = with_alert_on_failure { @record_layer.read_after_handshake }
        # A key wiped on another thread while it opened this record may
        # have opened it to anything, a close_notify included.
        raise_connection_over if secrets_wiped?
        return Bytes.empty unless record
        content_type, content = record
        if content_type.application_data?
          @read_buffer = content
        else
          with_alert_on_failure { handle_post_handshake_message(content) }
        end
      end
      @read_buffer
    end

    # Appends *slice* to the gathered plaintext; the caller holds the write
    # lock, so no other thread seals or grows the storage meanwhile.
    private def append_pending_plaintext(slice : Bytes, largest_bytesize : Int32) : Nil
      needed = @pending_plaintext_bytesize + slice.size
      if needed > @pending_plaintext_storage.size
        storage = Bytes.new(Math.min(Math.max(needed, @pending_plaintext_storage.size * 2), Math.max(needed, largest_bytesize)))
        @pending_plaintext_storage[0, @pending_plaintext_bytesize].copy_to(storage)
        @pending_plaintext_storage = storage
      end
      slice.copy_to(@pending_plaintext_storage + @pending_plaintext_bytesize)
      @pending_plaintext_bytesize = needed
    end

    # Seals the gathered plaintext. The write lock is held until it is
    # sealed, so a write from another fiber (a WebSocket pong, say) waits
    # instead of overwriting it. The handshake runs first, outside the
    # lock, as it does for every write.
    private def write_pending_plaintext : Nil
      return if @pending_plaintext_bytesize == 0
      handshake_outcome
      @write_mutex.synchronize { seal_pending_plaintext }
    end

    # Seals the gathered plaintext into a record; the caller holds the
    # write lock and ran the handshake.
    private def seal_pending_plaintext : Nil
      return if @pending_plaintext_bytesize == 0
      begin
        with_io_errors do
          write_application_data_holding_lock(outcome_for_sending, @pending_plaintext_storage[0, @pending_plaintext_bytesize])
        end
      ensure
        @pending_plaintext_bytesize = 0
      end
    end

    private def write_application_data(slice : Bytes) : Nil
      outcome = outcome_for_sending
      @write_mutex.synchronize { write_application_data_holding_lock(outcome, slice) }
    end

    # The handshake result, once the connection may still send: after a
    # fatal alert either way, nothing more is sent (§6.2).
    private def outcome_for_sending : HandshakeOutcome
      outcome = handshake_outcome
      raise ConnectionClosed.new("the connection failed earlier", AlertDescription::InternalError) if @has_failed
      outcome
    end

    # Seals *slice* into records and sends them; the caller holds the
    # write lock.
    private def write_application_data_holding_lock(outcome : HandshakeOutcome, slice : Bytes) : Nil
      # Checked under the lock, so a writer that waited on it while
      # `close_write` sent close_notify sends nothing after it.
      check_write_open
      # A slice longer than the records the sending key has left is sealed
      # in parts, with a KeyUpdate between them (RFC 9846 §5.5).
      offset = 0
      loop do
        record_count_left = record_count_left_under_key
        if @is_key_update_owed || record_count_left == 0
          with_alert_on_failure { send_key_update(outcome, KeyUpdateRequest::UpdateNotRequested) }
          @is_key_update_owed = false
          record_count_left = record_count_left_under_key
        end
        remaining_bytesize = slice.size - offset
        largest_part_bytesize = Math.min(record_count_left, Int32::MAX.to_u64).to_i64 * @record_layer.largest_outgoing_fragment_bytesize
        part = slice[offset, Math.min(remaining_bytesize.to_i64, largest_part_bytesize).to_i]
        with_alert_on_failure { @record_layer.write_application_data(part) }
        offset += part.size
        break if offset >= slice.size
      end
    end

    def unbuffered_flush : Nil
      @write_mutex.synchronize { flush_record_layer }
    end

    # Flushes the record layer once the handshake is done; the caller holds
    # the write lock. Until then the records gathered are the handshake's: it
    # gathers and flushes them without the lock, so a flush from another
    # fiber leaves them alone.
    private def flush_record_layer : Nil
      @record_layer.flush if @outcome
    end

    # Whether `close` has been called. Reads and writes after it raise
    # `IO::Error` ("Closed stream"), as on any closed IO, and a pool or a
    # driver that checks `closed?` (as `OpenSSL::SSL::Socket` answers it)
    # sees the connection is gone.
    getter? closed : Bool = false

    # Sends close_notify (once the handshake is done), wipes the
    # connection's secrets, then closes the IO below when `sync_close?`.
    # Closing again does nothing.
    def unbuffered_close : Nil
      return if @closed
      @closed = true

      @write_mutex.synchronize do
        @record_layer.write_alert(AlertLevel::Warning, AlertDescription::CloseNotify) if @outcome && !@has_failed
      ensure
        wipe_secrets
      end
    ensure
      @io.close if @sync_close
    end

    def unbuffered_rewind : Nil
      raise IO::Error.new("a TLS socket cannot rewind")
    end

    # The handshake result, running the handshake first when it has not
    # run yet (a server socket made with `accept: false`).
    protected def handshake_outcome : HandshakeOutcome
      if outcome = @outcome
        # Pairs with the fence in `take_over_secrets`.
        Atomic.fence(:acquire)
        return outcome
      end
      @handshake_mutex.synchronize do
        if outcome = @outcome
          return outcome
        end
        raise ConnectionClosed.new("the handshake failed earlier", AlertDescription::InternalError) if @has_failed
        raise_connection_over if secrets_wiped?
        outcome = with_handshake_deadline { with_alert_on_failure { run_handshake } }
        # The flight and the ClientHello are sent and read: an idle connection
        # keeps no buffer sized for them.
        @record_layer.release_idle_buffers
        @record_layer.largest_outgoing_fragment_bytesize = RecordLayer.largest_fragment_bytesize_within(outcome.peer_record_size_limit)
        # Both ends sent record_size_limit, so this end's own limit now holds
        # for what it reads (RFC 8449 §4).
        if outcome.peer_record_size_limit
          @record_layer.largest_incoming_inner_plaintext_bytesize = @limits.record_size_limit
        end
        take_over_secrets(outcome)
        warn_unless_post_quantum(outcome)
        outcome
      end
    end

    # Logs one warning (source `Crystal::Beryl::TLS::Log`) for a handshake whose key
    # exchange is not post-quantum: X25519, secp256r1 or secp384r1 alone,
    # with no ML-KEM. A peer that offers nothing better still gets its
    # connection; the line tells the operator that its traffic, if
    # recorded, is open to a future quantum computer.
    private def warn_unless_post_quantum(outcome : HandshakeOutcome) : Nil
      group = outcome.group
      return if group.nil? || group.post_quantum?
      Log.warn do
        "TLS #{connection_description(outcome)} negotiated #{group}, not the hybrid post-quantum key exchange " \
        "X25519MLKEM768: traffic recorded now is open to a future quantum computer"
      end
    end

    # Names the connection in log lines: its side and the server name.
    private abstract def connection_description(outcome : HandshakeOutcome) : String

    # The longest server name a log line repeats whole: 253 bytes, the
    # longest DNS name (RFC 1035 §2.3.4). A longer name, which a client
    # may send in SNI, is cut there and marked with "...".
    LARGEST_LOGGED_SERVER_NAME_BYTESIZE = 253

    # :nodoc:
    # *server_name* as a log line shows it: whole up to
    # `LARGEST_LOGGED_SERVER_NAME_BYTESIZE` bytes, else cut there on a
    # UTF-8 character boundary.
    def self.server_name_for_log(server_name : String) : String
      return server_name if server_name.bytesize <= LARGEST_LOGGED_SERVER_NAME_BYTESIZE
      cut = LARGEST_LOGGED_SERVER_NAME_BYTESIZE
      unless server_name.ascii_only?
        while cut > 0 && (server_name.byte_at(cut) & 0xC0) == 0x80
          cut -= 1
        end
      end
      "#{server_name.byte_slice(0, cut)}..."
    end

    # Makes the secrets of a finished handshake the connection's, under the
    # write lock every wipe holds. A connection another thread closed while
    # the handshake ran takes none over: they are wiped, with the record
    # keys the handshake installed after the close.
    private def take_over_secrets(outcome : HandshakeOutcome) : Nil
      @write_mutex.synchronize do
        if @are_secrets_wiped
          wipe_secrets_of(outcome)
          wipe_secrets
          raise_connection_over
        end
        @client_application_secret = outcome.client_application_traffic_secret
        @server_application_secret = outcome.server_application_traffic_secret
        # `handshake_outcome` reads `@outcome` without a lock: the secrets
        # are in memory before a thread can find them through it.
        Atomic.fence
        @outcome = outcome
      end
    end

    private abstract def run_handshake : HandshakeOutcome

    # Post-handshake messages: KeyUpdate both ways, NewSessionTicket for
    # a client (§4.6).
    private def handle_post_handshake_message(message : Bytes) : Nil
      handshake_type, body = Messages.unwrap(message)
      case handshake_type
      when HandshakeType::KeyUpdate
        key_update = Messages::KeyUpdate.decode(body)
        record_key_update
        unless @record_layer.handshake_buffer_empty?
          raise TLS::Error.new("a KeyUpdate that does not end its record", AlertDescription::UnexpectedMessage)
        end
        outcome = handshake_outcome
        hash = outcome.cipher_suite.hash_algorithm
        advance_read_secret(outcome, hash)
        # Another thread may have wiped the old secret before the next was
        # derived from it, or missed the keys installed since. Raising here
        # wipes what is installed now (`with_alert_on_failure`).
        raise_connection_over if secrets_wiped?
        # The answer to update_requested is one KeyUpdate before the next
        # application data, however many requests arrive first (§4.6.3).
        if key_update.request.update_requested?
          @write_mutex.synchronize { @is_key_update_owed = true }
        end
      else
        handle_other_post_handshake_message(handshake_type, body)
      end
    end

    private def handle_other_post_handshake_message(handshake_type : HandshakeType?, body : Bytes) : Nil
      raise TLS::Error.new("#{handshake_type || "an unknown handshake message"} after the handshake", AlertDescription::UnexpectedMessage)
    end

    private abstract def advance_read_secret(outcome : HandshakeOutcome, hash : HashAlgorithm) : Nil
    private abstract def send_key_update(outcome : HandshakeOutcome, request : KeyUpdateRequest) : Nil

    # The next traffic secret; the previous one is wiped once the next is
    # derived (§7.2).
    private def next_secret(hash : HashAlgorithm, secret : Bytes) : Bytes
      next_secret = KeySchedule.next_application_traffic_secret(hash, secret)
      Crypto::SecretWiping.wipe(secret)
      # The read side takes no lock against `wipe_secrets`: the secret is in
      # memory before that can find it, so no late store undoes the wipe.
      Atomic.fence
      next_secret
    end

    private def replace_read_protection(protection : RecordProtection) : Nil
      @record_layer.read_protection.try(&.wipe)
      @record_layer.read_protection = protection
    end

    private def replace_write_protection(protection : RecordProtection) : Nil
      @record_layer.write_protection.try(&.wipe)
      @record_layer.write_protection = protection
    end

    # How many more records the sending key may seal before
    # `Limits#largest_record_count_per_key` is reached (RFC 9846 §5.5). The
    # KeyUpdate that retires the key is the one record sealed past it.
    private def record_count_left_under_key : UInt64
      protection = @record_layer.write_protection
      return @limits.largest_record_count_per_key unless protection
      sequence_number = protection.sequence_number
      return 0_u64 if sequence_number >= @limits.largest_record_count_per_key
      @limits.largest_record_count_per_key - sequence_number
    end

    # Wipes the traffic secrets, the exporter and resumption master
    # secrets and the record keys the connection holds now; a later call
    # wipes what was installed since. Called at close and after a failure,
    # holding the write lock. After the handshake every record is sealed
    # under that lock, so none is sealed while its key goes. The handshake
    # seals and the read path opens and derives without it: each checks
    # after using a key or secret that it was not wiped meanwhile.
    private def wipe_secrets : Nil
      # Pairs with the fence in `raise_connection_over`: `@closed` is in
      # memory before the flag.
      Atomic.fence(:release)
      @are_secrets_wiped = true
      # Pairs with the fence in `secrets_wiped?`.
      Atomic.fence
      Crypto::SecretWiping.wipe(@client_application_secret)
      Crypto::SecretWiping.wipe(@server_application_secret)
      @outcome.try { |outcome| wipe_secrets_of(outcome) }
      @record_layer.read_protection.try(&.wipe)
      @record_layer.write_protection.try(&.wipe)
    end

    private def wipe_secrets_of(outcome : HandshakeOutcome) : Nil
      {outcome.client_application_traffic_secret, outcome.server_application_traffic_secret,
       outcome.exporter_master_secret, outcome.resumption_master_secret}.each { |secret| Crypto::SecretWiping.wipe(secret) }
    end

    # Returns the bytes the block derives from one of the connection's
    # secrets, or nil, with the bytes wiped, when the secrets were wiped by
    # the time it was done: the block may then have read zeros.
    private def derived_before_wipe(& : -> Bytes) : Bytes?
      derived = yield
      return derived unless secrets_wiped?
      Crypto::SecretWiping.wipe(derived)
      nil
    end

    # Whether the secrets were wiped, or are being wiped now. The read path
    # and `export_keying_material` take no lock against `wipe_secrets`: with
    # the fence, a thread that met any wiped byte of a key or secret sees
    # true here.
    private def secrets_wiped? : Bool
      Atomic.fence
      @are_secrets_wiped
    end

    # Raises what a read or write that starts once the secrets are wiped
    # raises: `IO::Error` (closed stream) on a closed socket,
    # `ConnectionClosed` after a failure.
    private def raise_connection_over : NoReturn
      # `close` sets `@closed` before it wipes: a thread that saw the wipe
      # sees that too.
      Atomic.fence(:acquire)
      check_open
      raise ConnectionClosed.new("the connection failed earlier", AlertDescription::InternalError)
    end

    private def record_key_update : Nil
      now = Time.instant
      @key_update_times << now
      while (oldest = @key_update_times.first?) && now - oldest > 1.minute
        @key_update_times.shift
      end
      if @key_update_times.size > @limits.largest_key_update_count_per_minute
        raise TLS::Error.new("more than #{@limits.largest_key_update_count_per_minute} KeyUpdates in a minute", AlertDescription::UnexpectedMessage)
      end
    end

    # Raises a TLS failure from the block as `ConnectionFailed` when
    # `is_raising_io_errors?`.
    private def with_io_errors(&)
      yield
    rescue error : TLS::Error
      raise error unless @is_raising_io_errors
      raise ConnectionFailed.new(error)
    end

    # Runs the block; on a failure marks the connection failed, sends the
    # alert a TLS error names and wipes the connection's secrets, all under
    # the write lock: the read path sends alerts too, and two records
    # sealed at once could share a nonce.
    #
    # Another fiber may close the connection, or meet a failure, while this
    # one waits for the IO or the write lock. The keys are then wiped, and
    # the block ends as if it had started after that. `KeyWiped` on a
    # connection whose secrets were not wiped is a fault and is raised.
    private def with_alert_on_failure(&)
      yield
    rescue error : Crypto::KeyWiped
      raise error unless secrets_wiped?
      # A handshake may have installed keys since the wipe.
      @write_mutex.synchronize { wipe_secrets }
      raise_connection_over
    rescue error : TLS::Error | IO::Error
      @has_failed = true
      @write_mutex.synchronize do
        # With the keys wiped there is nothing to seal an alert with.
        if error.is_a?(TLS::Error) && !error.is_a?(PeerAlert | HandshakeTimeout | ConnectionClosed) && !@are_secrets_wiped
          @record_layer.write_alert(AlertLevel::Fatal, error.alert_description)
        end
      ensure
        wipe_secrets
      end
      raise error
    end

    # Bounds the whole handshake by `Limits#handshake_timeout` when the
    # IO below is a socket, so a peer that trickles bytes or stops reading
    # cannot hold the connection open: at the deadline the socket is
    # closed.
    #
    # Over a socket the handshake runs in a fiber of its own while this
    # fiber waits on the deadline. Its key exchange and signature use far
    # more stack than serving the connection does, and a fiber's stack
    # pages stay resident for as long as the fiber lives; run here, they
    # would stay with every idle connection. The handshake fiber gives
    # those pages back to the kernel (`FiberStackPages`) and ends, and its
    # stack goes back to the pool for the next fiber.
    private def with_handshake_deadline(&block : -> HandshakeOutcome) : HandshakeOutcome
      io = @io
      return block.call unless io.is_a?(::Socket)
      finished = Channel(HandshakeOutcome | Exception).new(1)
      spawn(name: "beryl-handshake") do
        result = ConnectionClosed.new("the handshake fiber ended without a result", AlertDescription::InternalError).as(HandshakeOutcome | Exception)
        begin
          result = block.call
        rescue error
          result = error
        ensure
          # The stack goes back to the pool for the next fiber: its deep
          # pages go back to the kernel first (Linux).
          FiberStackPages.release_below_current_frame
          finished.send(result)
        end
      end
      timeout = @limits.handshake_timeout
      result = select
      when value = finished.receive
        value
      when timeout(timeout)
        begin
          io.close
        rescue IO::Error
        end
        # The handshake fails on the closed socket; its failure is the
        # deadline's, whatever it reports. A handshake that finished as the
        # deadline fired is refused too, and its secrets wiped.
        late = finished.receive
        @has_failed = true
        wipe_secrets_of(late) if late.is_a?(HandshakeOutcome)
        @write_mutex.synchronize { wipe_secrets }
        raise HandshakeTimeout.new("the handshake took longer than #{timeout}", AlertDescription::InternalError)
      end
      raise result if result.is_a?(Exception)
      result
    end

    # The client end. The handshake runs in the constructor.
    class Client < Socket
      getter context : Context::Client
      getter hostname : String?
      @list_of_peer_certificates = [] of Certificates::Certificate

      # *hostname* is the name (or IP address) the certificate must match
      # and, for a name, the SNI sent.
      def initialize(io : IO, context : Context::Client = Context::Client.new, sync_close : Bool = false, hostname : String? = nil)
        @context = context
        @hostname = hostname
        super(io, sync_close, context.limits)
        begin
          handshake_outcome
        rescue error
          io.close if sync_close
          raise error
        end
      end

      def self.open(io : IO, context : Context::Client = Context::Client.new, sync_close : Bool = false, hostname : String? = nil, &)
        socket = new(io, context, sync_close, hostname)
        begin
          yield socket
        ensure
          socket.close
        end
      end

      # The server's leaf certificate.
      def peer_certificate : Certificates::Certificate?
        handshake_outcome.list_of_peer_certificates.first?
      end

      # The server's chain, as it sent it.
      def peer_certificate_chain : Array(Certificates::Certificate)
        handshake_outcome.list_of_peer_certificates
      end

      private def connection_description(outcome : HandshakeOutcome) : String
        hostname = @hostname
        "client connection to #{hostname ? Socket.server_name_for_log(hostname) : "a server it did not name"}"
      end

      private def run_handshake : HandshakeOutcome
        if @context.verify_mode.peer? && @hostname.nil?
          raise TLS::Error.new("a client that verifies the server needs a hostname", AlertDescription::InternalError)
        end
        ClientHandshake.new(@record_layer, @context, @hostname).perform
      end

      private def advance_read_secret(outcome : HandshakeOutcome, hash : HashAlgorithm) : Nil
        @server_application_secret = next_secret(hash, @server_application_secret)
        replace_read_protection(RecordProtection.new(outcome.cipher_suite, @server_application_secret))
      end

      private def send_key_update(outcome : HandshakeOutcome, request : KeyUpdateRequest) : Nil
        @record_layer.write_handshake(Messages::KeyUpdate.new(request).encode)
        @client_application_secret = next_secret(outcome.cipher_suite.hash_algorithm, @client_application_secret)
        replace_write_protection(RecordProtection.new(outcome.cipher_suite, @client_application_secret))
        @sent_key_update_count += 1
        @record_layer.flush
      end

      private def handle_other_post_handshake_message(handshake_type : HandshakeType?, body : Bytes) : Nil
        unless handshake_type == HandshakeType::NewSessionTicket
          raise TLS::Error.new("#{handshake_type || "an unknown handshake message"} after the handshake", AlertDescription::UnexpectedMessage)
        end
        ticket = Messages::NewSessionTicket.decode(body)
        if ticket.ticket_lifetime > SealedSessionState::LONGEST_LIFETIME_SECONDS
          raise TLS::Error.new("a ticket lifetime of #{ticket.ticket_lifetime} seconds", AlertDescription::IllegalParameter)
        end
        return if ticket.ticket_lifetime == 0
        hostname = @hostname
        return unless hostname
        outcome = handshake_outcome
        hash = outcome.cipher_suite.hash_algorithm
        pre_shared_key = derived_before_wipe { KeySchedule.resumption_pre_shared_key(hash, outcome.resumption_master_secret, ticket.ticket_nonce) }
        raise_connection_over unless pre_shared_key
        @context.session_cache.store(SessionTicket.new(
          hostname, outcome.cipher_suite, pre_shared_key,
          ticket.ticket, ticket.ticket_age_add, Time.instant, ticket.ticket_lifetime.seconds, outcome.alpn_protocol,
          @context.certificate_verifier, outcome.meets_cnsa_2_profile?))
      end
    end

    # The server end. With `accept: true` (the default) the handshake runs
    # in the constructor; with `accept: false` it runs on the first read or
    # write, so a server's accept loop never waits on a slow client.
    class Server < Socket
      getter context : Context::Server

      def initialize(io : IO, context : Context::Server, sync_close : Bool = false, accept : Bool = true)
        @context = context
        super(io, sync_close, context.limits)
        if accept
          begin
            handshake_outcome
          rescue error
            io.close if sync_close
            raise error
          end
        end
      end

      def self.open(io : IO, context : Context::Server, sync_close : Bool = false, &)
        socket = new(io, context, sync_close)
        begin
          yield socket
        ensure
          socket.close
        end
      end

      # Runs the handshake now, as `OpenSSL::SSL::Socket::Server#accept`.
      def accept : Nil
        handshake_outcome
      end

      # The server name the client sent (SNI), or nil.
      def hostname : String?
        handshake_outcome.server_name
      end

      private def connection_description(outcome : HandshakeOutcome) : String
        server_name = outcome.server_name
        "server connection for #{server_name ? Socket.server_name_for_log(server_name) : "a client that sent no server name"}"
      end

      # The client's leaf certificate, verified by the context's
      # `Context::Server#client_certificate_verifier`; nil when the server
      # asked for none (`ClientVerifyMode::None`) or the client sent none
      # (`ClientVerifyMode::Optional`). A resumed connection has the
      # certificate of the session it resumes.
      #
      # ```
      # socket.peer_certificate.try(&.subject.to_s) # => "CN=alice"
      # ```
      def peer_certificate : Certificates::Certificate?
        handshake_outcome.list_of_peer_certificates.first?
      end

      # The client's chain, leaf first, as it sent it; empty when it sent
      # no certificate.
      def list_of_peer_certificates : Array(Certificates::Certificate)
        handshake_outcome.list_of_peer_certificates
      end

      # Alias of `list_of_peer_certificates`, named as
      # `Socket::Client#peer_certificate_chain`.
      def peer_certificate_chain : Array(Certificates::Certificate)
        list_of_peer_certificates
      end

      private def run_handshake : HandshakeOutcome
        outcome = ServerHandshake.new(@record_layer, @context).perform
        # The server's tickets went out with its handshake and it sends no
        # more, so the resumption master secret goes now.
        Crypto::SecretWiping.wipe(outcome.resumption_master_secret)
        outcome
      end

      private def advance_read_secret(outcome : HandshakeOutcome, hash : HashAlgorithm) : Nil
        @client_application_secret = next_secret(hash, @client_application_secret)
        replace_read_protection(RecordProtection.new(outcome.cipher_suite, @client_application_secret))
      end

      private def send_key_update(outcome : HandshakeOutcome, request : KeyUpdateRequest) : Nil
        @record_layer.write_handshake(Messages::KeyUpdate.new(request).encode)
        @server_application_secret = next_secret(outcome.cipher_suite.hash_algorithm, @server_application_secret)
        replace_write_protection(RecordProtection.new(outcome.cipher_suite, @server_application_secret))
        @sent_key_update_count += 1
        @record_layer.flush
      end
    end
  end

  # Wraps a `::Socket::Server` (such as a `TCPServer`) so each accepted
  # connection is a `Socket::Server`, as `OpenSSL::SSL::Server` does.
  # `HTTP::Server#bind(server)` takes it on stock Crystal.
  #
  # ```
  # tcp_server = TCPServer.new("0.0.0.0", 8443)
  # http_server.bind(Crystal::Beryl::TLS::Server.new(tcp_server, context))
  # ```
  class Server
    include ::Socket::Server

    getter wrapped : ::Socket::Server
    getter context : Context::Server
    # Whether the handshake runs in `accept`; off by default, so the
    # handshake runs in the connection's own fiber on first use.
    property start_immediately : Bool = false
    property? sync_close : Bool
    # Whether each accepted `TCPSocket` gets `TCP_NODELAY`; on by default.
    # Each WebSocket message or HTTP response goes out as one TLS record in
    # one write, and with Nagle on a small write waits for the ACK of the one
    # before it, which a peer delaying its ACKs holds back for up to 40 ms on
    # Linux. Turn it off only for a server that writes few, large records.
    property? tcp_nodelay : Bool = true

    def initialize(@wrapped : ::Socket::Server, @context : Context::Server, @sync_close : Bool = true)
    end

    def accept : Socket::Server
      wrap(@wrapped.accept)
    end

    def accept? : Socket::Server?
      if io = @wrapped.accept?
        wrap(io)
      end
    end

    # Sockets accepted here raise TLS failures as `ConnectionFailed` from
    # their reads and writes, so `HTTP::Server` (which ends a connection
    # quietly on an `IO::Error`) never sees an unhandled exception from a
    # client whose handshake fails.
    private def wrap(io : IO) : Socket::Server
      set_tcp_nodelay(io) if tcp_nodelay?
      socket = Socket::Server.new(io, @context, sync_close: @sync_close, accept: @start_immediately)
      socket.is_raising_io_errors = true
      socket
    end

    # A connection the peer has already reset can refuse the option; its own
    # first read or write reports that, so the accept goes on.
    private def set_tcp_nodelay(io : IO) : Nil
      if io.is_a?(TCPSocket)
        io.tcp_nodelay = true
      end
    rescue ::Socket::Error
    end

    def close : Nil
      wrapped = @wrapped
      wrapped.close if wrapped.responds_to?(:close)
    end

    def local_address : ::Socket::Address
      wrapped = @wrapped
      if wrapped.responds_to?(:local_address)
        wrapped.local_address
      else
        raise TLS::Error.new("the wrapped server has no local address")
      end
    end
  end
end
