# frozen_string_literal: true

require 'sourced/ui/components'
require 'sourced/ui/dashboard/components/layout'
require 'sourced/ui/dashboard/components/message_name'
require 'sourced/ui/dashboard/components/reactor_panel'

module Sourced
  module UI
    module Dashboard
      module Components
        # Tabs switching between the Topology section's Map and Flows views.
        class TopologyTabs < Component
          TABS = [['Map', '/topology'], ['Flows', '/flows']].freeze

          # @param current [String] 'Map' or 'Flows'
          def initialize(current:)
            @current = current
          end

          def view_template
            nav(class: 'topology-tabs', aria: { label: 'Topology views' }) do
              TABS.each do |label, path|
                a(href: helpers.url(path), class: 'topology-tabs__tab', aria: { current: ('page' if label == @current) }) { label }
              end
            end
          end
        end

        # The Flows view (/flows). The left list shows commands sent from
        # outside (Boundaries::Reactor#entries), grouped by namespace and
        # reactor. Beside it is the picked message's FlowGraph, with pan and
        # zoom from boundary_map.js. /flows/:message_type works for any
        # command or event, listed or not.
        #
        # Clicking a listed command, or a command/event box in the diagram,
        # makes a Datastar request that patches Main in and pushes the URL.
        # Back/forward refetch the message for that URL. The Reads switch
        # refetches with or without passive read models.
        class FlowsPage < Component
          # A namespace's reactors that take commands from outside.
          Section = Data.define(:label, :key, :reactors)

          # @param boundaries [Sourced::UI::Boundaries]
          # @return [Array<Section>] one per namespace label; namespaces
          #   sharing a label are merged
          def self.sections(boundaries)
            grouped = boundaries.reactors.select { it.entries.any? }.group_by { Boundaries::Grouped.key(it.group_id) }
            labelled = grouped.map { |key, members| [Boundaries::Grouped.label(key, members), key, members] }
            labelled.group_by(&:first).map do |label, list|
              Section.new(label:, key: list.first[1], reactors: list.flat_map(&:last).sort_by(&:label))
            end.sort_by(&:label)
          end

          # The first listed command for +key+, a reactor's group_id or a
          # namespace key (+expenses.*+).
          # @return [String, nil]
          def self.first_entry(boundaries, key)
            sections(boundaries).flat_map(&:reactors).find do |reactor|
              reactor.group_id == key || Boundaries::Grouped.key(reactor.group_id) == key
            end&.entries&.first
          end

          # Tells boundary_map.js new flows were patched in, so it refits them.
          PATCHED = "window.dispatchEvent(new CustomEvent('flows-patched'))"

          # Datastar expression that picks +type+ and loads its flows.
          def self.pick_expression(helpers, type)
            "$message = #{type.to_json}, @get(#{url(helpers, type).to_json})"
          end

          # Datastar expression that opens +group_id+'s ReactorPanel beside the
          # flows without changing the URL (?history=none).
          def self.open_panel(helpers, group_id)
            url = "#{ReactorPanel.url(helpers, group_id)}?history=none"
            "$selected = #{group_id.to_json}; @get(#{url.to_json})"
          end

          # Click handler attributes that load +type+'s flows.
          def self.pick(helpers, type) = { 'on:click__prevent' => pick_expression(helpers, type) }

          # The commands +graph+ starts from, highlighted in the list. Starts
          # that are events (appended by nothing) are excluded.
          # @param graph [FlowGraph, nil]
          # @return [Array<String>]
          def self.initiators(graph)
            return [] unless graph

            commands = graph.nodes.select { it.kind == :command }.map(&:id).to_set
            graph.starts.select { commands.include?(it) }
          end

          def self.url(helpers, type, reads: true)
            helpers.url("/flows/#{Rack::Utils.escape_path(type)}#{'?reads=false' unless reads}")
          end

          # The caption and diagram, patched in by id.
          class Main < Component
            ID = 'flows-main'
            CANVAS_ID = 'flows-canvas'

            # @param boundaries [Sourced::UI::Boundaries]
            # @param graph [FlowGraph, nil] the message's flows, or nil for none picked
            # @param message [String, nil] the message picked
            def initialize(boundaries:, graph:, message:)
              @boundaries = boundaries
              @graph = graph
              @message = message
            end

            def view_template
              div(id: ID, class: 'flows-view__main') do
                render_caption if @graph
                div(id: CANVAS_ID, class: 'topology-full__canvas flows-view__canvas', data: { 'flow-canvas' => true }) do
                  if @graph.nil?
                    p(class: 'muted flows-view__none') { 'Pick a command for its flows: where it comes from, and all that follows from it.' }
                  elsif @graph.empty?
                    p(class: 'muted flows-view__none') { 'Nothing to draw for this message.' }
                  else
                    render Sourced::UI::Components::FlowDiagram.new(
                      @graph, title: "#{@boundaries.name_of(@message)} flows", id: 'message-flow', node_data: method(:node_data)
                    )
                  end
                end
              end
            end

            private

            def render_caption
              reactor = @boundaries.reactor(@graph.group_id)
              kind = @graph.nodes.find { it.id == @message }&.kind || :command
              div(class: 'flows-view__caption') do
                MessageName(type: @message, text: @boundaries.name_of(@message), kind:)
                span(class: 'muted') { " #{kind == :event ? 'appended' : 'handled'} by #{reactor&.label || @graph.group_id}" }
                if reactor&.reactor
                  a(href: helpers.url("/reactors/#{Rack::Utils.escape_path(@graph.group_id)}"), class: 'flows-view__open',
                    data: { 'on:click__prevent' => FlowsPage.open_panel(helpers, @graph.group_id) }) do
                    'open'
                  end
                end
                span(class: 'muted') { ' · cut short' } if @graph.truncated?
              end
            end

            # Command and event boxes drill into their own flows, except the
            # one already showing.
            def node_data(node)
              return {} unless %i[command event].include?(node.kind) && node.id != @message

              FlowsPage.pick(helpers, node.id).merge(
                'on:keydown' => "(evt.key === 'Enter' || evt.key === ' ') && (evt.preventDefault(), #{FlowsPage.pick_expression(helpers, node.id)})"
              )
            end
          end

          # @param boundaries [Sourced::UI::Boundaries]
          # @param graph [FlowGraph, nil] the message's flows, or nil for none picked
          # @param message [String, nil] the message picked
          # @param reads [Boolean] show read models nothing reacts through
          def initialize(boundaries:, graph: nil, message: nil, reads: true)
            @boundaries = boundaries
            @graph = graph
            @message = message
            @reads = reads
          end

          def view_template
            Layout(title: 'Flows · Topology · Sourced') do
              signals = { message: @message.to_s, initiators: self.class.initiators(@graph), projections: @reads, selected: '' }.to_json
              # Back/forward: load the URL's message, or none.
              navigate = "$message = evt.detail.id; @get(evt.detail.url || #{helpers.url('/flows?history=pop').to_json})"
              div(class: 'topology-full flows-view',
                  data: { signals:, 'pan-zoom' => true, 'topology-url' => helpers.url('/flows'),
                          'on:topology-navigate__window' => navigate }) do
                render_toolbar
                div(class: 'topology-full__body') do
                  render_list
                  render Main.new(boundaries: @boundaries, graph: @graph, message: @message)
                  # Filled by the caption's "open" link.
                  render ReactorPanel.empty
                end
              end
            end
          end

          private

          def render_toolbar
            div(class: 'topology-full__bar') do
              render TopologyTabs.new(current: 'Flows')
              span(class: 'muted topology-full__hint') { 'Pick a command for its flows, or a message in them for its own. Drag to pan, scroll to zoom, double-click to fit.' }
              div(class: 'chart-card__tools') do
                label(class: 'switch', title: 'Read models nothing reacts through') do
                  input(type: 'checkbox', role: 'switch', checked: @reads,
                        data: { 'bind:projections' => true,
                                'on:change' => "$message && @get(#{helpers.url('/flows/').to_json} + encodeURIComponent($message) + '?history=replace')" })
                  span(class: 'switch__track', aria: { hidden: 'true' })
                  plain 'Reads'
                end
                ul(class: 'em-key', aria: { label: 'Key' }) do
                  li(class: 'em-key__item em-key__item--command') { 'Command' }
                  li(class: 'em-key__item em-key__item--event') { 'Event' }
                  li(class: 'em-key__item em-key__item--readmodel') { 'Read model' }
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
            sections = self.class.sections(@boundaries)
            nav(class: 'flows-list', aria: { label: 'Commands sent from outside' }) do
              if sections.empty?
                p(class: 'muted flows-list__none') { 'No commands come in from outside the reactors.' }
              end
              sections.each do |section|
                section(class: 'flows-list__namespace', data: { 'flows-anchor' => section.key }) do
                  h2(class: 'flows-list__label') { section.label }
                  section.reactors.each { render_reactor(it) }
                end
              end
            end
          end

          def render_reactor(reactor)
            div(class: 'flows-list__reactor', data: { 'flows-anchor' => reactor.group_id }) do
              h3(class: 'flows-list__reactor-label', title: reactor.group_id) { reactor.label }
              ul(class: 'flows-list__commands') do
                reactor.entries.each do |type|
                  url = self.class.url(helpers, type)
                  li do
                    # Highlighted when the shown flows start from it, even if
                    # a different message was picked.
                    a(href: url, class: ['flows-list__command', ('is-selected' if self.class.initiators(@graph).include?(type))],
                      title: type,
                      data: { 'on:click__prevent' => "$initiators = [#{type.to_json}], #{self.class.pick_expression(helpers, type)}",
                              'class:is-selected' => "$initiators.includes(#{type.to_json})" }) do
                      @boundaries.name_of(type).to_s.split('::').last
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end
end
