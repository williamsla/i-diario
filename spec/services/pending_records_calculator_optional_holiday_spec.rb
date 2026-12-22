require 'rails_helper'

RSpec.describe PendingRecordsCalculator, type: :service do
  subject(:calculator) { described_class.new(school_year: Date.current.year) }

  describe '#content_dates_and_makeups' do
    it 'keeps the regular class date when the same day also has a makeup record' do
      date = Date.new(2026, 7, 31)
      dates, makeups, regulars = calculator.send(
        :content_dates_and_makeups,
        [[date, 'makeup'], [date, nil]]
      )

      expect(dates).to eq([date, date])
      expect(makeups).to include(date)
      expect(regulars).to include(date)
    end
  end

  describe '#apply_optional_holidays!' do
    let(:unity) { create(:unity) }
    let(:classroom) { create(:classroom, unity: unity, period: Periods::VESPERTINE, year: Date.current.year) }
    let(:holiday_date) { Date.new(Date.current.year, 8, 24) }
    let(:make_up_date) { Date.new(Date.current.year, 8, 29) }

    before do
      create(
        :optional_holiday,
        year: classroom.year,
        holiday_date: holiday_date,
        make_up_date: make_up_date,
        periods: %w[2],
        makeup_scope: OptionalHolidayMakeupScope::MUNICIPAL
      )
      allow(calculator).to receive(:get_equivalent_weekday_number) { |date| date.wday }
      allow(calculator).to receive(:lessons_board_archive_date).and_return(nil)
    end

    def apply_makeups(weekday_numbers:, frequency_dates_set: [], content_dates_set: [])
      pending_frequency_dates = []
      pending_content_dates = []
      makeup_dates = calculator.send(
        :apply_optional_holidays!,
        pending_frequency_dates,
        pending_content_dates,
        classroom,
        classroom.period,
        holiday_date,
        make_up_date,
        Date.current,
        frequency_dates_set: frequency_dates_set,
        content_dates_set: content_dates_set,
        frequency_weekday_numbers: weekday_numbers,
        content_weekday_numbers: weekday_numbers,
        discarded_weekday_numbers: []
      )

      [pending_frequency_dates, pending_content_dates, makeup_dates]
    end

    it 'includes the makeup date when the discipline had class on the optional holiday' do
      pending_frequency_dates, pending_content_dates, makeup_dates = apply_makeups(
        weekday_numbers: [holiday_date.wday]
      )

      expect(pending_frequency_dates).to include(make_up_date)
      expect(pending_content_dates).to include(make_up_date)
      expect(makeup_dates).to include(make_up_date)
    end

    it 'does not include the makeup date when the discipline had no class on the optional holiday' do
      pending_frequency_dates, pending_content_dates, makeup_dates = apply_makeups(
        weekday_numbers: [holiday_date.wday == 1 ? 2 : 1]
      )

      expect(pending_frequency_dates).not_to include(make_up_date)
      expect(pending_content_dates).not_to include(make_up_date)
      expect(makeup_dates).not_to include(make_up_date)
    end

    it 'does not mark the makeup date as pending when frequency and content are already recorded' do
      pending_frequency_dates, pending_content_dates, _makeup_dates = apply_makeups(
        weekday_numbers: [holiday_date.wday],
        frequency_dates_set: [make_up_date],
        content_dates_set: [make_up_date]
      )

      expect(pending_frequency_dates).not_to include(make_up_date)
      expect(pending_content_dates).not_to include(make_up_date)
    end

    it 'lists every makeup date until one of them is recorded' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)

      pending_frequency_dates, pending_content_dates, = apply_makeups_until(
        second_date,
        weekday_numbers: [holiday_date.wday]
      )

      expect(pending_frequency_dates).to include(make_up_date, second_date)
      expect(pending_content_dates).to include(make_up_date, second_date)
    end

    it 'keeps the makeup pending when the school day only has the regular class recorded' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)

      pending_content_dates = apply_school_day_makeups(
        second_date,
        content_dates_set: [make_up_date],
        makeup_content_dates: [],
        content_school_days: [make_up_date]
      )

      expect(pending_content_dates).to include(make_up_date, second_date)
    end

    it 'drops the makeup when the school day record has twice the lessons on the board' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)
      allow(calculator).to receive(:lessons_board_count_for).with(classroom.id, 99, make_up_date).and_return(2)

      pending_content_dates = apply_school_day_makeups(
        second_date,
        content_dates_set: [make_up_date],
        makeup_content_dates: [],
        content_school_days: [make_up_date],
        content_class_numbers: { make_up_date => 4 },
        discipline_id: 99
      )

      expect(pending_content_dates).not_to include(make_up_date, second_date)
    end

    it 'keeps the makeup pending when the school day record matches the lessons board' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)
      allow(calculator).to receive(:lessons_board_count_for).with(classroom.id, 99, make_up_date).and_return(2)

      pending_content_dates = apply_school_day_makeups(
        second_date,
        content_dates_set: [make_up_date],
        makeup_content_dates: [],
        content_school_days: [make_up_date],
        content_class_numbers: { make_up_date => 2 },
        discipline_id: 99
      )

      expect(pending_content_dates).to include(make_up_date, second_date)
    end

    it 'drops the remaining makeup dates after the makeup record is saved on the school day' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)

      pending_content_dates = apply_school_day_makeups(
        second_date,
        content_dates_set: [make_up_date],
        makeup_content_dates: [make_up_date],
        content_school_days: [make_up_date]
      )

      expect(pending_content_dates).not_to include(make_up_date, second_date)
    end

    it 'drops the remaining makeup dates after one date is recorded' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)

      pending_frequency_dates, pending_content_dates, = apply_makeups_until(
        second_date,
        weekday_numbers: [holiday_date.wday],
        frequency_dates_set: [make_up_date],
        content_dates_set: [make_up_date]
      )

      expect(pending_frequency_dates).not_to include(make_up_date, second_date)
      expect(pending_content_dates).not_to include(make_up_date, second_date)
    end

    it 'drops both makeup dates when the school day frequency of the regular class is recorded' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)

      pending_frequency_dates = apply_frequency_makeups(
        second_date,
        frequency_dates_set: [make_up_date],
        frequency_class_numbers: { make_up_date => [1, 2] },
        frequency_school_days: [make_up_date]
      )

      expect(pending_frequency_dates).not_to include(make_up_date, second_date)
    end

    it 'drops both makeup dates when the makeup class numbers were recorded' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)
      allow(DailyFrequencyLessonNumbers).to receive(:makeup_recorded?).and_return(true)

      pending_frequency_dates = apply_frequency_makeups(
        second_date,
        frequency_dates_set: [make_up_date],
        frequency_class_numbers: { make_up_date => [1, 2, 3, 4] },
        frequency_school_days: [make_up_date]
      )

      expect(pending_frequency_dates).not_to include(make_up_date, second_date)
    end

    it 'drops the general makeup when the regular class frequency is recorded on the school day' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)

      makeup_dates = calculator.send(
        :general_makeup_dates_for,
        Set.new,
        [make_up_date],
        [make_up_date]
      )

      pending_frequency_dates = apply_frequency_makeups(
        second_date,
        frequency_dates_set: [make_up_date],
        frequency_school_days: [make_up_date],
        general_makeup_dates: makeup_dates
      )

      expect(pending_frequency_dates).not_to include(make_up_date, second_date)
    end

    it 'drops the general makeup when a makeup frequency exists' do
      second_date = make_up_date + 7.days
      holiday = OptionalHoliday.order(:id).last
      create(:optional_holiday_general_makeup, optional_holiday: holiday, make_up_date: second_date, user: holiday.user)

      pending_frequency_dates = apply_frequency_makeups(
        second_date,
        frequency_dates_set: [make_up_date],
        frequency_school_days: [make_up_date],
        general_makeup_dates: Set.new([second_date])
      )

      expect(pending_frequency_dates).not_to include(make_up_date, second_date)
    end

    def apply_frequency_makeups(end_date, frequency_dates_set:, frequency_class_numbers: nil,
                                frequency_school_days: [], general_makeup_dates: nil)
      pending_frequency_dates = []
      calculator.send(
        :apply_optional_holidays!,
        pending_frequency_dates,
        [],
        classroom,
        classroom.period,
        holiday_date,
        end_date,
        Date.current,
        frequency_dates_set: frequency_dates_set,
        content_dates_set: [],
        frequency_class_numbers: frequency_class_numbers,
        frequency_school_days: frequency_school_days,
        general_makeup_dates: general_makeup_dates,
        discipline_id: 99,
        frequency_weekday_numbers: [holiday_date.wday],
        content_weekday_numbers: [holiday_date.wday],
        discarded_weekday_numbers: [],
        makeup_groups: { frequency: [], content: [] }
      )
      pending_frequency_dates
    end

    def apply_school_day_makeups(end_date, content_dates_set:, makeup_content_dates:, content_school_days:,
                                 content_class_numbers: nil, discipline_id: nil)
      pending_content_dates = []
      calculator.send(
        :apply_optional_holidays!,
        [],
        pending_content_dates,
        classroom,
        classroom.period,
        holiday_date,
        end_date,
        Date.current,
        frequency_dates_set: [],
        content_dates_set: content_dates_set,
        makeup_content_dates: makeup_content_dates,
        content_school_days: content_school_days,
        content_class_numbers: content_class_numbers,
        discipline_id: discipline_id,
        frequency_weekday_numbers: [holiday_date.wday],
        content_weekday_numbers: [holiday_date.wday],
        discarded_weekday_numbers: [],
        makeup_groups: { frequency: [], content: [] }
      )
      pending_content_dates
    end

    def apply_makeups_until(end_date, weekday_numbers:, frequency_dates_set: [], content_dates_set: [])
      pending_frequency_dates = []
      pending_content_dates = []
      calculator.send(
        :apply_optional_holidays!,
        pending_frequency_dates,
        pending_content_dates,
        classroom,
        classroom.period,
        holiday_date,
        end_date,
        Date.current,
        frequency_dates_set: frequency_dates_set,
        content_dates_set: content_dates_set,
        frequency_weekday_numbers: weekday_numbers,
        content_weekday_numbers: weekday_numbers,
        discarded_weekday_numbers: []
      )

      [pending_frequency_dates, pending_content_dates]
    end
  end
end
