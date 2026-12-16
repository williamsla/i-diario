# frozen_string_literal: true

class OptionalHolidayMakeupWriter
  def initialize(holiday, user:)
    @holiday = holiday
    @user = user
  end

  def replace_municipal_general!(raw_dates)
    dates = normalize_dates(raw_dates)
    return false unless dates_acceptable?(dates, required: false)

    sync(@holiday.optional_holiday_general_makeups, dates) do |date|
      @holiday.optional_holiday_general_makeups.create!(make_up_date: date, user: @user)
    end
    @holiday.update!(make_up_date: dates.min)
    true
  end

  def replace_school_general!(unity, raw_dates)
    dates = normalize_dates(raw_dates)
    return false unless dates_acceptable?(dates, required: true)

    scope = @holiday.optional_holiday_unity_makeups.where(unity_id: unity.id, course_id: nil)
    sync(scope, dates) do |date|
      @holiday.optional_holiday_unity_makeups.create!(
        unity: unity,
        course_id: nil,
        make_up_date: date,
        user: @user
      )
    end
    true
  end

  def replace_course!(course, raw_dates, unity: nil)
    dates = normalize_dates(raw_dates, label: course.description)
    return false unless dates_acceptable?(dates, required: false, label: course.description)

    if unity
      scope = @holiday.optional_holiday_unity_makeups.where(unity_id: unity.id, course_id: course.id)
      sync(scope, dates) do |date|
        @holiday.optional_holiday_unity_makeups.create!(
          unity: unity,
          course: course,
          make_up_date: date,
          user: @user
        )
      end
    else
      scope = @holiday.optional_holiday_course_makeups.where(course_id: course.id)
      sync(scope, dates) do |date|
        @holiday.optional_holiday_course_makeups.create!(
          course: course,
          make_up_date: date,
          user: @user
        )
      end
    end
    true
  end

  private

  def normalize_dates(raw_dates, label: nil)
    parsed = []
    Array(raw_dates).each do |raw|
      text = raw.to_s.strip
      next if text.blank?

      date = parse_date(text)
      if date.blank?
        add_error(:invalid, label)
        return nil
      end
      parsed << date
    end
    parsed.uniq.sort
  end

  def dates_acceptable?(dates, required:, label: nil)
    return false if dates.nil?
    if required && dates.empty?
      add_error(:blank, label)
      return false
    end

    dates.each do |date|
      next if @holiday.holiday_date.blank? || date > @holiday.holiday_date

      add_error(:must_be_after_holiday_date, label)
      return false
    end
    true
  end

  def parse_date(text)
    if text.match?(%r{\A\d{1,2}/\d{1,2}/\d{4}\z})
      Date.strptime(text, '%d/%m/%Y')
    else
      Date.parse(text)
    end
  rescue ArgumentError, TypeError
    nil
  end

  def sync(scope, dates)
    if dates.empty?
      scope.destroy_all
      return
    end

    scope.where.not(make_up_date: dates).destroy_all
    existing = scope.pluck(:make_up_date).map(&:to_date)
    (dates - existing).each { |date| yield date }
  end

  def add_error(key, label = nil)
    text = I18n.t("activerecord.errors.models.optional_holiday.attributes.make_up_date.#{key}")
    message = label.present? ? "#{label}: #{text}" : "#{OptionalHoliday.human_attribute_name(:make_up_date)} #{text}"
    @holiday.errors.add(:base, message)
    @holiday.errors.add(:make_up_date, key)
  end
end
