# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OptionalHolidayCalendarSynchronizer do
  let(:entity) { Entity.find_by(domain: 'test.host') }
  around(:each) do |example|
    entity.using_connection { example.run }
  end

  let(:unity) { create(:unity) }
  let!(:school_calendar) { create(:school_calendar, :with_one_step, unity: unity) }
  let(:user) { create(:user) }
  let(:holiday) do
    create(
      :optional_holiday,
      year: school_calendar.year,
      user: user,
      holiday_date: Date.new(school_calendar.year, 5, 15),
      make_up_date: Date.new(school_calendar.year, 5, 17),
      periods: %w[2],
      makeup_scope: OptionalHolidayMakeupScope::MUNICIPAL
    )
  end

  it 'marks only the optional holiday as a day without school' do
    allow(SchoolCalendarEventDays).to receive(:update_school_days)

    described_class.new(holiday).sync

    events = SchoolCalendarEvent.where(optional_holiday_id: holiday.id, school_calendar_id: school_calendar.id)
    expect(events.map(&:event_type)).to eq([EventTypes::NO_SCHOOL])
    expect(events.first.start_date).to eq(holiday.holiday_date)
    expect(events.first.periods).to eq(%w[2])
  end

  it 'does not create or change school-day events when makeup dates are informed' do
    allow(SchoolCalendarEventDays).to receive(:update_school_days)
    described_class.new(holiday).sync
    snapshot = school_day_snapshot

    create(
      :optional_holiday_general_makeup,
      optional_holiday: holiday,
      make_up_date: holiday.make_up_date + 7.days,
      user: user
    )
    course = create(:course, description: 'Fundamental')
    create(:classroom, unity: unity, year: school_calendar.year).tap do |classroom|
      create(:classrooms_grade, classroom: classroom, grade: create(:grade, course: course))
    end
    create(
      :optional_holiday_course_makeup,
      optional_holiday: holiday,
      course: course,
      make_up_date: holiday.make_up_date + 2.days
    )

    described_class.new(holiday).sync

    expect(school_day_snapshot).to eq(snapshot)
  end

  def school_day_snapshot
    SchoolCalendarEvent.where(school_calendar_id: school_calendar.id).order(:id).map do |event|
      event.attributes.slice(
        'id', 'event_type', 'start_date', 'end_date', 'equivalent_weekday', 'coverage', 'course_id', 'legend'
      )
    end
  end
end
