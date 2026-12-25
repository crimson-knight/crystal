#!/usr/bin/ruby
# frozen_string_literal: true

# Places the standard library's copy of Beryl (`Crystal::Beryl`, behind
# `Digest`, `HTTP` over TLS and the rest; see `doc/http_tls_opt_in.md`) into
# `src/crystal/vendor/`, taken from a tagged Beryl release.
#
#   /usr/bin/ruby scripts/vendor_beryl.rb --tag v0.2.14
#   /usr/bin/ruby scripts/vendor_beryl.rb --tag v0.2.14 --check
#   /usr/bin/ruby scripts/vendor_beryl.rb --tag v0.2.14 --source path/to/beryl/clone
#
# The script fetches *tag* from https://github.com/amberframework/beryl (or
# reads it from the clone given with `--source`) and stops unless the tag
# is the pinned tag object and resolves to the pinned commit and tree, the
# release tarball (`git archive --format=tar.gz --prefix=beryl-VERSION/` of the
# commit) has the pinned sha256, and `src/beryl/version.cr` carries the tag's
# version. It then runs Beryl's own `scripts/vendor_into.rb`, from a worktree
# of that commit, with `--namespace Crystal`, and adds the tag, tree and
# tarball sha256 to the manifest it writes (`BERYL_VENDORED.json`).
# `spec/std/crystal/vendor/beryl_vendored_spec.cr` checks the committed files
# against that manifest offline.
#
# `--check` builds the copy in a temporary directory and compares it, byte for
# byte, with `src/crystal/vendor/`; it exits 1 and names every file that
# differs, is missing or has no pin. CI runs it
# (`.github/workflows/vendored-sources.yml`).
#
# To move to a new Beryl release: add its tag object, commit, tree and tarball
# sha256 to PINS (from `git rev-parse TAG`, `git rev-parse TAG^{commit}`,
# `git rev-parse TAG^{tree}` and `git archive --format=tar.gz
# --prefix=beryl-VERSION/ COMMIT | shasum -a 256` in a Beryl clone), run the
# script with the new tag, and run `spec/std/crystal/vendor/`,
# `spec/std/digest/`, `spec/std/http/` and `spec/std/openssl/`.

require "digest"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
TARGET = File.join(ROOT, "src", "crystal", "vendor")
SOURCE_REPOSITORY = "https://github.com/amberframework/beryl"
MANIFEST_NAME = "BERYL_VENDORED.json"
MADE_BY = "scripts/vendor_beryl.rb, which runs Beryl's scripts/vendor_into.rb at the tag"

# A tagged Beryl release: the annotated tag object, the commit it resolves to,
# its tree, and the sha256 of the release tarball
# (`git archive --format=tar.gz --prefix=beryl-VERSION/ COMMIT`).
Pin = Struct.new(:tag_object, :commit, :tree, :tarball_sha256, keyword_init: true)

