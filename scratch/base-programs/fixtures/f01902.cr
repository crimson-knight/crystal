class My
  @name : String
  @caps : String

  def initialize(@name, caps = self.name)
    @caps = caps
  end

  def name
    @name
  end
end

My.new("foo")
