# frozen_string_literal: true

require 'set'

module AvaliationBatchGrades
  # Alunos que a tela de lote mostra com campo editável cursaram a etapa
  # e precisam de nota. A view daily_note_statuses não vê quem ainda não
  # tem linha gravada, nem quem entrou ou saiu fora do dia da avaliação.
  # Quem saiu dentro da etapa não segura a pendência com nota em branco.
  class StepNoteCoverage
    include StudentEnrollmentsForStep

    def initialize(classroom:, discipline:, step:, enrollment_cache: nil)
      @classroom = classroom
      @discipline = discipline
      @step = step
      @enrollment_cache = enrollment_cache
    end

    def required_student_ids
      @required_student_ids ||= batch_student_enrollments.each_with_object([]) { |enrollment, ids|
        next unless student_active_in_step?(enrollment)

        ids << enrollment.student_id
      }.uniq
    end

    # nil: não há aluno obrigatório e o chamador segue a view.
    # true/false: todo aluno que cursou a etapa tem nota, transferência ou isenção
    # em alguma avaliação do grupo. Saída dentro da etapa dispensa a nota em branco.
    def group_covered?(avaliation_ids, satisfied_pairs)
      required = required_student_ids
      return nil if required.empty?

      ids = Array(avaliation_ids)
      required.all? { |student_id|
        student_left_during_step?(student_id) ||
          ids.any? { |avaliation_id| satisfied_pairs.include?([avaliation_id, student_id]) }
      }
    end

    def missing_student_ids(groups, satisfied_pairs)
      required = required_student_ids
      return [] if required.empty?

      group_ids = Array(groups)
      pending = required.reject { |student_id| student_left_during_step?(student_id) }
      return pending if group_ids.empty?

      pending.select { |student_id|
        group_ids.any? { |avaliation_ids|
          Array(avaliation_ids).none? { |avaliation_id|
            satisfied_pairs.include?([avaliation_id, student_id])
          }
        }
      }
    end

    def self.satisfied_pairs_for(avaliation_ids)
      ids = Array(avaliation_ids).compact
      return Set.new if ids.empty?

      # A tela exibe a nota mesmo quando a linha ficou inativa.
      # Nota de transferência só conta na linha ativa, como antes.
      notes = DailyNoteStudent
              .joins(:daily_note)
              .where(daily_notes: { avaliation_id: ids })
              .where(
                'daily_note_students.note IS NOT NULL OR ' \
                '(daily_note_students.active = TRUE AND daily_note_students.transfer_note_id IS NOT NULL)'
              )
              .pluck('daily_notes.avaliation_id', 'daily_note_students.student_id')

      exemptions = AvaliationExemption
                   .where(avaliation_id: ids)
                   .pluck(:avaliation_id, :student_id)

      (notes + exemptions).each_with_object(Set.new) { |(avaliation_id, student_id), pairs|
        pairs << [avaliation_id, student_id]
      }
    end

    private

    attr_reader :classroom, :discipline, :step

    def student_left_during_step?(student_id)
      left_at = student_left_at(student_id)
      return false if left_at.blank?

      (step.start_at.to_date..step.end_at.to_date).cover?(left_at)
    end

    def student_left_at(student_id)
      enrollment = batch_student_enrollments_by_student_id[student_id]
      return if enrollment.blank?

      batch_student_left_at(enrollment)
    end

    def batch_student_enrollments_by_student_id
      @batch_student_enrollments_by_student_id ||= batch_student_enrollments.index_by(&:student_id)
    end
  end
end
