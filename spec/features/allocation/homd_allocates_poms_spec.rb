describe 'HOMD allocates cases to POMS' do
  let(:prison) { create(:prison, code: 'LEI') }

  let(:offender) { build(:stubbed_offender, nomis_id: 'G1234AB', responsibility: :pom, first_name: 'Allocatable', last_name: 'Offender', tier: 'A') }

  let(:poms) do
    [
      build(:pom, :probation_officer, staffId: 1234, firstName: 'Probation', lastName: 'Pom'),
      build(:pom, :prison_officer, staffId: 9876, firstName: 'Prison', lastName: 'Pom'),
    ]
  end

  before do
    stub_bank_holidays
    stub_signin_spo(build(:homd))
    stub_onboarded_poms(prison, poms)
    stub_offenders_for_prison(prison.code, [offender])
  end

  specify 'HOMD allocates the recommended POM to a case' do
    when_i_allocate_recommended_pom poms.first.full_name_ordered, to_case: "Offender, Allocatable"

    visit unallocated_prison_prisoners_path(prison)
    expect(page).to have_css('h2', text: 'Make allocations')
    expect(page).to have_no_text('Offender, Allocatable')

    visit prison_show_pom_tab_path(prison, 1234, 'caseload')
    expect(page).to have_text('Offender, Allocatable')
  end

  specify 'HOMD overrides the recommendation and allocates a different type of POM to a case' do
    when_i_override_recommendation_and_allocate poms.last.full_name_ordered,
                                                to_case: "Offender, Allocatable",
                                                with_override_reason: :continuity

    expect(AllocationHistory.find_by!(nomis_offender_id: 'G1234AB').override_reasons).to include('continuity')

    visit unallocated_prison_prisoners_path(prison)
    expect(page).to have_css('h2', text: 'Make allocations')
    expect(page).to have_no_text('Offender, Allocatable')

    visit prison_show_pom_tab_path(prison, 9876, 'caseload')
    expect(page).to have_text('Offender, Allocatable')
  end

  specify 'HOMD must choose an override reason before allocating a different type of POM to a case' do
    visit unallocated_prison_prisoners_path(prison)

    within('tr', text: 'G1234AB') { click_on 'Offender, Allocatable' }
    click_on 'Choose POM', match: :first
    click_link poms.last.full_name_ordered
    click_on 'Continue'

    within('.govuk-error-summary') do
      expect(page).to have_text('Select at least one reason')
    end
  end

  specify 'HOMD compares staff workloads before allocating a POM to a case' do
    alloc1 = build(:stubbed_offender, nomis_id: 'G1234XX', responsibility: :pom, tier: 'A', first_name: 'PrisPom', last_name: 'Off1')
    create(:allocation_history, nomis_offender_id: 'G1234XX', primary_pom_nomis_id: 9876, primary_pom_name: 'Prison Pom', prison: prison.code)
    alloc2 = build(:stubbed_offender, nomis_id: 'G1234YY', responsibility: :com, tier: 'B', first_name: 'PrisPom', last_name: 'Off2')
    create(:allocation_history, nomis_offender_id: 'G1234YY', primary_pom_nomis_id: 9876, primary_pom_name: 'Prison Pom', prison: prison.code)
    alloc3 = build(:stubbed_offender, nomis_id: 'G1234ZZ', responsibility: :com, tier: 'C', first_name: 'ProbPom', last_name: 'Off1')
    create(:allocation_history, nomis_offender_id: 'G1234ZZ', primary_pom_nomis_id: 1234, primary_pom_name: 'Probation Pom', prison: prison.code)
    stub_offenders_for_prison(prison.code, [offender, alloc1, alloc2, alloc3])

    visit unallocated_prison_prisoners_path(prison)
    click_on 'Offender, Allocatable'
    click_on 'Choose POM', match: :first
    find_by_id('pom-select-1234').check
    find_by_id('pom-select-9876').check
    click_on 'Compare workloads'

    expect(page).to have_text('Compare POMs for Allocatable Offender')

    # The shared sortable table starts by sorting on POM name, so submitted compare rows follow that order.
    workload_data_points = all('.pom-data').map(&:text)
    expect(workload_data_points[0]).to include('Prison Pom')
    expect(workload_data_points[2]).to include('Responsible: 1 Supporting: 1 Co-working: 0')
    expect(workload_data_points[4]).to include('Tier A: 1 Tier B: 1 Tier C: 0 Tier D: 0')
    expect(workload_data_points[6]).to include("Current workload\n2\nallocations in last 7 days")

    expect(workload_data_points[1]).to include('Probation Pom')
    expect(workload_data_points[3]).to include('Responsible: 0 Supporting: 1 Co-working: 0')
    expect(workload_data_points[5]).to include('Tier A: 0 Tier B: 0 Tier C: 1 Tier D: 0')
    expect(workload_data_points[7]).to include("Current workload\n1\nallocation in last 7 days")
  end

  specify 'HOMD reallocates an allocated case' do
    create(:allocation_history, nomis_offender_id: 'G1234AB', primary_pom_nomis_id: 9876, primary_pom_name: 'Prison Pom', prison: prison.code)

    visit allocated_prison_prisoners_path(prison)
    click_on 'Offender, Allocatable'
    within('tr', text: 'POM Prison Pom') { click_on 'Reallocate' }
    click_on 'Choose POM', match: :first
    click_link poms.first.full_name_ordered
    click_on 'Complete allocation'

    visit prison_show_pom_tab_path(prison, 1234, 'caseload')
    expect(page).to have_text('Offender, Allocatable')
  end

  specify 'HOMD does not see current primary or co-working POMs when selecting a new POM' do
    extra_pom = build(:pom, :prison_officer, staffId: 2222, firstName: 'Extra', lastName: 'Pom')
    stub_onboarded_poms(prison, poms + [extra_pom])

    create(
      :allocation_history,
      nomis_offender_id: 'G1234AB',
      primary_pom_nomis_id: 1234,
      primary_pom_name: 'Probation Pom',
      secondary_pom_nomis_id: 9876,
      secondary_pom_name: 'Prison Pom',
      prison: prison.code
    )

    visit allocated_prison_prisoners_path(prison)
    click_on 'Offender, Allocatable'
    within('tr', text: 'POM Probation Pom') { click_on 'Reallocate' }
    click_on 'Choose POM', match: :first

    expect(page).to have_text('Extra Pom')
    expect(page).to have_no_css('#pom-1234')
    expect(page).to have_no_css('#pom-9876')
  end

  def when_i_allocate_recommended_pom(pom_name, to_case:)
    visit unallocated_prison_prisoners_path(prison)

    within('tr', text: 'G1234AB') { click_on to_case }
    click_on 'Choose POM', match: :first
    click_link pom_name

    yield if block_given?

    click_on 'Complete allocation'
  end

  def when_i_override_recommendation_and_allocate(pom_name, to_case:, with_override_reason:)
    when_i_allocate_recommended_pom(pom_name, to_case:) do
      find("input[type='checkbox'][value='#{with_override_reason}']", visible: :all).check
      click_on 'Continue'
    end
  end
end
