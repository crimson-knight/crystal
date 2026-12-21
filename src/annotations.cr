# This annotation marks features as deprecated.
#
# It can annotate methods, macros, types, constants, aliases and method parameters.
#
# It receives an optional `StringLiteral` as single argument containing a
# deprecation notice.
#
# ```
# @[Deprecated("Use `#bar` instead")]
# def foo
# end
#
# @[Deprecated("Here may be dragons")]
# class Foo
# end
#
# def foo(bar, @[Deprecated("Do not try this at home")] baz)
# end
# ```
#
# Deprecations are shown in the API docs and the compiler prints a warning when
# using a deprecated feature.
#
# Deprecated types only trigger a warning when they are actually _used_ (e.g.
# calling a class method), not when they're just part of type restriction, for
# example.
# Deprecated parameters only trigger a warning when the particular parameter is
# passed in a call. Calls without this parameter are unaffected.
annotation Deprecated
end

# An enum can be marked with `@[Flags]`. This changes the default values.
# The first constant's value is 1, and successive constants are multiplied by 2.
#
# ```
# @[Flags]
# enum IOMode
#   Read  # 1
#   Write # 2
#   Async # 4
# end
#
# (IOMode::Write | IOMode::Async).value # => 6
# (IOMode::Write | IOMode::Async).to_s  # => "Write | Async"
# ```
annotation Flags
end

# A `lib` can be marked with `@[Link(lib : String, *, ldflags : String, static : Bool, framework : String, pkg_config : String, wasm_import_module : String, dll : String)]`
# to declare the library that should be linked when compiling the program.
#
# At least one of the *lib*, *ldflags*, *framework* arguments needs to be specified.
#
# `@[Link(ldflags: "-lpcre")]` will pass `-lpcre` straight to the linker.
#
# `@[Link("pcre")]` will lookup for a shared library.
# 1. will lookup `pcre` using `pkg-config`, if not found
# 2. will pass `-lpcre` to the linker.
#
# `@[Link("pcre", pkg_config: "libpcre")]` will lookup for a shared library.
# 1. will lookup `libpcre` using `pkg-config`, if not found
# 2. will lookup `pcre` using `pkg-config`, if not found
# 3. will pass `-lpcre` to the linker.
#
# `@[Link(framework: "Cocoa")]` will pass `-framework Cocoa` to the linker.
#
# `@[Link(dll: "gc.dll")]` will copy `gc.dll` to any built program. The DLL name
# must use `.dll` as its file extension and cannot contain any directory
# separators. The actual DLL is searched among `CRYSTAL_LIBRARY_PATH`, the
# compiler's own directory, and `PATH` in that order; a warning is printed if
# the DLL isn't found, although it might still run correctly if the DLLs are
# available in other DLL search paths on the system.
#
# When an `-l` option is passed to the linker, it will lookup the libraries in
# paths passed with the `-L` option. Any paths in `CRYSTAL_LIBRARY_PATH` are
# added by default. Custom paths can be passed using `ldflags`:
# `@[Link(ldflags: "-Lvendor/bin")]`.
annotation Link
end

# This annotation marks methods, classes, constants, and macros as experimental.
#
# Experimental features are subject to change or be removed despite the
# [https://semver.org/](https://semver.org/) guarantees.
#
# ```
# @[Experimental("Join discussion about this topic at ...")]
# def foo
# end
# ```
annotation Experimental
end

