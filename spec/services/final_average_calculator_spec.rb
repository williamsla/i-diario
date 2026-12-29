require 'rails_helper'

RSpec.describe FinalAverageCalculator, type: :service do
  let(:classroom) { create(:classroom, :score_type_numeric) }
  let(:exam_rule) { classroom.first_exam_rule }
  let(:steps) { [double(step_number: 1), double(step_number: 2), double(step_number: 3), double(step_number: 4)] }

  before do
    exam_rule.update!(
      recovery_type: RecoveryTypes::PARALLEL,
      parallel_exams_calculation_type: ParallelExamsCalculationTypes::SUBSTITUTION,
      recovery_formula: '(Rc * 0.4) + (Se / Et * 0.6)',
      average_formula: 'Se / Et'
    )
    allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }
    allow_any_instance_of(ScoreRounder).to receive(:round) { |_rounder, score| score }
  end

  def calculate(step_scores:, step_recoveries: {}, final_recovery: nil)
    described_class.new(
      classroom: classroom,
      exam_rule: exam_rule,
      step_scores: step_scores,
      step_recoveries: step_recoveries,
      final_recovery: final_recovery,
      steps: steps
    ).calculate
  end

  it 'usa a fórmula ponderada depois de aplicar a recuperação da etapa' do
    result = calculate(
      step_scores: [4.0, 3.0, 5.0, 6.0],
      step_recoveries: { 1 => 3.5, 2 => 4.0, 3 => 7.0 },
      final_recovery: 6.5
    )

    expect(result.stage_average).to be_within(0.001).of(5.25)
    expect(result.final_average).to be_within(0.001).of(5.75)
  end

  it 'aplica a fórmula de Igaci no aluno com recuperação final maior' do
    exam_rule.update!(recovery_formula: 'Rc > (Se/Et) ? Rc : (Se/Et)')

    result = calculate(
      step_scores: [4.0, 3.0, 5.0, 6.0],
      step_recoveries: { 1 => 3.5, 2 => 4.0, 3 => 7.0 },
      final_recovery: 6.5
    )

    expect(result.stage_average).to be_within(0.001).of(5.25)
    expect(result.final_average).to eq(6.5)
    expect(result.formula).to eq('Rc > (Se/Et) ? Rc : (Se/Et)')
  end

  it 'mantém a média das etapas quando não há recuperação final' do
    result = calculate(step_scores: [7.5, 8.0, 9.0, 9.0])

    expect(result.final_average).to be_within(0.001).of(8.375)
  end

  it 'aplica a fórmula ponderada do município depois da recuperação final' do
    exam_rule.update!(recovery_formula: '((Se / Et * 2) + (Rc * 1)) / 3')

    result = calculate(step_scores: [0.0, 0.0, 0.0, 0.0], final_recovery: 10.0)

    expect(result.stage_average).to be_within(0.001).of(0.0)
    expect(result.final_average).to be_within(0.001).of(3.333)
  end

  it 'não troca a média pela recuperação quando a regra ainda não tem fórmula' do
    exam_rule.update!(recovery_formula: nil, average_formula: nil)

    result = calculate(
      step_scores: [4.0, 4.0, 7.0, 6.0],
      final_recovery: 6.5
    )

    expect(result.final_average).to be_within(0.001).of(5.25)
  end

  it 'não usa a recuperação da etapa anterior quando a última etapa não tem recuperação' do
    result = calculate(
      step_scores: [4.0, 3.0, 5.0, 6.0],
      step_recoveries: { 1 => 3.5, 2 => 4.0, 3 => 7.0 }
    )

    expect(result.stage_average).to be_within(0.001).of(5.25)
    expect(result.final_average).to be_within(0.001).of(5.25)
  end

  it 'mantém a média semestral depois da recuperação do semestre' do
    allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(true)
    two_steps = [double(step_number: 1), double(step_number: 2)]

    result = described_class.new(
      classroom: classroom,
      exam_rule: exam_rule,
      step_scores: [3.0, 2.0],
      step_recoveries: { 2 => 6.0 },
      steps: two_steps
    ).calculate

    expect(result.stage_average).to be_within(0.001).of(4.25)
    expect(result.final_average).to be_within(0.001).of(4.25)
  end

  it 'usa a média do semestre com recuperação específica' do
    exam_rule.update!(
      recovery_type: RecoveryTypes::SPECIFIC,
      recovery_formula: '(RSPM1 + RSPM2) / 2',
      average_formula: 'Se / Et'
    )
    RecoveryExamRule.create!(
      api_code: 'rsp-1',
      description: 'Recuperação do 1º semestre',
      exam_rule: exam_rule,
      steps: [1, 2],
      average: 5,
      maximum_score: 10,
      replace_lowest_score: true
    )
    RecoveryExamRule.create!(
      api_code: 'rsp-2',
      description: 'Recuperação do 2º semestre',
      exam_rule: exam_rule,
      steps: [3, 4],
      average: 5,
      maximum_score: 10,
      replace_lowest_score: true
    )

    result = calculate(
      step_scores: [4.0, 6.0, 5.0, 7.0],
      step_recoveries: { 2 => 8.0, 4 => 5.0 },
      final_recovery: 6.0
    )

    # 1º semestre: média 5,0 com recuperação 8,0 => 6,5
    # 2º semestre: média 6,0 com recuperação 5,0 => 6,0
    expect(result.final_average).to be_within(0.001).of(6.25)
  end
end
