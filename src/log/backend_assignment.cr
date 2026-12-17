# Caller-specific typing preserves the concrete backend in an assignment.
class Log
  # :nodoc:
  def backend=(value : Backend?) : Backend?
    @backend = value
  end
end