# Describes a method's accepted inputs and promised result.
#
# Write `@[Bounds]` directly above a `def`; anywhere else (a type, a `fun`,
# a constant or its value, a variable, an `include`, an enum member, a
# parameter, or the end of a body or file) it is an error. The name is
# looked up as any type name is, so an alias of `Bounds` is refused in the
# same places and your own annotation named `Bounds` inside a namespace is
# yours. Inside a method, a fun, a constant's value or a `typeof` it is an
# error wherever the text writes it, called or not: in the body, in the text
# of a macro block there, expanded or not, and in the text of a macro the
# body calls by name. Macro arguments and macro parameter defaults are
# data until the macro pastes them into code. The compiler checks that
# code where the macro expands. A string or a comment that mentions
# `@[Bounds(` is text. An annotation in macro text whose name an expression
# builds is an error; write the name out. What only expansion produces (the
# output of a `{{ }}` expression, of a macro call written inside macro text,
# or of a macro another macro calls) is refused where the compiler expands
# it: in a method that is called, a constant that is read, or a `typeof` in
# top-level code. `@[Bounds]` belongs to the def it is written on: a
# redefinition or an override without its own `@[Bounds]` has no bound, and
# documentation inherited with `:inherit:` does not carry it.
#
# Each named argument refers to an ordinary parameter, by its internal name,
# or to the result (`returns`). Splat (`*args`), double splat and block
# parameters cannot be bounded. Each bounded parameter carries its own type
# restriction, such as `def initialize(@value : Int32)`, even when an
# instance variable declaration already names the type. The type must be
# concrete where it is written: a `forall` variable, a type parameter of the
# enclosing generic type, `self` in a generic type and `typeof`, anywhere in
# the restriction, are an error.
# A range measures numeric values, characters in a String, items in an
# Array, or bytes in `Bytes`. An array literal lists allowed scalar values.
# Nil is allowed exactly when the corresponding type allows it. Use
# `:nilable` or `:non_nil` to check only nilability.
#
# A float limit, written as a literal or as a named constant of any declared
# type, is accepted when its value (the number a literal's text writes, or
# the number the program stores in a constant) is finite and exactly
# representable at the width of the field it bounds; any other value (it
# rounds at that width, underflows to zero, overflows, or is not finite),
# and any constant whose own literal overflows or underflows its type, is a
# compile error that names the limit, the field's type and the nearest
# representable value to write.
# So `0.1` is an error on a Float32 parameter, which names
# `0.100000001490116119384765625` to write instead, and the documentation,
# OpenAPI output and generated specs carry each limit unchanged. Write the
# method's own check against the same value so the method and the specs
# agree.
#
# ```
# @[Bounds(year: 1..9999, month: 1..12, returns: 28..31)]
# def days(year : Int, month : Int) : Int32
#   Time.days_in_month(year, month)
# end
# ```
#
# A range end or a listed number may also name a constant, or the negation
# of one (`-LIMIT..LIMIT`). The compiler
# looks the constant up as the method body would (the method's namespace,
# enclosing namespaces and ancestors, then the top level, private constants
# included) and computes its value at compile time: number literals, other
# constants, parentheses, unary `-` and `+`, integer `+ - * // % ** & | ^
# << >> &+ &- &*`, `+ - * /` on floats (and `/` on integers, which gives a
# float), and the checked conversions `to_i8` through `to_u128`, `to_i`,
# `to_u`, `to_f32`, `to_f64` and `to_f`. The result is the number the program
# computes, with the program's types: `Int32::MAX + 1` is an overflow error
# and `UInt16::MAX.to_i32 + 1` is 65536.
# A constant with a declared type, such as `LIMIT : UInt8 = 255`, has that
# type: a number literal that fits takes it, as the program autocasts it, and
# any other value must already have that type, or the constant is an error.
#
# ```
# class Pool
#   MIN_BUFFER_BYTESIZE = 4_096_u32
#   MAX_BUFFER_BYTESIZE = MIN_BUFFER_BYTESIZE * 256
#
#   @[Bounds(value: MIN_BUFFER_BYTESIZE..MAX_BUFFER_BYTESIZE)]
#   def self.buffer_bytesize(value : UInt32) : UInt32
#     value
#   end
# end
# ```
#
# The compiler checks declarations. Methods enforce their own limits and
# raise the top-level `::ArgumentError` for invalid values, with the message
# `Invalid <parameter>`. A parameter's rule can name another exception class
# (`Exception` or a non-generic subclass), another message, or both. A named
# class is looked up from the method's namespace, so `ArgumentError` written
# inside a module that defines its own means that module's class:
#
# ```
# @[Bounds(month: {1..12, "Bad month"})]
# @[Bounds(port: {1..65_535, ConfigurationError})]
# @[Bounds(port: {1..65_535, ConfigurationError, "port must be between 1 and 65535, got %{value}"})]
# ```
#
# In a message, `%{value}` stands for the refused value as `#{value}`
# renders it, and `%%` is a percent sign, so `%%{value}` is the literal text
# `%{value}`. Any other `%` sequence is an error.
#
# A parameter's default must satisfy its bound. A default written as a
# literal, a constant or arithmetic on them is checked when the program
# compiles. For example, `TITLE = "abc"` gives a default of three characters
# in `def heading(title : String = TITLE)`, outside `title: 1..2`. A named
# default must also belong to any allowed list, even when the constant
# names another constant. The generated spec checks a run-time default
# by calling the method with the parameter omitted.
#
# `crystal tool bounds-specs` generates executable examples, which expect
# that class (or a subclass) with that exact message at each refused value
# (the neighbors of each range end and of each listed value, and NaN for a
# float range), and OpenAPI 3.1 schemas.
annotation Bounds
end

