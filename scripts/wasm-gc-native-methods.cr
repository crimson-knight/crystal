# crystal: strict

# A module in Crystal has its own metaclass. An empty declaration exposes
# its inherited methods without mixing in methods of any including class.
module WasmGCCatalogModule
end

# Run once with the native prelude alone. The compiler checks the sorted,
# unique rows, including inherited class methods such as unsafe_construct.
{% begin %}
  {% for row in [
                  {"object", ::Object}, {"reference", ::Reference},
                  {"value", ::Value}, {"struct", ::Struct}, {"class", ::Class},
                  {"exception", ::Exception}, {"module", ::WasmGCCatalogModule},
                ] %}
    {% family, root = row %}
    {% for name in root.all_methods.map(&.name.stringify).uniq %}
      puts {{family + "\t" + name}}
    {% end %}
    {% for name in root.class.all_methods.map(&.name.stringify).uniq %}
      puts {{family + ".class\t" + name}}
    {% end %}
  {% end %}
{% end %}
