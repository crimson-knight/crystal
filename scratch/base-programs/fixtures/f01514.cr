lib LibFoo
  fun foo : Int32
end

class Bar
  def self.foo
  end
end

(LibFoo || Bar).foo