# The annotation allows to assume special CPU model/features for a method.
#
# It is similar to the `--cpu` and `--mattr` build arguments, but where the
# scope is limited to the annotated `def` or `fun`. It allows to compile a single
# executable, yet allow some optimized functions that will only run when
# available, such as specific SIMD instructions for example.
#
# CPU feature and model selections only accept values valid for the current
# target platform architecture.
#
# It is a semantic error to call a method with a feature requirement that is
# invalid for the current target architecture. Calls typically require macro
# guard clauses on top of runtime feature tests.
#
# For example:
#
# ```
# {% if flag?(:x86_64) %}
#   @[TargetFeature("+avx2")]
#   private def foo_avx2
#   end
#
#   private def cpu_supports_avx2?
#   end
# {% end %}
#
# private def foo_portable
# end
#
# def foo
#   {% if flag?(:x86_64) %}
#     return foo_avx2 if cpu_supports_avx2?
#   {% end %}
#   foo_portable
# end
# ```
#
# WARNING: When a method has been compiled with a feature and that feature is
# not supported at runtime, calling this method will result in an illegal
# instruction, and is undefined behaviour.
annotation TargetFeature
end

# Types a method once, against the types its signature declares, instead of
# once per combination of receiver and argument types that calls it.
#
# ```
# abstract class Record
#   @[TypeOnce]
#   def touch(by : Record) : Bool
#     # typed once, with `self` and `by` as `Record+`
#     by.id != id
#   end
# end
# ```
#
# Every parameter needs a type restriction and the method needs a return
# type. The method can't have free variables (`forall`), a splat, a `yield`
# or macro expressions in its body, and can't be `abstract` or `initialize`.
# A parameter restricted to a class, to a class passed as a value
# (`Record.class`) or to a union is typed as declared; `self` is typed as the
# class that declares the method (or, for a method of a module, the topmost
# class that includes it) and its subclasses. The body is checked against
# those types and its calls dispatch at run time.
#
# A compiler without this feature builds the same code unchanged once the
# annotation is declared: `annotation TypeOnce; end`.
annotation TypeOnce
end

# Declares the bound of a type parameter of a generic class: every type
# argument the program passes for it is a class that inherits from the bound.
#
# ```
# @[TypeBound(Model, Record)]
# class Query(Model)
#   @[TypeOnce]
#   def table : String
#     Model.table_name # Model is read at run time, typed as Record+.class
#   end
# end
# ```
#
# A typed-once method of such a class (`@[TypeOnce]`, or a fully typed method
# of a strict file) is typed once for every instance whose argument is within
# the bound, instead of once per instance. The method may use the bounded
# parameter as a value (`Model.table_name`, `Model.new`), not as a type
# (`Array(Model)`, `as(Model)`), and may read only instance variables whose
# type does not depend on it. A method that cannot be typed once for every
# instance keeps one copy per instance and gets a warning naming what to
# change.
#
# A compiler without this feature builds the same code unchanged once the
# annotation is declared: `annotation TypeBound; end`.
annotation TypeBound
end

# Marks a `def` that is meant to replace an earlier definition of the same
# method in the same type, or to override a method the type inherits.
#
# ```
# class Greeter
#   def greet
#     "hello"
#   end
# end
#
# class Greeter
#   @[Override]
#   def greet
#     "HELLO"
#   end
# end
# ```
#
# A marked def that replaces and overrides nothing is an error. In a strict
# file (first line `# crystal: strict`, or `require "strict"`), an unmarked
# def with the name and argument types of an earlier definition in the same
# type, or of an inherited method, is an error too. Every method follows
# that rule, `initialize`, `to_s`, `==` and `hash` included. A def with the
# same name and different argument types is a new overload and needs no
# mark.
#
# A compiler without this feature builds the same code unchanged once the
# annotation is declared: `annotation Override; end` (the `strict` shard
# does it).
annotation Override
end
