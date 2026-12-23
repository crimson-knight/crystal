struct Int32
  def foo
    1
  end
end

a = 1 || "" || 'a'
if a.is_a?(Int32) || 1 == 2
  a.foo
end
