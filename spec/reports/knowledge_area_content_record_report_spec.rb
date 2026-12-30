require 'rails_helper'
require 'pdf/reader'

RSpec.describe KnowledgeAreaContentRecordReport, type: :report do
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

  def create_knowledge_area_record(classroom:, teacher:, knowledge_area:, record_date:, entry_type: nil)
    content_record = create(
      :content_record,
      :with_contents,
      classroom: classroom,
      teacher: teacher,
      record_date: record_date,
      entry_type: entry_type
    )

    create(
      :knowledge_area_content_record,
      content_record: content_record,
      knowledge_areas: [knowledge_area],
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
  let(:knowledge_area) { discipline.knowledge_area }
  let(:entity_configuration) { create(:entity_configuration) }

  before do
    allow(GeneralConfiguration).to receive(:allow_extra_activity_on_content_records?).and_return(true)
    allow_any_instance_of(ContentRecord).to receive(:make_up_on_date?).and_return(true)
  end

  it 'conta atividade extra e reposição além do dia regular' do
    first_date, second_date = school_dates(classroom)

    records = [
      create_knowledge_area_record(
        classroom: classroom,
        teacher: teacher,
        knowledge_area: knowledge_area,
        record_date: first_date
      ),
      create_knowledge_area_record(
        classroom: classroom,
        teacher: teacher,
        knowledge_area: knowledge_area,
        record_date: second_date
      ),
      create_knowledge_area_record(
        classroom: classroom,
        teacher: teacher,
        knowledge_area: knowledge_area,
        record_date: second_date,
        entry_type: ContentRecordEntryTypes::EXTRA_ACTIVITY
      ),
      create_knowledge_area_record(
        classroom: classroom,
        teacher: teacher,
        knowledge_area: knowledge_area,
        record_date: first_date,
        entry_type: ContentRecordEntryTypes::MAKEUP
      )
    ]

    report = described_class.build(
      entity_configuration,
      first_date,
      second_date,
      records,
      teacher
    )

    expect(pdf_text(report)).to include('Dias registrados: 4')
  end

  it 'conta atividade extra mesmo quando ela é o único registro da data' do
    first_date, = school_dates(classroom)

    records = [
      create_knowledge_area_record(
        classroom: classroom,
        teacher: teacher,
        knowledge_area: knowledge_area,
        record_date: first_date,
        entry_type: ContentRecordEntryTypes::EXTRA_ACTIVITY
      )
    ]

    report = described_class.build(
      entity_configuration,
      first_date,
      first_date,
      records,
      teacher
    )

    expect(pdf_text(report)).to include('Dias registrados: 1')
  end
end