PINS = {
  "v0.2.14" => Pin.new(
    tag_object: "5de3e600da064147c06bc58e4fc3b18d94fae243",
    commit: "af2e750604e45348df12811db25b1655908d11b4",
    tree: "bc8ff748aaefb2223edb96c7e114de9433172de2",
    tarball_sha256: "761c12b9053e8ccd244479b49c271ce5bec305a096b81a8b38a243a018f4609a",
  ),
  "v0.2.13" => Pin.new(
    tag_object: "755a5ccf88dd9078602f3f6aa719d976b02a11a5",
    commit: "9bd8fb591bccdcf27a16df5ff4ca998ffdb73fc6",
    tree: "8fcfb10eb91de19e555ca8733add5157df45ed66",
    tarball_sha256: "c6623143e144d2c14441d2d44d258cfaba2187bc13bb2e7a6d3978bb0fbaf82a",
  ),
  "v0.2.12" => Pin.new(
    tag_object: "37dadd794bd083af8b8e71935e0db74f171c12d7",
    commit: "313810621da836bbdd096f08ecd81754bacc5888",
    tree: "68ba05fd8859d04268fd42f483f77b032eb48b22",
    tarball_sha256: "40ccf1edb8e12bcad2aef96dc4980f5bf9c27be5bc0863c3c2c9d4c733bff4a7",
  ),
  "v0.2.11" => Pin.new(
    tag_object: "6956b4462cc032b30006b9c0c656205917bc6512",
    commit: "643ee8a2051ec7e7e28de3699847043fdbcaa2fa",
    tree: "35b2d4a2a0fc22a5dd73594d287b03e5ce215548",
    tarball_sha256: "021807d9f29f84f2ce85734b1eb9bfc944aa2f0450683b790d0a8cd833ca6ec6",
  ),
  "v0.2.10" => Pin.new(
    tag_object: "95f1ddfe35edb065d9045781baf1a2da5d409872",
    commit: "9a21a4b6ec97c81e07bc89ec1089742b19578eb5",
    tree: "95187b723dab7cd67823a5ddb38dd6919933370c",
    tarball_sha256: "a61b1dcbd43025c3db8e71f58ce7430160e41618c8c7998b58df93a9aa75cf33",
  ),
  "v0.2.6" => Pin.new(
    tag_object: "9b06702c36012e04d3776e8685922ac631304123",
    commit: "d3c04cfb1764992cbffbda6f6c48fa83e8724464",
    tree: "0c3b7992429387318ade654d0122a7e941544846",
    tarball_sha256: "7555c54b789df1f3b153a39b73ae8c2ec3f8be71de89c812ff480edbc8a2b9f7",
  ),
}.freeze

def fail_with(message)
  warn "vendor_beryl: #{message}"
  exit 1
end

def run(*command, chdir: ROOT)
  output, error, status = Open3.capture3(*command, chdir: chdir)
  fail_with("#{command.join(" ")} failed: #{error.strip}") unless status.success?
  output
end

def git(repository, *arguments)
  run("git", "-C", repository, *arguments)
end

def tarball_sha256_of(repository, commit, prefix)
  digest = Digest::SHA256.new
  status = nil
  Open3.popen2("git", "-C", repository, "archive", "--format=tar.gz", "--prefix=#{prefix}", commit) do |_input, output, waiter|
    output.binmode
    while (chunk = output.read(64 * 1024))
      digest.update(chunk)
    end
    status = waiter.value
  end
  fail_with("git archive #{commit} failed") unless status.success?
  digest.hexdigest
end

# Stops unless *tag* in *repository* is the release *pin* names.
def verify_release(repository, tag, pin)
  tag_object = git(repository, "rev-parse", "--verify", "refs/tags/#{tag}").strip
  fail_with("tag #{tag} is object #{tag_object}, the pin is #{pin.tag_object}") unless tag_object == pin.tag_object
  commit = git(repository, "rev-parse", "--verify", "refs/tags/#{tag}^{commit}").strip
  fail_with("tag #{tag} resolves to #{commit}, the pin is #{pin.commit}") unless commit == pin.commit
  tree = git(repository, "rev-parse", "--verify", "#{commit}^{tree}").strip
  fail_with("commit #{commit} has tree #{tree}, the pin is #{pin.tree}") unless tree == pin.tree
  version = git(repository, "show", "#{commit}:src/beryl/version.cr")[/VERSION = "([^"]+)"/, 1]
  fail_with("src/beryl/version.cr at #{tag} says #{version.inspect}, expected #{tag.delete_prefix("v")}") unless "v#{version}" == tag
  tarball_sha256 = tarball_sha256_of(repository, commit, "beryl-#{version}/")
  unless tarball_sha256 == pin.tarball_sha256
    fail_with("the release tarball of #{commit} has sha256 #{tarball_sha256}, the pin is #{pin.tarball_sha256}")
  end
end

