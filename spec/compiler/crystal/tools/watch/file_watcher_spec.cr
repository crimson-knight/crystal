# crystal: strict
require "spec"
require "../../../../support/tempfile"
require "compiler/crystal/tools/watch/file_watcher"
require "compiler/crystal/tools/watch/kqueue_watcher"
require "compiler/crystal/tools/watch/inotify_watcher"

private def changed_paths(watcher : Crystal::Watch::FileWatcher, debounce : Time::Span = Time::Span.zero) : Array(String)
  stop = Channel(Nil).new
  spawn do
    select
    when stop.receive?
    when timeout(3.seconds)
      stop.close
    end
  end
  result = watcher.wait_for_changes(debounce, stop)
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

private def interrupt_pause(watcher : Crystal::Watch::FileWatcher, waiting : Channel(Nil), debounce : Time::Span) : Array(String)
  stop = Channel(Nil).new
  changes = Channel(Array(String)).new(1)
  spawn { changes.send(watcher.wait_for_changes(debounce, stop)) }
  select
  when waiting.receive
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
  it "streams an equal-size edit beyond the first buffer with the same mtime" do
    with_tempfile("late-byte") do |path|
      prefix = "a" * 65536
      File.write(path, prefix + "b")
      watcher = Crystal::Watch::Polling.new(1.millisecond)
      begin
        watcher.watch(Set{path})
        previous = File.info(path).modification_time
        File.write(path, prefix + "c")
        File.touch(path, previous)
        File.info(path).modification_time.should eq(previous)
        changed_paths(watcher).should eq([path])
        watcher.@fingerprints[path].should eq(::Digest::SHA256.digest(prefix + "c"))
      ensure
        watcher.close
      end
    end
  end

  {% if flag?(:unix) %}
    it "keeps an earlier change pending when a later read fails" do
      with_tempfile("pending", "broken") do |pending, broken|
        File.write(pending, "one")
        File.write(broken, "two")
        watcher = Crystal::Watch::Polling.new(1.millisecond)
        begin
          watcher.watch(Set{pending, broken})
          File.write(pending, "new")
          File.delete(broken)
          File.symlink(broken, broken)
          expect_raises(File::Error) { changed_paths(watcher) }.os_error.should eq(Errno::ELOOP)
          watcher.@fingerprints[pending].should eq(::Digest::SHA256.digest("one"))
          File.delete(broken)
          File.write(broken, "two")
          changed_paths(watcher).should eq([pending])
        ensure
          watcher.close
        end
      end
    end
  {% end %}

  describe "#wait_for_changes" do
    it "leaves a long poll on the first stop request" do
      watcher = PausingWatch.new(30.seconds)
      interrupt_pause(watcher, watcher.waiting, Time::Span.zero).should be_empty
    end

    context "at the boundary of delivering an observed change" do
      it "cancels the pending batch during debounce" do
        with_tempfile("debounce") do |path|
          watcher = PausingWatch.new(1.millisecond)
          begin
            File.write(path, "before")
            watcher.watch(Set{path})
            File.write(path, "after")
            interrupt_pause(watcher, watcher.waiting, 30.seconds).should be_empty
            watcher.@fingerprints[path].should eq(::Digest::SHA256.digest("after"))
          ensure
            watcher.close
          end
        end
      end
    end

    context "just past the boundary of a readable input" do
      it "reports a closed watcher without an interrupt" do
        watcher = Crystal::Watch::Polling.new
        watcher.close
        expect_raises(IO::Error, "watcher is closed") { changed_paths(watcher) }
      end

      {% if flag?(:unix) %}
        it "propagates a symlink error while waiting for a file change" do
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
      {% end %}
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
      it "polls every requested input and releases the queue with a missing budget" do
        with_tempfile("zero-first", "zero-second") do |first, second|
          File.write(first, "one")
          File.write(second, "two")
          watcher = NativeWatch.new(1.millisecond, 0_u64)
          begin
            queue = watcher.@kq
            watcher.watch(Set{first, second})
            watcher.@kq.should eq(-1)
            watcher.@watched_fds.should be_empty
            watcher.@fd_to_path.should be_empty
            released_watch_slot(queue, "zero budget queue")
            polling = watcher.@polling || fail "A missing budget must select polling"
            polling.@fingerprints.keys.should eq([first, second])
            File.write(first, "new")
            File.write(second, "end")
            changed_paths(watcher).should eq([first, second])
          ensure
            watcher.close
          end
        end
      end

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
            # Rejection keeps the old handle. A subsequent edit can rearm
            # the vnode and acquire a different slot before retiring it.
            watcher.@polling.should be_nil
            watcher.@watched_fds.keys.should eq([original])
            watcher.@watched_fds[original].should eq(held)
            watcher.@fd_to_path.keys.should eq([held])
            watcher.@fd_to_path[held].should eq(original)
            File.write(original, "changed")
            changed_paths(watcher).should eq([original])
            current = watcher.@watched_fds[original]
            watcher.@fd_to_path.keys.should eq([current])
            watcher.@fd_to_path[current].should eq(original)
            released_watch_slot(held, "replaced file") unless held == current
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
            # Rejection keeps the old handle. A subsequent edit can rearm
            # the vnode and acquire a different slot before retiring it.
            watcher.@polling.should be_nil
            watcher.@watched_fds.keys.should eq([original])
            watcher.@watched_fds[original].should eq(held)
            watcher.@fd_to_path.keys.should eq([held])
            watcher.@fd_to_path[held].should eq(original)
            File.write(original, "changed")
            changed_paths(watcher).should eq([original])
            current = watcher.@watched_fds[original]
            watcher.@fd_to_path.keys.should eq([current])
            watcher.@fd_to_path[current].should eq(original)
            released_watch_slot(held, "replaced file") unless held == current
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

