# crystal: strict
require "../spec_helper"

{% if flag?(:darwin) %}
  module Crystal::System::Thread
    # Carry the actual flags and a symbolic input through the same update.
    # A solver can then ask about the bits the OS did not set in this run.
    record ObservedFlags, bits : Int32, expression : String do
      def |(mask : Int32) : ObservedFlags
        ObservedFlags.new(bits | mask, "(bvor #{expression} (_ bv#{mask.to_u32!} 32))")
      end
    end

    class SemaphoreTrial
      enum Failure : UInt8
        None
        Open
        Unlink
        Read
        Write
      end

      getter? initialized : Bool
      getter list_of_steps = [] of String
      getter expression = "-"
      getter error : Exception?
      getter handle = LibC::SEM_FAILED
      @native = DarwinSemaphores.new
      @closed = false

      def initialize(@initialized : Bool, @failure : Failure)
      end

      def lock_read(& : -> LibC::SemT*) : LibC::SemT*
        @native.lock_read do
          @list_of_steps << "lock"
          begin
            yield
          ensure
            @list_of_steps << "unlock"
          end
        end
      end

      def open(name : String, flags : Int32) : LibC::SemT*
        @list_of_steps << "open:#{flags}"
        flags.should eq(LibC::O_CREAT | LibC::O_EXCL), "Acquire exclusively"
        if @failure.open?
          Errno.value = Errno::EEXIST
          return LibC::SEM_FAILED
        end
        @handle = @native.open(name, flags)
        @handle.should_not eq(LibC::SEM_FAILED)
        @handle
      end

      def unlink(name : String) : Nil
        @list_of_steps << "unlink"
        @native.unlink(name)
        if @failure.unlink?
          # Remove the real name first, then exercise the refusal path.
          fail_with(RuntimeError.from_os_error("sem_unlink", Errno::ENOENT))
        end
      end

      def read_flags(fd : Int32) : ObservedFlags
        @list_of_steps << "read:#{fd}"
        fd.should eq(@handle.address.to_i32), "Read the acquired descriptor"
        bits = @native.read_flags(@failure.read? ? -1 : fd)
        ObservedFlags.new(bits, "prior")
      rescue error : IO::Error
        fail_with(error)
      end

      # A change that discards read_flags can still pass a literal word
      # to the OS. Record the loss as a value so the same assertion runs.
      def set_flags(fd : Int32, constant : Int32) : Nil
        set_flags(fd, ObservedFlags.new(constant, "(_ bv#{constant.to_u32!} 32)"))
      end

      def set_flags(fd : Int32, update : ObservedFlags) : Nil
        @list_of_steps << "write:#{fd}"
        fd.should eq(@handle.address.to_i32), "Update the acquired descriptor"
        @expression = update.expression
        @expression.should contain("prior"), "Preserve the flags read from the acquired descriptor"
        @native.set_flags(@failure.write? ? -1 : fd, update.bits)
      rescue error : IO::Error
        fail_with(error)
      end

      private def fail_with(error : Exception) : NoReturn
        @error = error
        raise error
      end

      def close(handle : LibC::SemT*) : Nil
        @list_of_steps << "close"
        handle.should eq(@handle)
        @closed.should be_false
        @native.close(handle)
        @closed = true
      end

      def finish : Nil
        @native.close(@handle) unless @closed || @handle == LibC::SEM_FAILED
      end
    end

    def self.observe_wait_handle(trial : SemaphoreTrial) : LibC::SemT*
      acquire_semaphore("/trial-#{Process.pid}", trial)
    end
  end

  private alias WaitTrial = Crystal::System::Thread::SemaphoreTrial

  private def observe_acquisition(initialized : Bool, failure : WaitTrial::Failure) : String
    trial = WaitTrial.new(initialized, failure)
    trial.list_of_steps.should be_empty
    if failure.none?
      published = Crystal::System::Thread.observe_wait_handle(trial)
      published.should eq(trial.handle)
      trial.list_of_steps << "publish"
      flags = Crystal::System::FileDescriptor.fcntl(published.address.to_i32, LibC::F_GETFD)
      flags.bits_set?(LibC::FD_CLOEXEC).should be_true
    elsif failure.open? || failure.unlink?
      caught = expect_raises(RuntimeError) { Crystal::System::Thread.observe_wait_handle(trial) }
      if failure.open?
        caught.os_error.should eq(Errno::EEXIST)
        caught.message.should eq("sem_open: #{Errno::EEXIST.message}")
      else
        caught.should be(trial.error)
        caught.message.should eq("sem_unlink: #{Errno::ENOENT.message}")
      end
    else
      caught = expect_raises(IO::Error) { Crystal::System::Thread.observe_wait_handle(trial) }
      caught.should be(trial.error)
      caught.os_error.should eq(Errno::EBADF)
      caught.message.should eq("fcntl() failed: #{Errno::EBADF.message}")
    end

    fd = failure.open? ? "-" : trial.handle.address.to_s
    if initialized
      trial.list_of_steps.first.should eq("lock"), "Lock a worker before acquisition"
    end
    steps = [] of String
    steps << "lock" if initialized
    steps << "open:#{LibC::O_CREAT | LibC::O_EXCL}"
    unless failure.open?
      steps << "unlink"
      steps << "read:#{fd}" unless failure.unlink?
      steps << "write:#{fd}" if failure.none? || failure.write?
      steps << "close" unless failure.none?
    end
    steps << "unlock" if initialized
    steps << "publish" if failure.none?
    trial.list_of_steps.should eq(steps), "Publish only a fully configured handle or close it once"
    "#{initialized}\t#{failure}\t#{fd}\t#{trial.list_of_steps.join(",")}\t#{trial.expression}"
  ensure
    trial.try &.finish
  end

  describe Crystal::System::Thread do
    describe ".acquire_semaphore" do
      it "walks bootstrap and worker acquisition through publication and each failure" do
        rows = [] of String
        {false, true}.each do |worker|
          WaitTrial::Failure.each do |failure|
            rows << observe_acquisition(worker, failure)
          end
        end
        rows.size.should eq(10_u8)
        if filename = ENV["CRYSTAL_WAIT_PROOF"]?
          File.write(filename, rows.join("\n") + "\n")
        end
      end

      context "at the boundary of a valid name" do
        it "reports an occupied name before acquiring ownership" do
          observe_acquisition(true, WaitTrial::Failure::Open).should contain("lock,open:2560,unlock")
        end
      end

      context "just past the boundary of a successful flag read" do
        it "closes on failure before releasing the lock" do
          observe_acquisition(true, WaitTrial::Failure::Write).should contain(",close,unlock")
        end
      end
    end
  end
{% end %}
