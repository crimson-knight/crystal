# crystal: strict
require "spec/cli"

# Classifies the arguments left over from the compiler option parser.
module Crystal::SpecArguments
  # Splits *arguments* before the separator into compilation targets and
  # runner arguments, preserving order in each list. Calls *directory* only
  # for a nonempty positional token that is not a file or file:line selector.
  # Raises `OptionParser::MissingOption` for a runner flag missing its value.
  def self.split_targets(arguments : Array(String), &directory : String -> Bool) : {Array(String), Array(String)}
    option_parser = Spec::CLI.new.option_parser
    targets = [] of String
    runtime = [] of String
    index = 0_u32
    while index < arguments.size
      option = arguments[index]
      index += 1
      value = arguments[index]?
      if option_parser.consumes_next_arg?(option, value)
        raise OptionParser::MissingOption.new(option) unless value
        runtime << option << value
        index += 1
      elsif !option.empty? && !option.starts_with?('-') && (option.matches?(/\.cr(:\d+)?\z/) || directory.call(option))
        targets << option
      else
        runtime << option
      end
    end
    {targets, runtime}
  end
end
