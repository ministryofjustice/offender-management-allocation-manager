# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Reallocation::EmailContextBuilder do
  let(:offender) do
    instance_double(
      MpcOffender,
      full_name_ordered: 'Smith, Jane',
      offender_no: 'G1234AB',
      pom_responsible?: true,
      com_responsible?: false,
      ldu_name: 'Local Delivery Unit',
      ldu_email_address: 'ldu@example.com',
      allocated_com_name: 'Doe, John',
      allocated_com_email: 'com@example.com',
      handover_start_date: Date.new(2026, 9, 1),
      responsibility_handover_date: Date.new(2026, 10, 1),
    )
  end
  let(:pom) { instance_double(StaffMember, first_name: 'Jo', last_name: 'Bloggs') }

  it 'builds the email context using the requested API data' do
    builder = described_class.new
    allow(CaseApiData).to receive(:fetch).with(offender, :oasys_assessment, :alerts).and_return(
      oasys_assessment: { assessment_type: 'LAYER_3', completed: Date.new(2026, 8, 15) },
      alerts: ['Alert A', 'Alert B'],
    )

    result = builder.build(offender:, pom:, prev_pom_name: 'Previous POM')

    expect(CaseApiData).to have_received(:fetch).with(offender, :oasys_assessment, :alerts).once
    expect(result).to eq(
      offender_name: 'Smith, Jane',
      prisoner_number: 'G1234AB',
      pom_name: 'Jo Bloggs',
      prev_pom_name: 'Previous POM',
      co_working_pom_name: nil,
      pom_role: 'Responsible',
      ldu_name: 'Local Delivery Unit',
      ldu_email: 'ldu@example.com',
      com_name: 'John Doe',
      com_email: 'com@example.com',
      handover_start_date: '01 Sep 2026',
      handover_completion_date: '01 Oct 2026',
      last_oasys_completed: '15 Aug 2026',
      active_alerts: 'Alert A, Alert B',
      additional_notes: nil,
    )
  end
end
