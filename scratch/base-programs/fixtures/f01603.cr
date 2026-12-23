  abstract struct Parent
    macro inherited
      {% raise "noooo" %}
    end
  end

  struct Child < Parent
  end
