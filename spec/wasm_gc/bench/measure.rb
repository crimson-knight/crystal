#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../run_ladder"
require "csv"

module RenderProof
  WARMUP = 200
  SAMPLES = 2_000
  RUNS = 5

  # Independent HTML oracle. The workload varies its label on every page.
  DIGESTS = ("A".."B").map do |letter|
    html = "<li>#{letter}</li>"
    8.times { html = "<ul>#{html}#{html}</ul>" }
    raise "invalid reference page" unless html.bytesize == 4855
    html.bytes.each_with_index.sum { |byte, index| byte * (index + 1) }
  end.freeze

  def self.stats(lines)
    raise "expected 2200 digest/time pairs" unless lines.size == 2 * (WARMUP + SAMPLES)
    times = []
    lines.each_slice(2).with_index do |(digest, elapsed), frame|
      raise "wrong page #{frame}" unless digest.chomp == DIGESTS[frame % DIGESTS.size].to_s
      time = Integer(elapsed, 10)
      raise "invalid render time" unless time.positive?
      times << time if frame >= WARMUP
    end
    times.sort!
    [(times[999] + times[1000]) / 2.0, times[1979], times.last]
  end

  def self.measure(dir, lane, path, number)
    prefix = File.join(dir, "#{lane}-#{number}")
    executable = %w[compiled release].include?(lane) ? path.sub(/\.wasm\z/, "-timed.wasm") : path
    argv = lane == "native" ? [path] : ["node", File.join(__dir__, "run.mjs"), lane, executable]
    ok = system("/usr/bin/time", "-l", *argv, out: "#{prefix}.txt", err: "#{prefix}.log")
    log = File.read("#{prefix}.log")
    raise "#{lane} run #{number}: #{$?.inspect} #{log} #{File.binread("#{prefix}.txt", 500)}" unless ok
    rss = Integer(log[/^\s*(\d+)\s+maximum resident set size/, 1])
    raise "peak RSS must be positive" unless rss.positive?
    [*Ladder.sizes(File.binread(path)), *stats(File.readlines("#{prefix}.txt")), rss]
  end

  def self.run(dir, compiled)
    lanes = {"native" => "native", "wasi" => "wasi.wasm",
             "handwritten" => "handwritten.wasm"}
    lanes.merge!("compiled" => "compiled.wasm", "release" => "release.wasm") if compiled
    data = Hash.new { |hash, key| hash[key] = [] }
    CSV.open(File.join(dir, "runs.csv"), "w") do |csv|
      csv << %w[lane run raw_bytes gzip_bytes p50_ns p99_ns longest_render_ns peak_rss_bytes]
      RUNS.times do |i|
        lanes.keys.rotate(i).each do |lane|
          row = measure(dir, lane, File.expand_path(lanes.fetch(lane), dir), i + 1)
          data[lane] << row
          csv << [lane, i + 1, *row]
          puts "#{lane} run #{i + 1} #{row.inspect}"
        end
      end
      data.each do |lane, rows|
        median = rows.transpose.map { |column| column.sort.fetch(RUNS / 2) }
        csv << [lane, "median", *median]
        puts "#{lane} median #{median.inspect}"
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: ruby measure.rb DIR [--compiled]" unless ARGV.length == 1 ||
    (ARGV.length == 2 && ARGV.last == "--compiled")
  RenderProof.run(ARGV.first, ARGV.length == 2)
end
