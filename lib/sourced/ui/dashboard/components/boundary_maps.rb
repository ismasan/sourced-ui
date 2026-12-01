# frozen_string_literal: true

require 'json'
require 'sourced/ui/components'
require 'sourced/ui/dashboard/components/reactor_panel'
require 'sourced/ui/dashboard/components/flows_page'

module Sourced
  module UI
    module Dashboard
      module Components
        # The full-page boundaries map (TopologyPage) and its toolbar. The map
        # pans and zooms via boundary_map.js; clicking a reactor's box opens
        # its ReactorPanel.
        #
        # Namespaces with two or more reactors are drawn collapsed (one box)
        # or expanded (reactors in a frame). Clicking a collapsed box expands
        # it; the frame's button collapses it. Every change, including the
        # switches, re-requests the map from GET /topology with the
        # +collapsed+, +projections+ and +clients+ signals. The response lands
        # in a hidden element (Diagram::NEXT_ID) and the script swaps it in,
        # animating the boxes from their old positions.
        class BoundaryMaps < Component
          # Pan/zoom and map swapping. Installed with +component BoundaryMaps+,
          # so it's linked on every page and must act only on [data-pan-zoom].
          javascript 'topology/boundary_map.js', path: 'boundary_map.js'

          # The map for the given state, rendered in the canvas or, when
          # +staged+, into the hidden element the script swaps in from.
          class Diagram < Component
            ID = 'topology-map'
            NEXT_ID = 'topology-map-next'

            # @param boundaries [Sourced::UI::Boundaries]
            # @param collapsed [Array<String>] namespace keys (+expenses.*+)
            # @param projections [Boolean] show reads
            # @param clients [Boolean] show client boxes
            # @param staged [Boolean] render into the hidden element
            # @param anchor [String, nil] box or frame that was clicked; the
            #   script keeps it fixed on screen
            # @param seed [Hash{String => Array}] current box centres, from
            #   the script's topologyPositions
            def initialize(boundaries:, collapsed:, projections:, clients: true, staged: false, anchor: nil, seed: {})
              @boundaries = boundaries
              @clients = clients
              @seed = seed
              # Only collapse namespaces with a reactor on the map, or
              # expanding one would show nothing.
              shown = Sourced::UI::Components::BoundaryMap.shown(boundaries, projections)
              @collapsed = (collapsed & boundaries.namespaces.keys).select do |key|
                boundaries.namespaces.fetch(key).any? { shown.include?(it.group_id) }
              end
              @projections = projections
              @staged = staged
              @anchor = anchor
            end

            def view_template
              attrs = @staged ? { id: NEXT_ID, hidden: true, data: { anchor: @anchor.to_s } } : { id: ID, class: 'topology-full__canvas' }
              div(**attrs) do
                map = Sourced::UI::Components::BoundaryMap.new(
                  @boundaries.view(collapsed: @collapsed), href:, projections: @projections, title: 'Reactor boundaries',
                  node_data: method(:node_data), frames:, frame_data: method(:collapse_data), seed: @seed, clients: @clients,
                  client_href: ->(group_id) { helpers.url("/flows?reactor=#{Rack::Utils.escape(group_id)}") }
                )
                if map.empty?
                  p(class: 'muted topology__none') { 'Every reactor here is a read model: switch reads on to see them.' }
                else
                  render map
                end
              end
            end

            # Datastar expression that re-requests the map for the current
            # signals. Positions are sent as a JSON string because signal keys
            # containing dots would nest.
            def self.refresh(helpers, anchor = nil)
              "$positions = JSON.stringify(window.topologyPositions?.() ?? {}); " \
                "$anchor = #{anchor.to_s.to_json}; @get(#{helpers.url('/topology').to_json})"
            end

            private

            def frames
              (@boundaries.namespaces.keys - @collapsed).to_h do |key|
                members = @boundaries.namespaces.fetch(key)
                [key, { label: Sourced::UI::Boundaries::Grouped.label(key, members), members: members.map(&:group_id) }]
              end
            end

            # Clicking a reactor opens its panel and highlights it. Clicking a
            # collapsed namespace expands it; it's highlighted while one of
            # its reactors is selected.
            def node_data(reactor)
              id = reactor.group_id
              if Sourced::UI::Boundaries::Group === reactor
                rest = "$collapsed.filter(key => key !== #{id.to_json})"
                return {
                  'on:click__prevent' => "$collapsed = #{rest}; #{self.class.refresh(helpers, id)}",
                  'class:is-selected' => "#{reactor.members.map(&:group_id).to_json}.includes($selected)",
                  'on:keydown' => PRESS
                }
              end

              {
                'on:click__prevent' => ReactorPanel.pick(helpers, id),
                'class:is-selected' => "$selected == #{id.to_json}"
              }
            end

            def collapse_data(key)
              { 'on:click' => "$collapsed = [...$collapsed, #{key.to_json}]; #{self.class.refresh(helpers, key)}",
                'on:keydown' => PRESS }
            end

            # Enter or Space clicks a box or button in the map.
            PRESS = "(evt.key === 'Enter' || evt.key === ' ') && (evt.preventDefault(), el.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })))"

            def href = ->(group_id) { helpers.url("/reactors/#{group_id}") if @boundaries.reactor(group_id)&.reactor }
          end

          # @param boundaries [Sourced::UI::Boundaries]
          # @param collapsed [Array<String>] namespaces to start collapsed
          # @param projections [Boolean, nil] show reads (nil means true)
          # @param clients [Boolean, nil] show clients (nil means true)
          # @param panel [ReactorPanel, nil] panel to open with its box selected
          def initialize(boundaries:, collapsed: [], projections: nil, clients: nil, panel: nil)
            @boundaries = boundaries
            @panel = panel || ReactorPanel.empty
            @collapsed = collapsed & boundaries.namespaces.keys
            @toggle = self.class.reads_switch?(boundaries)
            @shown = !@toggle || projections != false
            @clients = clients != false
          end

          # Whether any commands come in from outside.
          def self.clients_switch?(boundaries) = boundaries.reactors.any? { it.entries.any? }

          # Whether there are reads to hide, and other links left without them.
          def self.reads_switch?(boundaries)
            reads, rest = boundaries.links.partition { it.kind == :projection }
            rest.any? && reads.any?
          end

          def view_template
            signals = { projections: @shown, clients: @clients, collapsed: @collapsed, selected: @panel.group_id.to_s, anchor: '', positions: '' }.to_json
            # Back/forward (popstate in boundary_map.js) select the URL's box;
            # +url+ is nil for the bare map.
            navigate = "$selected = evt.detail.id; evt.detail.url && @get(evt.detail.url)"
            div(class: 'topology-full',
                data: { signals:, 'pan-zoom' => true, picked: picked, 'topology-url' => helpers.url('/topology'),
                        'on:topology-navigate__window' => navigate }) do
              render_toolbar
              div(class: 'topology-full__body') do
                div(class: 'topology-full__maps') do
                  render Diagram.new(boundaries: @boundaries, collapsed: @collapsed, projections: @shown, clients: @clients)
                  div(id: Diagram::NEXT_ID, hidden: true)
                end
                render @panel
              end
            end
          end

          private

          # The box to centre on: the selected reactor, or its collapsed namespace.
          def picked
            id = @panel.group_id or return
            key = Sourced::UI::Boundaries::Grouped.key(id)
            @collapsed.include?(key) ? key : id
          end

          def render_toolbar
            div(class: 'topology-full__bar') do
              render TopologyTabs.new(current: 'Map')
              span(class: 'muted topology-full__hint') { 'Drag to pan, scroll to zoom, double-click to fit. Click a box for its detail.' }
              div(class: 'chart-card__tools') do
                render_namespaces
                render_reads
                render_clients
                render_key
                div(class: 'zoom-controls', role: 'group', aria: { label: 'Zoom' }) do
                  button(type: 'button', data: { zoom: 'out' }, title: 'Zoom out (-)', aria: { label: 'Zoom out' }) { '−' }
                  button(type: 'button', data: { zoom: 'fit' }, title: 'Fit (0)') { 'Fit' }
                  button(type: 'button', data: { zoom: 'in' }, title: 'Zoom in (+)', aria: { label: 'Zoom in' }) { '+' }
                end
              end
            end
          end

          # Expand all / Collapse all buttons.
          def render_namespaces
            keys = @boundaries.namespaces.keys
            return if keys.empty?

            div(class: 'zoom-controls', role: 'group', aria: { label: 'Namespaces' }) do
              button(type: 'button', title: 'Show every reactor',
                     data: { 'on:click' => "$collapsed = []; #{Diagram.refresh(helpers)}", 'attr:disabled' => '$collapsed.length == 0' }) { 'Expand all' }
              button(type: 'button', title: 'One box per namespace',
                     data: { 'on:click' => "$collapsed = #{keys.to_json}; #{Diagram.refresh(helpers)}",
                             'attr:disabled' => "$collapsed.length == #{keys.size}" }) { 'Collapse all' }
            end
          end

          def render_reads
            return unless @toggle

            label(class: 'switch') do
              input(type: 'checkbox', role: 'switch', checked: @shown,
                    data: { 'bind:projections' => true, 'on:change' => Diagram.refresh(helpers) })
              span(class: 'switch__track', aria: { hidden: 'true' })
              plain 'Reads'
            end
          end

          def render_clients
            return unless self.class.clients_switch?(@boundaries)

            label(class: 'switch', title: 'Where commands come in from outside the reactors: a UI, an API or a script') do
              input(type: 'checkbox', role: 'switch', checked: @clients,
                    data: { 'bind:clients' => true, 'on:change' => Diagram.refresh(helpers) })
              span(class: 'switch__track', aria: { hidden: 'true' })
              plain 'Clients'
            end
          end

          def render_key
            ul(class: 'em-key', aria: { label: 'Key' }) do
              li(class: 'em-key__item bm-key--command') { 'Dispatches / starts' }
              li(class: 'em-key__item bm-key--event') { 'Reacts to' }
              li(class: 'em-key__item bm-key--projection') { 'Reads' }
            end
          end
        end
      end
    end
  end
end
