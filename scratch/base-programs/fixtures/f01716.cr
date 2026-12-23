class Foo
  macro method_missing(call)
    {% raise "missing call location" unless call.filename && call.line_number == 8 && call.column_number == 1 %}
    1
  end
end

Foo.new.bar
