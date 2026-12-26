#!/usr/bin/env ruby
# frozen_string_literal: true

require "open3"
require "tmpdir"

# Run in a bounded cluster job with a private Crystal cache. Keep stdout
# binary so an extra newline or a changed UTF-8 byte fails the same way.
root = File.join(__dir__, "ladder")
Dir.mktmpdir("native-") do |dir|
  cache = {"CRYSTAL_CACHE_DIR" => File.join(dir, "cache"), "NO_COLOR" => "1"}
  1.upto(16) do |id|
    sources = Dir.glob(File.join(root, format("%02d_*.cr", id)))
    raise "expected one source for #{id}" unless sources.size == 1
    source = sources.first
    out, err, status = Open3.capture3(cache, "crystal-alpha", "run", source, binmode: true)
    raise "#{source}: #{status.inspect} #{err}" unless status.success? && err.empty?
    raise "#{source}: stdout mismatch" unless out == File.binread(source.sub(/\.cr\z/, ".out"))
    puts "#{File.basename(source)} #{out.bytesize} bytes, empty stderr, exit 0"
  end

  # Exercise the declared byte type at its boundary, then test one step
  # outside using a wider literal. Check the second increment before retry.
  original = File.read(File.join(root, "04_mutation.cr"))
  path = File.join(dir, "edge.cr")
  File.write(path, original + <<~CRYSTAL)
    puts Counter.new(255_u8).value
    begin
      counter.advance
    rescue OverflowError
      puts "overflow"
    end
    puts other.value
  CRYSTAL
  out, err, status = Open3.capture3(cache, "crystal-alpha", "run", path)
  expected = File.read(File.join(root, "04_mutation.out")) + "255\noverflow\n255\n"
  raise "incorrect state after overflow: #{out.inspect} #{err}" unless status.success? && err.empty? && out == expected

  {"256_u16" => "UInt8", "-1" => "UInt8", "" => "wrong number of arguments"}.each do |argument, error|
    File.write(path, original + "Counter.new(#{argument})\n")
    log, status = Open3.capture2e(cache, "crystal-alpha", "build", "--no-codegen", path)
    raise "unexpected refusal: #{log}" unless status.exitstatus == 1 && log.include?(error)
    puts "Counter.new(#{argument}) refused: #{log.lines.grep(/Error:/).last}"
  end
end
puts "Native ladder and byte boundaries passed."
