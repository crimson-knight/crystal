macro define_reader(name, value)
  def {{name}} : Int32
    {{value}} &+ @base
  end
end
