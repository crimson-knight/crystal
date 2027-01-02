require "digest/sha256"
require "./transitions"

module Crystal
  module Watch
    # Abstract base class for file watching implementations.
    #
    # Subclasses implement platform-specific file watching (kqueue, inotify)
    # or a portable polling fallback.
    abstract class FileWatcher
      # Register a set of files to watch for changes.
      # Replaces any previously watched file set.
      abstract def watch(files : Set(String)) : Nil

      # Waits for a change and returns the affected paths after *debounce*.
      # Closing *stop* cancels an active wait or debounce and returns an
      # empty list. The caller still owns the watcher and closes it.
      abstract def wait_for_changes(debounce : Time::Span, stop : Channel(Nil)) : Array(String)

      # Closing the channel wakes the owner even during a long debounce.
      protected def stopped_during?(duration : Time::Span, stop : Channel(Nil)) : Bool
        select
        when stop.receive?
          true
        when timeout(duration)
          stop.closed?
        end
      end

      # Release all resources (file descriptors, etc).
      abstract def close : Nil

      # Factory method: returns the best available FileWatcher for the platform.
      def self.create(force_polling : Bool = false, poll_interval : Time::Span = 1.second) : FileWatcher
        if force_polling
          return Polling.new(poll_interval)
        end

        {% if flag?(:darwin) || flag?(:freebsd) || flag?(:openbsd) %}
          KqueueWatcher.new(poll_interval)
        {% elsif flag?(:linux) %}
          InotifyWatcher.new(poll_interval)
        {% else %}
          Polling.new(poll_interval)
        {% end %}
      end
    end

    # The backend supplies one wait or one nonblocking drain. A closed
    # stop channel cancels both the initial wait and a pending debounce.
    abstract class BatchedWatcher < FileWatcher
      protected def refresh(paths : Set(String)) : Nil
      end

      # Collects changes from *read*. Its second argument permits the
      # initial wait and requests a nonblocking drain after debounce.
      def wait_for_changes(debounce : Time::Span, stop : Channel(Nil), &read : Set(String), Bool -> Nil) : Array(String)
        changed = Set(String).new
        pending = !debounce.zero?
        loop do
          case Transitions.batch(stop.closed?, !changed.empty?, pending)
          in .wait?
            read.call(changed, true)
          in .debounce?
            break if stopped_during?(debounce, stop)
            pending = false
            read.call(changed, false)
          in .deliver?
            refresh(changed)
            return stop.closed? ? [] of String : changed.to_a
          in .stop?
            break
          end
        end
        [] of String
      end
    end

    # A native registration must cover the whole request. Both backends
    # stage their additions and release provisional handles on refusal.
    # A refused replacement leaves the last complete state available.
    abstract class NativeWatcher < BatchedWatcher
      @backend = Transitions::Backend::Native
      @polling : Polling?

      def initialize(@poll_interval : Time::Span)
      end

      @[Override]
      def watch(files : Set(String)) : Nil
        replace(files, nil)
      end

      protected abstract def read_events(paths : Set(String), stop : Channel(Nil), wait : Bool) : Nil
      protected abstract def install(files : Set(String), refresh : Set(String)?) : Bool
      protected abstract def close_queue : Nil

      protected def replace(files : Set(String), refresh : Set(String)?) : Nil
        raise IO::Error.new("watcher is closed") if @backend.closed?
        files.each &.check_no_null_byte
        native = @backend.native? && install(files, refresh)
        event = native ? Transitions::Registration::Installed : Transitions::Registration::Fallback
        destination = Transitions.backend(@backend, event)
        if destination.polling?
          # A failed read must leave the previous subscription usable.
          candidate = @polling || Polling.new(@poll_interval)
          candidate.watch(files)
          close_queue if @backend.native?
          @polling = candidate
        end
        @backend = destination
      end

      @[Override]
      def wait_for_changes(debounce : Time::Span, stop : Channel(Nil)) : Array(String)
        if polling = @polling
          return polling.wait_for_changes(debounce, stop)
        end
        super(debounce, stop) { |paths, wait| read_events(paths, stop, wait) }
      end

      @[Override]
      def close : Nil
        return if @backend.closed?
        previous = @backend
        @backend = Transitions.backend(previous, Transitions::Registration::Close)
        if polling = @polling
          polling.close
          @polling = nil
        else
          close_queue
        end
      end
    end

    # A digest keeps the polling state bounded per path. An absent file
    # stays in the set so its return is a change, even at the same mtime.
    class Polling < BatchedWatcher
      @fingerprints = {} of String => Bytes?
      @closed = false

      def initialize(@poll_interval : Time::Span = 1.second)
      end

      @[Override]
      def watch(files : Set(String)) : Nil
        raise IO::Error.new("watcher is closed") if @closed
        files.each &.check_no_null_byte
        current = {} of String => Bytes?
        files.each { |path| current[path] = fingerprint(path) }
        @fingerprints = current
      end

      private def fingerprint(path : String) : Bytes?
        ::Digest::SHA256.new.file(path).final
      rescue File::NotFoundError
        nil
      end

      private def scan(paths : Set(String), stop : Channel(Nil)) : Nil
        current = {} of String => Bytes?
        @fingerprints.each_key do |path|
          return if stop.closed?
          current[path] = fingerprint(path)
        end
        return if stop.closed?
        paths.concat(Transitions.changes(@fingerprints, current))
        @fingerprints = current
      end

      @[Override]
      def wait_for_changes(debounce : Time::Span, stop : Channel(Nil)) : Array(String)
        raise IO::Error.new("watcher is closed") if @closed && !stop.closed?
        super(debounce, stop) do |paths, wait|
          next if wait && stopped_during?(@poll_interval, stop)
          scan(paths, stop)
        end
      end

      @[Override]
      def close : Nil
        @closed = true
        @fingerprints.clear
      end
    end
  end
end
