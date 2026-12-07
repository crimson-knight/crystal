require "../../spec_helper"

# `Crystal::InferReuse.fork_process` is defined for Unix hosts.
{% skip_file unless flag?(:unix) %}

describe "Crystal::InferReuse.fork_process" do
  it "lets the child finalize a condition variable a thread of the parent waits on" do
    mutex = Thread::Mutex.new
    condition = Thread::ConditionVariable.new
    is_waiting = Atomic(Bool).new(false)
    is_released = false
    waiter = Thread.new do
      mutex.synchronize do
        is_waiting.set(true)
        until is_released
          condition.wait(mutex)
        end
      end
    end

    # The waiter gives the mutex up only inside `pthread_cond_wait`: once
    # this thread holds it, the variable counts the waiter.
    until is_waiting.get
      sleep 1.millisecond
    end
    mutex.synchronize { }

    begin
      pid = Crystal::InferReuse.fork_process
      unless pid
        # The child: the waiting thread exists only in the parent.
        condition.finalize
        LibC._exit(0)
      end

      finished = Channel(Int32).new(1)
      spawn { finished.send(Crystal::InferReuse.wait_for(pid)) }
      select
      when exit_code = finished.receive
        exit_code.should eq(0)
      when timeout(30.seconds)
        Process.signal(Signal::KILL, pid)
        fail "the forked child (process #{pid}) was still finalizing the condition variable after 30 seconds: " \
             "it waited for a thread that exists only in the parent"
      end
    ensure
      mutex.synchronize do
        is_released = true
        condition.signal
      end
      waiter.join
    end
  end

  it "counts the forks a process went through" do
    generation_before = Thread.fork_generation
    pid = Crystal::InferReuse.fork_process
    unless pid
      LibC._exit(Thread.fork_generation == generation_before + 1 ? 0 : 1)
    end

    Crystal::InferReuse.wait_for(pid).should eq(0)
    Thread.fork_generation.should eq(generation_before)
  end
end
