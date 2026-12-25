require "../../spec_helper"

# `Crystal::InferReuse.fork_process` is defined for Unix hosts.
{% skip_file unless flag?(:unix) %}

class Thread
  # Seed only the isolated child. Keep the production counter read-only.
  def self.prepare_fork_generation_wrap_for_spec : Nil
    @@fork_generation = typeof(@@fork_generation).new!(UInt32::MAX)
  end
end

# Forks, runs *block* in the child with its standard error sent to a pipe, and
# returns the child's exit code (0 when the block returned) and what it wrote
# to standard error. The child never comes back into the spec runner. The
# example fails when the child is still running after *limit*.
private def exit_code_and_errors_of_forked_child(waiting_for : String, limit : Time::Span = 30.seconds, &block : ->) : {Int32, String}
  reader, writer = IO.pipe
  pid = Crystal::InferReuse.fork_process
  unless pid
    begin
      LibC.dup2(writer.fd, 2)
      block.call
      LibC._exit(0)
    ensure
      LibC._exit(1)
    end
  end

  writer.close
  finished = Channel(Int32).new(1)
  spawn { finished.send(Crystal::InferReuse.wait_for(pid)) }
  select
  when exit_code = finished.receive
    {exit_code, reader.gets_to_end}
  when timeout(limit)
    Process.signal(Signal::KILL, pid)
    fail "the forked child (process #{pid}) was still #{waiting_for} after #{limit.total_seconds.to_i} seconds"
  end
ensure
  reader.try &.close
end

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
      exit_code, errors = exit_code_and_errors_of_forked_child("finalizing a condition variable whose waiter exists only in the parent") do
        condition.finalize
      end
      errors.should eq("")
      exit_code.should eq(0)
    ensure
      mutex.synchronize do
        is_released = true
        condition.signal
      end
      waiter.join
    end
  end

  it "lets the child finalize a mutex a thread of the parent holds" do
    held_mutex = Thread::Mutex.new
    gate_mutex = Thread::Mutex.new
    gate = Thread::ConditionVariable.new
    is_holding = Atomic(Bool).new(false)
    is_released = false
    holder = Thread.new do
      held_mutex.synchronize do
        gate_mutex.synchronize do
          is_holding.set(true)
          until is_released
            gate.wait(gate_mutex)
          end
        end
      end
    end

    until is_holding.get
      sleep 1.millisecond
    end
    gate_mutex.synchronize { }

    begin
      exit_code, errors = exit_code_and_errors_of_forked_child("finalizing a mutex whose holder exists only in the parent") do
        held_mutex.finalize
      end
      errors.should eq("")
      exit_code.should eq(0)
    ensure
      gate_mutex.synchronize do
        is_released = true
        gate.signal
      end
      holder.join
    end
  end

  it "wraps the child generation at UInt32::MAX and keeps the parent generation" do
    original = Thread.fork_generation
    exit_code, errors = exit_code_and_errors_of_forked_child("wrapping the fork generation") do
      Thread.prepare_fork_generation_wrap_for_spec
      LibC._exit(2) unless Thread.fork_generation == UInt32::MAX
      mutex = Thread::Mutex.new
      condition = Thread::ConditionVariable.new

      if pid = Crystal::InferReuse.fork_process
        LibC._exit(3) unless Crystal::InferReuse.wait_for(pid) == 0
        LibC._exit(4) unless Thread.fork_generation == UInt32::MAX
      else
        LibC._exit(5) unless Thread.fork_generation == 0_u32
        LibC._exit(6) unless mutex.@fork_generation == UInt32::MAX
        LibC._exit(7) unless condition.@fork_generation == UInt32::MAX
        Thread.keep_only_current_after_fork
        LibC._exit(8) unless Thread.fork_generation == 1_u32
        LibC._exit(0)
      end
    end

    errors.should eq("")
    exit_code.should eq(0)
    Thread.fork_generation.should eq(original)
  end

  it "counts the forks a process went through" do
    generation_before = Thread.fork_generation
    generation_before.should be_a(UInt32)
    exit_code, _ = exit_code_and_errors_of_forked_child("comparing fork counts") do
      LibC._exit(1) unless Thread.fork_generation == generation_before + 1
    end

    exit_code.should eq(0)
    Thread.fork_generation.should eq(generation_before)
  end
end
