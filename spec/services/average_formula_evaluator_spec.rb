require 'rails_helper'

RSpec.describe AverageFormulaEvaluator, type: :service do
  def evaluate(formula, values, replace_lowest_score: false)
    described_class.new(formula, replace_lowest_score: replace_lowest_score).evaluate(values)
  end

  it 'calcula a média aritmética das etapas' do
    expect(evaluate('Se / Et', 'Se' => 20, 'Et' => 4)).to eq(5.0)
  end

  it 'aplica a fórmula ponderada de recuperação final' do
    result = evaluate('(Rc * 0.4) + (Se / Et * 0.6)', 'Se' => 21, 'Et' => 4, 'Rc' => 6.5)

    expect(result).to be_within(0.0001).of(5.75)
  end

  it 'entende o alias x como multiplicação' do
    result = evaluate('(Se / Et) x 2', 'Se' => 20, 'Et' => 4)

    expect(result).to eq(10.0)
  end

  it 'usa a nota de cada etapa' do
    result = evaluate('(E1 + E2 + E3 + E4) / Et', 'E1' => 4, 'E2' => 4, 'E3' => 7, 'E4' => 6, 'Et' => 4)

    expect(result).to eq(5.25)
  end

  it 'considera a etapa dispensada pelo indicador Cn' do
    result = evaluate(
      '((C1*E1*1) + (C2*E2*2) + (C3*E3*3) + (C4*E4*4)) / ((C1*1) + (C2*2) + (C3*3) + (C4*4))',
      'E1' => 9, 'E2' => 0, 'E3' => 9, 'E4' => 7,
      'C1' => 1, 'C2' => 0, 'C3' => 1, 'C4' => 1
    )

    expect(result).to eq(8.0)
  end

  it 'aplica a fórmula de Igaci quando a recuperação final é maior que a média' do
    result = evaluate('Rc > (Se/Et) ? Rc : (Se/Et)', 'Se' => 21, 'Et' => 4, 'Rc' => 6.5)

    expect(result).to eq(6.5)
  end

  it 'mantém a média das etapas na fórmula de Igaci quando a recuperação é menor' do
    result = evaluate('Rc > (Se/Et) ? Rc : (Se/Et)', 'Se' => 28, 'Et' => 4, 'Rc' => 6.5)

    expect(result).to eq(7.0)
  end

  it 'aceita a fórmula de Igaci sem espaços' do
    result = evaluate('Rc>(Se/Et)?Rc:(Se/Et)', 'Se' => 21, 'Et' => 4, 'Rc' => 6.5)

    expect(result).to eq(6.5)
  end

  it 'usa a recuperação específica e a média do semestre' do
    result = evaluate('(RSPM1 + RSPM2) / 2', 'RSPM1' => 6.0, 'RSPM2' => 5.0)

    expect(result).to eq(5.5)
  end

  it 'substitui a menor etapa quando a recuperação é maior' do
    result = evaluate(
      '(E1 + E2 + E3 + E4) / Et',
      { 'E1' => 2, 'E2' => 3, 'E3' => 2, 'E4' => 8, 'Et' => 4, 'Rc' => 5 },
      replace_lowest_score: true
    )

    expect(result).to eq(4.5)
  end

  it 'não substitui a menor etapa quando a recuperação é menor' do
    result = evaluate(
      '(E1 + E2 + E3 + E4) / Et',
      { 'E1' => 6, 'E2' => 7, 'E3' => 8, 'E4' => 9, 'Et' => 4, 'Rc' => 5 },
      replace_lowest_score: true
    )

    expect(result).to eq(7.5)
  end

  it 'trata variável ausente como zero, como o i-Educar' do
    expect(evaluate('Se / Et + Rc', 'Se' => 20, 'Et' => 4)).to eq(5.0)
  end

  it 'recusa expressão com símbolo fora da fórmula' do
    expect(evaluate('Se / Et; system(1)', 'Se' => 20, 'Et' => 4)).to be_nil
  end

  it 'recusa divisão por zero' do
    expect(evaluate('Se / Et', 'Se' => 20, 'Et' => 0)).to be_nil
  end
end
