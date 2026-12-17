# frozen_string_literal: true

# Números de aula da frequência por disciplina.
# O quadro só sugere a aula normal. Reposição e atividade extra ficam com
# os números que o professor escolher, porque outro turno pode repetir 1 e 2.
class DailyFrequencyLessonNumbers
  def self.sequence_after(board_numbers, count)
    lessons = count.to_i
    return [] if lessons <= 0

    board = normalize(board_numbers)
    start = board.empty? ? 1 : board.max + 1
    (start...(start + lessons)).to_a
  end

  def self.covered?(board_numbers:, lesson_count:, recorded_numbers:, school_day:)
    lessons = lesson_count.to_i
    return nil if lessons <= 0

    board = normalize(board_numbers)
    return nil if school_day && board.empty?

    expected = sequence_after(board, lessons)
    recorded = normalize(recorded_numbers)
    (expected - recorded).empty?
  end

  def self.makeup_recorded?(classroom:, discipline_id:, date:, recorded_numbers:, school_day:)
    planner = new(classroom: classroom, discipline_id: discipline_id, date: date)
    rows = planner.frequency_rows_on(date)
    return true if rows.any? { |number, entry_type, period| makeup_row?(planner, date, number, entry_type, period) }

    numbers = if rows.any?
                rows.reject { |_, entry_type, _| entry_type.to_s == ContentRecordEntryTypes::EXTRA_ACTIVITY }
                    .map(&:first)
              else
                recorded_numbers
              end

    covered?(
      board_numbers: planner.board_numbers_on(date),
      lesson_count: planner.holiday_lesson_count,
      recorded_numbers: numbers,
      school_day: school_day
    )
  end

  # Frequência geral: reposição explícita, ou o registro antigo (sem tipo)
  # num dia em que o professor não tem aula.
  def self.general_makeup_recorded?(classroom:, dates:, school_day:)
    return false if classroom.blank? || dates.blank?

    rows = DailyFrequency.general_frequency
                         .by_classroom_id(classroom.id)
                         .where(frequency_date: dates)
                         .pluck(:frequency_date, :entry_type)
    school_dates = school_day.respond_to?(:call) ? nil : Array(school_day).map(&:to_date).to_set

    rows.any? do |frequency_date, entry_type|
      type = entry_type.to_s
      next true if type == ContentRecordEntryTypes::MAKEUP
      next false if type == ContentRecordEntryTypes::EXTRA_ACTIVITY

      day = frequency_date.to_date
      on_school_day = school_dates ? school_dates.include?(day) : school_day.call(day)
      !on_school_day
    end
  end

  # Aula do quadro no mesmo turno continua sendo a frequência normal,
  # mesmo que tenha sido gravada com o tipo reposição.
  def self.makeup_row?(planner, date, number, entry_type, period = nil)
    return false unless entry_type.to_s == ContentRecordEntryTypes::MAKEUP
    return true if period.blank?

    period_board = planner.board_numbers_on(date, period: period)
    period_board.blank? || !period_board.include?(number.to_i)
  end

  def self.normalize(numbers)
    Array(numbers).map(&:to_i).select(&:positive?).uniq.sort
  end

  def initialize(classroom:, discipline_id:, date:)
    @classroom = classroom
    @discipline_id = discipline_id
    @date = date.to_date
  end

  def selectable_numbers(board_numbers)
    self.class.normalize(board_numbers)
  end

  def choose_class_numbers?
    holiday_lesson_count.positive? || GeneralConfiguration.allow_extra_activity_on_content_records?
  end

  def makeup_launch_recorded?(school_day:)
    return true if recorded_on_sibling?

    self.class.makeup_recorded?(
      classroom: @classroom,
      discipline_id: @discipline_id,
      date: @date,
      recorded_numbers: recorded_numbers_on(@date),
      school_day: school_day
    ) == true
  end

  def holiday_lesson_count
    return @holiday_lesson_count if defined?(@holiday_lesson_count)

    fetcher = LessonBoardsFetcher.new(nil)
    holidays = OptionalHoliday.make_up_holidays_on_date(
      classroom: @classroom,
      date: @date,
      unity_id: @classroom.unity_id
    )
    @holiday_lesson_count = Array(holidays).sum do |holiday|
      fetcher.count_lessons(@classroom.id, @discipline_id, holiday.holiday_date).to_i
    end
  end

  def recorded_on_sibling?
    return @recorded_on_sibling if defined?(@recorded_on_sibling)

    @recorded_on_sibling = sibling_dates.any? { |sibling| makeup_covered_on?(sibling) }
  end

  def board_numbers_on(date, period: nil)
    weekday = SchoolSaturdaysMapping.weekday_name_for(date)
    LessonsBoard.allocations_on_date(
      classroom_id: @classroom.id,
      date: date,
      weekday: weekday,
      discipline_id: @discipline_id,
      period: period
    ).map { |allocation| allocation.lessons_board_lesson&.lesson_number&.to_i }
      .select(&:positive?)
      .uniq
      .sort
  end

  def frequency_rows_on(date)
    DailyFrequency.by_classroom_id(@classroom.id)
                  .by_discipline_id(@discipline_id)
                  .by_frequency_date(date)
                  .pluck(:class_number, :entry_type, :period)
  end

  private

  def makeup_covered_on?(date)
    self.class.makeup_recorded?(
      classroom: @classroom,
      discipline_id: @discipline_id,
      date: date,
      recorded_numbers: [],
      school_day: false
    ) == true
  end

  def recorded_numbers_on(date)
    frequency_rows_on(date).map(&:first)
  end

  def sibling_dates
    @sibling_dates ||= OptionalHoliday.sibling_make_up_dates(
      classroom: @classroom,
      date: @date,
      unity_id: @classroom.unity_id
    ).map(&:to_date)
  end
end
