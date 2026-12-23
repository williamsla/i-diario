require 'rails_helper'

RSpec.describe AverageFormulasSynchronizer do
  let(:synchronization) { create(:ieducar_api_synchronization) }
  let(:worker_batch) { create(:worker_batch) }
  let(:worker_state) { create(:worker_state, worker_batch: worker_batch) }
  let(:api) { instance_double(IeducarApi::AverageFormulas) }
  let(:synchronizer) do
    described_class.new(
      synchronization: synchronization,
      worker_batch: worker_batch,
      worker_state: worker_state,
      year: Date.current.year,
      entity_id: 1
    )
  end

  before do
    allow(synchronizer).to receive(:api).and_return(api)
  end

  it 'grava a fórmula de recuperação cadastrada no i-Educar' do
    allow(api).to receive(:fetch).and_return(
      'formulas-media' => [
        {
          'id' => '9',
          'nome' => 'Recuperação Igaci',
          'formula_media' => 'Rc > (Se/Et) ? Rc : (Se/Et)',
          'tipo_formula' => 2,
          'substitui_menor_nota_rc' => 'f'
        }
      ]
    )

    synchronizer.synchronize!

    formula = AverageFormula.find_by(api_code: '9')
    expect(formula.expression).to eq('Rc > (Se/Et) ? Rc : (Se/Et)')
    expect(formula.formula_type).to eq(2)
    expect(formula.replace_lowest_score).to eq(false)
  end

  it 'atualiza a fórmula quando o texto muda no i-Educar' do
    AverageFormula.create!(
      api_code: '9',
      name: 'Antiga',
      expression: '(Rc * 0.4) + (Se / Et * 0.6)',
      formula_type: 2
    )
    allow(api).to receive(:fetch).and_return(
      'formulas-media' => [
        {
          'id' => '9',
          'nome' => 'Recuperação Igaci',
          'formula_media' => 'Rc > (Se/Et) ? Rc : (Se/Et)',
          'tipo_formula' => '2',
          'substitui_menor_nota_rc' => 't'
        }
      ]
    )

    synchronizer.synchronize!

    formula = AverageFormula.find_by(api_code: '9')
    expect(formula.expression).to eq('Rc > (Se/Et) ? Rc : (Se/Et)')
    expect(formula.replace_lowest_score).to eq(true)
  end

  it 'segue a sincronização quando o i-Educar antigo ainda não envia as fórmulas' do
    allow(api).to receive(:fetch).and_raise(IeducarApi::Base::ApiError, 'recurso inexistente')

    expect { synchronizer.synchronize! }.not_to raise_error
    expect(AverageFormula.count).to eq(0)
  end
end
