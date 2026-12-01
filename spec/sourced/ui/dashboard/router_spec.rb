# frozen_string_literal: true

require 'spec_helper'
require 'rack/test'

require 'sourced/ui/dashboard'
require_relative '../../../support/spec_light'
require_relative '../../../support/machine_helpers'
require_relative '../../../support/spec_trip'
require_relative '../../../support/spec_alarm'
require 'async'

RSpec.describe Sourced::UI::Dashboard::App do
  include Rack::Test::Methods
  include MachineHelpers

  def app
    Sourced::UI::Dashboard::App
  end

  RouterTestEvent = Sourced::Event.define('router_test.event') do
    reference :thing_id, String
  end

  class TestProjector < Sourced::Projector::EventSourced
    partition_by :thing_id

    context do
      {}
    end

    evolve RouterTestEvent do |state, _event|
      state
    end

    sync do |state:, messages:, **|
      # no-op
    end
  end

  module RouterTestShop
    class Orders < TestProjector; end
    class Carts < TestProjector; end
  end

  # Sourced spawns its housekeeping fibers into the current Async task, even
  # with no workers: run each example in a reactor, booting Sourced afresh
  # inside it, and stop whatever is still running when it ends.
  around do |example|
    Sync do |task|
      example.run
    ensure
      task.children&.each(&:stop)
    end
  end

  before do
    Sourced.reset!
    Sourced.config.config!('store.install_tables') { true }
    Sourced.config.config!('workers.count') { 0 }
    Sourced.register(TestProjector)
    Sourced.register(SpecLight)
    Sourced.register(SpecTrip)
    Sourced.register(SpecAlarm)
    Sourced.register(RouterTestShop::Orders)
    Sourced.register(RouterTestShop::Carts)
    Sourced.start!

    store = Sourced.store
    events = 3.times.map { RouterTestEvent.new(payload: { thing_id: 't1' }) }
    store.append(events)
  end

  after do
    Sourced.teardown!
    Sourced.reset!
  end

  # Move a group as a worker does, through Store#updating_consumer_group
  # and the GroupUpdater it yields.
  def fail_group(reactor, error)
    Sourced.store.updating_consumer_group(reactor.group_id) { it.fail(exception: error) }
  end

  def retry_group(reactor, error, at: Time.now + 60)
    Sourced.store.updating_consumer_group(reactor.group_id) { it.retry(at, exception: error) }
  end

  def error(klass, message, backtrace = [])
    klass.new(message).tap { it.set_backtrace(backtrace) }
  end

  # Back to active, clearing its error context, from wherever an example left it.
  def activate_group(reactor)
    Sourced.start_consumer_group(reactor)
  rescue Sourced::Store::InvalidConsumerGroupTransitionError
    nil # active already
  end

  describe 'GET /' do
    it 'returns 200 with text/html' do
      get '/'
      expect(last_response.status).to eq(200)
      expect(last_response.content_type).to include('text/html')
    end
  end

  describe 'GET /log' do
    it 'returns 200 with text/html' do
      get '/log'
      expect(last_response.status).to eq(200)
      expect(last_response.content_type).to include('text/html')
    end

    it "filters by a message type's attribute values, ignoring filters without any" do
      t1 = Sourced.store.read_all(Sourced::Selector[RouterTestEvent].by(thing_id: 't1')).messages
      t2 = RouterTestEvent.new(payload: { thing_id: 't2' })
      Sourced.store.append([t2])

      filters = {
        '0' => { 'type' => 'router_test.event', 'attributes' => { 'thing_id' => 't2' } },
        '1' => { 'type' => 'spec_light.install', 'attributes' => { 'light_id' => '' } }
      }
      get '/log', filters: filters
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include(%(id="#{t2.id}"))
      t1.each { expect(last_response.body).not_to include(%(id="#{it.id}")) }
    end
  end

  describe 'GET /log/:position' do
    it 'returns 200 with text/html' do
      get '/log/1'
      expect(last_response.status).to eq(200)
      expect(last_response.content_type).to include('text/html')
    end
  end

  describe 'GET /offsets' do
    it 'returns 200 with text/html' do
      get '/offsets'
      expect(last_response.status).to eq(200)
      expect(last_response.content_type).to include('text/html')
    end
  end

  describe 'GET /topology' do
    # These reactors keep to their own: the page says so. (The map itself:
    # boundaries_spec.)
    it 'returns 200 with text/html' do
      get '/topology', grouped: 'true', reads: 'false'
      expect(last_response.status).to eq(200)
      expect(last_response.content_type).to include('text/html')
      expect(last_response.body).to include('No messages cross between the registered reactors')
    end

    it 'links its pan and zoom script, which BoundaryMaps declares, and serves it' do
      get '/topology'
      src = last_response.body[%r{<script type="module" src="([^"]*/_assets/topology/boundary_map-\h+\.js)"}, 1]
      expect(src).not_to be_nil

      get src
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('data-pan-zoom')
    end
  end

  describe 'GET /topology, asked by the map' do
    it 'patches the map as the signals have it into the hidden element, and keeps the state in the query' do
      get '/topology', { datastar: { collapsed: ['nope.*', 'router_test_shop.*'], projections: true, anchor: 'nope.*' }.to_json },
          'HTTP_ACCEPT' => 'text/event-stream'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('datastar-patch-elements', 'id="topology-map-next"', 'data-anchor="nope.*"',
                                            "history.replaceState(history.state, '', location.pathname + \"\")")
      expect(last_response.body).to include('class="boundary-map__client"', 'href="http://example.org/flows?reactor=spec_light"')
    end

    it 'keeps the namespaces expanded in the query, none when all are collapsed, as they start' do
      get '/topology', { datastar: { collapsed: [], projections: true }.to_json }, 'HTTP_ACCEPT' => 'text/event-stream'
      expect(last_response.body).to include("history.replaceState(history.state, '', location.pathname + \"?expanded=router_test_shop\")")
    end

    it 'leaves the clients out when switched off, and says so in the query' do
      get '/topology', { datastar: { collapsed: ['router_test_shop.*'], projections: true, clients: false }.to_json }, 'HTTP_ACCEPT' => 'text/event-stream'
      expect(last_response.body).not_to include('class="boundary-map__client"')
      expect(last_response.body).to include("history.replaceState(history.state, '', location.pathname + \"?clients=false\")")
    end
  end

  describe 'GET /topology/:group_id' do
    it "loads the page with the reactor's box picked and its panel open" do
      get "/topology/#{SpecLight.group_id}"
      expect(last_response.status).to eq(200)
      expect(last_response.content_type).to include('text/html')
    end

    it "streams a reactor's panel in when a click fetches it, and pushes its URL" do
      get "/topology/#{SpecLight.group_id}", {}, 'HTTP_ACCEPT' => 'text/event-stream'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('datastar-patch-elements', 'id="reactor-panel"', 'class="statechart"',
                                            "history.pushState(null, '', \"http://example.org/topology/#{SpecLight.group_id}\" + location.search)")
    end

    it "pushes nothing for the back button's fetch" do
      get "/topology/#{SpecLight.group_id}", { history: 'pop' }, 'HTTP_ACCEPT' => 'text/event-stream'
      expect(last_response.body).to include('id="reactor-panel"')
      expect(last_response.body).not_to include('<script')
      expect(last_response.body).to include('datastar-patch-elements')
    end

    it "is 404 for a group that's no box on the map" do
      get '/topology/nope'
      expect(last_response.status).to eq(404)
    end
  end

  describe 'GET /flows' do
    it 'lists the commands sent from outside, by namespace and reactor, with the Map and Flows tabs' do
      get '/flows'
      expect(last_response.status).to eq(200)
      body = last_response.body
      expect(body).to include('class="flows-list"', 'data-flows-anchor="spec_light"', 'href="http://example.org/flows/spec_light.toggle"',
                              'class="topology-tabs__tab" aria-current="page">Flows<', 'Pick a command for its flows')
      expect(body).not_to include('flow-diagram__node')
    end

    it "picks a reactor's first command from outside, for a Client box, and scrolls to it" do
      get '/flows', reactor: SpecLight.group_id
      expect(last_response.status).to eq(302)
      expect(last_response.headers['Location']).to eq('http://example.org/flows/spec_light.install#spec_light')
    end

    it 'patches the empty view in for the back button' do
      get '/flows', { history: 'pop' }, 'HTTP_ACCEPT' => 'text/event-stream'
      expect(last_response.body).to include('datastar-patch-elements', 'id="flows-main"', 'Pick a command')
    end
  end

  describe 'GET /flows/:message_type' do
    it "loads the page with the command's flows, the command picked" do
      get '/flows/spec_light.toggle'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('class="flows-list__command is-selected"', 'class="flow-diagram flow-diagram--right"',
                                            'aria-current="true"', 'data-message-type="spec_light.toggle"')
    end

    it 'patches them in when a click fetches them, and pushes the URL' do
      get '/flows/spec_light.toggle', {}, 'HTTP_ACCEPT' => 'text/event-stream'
      expect(last_response.body).to include('datastar-patch-elements', 'id="flows-main"', 'flow-diagram__node', "CustomEvent('flows-patched')",
                                            "history.pushState(null, '', \"http://example.org/flows/spec_light.toggle\")")
    end

    it "keeps the Reads switch's state in the URL it sets" do
      get '/flows/spec_light.toggle', { history: 'replace', datastar: { projections: false }.to_json },
          'HTTP_ACCEPT' => 'text/event-stream'
      expect(last_response.body).to include("history.replaceState(history.state, '', \"http://example.org/flows/spec_light.toggle?reads=false\")")
    end

    it "drills into another message's flows on a click on its box, an event's from what appends it" do
      get '/flows/spec_light.toggle'
      expect(last_response.body).to include('$message = &quot;spec_light.runtime.on&quot;, @get(&quot;http://example.org/flows/spec_light.runtime.on&quot;)')
      # The box already showing isn't clickable.
      expect(last_response.body[/<g [^>]*aria-current="true"[^>]*>/]).not_to include('data-on:click')

      get '/flows/spec_light.runtime.on'
      expect(last_response.body).to include('appended by SpecLight', 'flow-diagram__node--command')
    end

    it 'picks in the list the command the flows start from, for any message in them' do
      get '/flows/spec_light.runtime.on'
      expect(last_response.body).to include('href="http://example.org/flows/spec_light.toggle" class="flows-list__command is-selected"')
      expect(last_response.body).not_to include('href="http://example.org/flows/spec_light.install" class="flows-list__command is-selected"')

      get '/flows/spec_light.runtime.on', {}, 'HTTP_ACCEPT' => 'text/event-stream'
      expect(last_response.body).to include('"initiators":["spec_light.toggle"]')
    end

    it "is 404 for what's no message" do
      get '/flows/nope.nothing'
      expect(last_response.status).to eq(404)
    end
  end

  describe 'GET /messages/schema' do
    it "patches a message's schema into the dialog" do
      get '/messages/schema', type: RouterTestEvent.type
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('datastar-patch-elements', 'id="message-schema-body"', 'thing_id')
    end

    it "says so for a type that's no message's" do
      get '/messages/schema', type: 'nope.nothing'
      expect(last_response.body).to include('id="message-schema-body"', 'No schema for this message.')
    end

    it 'puts the dialog in every page' do
      get '/topology'
      expect(last_response.body).to include('id="message-schema"', 'popover="auto"')
    end
  end

  describe 'POST /commands' do
    def post_command(type, group_id = TestProjector.group_id)
      post '/commands', command: { type: "sourced.consumer_groups.#{type}", payload: { group_id: } }
    end

    it 'stops, resets and starts a consumer group with 204' do
      post_command 'stop'
      expect(last_response.status).to eq(204)
      post_command 'reset'
      expect(last_response.status).to eq(204)
      post_command 'start'
      expect(last_response.status).to eq(204)
    end

    it "refuses with 409 a command the group's status doesn't accept" do
      post_command 'start'
      expect(last_response.status).to eq(409)
      expect(last_response.body).to include("it's active")
    end

    it 'returns 404 for unknown command types' do
      post '/commands', command: { type: 'unknown.command', payload: {} }
      expect(last_response.status).to eq(404)
    end
  end

  describe 'trailing slashes' do
    it 'matches /log/ the same as /log' do
      get '/log/'
      expect(last_response.status).to eq(200)
      expect(last_response.content_type).to include('text/html')
    end

    it 'matches /log/1/ the same as /log/1' do
      get '/log/1/'
      expect(last_response.status).to eq(200)
      expect(last_response.content_type).to include('text/html')
    end

    it 'matches /topology/ the same as /topology' do
      get '/topology/'
      expect(last_response.status).to eq(200)
      expect(last_response.content_type).to include('text/html')
    end
  end

  describe 'GET /runs/:message_id' do
    let(:install) { SpecLight::Install.new(payload: { light_id: 'lamp-1' }) }

    before { Sourced.handle!(SpecLight, install) }

    it "lists the run's messages beside a diagram of them, and the data of the one it's for" do
      get "/runs/#{install.id}"
      expect(last_response.status).to eq(200)
      body = last_response.body
      # The command, and the event it appended next: a chain, at one level.
      expect(body).to match(%r{<a href="#message-#{install.id}" [^>]*class="run-list__message run-list__message--command is-picked"[^>]*>.*?</a></li><li><a [^>]*run-list__message--event}m)
      expect(body).to include('class="flow-diagram__node flow-diagram__node--command is-clickable"',
                              %(&quot;picked&quot;:&quot;#{install.id}&quot;), '<dt>light_id</dt><dd>lamp-1</dd>')
      # Its data showing; the rest's hidden until picked.
      expect(body).to match(/<div id="message-#{install.id}" class="run-data" data-show/)
      expect(body.scan('class="run-data" style="display: none"').size).to eq(1)
      expect(body).to include('aria-current="page">Log<')
    end

    it 'shows a window of a long run around the message asked for' do
      stub_const('Sourced::UI::Dashboard::Components::RunPage::MAX_MESSAGES', 1)
      appended = Sourced.store.read_correlation_batch(install.id).last
      get "/runs/#{appended.id}"
      expect(last_response.body).to include(%(&quot;picked&quot;:&quot;#{appended.id}&quot;), 'Messages 2–2 of 2.')
      expect(last_response.body).not_to include(%(href="#message-#{install.id}"))
    end

    it 'links from a message in the log' do
      get '/log/1'
      expect(last_response.body).to match(%r{href="http://example.org/runs/[^"]+"[^>]*>view run})
    end

    it '404s for a message not stored' do
      get '/runs/nope'
      expect(last_response.status).to eq(404)
    end
  end

  describe 'GET /reactors/:group_id' do
    it 'links each consumer group to its reactor page' do
      get '/'
      expect(last_response.body).to include('/reactors/test_projector"', '/reactors/spec_light"')
    end

    it "greys out a stored group no registered reactor has, with nothing to act on" do
      Sourced.store.register_consumer_group('legacy_payroll', label: 'Legacy::Payroll')
      get '/'
      card = last_response.body[/<div id="group-legacy_payroll".*?<\/div><\/div><\/div>/m]

      expect(card).to include('consumer-unregistered', '>not registered<', '>Legacy::Payroll<')
      expect(card).not_to include('<form', '<a ')
      expect(last_response.body).to include('href="http://example.org/reactors/test_projector"')
    end

    describe 'consumer group cards' do
      after { activate_group(TestProjector) }

      def card
        get '/'
        last_response.body[/<div id="group-test_projector".*?<div class="stream-bar">/m]
      end

      it 'offers an active group Stop only' do
        expect(card).to include('consumer-active', '>active<', '>Stop<')
        expect(card).not_to include('>Resume<', '>Reset<')
      end

      it 'offers a stopped group Resume and Reset, with its stop message' do
        Sourced.stop_consumer_group(TestProjector, 'deploying')
        expect(card).to include('consumer-stopped', '>stopped<', '>Resume<', '>Reset<', 'deploying')
        expect(card).not_to include('>Stop<')
      end

      it 'offers a failed group Resume, Stop and Reset, with its error' do
        fail_group(TestProjector, error(RuntimeError, 'boom'))
        expect(card).to include('consumer-failed', '>failed<', '>Resume<', '>Stop<', '>Reset<', 'RuntimeError: boom')
      end

      it 'offers a retrying group Retry now and Stop, with its error and next attempt' do
        2.times { retry_group(TestProjector, error(IOError, 'flaky')) }
        expect(card).to include('consumer-retrying', '>retrying<', '>Retry now<', '>Stop<', 'IOError: flaky', 'retry #2')
        expect(card).not_to include('>Reset<', '>Resume<')
      end
    end

    describe 'failure card' do
      after { activate_group(TestProjector) }

      it "shows a failed group's exception and backtrace, collapsed, on its reactor page only" do
        fail_group(TestProjector, error(RuntimeError, 'booom!', ['app/listing.rb:12:in `evolve`', '/gems/sourced/lib/sourced/router.rb:40:in `handle`']))

        get '/reactors/test_projector'
        body = last_response.body
        expect(body).to include('<details id="group-test_projector-failure" class="failure-details" data-preserve-attr="open">')
        # In a card of its own, after the group's: its progress bar, then the card, close first.
        expect(body).to match(%r{<div class="upper-range"[^>]*><div class="tooltip">[^<]*</div></div></div></div><details id="group-test_projector-failure"})
        expect(body).to include('>2 frames<', '<strong>RuntimeError</strong>: booom!', 'app/listing.rb:12:in `evolve`')
        expect(body).to match(%r{<li class="is-gem">/gems/sourced/lib/sourced/router.rb})

        get '/'
        expect(last_response.body).not_to include('failure-details')
      end

      it "renders only a hidden placeholder for a group that isn't failed, even with a stored exception" do
        retry_group(TestProjector, error(IOError, 'flaky'))

        get '/reactors/test_projector'
        expect(last_response.body).to include('<div id="group-test_projector-failure" hidden>')
        expect(last_response.body).not_to include('failure-details')
      end
    end

    it "shows a reactor's consumer group and the messages it handles" do
      get '/reactors/test_projector'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('TestProjector', 'kind-badge--projector', 'router_test.event', 'thing_id')
      expect(last_response.body).to include('class="flow-diagram flow-diagram--right"', 'flow-diagram__node--readmodel')
      # An event's box opens its schema, as MessageName does.
      expect(last_response.body).to include('data-message-type="router_test.event"', "showMessageSchema(el, 'side'), @get(", "evt.key === ' '")
    end

    it "shows a machine's statechart, its states and their commands" do
      get '/reactors/spec_light'
      expect(last_response.status).to eq(200)
      body = last_response.body
      expect(body).to include('kind-badge--machine', 'class="statechart"', 'Transitions')
      expect(body).to include('/reactors/spec_light/states/on"', '>Dim<')
      expect(body).to include('data-mermaid="stateDiagram-v2', '>Copy Mermaid code<')
      expect(body).not_to match(/is-active" id="sc-/)
    end

    it 'draws a machine with entry and exit actions, and a timer whose delay it computes' do
      get '/reactors/spec_alarm'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('>⏱ computed / SendSOS<')
      # Its actions dispatch its own Notify: no link back to this page.
      expect(last_response.body).to include('statechart__action">entry / Notify<', 'statechart__action">exit / Notify<')
      # Picking a state ignores a click on a link in the chart.
      expect(last_response.body).to include("!evt.target.closest('a') && evt.target.closest('.statechart__node')")

      get '/reactors/spec_alarm/states/armed'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('⏱ computed after entering it, a timer dispatches SendSOS.')
    end

    it 'lights a picked state, with what it accepts and refuses' do
      get '/reactors/spec_light/states/on'
      expect(last_response.status).to eq(200)
      body = last_response.body
      expect(body).to match(/is-active" id="sc-on"/)
      expect(body).to include('Accepts', 'Refuses', '>Install<')
      # What it takes there, as flows: Dim stays. (Its data event,
      # Dimmed, isn't in Sourced.topology: handlers don't declare data events.)
      expect(body).to include('class="flow-diagram flow-diagram--right"', '>Dim<', '>stays<')
    end

    it "streams updates to the reactor's consumer group card" do
      get '/reactors/test_projector'
      expect(last_response.body).to include('id="group-test_projector"', "/reactors/test_projector/updates')")

      get '/reactors/Nope/updates'
      expect(last_response.status).to eq(404)
    end

    it "returns 404 for a reactor or state that doesn't exist" do
      get '/reactors/Nope'
      expect(last_response.status).to eq(404)
      get '/reactors/spec_light/states/nope'
      expect(last_response.status).to eq(404)
    end
  end

  describe 'GET /reactors/:group_id/instance' do
    # A light installed, switched on and dimmed: each command, then what it
    # appended, caused by it.
    before do
      keys = { light_id: 'lamp-1' }
      [SpecLight::Install, SpecLight::Toggle, SpecLight::Dim].each { Sourced.handle!(SpecLight, it.new(payload: keys)) }
      Sourced.store.append([SpecLight::Install.new(payload: { light_id: 'lamp-2' })])
      selector = Sourced::UI::MachineTimeline.selector(SpecLight, keys)
      @positions = Sourced.store.read(selector).messages.to_h { [it.type.split('.').last, it.position] }
    end

    def instance_page(query, env = {})
      get "/reactors/spec_light/instance?#{Rack::Utils.build_query(query)}", {}, env
      last_response.body
    end

    it "offers a form for the machine's partition keys on its page" do
      get '/reactors/spec_light'
      expect(last_response.body).to include(
        '<form method="get" action="http://example.org/reactors/spec_light/instance"',
        'name="light_id" required'
      )
    end

    it 'lights where the instance is at the latest, with its messages, and follows it' do
      body = instance_page(light_id: 'lamp-1')
      expect(last_response.status).to eq(200)
      expect(body).to match(/is-active" id="sc-on"/)
      expect(body).to include('Messages (6)', '>→ off<', '>→ on<', '>dimmed<', 'The latest. Following.')
      # A state change reads as where it went, not as its event's type.
      expect(body).not_to include('>runtime.on<')
      expect(body).not_to include('lamp-2')
      # What it accepts there.
      expect(body).to include('>Toggle<', '>Dim<', '>Break<')
      expect(body[/Refuses.*?<\/ul>/m]).to include('>Install<')
      expect(body).to include("/reactors/spec_light/instance/updates?light_id=lamp-1&after=")
    end

    it 'travels back to a message: the instance as it was once evolved up to it' do
      body = instance_page(light_id: 'lamp-1', at: @positions['off'])
      expect(body).to match(/is-active" id="sc-off"/)
      expect(body).not_to match(/is-active" id="sc-on"/)
      expect(body).to include("As of position #{@positions['off']}.", 'Back to latest', 'is-future')
      expect(body).to match(/href="[^"]*at=#{@positions['off']}"[^>]*class="feed-item__link" aria-current="true"/)
      expect(body).not_to include('instance/updates')
    end

    it "groups its feed by command, marking state changes apart from data events, in its feed and in the log" do
      body = instance_page(light_id: 'lamp-1')
      feed = body[%r{<ol class="feed-tree">.*?</section>}m]
      expect(feed).to match(/<li class="feed-item feed-item--command">[^\n]*?>dim</)
      expect(feed).to match(/class="feed-item feed-item--state is-caused[^"]*">[^\n]*?>→ on</)
      expect(feed).to match(/class="feed-item feed-item--event is-caused[^"]*">[^\n]*?>dimmed</)
      # The latest command first, each over what it appended, down to where it starts.
      expect(feed.scan(/<li class="feed-group">/).size).to eq(3)
      expect(feed.scan(/class="feed-item__name">([^<]*)</).flatten)
        .to eq(['dim', 'dimmed', 'toggle', '→ on', 'install', '→ off', 'Start'])

      get "/log/#{@positions['on']}"
      expect(last_response.body).to include('class="event-card fade-in state"', 'class="event-card fade-in command"')
    end

    it 'steps to the older and newer message in log order with arrows, disabled where there are none' do
      nav = ->(body) { body[%r{<span class="pagination feed-nav">.*?</span>}m].scan(/<button[^>]*>/) }

      older, newer = nav.(instance_page(light_id: 'lamp-1'))
      expect(older).to include("at=#{@positions['dim']}") # dimmed is latest; its command is before it
      expect(newer).to include('disabled')

      older, newer = nav.(instance_page(light_id: 'lamp-1', at: @positions['off']))
      expect(older).to include("at=#{@positions['install']}")
      expect(newer).to include("at=#{@positions['toggle']}")

      older, newer = nav.(instance_page(light_id: 'lamp-1', at: 0))
      expect(older).to include('disabled')
      expect(newer).to include("at=#{@positions['install']}")
    end

    it 'travels back to before its first message' do
      body = instance_page(light_id: 'lamp-1', at: 0)
      expect(body).to include('Before its first message.', 'its initial position')
      expect(body).not_to match(/is-active" id="sc-(on|off)"/)
    end

    it "patches the page in over Datastar, pushing the instance's URL with only its partition values" do
      body = instance_page({ light_id: 'lamp-1', at: @positions['on'], datastar: '{"modal":false}' },
                           'HTTP_ACCEPT' => 'text/event-stream')
      expect(body).to include('event: datastar-patch-elements', 'id="reactor"')
      pushed = body[/history\.pushState\([^\n]*/]
      expect(pushed).to include(%("http://example.org/reactors/spec_light/instance?light_id=lamp-1&at=#{@positions['on']}"))
      expect(pushed).not_to include('datastar=')
    end

    it 'shows a partition with no messages where the machine starts' do
      body = instance_page(light_id: 'nope')
      expect(last_response.status).to eq(200)
      expect(body).to include('Messages (0)', 'No messages yet')
    end

    it 'draws an instance of a machine with nested and parallel states' do
      keys = { trip_id: 'trip-1' }
      commands = [SpecTrip::Start, SpecTrip::ChooseFlight].map { it.new(payload: keys) }
      started, chosen = decided(SpecTrip, keys, *commands)
      Sourced.store.append([commands[0], *started, commands[1], *chosen].compact)

      get '/reactors/spec_trip/instance?trip_id=trip-1'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to match(/statechart__node--parallel is-active" id="sc-planning"/)
      expect(last_response.body).to include('planning.flight.flight_chosen')
    end

    # Its body streams for as long as the browser follows, in an Async
    # reactor (Sidereal streams with Datastar::AsyncExecutor): read its
    # first patch off the socket, then hang up.
    it 'follows the instance: patches it in as messages arrive after the position it was rendered at' do
      env = Rack::MockRequest.env_for('/reactors/spec_light/instance/updates?light_id=lamp-1&after=0',
                                      'HTTP_ACCEPT' => 'text/event-stream')
      status, _headers, body = app.call(env)
      expect(status).to eq(200)

      chunk = +''
      Sync do |task|
        reader, writer = IO.pipe
        streaming = task.async { body.call(writer) }
        task.with_timeout(5) { chunk << reader.readpartial(65_536) until chunk.include?('</aside>') }
      ensure
        streaming&.stop
        [reader, writer].each { it&.close unless it&.closed? }
      end
      expect(chunk).to include('event: datastar-patch-elements', 'id="machine-instance"', 'Messages (6)')
    end

    it "refuses missing partition values, and reactors that aren't machines" do
      instance_page({})
      expect(last_response.status).to eq(400)
      get '/reactors/test_projector/instance?thing_id=t1'
      expect(last_response.status).to eq(404)
      get '/reactors/spec_light/instance/updates'
      expect(last_response.status).to eq(400)
    end
  end

  describe 'consumer groups by namespace' do
    def namespace_box
      get '/'
      last_response.body[%r{<details id="namespace-router_test_shop".*?</details>}m]
    end

    it "boxes groups sharing their group id's first segment, collapsed, titled by their module" do
      box = namespace_box

      expect(box).to include('class="namespace namespace-ok"', 'data-preserve-attr="open"', '>RouterTestShop<', '>2 groups<')
      expect(box).not_to include(' open')
      expect(box).to include('id="group-router_test_shop-orders"', '>RouterTestShop::Orders<', 'id="group-router_test_shop-carts"')
      # A one-segment group id stands alone.
      expect(last_response.body).not_to match(%r{<details[^>]*>(?:(?!</details>).)*id="group-test_projector"}m)
    end

    it "serves a namespaced reactor's page at its dotted group id" do
      get '/reactors/router_test_shop.orders'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('<h1>RouterTestShop::Orders</h1>', '>router_test_shop.orders<')
    end

    it 'says how many of its groups are stopped, so a collapsed box shows it' do
      Sourced.stop_consumer_group(RouterTestShop::Carts)
      box = namespace_box

      expect(box).to include('namespace-stopped', 'namespace-badge--stopped', '>1 stopped<')
    ensure
      Sourced.start_consumer_group(RouterTestShop::Carts)
    end

    it 'counts failed groups apart from stopped ones, and tints the box as failed' do
      Sourced.stop_consumer_group(RouterTestShop::Carts)
      fail_group(RouterTestShop::Orders, error(RuntimeError, 'boom'))
      box = namespace_box

      expect(box).to include('namespace namespace-failed', '>1 failed<', '>1 stopped<')
    ensure
      activate_group(RouterTestShop::Orders)
      activate_group(RouterTestShop::Carts)
    end
  end

  describe 'navigation' do
    # Main nav links only, not the Topology tabs.
    def current_links = last_response.body.scan(%r{<a (?![^>]*topology-tabs__tab)[^>]*aria-current="page"[^>]*>([^<]+)</a>}).flatten

    {
      '/' => 'System',
      '/reactors/test_projector' => 'System',
      '/log' => 'Log',
      '/topology' => 'Topology',
      '/flows' => 'Topology',
      '/offsets' => 'Offsets'
    }.each do |path, section|
      it "marks #{section} as the current page at #{path}" do
        get path
        expect(last_response.status).to eq(200)
        expect(current_links).to eq([section])
      end
    end
  end

  describe 'GET /nonexistent' do
    it 'returns 404' do
      get '/nonexistent'
      expect(last_response.status).to eq(404)
    end
  end
end
