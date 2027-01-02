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
      class KqueueWatcher < NativeWatcher
        # Maps file path -> open file descriptor
        @watched_fds : Hash(String, Int32) = {} of String => Int32
        # Maps file descriptor -> file path (reverse lookup)
        @fd_to_path : Hash(Int32, String) = {} of Int32 => String
        @kq : Int32

        # Uses native slots below half of *limit*. If any slot is unavailable,
        # polls the entire set every *poll_interval* after a complete first scan.
        def initialize(poll_interval : Time::Span = 1.second, @limit : UInt64 = KqueueWatcher.descriptor_limit)
          super(poll_interval)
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

        # Preserve existing subscriptions until every new descriptor is
        # ready. A refusal releases just the provisional descriptors.
        @[Override]
        protected def install(files : Set(String), refresh : Set(String)?) : Bool
          staged = {} of String => Int32
          begin
            files.each do |path|
              next if @watched_fds.has_key?(path) && !refresh.try(&.includes?(path))
              fd = open_watch(path) || return false
              staged[path] = fd
            end
            @watched_fds.keys.each do |path|
              remove_watch(path) if staged.has_key?(path) || !files.includes?(path)
            end
            staged.each do |path, fd|
              @watched_fds[path] = fd
              @fd_to_path[fd] = path
            end
            staged.clear
            true
          ensure
            staged.each_value { |fd| LibC.close(fd) }
          end
        end

        @[Override]
        protected def read_events(paths : Set(String), stop : Channel(Nil), wait : Bool) : Nil
          # A blocking kevent can strand the signal fiber on a single
          # scheduler. Yield between empty reads and during debounce.
          collect_changes(paths, stop)
          stopped_during?(25.milliseconds, stop) if wait && paths.empty? && !stop.closed?
        end

        @[Override]
        protected def refresh(paths : Set(String)) : Nil
          # An atomic save replaces the vnode. Keep every path until all
          # new vnodes or a complete polling snapshot are available.
          replace(@watched_fds.keys.to_set, paths)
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
              event = events[index]
              if event.flags.bits_set?(LibC::EV_ERROR)
                raise IO::Error.new("kevent reported error #{event.data}")
              end
              if path = @fd_to_path[event.ident.to_i32]?
                changed << path
              end
            end
            break if count < events.size
          end
        end

        @[Override]
        protected def close_queue : Nil
          return if @kq == -1
          @watched_fds.each_value { |fd| LibC.close(fd) }
          @watched_fds.clear
          @fd_to_path.clear
          LibC.close(@kq)
          @kq = -1
        end

        private def open_watch(path : String) : Int32?
          fd = LibC.open(path.check_no_null_byte, LibC::O_RDONLY | LibC::O_CLOEXEC)
          unless KqueueWatcher.fits?(fd, @limit)
            LibC.close(fd) if fd >= 0
            return nil
          end

          kevent = LibC::Kevent.new
          kevent.ident = LibC::SizeT.new!(fd)
          kevent.filter = LibC::EVFILT_VNODE
          kevent.flags = LibC::EV_ADD | LibC::EV_CLEAR
          kevent.fflags = LibC::NOTE_WRITE | LibC::NOTE_DELETE | LibC::NOTE_RENAME | LibC::NOTE_ATTRIB
          if LibC.kevent(@kq, pointerof(kevent), 1, nil, 0, nil) == -1
            LibC.close(fd)
            return nil
          end
          fd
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
