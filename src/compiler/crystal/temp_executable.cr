require "file_utils"

module Crystal
  # The executable that `crystal run`, `crystal spec` and `crystal eval` link
  # into the cache directory, run once and delete.
  #
  # Every run reserves a file name of its own: the program name, the process
  # id of the compiler and a random part. The file is created exclusively, so
  # a file already at that name is never reused. The files named after the
  # executable (the `.dwarf` file `dsymutil` writes on macOS, the `.pdb` file
  # of MSVC) share its unique name. Runs that share a cache directory
  # therefore each link, run and delete their own program and debug files.
  module TempExecutable
    # The most bytes of the program name a reserved file name keeps, so the
    # name and its longest companion (`.dwarf.tmp`) stay well inside the
    # 255-byte file name limit of common file systems.
    NAME_BYTE_LIMIT = 100

    # How long a reserved executable whose compiler is no longer running is
    # kept before `.delete_stale` removes it. Its program may still be
    # running after its compiler was stopped, and needs its debug files for
    # backtraces.
    STALE_AGE = 24.hours

    # The start of every name `.reserve` gives.
    PREFIX = "crystal-run-"

    # The end of every executable name `.reserve` gives, `.exe` included on
    # Windows.
    SUFFIX = {{ flag?(:win32) ? ".tmp.exe" : ".tmp" }}

    # The endings of the files named after a reserved executable, the
    # executable's own `SUFFIX` first (see `.list_of_companion_paths`).
    LIST_OF_RESERVED_ENDINGS = list_of_companion_paths(SUFFIX)

    # The names `.reserve` gives and the names of their companion files, and
    # no others: `crystal-run-<name>-pid<process id>-<8 random characters>`
    # followed by one of `LIST_OF_RESERVED_ENDINGS`. The capture is the
    # process id of the compiler that reserved it. The playground's names
    # (`crystal-run-play-<session>-<tag>.tmp`) carry no `pid`, so they never
    # match.
    RESERVED_NAME = /\A#{PREFIX}.*-pid(\d+)-[a-z0-9]{8}(?:#{LIST_OF_RESERVED_ENDINGS.join('|') { |ending| Regex.escape(ending) }})\z/

    # Carries the identity of the file this compiler created exclusively.
    # A public output can have the same spelling as a temporary one.
    class Reservation
      getter path : String
      getter? lost = false
      @link_started = false
      @placeholder : IO::FileDescriptor

      def initialize(basename : String, dir : String, random : ::Random? = nil)
        prefix = "#{PREFIX}#{TempExecutable.name_within_limit(basename)}-pid#{Process.pid}-"
        handle, @path, _ = Crystal::System::File.mktemp(prefix, SUFFIX, dir, random)
        @placeholder = IO::FileDescriptor.new(handle: handle)
        {% if flag?(:unix) %}
          # Keep the inode alive even if its last name disappears. Only
          # this compiler needs the handle, never the linker or program.
          begin
            @placeholder.close_on_exec = true
          rescue ex : IO::Error
            @placeholder.close
            raise ex
          end
        {% else %}
          @placeholder.close
        {% end %}
      end

      # Releases the placeholder before executing the linked product.
      def close : Nil
        return if @placeholder.closed?

        # Errors and signals can arrive before the linker gets the lock.
        @lost = true unless @link_started || owns?(@path)
        @placeholder.close
      end

      # Cleans up after the compiler exits or a signal interrupts it.
      def cleanup : Nil
        close
        TempExecutable.delete(@path) unless @lost || Dir.exists?(@path)
      end

      # Checks the placeholder under the same lock that protects the link.
      def owns?(filename : String) : Bool
        return false if @placeholder.closed? || filename != @path
        current = File.info?(filename, follow_symlinks: false)
        return false unless current && current.same_file?(@placeholder.info) && current.size == 0
        {% if flag?(:unix) %}
          return false unless current.@stat.st_nlink == 1
        {% end %}
        true
      end

      # Allows other private links while checking this one's ownership.
      # A replacement belongs to someone else, including during cleanup.
      def with_output_lock(filename : String, & : -> T) : T forall T
        File.open(File.dirname(@path)) do |parent|
          parent.flock_shared do
            unless owns?(filename)
              @lost = true
              raise CompilerError.new("lost temporary output reservation: #{filename}", :USAGE_ERROR)
            end
            @link_started = true
            yield
          end
        end
      end
    end

    # Creates an empty file with a name of its own in *dir* for the
    # executable of the program *basename*, and returns its path. The linker
    # replaces the file. *random* picks the random part of the name.
    def self.reserve(basename : String, dir : String, random : ::Random? = nil) : String
      reservation = Reservation.new(basename, dir, random)
      reservation.close
      reservation.path
    end

    # The executable at *path* and the files named after it: the debug
    # information `dsymutil` writes (a flat `.dwarf` file, the `.dwarf.tmp`
    # file it is written to, or a `.dSYM` bundle) and the `.pdb` file of MSVC.
    def self.list_of_companion_paths(path : String) : Array(String)
      [path, "#{path}.dwarf", "#{path}.dwarf.tmp", "#{path}.dSYM", "#{path.rchop(".exe")}.pdb"]
    end

    # Deletes the executable at *path* and the files named after it.
    def self.delete(path : String) : Nil
      list_of_companion_paths(path).each do |companion_path|
        FileUtils.rm_rf(companion_path)
      end
    end

    # Deletes the reserved executables in *dir*, with their companion files,
    # that a compiler no longer running reserved more than `STALE_AGE`
    # before *now*. A compiler that was stopped by a signal while its
    # program ran left them behind.
    def self.delete_stale(dir : String, now : Time = Time.utc) : Nil
      Dir.children(dir).each do |name|
        match = RESERVED_NAME.match(name)
        next unless match

        pid = match[1].to_i32?
        next unless pid
        next if pid == Process.pid || Process.exists?(pid)

        path = File.join(dir, name)
        reserved_file_info = File.info?(path, follow_symlinks: false)
        next unless reserved_file_info
        next if now - reserved_file_info.modification_time < STALE_AGE

        FileUtils.rm_rf(path)
      end
    rescue File::Error
      # Another compiler deleted the same files, or the directory is gone.
    end

    # *basename* cut, on a character boundary, to `NAME_BYTE_LIMIT` bytes.
    def self.name_within_limit(basename : String) : String
      return basename if basename.bytesize <= NAME_BYTE_LIMIT

      String.build do |io|
        basename.each_char do |char|
          break if io.bytesize + char.bytesize > NAME_BYTE_LIMIT
          io << char
        end
      end
    end
  end
end
