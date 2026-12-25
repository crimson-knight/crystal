# :nodoc:
module Crystal::System::Thread
  # alias Handle

  # def self.init : Nil

  # def self.new_handle(thread_obj : ::Thread) : Handle

  # def self.current_handle : Handle

  # def self.yield_current : Nil

  # def self.current_thread : ::Thread

  # def self.current_thread? : ::Thread?

  # def self.current_thread=(thread : ::Thread)

  # def self.sleep(time : ::Time::Span) : Nil

  # private def system_join : Exception?

  # private def system_close

  # private def stack_address : Void*

  # private def system_name=(String) : String

  # def self.init_suspend_resume : Nil

  # private def system_suspend : Nil

  # private def system_wait_suspended : Nil

  # private def system_resume : Nil

  # Called to initialize the object (usually a semaphore) for #wait and #wake.
  # protected def init_semaphore : Nil

  # Suspend a thread until #wake is called. Synchronizes with #wake so it won't
  # block if #wake was called before (race).
  #
  # WARNING: must only be called on the current thread.
  # def wait : Nil

  # Wake a waiting thread. Synchronizes with #wait so it won't block if #wake
  # has been called before (race).
  # def wake : Nil
end

{% if flag?(:wasi) %}
  require "./wasi/thread"
{% elsif flag?(:unix) %}
  require "./unix/pthread"
{% elsif flag?(:win32) %}
  require "./win32/thread"
{% else %}
  {% raise "Thread not supported" %}
{% end %}

