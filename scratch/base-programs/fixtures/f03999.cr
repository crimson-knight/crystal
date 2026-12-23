def bar
  return if true
  1
end

bar.is_a?(Nil)
