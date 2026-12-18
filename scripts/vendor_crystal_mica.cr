# Places the one copy of Mica the standard library runs on into
# `src/crystal/mica/` (namespace `Crystal::Mica`), taken from a tagged Mica
# release:
#
# - `Mica::Regex`, the default `Regex` engine (see `doc/regex_mica.md`), and
#   the compiler's check of regex literals;
# - `Mica::YAML`'s pull parser and emitter, the default YAML engine (see
#   `doc/yaml_mica.md`);
# - `Mica::Deflate`, `Mica::Zlib` and `Mica::Gzip`, the default engine of
#   `Compress::*` and `Digest::CRC32`/`Digest::Adler32` (see
#   `doc/compress_mica.md`);
# - `Mica::Encoding`, the default engine of `String#encode` and IO encodings
#   (see `doc/encoding_mica.md`);
# - the files of `Mica::Core` those four use, once.
#
# Usage:
#
#     crystal run scripts/vendor_crystal_mica.cr -- --tag v0.10.5
#     crystal run scripts/vendor_crystal_mica.cr -- --tag v0.10.5 --check
#     crystal run scripts/vendor_crystal_mica.cr -- --tag v0.10.5 --source path/to/mica/clone
#
# The script fetches *tag* from https://github.com/amberframework/mica (or
# reads it from the clone given with `--source`) and stops unless the tag
# is the pinned tag object and resolves to the pinned commit and tree, the
# release tarball (`git archive --format=tar.gz --prefix=mica-VERSION/` of the
# commit) has the pinned sha256, and `src/mica.cr` carries the tag's version.
# Every file is read from that commit, never from a working tree. It moves
# every declaration from the top-level `Mica` namespace into `Crystal::Mica`
# (so an application can still require the mica shard at any version without
# the two copies reopening each other) and writes `src/crystal/mica/VENDORED.json`,
# which names the tag, tag object, commit, tree, tarball sha256 and the sha256 of every
# file. `spec/std/crystal/vendor/mica_vendored_spec.cr` checks the committed files
# against that manifest offline.
#
# `--check` builds the copy in a temporary directory and compares it, byte for
# byte, with `src/crystal/mica/`; it exits 1 and names every file that differs,
# is missing or has no pin. CI runs it (`.github/workflows/vendored-sources.yml`).
#
# To move to a new Mica release: add its tag object, commit, tree and tarball
# sha256 to `PINS` (from `git rev-parse TAG`, `git rev-parse TAG^{commit}`,
# `git rev-parse TAG^{tree}` and `git archive --format=tar.gz
# --prefix=mica-VERSION/ COMMIT | shasum -a 256` in a Mica clone), run the
# script with the new tag, and run `spec/std/regex_spec.cr`, `spec/std/regex/`,
# `spec/std/yaml/`, `spec/std/compress/`, `spec/std/string_spec.cr`,
# `spec/std/io/io_spec.cr`, `spec/std/digest/` and `spec/std/http/`, and again
# with `-Duse_pcre2 -Duse_libyaml -Duse_libz -Duse_libiconv`, plus
# `spec/compiler/normalize/regex_spec.cr`.

require "digest/sha256"
require "file_utils"
require "json"
require "option_parser"

SOURCE_REPOSITORY = "https://github.com/amberframework/mica"
MADE_BY           = "scripts/vendor_crystal_mica.cr"
MANIFEST_NAME     = "VENDORED.json"
TARGET            = File.expand_path("../src/crystal/mica", __DIR__)

# A tagged Mica release: the annotated tag object, the commit it resolves to,
# its tree, and the sha256 of the release tarball
# (`git archive --format=tar.gz --prefix=mica-VERSION/ COMMIT`).
record Pin, tag_object : String, commit : String, tree : String, tarball_sha256 : String

