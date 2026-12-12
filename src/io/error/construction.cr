# crystal: strict

class IO
  class Error
    def initialize(message : String? = nil, cause : Exception? = nil, *, target : Object = nil)
      @target = target.try(&.to_s)

      super message, cause
    end
  end

  class EOFError
    @[Override]
    def initialize(message : String? = "End of file reached")
      super(message)
    end
  end
end
