class Foo
  def foo
    42
  end
end

{{ Foo.has_method?(:foo) }}
