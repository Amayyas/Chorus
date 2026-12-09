# frozen_string_literal: true

require_relative "../errors"

module Chorus
  class Client
    # Runs one `Client#chat` request until the turn is over. The first
    # response may not be the last:
    # - a server-side tool paused the turn (stop_reason "pause_turn"): it is
    #   resumed, at most MAX_RESUMES times (ADR 0007);
    # - the model called client tools (stop_reason "tool_use") and a tool
    #   handler was given: their results are sent back, at most
    #   MAX_TOOL_ROUNDS times (ADR 0012).
    #
    # Each continuation sends the last response back as an assistant turn,
    # plus the last container id received, as the API requires. The content
    # goes back unchanged, unless a refusal fallback happened partway through
    # the response: see #echoed. One Completion per request; not shared
    # across threads.
    class Completion
      # Blocks a response may not send back from before its last `fallback`
      # block, the point where another model took over (ADR 0018). A
      # `server_tool_use` block is dropped there too, unless its result came
      # back with it.
      DROPPED_BEFORE_FALLBACK = %i[thinking redacted_thinking tool_use].freeze

      # @return [Array<BetaMessage>] every response received so far, oldest
      #   first, even if `run` then raised
      attr_reader :responses

      # @param params [Hash] the request's parameters, as the SDK takes them
      # @param tool_handler [#call, nil] see Client#chat
      # @param create_message [#call] sends params, returns the response
      def initialize(params, tool_handler:, create_message:)
        @params = params
        @tool_handler = tool_handler
        @create_message = create_message
        @rounds = Hash.new(0)
        @responses = []
      end

      # @return [Array(BetaMessage, String)] the last response, and the text
      #   of every response in the chain, joined in order
      # @raise [Chorus::TruncatedResponseError] if the model is still
      #   calling tools after MAX_TOOL_ROUNDS rounds
      def run
        message = request(@params)
        text = extract_text(message)
        while (params = continuation(message, text))
          @params = params
          message = request(params)
          text += extract_text(message)
        end
        [message, text]
      end

      private

      def request(params)
        @create_message.call(params).tap { |message| @responses << message }
      end

      # @return [Hash, nil] the params that continue the turn, or nil if it
      #   is over (Client#check_stop_reason then decides whether it finished)
      def continuation(message, text)
        case message.stop_reason
        when :pause_turn then resumption(message)
        when :tool_use then tool_results(message, text) if @tool_handler
        end
      end

      def resumption(message)
        return if @rounds[:pause_turn] == MAX_RESUMES

        @rounds[:pause_turn] += 1
        continued(message)
      end

      def tool_results(message, text)
        if @rounds[:tool_use] == MAX_TOOL_ROUNDS
          raise TruncatedResponseError.new(stop_reason: "tool_use", partial_text: text)
        end

        @rounds[:tool_use] += 1
        calls = echoed(message.content).select { |block| block.type == :tool_use }
        results = calls.map { |call| tool_result(call) }
        params = continued(message)
        params.merge(messages: [*params[:messages], { role: "user", content: results }])
      end

      def tool_result(call)
        { type: "tool_result", tool_use_id: call.id, content: @tool_handler.call(call.name, call.input) }
      rescue ToolError => e
        { type: "tool_result", tool_use_id: call.id, content: e.message, is_error: true }
      end

      # A response may come without a container; the last id received stays.
      def continued(message)
        params = @params.merge(messages: [*@params[:messages], { role: "assistant", content: echoed(message.content) }])
        params[:container] = message.container.id if message.container
        params
      end

      # The content to send back. After a fallback partway through a
      # streamed response, the declined model's thinking and unfinished tool
      # calls can't be sent back; the `fallback` block itself stays where it
      # was, since the API checks the blocks around it by its position.
      def echoed(content)
        boundary = content.rindex { |block| block.type == :fallback }
        return content unless boundary

        results = content.filter_map { |block| block.tool_use_id if block.respond_to?(:tool_use_id) }
        content.reject.with_index { |block, index| index < boundary && dropped?(block, results) }
      end

      def dropped?(block, results)
        DROPPED_BEFORE_FALLBACK.include?(block.type) ||
          (block.type == :server_tool_use && !results.include?(block.id))
      end

      # Joins every `text` block of the response, in order, with no
      # separator.
      #
      # A response can hold several text blocks: with citations enabled the
      # answer is split at each cited span ("According to the document, " /
      # "the grass is green" / " and " / ...), and server tools interleave
      # text with tool-result blocks. The blocks carry their own whitespace,
      # so plain concatenation is the documented way to rebuild the answer —
      # taking only the first block would silently truncate it (#8). Non-text
      # blocks (thinking, fallback markers, tool use/results) are skipped.
      # After a fallback partway through a stream, the declined model's text
      # stays: the fallback model continued from it (ADR 0018).
      def extract_text(message)
        message.content.select { |block| block.type == :text }.sum("", &:text)
      end
    end
  end
end
