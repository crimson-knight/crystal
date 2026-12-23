bar = 1
if bar.is_a?(Char)
  pointerof(bar).as(Pointer(typeof(bar)))
else
  bar
end
