# crystal: strict
require "../../spec_helper"

# Every ordered subset is a saved state. Equal initial bytes force the
# compiler to use the order and multiplicity of paths, even for duplicates.
private module IncrementalInputHistory
  record Source, path : String, text : String

  ROOTS = %w[a.cr b.cr c.cr d.cr].map { |path| Source.new(path, "x") }

  # Yields the empty layout and every ordered layout of one to four files.
  def self.each_layout(&visit : Array(Source) -> Nil) : Nil
    5_u8.times do |size|
      ROOTS.each_permutation(size.to_i32) { |layout| visit.call(layout) }
    end
  end

  # Changes one occurrence at a time, including the last insertion slot.
  def self.each_edit(saved : Array(Source), &visit : Symbol, Array(Source) -> Nil) : Nil
    (0..saved.size).each do |slot|
      ROOTS.each do |source|
        kind = saved.includes?(source) ? :duplicate : :add
        visit.call(kind, saved.dup.insert(slot, source))
      end
    end
    saved.each_with_index do |source, index|
      removed = saved.dup
      removed.delete_at(index)
      visit.call(:remove, removed)
      saved.each_index do |other|
        next unless other > index
        visit.call(:reorder, saved.dup.swap(index, other))
      end
      {
        {:replace, Source.new(source.path, "y")},
        {:rename, Source.new("new.cr", source.text)},
        {:move, Source.new("nested/#{source.path}", source.text)},
        {:combined, Source.new("nested/new.cr", "y")},
      }.each do |kind, replacement|
        edited = saved.dup
        edited[index] = replacement
        visit.call(kind, edited)
      end
    end
  end
end

describe Crystal::IncrementalCache do
  it "finds the exact changed file after a one-byte edit at the original timestamp, then forgets it on undo" do
    with_tempdir("source-history") do
      IncrementalInputHistory::ROOTS.each { |source| File.write(source.path, source.text) }
      edits = 0_u8
      IncrementalInputHistory.each_layout do |layout|
        paths = layout.map(&.path).to_set
        files = {} of String => Crystal::FileFingerprint
        layout.each { |source| files[source.path] = Crystal::IncrementalCache.fingerprint(source.path) }
        saved = Crystal::IncrementalCacheData.new("1", "host", [] of String, "empty", files)
        Crystal::IncrementalCache.changed_files(saved, paths).should be_empty
        layout.each do |source|
          stamp = File.info(source.path).modification_time
          File.write(source.path, "y")
          File.utime(stamp, stamp, source.path)
          File.info(source.path).modification_time.should eq(stamp)
          Crystal::IncrementalCache.changed_files(saved, paths).should eq(Set{source.path})
          File.write(source.path, source.text)
          File.utime(stamp, stamp, source.path)
          Crystal::IncrementalCache.changed_files(saved, paths).should be_empty
          edits += 1_u8
        end
      end
      edits.should eq(196_u8)
    end
  end
end

