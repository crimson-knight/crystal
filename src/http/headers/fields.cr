# crystal: strict

struct HTTP::Headers
  def initialize
    # We keep a Hash with String | Array(String) values because
    # the most common case is a single value and so we avoid allocating
    # memory for arrays.
    @hash = Hash(Key, String | Array(String)).new
  end

  def []=(key : String, value : String) : String
    check_invalid_header_name key
    check_invalid_header_content(value)

    @hash[wrap(key)] = value
  end

  def []=(key : String, value : Array(String)) : Array(String)
    check_invalid_header_name key
    value.each { |val| check_invalid_header_content val }

    @hash[wrap(key)] = value
  end

  def [](key : String) : String
    values = @hash[wrap(key)]
    concat values
  end

  def []?(key : String) : String?
    fetch(key, nil)
  end

  # Returns if among the headers for *key* there is some that contains *word* as a value.
  # The *word* is expected to match between word boundaries (i.e. non-alphanumeric chars).
  #
  # ```
  # require "http/headers"
  #
  # headers = HTTP::Headers{"Connection" => "keep-alive, Upgrade"}
  # headers.includes_word?("Connection", "Upgrade") # => true
  # ```
  def includes_word?(key : String, word : String) : Bool
    return false if word.empty?

    values = @hash[wrap(key)]?
    case values
    when Nil
      false
    when String
      includes_word_in_header_value?(word.downcase, values.downcase)
    else
      word = word.downcase
      values.any? do |value|
        includes_word_in_header_value?(word, value.downcase)
      end
    end
  end

  # Adds a header with *key* and *value* to the header set.  If a header with
  # *key* already exists in the set, *value* is appended to the existing header.
  #
  # ```
  # require "http/headers"
  #
  # headers = HTTP::Headers.new
  # headers.add("Connection", "keep-alive")
  # headers["Connection"] # => "keep-alive"
  # headers.add("Connection", "Upgrade")
  # headers["Connection"] # => "keep-alive,Upgrade"
  # ```
  def add(key : String, value : String) : self
    check_invalid_header_name key
    check_invalid_header_content value
    unsafe_add(key, value)
    self
  end

  def add(key : String, value : Array(String)) : self
    check_invalid_header_name key
    value.each { |val| check_invalid_header_content val }
    unsafe_add(key, value)
    self
  end

  def add?(key : String, value : String) : Bool
    return false unless valid_name?(key)
    return false unless valid_value?(value)
    unsafe_add(key, value)
    true
  end

  def add?(key : String, value : Array(String)) : Bool
    return false unless valid_name?(key)
    value.each { |val| return false unless valid_value?(val) }
    unsafe_add(key, value)
    true
  end

  def fetch(key : String, default : String?) : String?
    fetch(wrap(key)) { default }
  end

  def has_key?(key : String) : Bool
    @hash.has_key? wrap(key)
  end

  @[Override]
  def empty? : Bool
    @hash.empty?
  end

  def delete(key : String) : String?
    values = @hash.delete wrap(key)
    values ? concat(values) : nil
  end

  # Equality operator.
  #
  # Returns `true` if *other* is equal to `self`.
  #
  # Keys are matched case-insensitive.
  # String values are treated equal to an array values with the same string as
  # single element.
  #
  # ```
  # HTTP::Headers{"Foo" => "bar"} == HTTP::Headers{"Foo" => "bar"}   # => true
  # HTTP::Headers{"Foo" => "bar"} == HTTP::Headers{"foo" => "bar"}   # => true
  # HTTP::Headers{"Foo" => "bar"} == HTTP::Headers{"Foo" => ["bar"]} # => true
  # HTTP::Headers{"Foo" => "bar"} == HTTP::Headers{"Foo" => "baz"}   # => false
  # ```
  def ==(other : self) : Bool
    # Adapts `Hash#==` to treat string values equal to a single element array.

    return false unless @hash.size == other.@hash.size

    other.@hash.each do |key, value|
      this_value = @hash.fetch(key) { return false }
      case {value, this_value}
      in {String, String}, {Array, Array}
        return false unless this_value == value
      in {String, Array}
        return false unless this_value.size == 1 && this_value.unsafe_fetch(0) == value
      in {Array, String}
        return false unless value.size == 1 && value.unsafe_fetch(0) == this_value
      end
    end
    true
  end

  def get(key : String) : Array(String)
    cast @hash[wrap(key)]
  end

  # :nodoc:
  def get(key : HTTP::Headers::Key) : Array(String)
    cast @hash[key]
  end

  def get?(key : String) : Array(String)?
    @hash[wrap(key)]?.try { |value| cast(value) }
  end

  def clone : HTTP::Headers
    dup
  end

  def same?(other : HTTP::Headers) : Bool
    object_id == other.object_id
  end

  def valid_name?(name : String) : Bool
    HTTP.valid_token?(name)
  end

  def valid_value?(value : String) : Bool
    invalid_value_char(value).nil?
  end
end
