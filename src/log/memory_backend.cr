# crystal: strict

# A `Log::Backend` suitable for testing.
#
class Log::MemoryBackend < Log::Backend
  getter entries = Array(Log::Entry).new

  @[Override]
  def initialize
    super(:direct)
  end

  @[Override]
  def write(entry : Log::Entry) : Nil
    @entries << entry
  end
end
