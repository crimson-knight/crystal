def foo; 1; end
x = ->foo
y = pointerof(x)
y.value.call
