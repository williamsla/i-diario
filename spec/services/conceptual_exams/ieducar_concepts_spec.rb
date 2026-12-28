require 'rails_helper'

RSpec.describe ConceptualExams::IeducarConcepts, type: :service do
  let(:classroom) { instance_double(Classroom, id: 1, year: 2026, api_code: '20') }
  let(:step) { double(:step, step_number: 2, end_at: Date.new(2026, 6, 30)) }
  let(:student) { instance_double(Student, id: 7) }
  let(:note) { instance_double(AvaliationBatchGrades::IeducarNote) }
  let(:discipline) { instance_double(Discipline, id: 4, api_code: '30') }
  let(:service) { described_class.new(classroom: classroom, step: step, note: note) }
  let(:enrollment) { instance_double(StudentEnrollment, id: 9, student_id: 7) }

  def enrollment_link(joined_at:, left_at: nil)
    instance_double(
      StudentEnrollmentClassroom,
      id: 3,
      student_enrollment: enrollment,
      student_enrollment_id: 9,
      joined_at: joined_at,
      left_at: left_at,
      classroom_code: '20',
      classrooms_grade: nil
    )
  end

  before do
    allow(Discipline).to receive(:find_by).with(id: 4).and_return(discipline)
    allow(ExamRuleFetcher).to receive(:fetch).and_return(nil)
    allow(service).to receive(:classroom_secs).and_return([link])
    allow(service).to receive(:local_values).and_return({})
  end

  context 'quando o aluno já estava na turma durante a etapa' do
    let(:link) { enrollment_link(joined_at: Date.new(2026, 2, 1)) }

    it 'não consulta o i-Educar' do
      expect(note).not_to receive(:concept_lookup_for_student)

      expect(service.sync_student(student: student, discipline_ids: [4], local_values: {})).to eq({})
    end

    it 'não consulta o i-Educar na impressão mesmo com a célula vazia' do
      allow(StudentStepConcept).to receive(:where).and_return([])
      allow(service).to receive(:preload_local_values)
      allow(service).to receive(:local_values).and_return({})
      expect(note).not_to receive(:concept_lookup_for_student)

      service.ensure_for_report!(
        students: [student],
        discipline_ids: [4],
        local_value_for: ->(_student, _discipline_id) { nil }
      )
    end
  end

  context 'quando o aluno saiu antes do fim da etapa' do
    let(:link) { enrollment_link(joined_at: Date.new(2026, 2, 1), left_at: Date.new(2026, 4, 1)) }

    it 'não consulta o i-Educar' do
      expect(note).not_to receive(:concept_lookup_for_student)

      expect(service.sync_student(student: student, discipline_ids: [4], local_values: {})).to eq({})
    end
  end

  context 'quando o aluno chegou depois do encerramento da etapa' do
    let(:link) { enrollment_link(joined_at: Date.new(2026, 7, 10)) }

    it 'grava o conceito encontrado' do
      allow(note).to receive(:concept_lookup_for_student).and_return(
        StudentAverageFromIeducarFetcher::Lookup.found('B')
      )
      expect(StudentStepConcept).to receive(:keep_ieducar!).with(
        hash_including(student: student, value: 'B')
      ).and_return('B')

      expect(service.sync_student(student: student, discipline_ids: [4], local_values: {})).to eq(4 => 'B')
    end

    it 'não consulta o i-Educar se o professor já lançou o conceito' do
      expect(note).not_to receive(:concept_lookup_for_student)

      service.sync_student(student: student, discipline_ids: [4], local_values: { 4 => '10' })
    end

    it 'apaga o conceito gravado quando o i-Educar confirma a ausência' do
      allow(note).to receive(:concept_lookup_for_student).and_return(
        StudentAverageFromIeducarFetcher::Lookup.absent
      )
      expect(StudentStepConcept).to receive(:remove_ieducar!).and_return(nil)

      expect(service.sync_student(student: student, discipline_ids: [4], local_values: {})).to eq({})
    end

    it 'mantém o conceito gravado quando a consulta falha' do
      allow(StudentStepConcept).to receive(:raw_for).and_return(nil, 'A')
      allow(note).to receive(:concept_lookup_for_student).and_return(
        StudentAverageFromIeducarFetcher::Lookup.unknown
      )
      expect(StudentStepConcept).not_to receive(:remove_ieducar!)

      expect(service.sync_student(student: student, discipline_ids: [4], local_values: {})).to eq(4 => 'A')
    end

    it 'reusa o conceito já gravado sem consultar o i-Educar de novo' do
      allow(StudentStepConcept).to receive(:raw_for).and_return('B')
      expect(note).not_to receive(:concept_lookup_for_student)

      expect(service.sync_student(student: student, discipline_ids: [4], local_values: {})).to eq(4 => 'B')
    end

    it 'consulta o i-Educar na impressão quando a célula está vazia' do
      allow(StudentStepConcept).to receive(:where).and_return([])
      allow(StudentStepConcept).to receive(:raw_for).and_return(nil)
      allow(service).to receive(:preload_local_values)
      allow(service).to receive(:local_values).and_return({})
      allow(note).to receive(:concept_lookup_for_student).and_return(
        StudentAverageFromIeducarFetcher::Lookup.found('B')
      )
      expect(StudentStepConcept).to receive(:keep_ieducar!).with(
        hash_including(student: student, value: 'B')
      ).and_return('B')

      service.ensure_for_report!(
        students: [student],
        discipline_ids: [4],
        local_value_for: ->(_student, _discipline_id) { nil }
      )
    end

    it 'não consulta o i-Educar na impressão quando a etapa já tem conceito lançado' do
      allow(StudentStepConcept).to receive(:where).and_return([])
      allow(service).to receive(:preload_local_values)
      allow(service).to receive(:local_values).and_return(4 => 'A')
      expect(note).not_to receive(:concept_lookup_for_student)

      service.ensure_for_report!(
        students: [student],
        discipline_ids: [4],
        local_value_for: ->(_student, _discipline_id) { 'A' }
      )
    end

    it 'não consulta o i-Educar na impressão quando o i-Diário já tem o conceito, mesmo se o relatório vier vazio' do
      allow(StudentStepConcept).to receive(:where).and_return([])
      allow(service).to receive(:preload_local_values)
      allow(service).to receive(:local_values).and_return(4 => 'A')
      expect(note).not_to receive(:concept_lookup_for_student)

      service.ensure_for_report!(
        students: [student],
        discipline_ids: [4],
        local_value_for: ->(_student, _discipline_id) { nil }
      )
    end
  end
end
