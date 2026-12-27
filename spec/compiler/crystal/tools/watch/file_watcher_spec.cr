# crystal: strict
require "spec"
require "../../../../support/tempfile"
require "compiler/crystal/tools/watch/file_watcher"
require "compiler/crystal/tools/watch/kqueue_watcher"
require "compiler/crystal/tools/watch/inotify_watcher"

private def changed_paths(watcher : Crystal::Watch::FileWatcher) : Array(String)
  stop = Channel(Nil).new
  spawn do
    select
    when stop.receive?
    when timeout(3.seconds)
      stop.close
    end
  end
  result = watcher.wait_for_changes(Time::Span.zero, stop)
  stop.closed?.should be_false, "No file change arrived before the deadline"
  result
ensure
  stop.try &.close
end

# Observe the point at which a poll or debounce timer would start. Closing
# the stop channel there makes the cancellation test independent of timing.
private class PausingWatch < Crystal::Watch::Polling
  getter waiting = Channel(Nil).new(1)

  @[Override]
  protected def stopped_during?(duration : Time::Span, stop : Channel(Nil)) : Bool
    @waiting.send(nil) if duration == 30.seconds
    super
  end
end

private def interrupt_pause(watcher : PausingWatch, debounce : Time::Span) : Array(String)
  stop = Channel(Nil).new
  changes = Channel(Array(String)).new(1)
  spawn { changes.send(watcher.wait_for_changes(debounce, stop)) }
  select
  when watcher.waiting.receive
    stop.close.should be_true
    stop.close.should be_false
  when timeout(3.seconds)
    fail "The watch did not reach the requested pause"
  end
  select
  when paths = changes.receive
    paths
  when timeout(3.seconds)
    fail "An interrupted wait kept sleeping"
  end
ensure
  stop.try &.close
end

describe Crystal::Watch::FileWatcher do
  describe ".create" do
    it "honors an explicit polling request" do
      watcher = Crystal::Watch::FileWatcher.create(force_polling: true)
      begin
        watcher.should be_a(Crystal::Watch::Polling)
      ensure
        watcher.close
      end
    end

    it "observes the first change on the default platform backend" do
      with_tempfile("default-backend") do |path|
        watcher = Crystal::Watch::FileWatcher.create(poll_interval: 1.millisecond)
        begin
          File.write(path, "before")
          watcher.watch(Set{path})
          File.write(path, "after")
          changed_paths(watcher).should eq([path])
        ensure
          watcher.close
        end
      end
    end

    context "at the boundary of an empty set" do
      it "lets a stopped session leave the default backend before any registration" do
        watcher = Crystal::Watch::FileWatcher.create
        begin
          watcher.watch(Set(String).new)
          stop = Channel(Nil).new
          stop.close
          watcher.wait_for_changes(Time::Span.zero, stop).should be_empty
        ensure
          watcher.close
        end
      end
    end

    context "just past the boundary of a usable file name" do
      it "keeps a NUL out of the polling backend's system calls" do
        watcher = Crystal::Watch::FileWatcher.create(force_polling: true)
        begin
          expect_raises(ArgumentError, "String contains null byte") { watcher.watch(Set{"bad\0name"}) }
        ensure
          watcher.close
        end
      end
    end
  end
end

