require 'rails_helper'

RSpec.describe PendingGradePostingSituationWarning do
  def step(start_at:, step_number: 2)
    instance_double(SchoolCalendarClassroomStep, start_at: start_at, step_number: step_number)
  end

  it 'pede o aviso quando a última etapa já começou e ainda há aluno cursando' do
    steps = [step(start_at: Date.current, step_number: 2)]

    expect(described_class.needed?(steps, ['Aprovado', 'Cursando'])).to eq(true)
  end

  it 'omite o aviso antes do início da última etapa' do
    steps = [step(start_at: Date.current + 1, step_number: 2)]

    expect(described_class.needed?(steps, ['Cursando'])).to eq(false)
  end

  it 'omite o aviso quando ninguém está cursando' do
    steps = [step(start_at: Date.current, step_number: 2)]

    expect(described_class.needed?(steps, ['Aprovado', 'Em exame'])).to eq(false)
  end

  it 'marca a situação cursando com asterisco quando o aviso está ativo' do
    expect(described_class.display_label('Cursando', warning: true)).to eq('Cursando*')
    expect(described_class.display_label('Cursando', warning: false)).to eq('Cursando')
    expect(described_class.display_label('Aprovado', warning: true)).to eq('Aprovado')
  end
end
