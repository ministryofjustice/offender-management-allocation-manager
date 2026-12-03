# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CaseloadController, type: :controller do
  include_context 'with HMPPS audit event capture'

  let(:staff_id) { 456_987 }
  let(:not_signed_in) { 123_456 }
  let(:unknown_staff_id) { 999_999 }
  let(:poms) do
    [
      build(:pom,
            firstName: 'Alice',
            staffId: staff_id,
            position: RecommendationService::PRISON_POM),
      build(:pom,
            firstName: 'John',
            staffId: not_signed_in,
            position: RecommendationService::PRISON_POM)
    ]
  end
  let(:pom) { poms.first }

  before do
    stub_onboarded_poms(prison, poms)
    stub_signed_in_pom(prison.code, pom.staffId, 'alice')
  end

  context 'with 3 offenders' do
    let(:today) { Time.zone.today }
    let(:yesterday) { Time.zone.today - 1.day }

    let(:offenders) do
      [
        build(:nomis_offender, :rotl, complexityLevel: 'high', created: 1.day.ago),
        build(:nomis_offender, complexityLevel: 'medium', created: 1.month.ago),
        build(:nomis_offender, complexityLevel: 'low', created: 2.months.ago)
      ]
    end

    before do
      # we need 3 data points - 1 in, 1 out on ROTL, 1 out on ROTL and returned.
      movements = [
        attributes_for(:movement,
                       :rotl,
                       offenderNo: offenders.first.fetch(:prisonerNumber),
                       movementDate: today.to_s),
        attributes_for(:movement,
                       :rotl,
                       offenderNo: offenders.last.fetch(:prisonerNumber),
                       movementDate: yesterday.to_s),
        attributes_for(:movement,
                       offenderNo: offenders.last.fetch(:prisonerNumber),
                       movementDate: today.to_s)
      ]

      stub_offenders_for_prison(prison.code, offenders, movements)

      tiers = %w[A B C]
      offenders.each.with_index do |offender, index|
        create(:case_information, offender: build(:offender, nomis_offender_id: offender.fetch(:prisonerNumber)), tier: tiers[index])
        create(:allocation_history, primary_pom_allocated_at: offender.fetch(:created), nomis_offender_id: offender.fetch(:prisonerNumber), primary_pom_nomis_id: pom.staffId, prison: prison.code)
      end
    end

    context 'when a womens prison' do
      before do
        stub_sso_data(prison.code)
      end

      describe '#index' do
        let(:prison) { create(:womens_prison) }

        it 'can sort by complexity' do
          get :cases, params: { prison_id: prison.code, staff_id: staff_id, sort: 'complexity_level_number asc' }
          expect(response).to be_successful
          expect(assigns(:allocations).map(&:complexity_level)).to eq ['low', 'medium', 'high']
        end

        it 'can sort by complexity desc' do
          get :cases, params: { prison_id: prison.code, staff_id: staff_id, sort: 'complexity_level_number desc' }
          expect(response).to be_successful
          expect(assigns(:allocations).map(&:complexity_level)).to eq ['high', 'medium', 'low']
        end
      end
    end

    context 'when a mens prison' do
      let(:prison) { create(:prison) }

      context 'when rendering the overview' do
        render_views

        it 'uses the full caseload for summary figures and prepares the parole list' do
          allow(Kaminari.config).to receive(:default_per_page).and_return(1)
          allow_any_instance_of(AllocatedOffender).to receive(:approaching_parole?).and_return(true)

          get :index, params: { prison_id: prison.code, staff_id:, page: '2', sort: 'tier desc' }

          expect(response).to be_successful
          expect(assigns(:summary)).to include(
            total_cases: 3, parole_cases_count: 3, last_seven_days: 1,
            last_allocated_date: offenders.first.fetch(:created).to_date
          )
          expect(assigns(:parole_cases).size).to eq(1)
          expect(response.body).to have_text('Parole cases (3)')
        end

        it 'batches handover lookups and does not load allocation versions' do
          offenders.each do |offender|
            create(:calculated_handover_date, :handover_in_progress,
                   nomis_offender_id: offender.fetch(:prisonerNumber), reason: 'determinate')
          end
          queries = []
          subscriber = lambda do |event|
            sql = event.payload[:sql]
            queries << sql if sql.start_with?('SELECT')
          end

          ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record') do
            get :index, params: { prison_id: prison.code, staff_id: }
          end

          expect(response).to be_successful
          expect(queries.grep(/FROM "versions"/)).to be_empty
          expect(queries.grep(/FROM "handover_progress_checklists"/).size).to eq(1)
          # One preload plus one query each for the upcoming, in-progress and COM-overdue handover lists
          expect(queries.grep(/FROM "calculated_handover_dates"/).size).to eq(4)
          expect(assigns(:summary)).to include(in_progress_handover_count: 3, overdue_task_count: 3)
        end
      end

      describe '#index' do
        context 'when user is an SPO' do
          before do
            stub_sso_data(prison.code)
          end

          it 'is allowed' do
            get :index, params: { prison_id: prison.code, staff_id: staff_id }
            expect(response).to be_successful
            expect(hmpps_audit_events).to have_recorded_event('VIEW_CASELOAD_OVERVIEW', subject_type: 'USER_ID', subject_id: staff_id.to_s)
            expect(hmpps_audit_events.last[:details]).to eq('prisonId' => prison.code)
          end

          it 'cannot see the caseload when the requested staff member is not a POM' do
            get :index, params: { prison_id: prison.code, staff_id: unknown_staff_id }
            expect(response).to redirect_to(prison_pom_non_pom_path(prison.code, nomis_staff_id: unknown_staff_id))
          end
        end

        context 'when user is not an SPO' do
          before do
            stub_signed_in_pom(prison.code, unknown_staff_id, 'alice')
          end

          it 'redirects to 401 when signed in user has no POM role in this prison' do
            get :index, params: { prison_id: prison.code, staff_id: unknown_staff_id }
            expect(response).to redirect_to('/401')
            expect(hmpps_audit_events).to have_recorded_event('VIEW_CASELOAD_OVERVIEW', outcome: 'FAILURE', subject_type: 'USER_ID', subject_id: unknown_staff_id.to_s)
          end
        end

        context 'when user is a different POM to the one signed in' do
          before do
            stub_signed_in_pom(prison.code, staff_id, 'alice')
          end

          it 'cant see the caseload' do
            get :cases, params: { prison_id: prison.code, staff_id: not_signed_in }
            expect(response).to redirect_to('/401')
            expect(hmpps_audit_events).to have_recorded_event('VIEW_CASELOAD_LIST', outcome: 'FAILURE', subject_type: 'USER_ID', subject_id: not_signed_in.to_s)
            expect(hmpps_audit_events.last[:details]).to eq(
              'prisonId' => prison.code,
              'failureReason' => 'User does not have access to this data'
            )
          end
        end

        context 'when user is the signed in POM' do
          before do
            stub_signed_in_pom(prison.code, staff_id, 'alice')
          end

          let(:allocations) { assigns(:allocations).index_by(&:nomis_offender_id) }

          it 'is allowed' do
            get :cases, params: { prison_id: prison.code, staff_id: staff_id }
            expect(response).to be_successful
          end

          it 'returns the caseload' do
            get :cases, params: { prison_id: prison.code, staff_id: staff_id }
            expect(assigns(:allocations).map(&:nomis_offender_id)).to match_array(offenders.map { |o| o.fetch(:prisonerNumber) })
            expect(hmpps_audit_events).to have_recorded_event('VIEW_CASELOAD_LIST', subject_type: 'USER_ID', subject_id: staff_id.to_s)
            expect(hmpps_audit_events.last[:details]['results']).to eq(
              'resultCount' => 3, 'returnedSubjectIds' => assigns(:allocations).map(&:nomis_offender_id)
            )
          end

          it 'audits the union of the rendered tab pages without duplicates or undisplayed cases' do
            allow(Kaminari.config).to receive(:default_per_page).and_return(1)

            get :cases, params: { prison_id: prison.code, staff_id:, sort: 'tier desc' }

            expect(assigns(:allocations).map(&:nomis_offender_id)).to eq([offenders.last.fetch(:prisonerNumber)])
            expect(assigns(:recent_allocations).map(&:nomis_offender_id)).to eq([offenders.first.fetch(:prisonerNumber)])
            expect(hmpps_audit_events.last[:details]['results']).to eq(
              'resultCount' => 2,
              'returnedSubjectIds' => [offenders.last.fetch(:prisonerNumber), offenders.first.fetch(:prisonerNumber)]
            )
          end

          it 'returns the caseload with recent allocations' do
            get :cases, params: { f: 'recent_allocations', prison_id: prison.code, staff_id: staff_id }
            expect(assigns(:recent_allocations).map(&:nomis_offender_id)).to match_array(offenders.first.fetch(:prisonerNumber))
          end

          it 'returns ROTL information' do
            get :cases, params: { prison_id: prison.code, staff_id: staff_id }
            expect(offenders.map { |o| allocations.fetch(o.fetch(:prisonerNumber)).latest_temp_movement_date }).to eq [today, nil, nil]
          end

          it 'can sort by tier desc' do
            get :cases, params: { prison_id: prison.code, staff_id: staff_id, sort: 'tier desc' }
            expect(response).to be_successful
            expect(assigns(:allocations).map(&:tier)).to eq %w[C B A]
          end
        end
      end

      describe '#updates_required' do
        before do
          stub_sso_data(prison.code)
        end

        it 'returns cases with outstanding tasks' do
          get :updates_required, params: { prison_id: prison.code, staff_id: staff_id }
          expect(response).to be_successful
        end

        it 'shows and audits the requested POM tasks when viewed by an SPO' do
          pom_task = instance_double(PomTask)
          presenter = instance_double(PomTaskPresenter, offender_number: offenders.first.fetch(:prisonerNumber))

          allow_any_instance_of(StaffMember).to receive(:pom_tasks) { |staff| staff.staff_id == staff_id ? [pom_task] : [] }
          allow(PomTaskPresenter).to receive(:for).with(pom_task).and_return(presenter)

          get :updates_required, params: { prison_id: prison.code, staff_id: staff_id }

          expect(response).to be_successful
          expect(assigns(:current_user).staff_id).not_to eq(staff_id)
          expect(assigns(:summary)[:pending_task_count]).to eq(1)
          expect(assigns(:pom_tasks)).to eq([presenter])
          expect(hmpps_audit_events).to have_recorded_event('VIEW_CASE_UPDATES_REQUIRED_LIST', subject_type: 'USER_ID', subject_id: staff_id.to_s)
          expect(hmpps_audit_events.last[:details]['results']).to eq(
            'resultCount' => 1, 'returnedSubjectIds' => [offenders.first.fetch(:prisonerNumber)]
          )
        end
      end

      describe '#parole_cases' do
        it 'counts all parole cases once and audits only the displayed page' do
          allow(Kaminari.config).to receive(:default_per_page).and_return(1)
          checked_offender_ids = []
          allow_any_instance_of(AllocatedOffender).to receive(:approaching_parole?) do |offender|
            checked_offender_ids << offender.nomis_offender_id
            true
          end

          get :parole_cases, params: { prison_id: prison.code, staff_id:, page: '2' }

          expect(checked_offender_ids).to match_array(offenders.map { it.fetch(:prisonerNumber) })
          expect(hmpps_audit_events).to have_recorded_event('VIEW_CASELOAD_PAROLE_CASES_LIST', subject_type: 'USER_ID', subject_id: staff_id.to_s)
          expect(assigns(:summary)[:parole_cases_count]).to eq(3)
          expect(assigns(:parole_cases).size).to eq(1)
          expect(hmpps_audit_events.last[:details]['results']).to eq(
            'resultCount' => 1, 'returnedSubjectIds' => assigns(:parole_cases).map(&:nomis_offender_id)
          )
        end
      end
    end
  end
end
