class Foo
  def self.test(**args : **T) forall T
    {% raise "expected key on line 7" unless T.keys.first.line_number == 7 %}
  end
end

Foo.test foo: 1
