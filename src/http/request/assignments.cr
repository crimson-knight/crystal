# Keep these assignments caller-specific so their results retain the
# concrete stream type and the nullability of the supplied query.
class HTTP::Request
  def body=(@body : IO) : IO
  end

  # Sets the request's query component.
  def query=(value : String?) : String?
    uri.query = value
    update_query_params
    value
  end
end
