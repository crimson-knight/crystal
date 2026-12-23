def foo(x, file = __FILE__, line = __LINE__)
  line
end

foo 1, "hello"
