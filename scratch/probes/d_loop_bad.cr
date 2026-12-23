{% for n in %w(a b) %}
  @[Bounds(x: 3..2)]
  def {{n.id}}(x : Int32) : Int32
    x
  end
{% end %}
