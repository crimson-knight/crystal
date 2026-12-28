module Spec
  # Attaches a named value to the current example's JUnit report.
  # Repeating a key replaces its value. Other formatters ignore these values.
  def self.report_property(key : String, value : String) : Nil
    raise ArgumentError.new("A report property needs a name") if key.empty?
    if (details = Fiber.current.junit_details) && details.recording?
      details.properties[key] = value
    end
  end

  # :nodoc:
  class JUnitFormatter < Formatter
    class WriteError < Exception
    end

    # The example fiber owns these buffers. Other fibers keep their own output.
    class Details
      getter properties = {} of String => String
      getter stdout : IO::Memory { IO::Memory.new }
      getter stderr : IO::Memory { IO::Memory.new }
      property? recording = true

      def initialize(example : Example)
        groups = [] of String
        parent = example.parent
        while parent.is_a?(ExampleGroup)
          groups << parent.description
          parent = parent.parent
        end
        unless groups.empty?
          @properties["group"] = groups.reverse!.join(" / ")
          groups.each_with_index { |group, index| @properties["group.#{index}"] = group }
        end
        tags = example.all_tags
        unless tags.empty?
          @properties["tags"] = tags.join(",")
          tags.each_with_index { |tag, index| @properties["tag.#{index}"] = tag }
        end
      end

      def output : String?
        @stdout.try(&.to_s)
      end

      def errors : String?
        @stderr.try(&.to_s)
      end
    end

    private record Entry, result : Result, details : Details?
    @started_at = Time.utc
    @entries = [] of Entry

    def report(result : Result) : Nil
      @entries << Entry.new(result, Fiber.current.junit_details)
    end

    def self.file(cli : CLI, output_path : Path) : JUnitFormatter
      path = output_path.extension == ".xml" ? output_path : output_path.join("output.xml")
      Dir.mkdir_p(path.dirname)
      new(cli, File.new(path, "w"))
    rescue ex : IO::Error
      raise WriteError.new("Cannot write JUnit report '#{path}': #{ex.message}", cause: ex)
    end

    def finish(elapsed_time : Time::Span, aborted : Bool) : Nil
      begin
        @io.puts %(<?xml version="1.0" encoding="UTF-8"?>)
        @io << "<testsuites"
        totals(@entries, elapsed_time)
        @io.puts ">"
        @entries.group_by { |entry| relative_path(entry.result.file) }.each do |file, entries|
          suite(file, entries)
        end
        @io.puts "</testsuites>"
      ensure
        @io.close
      end
    rescue ex : IO::Error
      io = @io
      path = io.is_a?(File) ? io.path : "output"
      raise WriteError.new("Cannot write JUnit report '#{path}': #{ex.message}", cause: ex)
    end

    private def relative_path(file : String) : String
      Path.new(file.scrub.gsub('\0', Char::REPLACEMENT)).expand.relative_to(Dir.current).to_posix.to_s
    end

    private def totals(entries : Array(Entry), elapsed : Time::Span) : Nil
      @io << %( tests=") << entries.size
      @io << %(" skipped=") << entries.count(&.result.kind.pending?)
      @io << %(" errors=") << entries.count(&.result.kind.error?)
      @io << %(" failures=") << entries.count(&.result.kind.fail?)
      @io << %(" time=") << ("%.3f" % elapsed.total_seconds) << '"'
    end

    private def suite(file : String, entries : Array(Entry)) : Nil
      @io << "  <testsuite"
      attribute("name", file)
      totals(entries, entries.sum(Time::Span.zero) { |entry| entry.result.elapsed || Time::Span.zero })
      attribute("timestamp", @started_at.to_rfc3339)
      attribute("hostname", System.hostname)
      @io.puts ">"
      @io.puts "    <properties>"
      write_property("crystal.version", Crystal::VERSION)
      write_property("flags", @cli.report_flags)
      if seed = @cli.randomizer_seed
        write_property("seed", seed.to_s)
      end
      if commit = @cli.report_commit
        write_property("commit", commit)
      end
      @io.puts "    </properties>"
      path = Path.new(file)
      classname = path.parts.join('.').rchop(path.extension)
      entries.each { |entry| testcase(entry, file, classname) }
      @io.puts "  </testsuite>"
    end

    private def testcase(entry : Entry, file : String, classname : String) : Nil
      result = entry.result
      @io << "    <testcase"
      attribute("file", file)
      attribute("classname", classname)
      attribute("name", result.description)
      attribute("line", result.line.to_s)
      attribute("time", (result.elapsed || Time::Span.zero).total_seconds.to_s)
      @io.puts ">"
      ex = result.exception
      if result.kind.pending?
        @io << "      <skipped"
        attribute("message", ex.try(&.message) || "Pending")
        @io.puts "/>"
      elsif !result.kind.success?
        tag = result.kind.error? ? "error" : "failure"
        @io << "      <" << tag
        attribute("type", ex ? ex.class.name : tag)
        if message = ex.try(&.message)
          attribute("message", message)
        end
        @io << '>'
        if backtrace = ex.try(&.backtrace?)
          text(backtrace.join('\n'))
        end
        @io << "</" << tag << ">\n"
      end
      metadata = entry.details.try(&.properties)
      if ex.is_a?(AssertionFailed) || (metadata && !metadata.empty?)
        @io.puts "      <properties>"
        metadata.try &.each { |key, value| write_property(key, value) }
        if ex.is_a?(AssertionFailed)
          write_property("failure.file", relative_path(ex.file))
          write_property("failure.line", ex.line.to_s)
          if comparison = ex.comparison
            write_property("expected", comparison[0])
            write_property("actual", comparison[1])
          end
        end
        @io.puts "      </properties>"
      end
      if details = entry.details
        stream("system-out", details.output)
        stream("system-err", details.errors)
      end
      @io.puts "    </testcase>"
    end

    private def stream(tag : String, value : String?) : Nil
      return unless value
      @io << "      <" << tag << ">"
      text(value)
      @io << "</" << tag << ">\n"
    end

    private def write_property(key : String, value : String) : Nil
      @io << "        <property"
      attribute("name", key)
      attribute("value", value)
      @io.puts "/>"
    end

    private def attribute(key : String, value : String) : Nil
      @io << ' ' << key << %(=")
      text(value)
      @io << '"'
    end

    # XML 1.0 section 2.2. References preserve whitespace even in attributes.
    private def text(value : String) : Nil
      value.scrub.each_char do |char|
        case char
        when '&'  then @io << "&amp;"
        when '<'  then @io << "&lt;"
        when '>'  then @io << "&gt;"
        when '"'  then @io << "&quot;"
        when '\'' then @io << "&#39;"
        when '\t' then @io << "&#9;"
        when '\n' then @io << "&#10;"
        when '\r' then @io << "&#13;"
        when ' '..'\uD7FF', '\uE000'..'\uFFFD', '\u{10000}'..'\u{10FFFF}'
          @io << char
        else
          @io << Char::REPLACEMENT
        end
      end
    end
  end
end

class Fiber
  # :nodoc:
  property junit_details : Spec::JUnitFormatter::Details?
end

# Keep terminal output and descriptor ownership unchanged. Only the example's
# own writes are attributable. A child fiber or subprocess can outlive it.
class IO::FileDescriptor
  def write(slice : Bytes) : Nil
    super
    return unless same?(STDOUT) || same?(STDERR)
    if (details = Fiber.current.junit_details) && details.recording?
      details.stdout.write(slice) if same?(STDOUT)
      details.stderr.write(slice) if same?(STDERR)
    end
  end

  def write_byte(byte : UInt8) : Nil
    # Synchronous writes already delegate to #write.
    super
    return unless same?(STDOUT) || same?(STDERR)
    if !sync? && (details = Fiber.current.junit_details) && details.recording?
      details.stdout.write_byte(byte) if same?(STDOUT)
      details.stderr.write_byte(byte) if same?(STDERR)
    end
  end
end
