require 'bank_holidays'
require 'business_time'

class WorkingDayCalculator
  # Rails clears this after each executor-wrapped request or job, so the bank
  # holidays are only loaded once within that execution.
  class Current < ActiveSupport::CurrentAttributes
    attribute :calculator
  end

  def initialize(holidays = BankHolidays.dates)
    @holidays = Set.new(holidays)
  end

  def working_days_between(date1, date2)
    BusinessTime::Config.with(holidays: @holidays) do
      date1.business_days_until(date2)
    end
  end

  def self.working_days_between(date1, date2)
    (Current.calculator ||= new).working_days_between(date1, date2)
  end
end
