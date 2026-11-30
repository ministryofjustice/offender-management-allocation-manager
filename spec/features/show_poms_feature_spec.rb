require "rails_helper"

feature "get poms list" do
  let(:prison) { create(:prison, code: 'LEI') }
  let(:offender) { build(:stubbed_offender, nomis_id: 'G1247VX', first_name: 'Testfirst', last_name: 'Testoffender') }
  let(:sorted_offenders) do
    [
      build(:stubbed_offender, nomis_id: 'G7806VO', first_name: 'Testfirst', last_name: 'Testalpha', responsibility: :com),
      build(:stubbed_offender, nomis_id: 'G2911GD', first_name: 'Testsecond', last_name: 'Testbeta', responsibility: :com),
      build(:stubbed_offender, nomis_id: 'G4328GK', first_name: 'Testthird', last_name: 'Testgamma', responsibility: :com)
    ]
  end

  # NOMIS Staff ID of the POM called "Moic Pom"
  let(:moic_pom_id) { 485_926 }
  let(:active_probation_pom) { build(:pom, :probation_officer, staffId: 485_925, firstName: 'Probation', lastName: 'Pom') }
  let(:moic_pom) { build(:pom, :prison_officer, staffId: moic_pom_id, firstName: 'Moic', lastName: 'Pom') }
  let(:inactive_pom) { build(:pom, :prison_officer, staffId: 485_927, firstName: 'Inactive', lastName: 'Pom') }

  before do
    stub_signin_spo(moic_pom)
    stub_onboarded_poms(prison, [active_probation_pom, moic_pom, inactive_pom])
    stub_offenders_for_prison(prison.code, [offender] + sorted_offenders)
    PomDetail.find_by!(prison_code: 'LEI', nomis_staff_id: inactive_pom.staff_id).inactive!
  end

  it "shows the page" do
    visit prison_poms_path('LEI')

    # shows 3 tabs - probation, prison and inactive
    expect(page).to have_css(".govuk-tabs__list-item", count: 3)
    expect(page).to have_text("Probation POMs")
    expect(page).to have_text("Prison POMs")
    expect(page).to have_text("Away from work")
  end

  it "shows a newly allocated case on the POM's caseload" do
    visit prison_prisoner_staff_index_path('LEI', offender.fetch(:prisonerNumber))

    within "#pom-#{moic_pom_id}" do
      click_link 'Moic Pom'
    end

    find("input[type='checkbox'][value='continuity']", visible: :all).check
    click_on 'Continue'
    expect(page).to have_css('h1', text: "Check allocation details for Testfirst Testoffender")

    click_button 'Complete allocation'

    visit prison_pom_path('LEI', moic_pom_id)
    click_link 'Caseload'

    expect(page).to have_css("#all-cases .offender_row_0", count: 1)
    expect(page).to have_no_css("#all-cases .offender_row_1")
    expect(page).to have_text(offender.fetch(:prisonerNumber))
  end

  it "allows viewing a POM", :js do
    visit prison_pom_path('LEI', moic_pom_id)

    expect(page).to have_text("Moic Pom")
    expect(page).to have_text("Caseload")

    # click through the 'Total cases' link and make sure we arrive
    expect(page).to have_no_text "Allocation date"
    first('.card__heading--large').click
    expect(page).to have_text "All cases (0)"
  end

  describe 'sorting' do
    before do
      %w[G7806VO G2911GD].each do |offender_id|
        create(:allocation_history, prison: 'LEI', nomis_offender_id: offender_id, primary_pom_nomis_id: moic_pom_id)
      end
    end

    it 'can sort' do
      visit "/prisons/LEI/poms/#{moic_pom_id}"

      expect(page).to have_text("Moic Pom")
      click_link 'Caseload'
      expect(page).to have_text("Caseload")
      expect(page).to have_css('#all-cases .app-sort-arrow', count: 1)

      check_for_order = lambda { |names|
        row0 = page.find(:css, '#all-cases .offender_row_0')
        row1 = page.find(:css, '#all-cases .offender_row_1')

        within row0 do
          expect(page).to have_text(names[0])
        end

        within row1 do
          expect(page).to have_text(names[1])
        end
      }

      check_for_order.call(['Testalpha, Testfirst', 'Testbeta, Testsecond'])
      find_by_id('all-cases').click_link('Case')
      check_for_order.call(['Testbeta, Testsecond', 'Testalpha, Testfirst'])
    end

    describe 'sorting by role' do
      before do
        create(:allocation_history, prison: 'LEI', nomis_offender_id: 'G4328GK',
                                    primary_pom_nomis_id: 123_456, secondary_pom_nomis_id: moic_pom_id)

        visit "/prisons/LEI/poms/#{moic_pom_id}"
        click_link 'Caseload'
      end

      it 'can sort' do
        find_by_id('all-cases').click_link 'Role'
        expect(all('#all-cases td[aria-label=Role]').map(&:text).uniq).to eq(['Co-working', 'Supporting'])
        find_by_id('all-cases').click_link 'Role'
        expect(all('#all-cases td[aria-label=Role]').map(&:text).uniq).to eq(['Supporting', 'Co-working'])
      end
    end
  end

  it "allows editing a POM" do
    visit "/prisons/LEI/poms/#{moic_pom_id}/edit"

    expect(page).to have_css(".govuk-button", count: 1)
    expect(page).to have_text("Edit profile")

    within('fieldset', text: 'Select working pattern') do
      expect(page).to have_field('Full time', type: 'radio')
      expect(page).to have_field('Part time', type: 'radio')
    end

    expect(page).to have_field('edit_pom[working_pattern]', type: 'radio', count: 9, visible: :all)

    within('fieldset', text: 'Select status') do
      expect(page).to have_css(".govuk-radios__item", count: 4)
      expect(page).to have_text("Available for new cases")
      expect(page).to have_text("Unavailable for new cases")
      expect(page).to have_text("Away from work")
      expect(page).to have_text("No longer at")
    end
  end
end
