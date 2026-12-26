require "./spec_helper"
require "../support/thread"

{% if flag?(:darwin) %}
  private def private_wait_handle?(handle : LibC::SemT*) : Bool
    flags = Crystal::System::FileDescriptor.fcntl(handle.address.to_i32, LibC::F_GETFD)
    flags.bits_set?(LibC::FD_CLOEXEC)
  end

  describe Crystal::System::Thread do
    describe "#init_semaphore" do
      it "keeps the main thread's wait handle private across exec" do
        private_wait_handle?(Thread.current.@semaphore).should be_true
      end

      context "at the boundary of a wake before a wait" do
        it "keeps the worker handle private before and after consuming an early wake" do
          list_of_flags = [] of Bool
          worker = Thread.new do |thread|
            handle = thread.@semaphore
            list_of_flags << private_wait_handle?(handle)
            thread.wake
            thread.wait
            list_of_flags << (thread.@semaphore == handle && private_wait_handle?(handle))
          end
          worker.join
          list_of_flags.should eq([true, true])
        end
      end

      context "just past the boundary of private thread state" do
        it "preserves a caller's explicit inheritance choice" do
          IO.pipe do |reader, writer|
            reader.close_on_exec = false
            reader.close_on_exec?.should be_false
            worker = Thread.new do |thread|
              thread.wake
              thread.wait
            end
            worker.join
            reader.close_on_exec?.should be_false
            writer.close_on_exec?.should be_true
          end
        end
      end
    end

    describe ".open_private_semaphore" do
      it "makes an unlinked handle that remains usable in its own process" do
        handle = Crystal::System::Thread.open_private_semaphore("/wait-one-#{Process.pid}")
        begin
          private_wait_handle?(handle).should be_true
          LibC.sem_post(handle).should eq(0_u8)
          LibC.sem_wait(handle).should eq(0_u8)
        ensure
          LibC.sem_close(handle)
        end
      end

      context "at the boundary of a second acquisition" do
        it "releases the name while the first handle is still open" do
          sem_name = "/wait-two-#{Process.pid}"
          first = Crystal::System::Thread.open_private_semaphore(sem_name)
          begin
            second = Crystal::System::Thread.open_private_semaphore(sem_name)
            begin
              first.should_not eq(second)
              private_wait_handle?(first).should be_true
              private_wait_handle?(second).should be_true
            ensure
              LibC.sem_close(second)
            end
            private_wait_handle?(first).should be_true
          ensure
            LibC.sem_close(first)
          end
        end
      end

      context "just past the boundary of an available name" do
        it "reports an exclusive open failure and preserves the current owner" do
          sem_name = "/wait-kept-#{Process.pid}"
          held = LibC.sem_open(sem_name, LibC::O_CREAT | LibC::O_EXCL, 0o600_u32, 0_u32)
          held.should_not eq(LibC::SEM_FAILED)
          begin
            expect_raises(RuntimeError, "sem_open") do
              Crystal::System::Thread.open_private_semaphore(sem_name)
            end
            LibC.sem_post(held).should eq(0_u8)
            LibC.sem_wait(held).should eq(0_u8)
          ensure
            LibC.sem_unlink(sem_name)
            LibC.sem_close(held)
          end
        end

        it "reports a missing name before using a descriptor" do
          expect_raises(RuntimeError, "sem_open") do
            Crystal::System::Thread.open_private_semaphore("")
          end
        end
      end
    end
  end
{% end %}

describe Thread do
  it "allows passing an argumentless fun to execute" do
    a = 0
    thread = Thread.new { a = 1; 10 }
    thread.join
    a.should eq(1)
  end

  it "raises inside thread and gets it on join" do
    thread = Thread.new { raise "OH NO" }
    expect_raises Exception, "OH NO" do
      thread.join
    end
  end

  it "returns current thread object" do
    current = nil
    thread = Thread.new { current = Thread.current }
    thread.join
    current.should be(thread)
    current.should_not be(Thread.current)
  ensure
    # avoids a "GC Warning: Finalization cycle" caused by *current*
    # referencing the thread itself, preventing the finalizer to run:
    current = nil
  end

  it "yields the processor" do
    done = false

    thread = Thread.new do
      3.times { Thread.yield }
      done = true
    end

    until done
      Thread.yield
    end

    thread.join
  end

  it "names the thread" do
    {% if Fiber.has_constant?(:ExecutionContext) %}
      Thread.current.name.should match(/DEFAULT-\d+/)
    {% else %}
      Thread.current.name.should be_nil
    {% end %}

    name = nil
    thread = Thread.new(name: "some-name") do
      name = Thread.current.name
    end
    thread.name.should eq("some-name")

    thread.join
    name.should eq("some-name")
  end
end
