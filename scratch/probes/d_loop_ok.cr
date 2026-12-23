{% for n in %w(a b) %}
  @[Bounds(x: 1..2)]
  def {{n.id}}(x : Int32) : Int32
    x
  end
{% end %}
a(1)
