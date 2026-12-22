require 'rails_helper'

RSpec.describe Dashboard::TeacherPendingRecordsController, type: :controller do
  let(:entity) do
    record = Entity.find_by(domain: 'test.host')
    if record.config.is_a?(String)
      parsed = YAML.safe_load(record.config).with_indifferent_access
      record.define_singleton_method(:config) { parsed }
    end
    record
  end
  let(:unity) { create(:unity) }
  let(:teacher) { create(:teacher) }
  let(:discipline) { create(:discipline) }
  let(:other_discipline) { create(:discipline) }
  let(:classroom) { create(:classroom, unity: unity, year: Date.current.year) }
  let(:school_calendar) do
    SchoolCalendar.find_by(unity_id: unity.id, year: classroom.year) ||
      create(:school_calendar, unity: unity, year: classroom.year)
  end
  let(:user) do
    create(
      :user_with_user_role,
      admin: false,
      teacher_id: teacher.id,
      current_unity_id: unity.id,
      current_school_year: classroom.year,
      current_classroom_id: classroom.id,
      current_discipline_id: other_discipline.id,
      current_knowledge_area_id: other_discipline.knowledge_area_id
    )
  end

  around(:each) do |example|
    entity.using_connection do
      example.run
    end
  end

  before do
    create(
      :teacher_discipline_classroom,
      classroom: classroom,
      discipline: discipline,
      teacher: teacher,
      year: classroom.year
    )
    sign_in(user)
    allow(controller).to receive(:current_entity).and_return(entity)
    allow(controller).to receive(:current_user_classroom).and_return(classroom)
    allow(controller).to receive(:current_teacher).and_return(teacher)
    allow(controller).to receive(:current_unity).and_return(unity)
    allow(controller).to receive(:current_school_calendar).and_return(school_calendar)
  end

  describe 'GET #index' do
    let(:classroom) do
      create(
        :classroom,
        :score_type_numeric,
        :with_classroom_semester_steps,
        unity: unity,
        year: Date.current.year
      )
    end
    let(:step) { StepsFetcher.new(classroom).steps.first }

    before do
      calculator = instance_double(PendingRecordsCalculator)
      allow(PendingRecordsCalculator).to receive(:new).and_return(calculator)
      allow(calculator).to receive(:calculate).and_return(
        [
          {
            discipline_id: discipline.id,
            discipline_name: discipline.description,
            knowledge_area_id: discipline.knowledge_area_id,
            in_lessons_board: true,
            frequency_by_discipline: false,
            pending_frequency_count: 2,
            pending_content_count: 1,
            pending_frequency_labels: ['10/03/2026'],
            pending_content_labels: ['11/03/2026']
          }
        ]
      )
    end

    it 'devolve frequência e conteúdo sem esperar o resumo de notas' do
      expect(PendingRecordsAvaliationsSummary).not_to receive(:new)

      get :index, params: { locale: 'pt-BR', step_id: step.id, format: :json }

      payload = JSON.parse(response.body)
      record = payload['step_data']['pending_records'].first

      expect(response).to have_http_status(:ok)
      expect(payload['step_data']['has_numeric_avaliation']).to eq(true)
      expect(record['pending_frequency_count']).to eq(2)
      expect(record['pending_content_count']).to eq(1)
      expect(record['notes_required']).to eq(true)
      expect(record).not_to have_key('students_without_note_status')
      expect(record).not_to have_key('students_without_note_count')
    end
  end

  describe 'GET #notes' do
    let(:classroom) do
      create(
        :classroom,
        :score_type_numeric,
        :with_classroom_semester_steps,
        unity: unity,
        year: Date.current.year
      )
    end
    let(:step) { StepsFetcher.new(classroom).steps.first }

    it 'devolve o resumo de alunos sem nota da disciplina alocada' do
      get :notes, params: {
        locale: 'pt-BR',
        step_id: step.id,
        discipline_ids: discipline.id.to_s,
        format: :json
      }

      payload = JSON.parse(response.body)
      note = payload['notes'][discipline.id.to_s]

      expect(response).to have_http_status(:ok)
      expect(note['notes_required']).to eq(true)
      expect(note['students_without_note_status']).to eq('not_started')
      expect(note['students_without_note_from_classroom_total']).to eq(true)
    end

    it 'ignora disciplina em que o professor não está alocado' do
      get :notes, params: {
        locale: 'pt-BR',
        step_id: step.id,
        discipline_ids: other_discipline.id.to_s,
        format: :json
      }

      payload = JSON.parse(response.body)

      expect(response).to have_http_status(:ok)
      expect(payload['notes']).to eq({})
    end

    it 'recusa etapa que não pertence à turma' do
      get :notes, params: { locale: 'pt-BR', step_id: 0, discipline_ids: discipline.id.to_s, format: :json }

      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'GET #open_notes' do
    let(:step) { instance_double(SchoolCalendarStep, id: 42) }

    before do
      fetcher = instance_double(StepsFetcher)
      allow(StepsFetcher).to receive(:new).with(classroom).and_return(fetcher)
      allow(fetcher).to receive(:step_by_id) do |step_id|
        step if step_id.to_s == '42'
      end
    end

    it 'abre o lançamento de notas da etapa e da disciplina clicadas' do
      get :open_notes, params: { locale: 'pt-BR', discipline_id: discipline.id, step_id: 42 }

      expect(response).to redirect_to(new_batch_avaliations_path(locale: 'pt-BR', step_id: step.id))
      expect(user.reload.current_discipline_id).to eq(discipline.id)
      expect(user.current_knowledge_area_id).to eq(discipline.knowledge_area_id)
    end

    it 'não troca a disciplina quando a etapa não pertence à turma' do
      get :open_notes, params: { locale: 'pt-BR', discipline_id: discipline.id, step_id: 99 }

      expect(response).to redirect_to(root_path(locale: 'pt-BR'))
      expect(user.reload.current_discipline_id).to eq(other_discipline.id)
    end

    it 'não troca a disciplina quando o professor não está alocado nela' do
      get :open_notes, params: { locale: 'pt-BR', discipline_id: other_discipline.id, step_id: 42 }

      expect(response).to redirect_to(root_path(locale: 'pt-BR'))
      expect(user.reload.current_discipline_id).to eq(other_discipline.id)
    end
  end

  describe 'GET #open_final_recovery' do
    it 'abre um novo registro já na disciplina clicada' do
      get :open_final_recovery, params: { locale: 'pt-BR', discipline_id: discipline.id }

      expect(response).to redirect_to(new_final_recovery_diary_record_path(locale: 'pt-BR'))
      expect(user.reload.current_discipline_id).to eq(discipline.id)
      expect(user.current_knowledge_area_id).to eq(discipline.knowledge_area_id)
    end

    it 'abre o registro existente da disciplina' do
      record = create_final_recovery_record

      get :open_final_recovery, params: { locale: 'pt-BR', discipline_id: discipline.id }

      expect(response).to redirect_to(edit_final_recovery_diary_record_path(record, locale: 'pt-BR'))
      expect(user.reload.current_discipline_id).to eq(discipline.id)
    end

    it 'não troca a disciplina quando o professor não está alocado nela' do
      get :open_final_recovery, params: { locale: 'pt-BR', discipline_id: other_discipline.id }

      expect(response).to redirect_to(root_path(locale: 'pt-BR'))
      expect(user.reload.current_discipline_id).to eq(other_discipline.id)
    end
  end

  def create_final_recovery_record
    recovery_diary_record = build(
      :recovery_diary_record,
      classroom: classroom,
      discipline: discipline,
      unity: unity,
      teacher_id: teacher.id,
      creator_type: 'final_recovery_diary_record'
    )
    recovery_diary_record.students.build(student: create(:student))
    recovery_diary_record.save!

    create(
      :final_recovery_diary_record,
      recovery_diary_record: recovery_diary_record,
      school_calendar: school_calendar
    )
  end
end
