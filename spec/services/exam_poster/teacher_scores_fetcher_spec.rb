require 'rails_helper'

RSpec.describe ExamPoster::TeacherScoresFetcher do
  let(:year) { Date.current.year }
  let!(:discipline) { create(:discipline) }
  let!(:classroom) do
    create(
      :classroom,
      :with_classroom_semester_steps,
      :score_type_numeric_and_concept_create_rule,
      year: year
    )
  end
  let!(:teacher_discipline_classroom) do
    create(
      :teacher_discipline_classroom,
      classroom: classroom,
      discipline: discipline,
      grade: classroom.classrooms_grades.first.grade,
      score_type: ScoreTypes::NUMERIC,
      year: year
    )
  end
  let(:step) { classroom.calendar.classroom_steps.find_by!(step_number: 1) }
  let(:student) { create(:student) }
  let!(:test_setting) do
    create(
      :test_setting,
      year: year,
      exam_setting_type: ExamSettingTypes::GENERAL,
      average_calculation_type: AverageCalculationTypes::ARITHMETIC,
      maximum_score: 10,
      number_of_decimal_places: 1
    )
  end
  let!(:avaliation) do
    record = create(
      :avaliation,
      teacher_id: teacher_discipline_classroom.teacher.id,
      classroom: classroom,
      discipline: discipline,
      test_setting: test_setting,
      school_calendar: classroom.calendar.school_calendar,
      grade_ids: [classroom.classrooms_grades.first.grade_id]
    )
    record.update_column(:test_date, step.start_at.to_date + 10.days)
    record
  end
  let!(:daily_note) { create(:daily_note, avaliation: avaliation) }
  let!(:daily_note_student) do
    create(
      :daily_note_student,
      student: student,
      daily_note: daily_note,
      note: 8,
      active: true
    )
  end

  before do
    ReportQueryCache.clear!
    create(
      :student_enrollment_classroom,
      classrooms_grade: classroom.classrooms_grades.first,
      student_enrollment: create(:student_enrollment, student: student),
      joined_at: step.end_at.to_date + 1.day,
      left_at: ''
    )
  end

  describe '#fetch!' do
    subject(:fetcher) do
      described_class.new(
        teacher_discipline_classroom.teacher,
        classroom,
        discipline,
        step
      )
    end

    it 'inclui o aluno enturmado depois da etapa quando a nota foi habilitada' do
      fetcher.fetch!

      expect(fetcher.scores).to include(student)
    end

    it 'não inclui o aluno quando a nota não está ativa' do
      daily_note_student.update_columns(active: false, note: 8)
      fetcher.fetch!

      expect(fetcher.scores).not_to include(student)
    end
  end

  describe 'envio ao i-Educar' do
    let!(:exam_posting) do
      create(
        :ieducar_api_exam_posting,
        school_calendar_classroom_step: step,
        teacher: teacher_discipline_classroom.teacher
      )
    end

    it 'enfileira a média da etapa do aluno enturmado depois da etapa' do
      Sidekiq::Worker.clear_all

      ExamPoster::NumericalExamPoster.new(exam_posting, Entity.first.id).post!

      payload = Ieducar::SendPostWorker.jobs.map { |job| job['args'][2] }
      student_score = payload.lazy.map { |request|
        request.dig('notas', classroom.api_code, student.api_code, discipline.api_code) ||
          request.dig(:notas, classroom.api_code, student.api_code, discipline.api_code)
      }.find(&:present?)

      expect(student_score).to be_present
      expect(student_score['nota'] || student_score[:nota]).to eq(8.0)
    end
  end
end
