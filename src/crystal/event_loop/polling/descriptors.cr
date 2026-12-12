# crystal: strict

abstract class Crystal::EventLoop::Polling
  @[Override]
  def self.default_file_blocking? : Bool
    false
  end

  @[Override]
  def self.default_socket_blocking? : Bool
    false
  end

  private def self.max_fds : Int32
    if LibC.getrlimit(LibC::RLIMIT_NOFILE, out rlimit) == -1
      raise RuntimeError.from_errno("getrlimit(RLIMIT_NOFILE)")
    end
    rlimit.rlim_max.clamp(..Int32::MAX).to_i32!
  end

  # no parallelism issues, but let's clean-up anyway
  def after_fork : Nil
    @timers_lock = SpinLock.new
  end

  @[Override]
  def sleep(duration : ::Time::Span) : Nil
    event = Event.new(:sleep, Fiber.current, timeout: duration)
    add_timer(pointerof(event))
    Fiber.suspend

    # safety check
    return if event.timed_out?

    # try to avoid a double resume if possible, but another thread might be
    # running the evloop and dequeue the event in parallel, so a "can't resume
    # dead fiber" can still happen in a MT execution context.
    delete_timer(pointerof(event))
    raise "BUG: #{event.fiber} called sleep but was manually resumed before the timer expired!"
  end

  @[Override]
  def create_timeout_event(fiber : Fiber) : FiberEvent
    FiberEvent.new(:select_timeout, fiber)
  end

  @[Override]
  def pipe(read_blocking : Bool?, write_blocking : Bool?) : {IO::FileDescriptor, IO::FileDescriptor}
    r, w = System::FileDescriptor.system_pipe
    System::FileDescriptor.set_blocking(r, false) unless read_blocking
    System::FileDescriptor.set_blocking(w, false) unless write_blocking
    {
      IO::FileDescriptor.new(handle: r),
      IO::FileDescriptor.new(handle: w),
    }
  end

  @[Override]
  def read(file_descriptor : System::FileDescriptor, slice : Bytes) : Int32
    size = evented_read(file_descriptor, slice, file_descriptor.@read_timeout)

    if size == -1
      if Errno.value == Errno::EBADF
        raise IO::Error.new("File not open for reading", target: file_descriptor)
      else
        raise IO::Error.from_errno("read", target: file_descriptor)
      end
    else
      size.to_i32
    end
  end

  @[Override]
  def pread(file_descriptor : System::FileDescriptor, slice : Bytes, offset : Int64) : Int32
    loop do
      size = LibC.pread(file_descriptor.fd, slice, slice.size, offset)
      return size.to_i32 unless size == -1

      if Errno.value == Errno::EAGAIN
        wait_readable(file_descriptor, file_descriptor.@read_timeout)
        check_open(file_descriptor)
      else
        raise IO::Error.from_errno("pread", target: file_descriptor)
      end
    end
  end

  @[Override]
  def wait_readable(file_descriptor : System::FileDescriptor) : Nil
    wait_readable(file_descriptor, file_descriptor.@read_timeout) do
      raise IO::TimeoutError.new
    end
  end

  @[Override]
  def write(file_descriptor : System::FileDescriptor, slice : Bytes) : Int32
    size = evented_write(file_descriptor, slice, file_descriptor.@write_timeout)

    if size == -1
      if Errno.value == Errno::EBADF
        raise IO::Error.new("File not open for writing", target: file_descriptor)
      else
        raise IO::Error.from_errno("write", target: file_descriptor)
      end
    else
      size.to_i32
    end
  end

  @[Override]
  def wait_writable(file_descriptor : System::FileDescriptor) : Nil
    wait_writable(file_descriptor, file_descriptor.@write_timeout) do
      raise IO::TimeoutError.new
    end
  end

  @[Override]
  def reopened(file_descriptor : System::FileDescriptor) : Nil
    resume_all(file_descriptor)
  end

  @[Override]
  def shutdown(file_descriptor : System::FileDescriptor) : Nil
    # perform cleanup before LibC.close. Using a file descriptor after it has
    # been closed is never defined and can always lead to undefined results
    resume_all(file_descriptor)
  end

  @[Override]
  def close(file_descriptor : System::FileDescriptor) : Nil
    file_descriptor.file_descriptor_close
  end

  @[Override]
  protected def self.remove_impl(file_descriptor : System::FileDescriptor) : Nil
    internal_remove(file_descriptor)
  end

  private def check_open(io : IO) : Nil
    raise IO::Error.new("Closed stream") if io.closed?
  end

  protected def delete_timer(event : Event*) : Bool
    @timers_lock.sync do
      dequeued, was_next_ready = @timers.delete(event)
      # update system timer if we deleted the next timer
      system_set_timer(@timers.next_ready?) if was_next_ready
      dequeued
    end
  end
end
