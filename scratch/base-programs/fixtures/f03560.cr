struct Float
  def &+(other)
    self + other
  end
end

def foo(x)
  {% for y in [1, 2] %}
    x &+ 1
  {% end %}
end

foo 1
foo(1.5).to_i!
