require 'rails_helper'

RSpec.describe CaseApiData do
  let(:offender_no) { 'G1234AB' }
  let(:prisoner) { instance_double(MpcOffender, offender_no:, crn: 'X123456') }

  it 'loads only the requested reads, in the requested order' do
    expect(HmppsApi::PrisonAlertsApi).not_to receive(:active_alert_labels)
    expect(OffenderService).not_to receive(:get_mappa_details)
    expect(RoshSummary).not_to receive(:for)
    allow(HmppsApi::AssessRisksAndNeedsApi).to receive(:get_latest_oasys_date).with(offender_no).and_return(:oasys)
    allow(KeyworkerService).to receive(:get_keyworker).with(offender_no).and_return(:keyworker)

    result = described_class.fetch(prisoner, :keyworker, :oasys_assessment)
    expect(result.to_a).to eq([[:keyworker, :keyworker], [:oasys_assessment, :oasys]])
  end

  it 'raises an error for an unknown read before loading anything' do
    expect(KeyworkerService).not_to receive(:get_keyworker)

    expect { described_class.fetch(prisoner, :keyworker, :unknown) }.to raise_error(KeyError, /unknown/)
  end

  # Reads can run on other threads, so they mustn't use the database
  it 'makes no database queries from any read' do
    crn = prisoner.crn
    api_stubs = [
      stub_request(:get, "#{Rails.configuration.prison_alerts_api_host}/prisoners/#{offender_no}/alerts")
        .to_return(body: { content: [] }.to_json),
      stub_specific_community_offender(crn),
      stub_risk_and_needs(crn),
      stub_oasys_assessments(offender_no),
      stub_keyworker(offender_no),
    ]
    queries = Concurrent::Array.new

    ActiveSupport::Notifications.subscribed(->(*, payload) { queries << payload[:sql] }, 'sql.active_record') do
      described_class.fetch(prisoner, :alerts, :mappa, :rosh, :oasys_assessment, :keyworker)
    end

    expect(api_stubs).to all(have_been_requested)
    expect(queries).to be_empty
  end
end
