require 'rails_helper'
require 'working_day_calculator'

RSpec.describe WorkingDayCalculator do
  # February 2010
  # Su Mo Tu We Th Fr Sa
  #     1  2  3  4  5  6
  #  7  8  9 10 11 12 13
  # 14 15 16 17 18 19 20
  # 21 22 23 24 25 26 27
  # 28

  describe '#working_days_between' do
    subject { described_class.new(holidays).working_days_between(first_date, last_date) }

    context 'with dates within a working week' do
      let(:holidays) { [] }
      let(:first_date) { Date.new(2010, 2, 8) }
      let(:last_date) { Date.new(2010, 2, 12) }

      it 'calculates correct number of days' do
        expect(subject).to eq(4)
      end
    end

    context 'with dates spanning a weekend' do
      let(:holidays) { [] }
      let(:first_date) { Date.new(2010, 2, 5) }
      let(:last_date) { Date.new(2010, 2, 9) }

      it 'calculates correct number of days' do
        expect(subject).to eq(2)
      end
    end

    context 'with dates spaning a weekend and bank holidays' do
      let(:holidays) { [Date.new(2010, 2, 8), Date.new(2010, 2, 9)] }
      let(:first_date) { Date.new(2010, 2, 5) }
      let(:last_date) { Date.new(2010, 2, 12) }

      it 'calculates correct number of days' do
        expect(subject).to eq(3)
      end
    end
  end

  describe '.working_days_between' do
    it 'loads the bank holidays only once' do
      expect(BankHolidays).to receive(:dates).once.and_return([Date.new(2010, 2, 8)])

      2.times do
        expect(described_class.working_days_between(Date.new(2010, 2, 5), Date.new(2010, 2, 12))).to eq(4)
      end
    end

    it "keeps each calculator's holidays without changing the defaults" do
      original_holidays = BusinessTime::Config.holidays
      allow(BankHolidays).to receive(:dates).and_return([Date.new(2010, 2, 8)])
      described_class.working_days_between(Date.new(2010, 2, 5), Date.new(2010, 2, 12))
      described_class.new([]).working_days_between(Date.new(2010, 2, 5), Date.new(2010, 2, 12))

      expect(described_class.working_days_between(Date.new(2010, 2, 5), Date.new(2010, 2, 12))).to eq(4)
      expect(BusinessTime::Config.holidays).to equal(original_holidays)
    end

    it 'keeps holidays isolated when calculations overlap across threads' do
      first_date = Date.new(2010, 2, 5)
      last_date = Date.new(2010, 2, 12)
      allow(BankHolidays).to receive(:dates).and_return([Date.new(2010, 2, 8)], [])
      allow(first_date).to receive(:business_days_until).and_wrap_original do |original, *args|
        other_count = Thread.new { described_class.working_days_between(Date.new(2010, 2, 5), last_date) }.value
        expect(other_count).to eq(5)
        original.call(*args)
      end

      expect(described_class.working_days_between(first_date, last_date)).to eq(4)
    end

    it 'reloads holidays between Rails executions on the same thread' do
      expect(BankHolidays).to receive(:dates).twice.and_return([Date.new(2010, 2, 8)], [])

      results = Thread.new {
        2.times.map do
          Rails.application.executor.wrap do
            2.times.map { described_class.working_days_between(Date.new(2010, 2, 5), Date.new(2010, 2, 12)) }
          end
        end
      }.value

      expect(results).to eq([[4, 4], [5, 5]])
    end
  end
end
