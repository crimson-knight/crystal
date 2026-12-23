class Foo
  def self.test(**args : **T) forall T
    {% T.keys.each { |k| k.raise "OH NO" } %}
  end
end

Foo.test foo: 1
