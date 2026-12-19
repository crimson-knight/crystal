# Ordinary mode keeps the block inline and permits nonlocal control flow.
class ::String
  # Yields a builder and returns its final contents.
  def self.build(& : Builder -> Nil) : String
    builder = Builder.new
    yield builder
    builder.to_s
  end
end
