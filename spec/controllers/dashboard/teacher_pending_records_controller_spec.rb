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
  let(:school_calendar) { create(:school_calendar, unity: unity, year: classroom.year) }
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
    allow(controller).to receive(:current_user_classroom).and_return(classroom)
    allow(controller).to receive(:current_teacher).and_return(teacher)
    allow(controller).to receive(:current_unity).and_return(unity)
    allow(controller).to receive(:current_school_calendar).and_return(school_calendar)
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
