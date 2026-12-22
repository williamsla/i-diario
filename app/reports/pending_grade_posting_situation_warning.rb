# Depois que a última etapa começa, a situação Cursando costuma permanecer
# enquanto o envio das notas ao i-Educar ainda não concluiu. O aviso explica
# isso na folha de médias, sem alterar o rótulo oficial da disciplina.
class PendingGradePostingSituationWarning
  BANNER = 'Atenção: alguns alunos ainda aparecem como Cursando porque o envio das notas ao i-Educar ainda não terminou. Esse envio pode levar um tempo quando há muitos lançamentos. As notas e as médias desta folha já podem ser conferidas. Depois que o envio concluir, a situação passa a Aprovado, Reprovado ou Em exame. Se precisar da situação definitiva, imprima de novo mais tarde.'.freeze

  FOOTER = '* Cursando: envio das notas ainda em andamento. A situação será atualizada quando o envio terminar.'.freeze

  def self.needed?(steps, labels)
    last_step_started?(steps) && Array(labels).any? { |label| studying?(label) }
  end

  def self.labels_for(classroom, disciplines, students)
    enrollments = enrollments_for(classroom, students)
    return [] if enrollments.blank?

    Array(disciplines).flat_map do |discipline|
      situations = StudentDisciplineSituationFromIeducarFetcher.by_enrollment(
        classroom,
        discipline,
        enrollments
      )

      enrollments.map { |enrollment| situation_label(situations, enrollment) }
    end
  end

  def self.enrollments_for(classroom, students)
    student_ids = Array(students).map { |student| student.respond_to?(:student_id) ? student.student_id : student.id }
    return [] if classroom.blank? || student_ids.blank?

    StudentEnrollment.by_classroom(classroom.id).where(student_id: student_ids).to_a.uniq
  end

  def self.situation_label(situations, enrollment)
    label = situations[enrollment.api_code.to_s].to_s
    return label if label.present?
    return 'Cursando' if enrollment.status.to_i == StudentEnrollmentStatus::STUDYING

    ''
  end

  def self.last_step_started?(steps)
    last_step = Array(steps).compact.max_by { |step| [step.try(:step_number).to_i, step.start_at.to_date] }
    last_step.present? && last_step.start_at.to_date <= Date.current
  end

  def self.studying?(label)
    label.to_s.strip.casecmp('cursando').zero?
  end

  def self.display_label(label, warning:)
    return label.to_s unless warning && studying?(label)

    'Cursando*'
  end

  module Report
    def pending_situation_warning?
      @pending_situation_warning
    end

    def prepare_pending_situation_warning(labels, steps = nil)
      @pending_situation_warning = PendingGradePostingSituationWarning.needed?(steps || @steps, labels)
    end

    def prepare_conceptual_pending_situation_warning(classroom, disciplines, students)
      prepare_pending_situation_warning(
        PendingGradePostingSituationWarning.labels_for(classroom, disciplines, students),
        StepsFetcher.new(classroom).steps
      )
    end

    def situation_label_for_pdf(label)
      PendingGradePostingSituationWarning.display_label(label, warning: pending_situation_warning?)
    end

    def draw_pending_situation_warning_banner
      return unless pending_situation_warning?

      move_down 4
      table(
        [[PendingGradePostingSituationWarning::BANNER]],
        width: bounds.width,
        cell_style: {
          size: 7,
          background_color: 'FFF3CD',
          border_color: 'C9A227',
          border_width: 0.5,
          padding: [5, 6, 5, 6],
          leading: 1.2
        }
      )
      move_down 6
    end
  end
end
