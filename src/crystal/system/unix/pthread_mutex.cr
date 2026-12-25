require "c/pthread"

# :nodoc:
class Thread
  # :nodoc:
  class Mutex
    # The value of `Thread.fork_generation` when this mutex was made.
    @fork_generation : UInt32

    def initialize
      @fork_generation = Thread.fork_generation
      attributes = uninitialized LibC::PthreadMutexattrT
      LibC.pthread_mutexattr_init(pointerof(attributes))
      LibC.pthread_mutexattr_settype(pointerof(attributes), LibC::PTHREAD_MUTEX_ERRORCHECK)

      ret = LibC.pthread_mutex_init(out @mutex, pointerof(attributes))
      raise RuntimeError.from_os_error("pthread_mutex_init", Errno.new(ret)) unless ret == 0

      LibC.pthread_mutexattr_destroy(pointerof(attributes))
    end

    def lock : Nil
      ret = LibC.pthread_mutex_lock(self)
      raise RuntimeError.from_os_error("pthread_mutex_lock", Errno.new(ret)) unless ret == 0
    end

    def try_lock : Bool
      case ret = Errno.new(LibC.pthread_mutex_trylock(self))
      when .none?
        true
      when Errno::EBUSY
        false
      else
        raise RuntimeError.from_os_error("pthread_mutex_trylock", ret)
      end
    end

    def unlock : Nil
      ret = LibC.pthread_mutex_unlock(self)
      raise RuntimeError.from_os_error("pthread_mutex_unlock", Errno.new(ret)) unless ret == 0
    end

    def synchronize(&)
      lock
      yield self
    ensure
      unlock
    end

    def finalize
      # A mutex made before this process was forked may be held by a thread
      # that exists only in the parent: `pthread_mutex_destroy` then answers
      # `EBUSY` in the child for good. The child leaves such a mutex alone;
      # it holds nothing outside its own memory.
      return unless @fork_generation == Thread.fork_generation

      ret = LibC.pthread_mutex_destroy(self)
      # The collector calls this: an exception must not unwind through it.
      Crystal::System.print_error("Thread::Mutex#finalize: pthread_mutex_destroy failed with errno %d\n", ret) unless ret == 0
    end

    def to_unsafe
      pointerof(@mutex)
    end
  end
end
