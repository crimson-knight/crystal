require "../spec_helper"

# Digest, HMAC in OAuth and OAuth2, UUID, bcrypt and Random::Secure run on
# Crystal code (Beryl's hashes), so a program that requires them defines no
# `OpenSSL` and binds no `LibCrypto`. It is its own program, since the answer
# depends on what the whole program requires.
describe "Digest without OpenSSL" do
  it "leaves OpenSSL out of a program that requires digest, oauth, oauth2, uuid, bcrypt and random/secure", tags: %w[slow compile] do
    with_tempfile("digest_without_openssl.cr") do |source_file|
      File.write(source_file, <<-CRYSTAL)
        require "digest"
        require "oauth"
        require "oauth2"
        require "uuid"
        require "crypto/bcrypt"
        require "random/secure"
        print({{ @top_level.has_constant?("OpenSSL") }}, " ", {{ @top_level.has_constant?("LibCrypto") }}, " ")
        print Digest::SHA384.hexdigest("abc")[0, 8], " ", UUID.v5_dns("example.com")
        CRYSTAL
      compile_file(source_file, bin_name: "digest_without_openssl") do |executable_file|
        output = IO::Memory.new
        status = Process.run(executable_file, output: output)
        status.success?.should be_true
        output.to_s.should eq "false false cb00753f cfbff0d1-9375-5685-968c-48ce8b15ae17"
      end
    end
  end
end