{% if flag?(:linux) %}
  private alias ActiveBackend = Crystal::Watch::InotifyWatcher
{% elsif flag?(:darwin) || flag?(:freebsd) || flag?(:openbsd) %}
  private alias ActiveBackend = Crystal::Watch::KqueueWatcher
{% else %}
  private alias ActiveBackend = Crystal::Watch::Polling
{% end %}

# Synchronize with entry into the live native wait or debounce. Never
# infer that the waiting fiber is ready from a sleep in the test.
private class ActiveWatch < ActiveBackend
  getter waiting = Channel(Nil).new(1)
  property? during_debounce = false
  @signaled = false

  def check_backend : Nil
    {% if flag?(:darwin) || flag?(:freebsd) || flag?(:openbsd) || flag?(:linux) %}
      @polling.should be_nil
    {% else %}
      @closed.should be_false
    {% end %}
  end

  private def signal_wait : Nil
    return if @signaled
    @signaled = true
    @waiting.send(nil)
  end

  @[Override]
  protected def stopped_during?(duration : Time::Span, stop : Channel(Nil)) : Bool
    signal_wait if !during_debounce? || duration == 30.seconds
    super
  end

  {% if flag?(:linux) %}
    @[Override]
    protected def wait_readable : Nil
      signal_wait unless during_debounce?
      super
    end
  {% end %}
end

