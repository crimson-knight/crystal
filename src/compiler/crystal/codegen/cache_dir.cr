require "./throwaway_directories"

module Crystal
  # Manages cache files in the ".crystal" directory.
  #
  # For each compiled program a directory is created in the cache
  # that stores .bc and .o files that could possibly be reused
  # from a previous compilation.
  #
  # To keep the cache dir small, only the 10 most recently used
  # directories are kept. We use the directory's modification
  # time for this.
  class CacheDir
    def self.instance
      @@instance ||= new
    end

    @dir : String?

    private def initialize
    end

    # Returns the directory where cache files related to the
    # given sources will be stored. The directory will be
    # created if it doesn't exist.
    def directory_for(sources : Array(Compiler::Source))
      directory_for(sources.first.filename)
    end

    # Returns the directory where cache files related to the
    # given filenames will be stored. The directory will be
    # created if it doesn't exist.
    def directory_for(filename : String)
      output_dir = program_directory(compute_dir, filename)
      Dir.mkdir_p(output_dir)
      output_dir
    end

    private def program_directory(dir : String, filename : String) : String
      filename = ::Path[filename]
      name = String.build do |io|
        filename.each_part do |part|
          if io.empty?
            if part == "#{filename.anchor}"
              part = "#{filename.drive}"[..0]
            end
          else
            io << '-'
          end
          io << part
        end
      end
      File.join(dir, name)
    end

    # Keeps the 10 most recently used directories in the cache,
    # and removes all others.
    def cleanup
      dir = compute_dir
      entries = gather_cache_entries(dir)
      cleanup_dirs(entries)
    end

    # Returns a filename that has prepended the cache directory.
    def join(filename)
      dir = compute_dir
      File.join(dir, filename)
    end

    # Returns the cache directory.
    def dir
      compute_dir
    end

    # Checks the selected root or each candidate before attempting to create
    # it. A program directory that redirects writes outside that root needs
    # its own check, even when the seed is refused and the build falls back.
    def dir(filename : String? = nil, & : String ->) : String
      compute_dir do |candidate|
        yield candidate
        if filename && Dir.exists?(candidate)
          path = program_directory(candidate, filename)
          if entry = File.info?(path, follow_symlinks: false)
            yield path if entry.symlink?
          end
        end
      end
    end

    # Points the cache at a new, empty directory under the system's
    # temporary directory while the block runs, then deletes that directory
    # with everything in it and points the cache back. A build that keeps
    # nothing for a later build (`Compiler#straight_through?`) writes its
    # object files, macro run programs and locks there, so it reads and
    # writes no file of the real cache directory. `ThrowawayDirectories`
    # also deletes the directory when the process exits or is stopped inside
    # the block.
    def with_throwaway_directory(& : String -> _)
      previous_dir = @dir
      throwaway_dir = ThrowawayDirectories.create
      @dir = throwaway_dir
      begin
        yield throwaway_dir
      ensure
        @dir = previous_dir
        ThrowawayDirectories.delete(throwaway_dir)
      end
    end

    private def compute_dir
      compute_dir { }
    end

    private def compute_dir(& : String ->) : String
      if dir = @dir
        yield dir
        return dir
      end

      # Try to use one of these as a cache directory, in order
      candidates = {% begin %}
        [
          ENV["CRYSTAL_CACHE_DIR"]?,
          {% if flag?(:windows) %}
            ENV["LOCALAPPDATA"]?.try { |dir| "#{dir}/crystal/cache" },
            ENV["USERPROFILE"]?.try { |home| "#{home}/.cache/crystal" },
            ENV["USERPROFILE"]?.try { |home| "#{home}/.crystal" },
          {% else %}
            ENV["XDG_CACHE_HOME"]?.try { |home| "#{home}/crystal" },
            ENV["HOME"]?.try { |home| "#{home}/.cache/crystal" },
            ENV["HOME"]?.try { |home| "#{home}/.crystal" },
          {% end %}
          ".crystal",
        ]
      {% end %}
      candidates = candidates
        .compact
        .map! { |file| File.expand_path(file) }
        .uniq!

      # Return the first one for which we could create a directory
      candidates.each do |candidate|
        yield candidate
        begin
          Dir.mkdir_p(candidate)
        rescue File::Error
          next
        end
        return @dir = candidate
      end

      msg = String.build do |io|
        io.puts "Error: can't create cache directory."
        io.puts
        io.puts "Crystal needs a cache directory. These directories were candidates for it:"
        io.puts
        candidates.each do |candidate|
          io << " - " << candidate << '\n'
        end
        io.puts
        io.puts "but none of them are writable."
        io.puts
        io.puts "Please specify a writable cache directory by setting the CRYSTAL_CACHE_DIR environment variable."
      end

      puts msg
      exit 1
    end

    private def cleanup_dirs(entries)
      entries
        .select { |dir| Dir.exists?(dir) }
        .sort_by! { |dir| File.info?(dir).try(&.modification_time) || Time.unix(0) }
        .reverse!
        .skip(10)
        .each { |name| FileUtils.rm_rf(name) }
    end

    private def gather_cache_entries(dir)
      Dir.children(dir).map! { |name| File.join(dir, name) }
    end
  end
end
