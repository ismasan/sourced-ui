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

  def links(graph) = graph.edges.map { [it.from, it.to] }

  it "links each message to its cause, with a reaction between an event and what a reactor dispatched for it" do
    reaction = described_class.reaction_id(placed.id, 'spec_shop.checkout')
    expect(links(graph)).to contain_exactly(
      [place.id, placed.id], [placed.id, reaction], [reaction, charges[0].id], [reaction, charges[1].id], [charges[0].id, charged.id]
    )
    expect(graph.starts).to eq([place.id])
  end

  it "draws a box for each message, however many of its type, and the reaction by its reactor's label" do
    kinds = graph.nodes.to_h { [it.id, it.kind] }
    expect(kinds.values_at(*charges.map(&:id), charged.id)).to eq(%i[command command event])
    expect(graph.nodes.find { it.kind == :automation }).to have_attributes(name: 'Label of spec_shop.checkout')
  end

  it 'starts at a message whose cause is not in the run' do
    graph = described_class.new([placed, *charges])
    expect(graph.starts).to eq([placed.id])
  end

  it 'hangs what an event caused with no producer straight off it' do
    by_hand = placed.correlate(SpecShop::ChargePayment.new(payload:))
    expect(links(described_class.new([place, placed, by_hand]))).to contain_exactly([place.id, placed.id], [placed.id, by_hand.id])
  end

  it 'lists each message once, even when causation loops' do
    a = SpecShop::OrderPlaced.new(payload:)
    b = SpecShop::OrderConfirmed.new(payload:, causation_id: a.id)
    a = a.with(causation_id: b.id)
    graph = described_class.new([a, b])
    expect(graph.nodes.map(&:id)).to contain_exactly(a.id, b.id)
    expect(graph.starts).to eq([a.id])
  end

  it 'says how long after the start each message came, rounded before splitting units, never negative' do
    start = Time.at(1000)
    at = ->(secs) { described_class.new([], start:).offset(Struct.new(:created_at).new(start + secs)) }
    expect([at.(0.25), at.(59.96), at.(119.6), at.(7199.9), at.(-0.005)]).to eq(['+250ms', '+1m 0s', '+2m 0s', '+2h 0m', '+0ms'])
  end
end
