# frozen_string_literal: true

class OptionalHoliday < ApplicationRecord
  include Audit

  HOLIDAY_LEGEND = 'P'.freeze
  MAKEUP_LABEL_I18N = 'optional_holidays.makeup_label'.freeze

  audited
  has_associated_audits

  belongs_to :user

  has_many :optional_holiday_attachments, dependent: :destroy
  has_many :optional_holiday_unity_makeups, dependent: :destroy
  has_many :optional_holiday_course_makeups, dependent: :destroy
  has_many :optional_holiday_general_makeups, dependent: :destroy
  has_many :school_calendar_events, dependent: :destroy

  accepts_nested_attributes_for :optional_holiday_attachments, allow_destroy: true

  has_enumeration_for :makeup_scope, with: OptionalHolidayMakeupScope, create_helpers: true
  has_enumeration_for :equivalent_weekday, with: Workdays, skip_validation: true, create_helpers: true

  validates_date :holiday_date
  validates_date :make_up_date, allow_blank: true
  validates :year, :holiday_date, :description, :makeup_scope, :user, presence: true
  validates :holiday_date, uniqueness: { scope: :year }
  validates :periods, presence: true
  validates :equivalent_weekday, inclusion: { in: Workdays.list, allow_blank: true }
  validate :make_up_date_after_holiday_date
  validate :municipal_make_up_presence_when_informed
  before_validation :assign_equivalent_weekday_from_holiday

  scope :ordered, -> { order(holiday_date: :desc) }
  scope :by_year, ->(year) { where(year: year.to_i) }
  scope :by_holiday_date, ->(date) { where(holiday_date: date) }
  scope :by_holiday_date_between, ->(start_at, end_at) {
    where(holiday_date: start_at.to_date..end_at.to_date)
  }
  scope :by_description, lambda { |description|
    where('unaccent(optional_holidays.description) ILIKE unaccent(?)', "%#{description}%")
  }

  def to_s
    description
  end

  def periods=(value)
    arr = case value
          when String then value.split(',').map(&:strip).reject(&:blank?)
          when Array then value.map(&:to_s).reject(&:blank?)
          else value
          end
    write_attribute(:periods, arr.presence&.sort || [])
  end

  def effective_periods
    Array(self[:periods]).map(&:to_s)
  end

  def makeup_scope_municipal?
    makeup_scope == OptionalHolidayMakeupScope::MUNICIPAL
  end

  def makeup_scope_by_school?
    makeup_scope == OptionalHolidayMakeupScope::BY_SCHOOL
  end

  def pending_make_up?
    makeup_scope_municipal? && general_make_up_dates.blank?
  end

  def make_up_dates_for(unity_id, course_id: nil)
    if course_id.present?
      specific = specific_make_up_dates_for(unity_id, course_id)
      return specific if specific.any?
    end

    general_make_up_dates_for(unity_id)
  end

  def make_up_date_for(unity_id, course_id: nil)
    make_up_dates_for(unity_id, course_id: course_id).min
  end

  def general_make_up_dates
    dates = optional_holiday_general_makeups.map(&:make_up_date).compact.map(&:to_date)
    dates << make_up_date.to_date if make_up_date.present?
    dates.uniq.sort
  end

  def general_make_up_dates_for(unity_id)
    return general_make_up_dates if makeup_scope_municipal?

    optional_holiday_unity_makeups.select { |makeup|
      makeup.unity_id == unity_id.to_i && makeup.course_id.nil? && makeup.make_up_date.present?
    }.map { |makeup| makeup.make_up_date.to_date }.uniq.sort
  end

  def equivalent_weekday_for(unity_id, course_id: nil)
    records = if course_id.present?
                specific_make_up_records_for(unity_id, course_id).presence
              end
    records ||= if makeup_scope_municipal?
                  optional_holiday_general_makeups.select { |makeup| makeup.make_up_date.present? }
                else
                  optional_holiday_unity_makeups.select { |makeup|
                    makeup.unity_id == unity_id.to_i && makeup.course_id.nil? && makeup.make_up_date.present?
                  }
                end
    return equivalent_weekday if records.blank? && makeup_scope_municipal?

    record = records.find { |makeup| makeup.equivalent_weekday.present? }
    record&.equivalent_weekday
  end

  def specific_make_up_records_for(unity_id, course_id)
    course_id = course_id.to_i
    if makeup_scope_municipal?
      optional_holiday_course_makeups.select { |makeup| makeup.course_id == course_id && makeup.make_up_date.present? }
    else
      optional_holiday_unity_makeups.select do |makeup|
        makeup.unity_id == unity_id.to_i && makeup.course_id == course_id && makeup.make_up_date.present?
      end
    end
  end

  def specific_make_up_dates_for(unity_id, course_id)
    specific_make_up_records_for(unity_id, course_id).map { |makeup| makeup.make_up_date.to_date }.uniq.sort
  end

  def general_unity_makeup_for(unity_id, build: false)
    found = optional_holiday_unity_makeups.detect do |makeup|
      makeup.unity_id == unity_id.to_i && makeup.course_id.nil?
    end
    return found if found || !build

    optional_holiday_unity_makeups.build(unity_id: unity_id)
  end

  def course_specific_makeups_for(unity_id = nil)
    if makeup_scope_municipal?
      optional_holiday_course_makeups.to_a
    else
      optional_holiday_unity_makeups.select do |makeup|
        makeup.course_id.present? && (unity_id.blank? || makeup.unity_id == unity_id.to_i)
      end
    end
  end

  def pending_make_up_for?(unity_id)
    make_up_date_for(unity_id).blank?
  end

  def school_can_inform_makeup?(unity_id)
    makeup_scope_by_school? && pending_make_up_for?(unity_id)
  end

  def school_can_manage_makeup?(unity_id)
    makeup_scope_by_school? && unity_id.present?
  end

  def unity_makeup_for(unity_id)
    general_unity_makeup_for(unity_id, build: true)
  end

  def self.courses_for_year(year, unity_id: nil)
    scope = Course.joins(grades: :classrooms).where(classrooms: { year: year.to_i })
    scope = scope.where(classrooms: { unity_id: unity_id }) if unity_id.present?
    scope.distinct.ordered
  end

  def self.classroom_course_ids(classroom)
    return [] if classroom.blank?

    classroom.grades.map(&:course_id).compact.uniq
  end

  def applies_to_period?(period)
    return true if effective_periods.blank?
    return false if period.blank?

    requested = period.to_s
    return true if effective_periods.include?(requested)

    if requested == Periods::FULL
      effective_periods.include?(Periods::FULL) || (effective_periods & %w[1 2 3]).size >= 3
    else
      false
    end
  end

  def self.blocks_frequency?(classroom:, date:, period: nil, unity_id: nil)
    classroom = classroom.is_a?(Classroom) ? classroom : Classroom.find_by(id: classroom)
    return false if classroom.blank? || date.blank?

    period_to_match = period.presence || classroom.period
    unity_id ||= classroom.unity_id

    by_year(classroom.year.to_i)
      .by_holiday_date(date.to_date)
      .any? { |holiday| holiday.applies_to_period?(period_to_match) && holiday_applies_to_unity?(holiday, unity_id) }
  end

  def self.make_up_dates_on_holiday(classroom:, date:, period: nil, unity_id: nil)
    classroom = classroom.is_a?(Classroom) ? classroom : Classroom.find_by(id: classroom)
    return [] if classroom.blank? || date.blank?

    period_to_match = period.presence || classroom.period
    unity_id ||= classroom.unity_id
    date = date.to_date

    by_year(classroom.year.to_i)
      .by_holiday_date(date)
      .includes(:optional_holiday_unity_makeups, :optional_holiday_course_makeups, :optional_holiday_general_makeups)
      .select { |holiday| holiday.applies_to_period?(period_to_match) && holiday_applies_to_unity?(holiday, unity_id) }
      .flat_map { |holiday| makeup_dates_for_classroom(holiday, classroom, unity_id) }
      .uniq
      .sort
  end

  def self.holiday_dates_for(classroom:, start_date:, end_date:, period: nil, unity_id: nil)
    classroom = classroom.is_a?(Classroom) ? classroom : Classroom.find_by(id: classroom)
    return Set.new if classroom.blank?

    period_to_match = period.presence || classroom.period
    unity_id ||= classroom.unity_id

    by_year(classroom.year.to_i)
      .by_holiday_date_between(start_date, end_date)
      .select { |holiday| holiday.applies_to_period?(period_to_match) && holiday_applies_to_unity?(holiday, unity_id) }
      .map { |holiday| holiday.holiday_date.to_date }
      .to_set
  end

  def self.make_up_dates_for(classroom:, start_date:, end_date:, period: nil, unity_id: nil)
    make_up_entries_for(
      classroom: classroom,
      start_date: start_date,
      end_date: end_date,
      period: period,
      unity_id: unity_id
    ).map { |entry| entry[:make_up_date] }.to_set
  end

  def self.make_up_entries_for(classroom:, start_date:, end_date:, period: nil, unity_id: nil)
    classroom = classroom.is_a?(Classroom) ? classroom : Classroom.find_by(id: classroom)
    return [] if classroom.blank?

    period_to_match = period.presence || classroom.period
    unity_id ||= classroom.unity_id
    start_at = start_date.to_date
    end_at = end_date.to_date

    by_year(classroom.year.to_i)
      .includes(:optional_holiday_unity_makeups, :optional_holiday_course_makeups, :optional_holiday_general_makeups)
      .each_with_object([]) do |holiday, entries|
      next unless holiday.applies_to_period?(period_to_match)
      next unless holiday_applies_to_unity?(holiday, unity_id)

      makeup_dates_for_classroom(holiday, classroom, unity_id).each do |makeup_date|
        next unless makeup_date.between?(start_at, end_at)

        entries << { holiday_date: holiday.holiday_date.to_date, make_up_date: makeup_date }
      end
    end
  end

  def self.make_up_on_date?(classroom:, date:, period: nil, unity_id: nil)
    classroom = classroom.is_a?(Classroom) ? classroom : Classroom.find_by(id: classroom)
    return false if classroom.blank? || date.blank?

    period_to_match = period.presence || classroom.period
    unity_id ||= classroom.unity_id
    date = date.to_date

    by_year(classroom.year.to_i)
      .includes(:optional_holiday_unity_makeups, :optional_holiday_course_makeups, :optional_holiday_general_makeups)
      .any? do |holiday|
      next false unless holiday.applies_to_period?(period_to_match)
      next false unless holiday_applies_to_unity?(holiday, unity_id)

      makeup_dates_for_classroom(holiday, classroom, unity_id).any? { |makeup_date| makeup_date.to_s == date.to_s }
    end
  end

  def self.make_up_holidays_on_date(classroom:, date:, period: nil, unity_id: nil)
    classroom = classroom.is_a?(Classroom) ? classroom : Classroom.find_by(id: classroom)
    return [] if classroom.blank? || date.blank?

    period_to_match = period.presence || classroom.period
    unity_id ||= classroom.unity_id
    date = date.to_date

    by_year(classroom.year.to_i)
      .includes(:optional_holiday_unity_makeups, :optional_holiday_course_makeups, :optional_holiday_general_makeups)
      .select do |holiday|
      holiday.applies_to_period?(period_to_match) &&
        holiday_applies_to_unity?(holiday, unity_id) &&
        makeup_dates_for_classroom(holiday, classroom, unity_id).any? { |makeup_date| makeup_date.to_s == date.to_s }
    end
  end

  def self.make_up_lessons_count_for(classroom:, date:, count_lessons_on_date: nil, period: nil, unity_id: nil)
    holidays = make_up_holidays_on_date(
      classroom: classroom,
      date: date,
      period: period,
      unity_id: unity_id
    )
    return 0 if holidays.blank?

    holidays.sum do |holiday|
      if count_lessons_on_date
        count = count_lessons_on_date.call(holiday.holiday_date).to_i
        count.positive? ? count : 1
      else
        1
      end
    end
  end

  def self.makeup_label
    I18n.t(MAKEUP_LABEL_I18N)
  end

  def self.format_pending_date(date, makeup_dates = [])
    return if date.blank?

    formatted = format_date(date)
    return formatted if makeup_dates.blank?

    date_value = coerce_date(date)
    makeup_set = normalize_dates(makeup_dates).to_set
    makeup_set.include?(date_value) ? "#{formatted} (#{makeup_label})" : formatted
  end

  # Datas do mesmo ponto entram juntas. Se a data também é aula da turma,
  # a aula fica na lista e a reposição aparece como outro registro.
  def self.format_pending_dates(dates, groups: [], regular_dates: [], makeup_dates: [])
    pending = normalize_dates(dates)
    regular = normalize_dates(regular_dates).to_set
    pending_set = pending.to_set
    consumed = Set.new
    items = []

    Array(groups).each do |group|
      holiday_date = coerce_date(group[:holiday_date] || group['holiday_date'])
      group_dates = normalize_dates(group[:dates] || group['dates']).select { |date| pending_set.include?(date) }
      next if group_dates.empty?

      group_dates.each { |date| consumed << date }
      regular_in_group = group_dates.select { |date| regular.include?(date) }
      items << {
        sort_date: regular_in_group.max || group_dates.first,
        kind: 1,
        text: makeup_group_text(group_dates, holiday_date)
      }
    end

    pending.each do |date|
      if consumed.include?(date)
        next unless regular.include?(date)

        items << { sort_date: date, kind: 0, text: "#{format_date(date)} (#{regular_class_label})" }
      else
        label_dates = regular.include?(date) ? [] : makeup_dates
        items << { sort_date: date, kind: 0, text: format_pending_date(date, label_dates) }
      end
    end

    items.sort_by { |item| [item[:sort_date], item[:kind]] }.map { |item| item[:text] }
  end

  def self.regular_class_label
    I18n.t('optional_holidays.regular_class_label')
  end

  def self.format_date(date)
    coerce_date(date).strftime('%d/%m/%Y')
  end

  def self.makeup_group_text(dates, holiday_date)
    formatted = dates.map { |date| format_date(date) }
    return "#{formatted.first} (#{makeup_label})" if dates.size < 2 || holiday_date.blank?

    holiday = holiday_date.strftime(dates.all? { |date| date.year == holiday_date.year } ? '%d/%m' : '%d/%m/%Y')
    "#{formatted.join(' ou ')} (#{I18n.t('optional_holidays.makeup_group_label', date: holiday)})"
  end

  def self.normalize_dates(dates)
    Array(dates).map { |date| coerce_date(date) }.compact.uniq.sort
  end

  def self.coerce_date(date)
    return if date.blank?
    return date.to_date if date.respond_to?(:to_date)

    Date.parse(date.to_s)
  end

  def self.equivalent_weekday_for_make_up(holiday_date, make_up_date)
    return if holiday_date.blank? || make_up_date.blank?
    return unless make_up_date.to_date.saturday?

    {
      1 => Workdays::MONDAY,
      2 => Workdays::TUESDAY,
      3 => Workdays::WEDNESDAY,
      4 => Workdays::THURSDAY,
      5 => Workdays::FRIDAY
    }[holiday_date.to_date.wday]
  end

  def self.holiday_applies_to_unity?(_holiday, _unity_id)
    true
  end
  private_class_method :holiday_applies_to_unity?

  def self.sibling_make_up_dates(classroom:, date:, period: nil, unity_id: nil)
    classroom = classroom.is_a?(Classroom) ? classroom : Classroom.find_by(id: classroom)
    return [] if classroom.blank? || date.blank?

    period_to_match = period.presence || classroom.period
    unity_id ||= classroom.unity_id
    date = date.to_date

    by_year(classroom.year.to_i)
      .includes(:optional_holiday_unity_makeups, :optional_holiday_course_makeups, :optional_holiday_general_makeups)
      .flat_map { |holiday|
        next [] unless holiday.applies_to_period?(period_to_match)
        next [] unless holiday_applies_to_unity?(holiday, unity_id)

        dates = makeup_dates_for_classroom(holiday, classroom, unity_id).map(&:to_date)
        dates.include?(date) ? dates : []
      }
      .uniq
      .reject { |makeup_date| makeup_date == date }
  end

  def self.frequency_recorded_on?(classroom:, dates:, discipline_id: nil)
    return false if classroom.blank? || dates.blank?

    scope = DailyFrequency.by_classroom_id(classroom.id).where(frequency_date: dates)
    if discipline_id.present?
      scope.by_discipline_id(discipline_id).exists?
    else
      scope.general_frequency.exists?
    end
  end

  def self.content_discipline_ids_recorded_on(classroom:, dates:)
    return [] if classroom.blank? || dates.blank?

    DisciplineContentRecord.joins(:content_record)
                           .where(content_records: { classroom_id: classroom.id, record_date: dates })
                           .distinct
                           .pluck(:discipline_id)
  end

  def self.content_discipline_recorded_on?(classroom:, dates:, discipline_id:, except_id: nil)
    return false if discipline_id.blank?

    scope = DisciplineContentRecord.joins(:content_record)
                                   .where(discipline_id: discipline_id)
                                   .where(content_records: { classroom_id: classroom.id, record_date: dates })
    scope = scope.where.not(id: except_id) if except_id.present?
    scope.exists?
  end

  def self.content_knowledge_area_ids_recorded_on(classroom:, dates:)
    return [] if classroom.blank? || dates.blank?

    KnowledgeAreaContentRecord.joins(:content_record, :knowledge_areas)
                              .where(content_records: { classroom_id: classroom.id, record_date: dates })
                              .distinct
                              .pluck('knowledge_areas.id')
  end

  def self.makeup_dates_for_classroom(holiday, classroom, unity_id)
    course_ids = classroom_course_ids(classroom)
    dates = if course_ids.empty?
              holiday.make_up_dates_for(unity_id)
            else
              course_ids.flat_map { |course_id| holiday.make_up_dates_for(unity_id, course_id: course_id) }
            end

    dates.compact.map(&:to_date).uniq
  end
  private_class_method :makeup_dates_for_classroom

  private

  def make_up_date_after_holiday_date
    return if make_up_date.blank? || holiday_date.blank?
    return if make_up_date > holiday_date

    errors.add(:make_up_date, :must_be_after_holiday_date)
  end

  def assign_equivalent_weekday_from_holiday
    self.equivalent_weekday = self.class.equivalent_weekday_for_make_up(holiday_date, make_up_date)
  end

  def municipal_make_up_presence_when_informed
    return unless makeup_scope_by_school?

    self.make_up_date = nil
    self.equivalent_weekday = nil
  end
end
