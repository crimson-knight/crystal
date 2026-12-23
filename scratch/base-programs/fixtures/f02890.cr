def foo
  yield('0', 0)
end
foo{|_, _| }
