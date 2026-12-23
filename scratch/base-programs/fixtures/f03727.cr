require "prelude"

{% for index in 1..12 %}
  module Step{{index}}
    def self.call(value : Int32) : Int32
      {% if index > 1 %}
        Step{{index - 1}}.call(value + {{index}})
      {% else %}
        value + 1
      {% end %}
    end
  end
{% end %}

fun spec_deep_chain_first(value : Int32) : Int32
  Step12.call(value)
end

fun spec_deep_chain_second(value : Int32) : Int32
  Step12.call(value * 2)
end

puts "linked"
