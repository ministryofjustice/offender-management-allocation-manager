# frozen_string_literal: true

require "rails_helper"

feature "view an offender's allocation information" do
  let(:prison) { create(:prison, code: 'LEI') }
  let(:pom) { build(:pom, :probation_officer, staffId: 485_636, firstName: 'Test', lastName: 'Probationpom') }
  let(:offender_no) { 'G4273GI' }
  let(:offender) { build(:stubbed_offender, nomis_id: offender_no, first_name: 'Testfirst', last_name: 'Testoffender', responsibility:) }
  let(:responsibility) { :pom }

  before do
    stub_signin_spo(build(:homd), [prison.code])
    stub_onboarded_poms(prison, [pom])
    stub_offenders_for_prison(prison.code, [offender])
    @allocation = create(:allocation_history, nomis_offender_id: offender_no, primary_pom_nomis_id: pom.staff_id,
                                              primary_pom_name: pom.full_name_ordered, prison: prison.code)
    stub_keyworker(offender_no)
  end

  def visit_allocation_information
    visit prison_prisoner_allocation_path(prison.code, prisoner_id: offender_no)
    expect(page).to have_css('h1', text: 'Allocation information')
  end

  it 'shows the prisoner, POM and keyworker details' do
    visit_allocation_information

    expect(value_for_row('Name')).to have_text('Testoffender, Testfirst')
    expect(page).to have_css('#primary-pom', text: 'Test Probationpom')
    expect(value_for_row('Keyworker')).to have_text('John Smith')
  end

  it 'shows when a keyworker has not been assigned' do
    stub_request(:get, "#{ApiHelper::KEYWORKER_API_HOST}/prisoners/#{offender_no}/allocations/current")
      .to_return(body: { allocations: [] }.to_json)

    visit_allocation_information

    expect(value_for_row('Keyworker')).to have_text('None assigned')
  end

  it 'shows when keyworker information is unavailable' do
    allow(HmppsApi::KeyworkerApi).to receive(:get_keyworker).with(offender_no).and_return(nil)

    visit_allocation_information

    expect(value_for_row('Keyworker')).to have_text('Data not available')
  end

  it 'shows the custody responsibility and POM role' do
    visit_allocation_information

    expect(value_for_row('Current responsibility')).to have_text('Custody')
    expect(value_for_row('POM role')).to have_text('Responsible')
    expect(page).to have_css('#prisoner-case-type', text: 'Determinate')
  end

  context 'when the community team is responsible' do
    let(:responsibility) { :com }

    it 'shows the community responsibility and supporting POM role' do
      visit_allocation_information

      expect(value_for_row('Current responsibility')).to have_text('Community')
      expect(value_for_row('POM role')).to have_text('Supporting')
    end
  end

  it "links to the prisoner's DPS profile" do
    visit_allocation_information

    link = find_link('View DPS Profile')
    expect(link[:target]).to eq('_blank')
    expect(link[:href]).to include("offenders/#{offender_no}/quick-look")
  end

  it 'links to the co-working allocation journey' do
    visit_allocation_information

    within '#co-working-pom' do
      expect(page).to have_link('Allocate',
                                href: prison_prisoner_review_case_details_path(prison.code, offender_no, coworking: true))
    end
  end

  it 'links to the allocation history' do
    visit_allocation_information

    within row_containing('Allocation history') do
      expect(page).to have_link('View', href: history_prison_prisoner_allocation_path(prison.code, offender_no))
      expect(page).to have_text("POM allocated - #{@allocation.created_at.in_time_zone.strftime('%d/%m/%Y')}")
    end
  end
end
