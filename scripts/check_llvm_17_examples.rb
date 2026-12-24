#!/usr/bin/env ruby
# frozen_string_literal: true

# Compares a run of the compiler specs with spec/compiler/needs_llvm_17.txt,
# the list of examples that need LLVM 17 or later.
#
#   scripts/check_llvm_17_examples.rb LLVM_MAJOR LIST REPORT...
#
# On LLVM 16 and earlier the examples skipped in the listed files must be
# exactly the listed ones. On LLVM 17 and later none of the listed files may
# skip an example, every listed example must have run, and so must examples of
# each file in FILES_THAT_MUST_RUN. The last REPORT that names an example
# decides its state. Prints the counts file by file. Exits 1 and names each
# difference.

require "cgi"

FILES_THAT_MUST_RUN = %w[
  spec/compiler/codegen/line_patch_spec.cr
  spec/compiler/codegen/release_partition_records_spec.cr
  spec/compiler/codegen/release_units_spec.cr
  spec/compiler/codegen/straight_through_spec.cr
].freeze

abort "usage: check_llvm_17_examples.rb LLVM_MAJOR LIST REPORT..." if ARGV.size < 3
llvm_major = Integer(ARGV.shift, 10)
listed = File.readlines(ARGV.shift, chomp: true).reject { |line| line.empty? || line.start_with?("#") }
             .map { |line| line.split("\t", 2) }
abort "the list is empty or a line has no tab" if listed.empty? || listed.any? { |pair| pair.size != 2 }

# [file, name] => state. The formatter writes each <testcase> on one line and
# a failure, an error or a skip on the next one.
state_of = {}
ARGV.each do |report|
  key = nil
  File.foreach(report, encoding: "UTF-8") do |line|
    line = line.scrub
    if (match = line.match(/<testcase file="([^"]*)" classname="[^"]*" name="([^"]*)"/))
      file = CGI.unescapeHTML(match[1])
      key = [file[%r{spec/.*}] || file, CGI.unescapeHTML(match[2])]
      state_of[key] = "passed"
    elsif key && (match = line.match(%r{\A\s*<(skipped|failure|error)[ />]}))
      state_of[key] = match[1]
    end
  end
end

files = (FILES_THAT_MUST_RUN + listed.map(&:first)).uniq.sort
problems = []
files.each do |file|
  states = state_of.select { |(example_file, _), _| example_file == file }.values
  skipped = states.count("skipped")
  failed = states.count("failure") + states.count("error")
  puts "#{file}: #{states.size - skipped} ran, #{failed} failed, #{skipped} skipped"
  problems << "no example of #{file} ran" if llvm_major >= 17 && states.size == skipped
end
skipped = state_of.select { |(file, _), state| files.include?(file) && state == "skipped" }.keys
if llvm_major < 17
  (skipped - listed).each { |file, name| problems << "skipped and not on the list: #{file}: #{name}" }
  (listed - skipped).each { |file, name| problems << "on the list and not skipped: #{file}: #{name}" }
else
  skipped.each { |file, name| problems << "skipped on LLVM #{llvm_major}: #{file}: #{name}" }
  (listed - state_of.keys).each { |file, name| problems << "did not run: #{file}: #{name}" }
end
puts "LLVM #{llvm_major}: #{listed.size} examples on the list, #{skipped.size} skipped in these files"
problems.each { |problem| warn "::error::#{problem}" }
exit(problems.empty? ? 0 : 1)
