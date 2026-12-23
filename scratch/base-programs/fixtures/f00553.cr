struct Int64
  @@foo = 1

  def self.foo
    @@foo
  end
end

Int64.foo
