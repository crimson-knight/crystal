class My
  @name : String
  @caps : String

  def initialize(@name, caps = self.name)
    x = caps
    @caps = x
  end

  def name
    @name
  end
end

My.new("foo")