PINS = {
  "v0.4.2" => Pin.new(
    tag_object: "1f3874f1d0ed404d59ba90cdf18a38ff4d3226cc",
    commit: "20e75f2fe3064b89506760b375af5583570d0a6c",
    tree: "3037df4f5c016ae42e51eaf21bae089fb1297f95",
    tarball_sha256: "9ef50aa286ebee508b6d2b56278d30ab6efb268559d9df5aa5716e81f8a82c9c",
  ),
  "v0.10.5" => Pin.new(
    tag_object: "8faa091d0c95869d7607aa788c254792526e16b4",
    commit: "d95d67a22f1048f7b2d27bcca4a9798ae9be1e7c",
    tree: "2632a3e6a86ec063ba091e9fb3dec2e679f062e3",
    tarball_sha256: "c0b0e8840398da22509c7709334447947dfc94750e0ea23d6b995f6af50f85c6",
  ),
}

# The files of `src/mica/core/` the four components use, in require order.
# The generated `core.cr` requires them; the upstream entry points of Regex,
# YAML and DEFLATE require `./core`, and Encoding requires `./core/position`
# and `./core/error` itself (it loads with `String`, before most of the
# standard library).
CORE_FILES = %w(position error excerpt work_budget utf8 byte_search byte_scan processor_kernels)

# The YAML files the standard library's pull parser and builder need, in
# require order. Mica's node API (node, composer, schema, any, resolver) is
# left out: the standard library has its own.
YAML_FILES = %w(styles dialect errors parse_limits token source scanner pull_parser emit_error emitter)

# Copied whole, each with its upstream entry point (`src/mica/<name>.cr`).
WHOLE_COMPONENTS = %w(regex deflate encoding)

# Directories inside a component that are left out. `regex/static/` holds the
# programs behind the `Mica::Regex.static` macro, which run while an
# application builds; the standard library compiles patterns at run time.
SKIPPED_DIRECTORIES = %w(regex/static/)

# The compression entry points outside `src/mica/deflate/`.
COMPRESSION_FILES = %w(zlib gzip)

def git(repository : String, *arguments : String) : String
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("git", ["-C", repository] + arguments.to_a, output: output, error: error)
  abort "git #{arguments.join(' ')} failed in #{repository}: #{error.to_s.strip}" unless status.success?
  output.to_s
end

# Moves a Mica source file from `Mica` to `Crystal::Mica`. Every top-level
# declaration in Mica opens `module Mica`, `class Mica::...` or
# `struct Mica::...`, and the only fully qualified references are
# `::Mica::...`; bare `Mica::...` references resolve through the enclosing
# namespace, so they need no change.
def move_namespace(path : String, source : String) : String
  moved = source.lines(chomp: false).map do |line|
    if line.starts_with?("module Mica") || line.starts_with?("class Mica") || line.starts_with?("struct Mica")
      line.sub(" Mica", " Crystal::Mica")
    else
      line.gsub("::Mica::", "::Crystal::Mica::")
    end
  end.join
  moved.each_line.with_index(1) do |line, number|
    if line =~ /\A(module|class|struct|enum|lib|alias|annotation|abstract|macro|def) / && !line.includes?("Crystal::Mica")
      abort "#{path}:#{number} declares something outside the Mica namespace: #{line.strip}"
    end
    if line.gsub("Crystal::Mica", "") =~ /(\A|[^\w:])::Mica\b/
      abort "#{path}:#{number} still names ::Mica after the move to Crystal::Mica: #{line.strip}"
    end
  end
  moved
end

