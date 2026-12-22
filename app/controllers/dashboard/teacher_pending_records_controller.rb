class Dashboard::TeacherPendingRecordsController < ApplicationController
  before_action :require_current_teacher
  before_action :require_current_classroom

  def index
    if current_user_classroom.blank? || current_teacher.blank?
      return render json: { steps: [], step_data: nil, has_lessons_board: false }
    end

    # Verificar se a turma tem quadro de aulas
    has_lessons_board = LessonsBoard.by_classroom(current_user_classroom.id)
                                    .by_year(current_school_year)
                                    .exists?

    steps_fetcher = StepsFetcher.new(current_user_classroom)
    steps = steps_fetcher.steps

    return render json: { steps: [], step_data: nil, has_lessons_board: has_lessons_board } if steps.blank?

    # Lista de etapas para o seletor do dashboard
    steps_list = steps.map do |step|
      {
        id: step.id,
        name: step.to_s,
        step_number: step.step_number,
        start_at: step.start_at.strftime('%d/%m/%Y'),
        end_at: step.end_at.strftime('%d/%m/%Y'),
        start_at_iso: step.start_at.strftime('%Y-%m-%d'),
        end_at_iso: step.end_at.strftime('%Y-%m-%d')
      }
    end

    # Se step_id foi fornecido, buscar dados apenas dessa etapa
    step_data = nil
    if params[:step_id].present?
      step = steps.find { |s| s.id.to_s == params[:step_id].to_s }
      
      if step
        # Buscar todas as disciplinas do professor na turma atual para esta etapa
        # Usar count_only: true para otimizar e retornar apenas contadores
        calculator = PendingRecordsCalculator.new(
          unity_id: current_unity.id,
          classroom_id: current_user_classroom.id,
          teacher_id: current_teacher.id,
          discipline_id: nil, # nil para buscar todas as disciplinas
          start_date: step.start_at,
          end_date: step.end_at,
          school_year: current_school_year,
          count_only: true,
          include_dates: true # evita chamadas /dates ao expandir: datas já vêm na resposta
        )

        results = calculator.calculate
        show_avaliations_summary = has_numeric_avaliation
        optional_ids = show_avaliations_summary ? optional_discipline_ids(results) : Set.new

        # Formatar os resultados para o dashboard (com datas para exibir sem nova requisição)
        # Frequência geral primeiro; dentro de cada bloco, ordem alfabética
        pending_records = results.map do |result|
          record = {
            discipline: result[:discipline_name],
            discipline_id: result[:discipline_id] || result[:knowledge_area_id], # Usar knowledge_area_id se discipline_id for nil
            knowledge_area_id: result[:knowledge_area_id], # Para áreas de conhecimento
            final_recovery_discipline_id: result[:discipline_id],
            in_lessons_board: result[:in_lessons_board] != false,
            frequency_by_discipline: result[:frequency_by_discipline] == true,
            pending_frequency_count: result[:pending_frequency_count],
            pending_content_count: result[:pending_content_count]
          }
          if show_avaliations_summary
            record[:notes_required] = notes_required_for?(result[:discipline_id], optional_ids)
          end
          if result[:pending_frequency_labels].present? || result[:pending_content_labels].present?
            record[:pending_frequency_dates] = result[:pending_frequency_labels]
            record[:pending_content_dates] = result[:pending_content_labels]
          end
          record
        end.reject do |record|
          PendingRecordsCalculator.exclude_pending_record_row?(
            discipline_name: record[:discipline],
            knowledge_area_id: record[:knowledge_area_id],
            discipline_id: record[:discipline_id]
          )
        end.sort_by { |record| [record[:frequency_by_discipline] ? 1 : 0, record[:discipline].to_s] }

        # Frequência geral primeiro, com a coluna agrupada. Frequência por dia depois, uma célula por disciplina.
        frequency_by_discipline = pending_records.all? { |record| record[:frequency_by_discipline] }

        last_step = last_step?(steps, step)

        step_data = {
          step_id: step.id,
          step_name: step.to_s,
          step_number: step.step_number,
          start_at: step.start_at.strftime('%d/%m/%Y'),
          end_at: step.end_at.strftime('%d/%m/%Y'),
          frequency_by_discipline: frequency_by_discipline,
          has_numeric_avaliation: show_avaliations_summary,
          last_step: last_step,
          show_final_recovery: last_step && PendingRecordsFinalRecoverySummary.available_for?(current_user_classroom),
          show_optional_discipline_note_message: GeneralConfiguration.show_optional_discipline_note_message?,
          pending_records: pending_records
        }
      end
    end

    render json: { steps: steps_list, step_data: step_data, has_lessons_board: has_lessons_board }
  end

  def notes
    return render json: { error: 'Não autorizado' }, status: :unauthorized if current_user_classroom.blank? || current_teacher.blank?

    steps_fetcher = StepsFetcher.new(current_user_classroom)
    steps = steps_fetcher.steps
    step = steps.find { |s| s.id.to_s == params[:step_id].to_s }

    return render json: { error: 'Etapa não encontrada' }, status: :not_found unless step
    return render json: { notes: {} } unless has_numeric_avaliation

    discipline_ids = allocated_discipline_ids(params[:discipline_ids])
    pending_records = discipline_ids.map { |discipline_id| { discipline_id: discipline_id } }

    PendingRecordsAvaliationsSummary.new(
      classroom: current_user_classroom,
      start_date: step.start_at,
      end_date: step.end_at,
      pending_records: pending_records
    ).apply!

    notes = pending_records.each_with_object({}) do |record, acc|
      payload = {
        notes_required: record[:notes_required] == true,
        students_without_note_count: record[:students_without_note_count] || 0,
        students_without_note_from_classroom_total: record[:students_without_note_from_classroom_total] == true
      }
      payload[:students_without_note_status] = record[:students_without_note_status] if record[:students_without_note_status].present?
      acc[record[:discipline_id].to_s] = payload
    end

    render json: { notes: notes }
  end

  def final_recovery
    return render json: { error: 'Não autorizado' }, status: :unauthorized if current_user_classroom.blank? || current_teacher.blank?

    steps_fetcher = StepsFetcher.new(current_user_classroom)
    steps = steps_fetcher.steps
    step = steps.find { |s| s.id.to_s == params[:step_id].to_s }

    return render json: { error: 'Etapa não encontrada' }, status: :not_found unless step

    unless last_step?(steps, step) && PendingRecordsFinalRecoverySummary.available_for?(current_user_classroom)
      return render json: { counts: {}, errors: {} }
    end

    if current_school_calendar.blank?
      return render json: { counts: {}, errors: {} }
    end

    discipline_ids = params[:discipline_ids].to_s.split(',').map(&:to_i).reject(&:zero?)

    summary = PendingRecordsFinalRecoverySummary.new(
      classroom: current_user_classroom,
      school_calendar: current_school_calendar,
      discipline_ids: discipline_ids
    )

    render json: summary.payload
  end

  def open_final_recovery
    discipline = discipline_allocated_to_current_teacher
    if discipline.blank?
      redirect_to root_path, alert: 'Não foi possível abrir a recuperação final desta disciplina.'
      return
    end

    current_user.update!(
      current_discipline_id: discipline.id,
      current_knowledge_area_id: discipline.knowledge_area_id
    )

    record = final_recovery_record_for(discipline)
    if record
      redirect_to edit_final_recovery_diary_record_path(record)
    else
      redirect_to new_final_recovery_diary_record_path
    end
  end

  def open_notes
    discipline = discipline_allocated_to_current_teacher
    step = step_for_pending_notes
    if discipline.blank? || step.blank?
      redirect_to root_path, alert: 'Não foi possível abrir o lançamento de notas desta etapa.'
      return
    end

    current_user.update!(
      current_discipline_id: discipline.id,
      current_knowledge_area_id: discipline.knowledge_area_id
    )

    redirect_to new_batch_avaliations_path(step_id: step.id)
  end

  def dates
    return render json: { error: 'Parâmetros inválidos' }, status: :bad_request if params[:step_id].blank? || (params[:discipline_id].blank? && params[:knowledge_area_id].blank?)

    return render json: { error: 'Não autorizado' }, status: :unauthorized if current_user_classroom.blank? || current_teacher.blank?

    steps_fetcher = StepsFetcher.new(current_user_classroom)
    steps = steps_fetcher.steps
    step = steps.find { |s| s.id.to_s == params[:step_id].to_s }

    return render json: { error: 'Etapa não encontrada' }, status: :not_found unless step

    # Buscar dados apenas da disciplina ou área de conhecimento específica
    calculator = PendingRecordsCalculator.new(
      unity_id: current_unity.id,
      classroom_id: current_user_classroom.id,
      teacher_id: current_teacher.id,
      discipline_id: params[:discipline_id] || params[:knowledge_area_id], # Aceita ambos
      start_date: step.start_at,
      end_date: step.end_at,
      school_year: current_school_year
    )

    results = calculator.calculate
    result = results.first

    return render json: { error: 'Disciplina/Área de conhecimento não encontrada' }, status: :not_found unless result

    render json: {
      pending_frequency_dates: result[:pending_frequency_labels] || [],
      pending_content_dates: result[:pending_content_labels] || []
    }
  end

  private

  def last_step?(steps, step)
    last_step = steps.max_by(&:end_at)
    last_step.present? && last_step.id == step.id
  end

  def step_for_pending_notes
    return if params[:step_id].blank? || current_user_classroom.blank?

    StepsFetcher.new(current_user_classroom).step_by_id(params[:step_id])
  end

  def discipline_allocated_to_current_teacher
    return if params[:discipline_id].blank? || current_user_classroom.blank? || current_teacher.blank?

    Discipline.by_teacher_and_classroom(current_teacher.id, current_user_classroom.id)
              .find_by(id: params[:discipline_id])
  end

  def allocated_discipline_ids(raw_ids)
    ids = raw_ids.to_s.split(',').map(&:to_i).reject(&:zero?).uniq
    return [] if ids.blank? || current_teacher.blank? || current_user_classroom.blank?

    Discipline.by_teacher_and_classroom(current_teacher.id, current_user_classroom.id)
              .where(id: ids)
              .pluck(:id)
  end

  def optional_discipline_ids(results)
    ids = results.map { |result| result[:discipline_id] }.compact.uniq
    return Set.new if ids.blank?

    Discipline.where(id: ids, disregard_for_progression: true).pluck(:id).to_set
  end

  def notes_required_for?(discipline_id, optional_ids)
    return true if discipline_id.blank?

    !optional_ids.include?(discipline_id)
  end

  def final_recovery_record_for(discipline)
    return if current_school_calendar.blank?

    FinalRecoveryDiaryRecord
      .joins(:recovery_diary_record)
      .where(school_calendar_id: current_school_calendar.id)
      .where(
        recovery_diary_records: {
          classroom_id: current_user_classroom.id,
          discipline_id: discipline.id
        }
      )
      .order('recovery_diary_records.recorded_at DESC')
      .first
  end
end

