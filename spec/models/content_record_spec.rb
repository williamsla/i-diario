require 'rails_helper'

RSpec.describe ContentRecord, type: :model do
  let(:current_school_calendar_fetcher) { create(:school_calendar, :with_one_step) }

  subject {
    build(
      :content_record,
      :with_contents
    )
  }

  describe 'associations' do
    it { expect(subject).to belong_to(:classroom) }
    it { expect(subject).to belong_to(:teacher) }
    it { expect(subject).to have_one(:discipline_content_record) }
    it { expect(subject).to have_one(:knowledge_area_content_record) }
    it { expect(subject).to have_many(:content_records_contents) }
    it { expect(subject).to have_many(:content_record_attachments) }
  end

  describe 'validations' do
    it { expect(subject).to validate_presence_of(:classroom) }
    it { expect(subject).to validate_presence_of(:record_date) }

    it 'should validate if record_date is today or before today' do
      allow(subject).to receive(:school_calendar).and_return(current_school_calendar_fetcher)
      today = Date.current
      subject.record_date = today + 1.day

      expect(subject).to_not be_valid
      expect(
        subject.errors.messages[:record_date]
      ).to include("deve ser igual ou antes de #{today.strftime('%d/%m/%Y')}")
    end

    it 'should validate if there is at least one content id' do
      expect(subject).to_not be_valid
      expect(subject.errors.full_messages).to include('Conteúdos Ao menos um conteúdo deve ser selecionado')
    end

    it 'should validate daily_activities_record if set to be always required' do
      GeneralConfiguration.current
                          .update(require_daily_activities_record: RequireDailyActivitiesRecordTypes::ALWAYS)
      expect(subject).to validate_presence_of(:daily_activities_record)
    end

    it 'should not validate daily_activities_record if set to be not required' do
      GeneralConfiguration.current
                          .update(require_daily_activities_record: RequireDailyActivitiesRecordTypes::DOES_NOT_REQUIRE)
      expect(subject).to_not validate_presence_of(:daily_activities_record)
    end

    context 'required only for discipline content record' do
      before(:each) do
        GeneralConfiguration.current
                            .update(
                              require_daily_activities_record:
                                RequireDailyActivitiesRecordTypes::ON_DISCIPLINE_CONTENT_RECORDS
                            )
      end

      it 'should validate if created by discipline content record' do
        subject.creator_type = 'discipline_content_record'
        expect(subject).to validate_presence_of(:daily_activities_record)
      end

      it 'should not validate if created by knowledge area record' do
        subject.creator_type = 'knowledge_area_content_record'
        expect(subject).to_not validate_presence_of(:daily_activities_record)
      end
    end

    context 'required only for knowledge area content record' do
      before(:each) do
        GeneralConfiguration.current
                            .update(
                              require_daily_activities_record:
                                RequireDailyActivitiesRecordTypes::ON_KNOWLEDGE_AREA_CONTENT_RECORDS
                            )
      end

      it 'should validate if created by knowledge area record' do
        subject.creator_type = 'knowledge_area_content_record'
        expect(subject).to validate_presence_of(:daily_activities_record)
      end

      it 'should not validate if created by discipline content record' do
        subject.creator_type = 'discipline_content_record'
        expect(subject).to_not validate_presence_of(:daily_activities_record)
      end
    end

    it 'allows a blank student on AEE classrooms' do
      allow(AeeDetectable).to receive(:classroom_aee?).and_return(true)
      subject.student = nil

      subject.valid?

      expect(subject.errors[:student_id]).to be_blank
    end
  end

  describe '#show_optional_holiday_makeup_label?' do
    let(:unity) { create(:unity) }
    let(:school_calendar) { create(:school_calendar, :with_one_step, unity: unity, opened_year: true) }
    let(:teacher) { create(:teacher) }
    let(:discipline) { create(:discipline) }
    let(:classroom) do
      create(
        :classroom,
        :with_classroom_trimester_steps,
        :score_type_numeric,
        unity: unity,
        school_calendar: school_calendar,
        year: school_calendar.year,
        period: Periods::MATUTINAL
      )
    end
    let(:record_date) do
      date = Date.new(school_calendar.year, 11, 13)
      date -= 1 until date.friday?
      date
    end
    let(:teacher_discipline_classroom) do
      create(
        :teacher_discipline_classroom,
        classroom: classroom,
        teacher: teacher,
        discipline: discipline,
        grade: classroom.classrooms_grades.first.grade,
        year: classroom.year
      )
    end

    before do
      create(
        :optional_holiday,
        year: classroom.year,
        holiday_date: record_date - 7.days,
        make_up_date: record_date,
        periods: [classroom.period.to_s],
        makeup_scope: OptionalHolidayMakeupScope::MUNICIPAL
      )
    end

    def allocate_discipline_on(date, allocated_discipline = discipline)
      classrooms_grade = classroom.classrooms_grades.first
      lessons_board = LessonsBoard.find_by(classrooms_grade: classrooms_grade) ||
                      create(:lessons_board, classrooms_grade: classrooms_grade, period: classroom.period)
      lesson = create(:lessons_board_lesson, lessons_board: lessons_board, lesson_number: 1)
      link = allocated_discipline == discipline ? teacher_discipline_classroom : create(
        :teacher_discipline_classroom,
        classroom: classroom,
        teacher: teacher,
        discipline: allocated_discipline,
        grade: classrooms_grade.grade,
        year: classroom.year
      )
      create(
        :lessons_board_lesson_weekday,
        lessons_board_lesson: lesson,
        teacher_discipline_classroom: link,
        weekday: %w[sunday monday tuesday wednesday thursday friday saturday][date.wday]
      )
    end

    def build_record
      ContentRecord.new(
        teacher: teacher,
        classroom: classroom,
        record_date: record_date
      )
    end

    it 'não marca a aula normal quando a reposição cai no mesmo dia da aula' do
      allocate_discipline_on(record_date)
      content_record = build_record

      expect(content_record.show_optional_holiday_makeup_label?(discipline_ids: discipline.id)).to eq(false)
    end

    it 'marca a reposição quando a disciplina não tem aula normal nesse dia' do
      other_discipline = create(:discipline)
      allocate_discipline_on(record_date, other_discipline)
      content_record = build_record

      expect(content_record.show_optional_holiday_makeup_label?(discipline_ids: discipline.id)).to eq(true)
    end

    it 'marca o dia que é só reposição, sem aula normal no quadro' do
      teacher_discipline_classroom
      content_record = build_record

      expect(content_record.show_optional_holiday_makeup_label?(discipline_ids: discipline.id)).to eq(true)
    end
  end
end
