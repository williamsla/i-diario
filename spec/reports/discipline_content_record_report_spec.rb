require 'rails_helper'
require 'pdf/reader'

RSpec.describe DisciplineContentRecordReport, type: :report do
  def pdf_text(report)
    PDF::Reader.new(StringIO.new(report.render)).pages.map(&:text).join("\n")
  end

  def school_dates(classroom)
    step = classroom.calendar.classroom_steps.first
    first_date = step.first_school_calendar_date
    second_date = (first_date + 1.day)
    second_date += 1.day while second_date.saturday? || second_date.sunday?
    [first_date, second_date]
  end

  def create_discipline_record(classroom:, teacher:, discipline:, record_date:, entry_type: nil)
    content_record = create(
      :content_record,
      :with_contents,
      classroom: classroom,
      teacher: teacher,
      record_date: record_date,
      entry_type: entry_type
    )

    create(
      :discipline_content_record,
      content_record: content_record,
      discipline: discipline,
      teacher_id: teacher.id
    )
  end

  let(:discipline) { create(:discipline) }
  let(:classroom) do
    create(
      :classroom,
      :with_teacher_discipline_classroom,
      :with_classroom_semester_steps,
      discipline: discipline
    )
  end
  let(:teacher) { classroom.teacher_discipline_classrooms.first.teacher }
  let(:entity_configuration) { create(:entity_configuration) }

  before do
    allow(GeneralConfiguration).to receive(:allow_extra_activity_on_content_records?).and_return(true)
    allow_any_instance_of(ContentRecord).to receive(:make_up_on_date?).and_return(true)
  end

  it 'conta atividade extra e reposição além do dia regular' do
    first_date, second_date = school_dates(classroom)

    records = [
      create_discipline_record(
        classroom: classroom,
        teacher: teacher,
        discipline: discipline,
        record_date: first_date
      ),
      create_discipline_record(
        classroom: classroom,
        teacher: teacher,
        discipline: discipline,
        record_date: second_date
      ),
      create_discipline_record(
        classroom: classroom,
        teacher: teacher,
        discipline: discipline,
        record_date: second_date,
        entry_type: ContentRecordEntryTypes::EXTRA_ACTIVITY
      ),
      create_discipline_record(
        classroom: classroom,
        teacher: teacher,
        discipline: discipline,
        record_date: first_date,
        entry_type: ContentRecordEntryTypes::MAKEUP
      )
    ]

    report = described_class.build(
      entity_configuration,
      classroom.unity,
      first_date,
      second_date,
      records,
      teacher,
      classroom
    )

    expect(pdf_text(report)).to include('Dias registrados: 4')
  end
end
