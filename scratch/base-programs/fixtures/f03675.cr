class Registry
  getter list_of_entries = [] of String

  def draw(name : String, &)
    with self yield
    @list_of_entries << "drawn #{name}"
  end

  def add(path : String, handler : Proc(Int32, Int32)) : Nil
    @list_of_entries << "#{path}=#{handler.call(2)}"
  end

  def fail_on(mode : String) : Nil
    raise "failed in #{mode}" if ARGV[0]? == mode
  end
end

macro route(path, factor)
  %handler = ->(value : Int32) { value &* {{factor}} }
  %label = {{path}}
  add(%label, %handler)
end
