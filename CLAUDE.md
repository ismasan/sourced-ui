# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

`sourced-ui` is a Ruby gem providing reactive web UI components and a monitoring dashboard for the [Sourced](https://github.com/ismasan/sourced) event sourcing framework. It combines Phlex (component-based HTML rendering) with Datastar (reactive SSE/AJAX updates) on top of Rack.

## Commands

```bash
# Install dependencies
bin/setup

# Run all tests
bundle exec rspec

# Run a single test file
bundle exec rspec spec/sourced/ui/dashboard_spec.rb

# Run a specific example by name
bundle exec rspec spec/sourced/ui/dashboard_spec.rb -e "builds tree with common root"

# Interactive console with gem loaded
bin/console

# Install gem locally
bundle exec rake install
```

## Architecture

### Module Structure

- **`Sourced::UI`** — Top-level module. Loads `sidereal` and defines the gem's namespace + `Error` class.
- **`Sourced::UI::Components::MessageFilter`** — Sourced-specific Phlex component for building event/command filters. Inherits from `Sidereal::Components::BaseComponent`.
- **`Sourced::UI::Dashboard`** — Rack-based monitoring dashboard app showing event streams, consumer groups, and causation trees. Built on `Sidereal::App`.
- **`Sourced::UI::Dashboard::{Resume,Stop,Reset}ConsumerGroup`** — Typed `Sidereal::Message`s exposed via `POST /commands` for consumer-group operations.

### Key Patterns

- **Components** inherit from `Sidereal::Components::BaseComponent` (Phlex::HTML subclass with `_d` Datastar builder and `command` helper already mixed in). Dashboard components call `helpers.url('/path')` — `helpers` returns the current request's `context` (the Sidereal::Router instance with `RequestHelpers#url`).
- **Layout** (`Sourced::UI::Dashboard::Components::Layout`) inherits from `Sidereal::Components::Layout`, which auto-injects the Datastar `<script>` tag in `head` and builds the `data-signals` body attribute from a page object. Since the dashboard has no per-page object, Layout passes `NULL_PAGE` (a `Sidereal::Page` subclass instance with `page_signals: { modal: false }` and `channel_names: []`) to `super`, and overrides `updates_url` to `nil`: the dashboard's SSE routes stream their own updates, and this keeps it rendering when Sidereal itself isn't booted (`Page.stream_token` reads `Sidereal.signer`).
- **Specs** boot Sourced per example inside `Sync { }` (see `router_spec.rb`): `Sourced.start!` spawns its pollers into the current Async task, even with `workers.count` 0, and raises `Sourced::Spawner::NoTaskError` outside one.
- **Datastar builder** (`_d`, from `Sidereal::DatastarHelpers`) is an immutable builder — each method returns a new copy. Chain calls like `_d.click.post('/path', retries: 3).signals(foo: 'bar').to_h` to produce HTML attribute hashes.
- **Dashboard Service** (`Sourced::UI::Dashboard::Service < Sidereal::App`) is the routed Rack app. `GET` pages render via `component(cmp)`; SSE routes use `datastar.stream { |sse| ... }` with `patch_elements`. `POST /commands` is auto-wired by Sidereal::App — `handle MessageClass do |cmd| ... end` registers the handler.
- **Topology page** — `Sourced::UI::Boundaries.build(Sourced.topology, reactors)` derives the messages crossing between reactors (commands dispatched, events reacted to/projected/evolved from, child machines started); `Components::BoundaryMap` draws them with `StressLayout`. Producers come from command/automation `produces`, never the topology event node's `group_id` (first-registered wins there). Namespaces of two or more reactors (`Boundaries#namespaces`) are each drawn collapsed (one box, `Boundaries#view(collapsed:)`) or expanded (their reactors in a hull): all collapsed to start, `?expanded=a,b` keeping those open. The map is laid out by `StressLayout`: stress majorization with no direction, on two levels, as for clustered graphs (each group laid out on its own, then the groups and ungrouped nodes around each other, then each group again facing the groups it links to, its unlinked nodes on the far side; groups are general, any grouping of nodes). Optionally a client box hangs off each reactor taking commands from outside (`Reactor#entries`; a StressLayout stub, the Clients switch, `?clients=false`). The layout is deterministic, the same whatever's on screen, only mirrored to keep nearest where the boxes are drawn now (the page script's `topologyPositions`, sent as the `positions` signal). Expanding, collapsing or switching reads asks `GET /topology` (a Datastar request) for `BoundaryMaps::Diagram` as the signals have it, patched into the hidden `#topology-map-next`; `boundary_map.js` moves it into the page's svg, keeping the view, and glides the boxes. A box's side pane has its own URL, `GET /topology/:group_id`: loaded, it's the whole page with that box picked; fetched by a click (a Datastar request) it patches `ReactorPanel` in and `execute_script`s a `history.pushState`, skipped for `?history=pop`, the fetch `boundary_map.js` makes on `popstate`.
- **Flows view** — the Topology section's second tab (`Components::TopologyTabs`: Map at `/topology`, Flows at `/flows`). `Components::FlowsPage` lists, down the left, the commands sent from outside (`Boundaries::Reactor#entries`, what the map's Client boxes send) by namespace and reactor; beside it, a message's flows (a command's or an event's) from `FlowGraph.for_message(topology, type, reads:)`: every way to it from the initiators reaching it, and everything after it, to the end (`reads: false` leaves out read models nothing reacts through), drawn by `FlowDiagram`. `GET /flows/:message_type` takes any command or event, listed or not; a click on a command or event's box drills into its own flows (the caption's name opens the schema). Fetched by a click, it patches `FlowsPage::Main` in and pushes the URL (`?history=pop`/`replace` as for the panel). A Client box links to `GET /flows?reactor=<group_id or ns.*>`, which redirects to its first command, with the reactor as the URL's fragment for the list to scroll to. Pan and zoom are `boundary_map.js`'s, on `svg.flow-diagram` too, refitted on each patch.
- **Run page** — `GET /runs/:message_id` (under Log; linked from a message in the log and the correlation modal) shows one run, the message's correlation, built from its messages alone, never the topology (which may have changed since they were appended): `RunGraph` makes a step of each message, under the one that caused it (`causation_id`), and, between an event and what it caused, a reaction step for each reactor that dispatched (the `producer` metadata). `Components::RunPage` lists the steps as a tree (a chain at one level, nested only where a step branches), draws them with `FlowDiagram` (a box per message, `branches: false`), and shows the data of the message picked underneath. Hovering or clicking a step lights its box (`picked`/`pickedNode`, `hovered`/`hoveredNode` signals, `data-class` via `node_data`) and shows a message's data; every message's data is rendered up front, the rest hidden. A long run opens around the picked box (`data-picked`, the box's `data-step`) rather than fitted whole, and `boundary_map.js` glides a box into view when it's picked, or after it's been hovered in the list for a moment (not while sweeping over it). Past `MAX_MESSAGES`, the page shows a window of them around the message asked for.
- **Component assets** — a component's own scripts are declared on it with Sidereal's assets system (`javascript 'topology/boundary_map.js', path: 'boundary_map.js'`, the file beside the component) and installed in `Dashboard::Service` with `component BoundaryMaps`; Sidereal's Layout `head` then links each at a digested `/_assets/...` URL on every page, so a script must act only on its own markup. The dashboard's stylesheet is still served by `Rack::Static` from `assets/`.
- **Causation trees** — `Dashboard.build_causation_tree(events)` converts flat event lists into `Node` trees based on `causation_id` relationships.

### Dependencies

- **sidereal** — Rack router + reactive UI framework (local path dependency in Gemfile; owns the router, Command component, DatastarHelpers, and Page primitives)
- **sourced** — Event sourcing framework (local path dependency in Gemfile)
- **phlex** (~v2.3) — Component-based HTML rendering
- **datastar** — Reactive HTML framework for SSE streaming and AJAX

### Environment Variables

- `SOURCED_UI_TESTING` — When set, disables asset caching (sets `cache-control: no-cache`)

## Conventions

- All files use `# frozen_string_literal: true`
- Ruby >= 4.0.1 required (uses pattern matching, Data.define, endless methods)
- Event objects have `id`, `causation_id`, `correlation_id`, `seq` attributes (from `Sourced::Message`)
- Commands use `Sourced::Command` with `valid?` and `errors[:payload]` for validation
