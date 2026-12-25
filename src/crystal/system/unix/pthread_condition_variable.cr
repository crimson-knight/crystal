require "c/pthread"

# :nodoc:
class Thread
  # :nodoc:
  class ConditionVariable
    # The value of `Thread.fork_generation` when this variable was made.
    @fork_generation : UInt32

    def initialize
      @fork_generation = Thread.fork_generation
      attributes = uninitialized LibC::PthreadCondattrT
      LibC.pthread_condattr_init(pointerof(attributes))

      {% unless flag?(:darwin) %}
        LibC.pthread_condattr_setclock(pointerof(attributes), LibC::CLOCK_MONOTONIC)
      {% end %}

      ret = LibC.pthread_cond_init(out @cond, pointerof(attributes))
      raise RuntimeError.from_os_error("pthread_cond_init", Errno.new(ret)) unless ret == 0

      LibC.pthread_condattr_destroy(pointerof(attributes))
    end

    def signal : Nil
      ret = LibC.pthread_cond_signal(self)
      raise RuntimeError.from_os_error("pthread_cond_signal", Errno.new(ret)) unless ret == 0
    end

    def broadcast : Nil
      ret = LibC.pthread_cond_broadcast(self)
      raise RuntimeError.from_os_error("pthread_cond_broadcast", Errno.new(ret)) unless ret == 0
    end

    def wait(mutex : Thread::Mutex) : Nil
      ret = 0
      GC.syscall do
        ret = LibC.pthread_cond_wait(self, mutex)
      end
      raise RuntimeError.from_os_error("pthread_cond_wait", Errno.new(ret)) unless ret == 0
    end

    def wait(mutex : Thread::Mutex, time : Time::Span, & : ->)
      ret = 0

      {% if flag?(:darwin) %}
        ts = uninitialized LibC::Timespec
        ts.tv_sec = time.to_i
        ts.tv_nsec = time.nanoseconds

        GC.syscall do
          ret = LibC.pthread_cond_timedwait_relative_np(self, mutex, pointerof(ts))
        end
      {% else %}
        LibC.clock_gettime(LibC::CLOCK_MONOTONIC, out ts)
        ts.tv_sec += time.to_i
        ts.tv_nsec += time.nanoseconds

        if ts.tv_nsec >= 1_000_000_000
          ts.tv_sec += 1
          ts.tv_nsec -= 1_000_000_000
        end

        GC.syscall do
          ret = LibC.pthread_cond_timedwait(self, mutex, pointerof(ts))
        end
      {% end %}

      case errno = Errno.new(ret)
      when .none?
        # normal resume from #signal or #broadcast
      when Errno::ETIMEDOUT
        yield
      else
        raise RuntimeError.from_os_error("pthread_cond_timedwait", errno)
      end
    end

    def finalize
      # A variable made before this process was forked may still count
      # threads of the parent as its waiters. glibc's `pthread_cond_destroy`
      # blocks until every counted waiter has woken up, which never happens
      # in the child (macOS returns `EBUSY` there), so the child leaves such
      # a variable alone: it holds nothing outside its own memory.
      return unless @fork_generation == Thread.fork_generation

      ret = LibC.pthread_cond_destroy(self)
      # The collector calls this: an exception must not unwind through it.
      Crystal::System.print_error("Thread::ConditionVariable#finalize: pthread_cond_destroy failed with errno %d\n", ret) unless ret == 0
    end

    def to_unsafe
      pointerof(@cond)
    end
  end
end
