require "http/client"
require "http/web_socket"
require "json"

# The first page of a headless Chrome started with `--remote-debugging-port`,
# driven over the Chrome DevTools protocol: enough to open a URL and read text
# from it. The wasm32 boundary spec uses it to read what a probe module printed
# in the browser.
class DevtoolsPage
  class Error < Exception
  end

  # One entry of Chrome's `/json/list`.
  struct Target
    include JSON::Serializable

    getter type : String = ""

    @[JSON::Field(key: "webSocketDebuggerUrl")]
    getter web_socket_debugger_url : String = ""
  end

  # The reply to a `Runtime.evaluate` command, or an event (which has no id).
  struct Reply
    include JSON::Serializable

    getter id : Int32? = nil
    getter result : Evaluation? = nil
  end

  struct Evaluation
    include JSON::Serializable

    getter result : RemoteObject? = nil
  end

  struct RemoteObject
    include JSON::Serializable

    # The page's answer to FINISHED_TEXT_EXPRESSION: its text, or null.
    getter value : String? = nil
  end

  # A command sent to the page.
  struct Command
    include JSON::Serializable

    getter id : Int32
    getter method : String
    getter params : Hash(String, String | Bool)

    def initialize(@id : Int32, @method : String, @params : Hash(String, String | Bool))
    end
  end

  # The JavaScript that gives the runner's text once it is finished, else null.
  FINISHED_TEXT_EXPRESSION = "(() => { const element = document.getElementById('observations'); " \
                             "return element && element.dataset.finished ? element.textContent : null })()"

  def initialize(@debugging_port : Int32, @limit : Time::Span = 90.seconds)
    @next_command_id = 0
  end

  # Opens *url* and returns the text of `<pre id="observations">` once the
  # page sets its `data-finished`, or raises `Error` after the time limit.
  def text_of_finished_runner(url : String) : String
    deadline = Time.instant + @limit
    socket = HTTP::WebSocket.new(URI.parse(page_socket_url(deadline)))
    list_of_replies = Channel(String).new(64)
    socket.on_message { |message| list_of_replies.send(message) }
    spawn { socket.run }
    begin
      send_command(socket, list_of_replies, "Page.navigate", {"url" => url} of String => String | Bool, deadline)
      loop do
        reply = send_command(socket, list_of_replies, "Runtime.evaluate",
          {"expression" => FINISHED_TEXT_EXPRESSION, "returnByValue" => true} of String => String | Bool, deadline)
        if evaluation = reply.result
          if remote_object = evaluation.result
            if text = remote_object.value
              return text
            end
          end
        end
        raise Error.new("#{url} did not finish within #{@limit.total_seconds.to_i} seconds") if Time.instant > deadline
        sleep 250.milliseconds
      end
    ensure
      socket.close
    end
  end

  # The DevTools socket of Chrome's first page, once Chrome answers.
  private def page_socket_url(deadline : Time::Instant) : String
    loop do
      begin
        client = HTTP::Client.new("127.0.0.1", @debugging_port)
        client.connect_timeout = 2.seconds
        client.read_timeout = 5.seconds
        list_of_targets = Array(Target).from_json(client.get("/json/list").body)
        client.close
        if page = list_of_targets.find { |target| target.type == "page" }
          return page.web_socket_debugger_url
        end
      rescue IO::Error | Socket::Error
      end
      raise Error.new("Chrome did not open its DevTools port #{@debugging_port}") if Time.instant > deadline
      sleep 200.milliseconds
    end
  end

  # Sends one command and returns its reply, skipping the events in between.
  private def send_command(socket : HTTP::WebSocket, list_of_replies : Channel(String), method : String,
                           params : Hash(String, String | Bool), deadline : Time::Instant) : Reply
    @next_command_id += 1
    command_id = @next_command_id
    socket.send(Command.new(command_id, method, params).to_json)
    loop do
      select
      when message = list_of_replies.receive
        reply = Reply.from_json(message)
        return reply if reply.id == command_id
      when timeout(deadline - Time.instant)
        raise Error.new("Chrome did not answer #{method}")
      end
    end
  end
end
