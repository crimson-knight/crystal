require "prelude"

{% for index in 1..12 %}
  module Step{{index}}
    def self.call(value : Int32) : Int32
      {% if index < 12 %}
        Step{{index + 1}}.call(value + {{index}})
      {% else %}
        value + {{index}}
      {% end %}
    end
  end
{% end %}

work = -> do
  result = Step1.call(0)
  exit(1) if result != 78
  puts result
end
work.call
exit 0
