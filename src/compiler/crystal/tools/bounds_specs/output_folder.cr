module Crystal::BoundsSpecs
  # A folder `crystal tool bounds-specs` writes an output into.
  #
  # An output is written under a temporary name and then hard-linked into
  # place, so it never replaces a file and a failed run leaves the folder as
  # it was. A filesystem without hard links (FAT, exFAT, some network
  # mounts) cannot take an output that way, so the folder is tried before
  # anything is generated.
  struct OutputFolder
    # The errors a filesystem gives when it has no hard links: "not
    # supported" under its two names (macOS reports ENOTSUP for FAT, a
    # number `Errno` does not name there), and "operation not permitted",
    # which Linux reports for FAT.
    ERRORS_WITHOUT_HARD_LINKS = begin
      list_of_numbers = [Errno::EOPNOTSUPP.value, Errno::EPERM.value]
      {% if LibC.has_constant?(:ENOTSUP) %}
        list_of_numbers << LibC::ENOTSUP
      {% end %}
      list_of_numbers
    end

    def initialize(@directory : String)
    end

    # Raises Error when the folder's filesystem has no hard links, leaving
    # nothing behind. Any other failure (a folder that cannot be written)
    # is raised as it is.
    def check_hard_links : Nil
      probe = File.tempname(".bounds-", ".tmp", dir: @directory)
      link = File.tempname(".bounds-", ".tmp", dir: @directory)
      begin
        File.open(probe, "w", perm: File::Permissions.new(0o600)) { }
        File.link(probe, link)
      rescue error : File::Error
        raise refusal(error) || error
      ensure
        File.delete?(link)
        File.delete?(probe)
      end
    end

    # The refusal for a link that failed with *error*, or nil when the
    # error says something else than "no hard links here".
    def refusal(error : File::Error) : Error?
      os_error = error.os_error
      return nil unless os_error.is_a?(Errno) && ERRORS_WITHOUT_HARD_LINKS.includes?(os_error.value)
      Error.new("#{@directory} does not support hard links, which keep an output from replacing a file; write the outputs to a folder on a filesystem that has them")
    end
  end
end