describe Crystal::Watch::Polling do
  describe "#wait_for_changes" do
    it "leaves a long poll on the first stop request" do
      watcher = PausingWatch.new(30.seconds)
      interrupt_pause(watcher, Time::Span.zero).should be_empty
    end

    context "at the boundary of delivering an observed change" do
      it "cancels the pending batch during debounce" do
        with_tempfile("debounce") do |path|
          watcher = PausingWatch.new(1.millisecond)
          begin
            File.write(path, "before")
            watcher.watch(Set{path})
            File.write(path, "after")
            interrupt_pause(watcher, 30.seconds).should be_empty
            watcher.@fingerprints[path].should eq(::Digest::SHA256.digest("after"))
          ensure
            watcher.close
          end
        end
      end
    end

    context "just past the boundary of a readable input" do
      it "propagates a symlink error while waiting for a file change" do
        pending! "requires Unix symlink error handling" unless {{ flag?(:unix) }}
        with_tempfile("looping-path") do |path|
          watcher = Crystal::Watch::FileWatcher.create(force_polling: true, poll_interval: 1.millisecond)
          begin
            File.write(path, "before")
            watcher.watch(Set{path})
            File.delete(path)
            File.symlink(path, path)
            expected = expect_raises(File::Error) { File.read(path) }
            error = expect_raises(File::Error) { changed_paths(watcher) }
            error.os_error.should eq(Errno::ELOOP)
            error.message.should eq(expected.message)
          ensure
            watcher.close
          end
        end
      end
    end
  end

  describe "#watch" do
    it "replaces the watched set, retaining a missing name for its first creation" do
      with_tempfile("departed", "arriving") do |first, last|
        watcher = Crystal::Watch::Polling.new(1.millisecond)
        begin
          File.write(first, "old")
          watcher.watch(Set{first})
          watcher.@fingerprints.keys.should eq([first])
          watcher.watch(Set{last})
          watcher.@fingerprints.keys.should eq([last])
          watcher.@fingerprints[last].should be_nil
          File.write(first, "ignored")
          File.write(last, "new")
          changed_paths(watcher).should eq([last])
          watcher.@fingerprints[last].should eq(::Digest::SHA256.digest("new"))
        ensure
          watcher.close
        end
      end
    end

    context "at the boundary of a file disappearing" do
      it "reports the deletion once and continues observing other files" do
        with_tempfile("gone", "present") do |gone, present|
          watcher = Crystal::Watch::Polling.new(1.millisecond)
          begin
            File.write(gone, "kept")
            File.write(present, "original")
            watcher.watch(Set{gone, present})
            File.delete(gone)
            changed_paths(watcher).should eq([gone])
            File.write(present, "changed")
            changed_paths(watcher).should eq([present])
            File.write(gone, "back")
            changed_paths(watcher).should eq([gone])
          ensure
            watcher.close
          end
        end
      end
    end

    context "just past the boundary of a valid replacement set" do
      it "keeps the original set when a new path contains a zero byte" do
        with_tempfile("retained") do |path|
          watcher = Crystal::Watch::Polling.new(1.millisecond)
          begin
            File.write(path, "old")
            watcher.watch(Set{path})
            expect_raises(ArgumentError, "String contains null byte") { watcher.watch(Set{"x\0"}) }
            watcher.@fingerprints.keys.should eq([path])
            File.write(path, "new")
            changed_paths(watcher).should eq([path])
          ensure
            watcher.close
          end
        end
      end
    end
  end
end

