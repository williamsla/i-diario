require 'action_view'

class ExamStepAverageReport < BaseReport
  include ActionView::Helpers::NumberHelper
  include PendingGradePostingSituationWarning::Report

  STUDENT_BY_PAGE_COUNT = 45
  SOCIAL_NAME_REDUCTION_FACTOR = 3
  GRADE_LABEL_WIDTH = 52

  STATUS_LABELS = {
    StudentEnrollmentStatus::APPROVED => 'Aprovado',
    StudentEnrollmentStatus::REPPROVED => 'Reprovado',
    StudentEnrollmentStatus::STUDYING => 'Cursando',
    StudentEnrollmentStatus::TRANSFERRED => 'Transferido',
    StudentEnrollmentStatus::RECLASSIFIED => 'Reclassificado',
    StudentEnrollmentStatus::ABANDONMENT => 'Abandono',
    StudentEnrollmentStatus::APPROVED_WITH_DEPENDENCY => 'Aprovado c/ dep.',
    StudentEnrollmentStatus::APPROVE_BY_COUNCIL => 'Apr. conselho',
    StudentEnrollmentStatus::DISAPPROVED_BY_FAULTS => 'Rep. faltas',
    StudentEnrollmentStatus::DECEASED => 'Óbito'
  }.freeze

  def self.build(entity_configuration, unity, teacher, year, classroom, discipline, steps, students_enrollments)
    new(:portrait).build(entity_configuration, unity, teacher, year, classroom, discipline, steps, students_enrollments)
  end

  def build(entity_configuration, unity, teacher, year, classroom, discipline, steps, students_enrollments)
    @entity_configuration = entity_configuration
    @unity = unity
    @teacher = teacher
    @year = year
    @classroom = classroom
    @discipline = discipline
    @steps = steps
    @students_enrollments = students_enrollments
    @active_search = false

    header
    content
    footer

    self
  end

  protected

  attr_accessor :any_student_with_dependence

  private

  def classroom
    @classroom
  end

  def discipline
    @discipline
  end

  def header
    exam_header = make_cell(content: evaluation_sheet_title, size: 12, font_style: :bold, background_color: 'DEDEDE', height: 20, padding: [2, 2, 4, 4], align: :center, colspan: 5)
    begin
      logo_cell = make_cell(image: entity_logo_io, fit: [50, 50], width: 70, rowspan: 4, position: :center, vposition: :center)
    rescue
      logo_cell = make_cell(content: '', width: 70, rowspan: 4)
    end

    entity_name = @entity_configuration ? @entity_configuration.entity_name : ''
    organ_name = @entity_configuration ? @entity_configuration.organ_name : ''

    entity_organ_and_unity_cell = make_cell(content: "#{entity_name}\n#{organ_name}\n#{@unity.name}", size: 10, leading: 1.5, align: :center, valign: :center, rowspan: 4, width: 300, padding: [4, 2, 8, 2])
    classroom_header = make_cell(content: 'Turma', size: 8, font_style: :bold, colspan: 2, borders: [:top, :left, :right], padding: [2, 2, 4, 4], height: 2)
    year_header = make_cell(content: 'Ano letivo', size: 8, font_style: :bold, borders: [:top, :left, :right], padding: [2, 2, 4, 4], height: 2)
    teacher_header = make_cell(content: 'Professor(a)', size: 8, font_style: :bold, colspan: 3, borders: [:top, :left, :right], padding: [2, 2, 4, 4])
    classroom_cell = make_cell(content: classroom.description, size: 10, colspan: 2, borders: [:bottom, :left, :right], padding: [0, 2, 4, 4], height: 4)
    year_cell = make_cell(content: @year.to_s, size: 10, borders: [:bottom, :left, :right], padding: [0, 2, 4, 4], height: 4)
    teacher_cell = make_cell(content: @teacher.name, size: 10, colspan: 3, borders: [:bottom, :left, :right], padding: [0, 2, 4, 4])
    discipline_header = make_cell(content: 'Disciplina', size: 8, font_style: :bold, colspan: 1, rowspan: 1, borders: [:top, :bottom, :left], padding: [2, 2, 4, 4])
    discipline_cell = make_cell(content: (discipline ? discipline.description : 'Geral'), size: 10, colspan: 4, borders: [:top, :bottom, :right], padding: [0, 2, 4, 4])

    first_table_data = [[exam_header],
                        [logo_cell, entity_organ_and_unity_cell, classroom_header, year_header],
                        [classroom_cell, year_cell],
                        [teacher_header],
                        [teacher_cell],
                        [discipline_header, discipline_cell]]

    page_header do
      table(first_table_data, width: bounds.width, header: true) do
        cells.border_width = 0.25
        row(0).border_top_width = 0.25
        row(-1).border_bottom_width = 0.25
        column(0).border_left_width = 0.25
        column(-1).border_right_width = 0.25
      end
    end
  end

  def data_table
    return data_table_semestral if semestral_recovery_sheet?

    students = {}
    conceptual_exams_by_student_and_step = load_conceptual_exams_by_student_and_step
    prefetch_inactive_conceptual_concepts(conceptual_exams_by_student_and_step)
    step_recovery_scores = load_step_recovery_scores
    final_recovery_scores = load_final_recovery_scores

    recovery_exam_rule = classroom.first_exam_rule_with_recovery.try(:recovery_exam_rules).try(:first)
    recovery_average = recovery_exam_rule.try(:average) || 0

    @students_enrollments.each do |student_enrollment|
      student = student_enrollment.student
      uses_conceptual = student_uses_conceptual_evaluation?(student)

      students[student_enrollment.id] = {
        name: student.to_s,
        social_name: student.social_name,
        student_id: student.id,
        grade_name: grade_name_by_enrollment_id[student_enrollment.id],
        dependence: false,
        uses_conceptual: uses_conceptual,
        status_code: student_enrollment.status,
        scores: [],
        scores_number: [],
        recoveries: [],
        recoveries_by_step: {},
        scores_with_recovery: []
      }

      @steps.each do |school_calendar_step|
        score = if uses_conceptual
                  conceptual_exam = conceptual_exams_by_student_and_step[[student.id, school_calendar_step.step_number]]
                  fetch_conceptual_score_from_exam(student, conceptual_exam, school_calendar_step)
                else
                  StudentAverageCalculator.new(student).calculate(classroom, discipline, school_calendar_step)
                end

        recovery_score = uses_conceptual ? nil : step_recovery_scores[[student.id, school_calendar_step.step_number]]

        students[student_enrollment.id][:scores_number] << score
        students[student_enrollment.id][:recoveries] << recovery_score
        students[student_enrollment.id][:scores] << score_cell(score, school_calendar_step, uses_conceptual, recovery_average)
        students[student_enrollment.id][:scores] << recovery_cell(recovery_score)
        students[student_enrollment.id][:recoveries_by_step][school_calendar_step.step_number] = recovery_score
      end

      final_recovery = uses_conceptual ? nil : final_recovery_scores[student.id]
      students[student_enrollment.id][:final_recovery] = final_recovery
      students[student_enrollment.id][:final_average] = if uses_conceptual
                                                          nil
                                                        else
                                                          final_average_result(
                                                            student,
                                                            students[student_enrollment.id][:scores_number],
                                                            students[student_enrollment.id][:recoveries_by_step],
                                                            final_recovery
                                                          ).final_average
                                                        end
      students[student_enrollment.id][:status] = discipline_situation_label(
        student_enrollment,
        students[student_enrollment.id][:final_average],
        final_recovery,
        uses_conceptual
      )
    end

    prepare_pending_situation_warning(students.values.map { |student| student[:status] })

    headers = build_table_headers
    students_cells = build_students_cells(students)

    sliced_students_cells = students_cells.each_slice(student_slice_size(students)).to_a

    sliced_students_cells.each_with_index do |students_cells_slice, index|
      data = [headers] + students_cells_slice

      page_content do
        draw_pending_situation_warning_banner
        table(data, row_colors: ['FFFFFF', 'DEDEDE'], cell_style: { size: 7, padding: [2, 1, 2, 1], inline_format: true }, width: bounds.width) do |t|
          t.cells.border_width = 0.25
          t.before_rendering_page do |page|
            page.row(0).border_top_width = 0.25
            page.row(-1).border_bottom_width = 0.25
            page.column(0).border_left_width = 0.25
            page.column(-1).border_right_width = 0.25
          end
        end
      end

      start_new_page if index < sliced_students_cells.count - 1
    end
  end

  def semestral_recovery_sheet?
    GeneralConfiguration.semestral_recovery? && @steps.size > 1 && !classroom_without_numeric_score?
  end

  def footer_legend
    recovery_label = if semestral_recovery_sheet?
                       'Rec = Recuperação do semestre'
                     else
                       'Rec = Recuperação parcial da etapa'
                     end

    "Legendas: #{recovery_label} | Situação da disciplina na matrícula da escola"
  end

  # Recuperação semestral: a nota da recuperação compõe a média das etapas do semestre,
  # (média parcial + recuperação) / 2, quando a recuperação é maior que a média parcial.
  def data_table_semestral
    conceptual_exams_by_student_and_step = load_conceptual_exams_by_student_and_step
    prefetch_inactive_conceptual_concepts(conceptual_exams_by_student_and_step)
    final_recovery_scores = load_final_recovery_scores
    groups = semestral_step_groups
    recovery_scores = semestral_recovery_scores(groups)
    promotion_average = recovery_rule_average

    students = {}
    @students_enrollments.each do |student_enrollment|
      student = student_enrollment.student
      uses_conceptual = student_uses_conceptual_evaluation?(student)
      step_scores = []

      @steps.each do |step|
        step_scores << if uses_conceptual
                         conceptual_exam = conceptual_exams_by_student_and_step[[student.id, step.step_number]]
                         fetch_conceptual_score_from_exam(student, conceptual_exam, step)
                       else
                         StudentAverageCalculator.new(student).calculate(classroom, discipline, step)
                       end
      end

      final_recovery = uses_conceptual ? nil : final_recovery_scores[student.id]
      summary = if uses_conceptual
                  empty_semestral_summary(groups)
                else
                  semestral_summary(step_scores, recovery_scores, student.id, groups, final_recovery)
                end

      students[student_enrollment.id] = {
        name: student.to_s,
        social_name: student.social_name,
        student_id: student.id,
        grade_name: grade_name_by_enrollment_id[student_enrollment.id],
        dependence: false,
        status: discipline_situation_label(
          student_enrollment,
          summary[:final_average],
          final_recovery,
          uses_conceptual
        ),
        cells: semestral_score_cells(step_scores, summary, groups, uses_conceptual, promotion_average)
      }
    end

    prepare_pending_situation_warning(students.values.map { |student| student[:status] })
    students.each_value do |student|
      student[:cells] << make_cell(
        content: situation_label_for_pdf(student[:status]),
        align: :center,
        size: 6
      )
    end

    render_score_table(semestral_headers(groups), build_semestral_rows(students, groups), students)
  end

  def semestral_step_groups
    if @steps.size == 2
      [{
        steps: @steps,
        label: :single,
        recovery_step: SchoolTermRecoveryScoresFetcher.recovery_step_for(classroom, @steps),
        fallback_recovery_step: SchoolTermRecoveryScoresFetcher.recovery_step_for(classroom, [@steps.first])
      }]
    else
      total = @steps.size
      first_count = (total.to_f / 2).ceil
      first_steps = @steps.first(first_count)
      second_steps = @steps.last(total - first_count)

      [
        {
          steps: first_steps,
          label: :first,
          recovery_step: SchoolTermRecoveryScoresFetcher.recovery_step_for(classroom, first_steps)
        },
        {
          steps: second_steps,
          label: :second,
          recovery_step: SchoolTermRecoveryScoresFetcher.recovery_step_for(classroom, second_steps)
        }
      ].reject { |group| group[:steps].blank? }
    end
  end

  def semestral_recovery_scores(groups)
    steps = groups.flat_map { |group| [group[:recovery_step], group[:fallback_recovery_step]] }
    SchoolTermRecoveryScoresFetcher.new(classroom, discipline, steps)
  end

  def semestral_summary(step_scores, recovery_scores, student_id, groups, final_recovery)
    offset = 0
    semester_finals = []
    columns = groups.map do |group|
      values = step_scores.slice(offset, group[:steps].size) || []
      offset += group[:steps].size
      partial_raw = if values.empty?
                      nil
                    else
                      values.map { |value| value.to_f }.sum / values.size.to_f
                    end
      recovery = semester_recovery_score(recovery_scores, student_id, group)
      final_raw = apply_semester_recovery(partial_raw, recovery)
      semester_finals << final_raw

      {
        partial: round_semestral_score(partial_raw),
        recovery: recovery,
        average: round_semestral_score(final_raw)
      }
    end

    result = FinalAverageCalculator.new(
      classroom: classroom,
      exam_rule: classroom.first_exam_rule_with_recovery || classroom.first_exam_rule,
      step_scores: step_scores,
      step_recoveries: semestral_recoveries_by_step(recovery_scores, student_id, groups),
      final_recovery: final_recovery,
      student_id: student_id,
      discipline_id: discipline.id,
      steps: @steps
    ).calculate
    @recovery_formula_legend = result.formula if result.formula.present?

    {
      columns: columns,
      final_recovery: final_recovery,
      final_average: result.final_average
    }
  end

  def semestral_recoveries_by_step(recovery_scores, student_id, groups)
    groups.each_with_object({}) do |group, recoveries|
      step = group[:recovery_step]
      next if step.blank?

      recoveries[step.step_number] = semester_recovery_score(recovery_scores, student_id, group)
    end
  end

  def empty_semestral_summary(groups)
    {
      columns: groups.map { { partial: nil, recovery: nil, average: nil } },
      final_recovery: nil,
      final_average: nil
    }
  end

  def semester_recovery_score(recovery_scores, student_id, group)
    score = recovery_scores.score_for(student_id, group[:recovery_step])
    return score if score.present? || group[:fallback_recovery_step].blank?

    recovery_scores.score_for(student_id, group[:fallback_recovery_step])
  end

  def apply_semester_recovery(average, recovery_score)
    return average if average.blank? || recovery_score.blank?
    return (average.to_f + recovery_score.to_f) / 2.0 if recovery_score.to_f > average.to_f

    average
  end

  def round_semestral_score(score)
    return nil if score.nil?

    ScoreRounder.new(classroom, RoundedAvaliations::NUMERICAL_EXAM, @steps.last).round(score)
  end

  def recovery_rule_average
    rule = classroom.first_exam_rule_with_recovery.try(:recovery_exam_rules).try(:first)
    rule.try(:average) || 0
  end

  def semestral_score_cells(step_scores, summary, groups, uses_conceptual, promotion_average)
    cells = []
    offset = 0

    groups.each_with_index do |group, index|
      group[:steps].each_with_index do |step, step_index|
        cells << score_cell(step_scores[offset + step_index], step, uses_conceptual, promotion_average)
      end
      offset += group[:steps].size

      column = summary[:columns][index]
      cells << semestral_numeric_cell(column[:partial], 'F0F0F0')
      cells << semestral_numeric_cell(column[:recovery], 'F0F0F0')
      cells << semestral_numeric_cell(column[:average], 'D0D0D0', bold: true)
    end

    cells << semestral_numeric_cell(summary[:final_recovery], 'D0D0D0')
    cells << semestral_numeric_cell(summary[:final_average], 'B0B0B0', bold: true)
    cells
  end

  def semestral_numeric_cell(value, background, bold: false)
    options = {
      content: localize_score(value),
      align: :center,
      background_color: background
    }
    options[:font_style] = :bold if bold
    make_cell(options)
  end

  def semestral_headers(groups)
    headers = [
      make_cell(content: 'Nº', size: 7, font_style: :bold, background_color: 'FFFFFF', align: :center, width: 15),
      student_name_header_cell(name_column_width(semestral_sheet_fixed_width(groups)))
    ]

    groups.each do |group|
      group[:steps].each do |step|
        headers << make_cell(
          content: "#{step.step_number}ª Etapa",
          size: 7,
          font_style: :bold,
          background_color: 'FFFFFF',
          align: :center,
          width: 28
        )
      end
      headers.concat(semester_summary_headers(group))
    end

    headers << make_cell(content: "Rec.\nFinal", size: 7, font_style: :bold, background_color: 'D0D0D0', align: :center, valign: :center, width: 30)
    headers << make_cell(content: "Média\nFinal", size: 7, font_style: :bold, background_color: 'B0B0B0', align: :center, valign: :center, width: 30)
    headers << make_cell(content: "Situação\ndisciplina", size: 7, font_style: :bold, background_color: 'FFFFFF', align: :center, valign: :center, width: 46)
    headers
  end

  def semester_summary_headers(group)
    labels = case group[:label]
             when :single
               ["MP\nSemestre", "Rec\nSemestre", "Média\nSemestre"]
             when :first
               ["MP\n1º Sem", "Rec.\n1º Sem", "Média\n1º Sem"]
             else
               ["MP\n2º Sem", "Rec\n2º Sem", "Média\n2º Sem"]
             end
    colors = ['F0F0F0', 'F0F0F0', 'D0D0D0']

    labels.zip(colors).map do |label, color|
      make_cell(
        content: label,
        size: 7,
        font_style: :bold,
        background_color: color,
        align: :center,
        valign: :center,
        width: 32
      )
    end
  end

  def build_semestral_rows(students, groups)
    rows = []
    sequence = 1
    column_width = name_column_width(semestral_sheet_fixed_width(groups))

    students.each_value do |value|
      name_content = (value[:dependence] ? '* ' : '') + value[:name]
      rows << [
        make_cell(content: sequence.to_s, align: :center),
        student_name_cell(name_content, value[:grade_name], column_width)
      ].concat(value[:cells])
      sequence += 1
    end

    rows
  end

  def render_score_table(headers, students_cells, students)
    sliced_students_cells = students_cells.each_slice(student_slice_size(students)).to_a

    sliced_students_cells.each_with_index do |students_cells_slice, index|
      data = [headers] + students_cells_slice

      page_content do
        draw_pending_situation_warning_banner
        table(data, row_colors: ['FFFFFF', 'DEDEDE'], cell_style: { size: 7, padding: [2, 1, 2, 1], inline_format: true }, width: bounds.width) do |t|
          t.cells.border_width = 0.25
          t.before_rendering_page do |page|
            page.row(0).border_top_width = 0.25
            page.row(-1).border_bottom_width = 0.25
            page.column(0).border_left_width = 0.25
            page.column(-1).border_right_width = 0.25
          end
        end
      end

      start_new_page if index < sliced_students_cells.count - 1
    end
  end

  def build_table_headers
    sequential_number_header = make_cell(content: 'Nº', size: 7, font_style: :bold, background_color: 'FFFFFF', align: :center, width: 15)
    student_name_header = student_name_header_cell(name_column_width(step_sheet_fixed_width))

    step_headers = []
    @steps.each do |school_calendar_step|
      step_headers << make_cell(
        content: "#{school_calendar_step.step_number}ª Etapa",
        size: 7,
        font_style: :bold,
        background_color: 'FFFFFF',
        align: :center,
        width: 32
      )
      step_headers << make_cell(
        content: "Rec #{school_calendar_step.step_number}ª",
        size: 7,
        font_style: :bold,
        background_color: 'F0F0F0',
        align: :center,
        width: 28
      )
    end

    final_recovery_header = make_cell(content: 'Rec. Final', size: 7, font_style: :bold, background_color: 'D0D0D0', align: :center, width: 32)
    average_header = make_cell(content: 'Média Final', size: 7, font_style: :bold, background_color: 'B0B0B0', align: :center, width: 32)
    status_header = make_cell(content: "Situação\ndisciplina", size: 7, font_style: :bold, background_color: 'FFFFFF', align: :center, valign: :center, width: 48)

    [sequential_number_header, student_name_header] + step_headers + [final_recovery_header, average_header, status_header]
  end

  def build_students_cells(students)
    students_cells = []
    ordered_students = students.sort_by { |(_key, value)| value[:dependence] ? 1 : 0 }
    sequence = 1
    sequence_reseted = false
    column_width = name_column_width(step_sheet_fixed_width)

    ordered_students.each do |_key, value|
      if !sequence_reseted && value[:dependence]
        sequence = 1
        sequence_reseted = true
      end

      sequence_cell = make_cell(content: sequence.to_s, align: :center)
      name_content = (value[:dependence] ? '* ' : '') + value[:name]
      student_cells = [
        sequence_cell,
        student_name_cell(name_content, value[:grade_name], column_width)
      ].concat(value[:scores])
      student_cells << make_cell(content: localize_score(value[:final_recovery]), align: :center, background_color: 'D0D0D0')
      student_cells << make_cell(content: localize_score(value[:final_average]), align: :center, font_style: :bold, background_color: 'B0B0B0')
      student_cells << make_cell(content: situation_label_for_pdf(value[:status]), align: :center, size: 6)

      students_cells << student_cells
      sequence += 1
    end

    students_cells
  end

  def multi_grade_classroom?
    return @multi_grade_classroom if defined?(@multi_grade_classroom)

    @multi_grade_classroom = classroom.multi_grade?
  end

  def grade_name_by_enrollment_id
    return @grade_name_by_enrollment_id if defined?(@grade_name_by_enrollment_id)
    return @grade_name_by_enrollment_id = {} unless multi_grade_classroom?

    enrollment_ids = @students_enrollments.map(&:id)
    @grade_name_by_enrollment_id = StudentEnrollmentClassroom
      .joins(classrooms_grade: :grade)
      .where(student_enrollment_id: enrollment_ids, classrooms_grades: { classroom_id: classroom.id })
      .order('student_enrollment_classrooms.joined_at DESC')
      .pluck(:student_enrollment_id, 'grades.description')
      .each_with_object({}) do |(enrollment_id, description), names|
        names[enrollment_id] ||= description.presence
      end
  end

  def step_sheet_fixed_width
    15 + (@steps.size * (32 + 28)) + 32 + 32 + 48
  end

  def semestral_sheet_fixed_width(groups)
    15 + (@steps.size * 28) + (groups.size * 96) + 30 + 30 + 46
  end

  def name_column_width(fixed_width)
    return nil unless multi_grade_classroom?

    bounds.width - fixed_width
  end

  def student_name_header_cell(column_width)
    options = {
      content: 'Nome do aluno',
      size: 7,
      font_style: :bold,
      background_color: 'FFFFFF',
      align: :center
    }
    options[:width] = column_width if column_width
    make_cell(options)
  end

  # cell_style da tabela aplica padding horizontal 1+1. A tabela interna ocupa o miolo
  # e encosta a série no canto direito.
  def student_name_cell(name, grade_name, column_width)
    text = name.to_s
    plain = { content: text }
    plain[:width] = column_width if column_width
    return plain if grade_name.blank? || column_width.blank?

    inner_width = column_width - 2
    label_width = [[GRADE_LABEL_WIDTH, (inner_width * 0.42).floor].min, 28].max
    return plain if label_width >= inner_width - 40

    name_width = inner_width - label_width
    inner = make_table(
      [[
        {
          content: text,
          size: 7,
          align: :left,
          valign: :center,
          borders: [],
          padding: [0, 2, 0, 0],
          width: name_width
        },
        {
          content: grade_name.to_s,
          size: 6,
          align: :right,
          valign: :center,
          text_color: '4B5563',
          borders: [],
          padding: [0, 0, 0, 1],
          width: label_width
        }
      ]],
      width: inner_width,
      cell_style: { borders: [], valign: :center }
    )

    { content: inner, width: column_width }
  end

  def score_cell(score, school_calendar_step, uses_conceptual, recovery_average)
    if score.nil? && school_calendar_step.end_at < Date.today && !uses_conceptual
      make_cell(content: '', align: :center)
    elsif score.is_a?(Numeric) && score < recovery_average
      make_cell(content: localize_score(score), align: :center, text_color: 'FF0000')
    else
      make_cell(content: localize_score(score), align: :center)
    end
  end

  def recovery_cell(recovery_score)
    make_cell(content: localize_score(recovery_score), align: :center, background_color: 'F0F0F0')
  end

  def final_average_result(student, step_scores, recoveries_by_step, final_recovery)
    exam_rule = ExamRuleFetcher.fetch(classroom, student) || classroom.first_exam_rule
    result = FinalAverageCalculator.new(
      classroom: classroom,
      exam_rule: exam_rule,
      step_scores: step_scores,
      step_recoveries: recoveries_by_step,
      final_recovery: final_recovery,
      student_id: student.id,
      discipline_id: discipline.id,
      steps: @steps
    ).calculate
    @recovery_formula_legend = exam_rule.try(:recovery_formula_expression).presence || result.formula
    result
  end

  def load_step_recovery_scores
    ReportQueryCache.fetch([:exam_step_recoveries, classroom.id, discipline.id, @steps.map(&:id)]) do
      student_ids = @students_enrollments.map(&:student_id)
      if student_ids.blank? || @steps.blank?
        {}
      else
        min_date = @steps.map(&:start_at).min
        max_date = @steps.map(&:end_at).max

        records = SchoolTermRecoveryDiaryRecord
          .joins(recovery_diary_record: :students)
          .where(recovery_diary_records: { classroom_id: classroom.id, discipline_id: discipline.id })
          .where(recovery_diary_record_students: { student_id: student_ids })
          .where('recovery_diary_records.recorded_at >= ? AND recovery_diary_records.recorded_at <= ?', min_date, max_date)
          .includes(recovery_diary_record: :students)
          .order('recovery_diary_records.recorded_at DESC')
          .to_a

        scores = {}
        records.each do |record|
          recorded_at = record.recovery_diary_record.recorded_at.to_date
          step = @steps.detect { |item| recorded_at >= item.start_at.to_date && recorded_at <= item.end_at.to_date }
          next if step.blank?

          record.recovery_diary_record.students.each do |recovery_student|
            key = [recovery_student.student_id, step.step_number]
            next if scores.key?(key)
            next if recovery_student.score.nil?

            scores[key] = recovery_student.score
          end
        end
        scores
      end
    end
  end

  def load_final_recovery_scores
    ReportQueryCache.fetch([:exam_final_recoveries, classroom.id, discipline.id, @year]) do
      student_ids = @students_enrollments.map(&:student_id)
      school_calendar = SchoolCalendar.find_by(unity_id: @unity.id, year: @year)

      if student_ids.blank? || school_calendar.blank?
        {}
      else
        records = FinalRecoveryDiaryRecord
          .joins(recovery_diary_record: :students)
          .where(recovery_diary_records: { classroom_id: classroom.id, discipline_id: discipline.id })
          .where(recovery_diary_record_students: { student_id: student_ids })
          .where(school_calendar_id: school_calendar.id)
          .includes(recovery_diary_record: :students)
          .to_a

        scores = {}
        records.each do |record|
          record.recovery_diary_record.students.each do |recovery_student|
            next if recovery_student.score.nil?
            next if scores.key?(recovery_student.student_id)

            scores[recovery_student.student_id] = recovery_student.score
          end
        end
        scores
      end
    end
  end

  # A situação vem do i-educar, na matrícula desta escola. Transferência,
  # remanejamento e as demais saídas já chegam nessa consulta. Sem resposta,
  # o diário mantém o cálculo local para a coluna não sair em branco.
  def discipline_situation_label(student_enrollment, final_average, final_recovery, uses_conceptual)
    from_ieducar = discipline_situations[student_enrollment.api_code.to_s].to_s
    base = from_ieducar.present? ? from_ieducar : enrollment_status_label(
      student_enrollment,
      final_average,
      final_recovery,
      uses_conceptual
    )
    base = 'Dependência' if dependence_enrollment_ids.include?(student_enrollment.id)

    FinalRecoverySituation.after_recovery(
      current_label: base,
      student_enrollment: student_enrollment,
      classroom: classroom,
      final_average: final_average,
      final_recovery: final_recovery,
      uses_conceptual: uses_conceptual
    )
  end

  def discipline_situations
    @discipline_situations ||= StudentDisciplineSituationFromIeducarFetcher.by_enrollment(
      classroom,
      discipline,
      @students_enrollments
    )
  end

  # Situação da disciplina. Transferência, abandono, óbito, conselho e falta
  # continuam os da matrícula. Com a matrícula encerrada, Aprovado e Reprovado
  # saem da média final desta disciplina.
  def enrollment_status_label(student_enrollment, final_average, final_recovery, uses_conceptual)
    status_code = student_enrollment.status.to_i
    return enrollment_label(status_code) if enrollment_status_stands?(status_code)
    return 'Dependência' if dependence_enrollment_ids.include?(student_enrollment.id)
    return enrollment_label(status_code) if uses_conceptual || !final_average.is_a?(Numeric)

    threshold = promotion_average_for(student_enrollment.student)
    return enrollment_label(status_code) if threshold.blank?

    if status_code == StudentEnrollmentStatus::STUDYING
      return 'Em exame' if below_promotion?(final_average, threshold) &&
                           final_recovery.blank? &&
                           specific_recovery_for?(student_enrollment.student)

      return 'Cursando'
    end

    return 'Aprovado' unless below_promotion?(final_average, threshold)
    return 'Em exame' if final_recovery.blank? && specific_recovery_for?(student_enrollment.student)

    'Reprovado'
  end

  def enrollment_label(status_code)
    STATUS_LABELS[status_code] || status_code.to_s.presence || 'Cursando'
  end

  def enrollment_status_stands?(status_code)
    [
      StudentEnrollmentStatus::TRANSFERRED,
      StudentEnrollmentStatus::RECLASSIFIED,
      StudentEnrollmentStatus::ABANDONMENT,
      StudentEnrollmentStatus::DECEASED,
      StudentEnrollmentStatus::APPROVE_BY_COUNCIL,
      StudentEnrollmentStatus::DISAPPROVED_BY_FAULTS
    ].include?(status_code)
  end

  def below_promotion?(final_average, threshold)
    final_average.to_f < threshold.to_f
  end

  def promotion_average_for(student)
    rule = ExamRuleFetcher.fetch(classroom, student) || classroom.first_exam_rule
    average = rule&.average_for_promotion
    return average.to_f if average.present? && average.to_f.positive?

    fallback = recovery_rule_average
    fallback.to_f.positive? ? fallback.to_f : nil
  end

  def specific_recovery_for?(student)
    rule = ExamRuleFetcher.fetch(classroom, student) || classroom.first_exam_rule_with_recovery
    rule&.recovery_type.to_i == RecoveryTypes::SPECIFIC
  end

  def dependence_enrollment_ids
    @dependence_enrollment_ids ||= StudentEnrollmentDependence
      .where(student_enrollment_id: @students_enrollments.map(&:id), discipline_id: discipline.id)
      .pluck(:student_enrollment_id)
      .to_set
  end

  def calculate_recovery_score(student_id, score, step)
    ComplementaryExamCalculator.new(
      [AffectedScoreTypes::STEP_RECOVERY_SCORE, AffectedScoreTypes::BOTH],
      student_id,
      discipline.id,
      classroom.id,
      step
    ).calculate(score)
  end

  def load_conceptual_exams_by_student_and_step
    student_ids = @students_enrollments.map(&:student_id)
    step_numbers = @steps.map(&:step_number)

    exams = ConceptualExam
      .by_classroom_id(classroom.id)
      .where(student_id: student_ids)
      .includes(:conceptual_exam_values)
      .to_a

    by_student_and_step = exams.each_with_object({}) do |exam, hash|
      hash[[exam.student_id, exam.step_number]] = exam
    end

    # Avaliação anual guarda um único conceito. Repete na coluna de cada etapa.
    return by_student_and_step unless GeneralConfiguration.annual_conceptual_evaluation?

    exams.group_by(&:student_id).each do |student_id, student_exams|
      fallback = student_exams.max_by(&:updated_at)
      next if fallback.blank?

      step_numbers.each do |step_number|
        by_student_and_step[[student_id, step_number]] ||= fallback
      end
    end

    by_student_and_step
  end

  def evaluation_sheet_title
    return 'Avaliações numéricas' if @students_enrollments.blank?

    conceptual = @students_enrollments.any? { |enrollment| student_uses_conceptual_evaluation?(enrollment.student) }
    conceptual ? 'Avaliações' : 'Avaliações numéricas'
  end

  def classroom_without_numeric_score?
    return @classroom_without_numeric_score unless @classroom_without_numeric_score.nil?

    @classroom_without_numeric_score = classroom.classrooms_grades.none? { |classrooms_grade|
      [classrooms_grade.exam_rule, classrooms_grade.exam_rule&.differentiated_exam_rule].compact.any? { |rule|
        [ScoreTypes::NUMERIC, ScoreTypes::NUMERIC_AND_CONCEPT].include?(rule.score_type)
      }
    }
  end

  def student_uses_conceptual_evaluation?(student)
    @conceptual_evaluation_by_student ||= {}
    return @conceptual_evaluation_by_student[student.id] if @conceptual_evaluation_by_student.key?(student.id)

    exam_rule = ExamRuleFetcher.fetch(classroom, student)
    result = if classroom_without_numeric_score?
               true
             elsif exam_rule.blank?
               false
             elsif exam_rule.score_type == ScoreTypes::CONCEPT
               true
             elsif exam_rule.score_type == ScoreTypes::NUMERIC_AND_CONCEPT
               teacher_score_type_for(student) == ScoreTypes::CONCEPT
             else
               false
             end

    @conceptual_evaluation_by_student[student.id] = result
  end

  # Na turma multisseriada o mesmo componente pode ser numérico numa série e
  # conceitual em outra. O vínculo precisa ser o da série do aluno.
  def teacher_score_type_for(student)
    links = teacher_discipline_links
    return if links.blank?

    grade_id = student_grade_id(student)
    link = links.find { |item| item.grade_id == grade_id } if grade_id.present?
    link ||= links.first if links.map(&:grade_id).uniq.one?
    link&.score_type
  end

  def teacher_discipline_links
    @teacher_discipline_links ||= TeacherDisciplineClassroom.where(
      classroom_id: classroom.id,
      discipline_id: discipline.id
    ).to_a
  end

  def student_grade_id(student)
    @grade_id_by_student ||= {}
    return @grade_id_by_student[student.id] if @grade_id_by_student.key?(student.id)

    @grade_id_by_student[student.id] = ClassroomsGrade.by_student_id(student.id)
                                                      .by_classroom_id(classroom.id)
                                                      .limit(1)
                                                      .pluck(:grade_id)
                                                      .first
  end

  def fetch_conceptual_score_from_exam(student, conceptual_exam, step = nil)
    value_record = conceptual_exam&.conceptual_exam_values&.find { |v| v.discipline_id == discipline.id }
    local = concept_display_name(student, value_record&.value)
    return local if local.present?
    return if step.blank?

    concept_display_name(student, stored_conceptual_value(student, step))
  end

  def prefetch_inactive_conceptual_concepts(exams_by_student_and_step)
    @stored_conceptual_concepts = {}
    return if discipline.blank?

    students = @students_enrollments.map(&:student).uniq.select { |student|
      student_uses_conceptual_evaluation?(student)
    }
    return if students.blank?

    @steps.each do |step|
      ConceptualExams::IeducarConcepts.new(classroom: classroom, step: step).ensure_for_report!(
        students: students,
        discipline_ids: [discipline.id],
        local_value_for: lambda { |student, discipline_id|
          exam = exams_by_student_and_step[[student.id, step.step_number]]
          next if exam.blank?

          exam.conceptual_exam_values.find { |value| value.discipline_id == discipline_id }&.value
        }
      )
    end

    StudentStepConcept.where(
      classroom_id: classroom.id,
      student_id: students.map(&:id),
      discipline_id: discipline.id,
      year: classroom.year,
      source: StudentStepConcept::SOURCE_IEDUCAR
    ).each do |record|
      @stored_conceptual_concepts[[record.student_id, record.step_number]] = record.value
    end
  rescue StandardError => error
    Rails.logger.error("Erro ao buscar conceito do i-Educar para o diário: #{error.message}")
    @stored_conceptual_concepts ||= {}
  end

  def stored_conceptual_value(student, step)
    values = @stored_conceptual_concepts || {}
    raw = values[[student.id, step.step_number.to_i]]
    return raw if raw.present?
    return unless GeneralConfiguration.annual_conceptual_evaluation?

    found = values.find { |(student_id, _step_number), value| student_id == student.id && value.present? }
    found && found.last
  end

  def concept_display_name(student, value)
    return nil if value.blank?

    exam_rule = ExamRuleFetcher.fetch(classroom, student)
    ConceptValueMatcher.display(exam_rule&.conceptual_rounding_table, value).presence || value.to_s
  end

  def student_slice_size(students)
    student_with_social_name_count = students.count do |_key, value|
      value.present? && value[:social_name].present?
    end

    STUDENT_BY_PAGE_COUNT - (student_with_social_name_count / SOCIAL_NAME_REDUCTION_FACTOR)
  end

  def content
    data_table
  end

  def footer
    page_footer do
      repeat(:all) do
        draw_text('Assinatura do(a) professor(a):', size: 8, style: :bold, at: [0, 0])
        draw_text('________________________________', size: 8, at: [0, 8])

        draw_text('Assinatura do(a) coordenador(a):', size: 8, style: :bold, at: [259, 0])
        draw_text('________________________________', size: 8, at: [259, 8])

        draw_text('Data:', size: 8, style: :bold, at: [450, 34])
        draw_text('________________', size: 8, at: [472, 34])
        draw_text(footer_legend, size: 7, style: :bold, at: [0, 34])
        if @recovery_formula_legend.present?
          draw_text("Média Final: #{@recovery_formula_legend}", size: 7, at: [0, 44])
        end
        if pending_situation_warning?
          draw_text(PendingGradePostingSituationWarning::FOOTER, size: 7, at: [0, 24])
          draw_text('* Alunos cursando dependência', size: 8, at: [0, 16]) if self.any_student_with_dependence
        else
          draw_text('* Alunos cursando dependência', size: 8, at: [0, 24]) if self.any_student_with_dependence
        end
      end
    end
  end

  def localize_score(value)
    return '' if value.blank?
    return value.to_s unless value.is_a?(Numeric)

    number_with_precision(value, precision: 1)
  end
end
