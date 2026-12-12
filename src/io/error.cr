class IO
  class Error < Exception
    include SystemError

    getter target : String?

    protected def self.build_message(message, *, target : File) : String
      build_message(message, target: target.path)
    end

    protected def self.build_message(message, *, target : Nil) : String
      message
    end

    protected def self.build_message(message, *, target) : String
      "#{message} (#{target})"
    end
  end

  # Raised when an `IO` operation times out.
  #
  # ```
  # STDIN.read_timeout = 1.second
  # STDIN.gets # raises IO::TimeoutError (after 1 second)
  # ```
  class TimeoutError < Error
  end

  class EOFError < Error
  end
end

require "./error/construction"
