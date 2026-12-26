# crystal: strict

# Run with the native prelude alone so methods added by the program being
# compiled cannot change the catalog. The managed compiler uses these
# names only to reject answers that require a missing inherited method.
{% begin %}
  {% names = (::Class.all_methods + ::Object.class.all_methods).map(&.name.stringify).uniq %}
  {% for name in names %}
    puts {{"class\t" + name}}
  {% end %}
  {% for name in ::Reference.all_methods.map(&.name.stringify).uniq %}
    puts {{"reference\t" + name}}
  {% end %}
  {% for name in ::Struct.all_methods.map(&.name.stringify).uniq %}
    puts {{"struct\t" + name}}
  {% end %}
  {% for name in ::Exception.all_methods.map(&.name.stringify).uniq %}
    puts {{"exception\t" + name}}
  {% end %}
{% end %}