# The source of Mica at *pin*: reads files from the commit with `git show`.
struct MicaRelease
  getter tag : String
  getter pin : Pin
  getter version : String

  def initialize(@repository : String, @tag : String, @pin : Pin)
    tag_object = git(@repository, "rev-parse", "--verify", "refs/tags/#{@tag}").strip
    abort "tag #{@tag} is object #{tag_object}, the pin is #{@pin.tag_object}" unless tag_object == @pin.tag_object
    commit = git(@repository, "rev-parse", "--verify", "refs/tags/#{@tag}^{commit}").strip
    abort "tag #{@tag} resolves to #{commit}, the pin is #{@pin.commit}" unless commit == @pin.commit
    tree = git(@repository, "rev-parse", "--verify", "#{commit}^{tree}").strip
    abort "commit #{commit} has tree #{tree}, the pin is #{@pin.tree}" unless tree == @pin.tree
    @version = read("src/mica.cr")[/VERSION = "([^"]+)"/, 1]? || abort "no VERSION in src/mica.cr at #{@tag}"
    abort "src/mica.cr at #{@tag} says #{@version}, expected #{@tag.lchop('v')}" unless "v#{@version}" == @tag
    tarball_sha256 = tarball_sha256_of(commit, "mica-#{@version}/")
    abort "the release tarball of #{commit} has sha256 #{tarball_sha256}, the pin is #{@pin.tarball_sha256}" unless tarball_sha256 == @pin.tarball_sha256
  end

  def read(path : String) : String
    git(@repository, "show", "#{@pin.commit}:#{path}")
  end

  # The paths of every file under *directory* at the pinned commit, sorted.
  def list_of_files_under(directory : String) : Array(String)
    git(@repository, "ls-tree", "-r", "--name-only", @pin.commit, "--", directory).lines.sort!
  end

  private def tarball_sha256_of(commit : String, prefix : String) : String
    digest = Digest::SHA256.new
    process = Process.new("git", ["-C", @repository, "archive", "--format=tar.gz", "--prefix=#{prefix}", commit], output: Process::Redirect::Pipe, error: Process::Redirect::Inherit)
    buffer = Bytes.new(64 * 1024)
    while (count = process.output.read(buffer)) > 0
      digest.update(buffer[0, count])
    end
    abort "git archive #{commit} failed" unless process.wait.success?
    digest.final.hexstring
  end
end

# Writes the copy of *release* into *destination*, which must be empty.
def write_copy(release : MicaRelease, destination : String) : Nil
  list_of_files = [] of String
  write = ->(relative : String, contents : String) do
    target = File.join(destination, relative)
    Dir.mkdir_p(File.dirname(target))
    File.write(target, contents)
    list_of_files << relative
  end
  copy = ->(relative : String) do
    upstream = "src/mica/#{relative}"
    write.call(relative, move_namespace(upstream, release.read(upstream)))
  end

  CORE_FILES.each { |name| copy.call("core/#{name}.cr") }
  WHOLE_COMPONENTS.each do |component|
    copy.call("#{component}.cr")
    release.list_of_files_under("src/mica/#{component}/").each do |path|
      relative = path.lchop("src/mica/")
      next unless relative.ends_with?(".cr")
      next if SKIPPED_DIRECTORIES.any? { |directory| relative.starts_with?(directory) }
      copy.call(relative)
    end
  end
  COMPRESSION_FILES.each { |name| copy.call("#{name}.cr") }
  YAML_FILES.each { |name| copy.call("yaml/#{name}.cr") }
  release.list_of_files_under("src/mica/yaml/emitter/").each { |path| copy.call(path.lchop("src/mica/")) }

  write.call("version.cr", String.build do |io|
    io << "# Generated by " << MADE_BY << ".\n\n"
    io << "# :nodoc:\nmodule Crystal::Mica\n"
    io << "  VERSION = " << release.version.inspect << "\n"
    io << "  TAG     = " << release.tag.inspect << "\n"
    io << "  COMMIT  = " << release.pin.commit.inspect << "\n"
    io << "end\n\n# :nodoc:\nmodule Crystal::Mica::Core\nend\n"
  end)
  write.call("core.cr", String.build do |io|
    io << "# Generated by " << MADE_BY << ": the parts of Mica::Core the standard library uses.\n\n"
    io << %(require "./version"\n)
    CORE_FILES.each { |name| io << %(require "./core/) << name << %("\n) }
  end)
  write.call("yaml.cr", String.build do |io|
    io << "# Generated by " << MADE_BY << ": Mica's YAML pull parser and emitter.\n\n"
    io << %(require "./core"\n\n)
    io << "# :nodoc:\nmodule Crystal::Mica::YAML\nend\n\n"
    YAML_FILES.each { |name| io << %(require "./yaml/) << name << %("\n) }
  end)

  # Every file opens `Crystal::Mica`, which `version.cr` declares, so each
  # upstream entry point requires it first.
  (WHOLE_COMPONENTS + COMPRESSION_FILES).each do |name|
    entry = File.join(destination, "#{name}.cr")
    File.write(entry, %(require "./version"\n) + File.read(entry))
  end

  write.call("LICENSE", release.read("LICENSE"))

  manifest = JSON.build(indent: 2) do |json|
    json.object do
      json.field "source", SOURCE_REPOSITORY
      json.field "tag", release.tag
      json.field "tag_object", release.pin.tag_object
      json.field "version", release.version
      json.field "commit", release.pin.commit
      json.field "tree", release.pin.tree
      json.field "tarball_sha256", release.pin.tarball_sha256
      json.field "namespace", "Crystal::Mica"
      json.field "made_by", MADE_BY
      json.field "note", "A pinned copy of a tagged Mica release. Change Mica in its own repository, tag it, and run the script again; edits made here fail the check."
      json.field "list_of_files" do
        json.array do
          list_of_files.sort.each do |relative|
            json.object do
              json.field "path", relative
              json.field "sha256", Digest::SHA256.hexdigest(File.read(File.join(destination, relative)))
            end
          end
        end
      end
    end
  end
  File.write(File.join(destination, MANIFEST_NAME), manifest + "\n")
