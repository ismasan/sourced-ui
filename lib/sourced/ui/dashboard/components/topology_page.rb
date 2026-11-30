# frozen_string_literal: true

require 'sourced/ui/dashboard/components/layout'
require 'sourced/ui/dashboard/components/boundary_maps'

module Sourced
  module UI
    module Dashboard
      module Components
        # The system's reactors and the messages that cross between them: the
        # boundaries map at the page's full width, under the nav, to pan and
        # zoom around, a click on a box opening its detail beside it
        # (BoundaryMaps). What goes on inside each reactor is on its own page.
        # (The crossings once listed below the map: TopologyCrossings.)
        class TopologyPage < Component
          # @param boundaries [Sourced::UI::Boundaries]
          # @param collapsed [Array<String>] the namespaces to start collapsed (+expenses.*+)
          # @param projections [Boolean, nil] start with reads shown, or nil for the default
          # @param clients [Boolean] start with clients shown
          # @param panel [ReactorPanel, nil] a box's, open, its box picked (/topology/:group_id)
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