{% if flag?(:darwin) || flag?(:freebsd) || flag?(:openbsd) %}
  private alias NativeWatch = Crystal::Watch::KqueueWatcher

  private def released_watch_slot(fd : Int32, role : String) : Nil
    result = LibC.fcntl(fd, LibC::F_GETFD)
    error = Errno.value
    result.should eq(-1), "Release the #{role} descriptor"
    error.should eq(Errno::EBADF)
  end

  describe Crystal::Watch::KqueueWatcher do
    describe ".fits?" do
      it "reserves half the descriptor range for the compiler and its children" do
        # Count available slots independently of the division in the runtime.
        (0_u16..512_u16).each do |limit|
          (-1..256).each do |fd|
            fits = fd >= 0 && 2_u64 * (fd.to_u64 + 1_u64) <= limit
            NativeWatch.fits?(fd, limit.to_u64).should eq(fits)
          end
        end
      end

      context "at the boundary of a native watch" do
        it "keeps the last lower-half slot even with an odd limit" do
          NativeWatch.fits?(0, 2_u64).should be_true
          NativeWatch.fits?(127, 256_u64).should be_true
          NativeWatch.fits?(127, 257_u64).should be_true
          NativeWatch.fits?(Int32::MAX, 4_294_967_296_u64).should be_true
          NativeWatch.fits?(Int32::MAX, UInt64::MAX).should be_true
        end
      end

      context "just past the boundary of a native watch" do
        it "rejects a failed open, a missing budget and the first reserved slot" do
          NativeWatch.fits?(-1, UInt64::MAX).should be_false
          NativeWatch.fits?(0, 0_u64).should be_false
          NativeWatch.fits?(0, 1_u64).should be_false
          NativeWatch.fits?(128, 256_u64).should be_false
          NativeWatch.fits?(128, 257_u64).should be_false
          NativeWatch.fits?(Int32::MAX, 4_294_967_295_u64).should be_false
        end
      end
    end

    describe "#watch" do
      it "keeps the old native subscription live after a rejected replacement with a NUL" do
        with_tempfile("old-nul", "partial-nul") do |original, partial|
          File.write(original, "one")
          File.write(partial, "two")
          watcher = NativeWatch.new(1.millisecond)
          begin
            watcher.watch(Set{original})
            held = watcher.@watched_fds[original]
            expect_raises(ArgumentError, "String contains null byte") do
              watcher.watch(Set{partial, "bad\0name"})
            end
            File.write(original, "changed")
            changed_paths(watcher).should eq([original])
            watcher.@polling.should be_nil
            watcher.@watched_fds.keys.should eq([original])
            watcher.@watched_fds[original].should eq(held)
            watcher.@fd_to_path.keys.should eq([held])
            watcher.@fd_to_path[held].should eq(original)
          ensure
            watcher.close
          end
        end
      end

      it "keeps the old native subscription live after a rejected replacement with a failed fallback" do
        with_tempfile("old-loop", "partial-loop", "rejected-loop") do |original, partial, fault|
          File.write(original, "one")
          File.write(partial, "two")
          File.symlink(fault, fault)
          watcher = NativeWatch.new(1.millisecond)
          begin
            watcher.watch(Set{original})
            held = watcher.@watched_fds[original]
            error = expect_raises(File::Error) do
              watcher.watch(Set{partial, fault})
            end
            error.os_error.should eq(Errno::ELOOP)
            File.write(original, "changed")
            changed_paths(watcher).should eq([original])
            watcher.@polling.should be_nil
            watcher.@watched_fds.keys.should eq([original])
            watcher.@watched_fds[original].should eq(held)
            watcher.@fd_to_path.keys.should eq([held])
            watcher.@fd_to_path[held].should eq(original)
          ensure
            watcher.close
          end
        end
      end

      it "releases the old registrations and the triggering descriptor before polling every path" do
        with_tempfile("first", "last") do |first, last|
          File.write(first, "one")
          File.write(last, "two")
          # Calibrate with the real slots in this process. Only the second
          # file crosses the limit on the next identical acquisition.
          probe = LibC.kqueue
          first_slot = LibC.open(first, LibC::O_RDONLY | LibC::O_CLOEXEC)
          last_slot = LibC.open(last, LibC::O_RDONLY | LibC::O_CLOEXEC)
          begin
            probe.should be >= 0
            first_slot.should be > probe
            last_slot.should be > first_slot
          ensure
            LibC.close(last_slot) if last_slot >= 0
            LibC.close(first_slot) if first_slot >= 0
            LibC.close(probe) if probe >= 0
          end

          watcher = NativeWatch.new(1.millisecond, last_slot.to_u64 * 2_u64)
          begin
            queue = watcher.@kq
            watcher.@watched_fds.should be_empty
            watcher.watch(Set{first})
            watcher.@polling.should be_nil
            watcher.@watched_fds[first].should eq(first_slot)
            watcher.@fd_to_path[first_slot].should eq(first)
            LibC.fcntl(first_slot, LibC::F_GETFD).bits_set?(LibC::FD_CLOEXEC).should be_true
            watcher.watch(Set{first, last})
            watcher.@kq.should eq(-1), "Switch on the first reserved descriptor"
            watcher.@watched_fds.should be_empty
            watcher.@fd_to_path.should be_empty
            released_watch_slot(queue, "queue")
            released_watch_slot(first_slot, "previous file")
            released_watch_slot(last_slot, "triggering file")

            polling = watcher.@polling || fail "The triggering file must switch the complete set to polling"
            polling.@fingerprints.keys.should eq([first, last])
            previous = File.info(last).modification_time
            File.write(last, "six")
            File.touch(last, previous)
            File.info(last).modification_time.should eq(previous)
            changed_paths(watcher).should eq([last])
            File.write(first, "ten")
            changed_paths(watcher).should eq([first])
            watcher.watch(Set{last})
            watcher.@polling.should be(polling)
            polling.@fingerprints.keys.should eq([last]), "Forget removed polling paths"
            File.write(first, "off")
            File.write(last, "end")
            changed_paths(watcher).should eq([last])

            successor = LibC.kqueue
            begin
              successor.should eq(queue)
              watcher.close
              watcher.close
              LibC.fcntl(successor, LibC::F_GETFD).should_not eq(-1)
              polling.@fingerprints.should be_empty
            ensure
              LibC.close(successor) if successor >= 0
            end
          ensure
            watcher.close
          end
        end
      end

      context "at the boundary of an available descriptor" do
        it "keeps the handle selected by the native backend through a rewrite" do
          with_tempfile("rewrite", "replacement") do |path, replacement|
            File.write(path, "before")
            watcher = NativeWatch.new
            begin
              watcher.watch(Set{path})
              held = watcher.@watched_fds[path]
              watcher.@fd_to_path[held].should eq(path)
              File.write(replacement, "after")
              File.rename(replacement, path)
              changed_paths(watcher).should eq([path])
              current = watcher.@watched_fds[path]
              watcher.@fd_to_path[current].should eq(path)
              File.write(path, "again")
              changed_paths(watcher).should eq([path])
            ensure
              watcher.close
            end
          end
        end
      end

      context "just past the boundary of an available descriptor" do
        it "retains a missing input for recreation and refuses registration after close" do
          with_tempfile("present", "missing") do |present, missing|
            File.write(present, "before")
            watcher = NativeWatch.new(1.millisecond)
            begin
              watcher.watch(Set{present})
              held = watcher.@watched_fds[present]
              watcher.watch(Set{present, missing})
              released_watch_slot(held, "previous file")
              File.write(missing, "created")
              changed_paths(watcher).should eq([missing])
              watcher.close
              expect_raises(IO::Error, "watcher is closed") { watcher.watch(Set{present}) }
            ensure
              watcher.close
            end
          end
        end
      end
    end

    describe "#wait_for_changes" do
      it "honors an already requested stop without reading a released queue" do
        watcher = NativeWatch.new
        watcher.close
        stop = Channel(Nil).new
        stop.close
        watcher.wait_for_changes(Time::Span.zero, stop).should be_empty
      end

      context "at the boundary of a file replacement" do
        it "detects a deletion once and a later creation of the same name" do
          with_tempfile("removed") do |path|
            File.write(path, "one")
            watcher = NativeWatch.new(1.millisecond)
            begin
              watcher.watch(Set{path})
              File.delete(path)
              changed_paths(watcher).should eq([path])
              polling = watcher.@polling || fail "a deleted path must stay observable"
              polling.@fingerprints.has_key?(path).should be_true
              polling.@fingerprints[path].should be_nil
              File.write(path, "two")
              changed_paths(watcher).should eq([path])
              polling.@fingerprints[path].should_not be_nil
            ensure
              watcher.close
            end
          end
        end
      end

      context "just past the boundary of a live queue" do
        it "propagates the kernel error when there was no stop" do
          watcher = NativeWatch.new
          watcher.close
          error = expect_raises(RuntimeError) do
            watcher.wait_for_changes(Time::Span.zero, Channel(Nil).new)
          end
          error.os_error.should eq(Errno::EBADF)
          error.message.should eq("kevent wait: #{Errno::EBADF.message}")
        end
      end
    end
  end
{% end %}
