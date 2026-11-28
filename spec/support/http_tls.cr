require "openssl"
require "http/client"
require "http/server/tls"
require "./ssl"

# An OpenSSL server context and an `HTTP::Client` context that skips
# verification. The client context is Beryl's by default and OpenSSL's in a
# `-Duse_openssl` build. The specs that need an OpenSSL server on purpose
# (one held to TLS 1.2, `bind_tls` with an `OpenSSL::SSL::Context::Server`)
# use this pair.
def http_tls_context_pair : {OpenSSL::SSL::Context::Server, HTTP::Client::TLSClientContext}
  server_context, _ = ssl_context_pair
  {server_context, insecure_http_client_context}
end

# A server context of the type `HTTP::Server#bind_tls` and `tls://` URIs
# take in this build (Beryl's by default, OpenSSL's in a `-Duse_openssl`
# build), and an `HTTP::Client` context that skips verification, so the
# server specs run on whichever backend the build selects.
def http_server_tls_context_pair : {HTTP::Server::TLSServerContext, HTTP::Client::TLSClientContext}
  {http_server_tls_context, insecure_http_client_context}
end

private def http_server_tls_context : HTTP::Server::TLSServerContext
  {% if flag?(:use_openssl) %}
    ssl_context_pair[0]
  {% else %}
    context = HTTP::Server::TLSServerContext.new
    context.certificate_chain = datapath("openssl", "openssl.crt")
    context.private_key = datapath("openssl", "openssl.key")
    context
  {% end %}
end

# Wraps *tcp_server* in the TLS server of this build, for `HTTP::Server#bind`.
def http_tls_server(tcp_server : TCPServer, context : HTTP::Server::TLSServerContext) : Socket::Server
  {% if flag?(:use_openssl) %}
    OpenSSL::SSL::Server.new(tcp_server, context)
  {% else %}
    Crystal::Beryl::TLS::Server.new(tcp_server, context)
  {% end %}
end

private def insecure_http_client_context : HTTP::Client::TLSClientContext
  {% if flag?(:use_openssl) %}
    context = HTTP::Client::TLSClientContext.new
    context.verify_mode = OpenSSL::SSL::VerifyMode::NONE
    context
  {% else %}
    HTTP::Client::TLSClientContext.insecure
  {% end %}
end
