# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ExamPostingPendingReport, type: :service do
  let(:year) { Date.current.year }
  let(:unity) { create(:unity, name: 'Escola Norte') }
  let(:teacher) { create(:teacher, name: 'Ana Professora', active: true) }
  let(:discipline) { create(:discipline) }
  let(:classroom) { create(:classroom, unity: unity, year: year) }
  let!(:school_calendar) { create(:school_calendar, :with_one_step, unity: unity, year: year) }
  let(:step) { school_calendar.steps.first }

  before do
    create(
      :teacher_discipline_classroom,
      teacher: teacher,
      classroom: classroom,
      discipline: discipline,
      year: year,
      active: true
    )
  end

  def create_frequency_change!
    frequency = build(
      :daily_frequency,
      unity: unity,
      classroom: classroom,
      discipline: discipline,
      school_calendar: school_calendar,
      teacher: teacher,
      frequency_date: step.start_at,
      period: Periods::MATUTINAL
    )
    frequency.save(validate: false)
    create(:daily_frequency_student, daily_frequency: frequency)
    frequency
  end

  it 'lists pending frequency by school and teacher when there is no completed posting' do
    create_frequency_change!

    rows = described_class.new(year: year, unity_id: unity.id).rows
    row = rows.find { |item| item.post_type == ApiPostingTypes::ABSENCE }

    expect(row).to be_present
    expect(row.unity_name).to eq('Escola Norte')
    expect(row.teacher_name).to eq('Ana Professora')
    expect(row.post_type_label).to eq('Frequência')
    expect(row.last_change_at).to be_present
    expect(row.last_post_at).to be_blank
    expect(row.error_situation).to eq('Há alteração após o último envio')
  end

  it 'shows the latest posting error for the teacher' do
    create_frequency_change!
    create(
      :ieducar_api_exam_posting,
      teacher: teacher,
      school_calendar_step: step,
      post_type: ApiPostingTypes::ABSENCE,
      status: ApiPostingStatus::ERROR,
      error_message: 'Ocorreu um erro ao efetuar o envio. Entre em contato com o administrador.',
      full_error_message: 'Processo parado pelo sistema pois demorou mais que o esperado.'
    )

    row = described_class.new(year: year, unity_id: unity.id, only_errors: true)
                         .rows
                         .find { |item| item.post_type == ApiPostingTypes::ABSENCE }

    expect(row).to be_present
    expect(row.error_situation).to eq('Processo parado pelo sistema pois demorou mais que o esperado.')
  end

  it 'omits the item after a completed posting newer than the last change' do
    frequency = create_frequency_change!
    posting = create(
      :ieducar_api_exam_posting,
      teacher: teacher,
      school_calendar_step: step,
      post_type: ApiPostingTypes::ABSENCE,
      status: ApiPostingStatus::COMPLETED,
      message: 'Envio realizado com sucesso!'
    )
    posting.update_columns(created_at: frequency.students.first.updated_at + 1.minute)

    rows = described_class.new(year: year, unity_id: unity.id).rows

    expect(rows.select { |item| item.post_type == ApiPostingTypes::ABSENCE }).to be_empty
  end
end
