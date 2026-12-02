require 'rails_helper'

RSpec.describe SchoolCalendarsSynchronizer, type: :service do
  let(:synchronization) { create(:ieducar_api_synchronization) }
  let(:worker_batch) { create(:worker_batch) }
  let(:worker_state) { create(:worker_state, worker_batch: worker_batch) }
  let(:unity) { create(:unity) }
  let(:year) { Date.current.year }
  let(:entity_id) { create(:entity).id }
  let(:school_calendar) { create(:school_calendar, unity: unity, year: year) }

  let(:last_step_end_at) { Date.new(year, 12, 20) }

  let(:steps_from_api) do
    [
      OpenStruct.new(etapa: 1, data_inicio: Date.new(year, 2, 1), data_fim: Date.new(year, 4, 30)),
      OpenStruct.new(etapa: 2, data_inicio: Date.new(year, 5, 1), data_fim: Date.new(year, 7, 31)),
      OpenStruct.new(etapa: 3, data_inicio: Date.new(year, 8, 1), data_fim: Date.new(year, 10, 15)),
      OpenStruct.new(etapa: 4, data_inicio: Date.new(year, 10, 16), data_fim: last_step_end_at)
    ]
  end

  let(:synchronizer) do
    described_class.new(
      synchronization: synchronization,
      worker_batch: worker_batch,
      worker_state: worker_state,
      year: year,
      unity_api_code: unity.api_code,
      entity_id: entity_id
    )
  end

  before do
    synchronizer.instance_variable_set(:@school_calendar_steps_ids, [])
    synchronizer.instance_variable_set(:@changed_steps, false)
  end

  it 'iguala a data inicial de lançamento à data inicial da etapa e soma 30 dias só na data final' do
    synchronizer.send(:update_or_create_steps, steps_from_api, school_calendar.id)

    steps = SchoolCalendarStep.where(school_calendar_id: school_calendar.id).order(:step_number)

    expect(steps.size).to eq(4)
    expect(steps.map { |step| [step.start_date_for_posting, step.end_date_for_posting] }).to eq(
      steps_from_api.map { |step| [step.data_inicio, step.data_fim + 30] }
    )
  end

  it 'corrige data inicial de lançamento que estava 15 dias à frente da etapa' do
    SchoolCalendarStep.create!(
      school_calendar: school_calendar,
      step_number: 1,
      start_at: Date.new(year, 2, 1),
      end_at: Date.new(year, 4, 30),
      start_date_for_posting: Date.new(year, 2, 16),
      end_date_for_posting: Date.new(year, 4, 1)
    )

    synchronizer.send(:update_or_create_steps, steps_from_api, school_calendar.id)

    step = SchoolCalendarStep.find_by!(school_calendar_id: school_calendar.id, step_number: 1)

    expect(step.start_date_for_posting).to eq(Date.new(year, 2, 1))
    expect(step.end_date_for_posting).to eq(Date.new(year, 4, 30) + 30)
  end

  it 'atualiza a data final vinda do i-Educar com o ano encerrado e outro calendário ocupando o dia' do
    new_end_at = Date.new(year, 12, 31)
    new_end_at -= 1 while [0, 6].include?(new_end_at.wday)
    old_end_at = Date.new(year + 1, 1, 22)

    school_calendar.update!(opened_year: false, step_type_description: 'Bimestre')
    [
      [1, Date.new(year, 3, 9), Date.new(year, 5, 22)],
      [2, Date.new(year, 5, 25), Date.new(year, 8, 21)],
      [3, Date.new(year, 8, 24), Date.new(year, 11, 6)],
      [4, Date.new(year, 11, 9), old_end_at]
    ].each do |step_number, start_at, end_at|
      create(
        :school_calendar_step,
        school_calendar: school_calendar,
        step_number: step_number,
        start_at: start_at,
        end_at: end_at,
        start_date_for_posting: start_at,
        end_date_for_posting: end_at + 30
      )
    end

    other_calendar = create(:school_calendar, unity: unity, year: year + 1, opened_year: true)
    other_calendar.steps.build(
      step_number: 1,
      start_at: new_end_at,
      end_at: new_end_at + 40,
      start_date_for_posting: new_end_at,
      end_date_for_posting: new_end_at + 70
    ).save!(validate: false)

    api_response = {
      'escolas' => [
        {
          'escola_id' => unity.api_code,
          'ano' => year,
          'ano_em_aberto' => false,
          'descricao' => 'Bimestre',
          'etapas' => [
            { 'etapa' => 1, 'data_inicio' => Date.new(year, 3, 9).to_s, 'data_fim' => Date.new(year, 5, 22).to_s },
            { 'etapa' => 2, 'data_inicio' => Date.new(year, 5, 25).to_s, 'data_fim' => Date.new(year, 8, 21).to_s },
            { 'etapa' => 3, 'data_inicio' => Date.new(year, 8, 24).to_s, 'data_fim' => Date.new(year, 11, 6).to_s },
            { 'etapa' => 4, 'data_inicio' => Date.new(year, 11, 9).to_s, 'data_fim' => new_end_at.to_s }
          ]
        }
      ]
    }

    allow(synchronizer).to receive(:api).and_return(double(fetch: api_response))
    allow(SchoolTermTypeUpdaterWorker).to receive(:perform_in)
    allow(SchoolDaysCounterWorker).to receive(:perform_in)
    allow(RemoveClosedYearsOnSelectedProfilesWorker).to receive(:perform_in)

    synchronizer.synchronize!

    step = SchoolCalendarStep.find_by!(school_calendar_id: school_calendar.id, step_number: 4)
    expect(step.end_at).to eq(new_end_at)
    expect(step.end_date_for_posting).to eq(new_end_at + 30)
  end
end

