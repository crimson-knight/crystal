macro skip_then_paste(&block)
  \{% skip_file %}
  {{block.body}}
  class AfterPaste; end
end

skip_then_paste do
  class Pasted; end
end