describe Crystal::Watch::NativeWatcher do
  describe "#watch" do
    it "keeps only the requested native paths after a replacement" do
      with_tempfile("kept-first", "kept-last") do |first, last|
        File.write(first, "first")
        File.write(last, "last")
        watcher = ActiveWatch.new
        begin
          watcher.watch(Set{first})
          watcher.watch(Set{last})
          File.write(first, "ignored")
          File.write(last, "changed")
          changed_paths(watcher).should eq([last])
        ensure
          watcher.close
        end
      end
    end

    context "at the boundary of an empty registration" do
      it "can remove every path, then register the original path again" do
        with_tempfile("again") do |path|
          watcher = ActiveWatch.new
          begin
            File.write(path, "one")
            watcher.watch(Set{path})
            watcher.watch(Set(String).new)
            watcher.watch(Set{path})
            File.write(path, "two")
            changed_paths(watcher).should eq([path])
          ensure
            watcher.close
          end
        end
      end
    end

    context "just past the boundary of a valid input" do
      it "rejects a NUL in the basename before changing the directory set" do
        with_tempfile("nul-base") do |path|
          watcher = ActiveWatch.new
          begin
            File.write(path, "one")
            watcher.watch(Set{path})
            expect_raises(ArgumentError, "String contains null byte") { watcher.watch(Set{path + "\0suffix"}) }
            File.write(path, "two")
            changed_paths(watcher).should eq([path])
          ensure
            watcher.close
          end
        end
      end
    end
  end

  describe "#wait_for_changes" do
    it "keeps the complete set observable after a directory registration fails" do
      with_tempfile("still-watched", "missing-directory") do |known, directory|
        missing = File.join(directory, "later.cr")
        File.write(known, "one")
        watcher = ActiveWatch.new(1.millisecond)
        begin
          watcher.watch(Set{known})
          watcher.watch(Set{known, missing})
          Dir.mkdir(directory)
          File.write(missing, "created")
          changed_paths(watcher).should eq([missing])
          File.write(known, "two")
          changed_paths(watcher).should eq([known])
        ensure
          watcher.close
        end
      end
    end

    context "at the boundary of an idle subscription" do
      it "honors a stop before waiting on the new subscription" do
        watcher = ActiveWatch.new
        begin
          watcher.watch(Set(String).new)
          stop = Channel(Nil).new
          stop.close
          watcher.wait_for_changes(1.millisecond, stop).should be_empty
        ensure
          watcher.close
        end
      end
    end

    context "just past the boundary of a working fallback" do
      it "keeps a pending edit visible after the next request is rejected" do
        with_tempfile("valid", "missing-root") do |original, directory|
          missing = File.join(directory, "later.cr")
          File.write(original, "one")
          watcher = ActiveWatch.new(1.millisecond)
          begin
            watcher.watch(Set{original, missing})
            File.write(original, "two")
            expect_raises(ArgumentError, "String contains null byte") { watcher.watch(Set{"bad\0"}) }
            changed_paths(watcher).should eq([original])
          ensure
            watcher.close
          end
        end
      end
    end
  end

  describe "#close" do
    it "releases the native resources held by a live registration" do
      with_tempfile("native-close") do |path|
        File.write(path, "one")
        watcher = ActiveWatch.new
        watcher.watch(Set{path})
        watcher.close
        expect_raises(IO::Error, "watcher is closed") { watcher.watch(Set{path}) }
        {% if flag?(:linux) %}
          watcher.@backend.closed?.should be_true
          watcher.@inotify_io.closed?.should be_true
        {% elsif flag?(:darwin) || flag?(:freebsd) || flag?(:openbsd) %}
          watcher.@backend.closed?.should be_true
          watcher.@kq.should eq(-1)
        {% else %}
          watcher.@closed.should be_true
        {% end %}
      end
    end

    context "at the boundary of a second close" do
      it "leaves a closed native watcher stopped" do
        watcher = ActiveWatch.new
        watcher.close
        watcher.close
        stop = Channel(Nil).new
        stop.close
        watcher.wait_for_changes(Time::Span.zero, stop).should be_empty
      end
    end

    context "just past the boundary of native lifetime" do
      it "rejects an attempt to start again" do
        watcher = ActiveWatch.new
        watcher.close
        expect_raises(IO::Error, "watcher is closed") { watcher.watch(Set{"retired"}) }
      end
    end
  end
end

describe Crystal::Watch::BatchedWatcher do
  describe "#wait_for_changes" do
    it "delivers an update from the platform backend after a nonzero debounce" do
      with_tempfile("native-drain") do |path|
        File.write(path, "old")
        watcher = ActiveWatch.new
        begin
          watcher.watch(Set{path})
          watcher.check_backend
          File.write(path, "new")
          changed_paths(watcher, 1.millisecond).should eq([path])
        ensure
          watcher.close
        end
      end
    end

    context "at the boundary of an active native wait" do
      it "stops without an additional edit" do
        with_tempfile("active-idle") do |path|
          File.write(path, "one")
          watcher = ActiveWatch.new
          begin
            watcher.watch(Set{path})
            watcher.check_backend
            interrupt_pause(watcher, watcher.waiting, Time::Span.zero).should be_empty
          ensure
            watcher.close
          end
        end
      end
    end

    context "just past the boundary of an observed native edit" do
      it "keeps an invalid registration out of the pending batch" do
        watcher = ActiveWatch.new
        begin
          expect_raises(ArgumentError, "String contains null byte") { watcher.watch(Set{"\0"}) }
          stop = Channel(Nil).new
          stop.close
          watcher.wait_for_changes(30.seconds, stop).should be_empty
        ensure
          watcher.close
        end
      end

      it "cancels the entire pending batch during debounce" do
        with_tempfile("active-debounce") do |path|
          File.write(path, "one")
          watcher = ActiveWatch.new
          begin
            watcher.during_debounce = true
            watcher.watch(Set{path})
            watcher.check_backend
            File.write(path, "two")
            interrupt_pause(watcher, watcher.waiting, 30.seconds).should be_empty
          ensure
            watcher.close
          end
        end
      end
    end
  end
end
