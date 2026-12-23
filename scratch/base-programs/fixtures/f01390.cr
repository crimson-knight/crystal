class Args(*T)
  def initialize(*@args : *T)
  end
end

Args.new(1, 'a')
