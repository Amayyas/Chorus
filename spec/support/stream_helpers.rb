# frozen_string_literal: true

require "json"

# Builds the server-sent events the Messages API streams for a response, so
# specs can stub `Chorus::Client`'s requests (it always streams, ADR 0018)
# from a whole message, written as the non-streaming API would return it.
module StreamHelpers
  # @param message [Hash] a complete message: `content`, `stop_reason`,
  #   `usage`, and optionally `stop_details` and `container`
  # @param error [Hash, nil] an `error` object to send after the content, in
  #   place of the end of the message
  # @param start_usage [Hash, nil] the usage `message_start` reports, as the
  #   API's does, before any output; by default the message's own
  # @return [Hash] a WebMock response
  def stream_response(message, error: nil, start_usage: nil)
    start = start_usage ? message.merge(usage: start_usage) : message
    { status: 200, headers: { "content-type" => "text/event-stream" }, body: sse_body(message, start, error) }
  end

  private

  def sse_body(message, start, error)
    events = [["message_start", { type: "message_start", message: message_start(start) }]]
    message.fetch(:content).each_with_index { |block, index| events.concat(block_events(block, index)) }
    events.concat(error ? [["error", { type: "error", error: error }]] : message_end(message))
    events.map { |name, data| "event: #{name}\ndata: #{JSON.generate(data)}\n\n" }.join
  end

  def message_start(message)
    message.except(:container).merge(content: [], stop_reason: nil, stop_sequence: nil, stop_details: nil)
  end

  def message_end(message)
    delta = message.slice(:stop_reason, :stop_sequence, :stop_details, :container)
    [["message_delta", { type: "message_delta", delta: delta, usage: message.fetch(:usage) }],
     ["message_stop", { type: "message_stop" }]]
  end

  # A text block streams its citations, then its text in two halves; a tool
  # call, its input as JSON; any other block arrives whole in
  # content_block_start.
  def block_events(block, index)
    start, deltas = split_block(block)
    [["content_block_start", { type: "content_block_start", index: index, content_block: start }],
     *deltas.map { |delta| ["content_block_delta", { type: "content_block_delta", index: index, delta: delta }] },
     ["content_block_stop", { type: "content_block_stop", index: index }]]
  end

  def split_block(block)
    case block[:type]
    when "text" then split_text(block)
    when "tool_use", "server_tool_use"
      [block.merge(input: {}), [{ type: "input_json_delta", partial_json: JSON.generate(block[:input]) }]]
    else
      [block, []]
    end
  end

  def split_text(block)
    text = block[:text]
    halves = [text[0, text.size / 2], text[(text.size / 2)..]].reject(&:empty?)
    citations = block.fetch(:citations, []).map { |citation| { type: "citations_delta", citation: citation } }
    [block.merge(text: "").except(:citations), citations + halves.map { |half| { type: "text_delta", text: half } }]
  end
end
