def String.interpolation(*args); ""; end

OBJ = {% if 1 + 1 == 2 %} "world" {% else %} "bug" {% end %}

"hello #{OBJ}"
