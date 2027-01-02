{% if flag?(:linux) %}
  lib LibInotify
    fun inotify_init1(flags : LibC::Int) : LibC::Int
    fun inotify_add_watch(fd : LibC::Int, pathname : LibC::Char*, mask : UInt32) : LibC::Int
    fun inotify_rm_watch(fd : LibC::Int, wd : LibC::Int) : LibC::Int
  end

  module Crystal
    module Watch
      # inotify event masks
      IN_MODIFY      = 0x00000002_u32
      IN_CLOSE_WRITE = 0x00000008_u32
      IN_CREATE      = 0x00000100_u32
      IN_DELETE      = 0x00000200_u32
      IN_MOVED_FROM  = 0x00000040_u32
      IN_MOVED_TO    = 0x00000080_u32
      IN_DELETE_SELF = 0x00000400_u32
      IN_MOVE_SELF   = 0x00000800_u32
      IN_Q_OVERFLOW  = 0x00004000_u32
      IN_IGNORED     = 0x00008000_u32
      IN_NONBLOCK    =           2048 # O_NONBLOCK

      # Size of the inotify_event struct header (without the name field)
      # struct inotify_event { int wd; uint32_t mask; uint32_t cookie; uint32_t len; char name[]; }
      INOTIFY_EVENT_SIZE = 16

      # Native file watcher for Linux using inotify.
      #
      # Watches directories containing the target files rather than individual
      # files, which is more efficient and avoids hitting inotify watch limits.
      # Events are filtered to only report changes to files in the watched set.
      class InotifyWatcher < NativeWatcher
        # The inotify file descriptor
        @inotify_fd : Int32
        # IO wrapper for blocking reads
        @inotify_io : IO::FileDescriptor
        # Maps directory path -> watch descriptor
        @dir_watches : Hash(String, Int32) = {} of String => Int32
        # Maps watch descriptor -> directory path
        @wd_to_dir : Hash(Int32, String) = {} of Int32 => String
        # Set of watched file paths (absolute)
        @watched_files : Set(String) = Set(String).new

        # Uses *poll_interval* when a complete directory watch is unavailable.
        def initialize(poll_interval : Time::Span = 1.second)
          super(poll_interval)
          @inotify_fd = LibInotify.inotify_init1(IN_NONBLOCK)
          if @inotify_fd == -1
            raise RuntimeError.from_errno("inotify_init1")
          end
          @inotify_io = IO::FileDescriptor.new(@inotify_fd, blocking: false)
          @inotify_io.read_timeout = 100.milliseconds
        end

        # Stage directory additions. An alias of an existing directory can
        # have the same watch number, so polling must cover both names.
        @[Override]
        protected def install(files : Set(String), refresh : Set(String)?) : Bool
          directories = Set(String).new
          files.each { |path| directories << File.dirname(path) }
          mask = IN_MODIFY | IN_CLOSE_WRITE | IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_MOVE_SELF | IN_DELETE_SELF
          staged = {} of Int32 => String
          begin
            directories.each do |dir|
              next if @dir_watches.has_key?(dir)
              wd = LibInotify.inotify_add_watch(@inotify_fd, dir.check_no_null_byte, mask)
              return false if wd == -1 || @wd_to_dir.has_key?(wd) || staged.has_key?(wd)
              staged[wd] = dir
            end
            @dir_watches.keys.each do |dir|
              next if directories.includes?(dir)
              wd = @dir_watches[dir]
              remove_directory(wd)
              @dir_watches.delete(dir)
              @wd_to_dir.delete(wd)
            end
            staged.each do |wd, dir|
              @dir_watches[dir] = wd
              @wd_to_dir[wd] = dir
            end
            staged.clear
            @watched_files = files.dup
            true
          ensure
            staged.each_key { |wd| remove_directory(wd) } unless @inotify_io.closed?
          end
        end

        private def remove_directory(wd : Int32) : Nil
          return if LibInotify.inotify_rm_watch(@inotify_fd, wd) == 0
          # The kernel may already have retired a deleted directory.
          return if Errno.value == Errno::EINVAL
          error = IO::Error.from_errno("inotify_rm_watch")
          close
          raise error
        end

        @buffer = Bytes.new(4096)

        @[Override]
        protected def read_events(paths : Set(String), stop : Channel(Nil), wait : Bool) : Nil
          if wait
            begin
              wait_readable
            rescue IO::TimeoutError
              return
            end
          end
          until stop.closed?
            bytes_read = LibC.read(@inotify_fd, @buffer.to_unsafe, @buffer.size)
            if bytes_read == -1
              next if Errno.value == Errno::EINTR
              break if Errno.value == Errno::EAGAIN
              raise IO::Error.from_errno("inotify read")
            end
            raise IO::Error.new("unexpected end of inotify stream") if bytes_read == 0
            parse_inotify_events(@buffer, bytes_read.to_i32, paths)
            break if wait
          end
        end

        # Bound an idle wait so the signal fiber can end the session.
        protected def wait_readable : Nil
          Crystal::EventLoop.current.wait_readable(@inotify_io)
        end

        @[Override]
        protected def close_queue : Nil
          # Closing the owning descriptor also removes its directory watches.
          @dir_watches.clear
          @wd_to_dir.clear
          @watched_files.clear
          @inotify_io.close
        end

        protected def parse_inotify_events(buf : Bytes, bytes_read : Int32, changed : Set(String)) : Nil
          offset = 0
          while offset < bytes_read
            remaining = bytes_read - offset
            if remaining < INOTIFY_EVENT_SIZE || bytes_read > buf.size
              raise IO::Error.new("incomplete inotify event header")
            end
            wd = IO::ByteFormat::SystemEndian.decode(Int32, buf[offset, 4])
            mask = IO::ByteFormat::SystemEndian.decode(UInt32, buf[offset + 4, 4])
            length = IO::ByteFormat::SystemEndian.decode(UInt32, buf[offset + 12, 4])
            raise IO::Error.new("inotify queue overflow") if mask.bits_set?(IN_Q_OVERFLOW)
            if length > (remaining - INOTIFY_EVENT_SIZE).to_u32
              raise IO::Error.new("incomplete inotify event name")
            end
            offset += INOTIFY_EVENT_SIZE
            if dir = @wd_to_dir[wd]?
              unless (mask & (IN_DELETE_SELF | IN_MOVE_SELF | IN_IGNORED)).zero?
                raise IO::Error.new("lost inotify directory watch for #{dir}")
              end
              if length > 0
                bytes = buf[offset, length.to_i32]
                end_index = bytes.index(0_u8) || raise IO::Error.new("unterminated inotify event name")
                path = File.join(dir, String.new(bytes[0, end_index]))
                changed << path if @watched_files.includes?(path)
              end
            end
            offset += length.to_i32
          end
        end
      end
    end
  end
{% end %}
