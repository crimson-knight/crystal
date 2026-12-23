class Foo(T)
  def self.foo(x : T)
  end
end

Foo({a: Int32}).foo({a: 1.1})
