require "c/pthread"
require "c/sched"
require "c/semaphore"
require "../panic"

module Crystal::System::Thread
  alias Handle = LibC::PthreadT

  {% if flag?(:darwin) %}
    @semaphore : LibC::SemT* = Pointer(LibC::SemT).new(-1.to_u64!) # LibC::SEM_FAILED
  {% else %}
    @semaphore = uninitialized LibC::SemT
  {% end %}

  def to_unsafe
    @system_handle
  end

  protected setter system_handle

  private def init_handle
    # NOTE: `@system_handle` needs to be set here too, not just in
    # `.thread_proc`, since the current thread might progress first; the value
    # of `LibC.pthread_self` inside the new thread must be equal to this
    # `@system_handle` after `pthread_create` returns
    ret = GC.pthread_create(
      thread: pointerof(@system_handle),
      attr: Pointer(LibC::PthreadAttrT).null,
      start: ->Thread.thread_proc(Void*),
      arg: self.as(Void*),
    )

    raise RuntimeError.from_os_error("pthread_create", Errno.new(ret)) unless ret == 0
  end

  def self.init : Nil
    {% if flag?(:musl) %}
      @@main_handle = current_handle
    {% elsif flag?(:openbsd) || flag?(:android) %}
      ret = LibC.pthread_key_create(out current_key, nil)
      raise RuntimeError.from_os_error("pthread_key_create", Errno.new(ret)) unless ret == 0
      @@current_key = current_key
    {% end %}
  end

  def self.thread_proc(data : Void*) : Void*
    th = data.as(::Thread)

    # `#start` calls `#stack_address`, which might read `@system_handle` before
    # `GC.pthread_create` updates it in the original thread that spawned the
    # current one, so we also assign to it here
    th.system_handle = current_handle

    th.start
    Pointer(Void).null
  end

  def self.current_handle : Handle
    LibC.pthread_self
  end

  def self.yield_current : Nil
    ret = LibC.sched_yield
    raise RuntimeError.from_errno("sched_yield") unless ret == 0
  end

  # no thread local storage (TLS) for OpenBSD,
  # we use pthread's specific storage (TSS) instead
  #
  # Android appears to support TLS to some degree, but executables fail with
  # an underaligned TLS segment, see https://github.com/crystal-lang/crystal/issues/13951
  {% if flag?(:openbsd) || flag?(:android) %}
    @@current_key = uninitialized LibC::PthreadKeyT

    def self.current_thread : ::Thread
      if ptr = LibC.pthread_getspecific(@@current_key)
        ptr.as(::Thread)
      else
        # Thread#start sets `Thread.current` as soon it starts. Thus we know
        # that if `Thread.current` is not set then we are in the main thread
        self.current_thread = ::Thread.new
      end
    end

    def self.current_thread? : ::Thread?
      if ptr = LibC.pthread_getspecific(@@current_key)
        ptr.as(::Thread)
      end
    end

    def self.current_thread=(thread : ::Thread)
      ret = LibC.pthread_setspecific(@@current_key, thread.as(Void*))
      raise RuntimeError.from_os_error("pthread_setspecific", Errno.new(ret)) unless ret == 0
      thread
    end
  {% else %}
    @[ThreadLocal]
    @@current_thread : ::Thread?

    def self.current_thread : ::Thread
      @@current_thread ||= ::Thread.new
    end

    def self.current_thread? : ::Thread?
      @@current_thread
    end

    def self.current_thread=(@@current_thread : ::Thread)
    end
  {% end %}

  def self.sleep(time : ::Time::Span) : Nil
    req = uninitialized LibC::Timespec
    rem = uninitialized LibC::Timespec

    req.tv_sec = typeof(req.tv_sec).new(time.@seconds)
    req.tv_nsec = typeof(req.tv_nsec).new(time.@nanoseconds)

    while true
      ret, errno = 0, Errno::NONE

      GC.syscall do
        ret = LibC.nanosleep(pointerof(req), pointerof(rem))
        errno = Errno.value
      end
      return if ret == 0

      unless errno == Errno::EINTR
        raise RuntimeError.from_os_error("nanosleep", errno)
      end

      req = rem
    end
  end

  private def system_join : Exception?
    ret = GC.pthread_join(@system_handle)
    RuntimeError.from_os_error("pthread_join", Errno.new(ret)) unless ret == 0
  end

  private def system_close
    {% if flag?(:darwin) %}
      LibC.sem_close(semaphore)
    {% else %}
      LibC.sem_destroy(semaphore)
    {% end %}
    GC.pthread_detach(@system_handle)
  end

  private def stack_address : Void*
    address = Pointer(Void).null

    {% if flag?(:darwin) %}
      # FIXME: pthread_get_stacksize_np returns bogus value on macOS X 10.9.0:
      address = LibC.pthread_get_stackaddr_np(@system_handle) - LibC.pthread_get_stacksize_np(@system_handle)
    {% elsif (flag?(:bsd) && !flag?(:openbsd)) || flag?(:solaris) %}
      ret = LibC.pthread_attr_init(out attr)
      unless ret == 0
        LibC.pthread_attr_destroy(pointerof(attr))
        raise RuntimeError.from_os_error("pthread_attr_init", Errno.new(ret))
      end

      if LibC.pthread_attr_get_np(@system_handle, pointerof(attr)) == 0
        LibC.pthread_attr_getstack(pointerof(attr), pointerof(address), out _)
      end
      ret = LibC.pthread_attr_destroy(pointerof(attr))
      raise RuntimeError.from_os_error("pthread_attr_destroy", Errno.new(ret)) unless ret == 0
    {% elsif flag?(:linux) %}
      ret = LibC.pthread_getattr_np(@system_handle, out attr)
      raise RuntimeError.from_os_error("pthread_getattr_np", Errno.new(ret)) unless ret == 0

      LibC.pthread_attr_getstack(pointerof(attr), pointerof(address), out stack_size)

      ret = LibC.pthread_attr_destroy(pointerof(attr))
      raise RuntimeError.from_os_error("pthread_attr_destroy", Errno.new(ret)) unless ret == 0

      # with musl-libc, the main thread does not respect `rlimit -Ss` and
      # instead returns the same default stack size as non-default threads, so
      # we obtain the rlimit to correct the stack address manually
      {% if flag?(:musl) %}
        if Thread.current_is_main?
          if LibC.getrlimit(LibC::RLIMIT_STACK, out rlim) == 0
            address = address + stack_size - rlim.rlim_cur
          else
            raise RuntimeError.from_errno("getrlimit")
          end
        end
      {% end %}
    {% elsif flag?(:openbsd) %}
      ret = LibC.pthread_stackseg_np(@system_handle, out stack)
      raise RuntimeError.from_os_error("pthread_stackseg_np", Errno.new(ret)) unless ret == 0

      address =
        if LibC.pthread_main_np == 1
          stack.ss_sp - stack.ss_size + LibC.sysconf(LibC::SC_PAGESIZE)
        else
          stack.ss_sp - stack.ss_size
        end
    {% else %}
      {% raise "No `Crystal::System::Thread#stack_address` implementation available" %}
    {% end %}

    address
  end

  {% if flag?(:musl) %}
    @@main_handle = uninitialized Handle

    def self.current_is_main?
      current_handle == @@main_handle
    end
  {% end %}

  # Warning: must be called from the current thread itself, because Darwin
  # doesn't allow to set the name of any thread but the current one!
  private def system_name=(name : String) : String
    {% if flag?(:darwin) %}
      LibC.pthread_setname_np(name)
    {% elsif flag?(:netbsd) %}
      LibC.pthread_setname_np(@system_handle, name, nil)
    {% elsif LibC.has_method?(:pthread_setname_np) %}
      LibC.pthread_setname_np(@system_handle, name)
    {% elsif LibC.has_method?(:pthread_set_name_np) %}
      LibC.pthread_set_name_np(@system_handle, name)
    {% else %}
      {% raise "No `Crystal::System::Thread#system_name` implementation available" %}
    {% end %}
    name
  end

  @suspended = Atomic(Bool).new(false)

  def self.init_suspend_resume : Nil
    install_sig_suspend_signal_handler
    install_sig_resume_signal_handler
  end

  private def self.install_sig_suspend_signal_handler
    action = LibC::Sigaction.new
    action.sa_flags = LibC::SA_SIGINFO
    action.sa_sigaction = LibC::SigactionHandlerT.new do |_, _, _|
      # notify that the thread has been interrupted
      Thread.current_thread.@suspended.set(true)

      # block all signals but SIG_RESUME
      mask = uninitialized LibC::SigsetT
      LibC.sigfillset(pointerof(mask))
      LibC.sigdelset(pointerof(mask), SIG_RESUME)

      # suspend the thread until it receives the SIG_RESUME signal
      LibC.sigsuspend(pointerof(mask))
    end
    LibC.sigemptyset(pointerof(action.@sa_mask))
    LibC.sigaction(SIG_SUSPEND, pointerof(action), nil)
  end

  private def self.install_sig_resume_signal_handler
    action = LibC::Sigaction.new
    action.sa_flags = 0
    action.sa_sigaction = LibC::SigactionHandlerT.new do |_, _, _|
      # do nothing (a handler is still required to receive the signal)
    end
    LibC.sigemptyset(pointerof(action.@sa_mask))
    LibC.sigaction(SIG_RESUME, pointerof(action), nil)
  end

  private def system_suspend : Nil
    @suspended.set(false)

    if LibC.pthread_kill(@system_handle, SIG_SUSPEND) == -1
      System.panic("pthread_kill()", Errno.value)
    end
  end

  private def system_wait_suspended : Nil
    until @suspended.get
      Thread.yield_current
    end
  end

  private def system_resume : Nil
    if LibC.pthread_kill(@system_handle, SIG_RESUME) == -1
      System.panic("pthread_kill()", Errno.value)
    end
  end

  protected def init_semaphore : Nil
    {% if flag?(:darwin) %}
      LibC.pthread_threadid_np(@system_handle, out tid)
      @semaphore = Crystal::System::Thread.open_private_semaphore("/CRYSTAL/#{tid}")
    {% else %}
      if LibC.sem_init(pointerof(@semaphore), 0, 0) == -1
        raise RuntimeError.from_errno("sem_init")
      end
    {% end %}
  end

  {% if flag?(:darwin) %}
    # Returns an unlinked semaphore opened with *sem_name* for this process.
    # Raises ArgumentError for a NUL byte, RuntimeError on an invalid or
    # occupied name, and IO::Error if descriptor configuration fails.
    #
    # Darwin returns a descriptor as the handle and ignores O_CLOEXEC
    # in sem_open. Apply FD_CLOEXEC before leaving the process lock.
    def self.open_private_semaphore(sem_name : String) : LibC::SemT*
      acquire_semaphore(sem_name, DarwinSemaphores.new)
    end

    # The OS and the spec's recording implementation execute this same
    # sequence. Only the primitive operations differ.
    private def self.acquire_semaphore(sem_name : String, system : T) : LibC::SemT* forall T
      sem_name.check_no_null_byte("sem_name")
      raise RuntimeError.from_os_error("sem_open", Errno::EINVAL) if sem_name.empty?
      with_semaphore_lock(system) do
        handle = system.open(sem_name, LibC::O_CREAT | LibC::O_EXCL)
        raise RuntimeError.from_errno("sem_open") if handle == Pointer(LibC::SemT).new(-1.to_u64!) # LibC::SEM_FAILED
        begin
          system.unlink(sem_name)
          fd = handle.address.to_i32
          flags = system.read_flags(fd)
          system.set_flags(fd, flags | LibC::FD_CLOEXEC)
          handle
        rescue exception
          system.close(handle)
          raise exception
        end
      end
    end

    private def self.with_semaphore_lock(system : T, & : -> LibC::SemT*) : LibC::SemT* forall T
      # The main thread initializes its handle before Thread.current
      # exists. Initializing the process lock then would reenter Thread.current
      # through Crystal.once. Worker creation runs in an initialized thread.
      return yield unless system.initialized?
      system.lock_read { yield }
    end

    private struct DarwinSemaphores
      def initialized? : Bool
        !!Crystal::System::Thread.current_thread?
      end

      def lock_read(& : -> LibC::SemT*) : LibC::SemT*
        Crystal::System::Process.lock_read { yield }
      end

      def open(name : String, flags : Int32) : LibC::SemT*
        LibC.sem_open(name, flags, 0o644_u32, 0_u32)
      end

      def unlink(name : String) : Nil
        raise RuntimeError.from_errno("sem_unlink") if LibC.sem_unlink(name) == -1
      end

      def read_flags(fd : Int32) : Int32
        Crystal::System::FileDescriptor.fcntl(fd, LibC::F_GETFD)
      end

      def set_flags(fd : Int32, flags : Int32) : Nil
        Crystal::System::FileDescriptor.fcntl(fd, LibC::F_SETFD, flags)
      end

      def close(handle : LibC::SemT*) : Nil
        LibC.sem_close(handle)
      end
    end
  {% end %}

  def wait : Nil
    while LibC.sem_wait(semaphore) == -1
      raise RuntimeError.from_errno("sem_wait") unless Errno.value == Errno::EINTR
    end
  end

  def wake : Nil
    if LibC.sem_post(semaphore) == -1
      raise RuntimeError.from_errno("sem_post")
    end
  end

  private def semaphore
    {% if flag?(:darwin) %}
      @semaphore
    {% else %}
      pointerof(@semaphore)
    {% end %}
  end

  # the suspend/resume signals try to follow BDWGC but aren't exact (e.g. it may
  # use SIGUSR1 and SIGUSR2 on FreeBSD instead of SIGRT).

  private SIG_SUSPEND =
    {% if flag?(:linux) %}
      LibC::SIGPWR
    {% elsif LibC.has_constant?(:SIGRTMIN) %}
      LibC::SIGRTMIN + 6
    {% else %}
      LibC::SIGXFSZ
    {% end %}

  private SIG_RESUME =
    {% if LibC.has_constant?(:SIGRTMIN) %}
      LibC::SIGRTMIN + 5
    {% else %}
      LibC::SIGXCPU
    {% end %}

  def self.sig_suspend : ::Signal
    if (gc = GC).responds_to?(:sig_suspend)
      gc.sig_suspend
    else
      ::Signal.new(SIG_SUSPEND)
    end
  end

  def self.sig_resume : ::Signal
    if (gc = GC).responds_to?(:sig_resume)
      gc.sig_resume
    else
      ::Signal.new(SIG_RESUME)
    end
  end
end

# In musl (alpine) the calls to unwind API segfaults
# when the binary is statically linked. This is because
# some symbols like `pthread_once` are defined as "weak"
# and, for some reason, not linked into the final binary.
# Adding an explicit reference to the symbol ensures it's
# included in the statically linked binary.
{% if flag?(:musl) && flag?(:static) %}
  lib LibC
    fun pthread_once(Void*, Void*)
  end

  fun __crystal_static_musl_workaround
    LibC.pthread_once(nil, nil)
  end
{% end %}
