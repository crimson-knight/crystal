FOO = 1
def foo
  yield
  FOO
end
foo { }
