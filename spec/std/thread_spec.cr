require "./spec_helper"
require "../support/thread"
require "../support/darwin_descriptor_snapshot"

{% if flag?(:darwin) %}
  private def private_wait_handle?(handle : LibC::SemT*) : Bool
    flags = Crystal::System::FileDescriptor.fcntl(handle.address.to_i32, LibC::F_GETFD)
    flags.bits_set?(LibC::FD_CLOEXEC)
  end

  private def available_single_byte_handle : LibC::SemT*
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".each_char do |letter|
      begin
        return Crystal::System::Thread.open_private_semaphore(letter.to_s)
      rescue ex : RuntimeError
        raise ex unless ex.os_error == Errno::EEXIST
      end
    end
    fail "no one-byte name available for the test"
  end

  # Hold this shell after exec so the parent can inspect that exact image.
  # Read the token over the inherited descriptor after checking its kind.
  private def check_descriptors_after_exec(reader : Int32, wait_fd : UInt32) : Nil
    command = %q(printf 'ready\n'; IFS= read -r ack && IFS= read -r token <&"$1" && printf '%s\n' "$token")
    errors = IO::Memory.new
    status, _ = Process.run(["/bin/sh", "-c", command, "handoff", reader.to_s], error: errors) do |child|
      child.output.gets.should(eq("ready"), "exec child #{child.pid} did not reach its descriptor check")
      descriptors = DarwinDescriptorSnapshot.read(child.pid.to_u32)
      descriptors[reader.to_u32]?.should(eq(DarwinDescriptorSnapshot::PROX_FDTYPE_PIPE),
        "exec child #{child.pid} lost shared pipe #{reader}")
      descriptors[wait_fd]?.should_not(eq(DarwinDescriptorSnapshot::PROX_FDTYPE_PSEM),
        "exec child #{child.pid} inherited parent wait handle #{wait_fd}")
      child.input.puts("checked")
      child.input.close
      child.output.gets.should(eq("shared"), "exec child #{child.pid} did not read the token from pipe #{reader}")
    end
    status.success?.should(be_true, "exec child exited with #{status.exit_code}: #{errors}")
  end

  describe Crystal::System::Thread do
    describe "#init_semaphore" do
      it "keeps the main thread's wait handle private across exec" do
        private_wait_handle?(Thread.current.@semaphore).should be_true
      end

      it "closes the thread semaphore across exec but preserves an explicitly shared pipe" do
        handle = Thread.current.@semaphore
        private_wait_handle?(handle).should(be_true, "parent wait handle lacks FD_CLOEXEC before exec")
        IO.pipe do |reader, writer|
          reader.close_on_exec = false
          reader.close_on_exec?.should(be_false, "shared reader is private before exec")
          writer.close_on_exec?.should(be_true, "pipe writer is inheritable before exec")
          writer.puts("shared")
          writer.flush
          check_descriptors_after_exec(reader.fd, handle.address.to_u32)
          reader.close_on_exec?.should(be_false, "shared reader became private in the parent")
          writer.close_on_exec?.should(be_true, "pipe writer became inheritable in the parent")
          Thread.current.@semaphore.should(eq(handle), "parent wait handle changed across exec")
          private_wait_handle?(handle).should(be_true, "parent wait handle lost FD_CLOEXEC after exec")
        end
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

      context "at the boundary of a Darwin semaphore name" do
        it "accepts a single byte" do
          handle = available_single_byte_handle
          begin
            private_wait_handle?(handle).should be_true
            LibC.sem_post(handle).should eq(0_u8)
            LibC.sem_wait(handle).should eq(0_u8)
          ensure
            LibC.sem_close(handle)
          end
        end

        it "accepts 30 bytes including a multibyte final character" do
          name = "/limit-#{Process.pid}".ljust(28, 'x') + "é"
          name.bytesize.should eq(30_u8)
          handle = Crystal::System::Thread.open_private_semaphore(name)
          begin
            private_wait_handle?(handle).should be_true
          ensure
            LibC.sem_close(handle)
          end
        end
      end

      context "just past the boundary of a Darwin semaphore name" do
        it "refuses 31 bytes including a multibyte final character" do
          name = "/limit-#{Process.pid}".ljust(29, 'x') + "é"
          name.bytesize.should eq(31_u8)
          error = expect_raises(RuntimeError) do
            handle = Crystal::System::Thread.open_private_semaphore(name)
            LibC.sem_close(handle)
          end
          error.os_error.should eq(Errno::ENAMETOOLONG)
          error.message.should eq("sem_open: #{Errno::ENAMETOOLONG.message}")
        end

        # The fixture is process-specific. The dry run and the test run
        # must register the same names in their independent processes.
        {
          {"a NUL by itself", "\0"},
          {"an embedded NUL", "/embedded-#{Process.pid}\0extra"},
        }.each do |(label, name)|
          it "refuses #{label} before a C call" do
            error = expect_raises(ArgumentError) do
              handle = Crystal::System::Thread.open_private_semaphore(name)
              LibC.sem_close(handle)
            end
            error.message.should eq("String `sem_name` contains null byte")
          end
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
            error = expect_raises(RuntimeError) do
              Crystal::System::Thread.open_private_semaphore(sem_name)
            end
            error.os_error.should eq(Errno::EEXIST)
            error.message.should eq("sem_open: #{Errno::EEXIST.message}")
            LibC.sem_post(held).should eq(0_u8)
            LibC.sem_wait(held).should eq(0_u8)
          ensure
            LibC.sem_unlink(sem_name)
            LibC.sem_close(held)
          end
        end

        it "reports a missing name before using a descriptor" do
          error = expect_raises(RuntimeError) do
            handle = Crystal::System::Thread.open_private_semaphore("")
            LibC.sem_close(handle)
          end
          error.os_error.should eq(Errno::EINVAL)
          error.message.should eq("sem_open: #{Errno::EINVAL.message}")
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
