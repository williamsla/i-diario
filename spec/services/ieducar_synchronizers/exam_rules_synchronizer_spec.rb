require 'rails_helper'

RSpec.describe ExamRulesSynchronizer do
  let(:synchronization) { create(:ieducar_api_synchronization) }
  let(:worker_batch) { create(:worker_batch) }
  let(:worker_state) { create(:worker_state, worker_batch: worker_batch) }
  let(:api) { instance_double(IeducarApi::ExamRules) }
  let(:synchronizer) do
    described_class.new(
      synchronization: synchronization,
      worker_batch: worker_batch,
      worker_state: worker_state,
      year: Date.current.year,
      entity_id: 1
    )
  end

  def rule_payload(extra = {})
    {
      'id' => '15',
      'tipo_nota' => '1',
      'tipo_presenca' => '1',
      'tipo_recuperacao' => '1',
      'media_recuperacao_paralela' => '5',
      'media' => '6',
      'parecer_descritivo' => '0',
      'nota_maxima_exame' => '10',
      'tabela_arredondamento_id' => nil,
      'tabela_arredondamento_id_conceitual' => nil,
      'tipo_calculo_recuperacao_paralela' => '1',
      'regra_diferenciada_id' => nil
    }.merge(extra)
  end

  before do
    allow(synchronizer).to receive(:api).and_return(api)
  end

  it 'grava a fórmula ligada à regra de avaliação' do
    allow(api).to receive(:fetch).and_return(
      'regras' => [
        rule_payload(
          'formula_media_id' => '1',
          'formula_recuperacao_id' => '9',
          'formula_media' => 'Se / Et',
          'formula_recuperacao' => 'Rc > (Se/Et) ? Rc : (Se/Et)',
          'substitui_menor_nota_rc' => 'f'
        )
      ]
    )

    synchronizer.synchronize!

    exam_rule = ExamRule.find_by(api_code: '15')
    expect(exam_rule.average_for_promotion).to eq(6)
    expect(exam_rule.formula_media_api_code).to eq('1')
    expect(exam_rule.formula_recovery_api_code).to eq('9')
    expect(exam_rule.average_formula).to eq('Se / Et')
    expect(exam_rule.recovery_formula).to eq('Rc > (Se/Et) ? Rc : (Se/Et)')
    expect(exam_rule.recovery_formula_replace_lowest).to eq(false)
  end

  it 'mantém a regra de um i-Educar que ainda não envia a fórmula' do
    allow(api).to receive(:fetch).and_return('regras' => [rule_payload])

    synchronizer.synchronize!

    exam_rule = ExamRule.find_by(api_code: '15')
    expect(exam_rule).to be_present
    expect(exam_rule.average_for_promotion).to eq(6)
    expect(exam_rule.recovery_type.to_s).to eq('1')
    expect(exam_rule.recovery_formula).to be_nil
    expect(exam_rule.average_formula).to be_nil
  end
end
