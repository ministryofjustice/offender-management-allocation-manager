require 'rails_helper'

RSpec.describe PrisonersController, type: :controller do
  include_context 'with HMPPS audit event capture'

  context 'with a womens prison' do
    let(:prison) { create(:womens_prison) }

    before do
      stub_offenders_for_prison(prison.code, offenders)
      stub_poms(prison.code, [])
      stub_sso_data(prison.code)
    end

    describe 'buckets' do
      before do
        create(:case_information, offender: build(:offender, nomis_offender_id: offender_with_case_info_but_no_complexity_level.fetch(:prisonerNumber)))
        create(:case_information, offender: build(:offender, nomis_offender_id: offender_with_complexity_level_and_case_info.fetch(:prisonerNumber)))

        create(:case_information, offender: build(:offender, nomis_offender_id: allocated_offender_one.fetch(:prisonerNumber)))
        create(:allocation_history, nomis_offender_id: allocated_offender_one.fetch(:prisonerNumber), prison: prison.code)
        create(:case_information, :without_rosh, offender: build(:offender, nomis_offender_id: allocated_offender_two.fetch(:prisonerNumber)))
        create(:allocation_history, nomis_offender_id: allocated_offender_two.fetch(:prisonerNumber), prison: prison.code)
      end

      let(:offender_with_case_info_but_no_complexity_level) { build(:nomis_offender, complexityLevel: nil) }
      let(:offender_with_no_case_info_and_no_complexity_level) { build(:nomis_offender, complexityLevel: nil) }
      let(:offender_with_complexity_level_but_no_case_info) { build(:nomis_offender, complexityLevel: 'medium') }
      let(:offender_with_complexity_level_and_case_info) { build(:nomis_offender, complexityLevel: 'medium') }
      let(:allocated_offender_one) { build(:nomis_offender) }
      let(:allocated_offender_two) { build(:nomis_offender) }

      let(:offenders) do
        [offender_with_case_info_but_no_complexity_level,
         offender_with_complexity_level_but_no_case_info,
         offender_with_no_case_info_and_no_complexity_level,
         offender_with_complexity_level_and_case_info,
         allocated_offender_one,
         allocated_offender_two,
        ]
      end
      let(:missing_info_offenders) do
        [offender_with_case_info_but_no_complexity_level,
         offender_with_complexity_level_but_no_case_info,
         offender_with_no_case_info_and_no_complexity_level]
      end
      let(:allocated_offenders) do
        [allocated_offender_one,
         allocated_offender_two]
      end
      let(:unallocated_offenders) { [offender_with_complexity_level_and_case_info] }

      it 'gives you the total count for each bucket and the offenders in the missing info bucket' do
        get :missing_information, params: { prison_id: prison.code }
        expect(response).to be_successful
        expect(assigns(:offenders).map(&:offender_no)).to match_array(missing_info_offenders.map { |o| o.fetch(:prisonerNumber) })
        expect(hmpps_audit_events).to have_recorded_event('VIEW_PRISONERS_MISSING_INFORMATION_LIST', subject_type: 'NOT_APPLICABLE', subject_id: nil)
        expect(hmpps_audit_events.last[:details]).to eq(
          'prisonId' => prison.code,
          'results' => { 'resultCount' => 3, 'returnedSubjectIds' => assigns(:offenders).map(&:offender_no) }
        )
        check_bucket_counts
      end

      it 'gives you the total count for each bucket and the offenders in the allocated bucket' do
        get :allocated, params: { prison_id: prison.code }
        expect(response).to be_successful

        expect(assigns(:offenders).map(&:offender_no)).to match_array(allocated_offenders.map { |o| o.fetch(:prisonerNumber) })
        expect(hmpps_audit_events).to have_recorded_event('VIEW_ALLOCATED_PRISONERS_LIST', subject_type: 'NOT_APPLICABLE', subject_id: nil)
        expect(hmpps_audit_events.last[:details]['results']).to eq(
          'resultCount' => 2, 'returnedSubjectIds' => assigns(:offenders).map(&:offender_no)
        )
        check_bucket_counts
      end

      it 'gives you the total count for each bucket and the offenders in the unallocated bucket' do
        get :unallocated, params: { prison_id: prison.code }
        expect(response).to be_successful

        expect(assigns(:offenders).map(&:offender_no)).to match_array(unallocated_offenders.map { |o| o.fetch(:prisonerNumber) })
        expect(hmpps_audit_events).to have_recorded_event('VIEW_UNALLOCATED_PRISONERS_LIST', subject_type: 'NOT_APPLICABLE', subject_id: nil)
        expect(hmpps_audit_events.last[:details]['results']).to eq(
          'resultCount' => 1, 'returnedSubjectIds' => assigns(:offenders).map(&:offender_no)
        )
        check_bucket_counts
      end

      describe 'review allocations' do
        let(:review_today) { Time.zone.local(2026, 9, 10, 12) }

        let(:allocated_pom) do
          instance_double(PomWrapper, staff_id: 485_926, position: RecommendationService::PRISON_POM)
        end

        before do
          travel_to(review_today)
          AllocationHistory.where(nomis_offender_id: allocated_offenders.map { it.fetch(:prisonerNumber) })
            .update_all(primary_pom_allocated_at: review_today - 9.days)
          allow_any_instance_of(Prison).to receive(:get_list_of_poms).and_return([allocated_pom])
        end

        def tier_change(offender, from:, to:, at:)
          PaperTrail::Version.create!(item_type: 'CaseInformation', item_id: 1, event: 'update',
                                      nomis_offender_id: offender.fetch(:prisonerNumber), created_at: at,
                                      object_changes: YAML.dump('tier' => [from, to]))
        end

        it 'only includes allocated offenders with a significant change since allocation' do
          tier_change(allocated_offender_one, from: 'B', to: 'A', at: review_today - 1.day)

          get :review_allocations, params: { prison_id: prison.code }
          expect(response).to be_successful

          expect(assigns(:offenders).map(&:offender_no)).to eq([allocated_offender_one.fetch(:prisonerNumber)])
          expect(assigns(:offenders)).not_to respond_to(:total_pages)
          expect(hmpps_audit_events).to have_recorded_event('VIEW_ALLOCATION_REVIEWS_LIST', subject_type: 'NOT_APPLICABLE', subject_id: nil)
          expect(hmpps_audit_events.last[:details]['results']).to eq(
            'resultCount' => 1, 'returnedSubjectIds' => [allocated_offender_one.fetch(:prisonerNumber)]
          )
          check_bucket_counts
        end

        context 'when rendering the page' do
          render_views

          let(:page) { Capybara.string(response.body) }
          let(:tab) { page.find('.moj-sub-navigation__link', text: 'Review allocations') }

          it 'shows the cases to review and a count on the tab' do
            tier_change(allocated_offender_one, from: 'B', to: 'A', at: review_today - 1.day)

            get :review_allocations, params: { prison_id: prison.code }

            expect(tab).to have_css('.moj-notification-badge--red', text: '1')
            expect(page).to have_css('#review-allocations-cases tbody tr', count: 1)
            expect(page).to have_link(
              href: prison_prisoner_review_changes_path(prison.code, allocated_offender_one.fetch(:prisonerNumber))
            )
            expect(page).to have_text('in the last 30 calendar days')
            expect(page).to have_no_text('No allocations to review')
          end

          it 'shows an empty-state message and a plain zero count on the tab when there is nothing to review' do
            get :review_allocations, params: { prison_id: prison.code }

            expect(tab).to have_no_css('.moj-notification-badge')
            expect(tab).to have_text('Review allocations (0)', normalize_ws: true, exact: true)
            expect(page).to have_no_css('#review-allocations-cases')
            expect(page).to have_css('p.govuk-body', text: 'No allocations to review', exact_text: true)
            expect(hmpps_audit_events.last[:details]['results']).to eq('resultCount' => 0, 'returnedSubjectIds' => [])
          end

          it 'shows the latest allocation once, after returning from a reallocation' do
            session[:latest_allocation_details] = %i[
              active_alerts last_oasys_completed handover_completion_date ldu_name ldu_email com_name com_email
            ].index_with('Unknown').merge(
              offender_name: 'John Smith', prisoner_number: 'A1234BC', pom_name: 'Jane Doe',
              prev_pom_name: 'Bob Brown', co_working_pom_name: nil, pom_role: 'Responsible', additional_notes: nil
            )

            get :review_allocations, params: { prison_id: prison.code }

            expect(page).to have_css('.moj-banner--success .message', text: 'John Smith allocated to Jane Doe')
            expect(session).not_to have_key(:latest_allocation_details)
          end
        end

        context 'when the significant changes cannot be loaded' do
          before { allow(SignificantChanges).to receive(:for).and_raise(StandardError, 'boom') }

          it 'still renders the other tabs, with nothing to review' do
            get :allocated, params: { prison_id: prison.code }

            expect(response).to be_successful
            expect(assigns(:review_allocations)).to eq([])
          end

          it 'raises the error on the review page' do
            expect { get :review_allocations, params: { prison_id: prison.code } }.to raise_error(StandardError, 'boom')
          end
        end

        describe '#review_changes' do
          let(:offender_no) { allocated_offender_one.fetch(:prisonerNumber) }

          before do
            tier_change(allocated_offender_one, from: 'B', to: 'A', at: review_today - 1.day)
          end

          it 'loads only the selected case and presents its outstanding changes, most recent first' do
            tier_change(allocated_offender_two, from: 'B', to: 'A', at: review_today - 2.days)
            PaperTrail::Version.create!(item_type: 'CaseInformation', item_id: 1, event: 'update',
                                        nomis_offender_id: offender_no, created_at: review_today - 1.hour,
                                        object_changes: YAML.dump('rosh_level' => %w[LOW HIGH]))

            get :review_changes, params: { prison_id: prison.code, prisoner_id: offender_no }

            expect(response).to be_successful
            expect(assigns(:prisoner).offender_no).to eq(offender_no)
            expect(assigns(:changes).map(&:type)).to eq([:rosh, :tier])
            expect(assigns(:changes).first).to be_a(SignificantChanges::ChangePresenter)
            expect(response).to render_template(:review_changes)
            expect(hmpps_audit_events).to have_recorded_event('VIEW_ALLOCATION_SIGNIFICANT_CHANGES', subject_type: 'PRISONER_ID', subject_id: offender_no)
          end

          it 'returns to the list when the case no longer has qualifying changes' do
            tier_change(allocated_offender_one, from: 'A', to: 'B', at: review_today)

            get :review_changes, params: { prison_id: prison.code, prisoner_id: offender_no }

            expect(response).to redirect_to(review_allocations_prison_prisoners_path(prison))
            expect(hmpps_audit_events).to have_recorded_event('VIEW_ALLOCATION_SIGNIFICANT_CHANGES', outcome: 'FAILURE', subject_id: offender_no)
          end

          it 'does not show an unallocated case' do
            get :review_changes, params: { prison_id: prison.code, prisoner_id: unallocated_offenders.first.fetch(:prisonerNumber) }

            expect(response).to redirect_to('/404')
          end

          it 'requires a HOMD or SPO role' do
            allow(controller).to receive(:current_user_is_spo?).and_return(false)

            get :review_changes, params: { prison_id: prison.code, prisoner_id: offender_no }

            expect(response).to redirect_to('/401')
          end
        end

        it 'sorts by working days since earliest change descending by default' do
          tier_change(allocated_offender_one, from: 'B', to: 'A', at: review_today - 2.days)
          tier_change(allocated_offender_two, from: 'A', to: 'B', at: review_today - 9.days)

          get :review_allocations, params: { prison_id: prison.code }

          expect(assigns(:offenders).map(&:offender_no))
            .to eq([allocated_offender_two, allocated_offender_one].map { it.fetch(:prisonerNumber) })
        end
      end

      def check_bucket_counts
        expect(assigns(:missing_info).size).to eq(3)
        expect(assigns(:allocated).size).to eq(2)
        expect(assigns(:unallocated).size).to eq(1)
      end
    end

    describe 'sorting' do
      let(:one_day_ago) { Time.zone.today - 1.day }
      let(:two_days_ago) { Time.zone.today - 2.days }
      let(:three_days_ago) { Time.zone.today - 3.days }
      let(:four_days_ago) { Time.zone.today - 4.days }

      let(:release_date_one) { Time.zone.today + 8.months }
      let(:release_date_two) { Time.zone.today + 9.months }
      let(:release_date_three) { Time.zone.today + 10.months }
      let(:release_date_four) { Time.zone.today + 11.months }

      let(:offenders) { [offender_c, offender_a, offender_b, offender_d] }
      let(:offenders_prisoner_name_ascending_order) { [offender_a, offender_b, offender_c, offender_d] }
      let(:offenders_awaiting_allocation_ascending_order) { [offender_b, offender_c, offender_a, offender_d] }

      let(:offender_a) do
        build(:nomis_offender,
              sentence: attributes_for(:sentence_detail,
                                       sentenceStartDate: three_days_ago,
                                       conditionalReleaseDate: release_date_four),
              lastName: 'Austin')
      end
      let(:offender_b) do
        build(:nomis_offender,
              sentence: attributes_for(:sentence_detail,
                                       sentenceStartDate: one_day_ago,
                                       conditionalReleaseDate: release_date_three),
              lastName: 'Blackburn')
      end
      let(:offender_c) do
        build(:nomis_offender,
              sentence: attributes_for(:sentence_detail,
                                       sentenceStartDate: two_days_ago,
                                       conditionalReleaseDate: nil),
              lastName: 'Carsley')
      end
      let(:offender_d) do
        build(:nomis_offender,
              sentence: attributes_for(:sentence_detail,
                                       sentenceStartDate: four_days_ago,
                                       conditionalReleaseDate: release_date_two),
              lastName: 'Darrel')
      end

      describe 'missing_information' do
        it 'sorts name by ascending order' do
          assert_sort_ascending(:missing_information, offenders_prisoner_name_ascending_order, 'last_name asc')
        end

        it 'sorts name by descending order' do
          assert_sort_descending(:missing_information, offenders_prisoner_name_ascending_order, 'last_name desc asc')
        end

        it 'sorts by waiting for allocation descending' do
          assert_sort_descending(:missing_information, offenders_awaiting_allocation_ascending_order, 'days_awaiting_allocation desc')
        end

        it 'sorts by waiting for allocation ascending' do
          assert_sort_ascending(:missing_information, offenders_awaiting_allocation_ascending_order, 'days_awaiting_allocation asc')
        end
      end

      describe 'unallocated' do
        before do
          create(:case_information, tier: 'D', offender: build(:offender, nomis_offender_id: offender_a.fetch(:prisonerNumber)))
          create(:case_information, tier: 'C', offender: build(:offender, nomis_offender_id: offender_b.fetch(:prisonerNumber)))
          create(:case_information, tier: 'B', offender: build(:offender, nomis_offender_id: offender_c.fetch(:prisonerNumber)))
          create(:case_information, tier: 'A', offender: build(:offender, nomis_offender_id: offender_d.fetch(:prisonerNumber)))

          allow(HmppsApi::ComplexityApi).to receive(:get_complexity).with(offender_a.fetch(:prisonerNumber)).and_return('medium')
          allow(HmppsApi::ComplexityApi).to receive(:get_complexity).with(offender_b.fetch(:prisonerNumber)).and_return('low')
          allow(HmppsApi::ComplexityApi).to receive(:get_complexity).with(offender_c.fetch(:prisonerNumber)).and_return('medium')
          allow(HmppsApi::ComplexityApi).to receive(:get_complexity).with(offender_d.fetch(:prisonerNumber)).and_return('high')

          create(:responsibility, nomis_offender_id: offender_c.fetch(:prisonerNumber), value: Responsibility::PROBATION)
          create(:responsibility, nomis_offender_id: offender_d.fetch(:prisonerNumber), value: Responsibility::PROBATION)
          create(:responsibility, nomis_offender_id: offender_a.fetch(:prisonerNumber), value: Responsibility::PRISON)
          create(:responsibility, nomis_offender_id: offender_b.fetch(:prisonerNumber), value: Responsibility::PRISON)
        end

        let(:offenders_earliest_release_date_ascending_order) { [offender_c, offender_d, offender_b, offender_a] }

        let(:offenders_tiers_ascending_order) { [offender_d, offender_c, offender_b, offender_a] }

        let(:offenders) { [offender_c, offender_a, offender_b, offender_d] }

        it 'sorts name by ascending order' do
          assert_sort_ascending(:unallocated, offenders_prisoner_name_ascending_order, 'last_name asc')
        end

        it 'sorts name by descending order' do
          assert_sort_descending(:unallocated, offenders_prisoner_name_ascending_order, 'last_name desc')
        end

        it 'sorts by tier ascending' do
          assert_sort_ascending(:unallocated, offenders_tiers_ascending_order, 'tier asc')
        end

        it 'sorts by tier descending' do
          assert_sort_descending(:unallocated, offenders_tiers_ascending_order, 'tier desc')
        end

        it 'sorts by earliest release date ascending' do
          assert_sort_ascending(:unallocated, offenders_earliest_release_date_ascending_order, 'earliest_release_date asc')
        end

        it 'sorts by earliest release date descending' do
          assert_sort_descending(:unallocated, offenders_earliest_release_date_ascending_order, 'earliest_release_date desc')
        end

        it 'sorts by case owner ascending' do
          get :unallocated, params: { prison_id: prison.code, sort: 'case_owner asc' } # Default direction is asc.
          expect(assigns(:offenders).map(&:case_owner)).to eq(["Community", "Community", "Custody", "Custody",])
        end

        it 'sorts by case owner descending' do
          get :unallocated, params: { prison_id: prison.code, sort: 'case_owner desc' } # Default direction is asc.
          expect(assigns(:offenders).map(&:case_owner)).to eq(["Custody", "Custody", "Community", "Community"])
        end

        it 'sorts by waiting for allocation ascending' do
          assert_sort_ascending(:unallocated, offenders_awaiting_allocation_ascending_order, 'days_awaiting_allocation asc')
        end

        it 'sorts by waiting for allocation descending' do
          assert_sort_descending(:unallocated, offenders_awaiting_allocation_ascending_order, 'days_awaiting_allocation desc')
        end
      end

      describe 'allocated' do
        before do
          create(:case_information, offender: build(:offender, nomis_offender_id: offender_a.fetch(:prisonerNumber)))
          create(:allocation_history, primary_pom_name: pom_one.full_name,  nomis_offender_id: offender_a.fetch(:prisonerNumber), prison: prison.code)
          create(:case_information, offender: build(:offender, nomis_offender_id: offender_b.fetch(:prisonerNumber)))
          create(:allocation_history, primary_pom_name: pom_two.full_name,  nomis_offender_id: offender_b.fetch(:prisonerNumber), prison: prison.code)
          create(:case_information, offender: build(:offender, nomis_offender_id: offender_c.fetch(:prisonerNumber)))
          create(:allocation_history, primary_pom_name: pom_three.full_name, nomis_offender_id: offender_c.fetch(:prisonerNumber), prison: prison.code)
          create(:case_information, offender: build(:offender, nomis_offender_id: offender_d.fetch(:prisonerNumber)))
          create(:allocation_history, primary_pom_name: pom_four.full_name,  nomis_offender_id: offender_d.fetch(:prisonerNumber), prison: prison.code)
        end

        let(:offenders) { [offender_c, offender_a, offender_b, offender_d] }
        let(:pom_one) { build(:pom, firstName: 'Olivia', lastName: 'Mann') }
        let(:pom_two) { build(:pom, firstName: 'Rachel', lastName: 'Borchard') }
        let(:pom_three) { build(:pom, firstName: 'Anna', lastName: 'Farmer') }
        let(:pom_four) { build(:pom, firstName: 'Sam', lastName: 'Northey') }

        it 'contains POM name' do
          get :allocated, params: { prison_id: prison.code } # Default direction is asc.
          expect(assigns(:offenders).map(&:formatted_pom_name)).to match_array(["Anna Farmer", "Olivia Mann", "Rachel Borchard", "Sam Northey"])
        end

        it 'sorts name by ascending order' do
          assert_sort_ascending(:allocated, offenders_prisoner_name_ascending_order, 'last_name asc')
        end

        it 'sorts name by descending order' do
          assert_sort_descending(:allocated, offenders_prisoner_name_ascending_order, 'last_name desc')
        end
      end

      def assert_sort_ascending(action, expected_result, sort_by)
        get action, params: { prison_id: prison.code, sort: sort_by } # Default direction is asc.
        expect(assigns(:offenders).map(&:offender_no)).to eq(expected_result.map { |o| o.fetch(:prisonerNumber) })
      end

      def assert_sort_descending(action, expected_result, sort_by)
        get action, params: { prison_id: prison.code, sort: sort_by } # Default direction is asc.
        expect(assigns(:offenders).map(&:offender_no)).to eq(expected_result.reverse.map { |o| o.fetch(:prisonerNumber) })
      end
    end
  end

  context 'with a mens prison' do
    let(:prison) { create(:prison).code }

    before do
      stub_sso_data(prison)
      stub_poms(prison, [])
    end

    context 'with 4 offenders' do
      let(:today_plus_10_days) { (Time.zone.today + 10.days).to_s }
      let(:today_plus_13_weeks) { (Time.zone.today + 13.weeks).to_s }

      before do
        offenders = [
          build(:nomis_offender,
                prisonerNumber: "G7514GW",
                imprisonmentStatus: "LR",
                lastName: 'SMITH',
                sentence: attributes_for(:sentence_detail, sentenceStartDate: "2011-01-20")),
          build(:nomis_offender, prisonerNumber: "G1234GY", imprisonmentStatus: "LIFE",
                                 lastName: 'Minate-Offender',
                                 sentence: attributes_for(:sentence_detail,
                                                          sentenceStartDate: "2009-02-08",
                                                          automaticReleaseDate: "2011-01-28")),
          build(:nomis_offender, prisonerNumber: "G1234VV",
                                 lastName: 'JONES',
                                 sentence: attributes_for(:sentence_detail,
                                                          sentenceStartDate: "2019-02-08",
                                                          automaticReleaseDate: today_plus_13_weeks)),
          build(:nomis_offender, prisonerNumber: "G4234GG",
                                 imprisonmentStatus: "SENT03",
                                 firstName: "Fourth", lastName: "Offender",
                                 sentence: attributes_for(:sentence_detail,
                                                          automaticReleaseDate: today_plus_10_days,
                                                          homeDetentionCurfewActualDate: today_plus_10_days,
                                                          sentenceStartDate: "2019-02-08",
                                                         ))
        ]
        create(:case_information, enhanced_resourcing: true, offender: build(:offender, nomis_offender_id: 'G4234GG'))

        stub_offenders_for_prison(prison, offenders)
      end

      context 'without new arrivals' do
        before do
          stub_request(:post, "#{ApiHelper::T3}/movements/offenders?latestOnly=false&movementTypes=TRN")
            .with(body: %w[G7514GW G1234GY G1234VV G4234GG].to_json)
            .to_return(body: [attributes_for(:movement, offenderNo: 'G7514GW', toAgency: prison, movementDate: Date.new(2018, 10, 1).to_s),
                              attributes_for(:movement, offenderNo: 'G1234VV', toAgency: prison, movementDate: Date.new(2018, 9, 1).to_s)].to_json)
        end

        it 'gets missing_information records' do
          get :missing_information, params: { prison_id: prison }
          # Expecting offender (2) to use sentenceStartDate as it is newer than last arrival date in prison
          off = assigns(:offenders).map { |o| [o.offender_no, Time.zone.today - o.days_awaiting_allocation] }.to_h
          expect(off).to eq("G1234GY" => Date.new(2009, 2, 8),
                            "G7514GW" => Date.new(2018, 10, 1),
                            "G1234VV" => Date.new(2019, 2, 8))
        end

        it 'sorts ascending by default' do
          get :missing_information, params: { prison_id: prison, sort: 'last_name' } # Default direction is asc.
          expect(assigns(:offenders).map(&:last_name)).to eq(%w[JONES Minate-Offender SMITH])
        end

        it 'sorts descending' do
          get :missing_information, params: { prison_id: prison, sort: 'last_name desc' }

          expect(assigns(:offenders).map(&:last_name)).to eq(%w[SMITH Minate-Offender JONES])
        end
      end
    end

    context 'when user is a POM' do
      let(:poms) do
        [
          build(:pom,
                firstName: 'Alice',
                position: RecommendationService::PRISON_POM,
                staffId: 1
               )
        ]
      end

      before do
        stub_poms(prison, poms)
        stub_signed_in_pom(prison, 1)
      end

      it 'is not visible' do
        get :missing_information, params: { prison_id: prison }
        expect(response).to redirect_to('/401')
        expect(hmpps_audit_events).to have_recorded_event('VIEW_PRISONERS_MISSING_INFORMATION_LIST', outcome: 'FAILURE')
        expect(hmpps_audit_events.last[:details]).to eq(
          'prisonId' => prison, 'failureReason' => 'User does not have access to this data'
        )
      end
    end

    context 'with enough offenders to page' do
      let(:offenders) { build_list(:nomis_offender, 120) }
      let(:moves) do
        offenders.map { |o| o.fetch(:prisonerNumber) }
      end
      let(:summary_offenders) { assigns(:offenders) }

      render_views

      before do
        stub_offenders_for_prison(prison, offenders)
        stub_request(:post, "#{ApiHelper::T3}/movements/offenders?latestOnly=false&movementTypes=TRN")
          .with(body: moves.to_json)
          .to_return(body: moves.map { |offender_no| attributes_for(:movement, offenderNo: offender_no, toAgency: prison, movementDate: Date.new(2018, 10, 1).to_s) }.to_json)
      end

      it 'gets page 1 by default' do
        get :missing_information, params: { prison_id: prison }

        expect(summary_offenders.size).to eq(50)
        expect(summary_offenders.current_page).to eq(1)
        expect(summary_offenders.total_pages).to eq(3)
      end

      it 'gets page 2' do
        get :missing_information, params: { prison_id: prison, page: 2 }

        expect(summary_offenders.size).to eq(50)
        expect(summary_offenders.current_page).to eq(2)
        expect(summary_offenders.total_pages).to eq(3)
      end

      it 'gets page 3' do
        get :missing_information, params: { prison_id: prison, page: 3 }

        expect(summary_offenders.size).to eq(20)
        expect(summary_offenders.current_page).to eq(3)
        expect(summary_offenders.total_pages).to eq(3)
        expect(hmpps_audit_events.last[:details]).to eq(
          'prisonId' => prison,
          'queryParams' => { 'page' => '3' },
          'results' => { 'resultCount' => 20, 'returnedSubjectIds' => summary_offenders.map(&:offender_no) }
        )
      end
    end

    context 'when sorting' do
      context 'with allocated offenders' do
        let(:prison) { create(:prison, code: 'BXI').code }

        it 'handles trying to sort by missing field for allocated offenders' do
          # Allocated offenders do have to have their prison_arrival_date even if they don't use it
          # because we now need it to calculate the totals.
          stub_request(:post, "#{ApiHelper::T3}/movements/offenders?latestOnly=false&movementTypes=TRN")
            .to_return(body: [].to_json)

          # When viewing allocated, cannot sort by days_awaiting_allocation as it is not available and is
          # meaningless in this context. We do not want to crash if passed a field that is not searchable
          # within a specific context.
          offender_id = 'G7514GW'
          offenders = [build(:nomis_offender, prisonerNumber: offender_id)]
          stub_offenders_for_prison(prison, offenders)

          create(:case_information, offender: build(:offender, nomis_offender_id: offender_id))
          create(:allocation_history, nomis_offender_id: offender_id, primary_pom_nomis_id: 234, prison: prison)

          get :allocated, params: { prison_id: prison, sort: 'days_awaiting_allocation asc' }
          expect(assigns(:offenders).count).to eq(1)
        end
      end

      context 'with unallocated offenders' do
        let(:today_plus_13_weeks) { (Time.zone.today + 13.weeks).to_s }
        let(:today_plus_7_weeks) { (Time.zone.today + 7.weeks).to_s }

        let(:offenders) do
          [

            build(:nomis_offender, prisonerNumber: "G7514GW", imprisonmentStatus: "LR"), # custody case
            build(:nomis_offender, prisonerNumber: "G1234VV", imprisonmentStatus: "SENT03",
                                   sentence: attributes_for(:sentence_detail, conditionalReleaseDate: today_plus_7_weeks)), # community case
            build(:nomis_offender, prisonerNumber: "G4234GG", imprisonmentStatus: "SENT03"), # custody case
            build(:nomis_offender, prisonerNumber: "G1234GY", imprisonmentStatus: "SENT03",
                                   sentence: attributes_for(:sentence_detail, sentenceStartDate: "2019-02-08",
                                                                              automaticReleaseDate: today_plus_13_weeks)) # community case
          ]
        end

        before do
          stub_request(:post, "#{ApiHelper::T3}/movements/offenders?latestOnly=false&movementTypes=TRN")
            .to_return(body: [].to_json)

          offenders.each do |offender|
            create(:case_information, offender: build(:offender, nomis_offender_id: offender.fetch(:prisonerNumber)))
          end
        end

        it 'sorts by case owner in ascending order with one handover date query' do
          stub_offenders_for_prison(prison, offenders)

          handover_queries = []
          subscriber = lambda do |event|
            sql = event.payload[:sql]
            handover_queries << sql if sql.include?('FROM "calculated_handover_dates"')
          end
          ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record') do
            get :unallocated, params: { prison_id: prison, sort: 'case_owner asc' }
          end

          expect(handover_queries.size).to eq(1)
          expect(assigns(:offenders).first.pom_supporting?).to eq(true)
          expect(assigns(:offenders).last.pom_responsible?).to eq(true)
        end

        it 'can sort by case owner in descending order' do
          stub_offenders_for_prison(prison, offenders)

          get :unallocated, params: { prison_id: prison, sort: 'case_owner desc' }
          expect(assigns(:offenders).first.pom_responsible?).to eq(true)
          expect(assigns(:offenders).last.pom_supporting?).to eq(true)
        end
      end
    end

    describe '#search' do
      let(:nomis_staff_id) { 485_926 }

      let(:poms) do
        [
          build(:pom,
                firstName: 'Alice',
                lastName: 'Ward',
                position: RecommendationService::PRISON_POM,
                staffId: nomis_staff_id
               )
        ]
      end

      before do
        stub_poms(prison, poms)
        stub_signed_in_pom(prison, nomis_staff_id)
      end

      context 'when user is an SPO' do
        before do
          stub_sso_data(prison)
        end

        it 'can search' do
          offenders = build_list(:nomis_offender, 1)
          stub_offenders_for_prison(prison, offenders)

          get :search, params: { prison_id: prison, q: 'Cal' }
          expect(response.status).to eq(200)
          expect(response).to be_successful

          expect(assigns(:q)).to eq('Cal')
          expect(assigns(:offenders).size).to eq(0)
        end

        it 'rejects a search term shorter than 3 characters without searching' do
          allow(SearchService).to receive(:search_for_offenders)

          get :search, params: { prison_id: prison, q: ' Ca ' }

          expect(response).to have_http_status(:unprocessable_entity)
          expect(SearchService).not_to have_received(:search_for_offenders)
        end

        context "with 3 offenders", :allocation do
          let(:first_offender) { build(:nomis_offender, firstName: 'Alice', lastName: 'Bloggs') }
          let(:first_offender_no) { first_offender.fetch(:prisonerNumber) }
          let(:offenders) { build_list(:nomis_offender, 2, lastName: 'Bloggs') }
          let(:updated_offenders) { assigns(:offenders) }
          # This offender is the one with an allocation - created below
          let(:alloc_offender) { updated_offenders.detect { |o| o.offender_no == first_offender_no } }

          before do
            stub_offenders_for_prison(prison, [first_offender] + offenders)
            PomDetail.create(prison_code: prison, nomis_staff_id: nomis_staff_id, working_pattern: 1.0, status: 'active')

            ([first_offender] + offenders).each { |o| create(:case_information, offender: build(:offender, nomis_offender_id: o.fetch(:prisonerNumber))) }
            create(:allocation_history,
                   prison: prison,
                   nomis_offender_id: first_offender_no,
                   primary_pom_name: 'Alice Ward',
                   primary_pom_allocated_at: allocated_date,
                   primary_pom_nomis_id: nomis_staff_id)
          end

          context "with a date" do
            let(:allocated_date) { Time.zone.now.utc }

            it 'gets the POM names for allocated offenders' do
              get :search, params: { prison_id: prison, q: 'Blog' }

              expect(updated_offenders.count).to eq(3)
              expect(alloc_offender.formatted_pom_name).to eq('Alice Ward')
              expect(alloc_offender.allocation_date).to be_a(Date)
            end

            it 'can find all the Alices' do
              get :search, params: { prison_id: prison, q: 'Alice' }

              expect(updated_offenders.count).to eq(1)
            end

            context 'when matches span both tabs and more than one page' do
              render_views

              it 'loads handover dates once for the displayed rows and shows the full result counts' do
                stub_sso_data(prison, staff_id: nomis_staff_id)
                allow(Kaminari.config).to receive(:default_per_page).and_return(1)
                handover_queries = []
                subscriber = lambda do |event|
                  sql = event.payload[:sql]
                  handover_queries << sql if sql.include?('FROM "calculated_handover_dates"')
                end

                ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record') do
                  get :search, params: { prison_id: prison, q: 'Blog' }
                end

                expect(handover_queries.size).to eq(1)
                displayed_ids = (assigns(:user_allocations) + updated_offenders).map(&:offender_no)
                preloaded = assigns(:prison).all_policy_offenders.select { it.offender.association(:calculated_handover_date).loaded? }
                expect(preloaded.map(&:offender_no)).to match_array(displayed_ids)

                page = Capybara.string(response.body)
                expect(page).to have_css('tbody tr', count: 2)
                expect(page).to have_link('1 result from your caseload')
                expect(page).to have_link('2 more results from this prison')
                expect(page).to have_css('#global-results h2', text: '2 more results from this prison')
              end
            end

            it 'audits the requested results page' do
              get :search, params: { prison_id: prison, q: 'Blog', page: '2' }

              expect(hmpps_audit_events.map { it[:details]['queryParams'] }).to all(eq('page' => '2'))
            end

            it 'audits the search term, prison and every returned prisoner' do
              get :search, params: { prison_id: prison, q: ' Blog ' }

              returned_ids = (assigns(:user_allocations) + updated_offenders).map(&:offender_no)
              expect(returned_ids).to include(first_offender_no)
              expect(hmpps_audit_events).to have_recorded_event('SEARCH_PRISONERS', subject_type: 'SEARCH_TERM', subject_id: 'Blog')
              expect(hmpps_audit_events.map { it[:details] }).to eq(
                [
                  { 'prisonId' => prison },
                  {
                    'prisonId' => prison,
                    'results' => { 'resultCount' => 3, 'returnedSubjectIds' => returned_ids },
                  },
                ]
              )
            end
          end

          context "when 'primary_pom_allocated_at' date is nil" do
            let(:allocated_date) { Time.zone.now.utc }

            it "uses 'updated_at' date when 'primary_pom_allocated_at' date is nil" do
              get :search, params: { prison_id: prison, q: 'Blog' }

              expect(alloc_offender.formatted_pom_name).to eq('Alice Ward')
              expect(alloc_offender.allocation_date).to be_a(Date)
            end
          end
        end
      end
    end

    describe '#show' do
      let(:offender) { build(:nomis_offender, prisonId: prison) }
      let(:offender_no) { offender.fetch(:prisonerNumber) }
      let(:page) { Nokogiri::HTML(response.body) }

      before do
        stub_keyworker(offender_no)
        stub_offender(offender)
      end

      it 'audits a signed-in POM viewing case information using their username' do
        stub_signed_in_pom(prison, 485_926, 'pom-user')
        allow(HmppsApi::AssessRisksAndNeedsApi).to receive(:get_latest_oasys_date).with(offender_no).and_return(nil)

        get :show, params: { prison_id: prison, id: offender_no }

        expect(response).to have_http_status(:ok)
        expect(hmpps_audit_events).to have_recorded_event('VIEW_CASE_INFORMATION', who: 'pom-user', subject_type: 'PRISONER_ID', subject_id: offender_no)
      end

      context 'when an offender has a previous LAYER_3 OASys assessments' do
        let(:completed_date) { '2021-06-02'.to_date }

        before do
          expect(HmppsApi::AssessRisksAndNeedsApi).to receive(:get_latest_oasys_date).with(offender_no).and_return(assessment_type: 'LAYER_3', completed: completed_date)

          get :show, params: { prison_id: prison, id: offender_no }
          expect(page.css('#oasys-date')).to have_text('Last completed OASys')
        end

        render_views

        it 'displays the latest one' do
          expect(assigns(:oasys_assessment)).to eq(assessment_type: 'LAYER_3', completed: completed_date)
          expect(page.css('#oasys-date')).to have_text("02 Jun 2021")
        end
      end

      context 'when an offender has a previous LAYER_1 OASys assessments' do
        let(:completed_date) { '2021-06-02'.to_date }

        before do
          expect(HmppsApi::AssessRisksAndNeedsApi).to receive(:get_latest_oasys_date).with(offender_no).and_return(assessment_type: 'LAYER_1', completed: completed_date)

          get :show, params: { prison_id: prison, id: offender_no }
          expect(page.css('#oasys-date')).to have_text('Last completed OASys')
        end

        render_views

        it 'displays the latest one' do
          expect(assigns(:oasys_assessment)).to eq(assessment_type: 'LAYER_1', completed: completed_date)
          expect(page.css('#oasys-date')).to have_text("02 Jun 2021")
        end
      end

      context 'when an offender has no OASys assessments' do
        let(:completed_date) { nil }

        before do
          expect(HmppsApi::AssessRisksAndNeedsApi).to receive(:get_latest_oasys_date).with(offender_no).and_return(nil)

          get :show, params: { prison_id: prison, id: offender_no }
          expect(page.css('#oasys-date')).to have_text('Last completed OASys')
        end

        render_views

        it 'displays a reason for no date being present' do
          expect(assigns(:oasys_assessment)).to eq(nil)
          expect(page.css('#oasys-date')).to have_text 'No OASys information'
        end
      end

      context 'when the primary POM is no longer a POM and there is no co-worker' do
        let(:inactive_pom_staff_id) { 543_453 }

        before do
          create(:case_information, offender: build(:offender, nomis_offender_id: offender_no))
          create(:allocation_history,
                 prison: prison,
                 nomis_offender_id: offender_no,
                 primary_pom_nomis_id: inactive_pom_staff_id)
          allow(HmppsApi::AssessRisksAndNeedsApi).to receive(:get_latest_oasys_date).with(offender_no).and_return(nil)
          allow(HmppsApi::NomisUserRolesApi).to receive(:staff_details).with(inactive_pom_staff_id).and_return(nil)
        end

        render_views

        it 'shows an unlinked Unknown primary POM and leaves co-working POM blank' do
          get :show, params: { prison_id: prison, id: offender_no }

          expect(response).to have_http_status(:ok)
          expect(response.body).to include('Unknown')
          expect(response.body).to include('Reallocate')
          expect(response.body).to include('Allocate')
          expect(response.body).not_to include(prison_pom_path(prison, nomis_staff_id: inactive_pom_staff_id))

          coworker_row = page.at_css('#co-working-pom td.table_cell__left_align')
          expect(coworker_row.text.gsub(/\s+/, ' ').strip).to eq('Allocate')
        end
      end

      context 'when the co-working POM is no longer a POM' do
        let(:inactive_coworker_staff_id) { 543_454 }

        before do
          create(:case_information, offender: build(:offender, nomis_offender_id: offender_no))
          create(:allocation_history,
                 prison: prison,
                 nomis_offender_id: offender_no,
                 primary_pom_nomis_id: 1,
                 secondary_pom_nomis_id: inactive_coworker_staff_id)
          allow(HmppsApi::AssessRisksAndNeedsApi).to receive(:get_latest_oasys_date).with(offender_no).and_return(nil)
          allow(HmppsApi::NomisUserRolesApi).to receive(:staff_details).with(1).and_return(double(first_name: 'Primary', last_name: 'Pom'))
          allow(HmppsApi::NomisUserRolesApi).to receive(:staff_details).with(inactive_coworker_staff_id).and_return(nil)
        end

        render_views

        it 'shows an unlinked Unknown co-working POM' do
          get :show, params: { prison_id: prison, id: offender_no }

          expect(response).to have_http_status(:ok)
          expect(response.body).to include('Unknown')
          expect(response.body).to include('Remove')
          expect(response.body).not_to include(prison_pom_path(prison, nomis_staff_id: inactive_coworker_staff_id))
        end
      end
    end
  end

  describe 'when an allocation exists but is not active (no primary pom allocated)' do
    render_views

    let(:prison) { create(:prison) }
    let(:offender) { build(:nomis_offender, prisonId: prison.code) }
    let(:offender_id) { offender[:prisonerNumber] }
    let(:coworker_staff_id) { 222_888 }

    before do
      stub_offender(offender)
      stub_keyworker(offender_id)
      stub_sso_data(prison.code)
      allow(HmppsApi::AssessRisksAndNeedsApi).to receive(:get_latest_oasys_date).with(offender_id).and_return(nil)

      create(:case_information, offender: build(:offender, nomis_offender_id: offender_id))
    end

    it 'renders show when only a co-working POM is present' do
      stub_poms(prison.code, [])
      allow(HmppsApi::NomisUserRolesApi).to receive(:staff_details).with(coworker_staff_id).and_return(nil)

      create(:allocation_history, nomis_offender_id: offender_id, secondary_pom_name: 'Secondary Pom', secondary_pom_nomis_id: coworker_staff_id, prison: prison.code, primary_pom_nomis_id: nil, primary_pom_name: nil)

      get :show, params: { prison_id: prison.code, id: offender_id }
      page = Nokogiri::HTML(response.body)

      expect(response).to have_http_status(:ok)
      expect(assigns(:pom)).to be_nil
      expect(assigns(:coworker)&.staff_id).to eq(coworker_staff_id)
      expect(page.at_css('#primary_pom_name').text.gsub(/\s+/, ' ').strip).to eq('Allocate')
    end

    it 'ignores coworking=true and renders standard review case details when there is no primary POM' do
      allow(AllocationService).to receive(:pom_terms).and_return([])
      allow(OffenderService).to receive(:get_mappa_details).and_return({ status: :not_found })
      allow(RoshSummary).to receive(:for).and_return(RoshSummary.unable)
      allow(HmppsApi::PrisonAlertsApi).to receive(:alerts_for).and_return([])

      create(:allocation_history,
             nomis_offender_id: offender_id,
             prison: prison.code,
             primary_pom_nomis_id: nil,
             primary_pom_name: nil)

      get :review_case_details, params: { prison_id: prison.code, prisoner_id: offender_id, coworking: true }

      expect(response).to have_http_status(:ok)
      expect(assigns(:coworking)).to be(false)
      expect(response.body).not_to include('Primary POM:')
      expect(hmpps_audit_events).to have_recorded_event('VIEW_CASE_DETAILS', subject_type: 'PRISONER_ID', subject_id: offender_id)
      expect(hmpps_audit_events.pluck(:details)).to all(eq('prisonId' => prison.code, 'queryParams' => { 'coworking' => 'true' }))
    end

    describe 'remembering where the allocation journey started' do
      let(:journey_key) { "allocation:#{prison.code}:#{offender_id}" }

      before do
        stub_poms(prison.code, [])
        allow(AllocationService).to receive(:pom_terms).and_return([])
        allow(OffenderService).to receive(:get_mappa_details).and_return({ status: :not_found })
        allow(RoshSummary).to receive(:for).and_return(RoshSummary.unable)
        allow(HmppsApi::PrisonAlertsApi).to receive(:alerts_for).and_return([])
      end

      it 'remembers Review allocations as the source' do
        get :review_case_details, params: { prison_id: prison.code, prisoner_id: offender_id, from: 'review_allocations' }

        expect(session[JourneyReturn::SESSION_KEY]).to include(journey_key => include('source' => 'review_allocations'))
      end

      it 'does not remember an unknown source' do
        get :review_case_details, params: { prison_id: prison.code, prisoner_id: offender_id, from: '//evil.example' }

        expect(session[JourneyReturn::SESSION_KEY]).to be_nil
      end
    end
  end

  describe 'review case details API reads' do
    let(:prison) { create(:prison) }
    let(:offender) { build(:nomis_offender, prisonId: prison.code) }
    let(:offender_id) { offender[:prisonerNumber] }
    let(:case_information) { create(:case_information, offender: build(:offender, nomis_offender_id: offender_id)) }
    let(:rosh) { RoshSummary.unable }
    let(:oasys_assessment) { { assessment_type: 'LAYER_3', completed: Time.zone.today } }
    let(:keyworker) { instance_double(HmppsApi::KeyworkerDetails) }

    it 'assigns each API result to the right variable' do
      stub_offender(offender)
      stub_sso_data(prison.code)

      allow(HmppsApi::PrisonAlertsApi).to receive(:active_alert_labels).with(offender_id).and_return(['Alert A'])
      allow(OffenderService).to receive(:get_mappa_details).with(case_information.crn).and_return({ category: 2, level: 1 })
      allow(RoshSummary).to receive(:for).with(case_information.crn).and_return(rosh)
      allow(HmppsApi::AssessRisksAndNeedsApi).to receive(:get_latest_oasys_date).with(offender_id).and_return(oasys_assessment)
      allow(KeyworkerService).to receive(:get_keyworker).with(offender_id).and_return(keyworker)

      get :review_case_details, params: { prison_id: prison.code, prisoner_id: offender_id }

      expect(assigns).to include(alerts: ['Alert A'], mappa: { category: 2, level: 1 }, rosh:, oasys_assessment:, keyworker:)
    end
  end

  describe 'reallocation alert banner' do
    let(:prison) { create(:prison) }
    let(:offender) { build(:nomis_offender) }
    let(:pom_record) { build(:pom, staffId: 10_001) }
    let(:removed_staff_id) { 99_999 }

    before do
      stub_sso_data(prison.code)
      stub_offenders_for_prison(prison.code, [offender])
      stub_onboarded_poms(prison, [pom_record])
      create(:case_information, offender: build(:offender, nomis_offender_id: offender.fetch(:prisonerNumber)))
      create(:allocation_history, nomis_offender_id: offender.fetch(:prisonerNumber), prison: prison.code, primary_pom_nomis_id: pom_record.staff_id)
    end

    render_views

    context 'when there are removed POMs with cases' do
      let(:removed_offender) { build(:nomis_offender) }

      before do
        stub_offenders_for_prison(prison.code, [offender, removed_offender])
        create(:pom_detail, prison_code: prison.code, nomis_staff_id: removed_staff_id)
        create(:case_information, offender: build(:offender, nomis_offender_id: removed_offender.fetch(:prisonerNumber)))
        create(:allocation_history, nomis_offender_id: removed_offender.fetch(:prisonerNumber), prison: prison.code, primary_pom_nomis_id: removed_staff_id)

        stub_request(:get, "#{ApiHelper::NOMIS_USER_ROLES_API_HOST}/users/staff/#{removed_staff_id}")
          .to_return(body: { staffId: removed_staff_id, lastName: 'Gone', firstName: 'Person' }.to_json)
      end

      it 'shows the reallocation alert on the unallocated page' do
        get :unallocated, params: { prison_id: prison.code }

        expect(response.body).to include('Cases to reallocate')
        expect(response.body).to include('Go to the attention needed part of the staff section')
      end
    end

    context 'when there are no removed POMs with cases' do
      it 'does not show the reallocation alert' do
        get :unallocated, params: { prison_id: prison.code }

        expect(response.body).not_to include('Cases to reallocate')
      end
    end
  end

  describe '#load_prisoner_or_redirect' do
    let(:prison) { create(:prison) }

    before do
      stub_sso_data(prison.code)
    end

    describe '#show' do
      context 'when the offender does not exist' do
        before { stub_nil_offender }

        it 'redirects to 404' do
          get :show, params: { prison_id: prison.code, id: 'NONEXIST' }
          expect(response).to redirect_to('/404')
        end
      end

      context 'when the offender is outside OMIC policy' do
        let(:offender) { build(:nomis_offender, :outside_omic_policy, prisonId: prison.code) }
        let(:offender_no) { offender.fetch(:prisonerNumber) }

        before { stub_offender(offender) }

        it 'renders the outside OMIC policy page' do
          get :show, params: { prison_id: prison.code, id: offender_no }
          expect(response).to render_template('show_outside_omic_policy')
          expect(response).to have_http_status(:forbidden)
          expect(hmpps_audit_events).to have_recorded_event('VIEW_CASE_INFORMATION', outcome: 'FAILURE', subject_id: offender_no)
          expect(hmpps_audit_events.last[:details]).to include('failureReason' => 'Prisoner outside OMIC policy')
        end
      end
    end

    describe '#image' do
      let(:image) { HmppsApi::PrisonApi::OffenderApi::FacialImageResult.new(data: 'image bytes', available: true) }
      let(:prisoner) { instance_double(MpcOffender, get_image: image) }

      before do
        allow(OffenderService).to receive(:get_offender).with('A1234BC').and_return(prisoner)
      end

      it 'audits a direct image request independently of the case page' do
        get :image, params: { prison_id: prison.code, prisoner_id: 'A1234BC', format: :jpg }

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq('image bytes')
        expect(response.media_type).to eq('image/jpg')
        expect(hmpps_audit_events).to have_recorded_event('VIEW_PRISONER_PHOTO', subject_type: 'PRISONER_ID', subject_id: 'A1234BC')
      end

      it 'redirects to 404 for a missing prisoner without attempting to send an image' do
        allow(OffenderService).to receive(:get_offender).with('A1234BC').and_return(nil)
        expect(controller).not_to receive(:send_data)

        get :image, params: { prison_id: prison.code, prisoner_id: 'A1234BC', format: :jpg }

        expect(response).to redirect_to('/404')
      end

      it 'preserves an image retrieval exception' do
        allow(prisoner).to receive(:get_image).and_raise(Faraday::TimeoutError)

        expect {
          get :image, params: { prison_id: prison.code, prisoner_id: 'A1234BC', format: :jpg }
        }.to raise_error(Faraday::TimeoutError)
      end

      it 'serves the placeholder while auditing that the prisoner photo was unavailable' do
        image.available = false

        get :image, params: { prison_id: prison.code, prisoner_id: 'A1234BC', format: :jpg }

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq(image.data)
        expect(response.media_type).to eq('image/jpg')
        expect(hmpps_audit_events).to have_recorded_event('VIEW_PRISONER_PHOTO', outcome: 'FAILURE', subject_id: 'A1234BC')
        expect(hmpps_audit_events.last[:details]).to eq('prisonId' => prison.code, 'failureReason' => 'Prisoner photo not available')
      end
    end

    describe '#review_case_details' do
      context 'when the offender does not exist' do
        before { stub_nil_offender }

        it 'redirects to 404' do
          get :review_case_details, params: { prison_id: prison.code, prisoner_id: 'NONEXIST' }
          expect(response).to redirect_to('/404')
        end
      end

      context 'when the offender is outside OMIC policy' do
        let(:offender) { build(:nomis_offender, :outside_omic_policy, prisonId: prison.code) }
        let(:offender_no) { offender.fetch(:prisonerNumber) }

        before { stub_offender(offender) }

        it 'renders the outside OMIC policy page' do
          get :review_case_details, params: { prison_id: prison.code, prisoner_id: offender_no }
          expect(response).to render_template('show_outside_omic_policy')
          expect(response).to have_http_status(:forbidden)
        end
      end
    end
  end
end
