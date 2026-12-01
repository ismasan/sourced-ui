# frozen_string_literal: true

require 'sourced/ui/dashboard/components/layout'
require 'sourced/ui/dashboard/components/boundary_maps'

module Sourced
  module UI
    module Dashboard
      module Components
        # The system's reactors and the messages crossing between them, as a
        # full-width boundaries map (BoundaryMaps). Each reactor's internals
        # are on its own page. The old crossings list is TopologyCrossings.
        class TopologyPage < Component
          # @param boundaries [Sourced::UI::Boundaries]
          # @param collapsed [Array<String>] namespaces to start collapsed (+expenses.*+)
          # @param projections [Boolean, nil] show reads (nil for the default)
          # @param clients [Boolean] show clients
          # @param panel [ReactorPanel, nil] panel to open (/topology/:group_id)
          def initialize(boundaries:, collapsed: [], projections: nil, clients: true, panel: nil)
            @boundaries = boundaries
            @clients = clients
            @collapsed = collapsed
            @projections = projections
            @panel = panel
          end

          def view_template
            Layout(title: 'Topology · Sourced') do
              if @boundaries.empty?
                div(class: 'topology-full__bar') { render TopologyTabs.new(current: 'Map') }
                div(id: 'container') do
                  div(class: 'reactor topology') do
                    section(class: 'panel') do
                      p(class: 'muted') { 'No messages cross between the registered reactors: each keeps to its own.' }
                    end
                  end
                end
              else
                BoundaryMaps(boundaries: @boundaries, collapsed: @collapsed, projections: @projections, clients: @clients, panel: @panel)
              end
            end
          end
        end
      end
    end
  end
end
