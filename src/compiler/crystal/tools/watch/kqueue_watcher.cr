{% if flag?(:darwin) || flag?(:freebsd) || flag?(:openbsd) %}
  require "c/fcntl"
  require "c/sys/event"
  require "c/sys/resource"

  module Crystal
    module Watch
      # Native file watcher for macOS/BSD using kqueue and EVFILT_VNODE.
      #
      # Watches individual files by opening read-only file descriptors and
      # registering them with kqueue for vnode events (write, delete, rename, etc).
      class KqueueWatcher < FileWatcher
        # Maps file path -> open file descriptor
        @watched_fds : Hash(String, Int32) = {} of String => Int32
        # Maps file descriptor -> file path (reverse lookup)
        @fd_to_path : Hash(Int32, String) = {} of Int32 => String
        @kq : Int32

        @polling : Polling?

        def initialize(@poll_interval : Time::Span = 1.second, @limit : UInt64 = KqueueWatcher.descriptor_limit)
          @kq = LibC.kqueue
          raise RuntimeError.from_errno("kqueue") if @kq == -1
        end

        # An unknown limit gives native registration no budget.
        def self.descriptor_limit : UInt64
          return 0_u64 unless LibC.getrlimit(LibC::RLIMIT_NOFILE, out limit) == 0
          limit.rlim_cur.to_u64
        end

        # Keep the upper half free for the compiler, linker and child.
        # Check the actual slot because other descriptors may already be open.
        def self.fits?(fd : Int32, limit : UInt64) : Bool
          fd >= 0 && fd.to_u64 < limit // 2_u8
        end

        @[Override]
        def watch(files : Set(String)) : Nil
          if polling = @polling
            return polling.watch(files)
          end
          raise IO::Error.new("watcher is closed") if @kq == -1

          old_paths = @watched_fds.keys.to_set
          (old_paths - files).each { |path| remove_watch(path) }
          (files - old_paths).each do |path|
            return switch_to_polling(files) unless add_watch(path)
          end
        end

        # Release every partial registration before polling the whole set.
        # Stay on this backend for subsequent edits and membership changes.
        private def switch_to_polling(files : Set(String)) : Nil
          close_queue
          polling = Polling.new(@poll_interval)
          @polling = polling
          polling.watch(files)
        end

        @[Override]
        def wait_for_changes(debounce : Time::Span, stop : Channel(Nil)) : Array(String)
          if polling = @polling
            return polling.wait_for_changes(debounce, stop)
          end
          changed = Set(String).new

          # Blocking this thread in kevent can strand the signal fiber on
          # a single scheduler. Wait cooperatively between native reads.
          until stop.closed?
            collect_changes(changed, stop)
            break unless changed.empty?
            return [] of String if stopped_during?(25.milliseconds, stop)
          end
          return [] of String if stop.closed?
          unless debounce.zero?
            return [] of String if stopped_during?(debounce, stop)
            collect_changes(changed, stop)
          end

          # An atomic save replaces the vnode. If the path is temporarily
          # missing, polling must retain it until it reappears.
          changed.each do |path|
            return [] of String if stop.closed?
            remove_watch(path)
            unless add_watch(path)
              switch_to_polling(@watched_fds.keys.to_set.add(path))
              break
            end
          end
          changed.to_a
        end

        private def collect_changes(changed : Set(String), stop : Channel(Nil)) : Nil
          buffer = uninitialized LibC::Kevent[32]
          events = buffer.to_slice
          timeout = LibC::Timespec.new
          until stop.closed?
            count = LibC.kevent(@kq, nil, 0, events.to_unsafe, events.size, pointerof(timeout))
            if count == -1
              next if Errno.value == Errno::EINTR
              raise RuntimeError.from_errno("kevent wait")
            end
            count.times do |index|
              if path = @fd_to_path[events[index].ident.to_i32]?
                changed << path
              end
            end
            break if count < events.size
          end
        end

        @[Override]
        def close : Nil
          @polling.try &.close
          @polling = nil
          close_queue
        end

        private def close_queue : Nil
          return if @kq == -1
          @watched_fds.each_value { |fd| LibC.close(fd) }
          @watched_fds.clear
          @fd_to_path.clear
          LibC.close(@kq)
          @kq = -1
        end

        private def add_watch(path : String) : Bool
          fd = LibC.open(path.check_no_null_byte, LibC::O_RDONLY | LibC::O_CLOEXEC)
          unless KqueueWatcher.fits?(fd, @limit)
            LibC.close(fd) if fd >= 0
            return false
          end

          kevent = LibC::Kevent.new
          kevent.ident = LibC::SizeT.new!(fd)
          kevent.filter = LibC::EVFILT_VNODE
          kevent.flags = LibC::EV_ADD | LibC::EV_CLEAR
          kevent.fflags = LibC::NOTE_WRITE | LibC::NOTE_DELETE | LibC::NOTE_RENAME | LibC::NOTE_ATTRIB
          if LibC.kevent(@kq, pointerof(kevent), 1, nil, 0, nil) == -1
            LibC.close(fd)
            return false
          end
          @watched_fds[path] = fd
          @fd_to_path[fd] = path
          true
        end

        private def remove_watch(path : String) : Nil
          if fd = @watched_fds.delete(path)
            @fd_to_path.delete(fd)
            LibC.close(fd)
          end
        end
      end
    end
  end
{% end %}
