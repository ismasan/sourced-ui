# frozen_string_literal: true

require 'sourced/ui/components'
require 'sourced/ui/dashboard/components/layout'
require 'sourced/ui/dashboard/components/message_name'

module Sourced
  module UI
    module Dashboard
      module Components
        # The Topology section's two views, Map (/topology) and Flows (/flows),
        # as tabs at the start of each one's toolbar.
        class TopologyTabs < Component
          TABS = [['Map', '/topology'], ['Flows', '/flows']].freeze

          # @param current [String] the tab showing: 'Map' or 'Flows'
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

        # The Flows view (/flows): down the left, the commands sent into the
        # app from outside (Boundaries::Reactor#entries, those the map's
        # Client boxes send), by namespace and by the reactor handling each;
        # beside them, the flows of the command picked (FlowGraph.for_command),
        # to pan and zoom as the map does (boundary_map.js). Any command's
        # flows can be shown at its URL, /flows/:command_type, listed or not.
        #
        # A click on a listed command fetches its flows (a Datastar request),
        # patching Main in and pushing its URL, as the map's panel does; the
        # back and forward buttons fetch the command their URL is for. The
        # Reads switch asks for them again, read models nothing reacts through
        # left out or not. A command or event's box opens its schema.
        class FlowsPage < Component
          # The commands sent from outside, by namespace: [label, key, [Boundaries::Reactor]].
          Section = Data.define(:label, :key, :reactors)

          # @param boundaries [Sourced::UI::Boundaries]
          # @return [Array<Section>] namespaces with a reactor taking commands
          #   from outside, each by its label (the module its reactors share),
          #   those with one label together
          def self.sections(boundaries)
            grouped = boundaries.reactors.select { it.entries.any? }.group_by { Boundaries::Grouped.key(it.group_id) }
            labelled = grouped.map { |key, members| [Boundaries::Grouped.label(key, members), key, members] }
            labelled.group_by(&:first).map do |label, list|
              Section.new(label:, key: list.first[1], reactors: list.flat_map(&:last).sort_by(&:label))
            end.sort_by(&:label)
          end

          # The command to start on for +key+, a reactor's group_id or a
          # namespace's (+expenses.*+): its first listed one, if any.
          # @return [String, nil]
          def self.first_entry(boundaries, key)
            sections(boundaries).flat_map(&:reactors).find do |reactor|
              reactor.group_id == key || Boundaries::Grouped.key(reactor.group_id) == key
            end&.entries&.first
          end

          # JavaScript telling the page's script a command's flows were
          # patched in, to fit them (boundary_map.js).
          PATCHED = "window.dispatchEvent(new CustomEvent('flows-patched'))"

          # The URL of +type+'s flows.
          def self.url(helpers, type, reads: true)
            helpers.url("/flows/#{Rack::Utils.escape_path(type)}#{'?reads=false' unless reads}")
          end

          # The commands, flows and schemas, patched in by id.
          class Main < Component
            ID = 'flows-main'
            CANVAS_ID = 'flows-canvas'

            # @param boundaries [Sourced::UI::Boundaries]
            # @param graph [FlowGraph, nil] the command's flows, or nil for none picked
            # @param command [String, nil] the command picked
            def initialize(boundaries:, graph:, command:)
              @boundaries = boundaries
              @graph = graph
              @command = command
            end

            def view_template
              div(id: ID, class: 'flows-view__main') do
                render_caption if @graph
                div(id: CANVAS_ID, class: 'topology-full__canvas flows-view__canvas', data: { 'flow-canvas' => true }) do
                  if @graph.nil?
                    p(class: 'muted flows-view__none') { 'Pick a command for its flows: where it comes from, and all that follows from it.' }
                  elsif @graph.empty?
                    p(class: 'muted flows-view__none') { 'Nothing to draw for this command.' }
                  else
                    render Sourced::UI::Components::FlowDiagram.new(
                      @graph, title: "#{@boundaries.name_of(@command)} flows", id: 'command-flow', node_data: method(:node_data)
                    )
                  end
                end
              end
            end

            private

            def render_caption
              reactor = @boundaries.reactor(@graph.group_id)
              div(class: 'flows-view__caption') do
                MessageName(type: @command, text: @boundaries.name_of(@command), kind: :command)
                span(class: 'muted') { " handled by #{reactor&.label || @graph.group_id}" }
                if reactor&.reactor
                  a(href: helpers.url("/reactors/#{Rack::Utils.escape_path(@graph.group_id)}"), class: 'flows-view__open') do
                    'Open page →'
                  end
                end
                span(class: 'muted') { ' · cut short' } if @graph.truncated?
              end
            end

            def node_data(node) = %i[command event].include?(node.kind) ? MessageName.opener(helpers, node.id) : {}
          end

          # @param boundaries [Sourced::UI::Boundaries]
          # @param graph [FlowGraph, nil] the command's flows, or nil for none picked
          # @param command [String, nil] the command picked
          # @param reads [Boolean] read models nothing reacts through shown
          def initialize(boundaries:, graph: nil, command: nil, reads: true)
            @boundaries = boundaries
            @graph = graph
            @command = command
            @reads = reads
          end

          def view_template
            Layout(title: 'Flows · Topology · Sourced') do
              signals = { command: @command.to_s, projections: @reads }.to_json
              # The back and forward buttons: the command their URL is for, or none.
              navigate = "$command = evt.detail.id; @get(evt.detail.url || #{helpers.url('/flows?history=pop').to_json})"
              div(class: 'topology-full flows-view',
                  data: { signals:, 'pan-zoom' => true, 'topology-url' => helpers.url('/flows'),
                          'on:topology-navigate__window' => navigate }) do
                render_toolbar
                div(class: 'topology-full__body') do
                  render_list
                  render Main.new(boundaries: @boundaries, graph: @graph, command: @command)
                end
              end
            end
          end

          private

          def render_toolbar
            div(class: 'topology-full__bar') do
              render TopologyTabs.new(current: 'Flows')
              span(class: 'muted topology-full__hint') { 'Pick a command for its flows. Drag to pan, scroll to zoom, double-click to fit.' }
              div(class: 'chart-card__tools') do
                label(class: 'switch', title: 'Read models nothing reacts through') do
                  input(type: 'checkbox', role: 'switch', checked: @reads,
                        data: { 'bind:projections' => true,
                                'on:change' => "$command && @get(#{helpers.url('/flows/').to_json} + encodeURIComponent($command) + '?history=replace')" })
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
                    a(href: url, class: ['flows-list__command', ('is-selected' if type == @command)],
                      title: type,
                      data: { 'on:click__prevent' => "$command = #{type.to_json}; @get(#{url.to_json})",
                              'class:is-selected' => "$command == #{type.to_json}" }) do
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
