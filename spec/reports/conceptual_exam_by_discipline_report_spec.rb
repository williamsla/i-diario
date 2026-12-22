require 'rails_helper'
require 'pdf/reader'

RSpec.describe ConceptualExamByDisciplineReport, type: :report do
  it 'avisa que o envio ainda não terminou depois do início da última etapa' do
    classroom = create(:classroom, :with_classroom_four_bimester_steps, year: Date.current.year)
    classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
    classrooms_grade = create(:classrooms_grade, :score_type_concept, classroom: classroom)
    student = create(:student, name: 'Aluno Conceitual')
    enrollment = create(:student_enrollment, student: student, status: StudentEnrollmentStatus::STUDYING, api_code: '99')
    create(
      :student_enrollment_classroom,
      classrooms_grade: classrooms_grade,
      student_enrollment: enrollment
    )
    discipline = create(:discipline, api_code: '30')
    allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Cursando')

    report = described_class.build(
      create(:entity_configuration),
      classroom.unity,
      classroom,
      [{ label: '1º bimestre', key: 1 }],
      [discipline],
      { discipline.id => [student] },
      {}
    )
    text = PDF::Reader.new(StringIO.new(report.render)).pages.map(&:text).join("\n")

    expect(text).to include('envio das notas ao i-Educar ainda não terminou')
    expect(text).to include('envio das notas ainda em andamento')
  end
end
