module Tool
  extend self
  {% verbatim do %}
  @[Bounds(x: 1..2)]
  def read(x : Int32)
    x
  end
  {% end %}
  @[Bounds(x: 1..2)]
  # A comment.

  def other(x : Int32)
    x
  end
end
puts Tool.read(1) + Tool.other(1)
