require "sync/mutex"

module Crystal
  # The cleanups that run when `SIGINT`, `SIGTERM` or `SIGHUP` stops the
  # compiler: deleting the throwaway directories of straight-through builds
  # (`ThrowawayDirectories`) and the executable that `run`, `spec` and
  # `eval` reserve (`TempExecutable`).
  #
  # A process keeps one handler per signal, so every part of the compiler
  # that cleans up on a signal registers here instead of trapping the signal
  # itself; the one handler runs every registered cleanup, then lets the
  # signal take its default action, so the process ends as it would have. A
  # signal the process was started with ignored (`nohup`, `trap "" INT` in a
  # script) stays ignored, and the compiler goes on as it would have.
  module SignalCleanup
    # The signals whose handler runs the cleanups.
    LIST_OF_SIGNALS = {% if flag?(:unix) %} [Signal::INT, Signal::TERM, Signal::HUP] {% else %} [] of Signal {% end %}

    # Each part of the compiler registers at most one cleanup per process,
    # so this list holds a few entries at most.
    @@list_of_cleanups = [] of ->
    @@lock = Sync::Mutex.new
    # Held while cleanups run: a second signal that arrives meanwhile waits
    # until they have finished before it ends the process.
    @@run_lock = Sync::Mutex.new
    @@handlers_installed = false

    # Runs *cleanup* when one of `LIST_OF_SIGNALS` stops the process.
    def self.register(&cleanup : ->) : Nil
      @@lock.synchronize do
        install_handlers unless @@handlers_installed
        @@list_of_cleanups << cleanup
      end
    end

    # Runs every registered cleanup, each at most once. A cleanup that
    # raises `File::Error` does not keep the others from running. A call
    # made while another call runs cleanups returns once those have
    # finished.
    def self.run_cleanups : Nil
      @@run_lock.synchronize do
        list_of_cleanups = @@lock.synchronize do
          @@list_of_cleanups.dup.tap { @@list_of_cleanups.clear }
        end
        list_of_cleanups.each do |cleanup|
          cleanup.call
        rescue File::Error
          # The cleanup could not delete everything; the others still run.
        end
      end
    end

    # Whether the process ignores *signal* (`SIG_IGN`). Always `false` on
    # platforms without POSIX signals.
    def self.ignored?(signal : Signal) : Bool
      {% if flag?(:unix) %}
        action = LibC::Sigaction.new
        LibC.sigaction(signal.value, nil, pointerof(action)) == 0 &&
          action.sa_sigaction.pointer == LibC::SIG_IGN.pointer
      {% else %}
        false
      {% end %}
    end

    private def self.install_handlers : Nil
      @@handlers_installed = true
      LIST_OF_SIGNALS.each do |signal|
        next if ignored?(signal)

        signal.trap do |received|
          run_cleanups
        ensure
          received.reset
          Process.signal(received, Process.pid)
          Process.exit(128 + received.value)
        end
      end
    end
  end
end
