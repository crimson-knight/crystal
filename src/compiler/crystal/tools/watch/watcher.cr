require "./file_watcher"
require "./kqueue_watcher"
require "./inotify_watcher"

module Crystal
  module Watch
    class Watcher
      @compiler : Compiler
      @sources : Array(Compiler::Source)
      @output_filename : String
      @run_mode : Bool
      @run_args : Array(String)
      @clear_screen : Bool
      @debounce : Time::Span
      @file_watcher : FileWatcher
      @running_process : Process?
      @color : Bool
      @stop = Channel(Nil).new

      def initialize(
        @compiler : Compiler,
        @sources : Array(Compiler::Source),
        @output_filename : String,
        @run_mode : Bool = false,
        @run_args : Array(String) = [] of String,
        @clear_screen : Bool = false,
        @debounce : Time::Span = 300.milliseconds,
        @file_watcher : FileWatcher = FileWatcher.create,
        @color : Bool = true,
      )
      end

      # Compiles and observes the active inputs until interrupted. The owner
      # reaps the running child, closes its watches and reports the stop once.
      def run : Nil
        entries = @sources.map(&.filename).to_set
        setup_signal_handler
        step = Transitions::Step::Start
        inputs = nil
        listening = false
        changes = [] of String
        loop do
          step = Transitions.advance(step, @stop.closed?, !inputs.nil?, listening, @run_mode, !changes.empty?)
          case step
          when .compile?
            inputs = compile_files
          when .register?
            # If the first build failed, its entry points are the only
            # known inputs. Later failures retain the last complete set.
            paths = inputs || entries
            paths.concat(entries) if inputs
            raise IO::Error.new("no files to watch") if paths.empty?
            @file_watcher.watch(paths)
            listening = true
            subscribed(paths.size.to_u32) if inputs && !@stop.closed?
          when .launch?
            spawn_run
          when .wait?
            waiting
            changes = @file_watcher.wait_for_changes(@debounce, @stop)
          when .changed?
            kill_running_process if @run_mode
            notify_changes(changes) unless @stop.closed?
          when .stop?
            break
          end
        end
      rescue ex : IO::Error | ArgumentError
        raise Crystal::Error.new("Watch failed: #{ex.message}")
      ensure
        begin
          kill_running_process if @run_mode
        ensure
          @file_watcher.close
          interrupted if @stop.closed?
        end
      end

      protected def compile_files : Set(String)?
        clear_terminal if @clear_screen
        source_file = @sources.first?.try(&.filename) || "unknown"
        print_status "Compiling #{Crystal.relative_filename(source_file)}..."

        fresh_sources = @sources.map do |source|
          Compiler::Source.new(source.filename, File.read(source.filename))
        end
        result = @compiler.compile(fresh_sources, @output_filename)
        result.program.requires.dup
      rescue ex : Crystal::CodeError
        ex.color = @color
        STDERR.puts ex
        print_error "Compilation failed (watching for changes...)"
        nil
      rescue ex : Crystal::Error
        STDERR.puts ex.message
        print_error "Compilation failed (watching for changes...)"
        nil
      rescue ex : IO::Error
        STDERR.puts ex.message
        print_error "File read error (watching for changes...)"
        nil
      end

      protected def subscribed(count : UInt32) : Nil
        print_success "Compiled successfully (watching #{count} files)"
      end

      protected def waiting : Nil
        print_status "Watching for changes..."
      end

      protected def notify_changes(paths : Array(String)) : Nil
        paths.each do |path|
          print_status "Changed: #{Crystal.relative_filename(path)}"
        end
        STDOUT.puts
      end

      protected def interrupted : Nil
        STDERR.puts "\n[watch] Interrupted, shutting down..."
      end

      protected def spawn_run : Nil
        executable = @output_filename

        if wasm_target?
          wasmtime = find_wasmtime
          unless wasmtime
            print_error "wasmtime not found in PATH. Cannot run WASM binary."
            return
          end

          args = ["run", "--wasm", "exceptions", executable] + @run_args
          print_status "Running via wasmtime: #{executable}"
          @running_process = Process.new(
            wasmtime,
            args: args,
            input: Process::Redirect::Inherit,
            output: Process::Redirect::Inherit,
            error: Process::Redirect::Inherit
          )
        else
          print_status "Running: #{executable}"
          @running_process = Process.new(
            File.expand_path(executable),
            args: @run_args,
            input: Process::Redirect::Inherit,
            output: Process::Redirect::Inherit,
            error: Process::Redirect::Inherit
          )
        end
      end

      protected def kill_running_process : Nil
        process = @running_process
        return unless process
        @running_process = nil
        begin
          unless process.terminated?
            process.terminate
            20_u8.times do
              break if process.terminated?
              sleep 100.milliseconds
            end
            process.terminate(graceful: false) unless process.terminated?
          end
        rescue ex : RuntimeError
          # The child can finish between checking its status and signaling it.
          raise ex unless ex.os_error == Errno::ESRCH
        end
        process.wait
      end

      private def wasm_target? : Bool
        @compiler.codegen_target.architecture == "wasm32"
      end

      private def find_wasmtime : String?
        # Check common locations
        home_wasmtime = File.join(::Path.home, ".wasmtime", "bin", "wasmtime")
        return home_wasmtime if File::Info.executable?(home_wasmtime)

        Process.find_executable("wasmtime")
      end

      private def clear_terminal : Nil
        STDOUT.print "\e[2J\e[H"
      end

      protected def setup_signal_handler : Nil
        {% unless flag?(:wasm32) %}
          # The handler runs in a separate fiber. Only the watch loop owns
          # the queue, the running child and the shutdown notice.
          stop = @stop
          Signal::INT.trap { stop.close }
        {% end %}
      end

      private def print_status(message : String)
        if @color
          STDOUT.puts "[watch] #{message}".colorize(:cyan)
        else
          STDOUT.puts "[watch] #{message}"
        end
      end

      private def print_success(message : String)
        if @color
          STDOUT.puts "[watch] #{message}".colorize(:green)
        else
          STDOUT.puts "[watch] #{message}"
        end
      end

      private def print_error(message : String)
        if @color
          STDERR.puts "[watch] #{message}".colorize(:red)
        else
          STDERR.puts "[watch] #{message}"
        end
      end
    end
  end
end