end

# Every file under *directory*, relative to it, sorted.
def list_of_files_in(directory : String) : Array(String)
  Dir.glob(File.join(directory, "**", "*"), match: :dot_files)
    .select { |path| File.file?(path) }
    .map { |path| Path[path].relative_to(directory).to_posix.to_s }
    .sort!
end

# What the command line asked for.
class Request
  property tag : String? = nil
  property source : String? = nil
  property? check : Bool = false
end

request = Request.new
OptionParser.parse do |parser|
  parser.banner = "usage: crystal run scripts/vendor_crystal_mica.cr -- --tag TAG [--source MICA_CLONE] [--check]"
  parser.on("--tag TAG", "the Mica release to vendor (one of #{PINS.keys.join(", ")})") { |value| request.tag = value }
  parser.on("--source DIRECTORY", "a Mica clone that has the tag, instead of fetching it") { |value| request.source = value }
  parser.on("--check", "compare src/crystal/mica/ with the tag and exit 1 on any difference") { request.check = true }
  parser.on("-h", "--help", "show this help") do
    puts parser
    exit
  end
  parser.invalid_option { |flag| abort "unknown option #{flag}\n#{parser}" }
end

chosen_tag = request.tag || abort("--tag is required: the copy comes from one tagged Mica release")
pin = PINS[chosen_tag]? || abort("#{chosen_tag} has no pin; add its tag object, commit, tree and tarball sha256 to PINS")

workspace = File.tempname("vendor_crystal_mica")
Dir.mkdir_p(workspace)
begin
  repository = request.source || File.join(workspace, "mica").tap do |clone|
    git(workspace, "init", "--quiet", clone)
    git(clone, "fetch", "--quiet", "--depth", "1", "--no-tags", SOURCE_REPOSITORY, "+refs/tags/#{chosen_tag}:refs/tags/#{chosen_tag}")
  end
  release = MicaRelease.new(repository, chosen_tag, pin)

  staging = File.join(workspace, "copy")
  Dir.mkdir_p(staging)
  write_copy(release, staging)

  if request.check?
    expected = list_of_files_in(staging)
    present = Dir.exists?(TARGET) ? list_of_files_in(TARGET) : [] of String
    list_of_problems = [] of String
    (expected - present).each { |path| list_of_problems << "missing: #{path}" }
    (present - expected).each { |path| list_of_problems << "no pin: #{path}" }
    (expected & present).each do |path|
      next if File.read(File.join(staging, path)) == File.read(File.join(TARGET, path))
      list_of_problems << "differs from #{chosen_tag}: #{path}"
    end
    unless list_of_problems.empty?
      STDERR.puts "src/crystal/mica/ does not match Mica #{chosen_tag} (#{pin.commit}):"
      list_of_problems.each { |problem| STDERR.puts "  #{problem}" }
      exit 1
    end
    puts "src/crystal/mica/: #{expected.size} files match Mica #{chosen_tag} (#{pin.commit})"
  else
    FileUtils.rm_rf(TARGET)
    FileUtils.cp_r(staging, TARGET)
    puts "Vendored #{list_of_files_in(TARGET).size} files from Mica #{chosen_tag} (#{pin.commit}) into #{TARGET}"
  end
ensure
  FileUtils.rm_rf(workspace)
end
