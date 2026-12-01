# frozen_string_literal: true

require 'json'
require 'sourced/ui/components'
require 'sourced/ui/run_graph'
require 'sourced/ui/dashboard/components/layout'

module Sourced
  module UI
    module Dashboard
      module Components
        # One run (GET /runs/:message_id): a correlation's messages, built
        # from the messages alone (RunGraph: by causation, the topology not
        # consulted). Down the left, as a tree: what an event caused under
        # the reaction that did it, a chain at one level and each branch
        # nested where it forks. Beside it, the same as a diagram, a box for each message. Under
        # that, the data of the message picked.
        #
        # Hovering a step in the list lights its box (and shows a message's
        # data); clicking one picks it, as clicking its box does. Signals:
        # +picked+, the message picked, and +pickedNode+, the step; +hovered+
        # and +hoveredNode+, those hovered, if any.
        class RunPage < Component
          # Messages listed, drawn and their data rendered, at most.
          MAX_MESSAGES = 300

          # @param boundaries [Sourced::UI::Boundaries] for messages' and reactors' names
          # @param messages [Array<Sourced::Message>] the correlation's, in order
          # @param picked [String] the message to start with picked
          def initialize(boundaries:, messages:, picked:)
            @boundaries = boundaries
            @all = messages
            # Past MAX_MESSAGES, a window of them around the one picked.
            at = messages.index { it.id == picked } || 0
            @from = (at - MAX_MESSAGES / 2).clamp(0, [messages.size - MAX_MESSAGES, 0].max)
            @messages = messages[@from, MAX_MESSAGES]
            @start = messages.first&.created_at
            @graph = RunGraph.new(@messages, name: ->(type) { boundaries.name_of(type) },
                                             label: ->(group_id) { boundaries.reactor(group_id)&.label }, start: @start)
            @picked = @messages.find { it.id == picked } || @messages.first
          end

          def view_template
            Layout(title: "Run · #{name(@messages.first.type)} · Sourced") do
              signals = { picked: @picked.id, pickedNode: @picked.id, hovered: '', hoveredNode: '' }.to_json
              div(class: 'topology-full run-view', data: { signals:, 'pan-zoom' => true, picked: @picked.id }) do
                render_toolbar
                div(class: 'topology-full__body') do
                  render_list
                  div(class: 'run-view__main') do
                    div(class: 'topology-full__canvas run-view__canvas') do
                      render Sourced::UI::Components::FlowDiagram.new(
                        @graph, title: 'This run', id: 'run-flow', branches: false, node_data: method(:node_data)
                      )
                    end
                    render_data
                  end
                end
              end
            end
          end

          private

          def name(type) = @boundaries.name_of(type) || type

          def render_toolbar
            div(class: 'topology-full__bar') do
              h1(class: 'run-view__title') { 'Run' }
              span(class: 'muted topology-full__hint') do
                plain "#{@all.size} message#{'s' unless @all.size == 1}"
                plain " · started #{@start.strftime('%Y-%m-%d %H:%M:%S')}" if @start
                plain " · correlation #{@messages.first.correlation_id}" if @messages.first.respond_to?(:correlation_id)
              end
              div(class: 'chart-card__tools') do
                ul(class: 'em-key', aria: { label: 'Key' }) do
                  li(class: 'em-key__item em-key__item--command') { 'Command' }
                  li(class: 'em-key__item em-key__item--event') { 'Event' }
                  li(class: 'em-key__item em-key__item--automation') { 'Reaction' }
                end
                div(class: 'zoom-controls', role: 'group', aria: { label: 'Zoom' }) do
                  button(type: 'button', data: { zoom: 'out' }, title: 'Zoom out (-)', aria: { label: 'Zoom out' }) { '−' }
                  button(type: 'button', data: { zoom: 'fit' }, title: 'Fit (0)') { 'Fit' }
                  button(type: 'button', data: { zoom: 'in' }, title: 'Zoom in (+)', aria: { label: 'Zoom in' }) { '+' }
                end
              end
            end
          end

          def render_list
            nav(class: 'flows-list run-list', aria: { label: 'Messages in this run' }) do
              ul(class: 'run-list__tree', data: { 'on:mouseleave' => "$hovered = ''; $hoveredNode = ''" }) do
                @graph.roots.each { render_step(it) }
              end
              if @all.size > @messages.size
                p(class: 'muted run-list__cut') { "Messages #{@from + 1}–#{@from + @messages.size} of #{@all.size}." }
              end
            end
          end

          # +step+, and what follows from it: a chain (each step caused only
          # the next) stays at one level, as deep as it goes; where a step
          # branches, each branch is nested under it, a chain of its own.
          def render_step(step)
            branches = step.children.size > 1
            li do
              step.reaction? ? render_reaction(step) : render_message(step.message)
              if branches
                ul(class: 'run-list__branches') do
                  step.children.each { |child| li(class: 'run-list__branch') { ul { render_step(child) } } }
                end
              end
            end
            render_step(step.children.first) if step.children.size == 1
          end

          def render_message(message)
            id = message.id.to_json
            kind = RunGraph.command?(message) ? 'command' : 'event'
            a(href: "#message-#{message.id}", title: message.type,
              class: ['run-list__message', "run-list__message--#{kind}", ('is-picked' if message.id == @picked.id)],
              data: { 'step-row' => message.id, 'on:mouseenter' => "$hovered = #{id}; $hoveredNode = #{id}",
                      'on:click__prevent' => "$picked = #{id}; $pickedNode = #{id}",
                      'class:is-picked' => "$pickedNode === #{id}",
                      'class:is-hovered' => "$hoveredNode === #{id}" }) do
              span(class: 'run-list__name') { name(message.type).to_s.split('::').last }
              span(class: 'run-list__time') { @graph.offset(message).to_s }
            end
          end

          def render_reaction(step)
            id = step.id.to_json
            label = (@boundaries.reactor(step.group_id)&.label if step.group_id) || step.group_id
            span(class: 'run-list__reaction', title: ("reaction · #{label}" if label),
                 data: { 'step-row' => step.id, 'on:mouseenter' => "$hovered = ''; $hoveredNode = #{id}",
                         'on:click' => "$pickedNode = #{id}",
                         'class:is-picked' => "$pickedNode === #{id}",
                         'class:is-hovered' => "$hoveredNode === #{id}" }) do
              span(class: 'run-list__name') { label ? "reaction · #{label.split('::').last}" : 'reaction' }
            end
          end

          # A box lights while its step is hovered in the list, or picked;
          # clicking it picks it (a message's, the message), its step in the
          # list scrolled into view.
          def node_data(node)
            id = node.id.to_json
            pick = node.kind == :automation ? "$pickedNode = #{id}" : "$picked = #{id}; $pickedNode = #{id}"
            pick += "; document.querySelector(#{"[data-step-row=#{id}]".to_json})?.scrollIntoView({ block: 'nearest' })"
            # is-lit shows a box hovered (else picked); is-picked, picked only,
            # pans it into view (boundary_map.js).
            { 'step' => node.id,
              'class:is-lit' => "($hoveredNode || $pickedNode) === #{id}",
              'class:is-picked' => "$pickedNode === #{id}",
              'on:click' => pick,
              'on:keydown' => "(evt.key === 'Enter' || evt.key === ' ') && (evt.preventDefault(), #{pick})" }
          end

          # Each message's data, the one hovered (else picked) showing.
          def render_data
            section(class: 'run-view__data', aria: { label: 'The message picked' }) do
              @messages.each do |message|
                div(id: "message-#{message.id}", class: 'run-data', style: ('display: none' unless message.id == @picked.id),
                    data: { show: "($hovered || $picked) === #{message.id.to_json}" }) do
                  render_message_data(message)
                end
              end
            end
          end

          def render_message_data(message)
            div(class: 'run-data__head') do
              kind = RunGraph.command?(message) ? 'command' : 'event'
              strong(class: "run-data__type run-data__type--#{kind}") { name(message.type) }
              span(class: 'muted') do
                plain " #{message.type}"
                plain " · #{message.created_at.strftime('%Y-%m-%d %H:%M:%S.%L')}" if message.created_at
              end
              if message.respond_to?(:position) && message.position
                plain ' · '
                a(href: helpers.url("/log/#{message.position}")) { "##{message.position}" }
              end
            end
            payload = message.payload.respond_to?(:to_h) ? message.payload.to_h : {}
            if payload.empty?
              p(class: 'muted run-data__empty') { 'No payload.' }
            else
              dl(class: 'run-data__payload') do
                payload.each do |key, value|
                  dt { key.to_s }
                  dd do
                    scalar = value.nil? || value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false
                    scalar ? plain(value.nil? ? 'null' : value.to_s) : pre { JSON.pretty_generate(value) }
                  end
                end
              end
            end
            meta = { 'id' => message.id, 'caused by' => (message.causation_id unless message.causation_id == message.id) }
            meta.merge!((message.metadata || {}).transform_keys(&:to_s).transform_values { it.is_a?(String) ? it : it.to_json })
            dl(class: 'run-data__meta') do
              meta.compact.each do |key, value|
                dt { key }
                dd { value.to_s }
              end
            end
          end
        end
      end
    end
  end
end
