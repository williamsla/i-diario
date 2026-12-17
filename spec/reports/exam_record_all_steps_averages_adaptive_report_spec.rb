require 'rails_helper'
require 'pdf/reader'

RSpec.describe ExamRecordAllStepsAveragesAdaptiveReport, type: :report do
  it 'exibe a situação da disciplina vinda do i-educar' do
    entity_configuration = create(:entity_configuration)
    discipline = create(:discipline, api_code: '30')
    classroom = create(
      :classroom,
      :with_classroom_semester_steps,
      :with_student_enrollment_classroom,
      year: Date.current.year
    )
    enrollment = classroom.student_enrollment_classrooms.first.student_enrollment
    enrollment.update!(api_code: '99')

    allow_any_instance_of(ClassCouncilAverageCalculator).to receive(:calculate).and_return(8.0)
    allow_any_instance_of(SchoolTermAverageCalculator).to receive(:calculate) { |_calculator, average, _recovery| average }
    allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Aprovado')

    report = described_class.build(
      entity_configuration,
      create(:teacher),
      classroom.year,
      classroom,
      discipline,
      classroom.calendar.classroom_steps.to_a,
      [enrollment]
    )
    text = PDF::Reader.new(StringIO.new(report.render)).pages.map(&:text).join("\n")

    expect(text).to include('Situação')
    expect(text).to include('Aprovado')
    expect(text).to include(enrollment.student.name)
  end
end