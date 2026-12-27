require "digest/sha256"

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

      # Block until at least one watched file changes.
      # Returns the list of changed file paths after debouncing.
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
          InotifyWatcher.new
        {% else %}
          Polling.new(poll_interval)
        {% end %}
      end
    end

    # A digest keeps the polling state bounded per path. An absent file
    # stays in the set so its return is a change, even at the same mtime.
    class Polling < FileWatcher
      @fingerprints = {} of String => Bytes?

      def initialize(@poll_interval : Time::Span = 1.second)
      end

      @[Override]
      def watch(files : Set(String)) : Nil
        current = {} of String => Bytes?
        files.each { |path| current[path] = fingerprint(path) }
        @fingerprints = current
      end

      private def fingerprint(path : String) : Bytes?
        ::Digest::SHA256.digest(File.read(path))
      rescue File::NotFoundError
        nil
      end

      private def scan(changed : Set(String), stop : Channel(Nil)) : Nil
        @fingerprints.each do |path, previous|
          return if stop.closed?
          current = fingerprint(path)
          next if current == previous
          @fingerprints[path] = current
          changed << path
        end
      end

      @[Override]
      def wait_for_changes(debounce : Time::Span, stop : Channel(Nil)) : Array(String)
        changed = Set(String).new
        loop do
          return [] of String if stopped_during?(@poll_interval, stop)
          scan(changed, stop)
          break unless changed.empty?
        end
        unless debounce.zero?
          return [] of String if stopped_during?(debounce, stop)
          scan(changed, stop)
        end
        stop.closed? ? [] of String : changed.to_a
      end

      @[Override]
      def close : Nil
        @fingerprints.clear
      end
    end
  end
end
