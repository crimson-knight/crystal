struct Foo
  def bar(arg : U, &block : -> U) forall U
  end
end

Foo.new.bar(1_i64) { "hi" }
