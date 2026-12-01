# frozen_string_literal: true

require 'rack'
require 'rack/static'
require 'logger'
require 'datastar'
require 'sidereal'
require 'sourced/ui/dashboard/components'
require 'sourced/ui/dashboard/components/modal'
require 'sourced/ui/dashboard/components/system_page'
require 'sourced/ui/dashboard/components/message_page'
require 'sourced/ui/dashboard/components/events_tree'
require 'sourced/ui/dashboard/components/topology_page'
require 'sourced/ui/dashboard/components/flows_page'
require 'sourced/ui/dashboard/components/topology_crossings'
require 'sourced/ui/dashboard/components/boundary_maps'
require 'sourced/ui/dashboard/components/message_name'
require 'sourced/ui/dashboard/components/offsets_page'
require 'sourced/ui/dashboard/components/reactor_page'
require 'sourced/ui/dashboard/components/machine_instance_page'

module Sourced
  module UI
    module Dashboard
      ASSETS_DIR = File.expand_path("#{File.dirname(__FILE__)}/assets")
      HEADER_RULES = if ENV['SOURCED_UI_TESTING']
        [[:all, {"cache-control" => "no-cache, no-store, must-revalidate"}]].freeze
      else
        [[:all, {"cache-control" => "private, max-age=86400"}]].freeze
      end

      # Consumer-group operations are the operator commands of
      # Sourced::ConsumerGroupMachine, exposed to the browser via
      # `POST /commands`. The cards render only those a group's status
      # accepts; a click on a card a moment stale is refused with a 409.
      class Service < Sidereal::App
        session secret: ENV.fetch('SOURCED_DASHBOARD_SESSION_SECRET') { 'x' * 64 }

        # Their scripts, which the layout links: the topology map's pan
        # and zoom, and placing the message schema dialog.
        component Components::BoundaryMaps
        component Components::MessageName

        handle ConsumerGroupMachine::Start do |cmd|
          refusing_invalid_transitions { Sourced.start_consumer_group(cmd.payload.group_id) }
        end

        handle ConsumerGroupMachine::Stop do |cmd|
          refusing_invalid_transitions { Sourced.stop_consumer_group(cmd.payload.group_id, cmd.payload.message) }
        end

        handle ConsumerGroupMachine::Reset do |cmd|
          refusing_invalid_transitions { Sourced.reset_consumer_group(cmd.payload.group_id) }
        end

        get '/' do
          messages = store.read_all(limit: per_page, order: :desc)
          component(Components::SystemPage.new(
            stats: store.stats,
            registered: registered_groups,
            messages:
          ))
        end

        get '/updates' do
          stats = store.stats
          datastar.stream do |sse|
            while true
              sleep 1
              messages = store.read_all(limit: per_page, order: :desc)
              sse.patch_elements Components::MessageList.recent(messages:)
            end
          end

          datastar.stream do |sse|
            while true
              sleep 0.1
              new_stats = store.stats
              next unless stats != new_stats

              stats = new_stats
              sse.patch_elements Components::SystemPage::Consumers.new(stats:, registered: registered_groups)
            end
          end
        end

        post '/log/filters/add' do
          filters = parse_filter_params(request.params)
          add_filter = request.params['add_filter']
          if add_filter
            filters << { type: add_filter, attributes: {} }
          end
          datastar.stream do |sse|
            sse.patch_elements Sourced::UI::Components::MessageFilter.new(
              filters: filters,
              action: url('/log/filters/add'),
              submit: url('/log')
            )
          end
        end

        get '/log/:position' do |position:|
          position = position.to_i
          page_start = ((position - 1) / per_page) * per_page + 1
          messages = store.read_all(from_position: page_start, limit: per_page)

          if datastar.sse?
            datastar.stream do |sse|
              sse.execute_script <<-JS
                history.replaceState({}, '', '#{request.path}');
              JS
              sse.patch_elements Components::MessagePage.new(
                position:,
                messages:,
                layout: false
              )
            end
          else
            component Components::MessagePage.new(position:, messages:)
          end
        end

        get '/log' do
          from = (request.params['from'] || 1).to_i
          filters = parse_filter_params(request.params)
          messages = store.read_all(filters_to_selector(filters), from_position: from, limit: per_page)
          component Components::MessagePage.new(position: from, messages:, filters: filters)
        end

        get '/log/more' do
          from = datastar.signals['offset'].to_i + 1
          messages = store.read_all(from_position: from, limit: per_page)
          if from < messages.last_position
            datastar.stream do |sse|
              sse.patch_signals(offset: messages.messages.last.position)
              messages.each do |m|
                sse.patch_elements(
                  Components::MessageRow.new(m, href: "/log/#{m.position}"),
                  selector: '#messages-page',
                  mode: 'append'
                )
              end
            end
          else
            status 204
          end
        end

        get '/events/:event_id/correlation' do |event_id:|
          events = Sourced.store.read_correlation_batch(event_id)
          datastar.stream do |sse|
            sse.patch_elements Components::Modal.new(
              title: 'Message correlation',
              content: Components::EventsTree.new(events:, event_id:)
            )
            sse.patch_signals modal: true
          end
        end

        get '/offsets' do
          from_id = request.params['from_id']&.to_i
          group_id = request.params['group_id']&.then { |v| v.empty? ? nil : v }
          groups = store.stats.groups
          result = store.read_offsets(limit: per_page, from_id: from_id, group_id: group_id)
          component(Components::OffsetsPage.new(result:, groups:, selected_group: group_id))
        end

        # A message's payload schema, patched into MessageName's dialog.
        get '/messages/schema' do
          klass = Sourced::Message.registry[request.params['type'].to_s]
          schema = if Module === klass && klass <= Sourced::Message
                     Components::MessageSchema.new(klass)
                   else
                     Components::MessageSchema::Missing.new
                   end
          datastar.stream { |sse| sse.patch_elements schema }
        end

        # The boundaries map at full width, every namespace collapsed but
        # those ?expanded=expenses,documents has; ?reads=false with reads
        # hidden, and ?clients=false with no clients drawn.
        #
        # Asked by the map itself (a Datastar request, as a namespace is
        # expanded or collapsed, or reads switched), it's the map as the
        # signals have it, into the hidden element the map's script moves it
        # in from; and the URL's query is set to match, so a reload keeps it.
        get '/topology' do
          next render_topology unless datastar.sse?

          signals = datastar.signals
          boundaries = Sourced::UI::Boundaries.build(Sourced.topology, Sourced.router.reactors)
          collapsed = Array(signals['collapsed']).map(&:to_s) & boundaries.namespaces.keys
          projections = signals['projections'] != false
          clients = signals['clients'] != false
          seed = begin
            JSON.parse(signals['positions'].to_s).select { |_, at| at.is_a?(Array) && at.size == 2 && at.all?(Numeric) }
          rescue JSON::ParserError
            {}
          end
          diagram = Components::BoundaryMaps::Diagram.new(boundaries:, collapsed:, projections:, clients:, staged: true,
                                                          anchor: signals['anchor'].to_s, seed:)
          query = topology_query(boundaries:, collapsed:, projections:, clients:)
          datastar.stream do |sse|
            sse.patch_elements diagram
            # Spent: not to be sent along with every request after.
            sse.patch_signals(positions: '')
            sse.execute_script "history.replaceState(history.state, '', location.pathname + #{query.to_json})"
          end
        end

        # The map with a box picked: a reactor's (by its group_id), or a
        # namespace's (expenses.*), lit, and its detail open in the panel.
        #
        # Loaded, it's the whole page. Fetched by a click on a box (a Datastar
        # request), it's the panel, patched in, and this URL pushed onto the
        # browser's history, so the back button goes back to the box before.
        # ?history=pop is the back button's own fetch (boundary_map.js), the
        # URL already the browser's: nothing pushed. ?history=none is the
        # Flows view's, opening the panel beside its flows: nothing pushed
        # either, the URL being the flows'.
        get '/topology/:group_id' do |group_id:|
          reactors = Sourced.router.reactors
          boundaries = Sourced::UI::Boundaries.build(Sourced.topology, reactors)
          panel = Components::ReactorPanel.new(boundaries:, group_id:, topology: Sourced.topology, reactors:)
          halt 404, 'Not found' unless panel.found?

          if datastar.sse?
            datastar.stream do |sse|
              sse.patch_elements panel
              unless %w[pop none].include?(request.params['history'])
                sse.execute_script Components::ReactorPanel.push_history(Components::ReactorPanel.url(self, group_id))
              end
            end
          else
            render_topology(boundaries:, panel:)
          end
        end

        # The Flows view, no command picked. ?reactor= is a reactor's group_id,
        # or a namespace's key (expenses.*), as a Client box on the map has
        # it: its first command from outside is picked, and the list scrolled
        # to it (the URL's fragment, which the page's script reads).
        # The back button's fetch (?history=pop) gets the empty view patched in.
        get '/flows' do
          boundaries = Sourced::UI::Boundaries.build(Sourced.topology, Sourced.router.reactors)
          unless (key = request.params['reactor'].to_s.strip).empty?
            command = Components::FlowsPage.first_entry(boundaries, key)
            fragment = "##{Rack::Utils.escape_path(key)}"
            redirect "#{command ? Components::FlowsPage.url(self, command, reads: flows_reads) : url('/flows')}#{fragment}", status: 302
          end
          next render_flows(boundaries:) unless datastar.sse?

          datastar.stream do |sse|
            sse.patch_elements Components::FlowsPage::Main.new(boundaries:, graph: nil, message: nil)
            sse.patch_signals(message: '', initiators: [])
          end
        end

        # A message's flows, a command's or an event's: where it comes from and
        # all that follows from it. Any message, listed or not, or a box in
        # another's flows. Fetched by a click (a Datastar request),
        # they're patched in, and the URL pushed; ?history=pop is the back
        # button's own fetch (nothing pushed), ?history=replace the Reads
        # switch's (the URL's query set to match).
        get '/flows/:message_type' do |message_type:|
          boundaries = Sourced::UI::Boundaries.build(Sourced.topology, Sourced.router.reactors)
          reads = flows_reads
          graph = Sourced::UI::FlowGraph.for_message(Sourced.topology, message_type, reads:)
          halt 404, 'Not found' unless graph
          next render_flows(boundaries:, graph:, message: message_type, reads:) unless datastar.sse?

          page_url = Components::FlowsPage.url(self, message_type, reads:)
          datastar.stream do |sse|
            sse.patch_elements Components::FlowsPage::Main.new(boundaries:, graph:, message: message_type)
            sse.patch_signals(message: message_type, initiators: Components::FlowsPage.initiators(graph))
            sse.execute_script Components::FlowsPage::PATCHED
            case request.params['history']
            when 'pop' then nil
            when 'replace' then sse.execute_script "history.replaceState(history.state, '', #{page_url.to_json})"
            else sse.execute_script "location.pathname !== new URL(#{page_url.to_json}, location).pathname && history.pushState(null, '', #{page_url.to_json})"
            end
          end
        end

        get '/reactors/:group_id' do |group_id:|
          render_reactor(group_id)
        end

        get '/reactors/:group_id/updates' do |group_id:|
          halt 404, 'Not found' unless store.stats.groups.any? { it[:group_id] == group_id }

          snapshot = nil
          datastar.stream do |sse|
            while true
              stats = store.stats
              group = stats.groups.find { it[:group_id] == group_id }
              if group && [group, stats.max_position] != snapshot
                snapshot = [group, stats.max_position]
                sse.patch_elements Components::SystemPage::GroupCard.new(group:, tip: stats.max_position, link: false)
                sse.patch_elements Components::SystemPage::FailureCard.new(group:)
              end
              sleep 0.1
            end
          end
        end

        get '/reactors/:group_id/states/:state' do |group_id:, state:|
          render_reactor(group_id, state)
        end

        # A machine instance, from its partition values in the query: at the
        # log position +at+, or at the latest.
        get '/reactors/:group_id/instance' do |group_id:|
          render_instance(find_machine(group_id))
        end

        # The instance at the latest, patched in as messages after +after+
        # arrive in its partition.
        get '/reactors/:group_id/instance/updates' do |group_id:|
          machine = find_machine(group_id)
          values = partition_values(machine)
          selector = MachineTimeline.selector(machine, values)
          last = request.params['after'].to_i

          datastar.stream do |sse|
            while true
              sleep 0.5
              next if store.read(selector, after_position: last).messages.empty?

              timeline = MachineTimeline.load(machine, values, store:)
              last = timeline.last_position
              sse.patch_elements Components::MachineInstance.new(reactor: machine, reactors: Sourced.router.reactors, timeline:)
            end
          end
        end

        private

        # A Datastar request (a message picked in the instance's feed) gets
        # the page patched in place, and its URL pushed: the partition values
        # and +at+ alone, not Datastar's own params.
        def render_instance(machine)
          values = partition_values(machine)
          at = request.params['at']&.then { Integer(it, exception: false) }&.clamp(0..)
          page = Components::MachineInstancePage.new(
            reactor: machine,
            reactors: Sourced.router.reactors,
            timeline: MachineTimeline.load(machine, values, store:),
            at:,
            layout: !datastar.sse?
          )
          return component(page) unless datastar.sse?

          # One patch, then closed: no heartbeat keeping it open.
          datastar.stream(heartbeat: false) do |sse|
            sse.patch_elements page
            sse.execute_script "history.pushState({}, '', #{page.href.to_json})"
          end
        end

        def find_machine(group_id)
          machine = Sourced.router.reactors.find { it.group_id == group_id }
          halt 404, 'Not found' unless Module === machine && machine <= Sourced::Machine
          machine
        end

        # A value for each of the machine's partition keys, from the query:
        # only those, so Datastar's own `datastar` param doesn't count.
        def partition_values(machine)
          values = Array(machine.partition_keys).to_h { |key| [key.to_sym, request.params[key.to_s].to_s.strip] }
          missing = values.select { _2.empty? }.keys
          halt 400, "Missing values for partition keys: #{missing.join(', ')}" if missing.any?
          values
        end

        # A Datastar request (a state picked on a machine's page) gets the
        # page patched in place, and its URL pushed onto the browser's
        # history; any other gets the whole page.
        def render_reactor(group_id, state = nil)
          page = Components::ReactorPage.build(
            group_id,
            reactors: Sourced.router.reactors,
            stats: store.stats,
            topology: -> { Sourced.topology },
            state:,
            layout: !datastar.sse?
          )
          halt 404, 'Not found' unless page
          return component(page) unless datastar.sse?

          path = request.path
          datastar.stream do |sse|
            sse.patch_elements page
            sse.execute_script "history.pushState({}, '', #{path.to_json})"
          end
        end

        def store
          Sourced.store
        end

        # 204 once the group has moved; 409 when its status has moved on
        # since the card was rendered and no longer accepts the command.
        def refusing_invalid_transitions
          yield
          status 204
        rescue Sourced::Store::InvalidConsumerGroupTransitionError => e
          halt 409, e.message
        end

        # The group_ids of the reactors registered now. The store keeps the
        # offsets of any it has had, those whose classes have gone too.
        # The Topology page, with +panel+ open if given, as the query has it
        # (?expanded, ?reads: see GET /topology).
        def render_topology(boundaries: Sourced::UI::Boundaries.build(Sourced.topology, Sourced.router.reactors),
                            panel: nil)
          expanded = request.params['expanded'].to_s.split(',').map { "#{it.strip}.*" }
          collapsed = boundaries.namespaces.keys - expanded
          projections = { 'true' => true, 'false' => false }[request.params['reads']]
          clients = request.params['clients'] != 'false'
          component(Components::TopologyPage.new(boundaries:, panel:, collapsed:, projections:, clients:))
        end

        def render_flows(boundaries:, graph: nil, message: nil, reads: flows_reads)
          component(Components::FlowsPage.new(boundaries:, graph:, message:, reads:))
        end

        # Reads shown in the Flows view: the switch's signal, asked by the
        # page, else the query's ?reads.
        def flows_reads
          return datastar.signals['projections'] != false if datastar.sse?

          request.params['reads'] != 'false'
        end

        # The query keeping the map's state: ?expanded=a,b&reads=false&clients=false,
        # each left out when it's the default (every namespace collapsed).
        def topology_query(boundaries:, collapsed:, projections:, clients:)
          params = []
          expanded = boundaries.namespaces.keys - collapsed
          params << "expanded=#{expanded.map { Rack::Utils.escape(it.delete_suffix('.*')) }.join(',')}" if expanded.any?
          if Components::BoundaryMaps.reads_switch?(boundaries) && !projections
            params << "reads=#{projections}"
          end
          params << 'clients=false' if !clients && Components::BoundaryMaps.clients_switch?(boundaries)
          params.empty? ? '' : "?#{params.join('&')}"
        end

        def registered_groups = Sourced.router.reactors.map(&:group_id)

        def per_page
          50
        end

        def parse_filter_params(params)
          (params['filters'] || {}).values.map { |f|
            { type: f['type'], attributes: f['attributes'] || {} }
          }
        end

        # What the filters select, nil for all: each filter, its type's
        # messages with the reference values given (those it declares as
        # references, the only attributes the store indexes), and either
        # filter's. A filter without values selects nothing more.
        #
        # @return [Sourced::Selector, nil]
        def filters_to_selector(filters)
          parsed = Sourced::UI::Components::Types::Filters.parse(filters)
          parsed.filter_map { |entry|
            type = entry[:type]
            declared = type.reference_attribute_names
            values = entry[:attributes].to_h { |key, value| [key.to_sym, value] }
              .select { |key, value| declared.include?(key) && !value.to_s.empty? }
            Sourced::Selector[type].by(**values) unless values.empty?
          }.reduce(:+)
        end
      end

      App = Rack::Builder.new do
        use Rack::Static, urls: ["/stylesheets", "/images", "/javascripts"],
          root: ASSETS_DIR,
          cascade: true,
          headers: HEADER_RULES

        run Service
      end
    end
  end
end
