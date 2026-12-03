# frozen_string_literal: true

# Loads API data about a prisoner at the same time, and returns it by name
# in the order asked for:
#
#   @oasys_assessment, @keyworker = CaseApiData.fetch(@prisoner, :oasys_assessment, :keyworker).values
#
# Reads run through ParallelApiReads, so they only capture plain values taken
# from the prisoner on the calling thread. When adding a read, add it to the
# no-database check in this module's spec too.
#
module CaseApiData
  def self.fetch(prisoner, *names)
    offender_no = prisoner.offender_no
    crn = prisoner.crn if names.intersect?([:mappa, :rosh])

    reads = {
      alerts: -> { HmppsApi::PrisonAlertsApi.active_alert_labels(offender_no) },
      mappa: -> { OffenderService.get_mappa_details(crn) },
      rosh: -> { RoshSummary.for(crn) },
      oasys_assessment: -> { HmppsApi::AssessRisksAndNeedsApi.get_latest_oasys_date(offender_no) },
      keyworker: -> { KeyworkerService.get_keyworker(offender_no) },
    }

    ParallelApiReads.call(**names.index_with { reads.fetch(it) })
  end
end
