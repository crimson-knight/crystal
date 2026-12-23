class Row
  @[Bounds]
  getter x : Int32 = 1

  def read
    {{ @type.instance_vars.first.annotation(Bounds) ? 1 : 0 }}
  end

  annotation Bounds
  end
end
p Row.new.read
