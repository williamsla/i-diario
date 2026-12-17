require 'rails_helper'

RSpec.describe AvaliationBatchGrades::IeducarNote, type: :service do
  let(:year) { Date.current.year }
  let(:student) { create(:student) }
  let(:unity) { create(:unity) }
  let(:classroom) { create(:classroom, unity: unity, year: year) }
  let(:other_classroom) { create(:classroom, unity: unity, year: year) }
  let(:grade) { create(:classrooms_grade, :score_type_numeric, classroom: classroom) }
  let(:other_grade) { create(:classrooms_grade, :score_type_numeric, classroom: other_classroom) }
  let(:current_enrollment) { create(:student_enrollment, student: student, api_code: '100', active: 0) }
  let(:previous_enrollment) { create(:student_enrollment, student: student, api_code: '50') }
  let(:fetcher) { instance_double(StudentAverageFromIeducarFetcher) }
  let(:service) { described_class.new(fetcher: fetcher) }

  before do
    create(
      :student_enrollment_classroom,
      student_enrollment: current_enrollment,
      classrooms_grade: grade,
      joined_at: "#{year}-01-01",
      left_at: "#{year}-03-01"
    )
    create(
      :student_enrollment_classroom,
      student_enrollment: previous_enrollment,
      classrooms_grade: other_grade,
      joined_at: "#{year}-03-01",
      left_at: ''
    )
    create(
      :student_enrollment_classroom,
      student_enrollment: current_enrollment,
      classrooms_grade: other_grade,
      joined_at: "#{year}-03-01",
      left_at: ''
    )
  end

  it 'consulta primeiro a matrícula desta turma, mesmo inativa' do
    expect(fetcher).to receive(:fetch_from_enrollments) do |enrollments, discipline_api_code, step_number|
      expect(enrollments.map { |enrollment, classroom_code| [enrollment.api_code, classroom_code] }).to eq([
        ['100', classroom.api_code],
        ['50', other_classroom.api_code]
      ])
      expect(discipline_api_code).to eq('30')
      expect(step_number).to eq(1)
      7.5
    end

    score = service.for_student(
      student: student,
      classroom_enrollment_ids: [current_enrollment.id],
      year: year,
      discipline_api_code: '30',
      step_number: 1,
      classroom_code: classroom.api_code
    )

    expect(score).to eq(7.5)
  end

  it 'não consulta o i-Educar sem disciplina ou etapa' do
    expect(fetcher).not_to receive(:fetch_from_enrollments)

    expect(
      service.for_student(
        student: student,
        classroom_enrollment_ids: [current_enrollment.id],
        year: year,
        discipline_api_code: nil,
        step_number: 1,
        classroom_code: classroom.api_code
      )
    ).to be_nil
  end
end
