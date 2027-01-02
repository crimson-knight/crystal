# Declares the top-level macros of the native library that a program can call by
# accident. A macro wins over a method of the same name, so a program that
# defines its own method would otherwise behave differently in a native build.

# :nodoc:
macro spawn(call, *, name = nil, same_thread = false, &block)
  {% raise "wasm32-gc does not support fibers (spawn)" %}
end

# Reports the unavailable scheduler when a block selects the fiber entry point.
def spawn(*, name : String? = nil, same_thread : Bool = false, & : -> Nil) : NoReturn
  {% raise "wasm32-gc does not support fibers (spawn)" %}
end

# :nodoc:
macro record(__name name, *properties, **kwargs)
  {% raise "wasm32-gc does not support the record macro" %}
end

# :nodoc:
macro debugger
  {% raise "wasm32-gc does not support the debugger macro" %}
end

# :nodoc:
macro p!(*exps)
  {% raise "wasm32-gc does not support the p! macro" %}
end

# :nodoc:
macro pp!(*exps)
  {% raise "wasm32-gc does not support the pp! macro" %}
end

# Preserve the native parameter and field when a program reopens Box.
# The bridge to a C pointer is unavailable on this target.
class Box(T)
  # Reports an attempt to use the native box constructor.
  def initialize(@object : T)
    {% raise "wasm32-gc does not support the native Box(T) pointer bridge" %}
  end
end
