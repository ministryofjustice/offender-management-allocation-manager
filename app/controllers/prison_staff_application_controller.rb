# frozen_string_literal: true

class PrisonStaffApplicationController < PrisonsApplicationController
private

  def load_pom
    @pom = StaffMember.new(@prison, staff_id)
  end

  def load_and_validate_pom
    load_pom
    ensure_pom_has_role
  end

  def ensure_pom_has_role
    return if @pom&.status.present? && @pom.has_pom_role?

    if current_user_is_spo?
      redirect_to prison_pom_non_pom_path(active_prison_id, nomis_staff_id: staff_id)
    else
      redirect_to '/401'
    end
  end

  def ensure_signed_in_pom_is_this_pom
    unless staff_id == @staff_id || current_user_is_spo?
      redirect_to '/401'
    end
  end

  def staff_id
    params.fetch(:staff_id).to_i
  end

  def sort_allocations(allocations)
    field, direction = sort_params(default_sort: :last_name)

    # Ignore the allocation sort for these 3 fields. They indicate we're sorting
    # the handover lists as opposed to the allocations list. The allocation and handover lists
    # are on the same page - ooops.
    return allocations if %i[com_allocation_days_overdue offender_last_name handover_date].include?(field)

    case field
    when :location
      cell_location_sort(allocations, direction)
    when :pom_responsibility
      if direction == :asc
        allocations.sort_by { |a| view_context.pom_responsibility_label(a) }
      else
        allocations.sort { |a, b| view_context.pom_responsibility_label(b) <=> view_context.pom_responsibility_label(a) }
      end
    else
      sort_with_public_send allocations, field, direction
    end
  end

  def cell_location_sort(allocations, direction)
    allocations = allocations.sort do |a, b|
      if a.latest_temp_movement_date.nil? && b.latest_temp_movement_date.nil?
        compare_via_public_send :location, :asc, a, b
      elsif a.latest_temp_movement_date.nil? && b.latest_temp_movement_date.present?
        1
      elsif a.latest_temp_movement_date.present? && b.latest_temp_movement_date.nil?
        -1
      else
        a.latest_temp_movement_date <=> b.latest_temp_movement_date
      end
    end

    allocations.reverse! if direction == :desc
    allocations
  end

  def load_caseload_cases
    @recent_allocations = paginate_array(sort_allocations(recent_allocations))
    @upcoming_releases = paginate_array(sort_allocations(upcoming_releases))
    @allocations = paginate_array(sort_allocations(caseload_allocations))
  end

  def pom_allocations_summary
    preload_handover_records

    @handover_cases = helpers.handover_cases_view_for_pom(@pom)
    @parole_cases = paginate_array(sort_allocations(parole_allocations))

    @summary = {
      all_prison_cases: @prison.allocations.size,
      total_cases: @pom.allocations.count,
      last_seven_days: @pom.allocations.count { it.primary_pom_allocated_at.to_date >= 7.days.ago },
      release_next_four_weeks: @pom.allocations.count { release_next_four_weeks?(it) },
      last_allocated_date: @pom.last_allocated_date,
      pending_handover_count: @handover_cases.upcoming.count,
      in_progress_handover_count: @handover_cases.in_progress.count,
      pending_task_count: @pom.pom_tasks.count,
      overdue_task_count: @handover_cases.overdue_tasks.count,
      com_allocation_overdue_count: @handover_cases.com_allocation_overdue.count,
      parole_cases_count: parole_allocations.size
    }
  end

  # Role charts and handover summaries read these per case
  def preload_handover_records
    ActiveRecord::Associations::Preloader.new(
      records: @pom.allocations.map { it.offender.offender },
      associations: [:calculated_handover_date, :handover_progress_checklist]
    ).call
  end

  def caseload_allocations = @pom.allocations

  def recent_allocations
    caseload_allocations.filter do |a|
      a.primary_pom_allocated_at.to_date >= 7.days.ago
    end
  end

  def upcoming_releases
    caseload_allocations.filter { |a| release_next_four_weeks?(a) }
  end

  def release_next_four_weeks?(allocation)
    allocation.earliest_release_date&.to_date&.between?(Date.current.beginning_of_day, 4.weeks.from_now)
  end

  def parole_allocations
    @parole_allocations ||= caseload_allocations.select(&:approaching_parole?)
  end
end
