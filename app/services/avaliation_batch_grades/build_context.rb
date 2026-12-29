# frozen_string_literal: true

module AvaliationBatchGrades
  # Monta dados para a tela de lançamento em lote (etapa + turma + disciplina).
  class BuildContext
    include StudentEnrollmentsForStep

    MAX_ARITHMETIC_COLUMNS = 5

    attr_reader :classroom, :discipline, :step, :test_setting, :recorded_at, :assessments_count, :errors

    def initialize(classroom:, discipline:, step:, test_setting:, recorded_at:, assessments_count: nil,
                   teacher_calculation: nil, column_labels: nil)
      @classroom = classroom
      @discipline = discipline
      @step = step
      @test_setting = test_setting
      @recorded_at = recorded_at
      @assessments_count = assessments_count
      @teacher_calculation = teacher_calculation.presence || 'arithmetic'
      @column_labels = Array(column_labels)
      @errors = []
    end

    def supported?
      @errors = []
      return add_error(I18n.t('avaliations.batch.unsupported_test_setting')) if test_setting.blank?
      if batch_mode == :instrument_sum && test_setting.tests.empty?
        return add_error(I18n.t('avaliations.batch.sum_without_tests'))
      end

      true
    end

    def columns
      return [] unless supported?

      case batch_mode
      when :instrument_sum
        sum_columns
      when :weighted_sum
        weighted_sum_columns
      else
        arithmetic_columns
      end
    end

    def to_h
      return {} unless supported?

      min_count = minimum_reducible_assessments_count
      students = students_payload
      {
        mode: batch_mode,
        weighted_sum_mode: batch_mode == :weighted_sum,
        show_calculation_type_select: false,
        free_columns_mode: free_columns_mode?,
        minimum_assessments_count: min_count,
        teacher_calculation: @teacher_calculation.to_s,
        selected_max_score: selected_max_score_value,
        average_badge_label: average_badge_text,
        columns: columns,
        students: students,
        any_inactive_student: students.any? { |s| !s[:active] },
        any_unlockable_student: students.any? { |s| s[:can_unlock_notes] },
        test_setting: {
          minimum_score: test_setting.minimum_score,
          maximum_score: test_setting.maximum_score,
          average_calculation_type: test_setting.average_calculation_type,
          number_of_decimal_places: test_setting.number_of_decimal_places
        },
        recorded_at: recorded_at,
        step_id: step.id,
        step_label: step.to_s,
        classroom_label: classroom.description,
        unity_label: classroom.unity.to_s,
        discipline_label: discipline.to_s,
        year: classroom.year
      }
    end

    private

    def average_badge_text
      if %i[instrument_sum weighted_sum].include?(batch_mode)
        I18n.t('avaliations.batch.badge_sum')
      else
        I18n.t('avaliations.batch.badge_arithmetic')
      end
    end

    def selected_max_score_value
      test_setting.maximum_score.to_f
    end

    def add_error(msg)
      @errors << msg
      false
    end

    def batch_mode
      Mode.batch_mode(test_setting, @teacher_calculation)
    end

    def sum_columns
      test_setting.tests.order(:id).map.with_index do |tst, idx|
        # Notas são por etapa do calendário (intervalo de test_date). Não reutilizar avaliação de
        # outra sub-etapa senão o lote repetiria as mesmas notas em step_ids diferentes.
        # Entre duplicatas do mesmo instrumento, a cópia com nota lançada é a que a tela exibe.
        av = canonical_instrument_avaliation(tst.id)
        {
          index: idx,
          label: tst.description,
          editable_label: false,
          avaliation_id: av&.id,
          test_setting_test_id: tst.id,
          total_columns: test_setting.tests.size
        }
      end
    end

    def weighted_sum_columns
      count = resolved_free_column_count
      default_each = BigDecimal('10')
      pool = free_avaliations_ordered.dup

      (1..count).map do |n|
        canonical = I18n.t('avaliations.batch.short_assessment', n: n)
        av = avaliations_in_step.find_by(description: canonical)
        if av
          pool.delete(av)
        else
          av = pool.shift
        end
        label = label_for_column(n - 1, av&.description.presence || canonical)
        w = av&.weight.present? ? av.weight.to_f : default_each.to_f
        {
          index: n - 1,
          label: label,
          editable_label: true,
          avaliation_id: av&.id,
          test_setting_test_id: nil,
          total_columns: count,
          weight: w
        }
      end
    end

    def arithmetic_columns
      count = resolved_free_column_count
      pool = free_avaliations_ordered.dup

      (1..count).map do |n|
        canonical = I18n.t('avaliations.batch.arithmetic_description', n: n)
        av = avaliations_in_step.find_by(description: canonical)
        if av
          pool.delete(av)
        else
          av = pool.shift
        end
        label = label_for_column(n - 1, av&.description.presence || canonical)
        {
          index: n - 1,
          label: label,
          editable_label: true,
          avaliation_id: av&.id,
          test_setting_test_id: nil,
          total_columns: count
        }
      end
    end

    def resolved_free_column_count
      raw = assessments_count.presence&.to_i
      raw = existing_free_columns_count if raw.blank? || raw < 1
      raw = [raw, minimum_reducible_assessments_count].max
      [[raw, 1].max, MAX_ARITHMETIC_COLUMNS].min
    end

    def existing_free_columns_count
      arith = (1..MAX_ARITHMETIC_COLUMNS).count do |i|
        avaliations_in_step.exists?(description: I18n.t('avaliations.batch.arithmetic_description', n: i))
      end
      wsum = (1..MAX_ARITHMETIC_COLUMNS).count do |i|
        avaliations_in_step.exists?(description: I18n.t('avaliations.batch.short_assessment', n: i))
      end
      free_n = free_avaliations_ordered.size
      m = [arith, wsum, free_n].max
      m.positive? ? m : 1
    end

    def avaliations_in_step
      Avaliation
        .by_classroom_id(classroom.id)
        .by_discipline_id(discipline.id)
        .by_test_date_between(step.start_at, step.end_at)
    end

    # Avaliações “livres” (sem instrumento da config somatória) na etapa, na ordem do lançamento.
    def free_avaliations_ordered
      @free_avaliations_ordered ||= avaliations_in_step
        .where(test_setting_test_id: nil)
        .order(:test_date, :id)
        .to_a
    end

    def free_columns_mode?
      batch_mode != :instrument_sum
    end

    # Só permite reduzir até a última coluna que já possui alguma nota lançada.
    def minimum_reducible_assessments_count
      return 1 unless free_columns_mode?

      free_cols = free_avaliations_ordered
      return 1 if free_cols.blank?

      last_with_notes = -1
      free_cols.each_with_index do |av, idx|
        has_any_note = DailyNoteStudent
          .joins(:daily_note)
          .where(daily_notes: { avaliation_id: av.id })
          .where.not(note: nil)
          .exists?
        last_with_notes = idx if has_any_note
      end

      [last_with_notes + 1, 1].max
    end

    def label_for_column(index, fallback)
      raw = @column_labels[index].to_s.strip
      raw.present? ? raw : fallback
    end

    def students_payload
      return [] if numeric_grade_ids.blank?

      enrollments = batch_student_enrollments
      return [] if enrollments.blank?

      cols = columns
      enrollments.group_by(&:student_id).map do |_student_id, student_enrollments|
        enrollment = student_enrollments.find { |e| student_active_in_step?(e) } ||
                     student_enrollments.max_by(&:id)
        student = enrollment.student
        active = student_active_in_step_by_student_id?(student.id)
        can_unlock = student_can_unlock_notes_by_student_id?(student.id)
        notes = cols.map { |col| note_for(student.id, col) }
        notes_unlocked = can_unlock && notes.any?(&:present?)
        remote_note = remote_note_for(student, active, notes)
        average = preview_average(student.id, cols)
        average = remote_note if average.blank? && remote_note.present?
        row = {
          id: student.id,
          active: active,
          can_unlock_notes: can_unlock,
          notes_unlocked: notes_unlocked,
          name: batch_student_display_name(enrollment, active),
          status_message: batch_student_status_message(enrollment, active),
          notes: notes,
          remote_note: remote_note,
          average: average,
          total_points: preview_weighted_total(student.id, cols)
        }
        if batch_mode == :weighted_sum
          normalized = preview_weighted_normalized_average(student.id, cols)
          row[:normalized_average] = normalized.presence || remote_note
        end
        row
      end
    end

    def canonical_instrument_avaliation(test_setting_test_id)
      pool = instrument_avaliations_in_step(test_setting_test_id)
      return if pool.blank?

      with_notes = pool.select { |avaliation| notes_by_avaliation.key?(avaliation.id) }
      (with_notes.presence || pool).min_by(&:id)
    end

    def instrument_avaliations_in_step(test_setting_test_id)
      @instrument_avaliations_in_step ||= {}
      @instrument_avaliations_in_step[test_setting_test_id] ||= avaliations_in_step
        .where(test_setting_test_id: test_setting_test_id)
        .order(:id)
        .to_a
    end

    # avaliation_id => { student_id => note } só para notas preenchidas na etapa.
    def notes_by_avaliation
      @notes_by_avaliation ||= begin
        ids = avaliations_in_step.pluck(:id)
        if ids.blank?
          {}
        else
          DailyNoteStudent
            .joins(:daily_note)
            .where(daily_notes: { avaliation_id: ids })
            .where.not(note: nil)
            .pluck('daily_notes.avaliation_id', :student_id, :note)
            .each_with_object({}) do |(avaliation_id, student_id, note), acc|
              acc[avaliation_id] ||= {}
              acc[avaliation_id][student_id] = note
            end
        end
      end
    end

    # A consulta ao i-Educar fica só para quem chegou depois do fim da etapa.
    # Quem entrou antes continua na lista, sem buscar nota remota.
    def remote_note_for(student, active, notes)
      return if active
      return if notes.any?(&:present?)
      return unless student_joined_after_step_by_student_id?(student.id)
      return if discipline.try(:api_code).blank? || step.try(:step_number).blank?

      lookup = ieducar_notes.lookup_for_student(
        student: student,
        classroom_enrollment_ids: classroom_secs_for_student(student.id).map(&:student_enrollment_id),
        year: classroom_record.year,
        discipline_api_code: discipline.api_code,
        step_number: step.step_number,
        classroom_code: classroom_api_code,
        classroom: classroom_record,
        step: step
      )
      if lookup.found?
        return StudentStepAverage.keep_ieducar!(
          student: student,
          classroom: classroom_record,
          discipline: discipline,
          step: step,
          average: lookup.score
        )
      end
      if lookup.absent?
        return StudentStepAverage.remove_ieducar!(
          student: student,
          classroom: classroom_record,
          discipline: discipline,
          step: step
        )
      end

      stored_step_average(student)
    rescue StandardError => error
      Rails.logger.error(
        "Erro ao buscar nota do i-Educar para o aluno #{student.id} na etapa #{step.try(:step_number)}: #{error.message}"
      )
      stored_step_average(student)
    end

    def stored_step_average(student)
      StudentStepAverage.ieducar_average(
        student: student,
        classroom: classroom_record,
        discipline: discipline,
        step: step
      )
    rescue StandardError
      nil
    end

    def ieducar_notes
      @ieducar_notes ||= IeducarNote.new
    end

    def note_for(student_id, col)
      if col[:test_setting_test_id].present?
        return note_for_instrument(student_id, col)
      end

      return nil if col[:avaliation_id].blank?

      notes_by_avaliation.dig(col[:avaliation_id], student_id)
    end

    # Duplicata do mesmo instrumento pode guardar a nota enquanto a cópia escolhida está vazia.
    def note_for_instrument(student_id, col)
      preferred = notes_by_avaliation.dig(col[:avaliation_id], student_id) if col[:avaliation_id].present?
      return preferred unless preferred.nil?

      instrument_avaliations_in_step(col[:test_setting_test_id]).each do |avaliation|
        note = notes_by_avaliation.dig(avaliation.id, student_id)
        return note unless note.nil?
      end

      nil
    end

    def preview_average(student_id, cols)
      if batch_mode == :instrument_sum
        # Mesma regra de StudentAverageCalculator (sum): soma das notas ÷ default_division_weight.
        # Com "Gerar média das avaliações?" desmarcado o formulário grava peso 1 → exibe só o somatório.
        sum = sum_of_entered_notes(student_id, cols)
        return nil if sum.blank?

        divisor = test_setting.default_division_weight.to_i
        divisor = 1 if divisor < 1
        (sum / divisor.to_d).round(batch_preview_decimal_places)
      else
        values = cols.map { |col| note_for(student_id, col) }.compact.map(&:to_f)
        return nil if values.empty?

        (values.sum / values.size).round(batch_preview_decimal_places)
      end
    end

    def preview_weighted_total(student_id, cols)
      s = sum_of_entered_notes(student_id, cols)
      s ? s.round(batch_preview_decimal_places) : nil
    end

    def sum_of_entered_notes(student_id, cols)
      total = 0.to_d
      any = false
      cols.each do |col|
        n = note_for(student_id, col)
        next if n.blank?

        any = true
        total += n.to_d
      end
      any ? total : nil
    end

    def batch_preview_decimal_places
      d = test_setting.number_of_decimal_places.to_i
      d = 2 if d.negative?
      d
    end

    # Média na escala 0..10 para somatório com pesos livres (colunas com :weight).
    def preview_weighted_normalized_average(student_id, cols)
      return nil unless batch_mode == :weighted_sum

      total = preview_weighted_total(student_id, cols)
      return nil if total.blank?

      weight_sum = cols.sum { |c| (c[:weight].presence || 0).to_d }
      return nil if weight_sum <= 0

      # Primeiro normaliza para a nota máxima configurada e depois converte para escala 0..10.
      average_on_setting_scale = total.to_d / (weight_sum / test_setting.maximum_score.to_d)
      (average_on_setting_scale * (10.to_d / test_setting.maximum_score.to_d)).round(2)
    end

    def numeric_grade_ids
      @numeric_grade_ids ||= begin
        cgs = classroom.classrooms_grades.select do |cg|
          er = cg.exam_rule
          next false if er.blank?

          [ScoreTypes::NUMERIC, ScoreTypes::NUMERIC_AND_CONCEPT].include?(er.score_type)
        end
        cgs.map(&:grade_id).uniq
      end
    end
  end
end