# A real saved record and lookup log, plus the raw inputs for the clean
# comparison. No filesystem or process is needed to replay these decisions.
private class SavedInputHistory
  alias Source = IncrementalInputHistory::Source
  alias Query = Crystal::Program::RecordedRequire

  getter list_of_sources : Array(Source)
  getter list_of_paths : Array(String)
  getter list_of_hashes : Array(String)
  getter digests_by_path = {} of String => {String, UInt32}
  getter list_of_queries = [] of Query
  getter snapshot : Crystal::IncrementalCacheData
  @evidence = Crystal::LookupEvidence.new

  def initialize(@list_of_sources : Array(Source), directory : String = Dir.current)
    @list_of_paths = @list_of_sources.map(&.path)
    @list_of_hashes = @list_of_sources.map { |source| Crystal::IncrementalCache.content_hash(source.text) }
    fingerprints = {} of String => Crystal::FileFingerprint
    @list_of_sources.each_with_index do |source, index|
      size = source.text.bytesize.to_u32
      @digests_by_path[source.path] = {@list_of_hashes[index], size}
      fingerprints[source.path] = Crystal::FileFingerprint.new(source.path, 0_i64, @list_of_hashes[index], size.to_u64)
      query = Query.new(source.path, "entry.cr", [source.path])
      @list_of_queries << query
      @evidence.observe(query)
    end
    @snapshot = Crystal::IncrementalCacheData.new("1", "host", [] of String, "empty", fingerprints,
      working_directory: directory, build_shape_identity: "A",
      list_of_source_roots: @list_of_paths.dup, list_of_root_hashes: @list_of_hashes.dup)
  end

  # Checks the executable and the resolver independently. Replacing bytes
  # at the same path changes the first answer but keeps the second.
  def check(program : Crystal::Program, current : SavedInputHistory, move : Symbol) : Nil
    reusable = @snapshot.inputs_match?(program, current.list_of_paths, current.list_of_hashes, current.digests_by_path, "A", 1_u32)
    wanted = !current.list_of_sources.empty? && @list_of_sources == current.list_of_sources
    reusable.should eq(wanted), "Source occurrences after #{move}: #{@list_of_sources} -> #{current.list_of_sources}"
    @evidence.matches?(current.list_of_queries).should eq(@list_of_queries == current.list_of_queries), "Lookup order after #{move}"
  end

  RULES = [
    "The order of equal-content roots matters",
    "Every root must have its digest",
    "A different parsed byte requires a new build",
    "Build settings must agree",
    "The working directory must agree",
    "Every source needs a fingerprint",
    "A recorded lookup cannot disappear",
    "Source overrides require compilation",
  ]

  # Each bit changes one raw input. The result comes from the compiler.
  def self.observed(program : Crystal::Program, mask : UInt8) : Bool
    list_of_sources = IncrementalInputHistory::ROOTS
    saved = new(list_of_sources, mask.bit(4) == 1 ? "other" : Dir.current)
    saved.list_of_paths.swap(0, 1) if mask.bit(0) == 1
    saved.list_of_hashes.pop if mask.bit(1) == 1
    if mask.bit(2) == 1
      saved.digests_by_path["a.cr"] = {Crystal::IncrementalCache.content_hash("y"), 1_u32}
    end
    shape = mask.bit(3) == 1 ? "B" : "A"
    saved.snapshot.file_fingerprints.delete("b.cr") if mask.bit(5) == 1
    saved.snapshot.macro_program_inputs.lookup_evidence.observe(saved.list_of_queries.first) if mask.bit(6) == 1
    program.source_overrides = {"a.cr" => "x"} if mask.bit(7) == 1
    saved.snapshot.inputs_match?(program, saved.list_of_paths, saved.list_of_hashes, saved.digests_by_path, shape, 1_u32)
  ensure
    program.source_overrides = nil
  end

  # Give the solver the full decision table, including any erroneous hits.
  # Each question asks for an accepted state that violates one named rule.
  def self.questions(accepted : Array(UInt8)) : String
    String.build do |io|
      io << "(set-logic QF_BV)\n(declare-const mask (_ BitVec 8))\n(define-fun hit () Bool (or false"
      accepted.each { |mask| io << " (= mask (_ bv#{mask} 8))" }
      io << "))\n"
      RULES.each_with_index do |rule, index|
        io << "(echo \"#{rule}\")\n(push)\n(assert hit)\n"
        io << "(assert (= ((_ extract #{index} #{index}) mask) #b1))\n(check-sat)\n(pop)\n"
      end
      io << "(echo \"The unchanged state is reusable\")\n(assert (= mask #x00))\n(assert (not hit))\n(check-sat)\n(exit)\n"
    end
  end
end

describe Crystal::IncrementalCacheData do
  it "requires complete evidence across all 256 combinations of eight independent edits" do
    program = Crystal::Program.new
    accepted = [] of UInt8
    256_u16.times do |state|
      mask = state.to_u8
      accepted << mask if SavedInputHistory.observed(program, mask)
    end
    if path = ENV["CRYSTAL_INPUT_HISTORY_PROOF"]?
      File.write(path, SavedInputHistory.questions(accepted))
    end
    SavedInputHistory::RULES.each_with_index do |rule, index|
      accepted.any? { |mask| mask.bit(index) == 1 }.should be_false, rule
    end
    accepted.should eq([0_u8])
  end

  it "matches an independent ordered input list after every edit and undo" do
    program = Crystal::Program.new
    counts = Hash(Symbol, UInt16).new(0_u16)
    layouts = 0_u8
    IncrementalInputHistory.each_layout do |list_of_sources|
      layouts += 1_u8
      saved = SavedInputHistory.new(list_of_sources)
      saved.check(program, saved, :save)
      IncrementalInputHistory.each_edit(list_of_sources) do |kind, changed|
        current = SavedInputHistory.new(changed)
        saved.check(program, current, kind)
        current.check(program, current, :resave)
        current.check(program, saved, :reverse)
        saved.check(program, saved, :undo)
        counts[kind] += 1_u16
      end
    end
    layouts.should eq(65_u8)
    counts.should eq({add: 196_u16, duplicate: 848_u16, remove: 196_u16, reorder: 228_u16,
                      replace: 196_u16, rename: 196_u16, move: 196_u16, combined: 196_u16}.to_h)
  end
end
