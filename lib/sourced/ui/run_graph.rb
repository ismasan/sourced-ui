# frozen_string_literal: true

require 'set'
require 'sourced/ui/flow_graph'

module Sourced
  module UI
    # One run, a correlation's messages, as the graph they make: built from
    # the messages alone, by their causation, not from the topology (which
    # may have changed since they were appended). Each message is a step,
    # under the message that caused it (one whose cause isn't in the run
    # starts it); what an event caused, a reaction did, so a reaction step
    # stands between them, one for each reactor that dispatched (by the
    # caused messages' +producer+ metadata).
    #
    # The steps are a tree (+roots+, each Step's +children+), for listing;
    # and, as FlowGraph's nodes and edges, a graph Components::FlowDiagram
    # draws, each message its own box, however many of its type there are.
    class RunGraph
      # A message (+message+ set) or a reaction (+message+ nil, +group_id+
      # the reactor's).
      Step = Data.define(:id, :message, :group_id, :children) do
        def reaction? = message.nil?
      end

      attr_reader :roots, :nodes, :edges, :starts

      # @param messages [Array<#id, #type, #causation_id, #metadata, #created_at>]
      #   a correlation's, in order
      # @param name [#call] a message type => its class name, if it has one
      # @param label [#call] a reactor's group_id => its label, if it has one
      # @param start [Time, nil] when the run started, for offsets (the first message's, if nil)
      def initialize(messages, name: ->(_) {}, label: ->(_) {}, start: nil)
        @name = name
        @label = label
        @start = start || messages.first&.created_at
        by_id = messages.to_h { [it.id, it] }
        caused = Hash.new { |h, k| h[k] = [] }
        top = []
        messages.each do |m|
          cause = by_id[m.causation_id] if m.causation_id && m.causation_id != m.id
          cause ? caused[cause.id] << m : top << m
        end
        @placed = Set.new
        @roots = top.map { step(it, caused, nil) }
        # Messages in a causation loop are reached from no root: the first of
        # each loop starts one.
        while (missed = messages.find { !@placed.include?(it.id) })
          @roots << step(missed, caused, nil)
        end
        @nodes = []
        @edges = []
        @roots.each { add(it, nil) }
        @starts = @roots.map(&:id)
      end

      # FlowGraph's, for FlowDiagram.
      def group_id = 'run'
      def focus = []
      def empty? = @nodes.empty?
      def truncated? = false
      def triggers(_id) = nil

      # The id of a reaction's step: +group_id+'s, to the event +event_id+.
      def self.reaction_id(event_id, group_id) = "reaction:#{event_id}:#{group_id}"

      def self.command?(message) = message.is_a?(Sourced::Command)

      # How long after the run started it came: +0ms, +1.2s, +3m 4s, +2h 5m.
      # Rounded before splitting into units; never negative (clocks can disagree).
      # @return [String, nil]
      def offset(message)
        return unless @start && message.created_at

        ms = [((message.created_at - @start) * 1000).round, 0].max
        tenths = (ms / 100.0).round
        secs = (ms / 1000.0).round
        mins = (ms / 60_000.0).round
        if ms < 1000 then "+#{ms}ms"
        elsif tenths < 600 then "+#{tenths / 10.0}s"
        elsif secs < 3600 then "+#{secs / 60}m #{secs % 60}s"
        else "+#{mins / 60}h #{mins % 60}m"
        end
      end

      private

      # +message+'s step, and those under it: a command's messages directly
      # (its handler appended them); an event's under a reaction, by reactor.
      # Each message once, however its causation loops. What an event caused
      # with no producer (appended by hand, not by a reaction) hangs off it directly.
      def step(message, caused, group_id)
        @placed << message.id
        group_id = handler(message) || group_id
        children = caused[message.id].reject { @placed.include?(it.id) }
        children.each { @placed << it.id }
        under =
          if self.class.command?(message)
            children.map { step(it, caused, group_id) }
          else
            direct, dispatched = children.partition { producer(it).nil? }
            direct.map { step(it, caused, group_id) } +
              dispatched.group_by { producer(it) }.map do |producer, list|
                Step.new(id: self.class.reaction_id(message.id, producer), message: nil, group_id: producer,
                         children: list.map { step(it, caused, producer) })
              end
          end
        Step.new(id: message.id, message:, group_id:, children: under)
      end

      def add(step, parent)
        @nodes << node(step)
        @edges << FlowGraph::Edge.new(from: parent.id, to: step.id) if parent
        step.children.each { add(it, step) }
      end

      def node(step)
        group_label = (@label.(step.group_id) if step.group_id) || step.group_id.to_s
        if step.reaction?
          FlowGraph::Node.new(id: step.id, kind: :automation, name: group_label.empty? ? 'reaction' : group_label,
                              group_id: step.group_id, group_label:, own: true, schema: nil, tags: [], transition: nil)
        else
          m = step.message
          FlowGraph::Node.new(id: step.id, kind: self.class.command?(m) ? :command : :event, name: @name.(m.type) || m.type,
                              group_id: step.group_id, group_label:, own: true, schema: nil, tags: [offset(m)].compact,
                              transition: nil)
        end
      end

      # The reactor that handled a command, as Sourced records it.
      def handler(message) = Array((message.metadata || {})[:handled_by]).first&.to_s

      def producer(message) = (message.metadata || {})[:producer]&.to_s

    end
  end
end