# :nodoc:
class Thread
  include Crystal::System::Thread

  # all thread objects, so the GC can see them (it doesn't scan thread locals)
  @@threads = uninitialized Thread::LinkedList(Thread)

  # :nodoc:
  #
  # How many times this process was made by `fork` from a multithreaded
  # parent (see `.keep_only_current_after_fork`). A `Thread::ConditionVariable`
  # keeps the count it was created under: its finalizer can then tell that
  # the threads counted as its waiters may exist only in the parent. A
  # `Thread::Mutex` does the same for the thread that holds it.
  # The generation is a tag compared for equality. It wraps from
  # `UInt32::MAX` to zero after 2^32 forks along one line of descent.
  class_getter fork_generation : UInt32 = 0_u32

  protected def self.threads : Thread::LinkedList(Thread)
    @@threads
  end

  def self.init : Nil
    @@threads = Thread::LinkedList(Thread).new
    Crystal::System::Thread.init
  end

  @system_handle : Crystal::System::Thread::Handle
  @exception : Exception?
  @detached = Atomic(Bool).new(false)

  # Returns the Fiber representing the thread's main stack.
  getter! main_fiber : Fiber

  # Returns the Fiber currently running on the thread.
  property! current_fiber : Fiber

  # :nodoc:
  property next : Thread?

  # :nodoc:
  property previous : Thread?

  getter name : String?

  {% if !flag?(:without_mt) && !flag?(:preview_mt) || flag?(:execution_context) %}
    # :nodoc:
    getter! execution_context : Fiber::ExecutionContext

    # :nodoc:
    def execution_context=(@execution_context : Fiber::ExecutionContext?)
    end

    # :nodoc:
    getter! scheduler : Fiber::ExecutionContext::Scheduler

    # :nodoc:
    def scheduler=(@scheduler : Fiber::ExecutionContext::Scheduler?)
    end

    # When a fiber terminates we can't release its stack until we swap context
    # to another fiber. We can't free/unmap nor push it to a shared stack pool,
    # that would result in a segfault.
    @dead_fiber_stack : Fiber::Stack?

    # :nodoc:
    def dying_fiber(fiber : Fiber) : Fiber::Stack?
      stack = @dead_fiber_stack
      @dead_fiber_stack = fiber.@stack
      stack
    end

    # :nodoc:
    def dead_fiber_stack? : Fiber::Stack?
      if stack = @dead_fiber_stack
        @dead_fiber_stack = nil
        stack
      end
    end
  {% else %}
    # :nodoc:
    getter scheduler : Crystal::Scheduler { Crystal::Scheduler.new(self) }

    # :nodoc:
    def scheduler? : ::Crystal::Scheduler?
      @scheduler
    end
  {% end %}

  # :nodoc:
  #
  # In a child process that `fork` made from a multithreaded program only the
  # calling thread exists: drops the others from the thread list, so that the
  # garbage collector's hooks never reach them. The compiler's build server
  # (`Crystal::InferReuse.fork_process`) uses it.
  #
  # A `Thread::Mutex` or `Thread::ConditionVariable` made before the fork keeps
  # the state it had then: a mutex a dropped thread held stays locked, and a
  # condition variable a dropped thread waited on still counts that waiter, so
  # a signal sent to it in the child can go to the waiter that is not there.
  # Their finalizers leave them alone (see `.fork_generation`); code that runs
  # in the child must use the ones it makes itself. The build server's child
  # runs with one scheduler thread and shares none with the dropped threads.
  def self.keep_only_current_after_fork : Nil
    @@fork_generation &+= 1
    current = Thread.current
    # Without allocating: a collection now would still see the other threads.
    loop do
      other = nil
      unsafe_each do |thread|
        unless thread.same?(current)
          other = thread
          break
        end
      end
      break unless other
      threads.delete(other)
    end
  end

  def self.unsafe_each(&)
    # nothing to iterate when @@threads is nil + don't lazily allocate in a
    # method called from a GC collection callback!
    @@threads.try(&.unsafe_each { |thread| yield thread })
  end

  def self.each(&)
    threads.each { |thread| yield thread }
  end

  def self.lock : Nil
    threads.@mutex.lock
  end

  def self.unlock : Nil
    threads.@mutex.unlock
  end

  # Creates and starts a new system thread.
  def initialize(@name : String? = nil, &@func : Thread ->)
    {% if flag?(:wasi) %}
      # Stops the build of a program that starts a thread, at compile time,
      # with the reason (WASM.md lists every boundary of the target).
      {% raise "wasm32-wasi has no threads: Thread.new cannot start one on this target. Use spawn and channels instead; fibers work on wasm32 (WASM.md, Threads)." %}
    {% end %}
    @system_handle = uninitialized Crystal::System::Thread::Handle
    init_semaphore
    init_handle
  end

  # Used once to initialize the thread object representing the main thread of
  # the process (that already exists).
  def initialize
    @func = ->(t : Thread) { }
    @system_handle = Crystal::System::Thread.current_handle
    @current_fiber = @main_fiber = Fiber.new(stack_address, self)
    init_semaphore

    Thread.threads.push(self)
  end

  def inspect(io : IO) : Nil
    to_s(io)
  end

  def to_s(io : IO) : Nil
    io << "#<" << self.class.name << ":0x"
    object_id.to_s(io, 16)
    io << " @system_handle="
    @system_handle.inspect io
    io << ','
    io << " @name="
    @name.inspect io
    io << '>'
  end

  private def detach(&)
    unless @detached.swap(true, :relaxed)
      yield
    end
  end

  # Suspends the current thread until this thread terminates.
  def join : Nil
    detach do
      if ex = system_join
        @exception ||= ex
      end
    end

    if exception = @exception
      raise exception
    end
  end

  # Blocks the current thread for the duration of *time*. Clock precision is
  # dependent on the operating system and hardware.
  def self.sleep(time : Time::Span) : Nil
    Crystal::System::Thread.sleep(time)
  end

  MAX_DELAY_ATTEMPTS_BEFORE_YIELD = 7

  # Delays execution for a brief moment.
  @[NoInline]
  def self.delay(backoff : Int32) : Int32
    if backoff < MAX_DELAY_ATTEMPTS_BEFORE_YIELD
      backoff.times { Intrinsics.pause }
      backoff &+ 1
    else
      Thread.yield
      0
    end
  end

  # Returns the Thread object associated to the running system thread.
  def self.current : Thread
    Crystal::System::Thread.current_thread
  end

  # :nodoc:
  def self.current? : Thread?
    Crystal::System::Thread.current_thread?
  end

  # Associates the Thread object to the running system thread.
  protected def self.current=(current : Thread) : Thread
    Crystal::System::Thread.current_thread = current
    current
  end

  # Yields the currently running thread.
  def self.yield : Nil
    Crystal::System::Thread.yield_current
  end

  # Changes the name of the current thread.
  def self.name=(name : String) : String
    thread = Thread.current
    thread.name = name
  end

  protected def start
    Thread.threads.push(self)
    Thread.current = self
    @current_fiber = @main_fiber = fiber = Fiber.new(stack_address, self)

    if name = @name
      self.system_name = name
    end

    begin
      @func.call(self)
    rescue ex
      @exception = ex
    ensure
      Thread.threads.delete(self)
      Fiber.inactive(fiber)
      detach { system_close }
    end
  end

  protected def name=(@name : String)
    self.system_name = name
  end

  # Changes the Thread#name property but doesn't update the system name. Useful
  # on the main thread where we'd change the process name (e.g. top, ps, ...).
  def internal_name=(@name : String)
  end

  # Holds the GC thread handler
  property gc_thread_handler : Void* = Pointer(Void).null

  def suspend : Nil
    system_suspend
  end

  def wait_suspended : Nil
    system_wait_suspended
  end

  def resume : Nil
    system_resume
  end

  def self.stop_world : Nil
    GC.stop_world
  end

  def self.start_world : Nil
    GC.start_world
  end
end

require "./thread_linked_list"
require "./thread_condition_variable"
