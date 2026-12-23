require 'rails_helper'

RSpec.describe ExamRule, type: :model do
  let(:exam_rule) { create(:exam_rule) }

  it 'usa a fórmula gravada na regra quando o cadastro de fórmulas ainda não chegou' do
    exam_rule.update!(
      average_formula: 'Se / Et',
      recovery_formula: 'Rc > (Se/Et) ? Rc : (Se/Et)',
      recovery_formula_replace_lowest: false
    )

    expect(exam_rule.average_formula_expression).to eq('Se / Et')
    expect(exam_rule.recovery_formula_expression).to eq('Rc > (Se/Et) ? Rc : (Se/Et)')
    expect(exam_rule.recovery_formula_replaces_lowest?).to eq(false)
  end

  it 'prefere a fórmula sincronizada do i-Educar' do
    AverageFormula.create!(
      api_code: '9',
      name: 'Recuperação Igaci',
      expression: 'Rc > (Se/Et) ? Rc : (Se/Et)',
      formula_type: AverageFormula::MEDIA_RECUPERACAO,
      replace_lowest_score: true
    )
    exam_rule.update!(
      formula_recovery_api_code: '9',
      recovery_formula: 'Se / Et',
      recovery_formula_replace_lowest: false
    )

    expect(exam_rule.recovery_formula_expression).to eq('Rc > (Se/Et) ? Rc : (Se/Et)')
    expect(exam_rule.recovery_formula_replaces_lowest?).to eq(true)
  end
end
