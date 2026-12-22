require 'rails_helper'
require 'pdf/reader'

RSpec.describe ConceptualExamReport, type: :report do
  def pdf_text(report)
    PDF::Reader.new(StringIO.new(report.render)).pages.map(&:text).join("\n")
  end

  def classroom_with_student
    classroom = create(:classroom, :with_classroom_four_bimester_steps, year: Date.current.year)
    classrooms_grade = create(:classrooms_grade, :score_type_concept, classroom: classroom)
    student = create(:student, name: 'Aluno Conceitual')
    enrollment = create(:student_enrollment, student: student, status: StudentEnrollmentStatus::STUDYING, api_code: '99')
    create(
      :student_enrollment_classroom,
      classrooms_grade: classrooms_grade,
      student_enrollment: enrollment
    )
    [classroom, student, enrollment]
  end

  def build_report(classroom, student)
    described_class.build(
      create(:entity_configuration),
      classroom.unity,
      classroom,
      StepsFetcher.new(classroom).steps.first,
      [student],
      [create(:discipline, api_code: '30')],
      {}
    )
  end

  it 'avisa que o envio ainda não terminou depois do início da última etapa' do
    classroom, student, enrollment = classroom_with_student
    classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
    allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return(enrollment.api_code => 'Cursando')

    text = pdf_text(build_report(classroom, student))

    expect(text).to include('envio das notas ao i-Educar ainda não terminou')
    expect(text).to include('envio das notas ainda em andamento')
  end

  it 'omite o aviso antes do início da última etapa' do
    classroom, student, enrollment = classroom_with_student
    classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(
      start_at: Date.current + 1,
      end_at: Date.current + 30
    )
    allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return(enrollment.api_code => 'Cursando')

    text = pdf_text(build_report(classroom, student))

    expect(text).not_to include('envio das notas ao i-Educar ainda não terminou')
  end
end
