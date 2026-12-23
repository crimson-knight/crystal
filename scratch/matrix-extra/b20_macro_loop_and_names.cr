{% for size, index in [8, 16, 32] %}
  @[Bounds(value: 0..{{ 2 ** (size - 1) - 1 }}, "returns": 0_i64..{{ size }}_i64)]
  def read{{ index }}(from value : Int{{ size }}) : Int64
    {{ size }}_i64
  end
{% end %}
puts read0(from: 1_i8)
puts read2(from: 1)
