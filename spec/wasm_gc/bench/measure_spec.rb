#!/usr/bin/env ruby
# frozen_string_literal: true
require_relative "measure"

# Exercise the warmup cut, the exact 99th percentile rank and its neighbor.
records = (0...2200).flat_map { |i| [RenderProof::DIGESTS[i % RenderProof::DIGESTS.size].to_s, (i < 200 ? 9000 : i - 199).to_s] }
raise "wrong timing boundary" unless RenderProof.stats(records) == [1000.5, 1980, 2000]

def refuse(needle, records)
  begin
    RenderProof.stats(records)
  rescue RuntimeError => e
    return if e.message.include?(needle)
    raise
  end
  raise "expected #{needle}"
end

refuse("expected 2200", records.take(4399))
refuse("expected 2200", records + ["0", "1"])
refuse("invalid render time", records.dup.tap { |r| r[401] = "0" })
[0, 199, 200, 2199].each do |frame|
  refuse("wrong page #{frame}", records.dup.tap { |r| r[frame * 2] = "-1" })
end
puts "Render controls passed including the warmup edge and final page."
