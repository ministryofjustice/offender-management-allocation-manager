# frozen_string_literal: true

class SignificantChanges
  class ChangePresenter
    delegate :type, to: :@change

    def initialize(change, review:)
      @change = change
      @review = review
    end

    def title = I18n.t("significant_changes.#{type}.title", raise: true)
    def changed_at = format_date(@change.changed_at)
    def from_value = format_value(@change.from_value)
    def to_value = format_value(@change.to_value)

    def explanation
      return unless type == :handover

      I18n.t("significant_changes.handover.explanation.#{@review.allocated_pom_position}", raise: true)
    end

  private

    def format_value(value)
      case type
      when :tier then "Tier #{value}"
      when :rosh then value.humanize
      when :handover then format_date(value)
      else raise ArgumentError, "Unknown change type: #{type}"
      end
    end

    def format_date(date) = date.strftime('%-d %B %Y')
  end
end