# Writes the copy of *tag* into *destination* with Beryl's own script, run
# from a worktree of the pinned commit, and adds the release to its manifest.
def write_copy(repository, tag, pin, destination, workspace)
  worktree = File.join(workspace, "beryl")
  git(repository, "worktree", "add", "--quiet", "--detach", worktree, pin.commit)
  begin
    run("/usr/bin/ruby", File.join(worktree, "scripts", "vendor_into.rb"),
      "--commit", pin.commit, "--namespace", "Crystal", "--destination", destination, chdir: worktree)
  ensure
    git(repository, "worktree", "remove", "--force", worktree)
  end

  manifest_path = File.join(destination, MANIFEST_NAME)
  manifest = JSON.parse(File.read(manifest_path))
  fail_with("Beryl's script pinned #{manifest["commit"]}, expected #{pin.commit}") unless manifest["commit"] == pin.commit
  release = {
    "source" => manifest.fetch("source"),
    "tag" => tag,
    "tag_object" => pin.tag_object,
    "commit" => pin.commit,
    "tree" => pin.tree,
    "tarball_sha256" => pin.tarball_sha256,
  }
  manifest = release.merge(manifest.reject { |key, _| release.key?(key) }).merge("made_by" => MADE_BY)
  File.write(manifest_path, JSON.pretty_generate(manifest) + "\n")
end

# Every file under *directory*, relative to it, sorted.
def list_of_files_in(directory)
  Dir.glob("**/*", File::FNM_DOTMATCH, base: directory)
    .select { |path| File.file?(File.join(directory, path)) }
    .sort
end

options = {}
OptionParser.new do |parser|
  parser.banner = "usage: /usr/bin/ruby scripts/vendor_beryl.rb --tag TAG [--source BERYL_CLONE] [--check]"
  parser.on("--tag TAG", "the Beryl release to vendor (one of #{PINS.keys.join(", ")})") { |value| options[:tag] = value }
  parser.on("--source DIRECTORY", "a Beryl clone that has the tag, instead of fetching it") { |value| options[:source] = value }
  parser.on("--check", "compare src/crystal/vendor/ with the tag and exit 1 on any difference") { options[:check] = true }
end.parse!

tag = options[:tag] || fail_with("--tag is required: the copy comes from one tagged Beryl release")
pin = PINS[tag] || fail_with("#{tag} has no pin; add its tag object, commit, tree and tarball sha256 to PINS")

Dir.mktmpdir("vendor_beryl") do |workspace|
  repository = options[:source] && File.expand_path(options[:source])
  unless repository
    repository = File.join(workspace, "clone")
    run("git", "init", "--quiet", repository)
    git(repository, "fetch", "--quiet", "--depth", "1", "--no-tags", SOURCE_REPOSITORY, "+refs/tags/#{tag}:refs/tags/#{tag}")
  end
  verify_release(repository, tag, pin)

  staging = File.join(workspace, "copy")
  FileUtils.mkdir_p(staging)
  write_copy(repository, tag, pin, staging, workspace)

  if options[:check]
    expected = list_of_files_in(staging)
    present = list_of_files_in(TARGET)
    list_of_problems = []
    (expected - present).each { |path| list_of_problems << "missing: #{path}" }
    (present - expected).each { |path| list_of_problems << "no pin: #{path}" }
    (expected & present).each do |path|
      next if File.binread(File.join(staging, path)) == File.binread(File.join(TARGET, path))

      list_of_problems << "differs from #{tag}: #{path}"
    end
    unless list_of_problems.empty?
      warn "src/crystal/vendor/ does not match Beryl #{tag} (#{pin.commit}):"
      list_of_problems.each { |problem| warn "  #{problem}" }
      exit 1
    end
    puts "src/crystal/vendor/: #{expected.size} files match Beryl #{tag} (#{pin.commit})"
  else
    FileUtils.rm_rf(TARGET)
    FileUtils.cp_r(staging, TARGET)
    puts "Vendored #{list_of_files_in(TARGET).size} files from Beryl #{tag} (#{pin.commit}) into #{TARGET}"
  end
end
