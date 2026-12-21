require 'rails_helper'

RSpec.describe AvaliationStepFillStatus, type: :service do
  def avaliation(id, test_setting_test_id: nil)
    row = Struct.new(:id, :test_setting_test_id)
    row.new(id, test_setting_test_id)
  end

  describe '.for_step' do
    it 'marca como não iniciada quando não há avaliação na etapa' do
      status = described_class.for_step(
        avaliations: [],
        instrument_test_ids: [],
        complete_ids: [],
        noted_ids: []
      )

      expect(status.key).to eq(described_class::NOT_STARTED)
      expect(status.complete_count).to eq(0)
      expect(status.total_count).to eq(0)
    end

    it 'marca como não iniciada quando os instrumentos do somatório ainda não têm nota' do
      status = described_class.for_step(
        avaliations: [],
        instrument_test_ids: [10, 20, 30],
        complete_ids: [],
        noted_ids: []
      )

      expect(status.key).to eq(described_class::NOT_STARTED)
      expect(status.complete_count).to eq(0)
      expect(status.total_count).to eq(3)
    end

    it 'marca como não iniciada quando a avaliação existe, mas nenhuma nota foi lançada' do
      status = described_class.for_step(
        avaliations: [avaliation(1), avaliation(2)],
        instrument_test_ids: [],
        complete_ids: [],
        noted_ids: []
      )

      expect(status.key).to eq(described_class::NOT_STARTED)
      expect(status.total_count).to eq(2)
    end

    it 'marca como parcial quando só parte das avaliações está completa' do
      status = described_class.for_step(
        avaliations: [avaliation(1), avaliation(2)],
        instrument_test_ids: [],
        complete_ids: [1],
        noted_ids: [1, 2]
      )

      expect(status.key).to eq(described_class::PARTIAL)
      expect(status.complete_count).to eq(1)
      expect(status.total_count).to eq(2)
    end

    it 'marca como parcial no somatório quando ainda falta instrumento' do
      status = described_class.for_step(
        avaliations: [avaliation(1, test_setting_test_id: 10)],
        instrument_test_ids: [10, 20],
        complete_ids: [1],
        noted_ids: [1]
      )

      expect(status.key).to eq(described_class::PARTIAL)
      expect(status.complete_count).to eq(1)
      expect(status.total_count).to eq(2)
    end

    it 'marca como todas preenchidas quando cada avaliação da etapa está completa' do
      status = described_class.for_step(
        avaliations: [avaliation(1), avaliation(2)],
        instrument_test_ids: [],
        complete_ids: [1, 2],
        noted_ids: [1, 2]
      )

      expect(status.key).to eq(described_class::COMPLETE)
      expect(status.complete_count).to eq(2)
      expect(status.total_count).to eq(2)
      expect(status.label_class).to eq('label-success')
    end

    it 'considera o instrumento completo quando alguma das cópias está completa' do
      status = described_class.for_step(
        avaliations: [
          avaliation(1, test_setting_test_id: 10),
          avaliation(2, test_setting_test_id: 10)
        ],
        instrument_test_ids: [10],
        complete_ids: [2],
        noted_ids: [2]
      )

      expect(status.key).to eq(described_class::COMPLETE)
      expect(status.complete_count).to eq(1)
      expect(status.total_count).to eq(1)
    end

    it 'trata avaliação completa sem nota numérica, como isenção, como iniciada' do
      status = described_class.for_step(
        avaliations: [avaliation(1)],
        instrument_test_ids: [],
        complete_ids: [1],
        noted_ids: []
      )

      expect(status.key).to eq(described_class::COMPLETE)
    end
  end

  describe 'Ruby 2.4.10' do
    it 'executa na versão fixada do projeto' do
      expect(RUBY_VERSION).to eq('2.4.10')
    end

    it 'compila o serviço e o controller' do
      [
        'app/services/avaliation_step_fill_status.rb',
        'app/controllers/avaliations_controller.rb'
      ].each do |relative|
        source = File.read(Rails.root.join(relative))
        RubyVM::InstructionSequence.compile(source)
      end
    end
  end

  describe '#by_step_id' do
    it 'não consulta nada quando a turma não tem etapas' do
      service = described_class.new(
        classroom: avaliation(1),
        discipline: avaliation(2),
        steps: []
      )

      expect(Avaliation).not_to receive(:by_classroom_id)
      expect(service.by_step_id).to eq({})
    end

    context 'com avaliações gravadas' do
      let(:classroom) { create(:classroom, :with_classroom_semester_steps) }
      let(:discipline) { create(:discipline) }
      let(:other_discipline) { create(:discipline) }
      let(:student) { create(:student) }
      let(:steps) { StepsFetcher.new(classroom).steps.order(:step_number).to_a }

      before do
        allow(TestSettingFetcher).to receive(:current).and_return(
          double('test_setting', sum_calculation_type?: false)
        )
      end

      def persist_avaliation(target_discipline, test_date)
        record = build(
          :avaliation,
          classroom: classroom,
          discipline: target_discipline,
          test_date: test_date,
          school_calendar: classroom.calendar.school_calendar
        )
        record.save(validate: false)
        record
      end

      def persist_note(target_avaliation, note, target_student = student)
        daily_note = DailyNote.find_or_initialize_by(avaliation_id: target_avaliation.id)
        daily_note.save(validate: false)
        DailyNoteStudent.new(
          daily_note_id: daily_note.id,
          student_id: target_student.id,
          note: note,
          active: true
        ).save(validate: false)
        daily_note
      end

      def enroll(target_student, joined_at:, left_at: '')
        grade_link = ClassroomsGrade.find_by(classroom_id: classroom.id) ||
                     create(:classrooms_grade, classroom: classroom)
        enrollment = create(:student_enrollment, student: target_student)
        create(
          :student_enrollment_classroom,
          classrooms_grade: grade_link,
          student_enrollment: enrollment,
          joined_at: joined_at,
          left_at: left_at
        )
      end

      it 'mantém a etapa sem lançamento e ignora outra disciplina' do
        filled = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        persist_note(filled, 8)
        other = persist_avaliation(other_discipline, Date.new(classroom.year, 3, 16))
        persist_note(other, nil)

        statuses = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id

        expect(statuses[steps.first.id].key).to eq(described_class::COMPLETE)
        expect(statuses[steps.first.id].complete_count).to eq(1)
        expect(statuses[steps.first.id].total_count).to eq(1)
        expect(statuses[steps.second.id].key).to eq(described_class::NOT_STARTED)
        expect(statuses[steps.second.id].total_count).to eq(0)
      end

      it 'marca a etapa como parcial quando falta nota de aluno enturmado' do
        grade_link = create(:classrooms_grade, classroom: classroom)
        enrollment = create(:student_enrollment, student: student)
        create(
          :student_enrollment_classroom,
          classrooms_grade: grade_link,
          student_enrollment: enrollment,
          joined_at: Date.new(classroom.year, 1, 1),
          left_at: ''
        )
        filled = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        pending = persist_avaliation(discipline, Date.new(classroom.year, 3, 20))
        persist_note(filled, 8)
        persist_note(pending, nil)

        status = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id[steps.first.id]

        expect(status.key).to eq(described_class::PARTIAL)
        expect(status.complete_count).to eq(1)
        expect(status.total_count).to eq(2)
        expect(status.label_class).to eq('label-warning')
      end

      it 'marca parcial quando o aluno da etapa não tem registro de nota' do
        enrolled_student = create(:student)
        enroll(enrolled_student, joined_at: Date.new(classroom.year, 1, 1))
        avaliation = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        persist_note(avaliation, 8)

        status = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id[steps.first.id]

        expect(status.key).to eq(described_class::PARTIAL)
        expect(status.complete_count).to eq(0)
        expect(status.total_count).to eq(1)
      end

      it 'marca parcial quando o aluno entrou na etapa depois da avaliação e ficou sem nota' do
        enroll(student, joined_at: Date.new(classroom.year, 1, 1))
        late_student = create(:student)
        enroll(late_student, joined_at: Date.new(classroom.year, 4, 20))
        avaliation = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        persist_note(avaliation, 8, student)
        persist_note(avaliation, nil, late_student)

        status = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id[steps.first.id]

        expect(status.key).to eq(described_class::PARTIAL)
        expect(status.complete_count).to eq(0)
      end

      it 'não cobra nota numérica da outra série na turma multisseriada' do
        numeric_student = create(:student)
        enroll(numeric_student, joined_at: Date.new(classroom.year, 1, 1))
        concept_grade = create(:classrooms_grade, :score_type_concept, classroom: classroom)
        concept_student = create(:student)
        concept_enrollment = create(:student_enrollment, student: concept_student)
        create(
          :student_enrollment_classroom,
          classrooms_grade: concept_grade,
          student_enrollment: concept_enrollment,
          joined_at: Date.new(classroom.year, 1, 1),
          left_at: ''
        )
        avaliation = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        persist_note(avaliation, 8, numeric_student)
        persist_note(avaliation, nil, concept_student)

        view_status = DailyNote.where(avaliation_id: avaliation.id)
                                .joins(:daily_note_status)
                                .pluck('daily_note_statuses.status')
        status = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id[steps.first.id]

        expect(view_status).to include(DailyNoteStatuses::INCOMPLETE)
        expect(status.key).to eq(described_class::COMPLETE)
        expect(status.complete_count).to eq(1)
      end

      it 'não deixa a etapa parcial por linha em branco de quem a tela não cobra' do
        enroll(student, joined_at: Date.new(classroom.year, 1, 1))
        ghost = create(:student)
        grade_link = ClassroomsGrade.find_by(classroom_id: classroom.id)
        ghost_enrollment = create(:student_enrollment, student: ghost)
        create(
          :student_enrollment_classroom,
          classrooms_grade: grade_link,
          student_enrollment: ghost_enrollment,
          joined_at: Date.new(classroom.year, 1, 1),
          left_at: Date.new(classroom.year, 6, 1)
        )
        create(
          :student_enrollment_classroom,
          classrooms_grade: grade_link,
          student_enrollment: ghost_enrollment,
          joined_at: Date.new(classroom.year, 7, 15),
          left_at: ''
        )
        avaliation = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        persist_note(avaliation, 8, student)
        persist_note(avaliation, nil, ghost)

        view_status = DailyNote.where(avaliation_id: avaliation.id)
                                .joins(:daily_note_status)
                                .pluck('daily_note_statuses.status')
        status = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id[steps.first.id]

        expect(view_status).to include(DailyNoteStatuses::INCOMPLETE)
        expect(status.key).to eq(described_class::COMPLETE)
        expect(status.complete_count).to eq(1)
      end

      it 'considera nota visível na tela mesmo com a linha inativa' do
        enroll(student, joined_at: Date.new(classroom.year, 1, 1))
        avaliation = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        daily_note = persist_note(avaliation, 8, student)
        daily_note.students.find_by(student_id: student.id).update_columns(active: false, note: 8)

        status = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id[steps.first.id]

        expect(status.key).to eq(described_class::COMPLETE)
        expect(status.complete_count).to eq(1)
      end

      it 'não cobra nota de quem saiu antes da etapa' do
        enroll(student, joined_at: Date.new(classroom.year, 1, 1))
        left_student = create(:student)
        enroll(left_student, joined_at: Date.new(classroom.year - 1, 2, 1), left_at: Date.new(classroom.year - 1, 6, 1))
        avaliation = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        persist_note(avaliation, 8, student)

        status = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id[steps.first.id]

        expect(status.key).to eq(described_class::COMPLETE)
        expect(status.complete_count).to eq(1)
      end

      it 'não deixa a etapa parcial quando o aluno pendente saiu no meio da etapa' do
        enroll(student, joined_at: Date.new(classroom.year, 1, 1))
        transferred = create(:student)
        enroll(transferred, joined_at: Date.new(classroom.year, 1, 1), left_at: Date.new(classroom.year, 4, 20))
        avaliation = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        persist_note(avaliation, 8, student)
        persist_note(avaliation, nil, transferred)

        status = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id[steps.first.id]

        expect(status.key).to eq(described_class::COMPLETE)
        expect(status.complete_count).to eq(1)
      end

      it 'ainda cobra nota em branco de quem saiu depois da etapa' do
        enroll(student, joined_at: Date.new(classroom.year, 1, 1))
        left_after = create(:student)
        enroll(left_after, joined_at: Date.new(classroom.year, 1, 1), left_at: Date.new(classroom.year, 7, 15))
        avaliation = persist_avaliation(discipline, Date.new(classroom.year, 3, 15))
        persist_note(avaliation, 8, student)
        persist_note(avaliation, nil, left_after)

        status = described_class.new(
          classroom: classroom,
          discipline: discipline,
          steps: steps
        ).by_step_id[steps.first.id]

        expect(status.key).to eq(described_class::PARTIAL)
        expect(status.complete_count).to eq(0)
      end
    end
  end
end
