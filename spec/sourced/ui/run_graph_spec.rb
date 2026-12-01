# frozen_string_literal: true

require 'spec_helper'
require 'sourced/ui/run_graph'
require_relative '../../support/spec_shop'

RSpec.describe Sourced::UI::RunGraph do
  let(:payload) { { order_id: 'o1' } }

  # PlaceOrder -> OrderPlaced -> (Checkout's reaction) ChargePayment, twice -> PaymentCharged.
  let(:place) { SpecShop::PlaceOrder.new(payload:) }
  let(:placed) { place.correlate(SpecShop::OrderPlaced.new(payload:)) }
  let(:charges) do
    2.times.map { placed.correlate(SpecShop::ChargePayment.new(payload:)).with_metadata(producer: 'spec_shop.checkout') }
  end
  let(:charged) { charges.first.correlate(SpecShop::PaymentCharged.new(payload:)) }
  let(:graph) { described_class.new([place, placed, *charges, charged], label: ->(id) { "Label of #{id}" }) }

  it "puts each message under the one that caused it, a command's events directly" do
    expect(graph.roots.map(&:id)).to eq([place.id])
    expect(graph.starts).to eq([place.id])
    expect(graph.roots.first.children.map(&:id)).to eq([placed.id])
  end

  it 'puts what an event caused under a reaction, one for each reactor that dispatched' do
    reactions = graph.roots.first.children.first.children
    expect(reactions.size).to eq(1)
    reaction = reactions.first
    expect(reaction).to be_reaction
    expect(reaction.id).to eq(described_class.reaction_id(placed.id, 'spec_shop.checkout'))
    expect(reaction.children.map(&:id)).to eq(charges.map(&:id))
    expect(graph.nodes.find { it.id == reaction.id }).to have_attributes(kind: :automation, name: 'Label of spec_shop.checkout')
  end

  it 'draws a box for each message, however many of its type, linked by causation' do
    kinds = graph.nodes.to_h { [it.id, it.kind] }
    expect(kinds.values_at(*charges.map(&:id))).to eq(%i[command command])
    expect(kinds[charged.id]).to eq(:event)
    reaction = described_class.reaction_id(placed.id, 'spec_shop.checkout')
    expect(graph.edges.map { [it.from, it.to] }).to contain_exactly(
      [place.id, placed.id], [placed.id, reaction], [reaction, charges[0].id], [reaction, charges[1].id], [charges[0].id, charged.id]
    )
  end

  it 'starts at a message whose cause is not in the run' do
    graph = described_class.new([placed, *charges])
    expect(graph.starts).to eq([placed.id])
  end
end
