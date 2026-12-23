class Free
end

def foo(x : Free) forall Free
  Free
end

foo(1)
