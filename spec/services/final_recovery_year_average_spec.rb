require 'rails_helper'

RSpec.describe FinalRecoveryYearAverage, type: :service do
  let(:classroom) { double(:classroom, id: 2) }
  let(:discipline) { double(:discipline, id: 3) }
  let(:student) { double(:student, id: 1) }
  let(:first_step) { double(:step, id: 10) }
  let(:second_step) { double(:step, id: 11) }
  let(:calculator) { instance_double(StudentAverageCalculator) }
  let(:rounder) { instance_double(ScoreRounder) }
  let(:service) { described_class.new(classroom, discipline) }

  before do
    allow(StepsFetcher).to receive(:new).with(classroom).and_return(double(steps: [first_step, second_step]))
    allow(StudentAverageCalculator).to receive(:new).with(student).and_return(calculator)
    allow(ScoreRounder).to receive(:new).and_return(rounder)
    allow(rounder).to receive(:round) { |score| score }
    allow(ExamRuleFetcher).to receive(:fetch).with(classroom, student).and_return(
      double(average_for_promotion: 6)
    )
  end

  it 'dispensa a recuperação final quando a etapa do i-Educar completa a média' do
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, first_step, ieducar_fallback: false)
      .and_return(nil)
    allow(StudentStepAverage).to receive(:ieducar_average)
      .with(student: student, classroom: classroom, discipline: discipline, step: first_step)
      .and_return(8.0)
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, second_step, ieducar_fallback: false)
      .and_return(8.0)

    expect(service.above_promotion?(student)).to eq(true)
  end

  it 'mantém o aluno em exame quando a média com a nota do i-Educar fica abaixo' do
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, first_step, ieducar_fallback: false)
      .and_return(nil)
    allow(StudentStepAverage).to receive(:ieducar_average)
      .with(student: student, classroom: classroom, discipline: discipline, step: first_step)
      .and_return(4.0)
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, second_step, ieducar_fallback: false)
      .and_return(5.0)

    expect(service.above_promotion?(student)).to eq(false)
  end

  it 'mantém a lista do i-Educar quando o ano inteiro foi lançado nesta turma' do
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, first_step, ieducar_fallback: false)
      .and_return(8.0)
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, second_step, ieducar_fallback: false)
      .and_return(8.0)

    expect(service.above_promotion?(student)).to eq(false)
  end

  it 'mantém o aluno em exame quando a etapa anterior não tem média' do
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, first_step, ieducar_fallback: false)
      .and_return(nil)
    allow(StudentStepAverage).to receive(:ieducar_average)
      .with(student: student, classroom: classroom, discipline: discipline, step: first_step)
      .and_return(nil)
    allow(StudentEnrollmentClassroom).to receive(:joined_classroom_after_step?).and_return(false)
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, second_step, ieducar_fallback: false)
      .and_return(8.0)

    expect(service.above_promotion?(student)).to eq(false)
  end

  it 'busca a média no i-Educar quando o aluno entrou depois da etapa e ainda não há média gravada' do
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, first_step, ieducar_fallback: false)
      .and_return(nil)
    allow(StudentStepAverage).to receive(:ieducar_average)
      .with(student: student, classroom: classroom, discipline: discipline, step: first_step)
      .and_return(nil)
    allow(StudentEnrollmentClassroom).to receive(:joined_classroom_after_step?)
      .with(student_id: student.id, classroom_id: classroom.id, step: first_step)
      .and_return(true)
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, first_step, ieducar_fallback: true)
      .and_return(8.0)
    allow(calculator).to receive(:calculate)
      .with(classroom, discipline, second_step, ieducar_fallback: false)
      .and_return(8.0)

    expect(service.above_promotion?(student)).to eq(true)
  end
end
