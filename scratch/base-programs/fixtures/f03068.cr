class Foo
  @@var : Int32 | String
  @@var = 42

  def self.var
    @@var
  end
end

var = Foo.var
if var.is_a?(Int32)
  var
else
  0
end
