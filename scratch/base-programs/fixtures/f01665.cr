macro paste_then_define(&block)
  {{block.body}}
  class AfterBody; end
end

paste_then_define do
  {% skip_file %}
end
