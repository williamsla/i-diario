# frozen_string_literal: true

class OptionalHolidayCalendarSynchronizer
  HOLIDAY_EVENT_TYPE = EventTypes::NO_SCHOOL

  def initialize(optional_holiday)
    @optional_holiday = optional_holiday
  end

  def sync
    calendars = SchoolCalendar.by_year(@optional_holiday.year)
    holiday_events = []

    calendars.find_each do |school_calendar|
      holiday_events << upsert_event(
        school_calendar: school_calendar,
        event_type: HOLIDAY_EVENT_TYPE,
        date: @optional_holiday.holiday_date,
        description: @optional_holiday.description,
        legend: OptionalHoliday::HOLIDAY_LEGEND,
        equivalent_weekday: nil,
        show_in_frequency_record: true
      )
    end

    destroy_stale_holiday_events(calendars)

    created_holiday_events = holiday_events.compact
    if created_holiday_events.any?
      SchoolCalendarEventDays.update_school_days(
        calendars,
        created_holiday_events,
        'create',
        @optional_holiday.holiday_date,
        @optional_holiday.holiday_date
      )
    end
  end

  def destroy_events
    events = @optional_holiday.school_calendar_events.to_a
    calendars = SchoolCalendar.where(id: events.map(&:school_calendar_id).uniq)

    if events.any?
      SchoolCalendarEventDays.update_school_days(
        calendars,
        events.select { |event| event.event_type == HOLIDAY_EVENT_TYPE },
        'destroy',
        @optional_holiday.holiday_date,
        @optional_holiday.holiday_date
      )
    end

    events.each do |event|
      event.keep_teacher_records = true
      event.destroy
    end
  end

  private

  def destroy_stale_holiday_events(calendars)
    expected_ids = calendars.map { |calendar| [calendar.id, @optional_holiday.holiday_date.to_date] }

    @optional_holiday.school_calendar_events.where(event_type: HOLIDAY_EVENT_TYPE).find_each do |event|
      next if expected_ids.include?([event.school_calendar_id, event.start_date.to_date])

      event.keep_teacher_records = true
      event.destroy
    end
  end

  def upsert_event(school_calendar:, event_type:, date:, description:, legend:, equivalent_weekday:, show_in_frequency_record:, course_id: nil, coverage: EventCoverageType::BY_UNITY)
    event = SchoolCalendarEvent.find_or_initialize_by(
      school_calendar_id: school_calendar.id,
      optional_holiday_id: @optional_holiday.id,
      event_type: event_type,
      course_id: course_id,
      start_date: date
    )

    event.assign_attributes(
      description: description,
      start_date: date,
      end_date: date,
      periods: @optional_holiday.effective_periods,
      legend: legend,
      equivalent_weekday: equivalent_weekday,
      show_in_frequency_record: show_in_frequency_record,
      coverage: coverage,
      course_id: course_id
    )

    if event.save
      event
    else
      Rails.logger.warn(
        "[OptionalHolidayCalendarSynchronizer] Não foi possível salvar evento #{event_type} " \
        "para calendário #{school_calendar.id}: #{event.errors.full_messages.join(', ')}"
      )
      nil
    end
  end
end
