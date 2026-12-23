class Foo
  def foo
  end
end

(Foo.new || "").responds_to?(:foo)
1
