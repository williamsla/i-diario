require 'rails_helper'

RSpec.describe RecoveryExamRulesSynchronizer do
  let(:synchronization) { create(:ieducar_api_synchronization) }
  let(:worker_batch) { create(:worker_batch) }
  let(:worker_state) { create(:worker_state, worker_batch: worker_batch) }
  let(:api) { instance_double(IeducarApi::RecoveryExamRules) }
  let!(:exam_rule) { create(:exam_rule, api_code: '15') }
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

  it 'grava se a recuperação específica substitui a menor nota' do
    allow(api).to receive(:fetch).and_return(
      'regras-recuperacao' => [
        {
          'id' => '3',
          'descricao' => 'Recuperação semestral',
          'etapas_recuperadas' => [1, 2],
          'media' => '5',
          'nota_maxima' => '10',
          'regra_avaliacao_id' => '15',
          'substitui_menor_nota' => 't',
          'deleted_at' => nil
        }
      ]
    )

    synchronizer.synchronize!

    recovery_rule = RecoveryExamRule.find_by(api_code: '3')
    expect(recovery_rule.exam_rule).to eq(exam_rule)
    expect(recovery_rule.steps).to eq([1, 2])
    expect(recovery_rule.replace_lowest_score).to eq(true)
  end

  it 'mantém a recuperação específica quando o i-Educar antigo não envia o indicador' do
    allow(api).to receive(:fetch).and_return(
      'regras-recuperacao' => [
        {
          'id' => '3',
          'descricao' => 'Recuperação semestral',
          'etapas_recuperadas' => [2, 4],
          'media' => '5',
          'nota_maxima' => '10',
          'regra_avaliacao_id' => '15',
          'deleted_at' => nil
        }
      ]
    )

    synchronizer.synchronize!

    recovery_rule = RecoveryExamRule.find_by(api_code: '3')
    expect(recovery_rule.steps).to eq([2, 4])
    expect(recovery_rule.replace_lowest_score).to eq(false)
  end
end
