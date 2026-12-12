# crystal: strict

class IO::FileDescriptor
  # Returns the raw file-descriptor handle. Its type is platform-specific.
  #
  # The file-descriptor handle has been configured for the IO system
  # requirements. If it must be in a specific mode or have a specific set of
  # flags set, then they must be applied, even when when it feels redundant,
  # because even the same target isn't guaranteed to have the same requirements
  # at runtime.
  def fd : Handle
    @volatile_fd.get
  end

  # :nodoc:
  #
  # Internal constructor to create a closed stdio object.
  def initialize(*, @closed : Bool)
    @volatile_fd = Atomic.new(Handle.new(-1))
    @close_on_finalize = false
    {% if flag?(:win32) %} @system_blocking = false {% end %}
  end

  # :nodoc:
  def self.from_stdio(fd : Handle) : self
    Crystal::System::FileDescriptor.from_stdio(fd).tap do |io|
      io.exit_on_broken_pipe = true
    end
  end

  # Returns whether I/O operations on this file descriptor block the current
  # thread. If false, operations might opt to suspend the current fiber instead.
  #
  # This might be different from the internal file descriptor. For example, when
  # `STDIN` is a terminal on Windows, this returns `false` since the underlying
  # blocking reads are done on a completely separate thread.
  @[Deprecated("Use IO::FileDescriptor.get_blocking instead.")]
  def blocking : Bool
    emulated = emulated_blocking?
    return emulated unless emulated.nil?
    system_blocking?
  end

  # Changes the file descriptor's mode to blocking (true) or non blocking
  # (false).
  #
  # WARNING: The file descriptor has been configured to behave correctly with
  # the event loop runtime requirements. Changing the blocking mode can cause
  # the event loop to misbehave, for example block the entire program when a
  # fiber tries to read from this file descriptor.
  @[Deprecated("Use IO::FileDescriptor.set_blocking instead.")]
  def blocking=(value : Bool) : Nil
    @fd_lock.reference { self.system_blocking = value }
  end

  # Returns whether the blocking mode of *fd* is blocking (true) or non blocking
  # (false).
  #
  # NOTE: Only implemented on UNIX targets. Raises on Windows.
  def self.get_blocking(fd : Handle) : Bool
    Crystal::System::FileDescriptor.get_blocking(fd)
  end

  def close_on_exec? : Bool
    system_close_on_exec?
  end

  def close_on_exec=(value : Bool) : Bool
    @fd_lock.reference { self.system_close_on_exec = value }
  end

  def fcntl(cmd : Int, arg : Int = 0) : Int
    @fd_lock.reference { system_fcntl(cmd, arg) }
  end

  # Returns a `File::Info` object for this file descriptor, or raises
  # `IO::Error` in case of an error.
  #
  # Certain fields like the file size may not be updated until an explicit
  # flush.
  #
  # ```
  # File.write("testfile", "abc")
  #
  # file = File.new("testfile", "a")
  # file.info.size # => 3
  # file << "defgh"
  # file.info.size # => 3
  # file.flush
  # file.info.size # => 8
  # ```
  #
  # Use `File.info` if the file is not open and a path to the file is available.
  def info : File::Info
    @fd_lock.reference { system_info }
  end

  # Flushes all data written to this File Descriptor to the disk device so that
  # all changed information can be retrieved even if the system
  # crashes or is rebooted. The call blocks until the device reports that
  # the transfer has completed.
  # To reduce disk activity the *flush_metadata* parameter can be set to false,
  # then the syscall *fdatasync* will be used and only data required for
  # subsequent data retrieval is flushed. Metadata such as modified time and
  # access time is not written.
  #
  # NOTE: Metadata is flushed even when *flush_metadata* is false on Windows
  # and DragonFly BSD.
  def fsync(flush_metadata : Bool = true) : Nil
    flush
    @fd_lock.reference { system_fsync(flush_metadata) }
  end

  # Places a shared advisory lock. More than one process may hold a shared lock for a given file descriptor at a given time.
  # `IO::Error` is raised if *blocking* is set to `false` and an existing exclusive lock is set.
  def flock_shared(blocking : Bool = true) : Nil
    system_lock(blocking, exclusive: false)
  end

  # Places an exclusive advisory lock. Only one process may hold an exclusive lock for a given file descriptor at a given time.
  # `IO::Error` is raised if *blocking* is set to `false` and any existing lock is set.
  def flock_exclusive(blocking : Bool = true) : Nil
    system_lock(blocking, exclusive: true)
  end

  # Removes an existing advisory lock held by this process.
  def flock_unlock : Nil
    system_unlock
  end

  # Finalizes the file descriptor resource.
  #
  # This involves releasing the handle to the operating system, i.e. closing it.
  # It does *not* implicitly call `#flush`, so data waiting in the buffer may be
  # lost.
  # It's recommended to always close the file descriptor explicitly via `#close`
  # (or implicitly using the `.open` constructor).
  #
  # Resource release can be disabled with `close_on_finalize = false`.
  #
  # This method is a no-op if the file descriptor has already been closed.
  def finalize : Nil
    return if closed? || !close_on_finalize?

    Crystal::EventLoop.remove(self)
    file_descriptor_close { } # ignore error
  end

  @[Override]
  def closed? : Bool
    @closed
  end

  @[Override]
  def tty? : Bool
    system_tty?
  end

  def reopen(other : IO::FileDescriptor) : IO::FileDescriptor
    return other if self.fd == other.fd

    other.@fd_lock.reference do
      @fd_lock.reference { system_reopen(other) }
    end

    other
  end

  @[Override]
  private def unbuffered_read(slice : Bytes) : Int32
    @fd_lock.read { system_read(slice) }
  end

  @[Override]
  private def unbuffered_write(slice : Bytes) : Nil
    until slice.empty?
      slice += @fd_lock.write { system_write(slice) }
    end
  rescue exc : IO::Error
    if (exc.os_error == Errno::EPIPE || exc.os_error.in?(WinError::ERROR_BROKEN_PIPE, WinError::ERROR_NO_DATA)) && exit_on_broken_pipe?
      LibC.exit 141 # 128 + LibC::SIGPIPE (=13)
    else
      raise exc
    end
  end

  @[Override]
  private def unbuffered_rewind : Nil
    self.pos = 0
  end

  @[Override]
  private def unbuffered_close : Nil
    return if @closed

    # Set before the @closed state so pending readers and writers can be
    # cancelled knowing the IO is in a closed state.
    @closed = true

    if @fd_lock.try_close? { event_loop.shutdown(self) }
      event_loop.close(self)
    end
  end

  @[Override]
  private def unbuffered_flush : Nil
    # Nothing
  end
end
