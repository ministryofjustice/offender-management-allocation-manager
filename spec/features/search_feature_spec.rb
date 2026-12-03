feature 'Search for offenders' do
  let(:prison_code) { 'LEI' }

  before do
    prison = create(:prison, code: prison_code)
    pom = build(:pom, firstName: 'John', lastName: 'Smith')

    stub_onboarded_poms(prison, [pom])
    stub_pom_user(pom)
    stub_signin_spo(build(:homd, firstName: 'Jane', lastName: 'Smith'))

    offenders = [
      build(:nomis_offender, prisonId: prison.code, prisonerNumber: 'T0000AA', firstName: 'John', lastName: 'Doe'),
      build(:nomis_offender, prisonId: prison.code, prisonerNumber: 'T0000AB', firstName: 'John', lastName: 'Smith'),
      build(:nomis_offender, prisonId: prison.code, prisonerNumber: 'T0000AC', firstName: 'Jane', lastName: 'Doe'),
      build(:nomis_offender, prisonId: prison.code, prisonerNumber: 'T0000AD', firstName: 'Jane', lastName: 'Smith'),
      build(:nomis_offender, prisonId: prison.code, prisonerNumber: 'T0000AE', firstName: 'Test', lastName: 'Person')
    ]

    offenders.each { stub_keyworker(it[:prisonerNumber]) }

    stub_offenders_for_prison(prison.code, offenders)
  end

  it 'searches from the dashboard' do
    visit root_path
    fill_in 'Find a case', with: 'John'
    click_on 'Search'

    expect(page).to have_current_path(search_prison_prisoners_path(prison_code), ignore_query: true)
    expect(all('[aria-label="Prisoner name"]').map(&:text)).to eq(['Doe, John T0000AA', 'Smith, John T0000AB'])
  end

  it 'shows the total number of matches on the second page' do
    allow(Kaminari.config).to receive(:default_per_page).and_return(1)
    visit search_prison_prisoners_path(prison_code, q: 'John', page: 2)

    expect(page).to have_css('h1', text: '2 results for ‘John’')
    expect(page).to have_css('tbody tr', count: 1, text: 'Smith, John')
  end

  {
    'HOMD' => [SsoIdentity::SPO_ROLE],
    'HOMD and POM' => [SsoIdentity::SPO_ROLE, SsoIdentity::POM_ROLE],
    'POM only' => [SsoIdentity::POM_ROLE],
  }.each do |role_name, roles|
    context "when signed in with #{role_name} roles" do
      [false, true].each do |has_caseload|
        it "uses consistent actions #{has_caseload ? 'with' : 'without'} a caseload" do
          staff_id = 485_926
          mock_sso_response('MOIC_POM', roles, [prison_code], staff_id)
          stub_user('MOIC_POM', staff_id)
          stub_pom(build(:pom, staffId: staff_id, firstName: 'John', lastName: 'Smith'))

          create(:case_information, offender: build(:offender, nomis_offender_id: 'T0000AA'))
          create(:allocation_history, nomis_offender_id: 'T0000AC', prison: prison_code,
                                      primary_pom_name: 'Smith, John', created_by_name: 'Jane Smith',
                                      primary_pom_nomis_id: has_caseload ? staff_id : 123_456)
          create(:case_information, :without_rosh, offender: build(:offender, nomis_offender_id: 'T0000AD'))
          create(:allocation_history, :release, nomis_offender_id: 'T0000AD', prison: prison_code, created_by_name: 'Jane Smith')
          create(:case_information, offender: build(:offender, nomis_offender_id: 'T0000AE'))
          create(:allocation_history, nomis_offender_id: 'T0000AE', prison: prison_code,
                                      created_by_name: 'Jane Smith',
                                      primary_pom_name: 'Smith, John', secondary_pom_name: has_caseload ? 'Smith, Jane' : nil,
                                      primary_pom_nomis_id: 123_456, secondary_pom_nomis_id: has_caseload ? staff_id : nil)

          expect(SignificantChanges).not_to receive(:for)
          visit search_prison_prisoners_path(prison_code, q: 'T0000')

          expect(page).to have_css('tbody tr', count: 5)
          expect(page).to have_css('#caseload-results', count: has_caseload ? 1 : 0)
          expect(page).to have_no_css('tbody td:not([aria-label="Action"]) a')

          expected_actions = if roles.include?(SsoIdentity::SPO_ROLE)
                               {
                                 'T0000AA' => ['Allocate', prison_prisoner_review_case_details_path(prison_code, 'T0000AA')],
                                 'T0000AB' => ['Add missing details', new_prison_prisoner_case_information_path(prison_code, 'T0000AB')],
                                 'T0000AC' => ['View allocation information', prison_prisoner_allocation_path(prison_code, 'T0000AC')],
                                 'T0000AD' => ['Add missing details', new_prison_prisoner_case_information_path(prison_code, 'T0000AD')],
                                 'T0000AE' => ['View allocation information', prison_prisoner_allocation_path(prison_code, 'T0000AE')],
                               }
                             else
                               %w[T0000AA T0000AB T0000AC T0000AD T0000AE].index_with do |offender_no|
                                 ['View case', prison_prisoner_path(prison_code, offender_no)]
                               end
                             end

          expected_actions.each do |offender_no, (label, path)|
            within('tr', text: offender_no) do
              within('[aria-label="Action"]') do
                expect(page).to have_css('a', count: 1)
                expect(page).to have_link(label, href: path, exact_text: true)
              end
            end
          end

          if roles == [SsoIdentity::POM_ROLE] && !has_caseload
            within('tr', text: 'T0000AB') { click_link 'View case' }
            expect(page).to have_current_path(prison_prisoner_path(prison_code, 'T0000AB'))
            expect(page).to have_css('h1', text: 'Smith, John')
          end
        end
      end
    end
  end

  it 'requires at least 3 characters' do
    visit root_path
    fill_in 'Find a case', with: 'Ja'
    click_on 'Search'

    expect(page).to have_css('.govuk-error-message', text: 'Enter at least 3 characters')
    expect(page).to have_css('h1', text: '0 results for ‘Ja’')
    expect(page).to have_field('Find a case', with: 'Ja')
    expect(page).to have_text('Search again')
    expect(page).to have_no_css('[aria-label="Prisoner name"]')
  end

  it 'accepts searches of exactly 25 characters' do
    query = 'a' * 25
    visit root_path
    fill_in 'Find a case', with: query
    click_on 'Search'

    expect(page).to have_current_path(search_prison_prisoners_path(prison_code), ignore_query: true)
    expect(page).to have_no_css('.govuk-error-message')
    expect(page).to have_css('h1', text: "0 results for ‘#{query}’")
  end

  it 'rejects searches of 26 characters' do
    query = 'a' * 26
    visit root_path
    fill_in 'Find a case', with: query
    click_on 'Search'

    expect(page).to have_css('.govuk-error-message', text: 'Enter 25 characters or fewer')
    expect(page).to have_field('Find a case', with: query)
    expect(page).to have_no_css('[aria-label="Prisoner name"]')
  end
end
